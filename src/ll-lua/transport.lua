local M={}; M.__index=M
local function quote(s) return "'"..tostring(s):gsub("'", "'\\''").."'" end
-- Only these read-only Bot API methods may be retried, and only over GET.
-- Mutations, getUpdates (which advances a cursor), and arbitrary method names
-- are deliberately excluded to prevent duplicated external side effects.
local retry_safe_get={getMe=true,getUserProfilePhotos=true,getFile=true,getWebhookInfo=true,getChat=true,
  getChatAdministrators=true,getChatMember=true,getChatMemberCount=true,getChatMenuButton=true,
  getMyCommands=true,getMyName=true,getMyDescription=true,getMyShortDescription=true,
  getMyDefaultAdministratorRights=true,getStickerSet=true,getCustomEmojiStickers=true,
  getForumTopicIconStickers=true,getBusinessConnection=true,getAvailableGifts=true,
  getStarTransactions=true,getBusinessAccountGifts=true,getChatGifts=true,getChatBoosts=true,
  getUserChatBoosts=true}
local function api_error(method,response,attempts,retryable,http_status)
  local parameters=response.parameters
  local retry=type(parameters)=="table" and parameters.retry_after or nil
  local err={kind="telegram_api_error",method=method,description=response.description or "unknown API error",
    error_code=response.error_code,parameters=parameters,retry_after=retry,attempts=attempts,
    http_status=http_status,retryable=retryable==true}
  return setmetatable(err,{__tostring=function(value)
    return "Telegram "..value.method.." failed: "..tostring(value.description).." ("..
      tostring(value.error_code or "no code")..")"..(value.retry_after~=nil and (" retry_after="..tostring(value.retry_after)) or "")
  end})
end
local function normalize_compatibility(value)
  if type(value)~="table" then return value end
  local out=setmetatable({},getmetatable(value))
  local request_user=value.request_user
  local legacy_type=value.type=="KeyboardButtonRequestUser"
  for key,item in pairs(value) do
    if key~="request_user" or not legacy_type then out[key]=normalize_compatibility(item) end
  end
  if legacy_type then
    out.type="KeyboardButtonRequestUsers"
    if request_user~=nil then
      assert(value.request_users==nil,"KeyboardButton specifies both request_user and request_users")
      out.request_users=normalize_compatibility(request_user)
    end
  end
  return out
