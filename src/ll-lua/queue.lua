local codec = require("ll-lua.codec")
local json = require("ll-lua.json")
local M = {}; M.__index = M
local function inject(self,stage)
  if self.failpoint then local ok,err=self.failpoint(stage); if ok==false then error(err or ("injected persistence failure at "..stage),0) end end
end
local function frame(f,x)
  local ok,err=f:write(string.pack(">I4",#x),x); if not ok then return nil,err end
  ok,err=f:flush(); if not ok then return nil,err end
  return true
end
local function close_file(f,prior_err)
  local ok,err=f:close(); if prior_err then return nil,prior_err end
  if not ok then return nil,err end
  return true
end
local function append(path,value,max_bytes)
  local encoded_ok,encoded=pcall(codec.encode,value); if not encoded_ok then return nil,encoded end
  if max_bytes and max_bytes>0 then
    local current=0; local existing=io.open(path,"rb")
    if existing then current=existing:seek("end") or 0; existing:close() end
    if current+4+#encoded>max_bytes then return nil,"dead-letter queue size limit reached" end
  end
  local f,err=io.open(path,"ab"); if not f then return nil,err end
  local ok; ok,err=frame(f,encoded)
  local closed,close_err=close_file(f,not ok and err or nil)
  if not closed then return nil,close_err end
  return true
end
function M.new(cap,spool,dlq,lease_seconds,dead_letter_max_bytes,retry_base_seconds)
  local self=setmetatable({cap=cap or 1024,items={},in_flight={},leased_at={},spool=spool,dlq=dlq,dead_letter_max_bytes=dead_letter_max_bytes or 0,retry_base_seconds=retry_base_seconds or 1,retries={},ready_at={},next_id=0,poll_offset=0,lease_seconds=lease_seconds or 300},M); if spool then self:replay() end; return self
end
function M:replay()
  if not self.spool then return end; local f=io.open(self.spool,"rb"); if not f then return end
  local damaged,migrated=false,false
  while true do
    local h=f:read(4); if not h then break end
    if #h~=4 then damaged=true; break end
    local n=string.unpack(">I4",h); local x=f:read(n)
    if not x or #x~=n then damaged=true; break end
    local ok,v=pcall(codec.decode,x)
    if not ok then ok,v=pcall(json.decode,x); if ok then migrated=true end end
    if not ok or type(v)~="table" then damaged=true; break end
    if v._ll_lua_poll_commit then
      self.poll_offset=math.max(self.poll_offset,tonumber(v.offset) or 0)
      if type(v.update)=="table" then self.items[#self.items+1]=v.update end
    elseif v._ll_lua_poll_checkpoint then self.poll_offset=math.max(self.poll_offset,tonumber(v.offset) or 0)
    else self.items[#self.items+1]=v end
  end
  f:close()
  if damaged or migrated then self:_compact() end
end
function M:_compact()
  if not self.spool then return true end
  local encoded={}
  for _,v in ipairs(self.items) do local ok,value=pcall(codec.encode,v); if not ok then return nil,value end; encoded[#encoded+1]=value end
  for _,v in pairs(self.in_flight) do local ok,value=pcall(codec.encode,v); if not ok then return nil,value end; encoded[#encoded+1]=value end
  if self.poll_offset>0 then encoded[#encoded+1]=assert(codec.encode({_ll_lua_poll_checkpoint=true,offset=self.poll_offset})) end
  local tmp=self.spool..".tmp"; local f,err=io.open(tmp,"wb"); if not f then return nil,err end
  for _,value in ipairs(encoded) do inject(self,"compact_write"); local ok; ok,err=frame(f,value); if not ok then close_file(f,err); os.remove(tmp); return nil,err end end
  inject(self,"compact_close")
  local ok; ok,err=close_file(f); if not ok then os.remove(tmp); return nil,err end
  inject(self,"compact_before_rename"); ok,err=os.rename(tmp,self.spool); if not ok then os.remove(tmp); return nil,err end
  inject(self,"compact_after_rename")
  return true
end
function M:push(v)
  if type(v)~="table" then return nil,"update must be a table" end; if #self.items>=self.cap then return nil,"queue full" end
  if self.spool then local ok,err=append(self.spool,v); if not ok then return nil,"queue spool append failed: "..tostring(err) end end
  self.items[#self.items+1]=v; return true
end
-- Admission and next offset are one durable frame; incomplete tails recover neither.
function M:push_poll(v,next_offset)
  if v~=nil and type(v)~="table" then return nil,"update must be a table" end
  if type(next_offset)~="number" or next_offset<0 or next_offset%1~=0 then return nil,"invalid polling offset" end
  if not self.spool then return nil,"poll transaction requires durable spool" end
  if v~=nil and #self.items>=self.cap then return nil,"queue full" end
  local encoded_ok,encoded=pcall(codec.encode,{_ll_lua_poll_commit=true,update=v,offset=next_offset}); if not encoded_ok then return nil,encoded end
  local f,err=io.open(self.spool,"ab"); if not f then return nil,err end
  local ok,write_err=f:write(string.pack(">I4",#encoded),encoded)
  inject(self,"poll_after_write")
  if ok then ok,write_err=f:flush() end
  inject(self,"poll_after_flush")
  local closed,close_err=f:close()
  if not ok then return nil,write_err end
  if not closed then return nil,close_err end
  inject(self,"poll_after_close")
  if v then self.items[#self.items+1]=v end; self.poll_offset=math.max(self.poll_offset,next_offset); return true
end
local function retry_key(v) return v.update_id or tostring(v) end
function M:pop()
  local now=os.time(); local index
  for i,v in ipairs(self.items) do if (self.ready_at[retry_key(v)] or 0)<=now then index=i; break end end
  if not index then return nil end
  local v=table.remove(self.items,index); self.next_id=self.next_id+1; self.in_flight[self.next_id]=v; self.leased_at[self.next_id]=now; return v,self.next_id
end
function M:reclaim_expired(now)
  now=now or os.time(); local reclaimed=0
  for token,v in pairs(self.in_flight) do
    if now-(self.leased_at[token] or now) >= self.lease_seconds then
      self.in_flight[token]=nil; self.leased_at[token]=nil; self.items[#self.items+1]=v; reclaimed=reclaimed+1
    end
  end
  return reclaimed
end
function M:ack(token)
  local v=self.in_flight[token]; if not v then return nil,"unknown queue item" end
  self.in_flight[token]=nil; self.leased_at[token]=nil
  local ok,err=self:_compact()
  if not ok then self.in_flight[token]=v; return nil,"queue spool acknowledgement failed: "..tostring(err) end
  local key=retry_key(v); self.retries[key]=nil; self.ready_at[key]=nil
  return true
end
function M:fail(v,err,max,token)
  local key=retry_key(v); local n=(self.retries[key] or 0)+1
  if max and max>0 and n>max and self.dlq then
    local ok,write_err=append(self.dlq,{update=v,error=tostring(err),retries=n},self.dead_letter_max_bytes); if not ok then return nil,"dead-letter spool write failed: "..tostring(write_err) end
    self.retries[key]=n; if token then self.in_flight[token]=nil; self.leased_at[token]=nil end
    local ok,compact_err=self:_compact(); if not ok then return nil,"queue spool compaction failed: "..tostring(compact_err) end
    return "dlq"
  end
  local retry_after=tostring(err or ""):match("retry_after=(%d+)")
  local delay=retry_after and tonumber(retry_after) or (math.max(1,tonumber(self.retry_base_seconds) or 1)*2^(math.min(n-1,5)))
  local was_in_flight=token and self.in_flight[token]
  if token then self.in_flight[token]=nil; self.leased_at[token]=nil end
  self.items[#self.items+1]=v
  local old_ready=self.ready_at[key]; self.ready_at[key]=os.time()+delay
  local ok,compact_err=self:_compact()
  if not ok then
    table.remove(self.items); if token and was_in_flight then self.in_flight[token]=was_in_flight end
    self.ready_at[key]=old_ready
    return nil,"queue spool retry persistence failed: "..tostring(compact_err)
  end
  self.retries[key]=n
  return "retry"
end
function M:replay_dead_letters(limit)
  if not self.dlq then return 0 end
  local f=io.open(self.dlq,"rb"); if not f then return 0 end
  local recovered,keep=0,{}; limit=limit or math.huge
  while true do
    local h=f:read(4); if not h then break end
    if #h~=4 then break end
    local n=string.unpack(">I4",h); local x=f:read(n); if not x or #x~=n then break end
    local ok,record=pcall(codec.decode,x)
    if ok and type(record)=="table" and type(record.update)=="table" and recovered<limit and #self.items<self.cap then self.items[#self.items+1]=record.update; recovered=recovered+1 else keep[#keep+1]=x end
  end
  f:close(); local tmp=self.dlq..".tmp"; local out=assert(io.open(tmp,"wb")); for _,x in ipairs(keep) do assert(frame(out,x)) end; assert(out:close()); assert(os.rename(tmp,self.dlq)); return recovered
end
function M:depth() return #self.items end
function M:inflight() local n=0; for _ in pairs(self.in_flight) do n=n+1 end; return n end
function M:has_update(update_id)
  for _, update in ipairs(self.items) do if update.update_id == update_id then return true end end
  for _, update in pairs(self.in_flight) do if update.update_id == update_id then return true end end
  return false
end
return M
