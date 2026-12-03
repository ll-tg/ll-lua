local codec = require("ll-lua.codec")
local json = require("ll-lua.json")
local M = {}; M.__index = M
local function valid_id(id)
  return type(id) == "number" and id == id and id >= 0 and id % 1 == 0
end
local function persist(path, entries, failpoint)
  if not path or path == "" then return true end
  local tmp = path .. ".tmp"
  local f, err = io.open(tmp, "wb")
  if not f then return nil, "webhook dedup temp file open failed: " .. tostring(err) end
  local ok, encoded = pcall(codec.encode, entries)
  if not ok then f:close(); os.remove(tmp); return nil, "webhook dedup encode failed: " .. tostring(encoded) end
  local function inject(stage) if failpoint then local passed, reason=failpoint(stage); if passed==false then error(reason or ("injected dedup failure at "..stage),0) end end end
  local result, why = pcall(function()
    inject("write"); local wrote, write_err=f:write(encoded); if not wrote then error(write_err) end
    inject("flush"); local flushed, flush_err=f:flush(); if not flushed then error(flush_err) end
    inject("close"); local closed, close_err=f:close(); f=nil; if not closed then error(close_err) end
    inject("before_rename"); local renamed, rename_err=os.rename(tmp,path); if not renamed then error(rename_err) end
    inject("after_rename")
  end)
  if f then f:close() end
  if not result then os.remove(tmp); return nil,"webhook dedup persistence failed: "..tostring(why) end
  return true
end
local function rebuild(self, entries)
  self.entries,self.ids,self.index=entries,{},{}
  for _,e in ipairs(entries) do self.ids[#self.ids+1]=e.id; self.index[e.id]=true end
end
function M.new(capacity, path, window)
  assert(type(capacity) == "number" and capacity >= 1 and capacity % 1 == 0, "webhook dedup capacity must be a positive integer")
  local self = setmetatable({capacity=capacity,path=path,window=window or 600,entries={},ids={},index={},pending={},failpoint=nil}, M)
  assert(type(self.window)=="number" and self.window>0,"webhook dedup window must be positive")
  if path and path ~= "" then
    local f = io.open(path, "rb")
    if f then
      local content = f:read("*a"); f:close()
      local ok, values = pcall(codec.decode, content)
      if not ok then ok, values = pcall(json.decode, content) end
      assert(ok and type(values) == "table", "invalid webhook dedup ledger")
      local entries,now={},os.time()
      for key,value in pairs(values) do
        assert(type(key)=="number" and key>=1 and key%1==0,"invalid webhook dedup ledger array")
        local id,at
        if type(value)=="table" then id,at=value.id,value.at else id,at=value,now end
        assert(valid_id(id) and type(at)=="number" and at%1==0,"invalid update ID in webhook dedup ledger")
        if now>=at and now-at<=self.window then entries[#entries+1]={id=id,at=at} end
      end
      table.sort(entries,function(a,b) return a.at==b.at and a.id<b.id or a.at<b.at end)
      local unique,seen={},{}
      for _,e in ipairs(entries) do if not seen[e.id] then unique[#unique+1]=e; seen[e.id]=true end end
      while #unique>capacity do table.remove(unique,1) end
      rebuild(self,unique)
      local saved, err = persist(path, self.entries); assert(saved, err)
    end
  end
  return self
end
function M:contains(id)
  self:expire(); return valid_id(id) and self.index[id] == true
end
function M:expire()
  local now,live=os.time(),{}
  for _,e in ipairs(self.entries) do if now>=e.at and now-e.at<=self.window then live[#live+1]=e end end
  if #live~=#self.entries then
    local saved,err=persist(self.path,live,self.failpoint); if not saved then return nil,err end
    rebuild(self,live)
  end
  for id,at in pairs(self.pending) do if now-at>self.window then self.pending[id]=nil end end
  return true
end
function M:reserve(id)
  assert(valid_id(id), "webhook update_id must be a non-negative integer")
  local ok,err=self:expire(); if not ok then return nil,err end
  if self.index[id] then return true,true end
  if self.pending[id] then return false,false end
  self.pending[id]=os.time(); return true,false
end
function M:commit(id)
  assert(valid_id(id), "webhook update_id must be a non-negative integer")
  local ok,err=self:expire(); if not ok then return nil,err end
  if self.index[id] then self.pending[id]=nil; return true end
  local entries={}; for i,e in ipairs(self.entries) do entries[i]=e end
  entries[#entries+1]={id=id,at=os.time()}; while #entries>self.capacity do table.remove(entries,1) end
  local saved,save_err=persist(self.path,entries,self.failpoint); if not saved then return nil,save_err end
  rebuild(self,entries); self.pending[id]=nil
  return true
end
function M:forget(id) self.pending[id]=nil end
function M:remember(id)
  local accepted,committed=self:reserve(id)
  if not accepted then return nil,"update reservation is pending" end
  if committed then return true end
  return self:commit(id)
end
return M