end
M.normalize_compatibility=normalize_compatibility
local function local_file(v,root)
  if type(v)~="string" or v:match("^https?://") or v:match("^attach://") or v:match("^%d+%:%S+") then return false end
  local f=io.open(v,"rb"); if not f then assert(not v:match("^[%.~/]"),"Telegram local upload path does not exist: "..v); return false end; f:close()
  assert(not v:match("^/") and v~=".." and not v:match("^%.%./") and not v:match("/%.%./") and not v:match("/%.%.$"),"local upload path must be relative and cannot traverse directories")
  assert(type(root)=="string" and root~="","local Telegram uploads require config.file_root")
  local function resolve(path)
    local p=assert(io.popen("realpath -e -- "..quote(path).." 2>/dev/null","r")); local value=p:read("*l"); local ok=p:close(); assert(ok==true or ok==0,"cannot resolve local upload path"); return value
  end
  local real,base=resolve(v),resolve(root); assert(real and base,"cannot resolve local upload path or file_root")
  assert(real==base or real:sub(1,#base+1)==base.."/","local upload escapes configured file_root")
  local test=assert(io.popen("test -f "..quote(real).." && stat -c %s -- "..quote(real),"r")); local size=tonumber(test:read("*l")); local ok=test:close()
  assert((ok==true or ok==0) and size and size<=16777216,"local upload must be a regular file no larger than 16 MiB")
  return real
end
function M.new(app,clock,sleep)
  local Limiter=require("ll-lua.rate_limiter")
  return setmetatable({app=app,closed=false,limiter=Limiter.new(app.config.request_rate_limit,app.config.request_rate_window,clock,sleep)},M)
end
local function checked_schema(method,params)
  local catalog=require("ll-lua.api_catalog")
  local schema=assert(catalog.methods[method],"unknown Telegram API method "..method)
  local allowed={}; for _,name in ipairs(schema.params) do allowed[name]=true end
  for name in pairs(params) do assert(allowed[name],"unknown parameter "..tostring(name).." for "..method) end
  for _,name in ipairs(schema.required) do assert(params[name]~=nil,"missing required parameter "..name.." for "..method) end
end
function M:call_mode(method,params,mode,checked)
  assert(type(self.app.config.token)=="string" and self.app.config.token~="","Telegram token is required")
  assert(type(method)=="string" and method:match("^[A-Za-z][A-Za-z0-9_]*$"),"invalid Telegram method name")
  assert(params==nil or type(params)=="table","Telegram parameters must be a table")
  method=require("ll-lua.api").canonical_method(method)
  params=normalize_compatibility(params or {})
  if checked then checked_schema(method,params) end
  require("ll-lua.api").validate_params(method,params)
  local json=require("ll-lua.json")
  local url="https://api.telegram.org/bot"..self.app.config.token.."/"..method
  local files={}; for _,key in ipairs({"photo","document","audio","video","animation","voice","certificate","thumb","thumbnail","sticker","video_note"}) do local path=local_file(params[key],self.app.config.file_root); if path then files[key]=path end end
  if mode=="get" then
    assert(not next(files),"GET API calls do not support local file uploads")
    if method=="sendMediaGroup" and type(params.media)=="table" then
      for _,item in ipairs(params.media) do if type(item)=="table" then assert(not local_file(item.media,self.app.config.file_root),"GET API calls do not support local file uploads") end end
    end
  end
  if method=="sendMediaGroup" and type(params.media)=="table" then
    local media={}; for i,item in ipairs(params.media) do local copy={}; for key,value in pairs(item) do copy[key]=value end; local path=local_file(copy.media,self.app.config.file_root); if path then local attach="ll_lua_media_"..i; copy.media="attach://"..attach; files[attach]=path end; media[i]=copy end; params.media=media
  end
  local cmd="curl -sSL --max-time 30 -w '\\n%{http_code}' "
  if mode=="get" then
    cmd=cmd.."-G "..quote(url)
    for key,value in pairs(params) do if value~=nil then local v=type(value)=="table" and json.encode(value) or tostring(value); cmd=cmd.." --data-urlencode "..quote(tostring(key).."="..v) end end
  elseif mode=="form" then
    cmd=cmd.."-X POST "..quote(url)
  else
    cmd=cmd.."-X POST "..quote(url)
  end
  if mode=="form" and not next(files) then
    for key,value in pairs(params) do if value~=nil then local v=type(value)=="table" and json.encode(value) or tostring(value); cmd=cmd.." --data-urlencode "..quote(tostring(key).."="..v) end end
  elseif mode=="form" or (mode=="post" and next(files)) then
    for key,path in pairs(files) do cmd=cmd.." -F "..quote(key.."=@"..path) end
    for key,value in pairs(params) do if not files[key] and value~=nil then local v=type(value)=="table" and json.encode(value) or tostring(value); cmd=cmd.." -F "..quote(key.."="..v) end end
  elseif mode=="post" then cmd=cmd.." -H 'Content-Type: application/json' --data-binary "..quote(json.encode(params)) end
  local max_retries=tonumber(self.app.config.api_retry_max_retries)
  if max_retries==nil then max_retries=2 end
  local max_delay=tonumber(self.app.config.api_retry_max_delay_seconds)
  if max_delay==nil then max_delay=30 end
  assert(max_retries%1==0 and max_retries>=0 and max_retries<=5,"api_retry_max_retries must be an integer from 0 to 5")
  assert(max_delay%1==0 and max_delay>=1 and max_delay<=300,"api_retry_max_delay_seconds must be an integer from 1 to 300")
  local retry_allowed=mode=="get" and retry_safe_get[method]==true and max_retries>0
  local attempts=0
  while true do
    self.limiter:acquire(); attempts=attempts+1
    local p=assert(io.popen(cmd,"r")); local out=p:read("*a"); local ok,why,code=p:close()
    assert(ok==true or ok==0,"Telegram curl failed"..(why and (": "..tostring(why).." "..tostring(code or "")) or ""))
    local body,status=out:match("^(.*)\n(%d%d%d)$")
    assert(body and status,"invalid Telegram HTTP response")
    local http_status=tonumber(status)
    local http_ok=http_status>=200 and http_status<300
    local decoded,response=pcall(json.decode,body)
    if not decoded then assert(http_ok,"Telegram HTTP status "..status); error(response,0) end
    assert(type(response)=="table" and type(response.ok)=="boolean","invalid Telegram response envelope")
    if response.ok then assert(http_ok,"Telegram HTTP status "..status); return response end
    local err=api_error(method,response,attempts,false,http_status)
    local retry=err.retry_after
    local retry_seconds=type(retry)=="number" and retry or (type(retry)=="string" and retry:match("^%d+$") and tonumber(retry))
    local safe_retry=retry_allowed and tonumber(response.error_code)==429 and (http_ok or http_status==429) and retry_seconds and
      retry_seconds%1==0 and retry_seconds>=1 and retry_seconds<=max_delay and attempts<=max_retries
    if not safe_retry then error(err,2) end
    err.retryable=true
    local sleep=self.limiter.sleep
    if not sleep then
      local socket_ok,socket=pcall(require,"socket")
      assert(socket_ok and type(socket.sleep)=="function","Telegram retry-after requires LuaSocket")
      sleep=socket.sleep
    end
    sleep(retry_seconds)
  end
end
function M:call(method,params) return self:call_mode(method,params,"post",false) end
function M:call_get(method,params) return self:call_mode(method,params,"get",false) end
function M:call_form(method,params) return self:call_mode(method,params,"form",false) end
function M:call_checked(method,params) return self:call_mode(method,params,"post",true) end
function M:call_get_checked(method,params) return self:call_mode(method,params,"get",true) end
function M:call_form_checked(method,params) return self:call_mode(method,params,"form",true) end
function M:poll(offset,limit,timeout) local r=self:call("getUpdates",{offset=offset,limit=limit,timeout=timeout}); return r.result or {} end
function M:close() self.closed=true end
return M
