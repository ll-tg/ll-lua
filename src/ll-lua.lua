local Queue=require("ll-lua.queue"); local Metrics=require("ll-lua.metrics"); local Life=require("ll-lua.lifecycle"); local Transport=require("ll-lua.transport"); local Api=require("ll-lua.api"); local Dedup=require("ll-lua.dedup"); local json=require("ll-lua.json"); local Coordination=require("ll-lua.coordination"); local Scheduler=require("ll-lua.scheduler")
local M={}
local unpack_fn = table.unpack or unpack
local short_methods={send="sendMessage",reply="sendMessage",album="sendMediaGroup",photo="sendPhoto",document="sendDocument",audio="sendAudio",video="sendVideo",animation="sendAnimation",voice="sendVoice",location="sendLocation",poll="sendPoll",edit="editMessageText",updates="getUpdates",webhook="setWebhook",webhook_info="getWebhookInfo",pin="pinChatMessage",ban="banChatMember",unban="unbanChatMember",count="getChatMemberCount",chat="getChat",user="getChatMember",sticker="sendSticker",dice="sendDice",contact="sendContact",venue="sendVenue",invoice="sendInvoice",game="sendGame",paid_media="sendPaidMedia",live_photo="sendPhoto",forward="forwardMessage",copy="copyMessage",delete="deleteMessage",delete_message="deleteMessage"}
local function ct_equal(a,b) if type(a)~="string" or type(b)~="string" or #a~=#b then return false end; local x=0; for i=1,#a do local d=a:byte(i)-b:byte(i); if d<0 then d=-d end; x=x+d end; return x==0 end
local function event_name(key) return key:gsub("^on_","") end
local supported_events={message=true,edited_message=true,channel_post=true,edited_channel_post=true,business_message=true,edited_business_message=true,callback_query=true,inline_query=true,chosen_inline_result=true,shipping_query=true,pre_checkout_query=true,my_chat_member=true,chat_member=true,chat_join_request=true,poll=true,poll_answer=true,message_reaction=true,message_reaction_count=true,chat_boost=true,removed_chat_boost=true,business_connection=true,purchased_paid_media=true,deleted_business_messages=true,guest_message=true,widget_query=true,shared_widget_query=true,managed_bot=true,subscription=true,stopped_message_generation=true}
local function workers(c) return math.max(1,math.min(9,math.floor(tonumber(c.workers) or 9))) end
local function poll_sleep(seconds)
  local ok,socket=pcall(require,"socket")
  assert(ok and type(socket.sleep)=="function","poll retry backoff requires LuaSocket")
  socket.sleep(seconds)
end
local function options(base, extra)
  if type(extra)=="table" then for k,v in pairs(extra) do base[k]=v end end
  return base
end
local function media_params(field, caption, path, extra)
  if type(caption)=="table" then return caption end
  -- The short media form is caption first, then media. A single argument is
  -- the media value; callers needing arbitrary fields can pass a parameter table.
  local function media_ref(value) return type(value)=="string" and (value:match("^[/%.~]") or value:match("^https?://") or value:match("^attach://")) end
  assert(not (path~=nil and media_ref(caption) and not media_ref(path)),"media helper form is caption first, then media")
  if path==nil then path,caption=caption,nil end
  local p={[field]=path}; if caption~=nil then p.caption=caption end
  return options(p,extra)
end
local function styled_text(text, extra)
  local p=type(text)=="table" and text or {text=text}
  if type(extra)=="string" then
    local mode=extra:upper()
    if mode=="HTML" or mode=="MARKDOWN" or mode=="MARKDOWNV2" then p.parse_mode=mode=="MARKDOWN" and "Markdown" or mode=="MARKDOWNV2" and "MarkdownV2" or "HTML"
    elseif mode=="MUTE" or mode=="SILENT" or mode=="QUIET" then p.disable_notification=true
    elseif mode=="UNMUTE" or mode=="NOTIFY" then p.disable_notification=false end
  else options(p,extra) end
  return p
end
local function text_options(text,...)
  local p=styled_text(text); local pin=false
  for i=1,select("#",...) do
    local value=select(i,...)
    if type(value)=="table" then
      for k,v in pairs(value) do if k=="pin" then pin=not not v else p[k]=v end end
    elseif type(value)=="string" then
      local mode=value:upper()
      if mode=="HTML" or mode=="MARKDOWN" or mode=="MARKDOWNV2" then
        p.parse_mode=mode=="MARKDOWN" and "Markdown" or mode=="MARKDOWNV2" and "MarkdownV2" or "HTML"
      elseif mode=="MUTE" or mode=="SILENT" or mode=="QUIET" then p.disable_notification=true
      elseif mode=="UNMUTE" or mode=="NOTIFY" then p.disable_notification=false
      elseif mode=="PIN" then pin=true
      else error("unknown short message modifier: "..value,2) end
    elseif value~=nil then error("message modifiers must be strings or option tables",2) end
  end
  return p,pin
end
local function send_message(app,p,pin)
  local result=app:call("sendMessage",p)
  if pin then
    local msg=result and result.result; local chat=msg and msg.chat and msg.chat.id or p.chat_id; local id=msg and msg.message_id
    assert(chat and id,"pin modifier requires sendMessage to return chat.id and message_id")
    app:call("pinChatMessage",{chat_id=chat,message_id=id,disable_notification=p.disable_notification})
  end
  return result
end
function M.__index(self,key)
  local explicit=rawget(M,key); if explicit then return explicit end
  if key=="coordination" then return nil end
  if key:match("^command_[%w_]+$") then local name=key:sub(9); return function(app,fn) return app:on_command(name,fn) end end
  if key:match("^on_[%w_]+$") and key~="on_command" and key~="on_text" and key~="on_event" and key~="on_reload" then local name=event_name(key); return function(app,fn) return app:on_event(name,fn) end end
  if short_methods[key] then return function(app,...) return app:short(short_methods[key],...) end end
  if key:match("^[a-z][A-Za-z0-9_]*$") then return function(app,...) return app:call(key,...) end end
end
function M.new(c)
  c=c or {}; local dedup_path=c.webhook_dedup_path
  if dedup_path==nil and c.spool_path then dedup_path=c.spool_path..".webhook-dedup" end
  local Policy=require("ll-lua.policy")
  local policy=Policy.new({max_bytes=c.policy_max_bytes,instruction_limit=c.policy_instruction_limit,
    rate_capacity=c.policy_rate_capacity,rate_refill_per_second=c.policy_rate_refill_per_second,
    rate_max_buckets=c.policy_rate_max_buckets,rate_clock=c.policy_rate_clock})
  if c.policy_source~=nil then assert(policy:reload(c.policy_source))
  elseif c.policy_path or c.lua_policy_path then assert(policy:reload_file(c.policy_path or c.lua_policy_path)) end
  local coordinator=c.coordination
  if coordinator==nil and c.coordination_backend~=nil then
    coordinator=Coordination.new(c.coordination_backend,c.node_id,{member_ttl=c.member_ttl,lease_ttl=c.poller_lease_ttl,lease_key=c.poller_lease_key,clock=c.coordination_clock})
  end
  if coordinator~=nil then assert(type(coordinator.heartbeat)=="function" and type(coordinator.acquire)=="function" and type(coordinator.renew)=="function" and type(coordinator.release)=="function","coordination must be a coordinator") end
  local self=setmetatable({config=c,routes={},events={},event_filters={},middlewares={},audit_hook=c.audit_hook,metrics=Metrics.new(),life=Life.new(),policy=policy,queue=Queue.new(c.queue_capacity or 1024,c.spool_path,c.dead_letter_path,c.lease_seconds,tonumber(c.dead_letter_max_bytes) or 0,tonumber(c.retry_base_seconds) or 1),webhook_dedup=Dedup.new(tonumber(c.webhook_dedup_capacity) or 100000,dedup_path),coordination=coordinator,transport=nil,scheduler=Scheduler.new(c.scheduler_clock),running=false,ready=false,started_at=os.time(),workers=workers(c),_workers={}},M)
  self.transport=Transport.new(self); return self
end
function M:every(interval, callback)
  self.scheduler:add(interval, callback)
  return self
end
function M:_tick_scheduler()
  local _, errors=self.scheduler:tick(self)
  for _,err in ipairs(errors) do
    self.metrics:inc("scheduler_errors_total")
    self.last_scheduler_error=err
  end
end
function M:audit(event,detail) if type(self.audit_hook)~="function" then return true end; local ok,result=pcall(self.audit_hook,{event=event,detail=detail,at=os.time()}); if not ok then self.metrics:inc("audit_errors_total"); return nil,"audit hook failed" end; if result==false then return nil,"audit hook rejected event" end; return true end
function M:authorize(update)
  local acl=self.config.acl; if acl==nil then return true end; local allowed
  if type(acl)=="function" then local ok,value=pcall(acl,update); if not ok then return nil,"ACL error" end; allowed=value
  elseif type(acl)=="table" then local key=update and (update.message and update.message.chat and update.message.chat.id or update.chat_id); allowed=acl[key] or acl[tostring(key)]
  else return nil,"ACL must be a function or table" end
  if allowed==nil then allowed=false end; if not allowed then return nil,"ACL rejected update" end; return true
end
function M:reload_policy(source)
  local path=self.config.policy_path or self.config.lua_policy_path
  if source~=nil then return self.policy:reload(source) end
  if self.config.policy_source then return self.policy:reload(self.config.policy_source) end
  if path then return self.policy:reload_file(path) end
  self.policy:close(); return true
end
function M:_prepare_update(update)
  if type(update)~="table" then return nil,"invalid update" end
  local original_id=update.update_id
  local transformed,err=self.policy:transform(update)
  if not transformed then self.metrics:inc("policy_errors_total"); return nil,err end
  if original_id~=nil and transformed.update_id~=original_id then
    self.metrics:inc("policy_rejected_total"); return nil,"Lua transform cannot change update_id"
  end
  local middleware,middleware_err=self.policy:before_update(transformed)
  if not middleware then self.metrics:inc("policy_errors_total"); return nil,middleware_err end
  if not middleware.allow then self.metrics:inc("policy_rejected_total"); return nil,middleware.reason~="" and middleware.reason or "Lua middleware rejected update" end
  self.metrics.last_policy_tags=middleware.tags
  local route,route_err=self.policy:route(transformed)
  if not route then self.metrics:inc("policy_errors_total"); return nil,route_err end
  if not route.allow then self.metrics:inc("policy_rejected_total"); return nil,"Lua route rejected update" end
  local allowed,authorize_err=self.policy:authorize("telegram","telegram.receive",transformed)
  if allowed==nil then self.metrics:inc("policy_errors_total"); return nil,authorize_err end
  if not allowed then self.metrics:inc("policy_rejected_total"); return nil,"Lua authorization rejected update" end
  local rate,rate_err=self.policy:rate(transformed)
  if not rate then self.metrics:inc("policy_errors_total"); return nil,rate_err end
  if not rate.allow then self.metrics:inc("policy_rejected_total"); return nil,"Lua rate policy rejected update" end
  transformed._ll_lua_policy_handler=nil
  if route.handler~="" then transformed._ll_lua_policy_handler=route.handler end
  return transformed,rate
end
-- Hooks run in order before queue admission. A decision may be nil/true,
-- false, or {allow=false, reason="...", tags={...}}. Hook errors fail closed.
function M:use(fn) assert(type(fn)=="function","middleware must be a function"); self.middlewares[#self.middlewares+1]=fn; return self end
function M:middleware(fn) return self:use(fn) end
function M:_admit_update(update,rate_decision)
  local authorized,why=self:authorize(update); self:audit(authorized and "update.authorized" or "update.denied",{update_id=update and update.update_id,reason=why}); if not authorized then self.metrics:inc("acl_rejected_total"); return nil,why end
  for _,fn in ipairs(self.middlewares) do
    local ok,decision=pcall(fn,update)
    if not ok then self.metrics:inc("middleware_errors_total"); return nil,"middleware error" end
    local allow=true; local reason
    if decision==false then allow=false
    elseif type(decision)=="table" then
      if decision.allow~=nil then allow=not not decision.allow end
      if type(decision.reason)=="string" then reason=decision.reason:sub(1,256) end
      if type(decision.tags)=="table" then local tags={}; for i=1,math.min(#decision.tags,16) do local tag=tostring(decision.tags[i]):sub(1,64); if tag~="" then tags[#tags+1]=tag end end; self.metrics.last_middleware_tags=tags end
    end
    if not allow then self.metrics:inc("middleware_rejected_total"); return nil,reason or "middleware rejected update" end
  end
  local rate_allowed,rate_err=self.policy:enforce_rate(rate_decision)
  if rate_allowed==nil then self.metrics:inc("policy_errors_total"); return nil,rate_err end
  if not rate_allowed then self.metrics:inc("policy_rejected_total"); return nil,rate_err end
  return true
end
function M:on_command(name,fn) assert(type(name)=="string" and type(fn)=="function","command expects a name and handler"); name=name:gsub("^/",""); assert(name:match("^[%w_]+$"),"command name must contain only letters, digits, and underscores"); local key="/"..name; assert(self.routes[key]==nil,"duplicate route: "..key); self.routes[key]=fn; return self end
function M:command(name,fn) return self:on_command(name,fn) end
function M:route(pattern,fn) assert(type(pattern)=="string" and pattern~="" and type(fn)=="function","route expects a non-empty pattern and handler"); assert(self.routes[pattern]==nil,"duplicate route: "..pattern); self.routes[pattern]=fn; return self end
function M:on_text(fn) assert(type(fn)=="function","text expects a handler"); assert(self.routes.__text==nil,"duplicate text handler"); self.routes.__text=fn; return self end
function M:text(fn) return self:on_text(fn) end
function M:on_event(name,filter,fn)
  name=event_name(name); assert(type(name)=="string" and name~="","event expects an update name")
  assert(supported_events[name],"unsupported Telegram update event: "..name)
  if type(filter)=="function" and fn==nil then assert(self.events[name]==nil,"duplicate event handler: "..name); self.events[name]=filter; return self end
  assert((type(filter)=="string" or type(filter)=="number") and type(fn)=="function","filtered event expects (name, payload, handler)")
  self.event_filters[#self.event_filters+1]={name=name,payload=tostring(filter),fn=fn}; return self
end
function M:event(name,filter,fn) return self:on_event(name,filter,fn) end
function M:on_callback_query(fn) return self:on_event("callback_query",fn) end
function M:on_inline_query(fn) return self:on_event("inline_query",fn) end
function M:callback_query(fn) return self:on_callback_query(fn) end
function M:inline_query(fn) return self:on_inline_query(fn) end
function M:on_reload(fn) self.life:on_reload(fn); return self end
function M:on_start(fn) self.life:on_start(fn); return self end
function M:on_stop(fn) self.life:on_stop(fn); return self end
function M:reload(candidate)
  local old=self.config; local next_config={}; for k,v in pairs(old) do next_config[k]=v end
  if type(candidate)=="table" then for k,v in pairs(candidate) do next_config[k]=v end end
  self.config=next_config; local ok,err=pcall(function() self:validate() end)
  if not ok then self.config=old; return nil,err end
  local policy_changed=next_config.policy_source~=old.policy_source or next_config.policy_path~=old.policy_path or next_config.lua_policy_path~=old.lua_policy_path
  local prepared,prepare_err
  if policy_changed then
    local prepare_ok
    if next_config.policy_source~=nil then prepare_ok,prepared=pcall(function() return self.policy:prepare(next_config.policy_source) end)
    elseif next_config.policy_path or next_config.lua_policy_path then prepare_ok,prepared=pcall(function() return self.policy:prepare_file(next_config.policy_path or next_config.lua_policy_path) end)
    else prepare_ok=true end
    if not prepare_ok then prepare_err=prepared; self.config=old; return nil,prepare_err end
  end
  local old_workers=self.workers; local old_lease=self.queue.lease_seconds; local old_dlq_limit=self.queue.dead_letter_max_bytes; local old_retry_base=self.queue.retry_base_seconds
  self.workers=workers(self.config); self.queue.lease_seconds=tonumber(self.config.lease_seconds) or self.queue.lease_seconds; self.queue.dead_letter_max_bytes=self.config.dead_letter_max_bytes; self.queue.retry_base_seconds=self.config.retry_base_seconds
  local hook_ok,hook_err=pcall(function() self.life:reload(self) end)
  if not hook_ok then self.config=old; self.workers=old_workers; self.queue.lease_seconds=old_lease; self.queue.dead_letter_max_bytes=old_dlq_limit; self.queue.retry_base_seconds=old_retry_base; return nil,hook_err end
  if policy_changed then
    if prepared then self.policy:install(prepared,prepared.path)
    else self.policy:close() end
  end
  self:audit("config.reloaded",{mode=self.config.mode,workers=self.workers}); return true
end
local function call_mode(self,mode,checked,method,...)
  self.metrics:inc("telegram_requests_total"); method=Api.canonical_method(method); local args={...}; local params=(#args==1 and type(args[1])=="table") and args[1] or Api.positional_params(method,unpack_fn(args))
  return self.transport[mode..(checked and "_checked" or "")](self.transport,method,params)
end
function M:call(method,...) return call_mode(self,"call",false,method,...) end
function M:call_get(method,...) return call_mode(self,"call_get",false,method,...) end
function M:call_form(method,...) return call_mode(self,"call_form",false,method,...) end
function M:call_checked(method,...) return call_mode(self,"call",true,method,...) end
function M:call_get_checked(method,...) return call_mode(self,"call_get",true,method,...) end
function M:call_form_checked(method,...) return call_mode(self,"call_form",true,method,...) end
function M:short(method,...)
  local target=Api.canonical_method(method); local args={...}
  if target=="sendMessage" and type(args[1])=="string" then return self:send_text(unpack_fn(args)) end
  if target=="sendPhoto" then return self:send_photo(unpack_fn(args)) end
  if target=="sendDocument" then return self:send_document(unpack_fn(args)) end
  if target=="sendLocation" then return self:send_location(unpack_fn(args)) end
  if target=="sendPoll" then return self:send_poll(unpack_fn(args)) end
  if target=="sendMediaGroup" then return self:send_album(args[1],args[2]) end
  if target=="editMessageText" then return self:edit_text(unpack_fn(args)) end
  return self:call(target,unpack_fn(args))
end
function M:send_text(text,...) local p,pin=text_options(text,...); return send_message(self,p,pin) end
function M:send(text,buttons,...)
  local p,pin=text_options(text,...); p.reply_markup=type(buttons)=="table" and buttons.inline_keyboard and buttons or M.keyboard(buttons or {})
  return send_message(self,p,pin)
end
function M:send_photo(caption,path,extra) return self:call("sendPhoto",media_params("photo",caption,path,extra)) end
function M:send_document(caption,path,extra) return self:call("sendDocument",media_params("document",caption,path,extra)) end
function M:send_location(latitude,longitude,extra) if type(latitude)=="table" then return self:call("sendLocation",latitude) end; return self:call("sendLocation",options({latitude=latitude,longitude=longitude},extra)) end
function M:edit_text(text,chat_id,message_id,extra)
  if type(text)=="table" then return self:call("editMessageText",text) end
  if tonumber(chat_id) and tonumber(message_id) and tonumber(chat_id)>0 and tonumber(message_id)>0 and tonumber(message_id)>tonumber(chat_id) then chat_id,message_id=message_id,chat_id end
  local p=styled_text(text,extra); p.chat_id=chat_id; p.message_id=message_id; return self:call("editMessageText",p)
end
local function poll_modifier(p,value)
  if type(value)~="string" then error("poll modifiers must be strings or an option table",3) end
  local mode=value:upper()
  if mode=="HTML" or mode=="MARKDOWN" or mode=="MARKDOWNV2" then
    assert(p.question_parse_mode==nil,"duplicate poll parse mode modifier")
    p.question_parse_mode=mode=="MARKDOWN" and "Markdown" or mode=="MARKDOWNV2" and "MarkdownV2" or "HTML"
  elseif mode=="MUTE" or mode=="SILENT" or mode=="QUIET" then
    assert(p.disable_notification==nil,"duplicate poll notification modifier")
    p.disable_notification=true
  elseif mode=="UNMUTE" or mode=="NOTIFY" then
    assert(p.disable_notification==nil,"duplicate poll notification modifier")
    p.disable_notification=false
  else error("unknown poll modifier: "..value,3) end
end
function M:send_poll(question,choices,...)
  local modifiers={...}
  if type(question)=="table" then
    local p=question
    for _,value in ipairs(modifiers) do if type(value)=="table" then options(p,value) else poll_modifier(p,value) end end
    return self:call("sendPoll",p)
  end
  if type(choices)=="table" and choices.options then
    local supplied=choices; choices=supplied.options; table.insert(modifiers,1,supplied)
  end
  assert(type(choices)=="table" and #choices>=2,"poll requires at least two options")
  local p=options({question=question,options=choices},type(modifiers[1])=="table" and table.remove(modifiers,1) or nil)
  for _,value in ipairs(modifiers) do poll_modifier(p,value) end
  return self:call("sendPoll",p)
end
function M.keyboard(buttons)
  local rows={}; for _,b in ipairs(buttons or {}) do
    if type(b)=="string" then local label,data=b:match("^(.-):(.+)$"); assert(label,"keyboard button must be {label, callback_data} or 'label:data'"); b={text=label,callback_data=data} end
    rows[#rows+1]=b
  end
  return {inline_keyboard={rows}}
end
function M:send_keyboard(text,buttons,...)
  local p,pin=text_options(text,...); p.reply_markup=type(buttons)=="table" and buttons.inline_keyboard and buttons or M.keyboard(buttons); return send_message(self,p,pin)
end
function M:send_album(media,extra) assert(type(media)=="table","album expects typed media entries"); return self:call("sendMediaGroup",options({media=media},extra)) end
function M:send_pinned(text,modifiers,extra)
  local p=text_options(text,modifiers,extra); return send_message(self,p,true)
end
local expand_placeholders, route_context
local function context_for(app,update,msg)
  local source=msg or (update.callback_query and update.callback_query.message); local chat_id=source and source.chat and source.chat.id
  if not chat_id and update.inline_query and update.inline_query.from then chat_id=update.inline_query.from.id end
  local text=(msg and msg.text) or (update.callback_query and update.callback_query.data) or (update.inline_query and update.inline_query.query) or ""
  local ctx=setmetatable({app=app,update=update,text=text,chat_id=chat_id,message=msg,user=(msg and msg.from) or (update.callback_query and update.callback_query.from) or (update.inline_query and update.inline_query.from)},{__index=function(c,key)
    if key=="reply" or key=="send_message" or key=="sendMessage" then return function(_,value,...) local p,pin=text_options(value,...); p.chat_id=p.chat_id or c.chat_id; p=expand_placeholders(p,c.update_values or route_context(update,msg)); return send_message(c.app,p,pin) end end
    if key=="send" then return function(_,value,buttons,...) local p,pin=text_options(value,...); p.reply_markup=type(buttons)=="table" and buttons.inline_keyboard and buttons or M.keyboard(buttons or {}); p.chat_id=p.chat_id or c.chat_id; p=expand_placeholders(p,c.update_values or route_context(update,msg)); return send_message(c.app,p,pin) end end
    if key=="photo" or key=="send_photo" then return function(_,caption,path,extra) local p=media_params("photo",caption,path,extra); p.chat_id=p.chat_id or c.chat_id; p=expand_placeholders(p,c.update_values or route_context(update,msg)); return c.app:call("sendPhoto",p) end end
    if key=="document" or key=="send_document" then return function(_,caption,path,extra) local p=media_params("document",caption,path,extra); p.chat_id=p.chat_id or c.chat_id; p=expand_placeholders(p,c.update_values or route_context(update,msg)); return c.app:call("sendDocument",p) end end
    if key=="location" or key=="send_location" then return function(_,lat,lng,extra) local p=type(lat)=="table" and lat or options({latitude=lat,longitude=lng},extra); p.chat_id=p.chat_id or c.chat_id; return c.app:call("sendLocation",p) end end
    if key=="poll" or key=="send_poll" then return function(_,question,choices,...)
      local args={...}; local p=type(question)=="table" and question or {question=question,options=choices}
      p.chat_id=p.chat_id or c.chat_id
      for _,value in ipairs(args) do if type(value)=="table" then options(p,value) else poll_modifier(p,value) end end
      return c.app:call("sendPoll",p)
    end end
    if key=="keyboard" then return function(_,text,buttons,...) local p,pin=text_options(text,...); p.reply_markup=type(buttons)=="table" and buttons.inline_keyboard and buttons or M.keyboard(buttons); p.chat_id=p.chat_id or c.chat_id; return send_message(c.app,p,pin) end end
    if key=="edit_text" then return function(_,text,chat,message,extra) if type(text)=="table" then return c.app:call("editMessageText",text) end; local p=styled_text(text,extra); p.chat_id=chat or c.chat_id; p.message_id=message or (c.message and c.message.message_id); return c.app:call("editMessageText",p) end end
    if key=="pin" or key=="send_pinned" then return function(_,text,mods,extra) local p=text_options(text,mods,extra); p.chat_id=p.chat_id or c.chat_id; return send_message(c.app,p,true) end end
    if key=="forward" or key=="copy" then return function(_,params) params=params or {}; params.chat_id=params.chat_id or c.chat_id; params.from_chat_id=params.from_chat_id or c.chat_id; params.message_id=params.message_id or (c.message and c.message.message_id); params=expand_placeholders(params,c.update_values or route_context(update,msg)); return c.app:call(key=="forward" and "forwardMessage" or "copyMessage",params) end end
    if key=="callback_query" then return function(_,text,alert) local q=update.callback_query or {}; local p=type(text)=="table" and text or {callback_query_id=q.id,text=text,show_alert=alert==true or alert=="alert"}; return c.app:call("answerCallbackQuery",expand_placeholders(p,c.update_values or route_context(update,msg))) end end
    if key=="inline_query" then return function(_,results,extra) local q=update.inline_query or {}; local p=type(results)=="table" and results.results and results or {inline_query_id=q.id,results=results or {}}; if type(extra)=="table" then options(p,extra) end; return c.app:call("answerInlineQuery",expand_placeholders(p,c.update_values or route_context(update,msg))) end end
    if key=="album" then return function(_,media,extra) local p=options({media=media,chat_id=c.chat_id},extra); return c.app:call("sendMediaGroup",expand_placeholders(p,c.update_values or route_context(update,msg))) end end
    local method=short_methods[key] or key
    if method:match("^[a-z][A-Za-z0-9_]*$") then return function(_,params) params=params or {}; if params.chat_id==nil then params.chat_id=c.chat_id end; return c.app:call(method,expand_placeholders(params,c.update_values or route_context(update,msg))) end end
  end})
  ctx.update_values=route_context(update,msg)
  if not msg and not update.callback_query and not update.inline_query and ctx.update_values.text~=nil then ctx.text=ctx.update_values.text end
  for key,value in pairs(ctx.update_values) do if rawget(ctx,key)==nil then rawset(ctx,key,value) end end
  function ctx:call(method,params) params=params or {}; if params.chat_id==nil then params.chat_id=self.chat_id end; params=expand_placeholders(params,self.update_values or route_context(update,msg)); return self.app:call(method,params) end; return ctx
end
route_context=function(update,msg)
  local values={}; local q=update.callback_query; local inline=update.inline_query
  local kind, event
  local event_names={"message","edited_message","channel_post","edited_channel_post","business_message","edited_business_message","deleted_business_messages","callback_query","inline_query","chosen_inline_result","shipping_query","pre_checkout_query","my_chat_member","chat_member","chat_join_request","poll","poll_answer","message_reaction","message_reaction_count","chat_boost","removed_chat_boost","business_connection","purchased_paid_media","guest_message","widget_query","shared_widget_query","managed_bot","subscription","stopped_message_generation"}
  for _,name in ipairs(event_names) do if type(update[name])=="table" then kind,event=name,update[name]; break end end
  if update.update_id~=nil then values.update_id=update.update_id end
  local function put(key,value) if value~=nil and type(value)~="table" then values[key]=value end end
  if event then
    for _,key in ipairs({"id","user_id","chat_id","message_id","invoice_payload","data","query"}) do put(key,event[key]) end
    if event.id~=nil then values.event_id=event.id; values[kind.."_id"]=event.id end
    for _,key in ipairs({"from","user","chat","message"}) do
      local nested=event[key]
      if type(nested)=="table" then
        if key=="from" or key=="user" then put("user_id",nested.id)
        elseif key=="chat" then put("chat_id",nested.id)
        elseif key=="message" then
          put("message_id",nested.message_id)
          if type(nested.chat)=="table" then put("chat_id",nested.chat.id) end
        end
      end
    end
  end
  if msg then put("text",msg.text) elseif q then put("text",q.data) elseif inline then put("text",inline.query)
  else for _,key in ipairs({"data","query","id","user_id","chat_id","invoice_payload"}) do if values[key]~=nil then values.text=values[key]; break end end end
  if q then put("callback_query_id",q.id) end
  if inline then put("inline_query_id",inline.id) end
  if update.shipping_query then put("shipping_query_id",update.shipping_query.id) end
  if update.pre_checkout_query then put("pre_checkout_query_id",update.pre_checkout_query.id) end
  values._update=update
  return values
end
local function placeholder_value(values,key)
  local direct=values[key]; if direct~=nil then return direct end
  local current=values._update
  for part in key:gmatch("[^%.]+") do
    if type(current)~="table" then return nil end
    current=current[part]
    if current==nil and tonumber(part) then current=current[tonumber(part)] end
  end
  return current
end
expand_placeholders=function(value,values)
  if type(value)=="string" then return (value:gsub("{([%w_%.]+)}",function(k) local v=placeholder_value(values,k); assert(v~=nil,"placeholder {"..k.."} is unavailable for this update"); return tostring(v) end))
  elseif type(value)=="table" then for k,v in pairs(value) do value[k]=expand_placeholders(v,values) end end
  return value
end
function M:dispatch(update)
  if type(update)~="table" then return nil,"invalid update" end
  local msg=update.message or update.edited_message or update.channel_post or update.edited_channel_post or update.business_message or update.edited_business_message; local fn
  local names={"message","edited_message","channel_post","edited_channel_post","business_message","edited_business_message","deleted_business_messages","callback_query","inline_query","chosen_inline_result","shipping_query","pre_checkout_query","my_chat_member","chat_member","chat_join_request","poll","poll_answer","message_reaction","message_reaction_count","chat_boost","removed_chat_boost","business_connection","purchased_paid_media","guest_message","widget_query","shared_widget_query","managed_bot","subscription","stopped_message_generation"}
  for _,name in ipairs(names) do if update[name] then local payload=update[name]; for _,entry in ipairs(self.event_filters) do if entry.name==name then local value=payload.data or payload.query or payload.id or payload.user_id or payload.chat_id or payload.invoice_payload; if value~=nil and tostring(value)==entry.payload then fn=entry.fn; break end end end; if fn then break end end end
  if not fn then
    local policy_handler=update._ll_lua_policy_handler
    if type(policy_handler)=="string" and policy_handler~="" then fn=self.routes[policy_handler] or self.routes["/"..policy_handler] or self.events[policy_handler] end
    if not fn then
      if update.callback_query then fn=self.events.callback_query elseif update.inline_query then fn=self.events.inline_query elseif msg and msg.text and msg.text:sub(1,1)=="/" then local command=msg.text:match("^([^%s]+)"); command=command and command:gsub("@[%w_]+$",""); fn=self.routes[command] end
    end
  end
  if not fn and msg and msg.text then
    fn=self.routes[msg.text]
    if not fn and msg.text:sub(1,1)~="/" then fn=self.routes.__text end
  end
  if not fn then
    local event_names={"message","edited_message","channel_post","edited_channel_post","business_message","edited_business_message","deleted_business_messages","callback_query","inline_query","chosen_inline_result","shipping_query","pre_checkout_query","my_chat_member","chat_member","chat_join_request","poll","poll_answer","message_reaction","message_reaction_count","chat_boost","removed_chat_boost","business_connection","purchased_paid_media","guest_message","widget_query","shared_widget_query","managed_bot","subscription","stopped_message_generation"}
    for _,name in ipairs(event_names) do if update[name] and self.events[name] then fn=self.events[name]; break end end
  end
  if not fn then return true end; local ctx=context_for(self,update,msg); ctx.update_values=route_context(update,msg); fn(ctx); self.metrics:inc("updates_handled_total"); return true
end
function M:process_one()
  local u,token=self.queue:pop(); if not u then return false end
  local ok,err=pcall(function() self:dispatch(u) end)
  if ok then self.queue:ack(token); self.metrics:inc("updates_acked_total") else local result=self.queue:fail(u,err,self.config.max_retries,token); if result=="dlq" then self.metrics:inc("updates_dead_lettered_total") else self.metrics:inc("updates_retried_total") end end
  return true
end
local function worker_loop(app)
  while true do
    local u,token=app.queue:pop()
    if not u then
      coroutine.yield("idle")
    else
      local ok,err=pcall(function() app:dispatch(u) end)
      if ok then app.queue:ack(token); app.metrics:inc("updates_acked_total") else local result=app.queue:fail(u,err,app.config.max_retries,token); if result=="dlq" then app.metrics:inc("updates_dead_lettered_total") else app.metrics:inc("updates_retried_total") end end
      coroutine.yield("processed")
    end
  end
end
function M:_ensure_workers()
  for i=#self._workers+1,self.workers do self._workers[i]={co=coroutine.create(worker_loop),state="new"}; end
  while #self._workers>self.workers do self._workers[#self._workers]=nil end
end
function M:_step_worker(w)
  if coroutine.status(w.co)=="dead" then return false end
  local ok,state=coroutine.resume(w.co,self)
  if not ok then w.state="failed"; self.metrics:inc("worker_errors_total"); w.co=coroutine.create(worker_loop); return false end
  w.state=state or "running"; return state=="processed"
end
function M:drain()
  self.queue:reclaim_expired(); self:_ensure_workers(); local n=0
  for _,w in ipairs(self._workers) do if self:_step_worker(w) then n=n+1 end end
  return n
end
function M:health() local active=0; for _,w in ipairs(self._workers) do if w.state~="idle" then active=active+1 end end; return {healthy=not self.transport.closed,ready=self.ready,queue_depth=self.queue:depth(),workers=self.workers,active_workers=active} end
function M:metrics_text()
  local function file_bytes(path) if type(path)~="string" or path=="" then return 0 end; local f=io.open(path,"rb"); if not f then return 0 end; local n=f:seek("end") or 0; f:close(); return n end
  self.metrics:set("queue_depth",self.queue:depth()); self.metrics:set("queue_inflight",self.queue:inflight())
  self.metrics:set("queue_spool_bytes",file_bytes(self.queue.spool)); self.metrics:set("queue_durable",self.queue.spool and 1 or 0)
  self.metrics:set("dead_letter_bytes",file_bytes(self.queue.dlq)); self.metrics:set("workers",self.workers)
  self.metrics:set("uptime_seconds",math.max(0,os.time()-(self.started_at or os.time())))
  return self.metrics:text()
end
local function shared_key(update)
  local message=update and (update.message or update.edited_message or update.channel_post or update.edited_channel_post)
  local chat_id=update and update.chat_id or message and message.chat and message.chat.id
  if not chat_id and update and update.callback_query and update.callback_query.message then
    local chat=update.callback_query.message.chat; chat_id=chat and chat.id
  end
  if not chat_id and update and update.inline_query and update.inline_query.from then chat_id=update.inline_query.from.id end
  if chat_id~=nil then return tostring(chat_id) end
  if update and update.update_id~=nil then return tostring(update.update_id) end
  return nil
end
function M:_push_prepared(update)
  if self.config.shared_queue~=true then return self.queue:push(update) end
  if not self.coordination then return nil,"shared_queue requires a coordination backend" end
  local key
  if type(self.config.shared_queue_key)=="function" then
    local ok,value=pcall(self.config.shared_queue_key,update)
    if not ok then return nil,"shared queue key callback failed" end
    if value~=nil then key=tostring(value) end
  else key=shared_key(update) end
  if not key or key=="" then return nil,"shared queue routing key is required" end
  local owner,owner_err=self.coordination:owner(key)
  if not owner then return nil,owner_err or "no healthy coordination members" end
  if owner.id==self.coordination.node_id then return self.queue:push(update) end
  return self.coordination:enqueue(owner.id,update)
end
function M:_drain_shared_queue()
  if self.config.shared_queue~=true then return 0 end
  if not self.coordination then return nil,"shared_queue requires a coordination backend" end
  local available=self.queue.cap-self.queue:depth()
  if available<=0 then return 0 end
  local claim,err=self.coordination:claim(self.coordination.node_id,nil,self.config.shared_queue_claim_ttl,available)
  if not claim then if err=="queue empty" then return 0 end; return nil,err or "shared queue claim failed" end
  for _,item in ipairs(claim.items) do
    local pushed,push_err=self.queue:push(item)
    if not pushed then self.coordination:release_claim(claim.token); return nil,"shared queue local admission failed: "..tostring(push_err) end
  end
  local acked,ack_err=self.coordination:ack_claim(claim.token)
  if not acked then return nil,"shared queue acknowledgement failed: "..tostring(ack_err) end
  return #claim.items
end
function M:enqueue(u) local prepared,rate_decision=self:_prepare_update(u); if not prepared then self.metrics:inc("updates_rejected_total"); return nil,rate_decision end; local allowed,why=self:_admit_update(prepared,rate_decision); if not allowed then self.metrics:inc("updates_rejected_total"); return nil,why end; local ok,e=self:_push_prepared(prepared); if ok then self.metrics:inc("updates_enqueued_total") else self.metrics:inc("updates_rejected_total") end; return ok,e end
function M:accept_webhook_update(u)
  local id=type(u)=="table" and u.update_id
  if type(id)~="number" or id<0 or id%1~=0 then return nil,"invalid update_id" end
  local reserved,committed=self.webhook_dedup:reserve(id)
  if reserved==nil then return nil,committed end
  if not reserved then return nil,"update enqueue in progress" end
  if committed then self.metrics:inc("webhook_duplicates_total"); return true,"duplicate" end
  -- The durable queue itself covers the crash window after queue append but
  -- before the dedup ledger is atomically replaced.
  if self.queue:has_update(id) then
    local saved,err=self.webhook_dedup:commit(id)
    if not saved then self.webhook_dedup:forget(id); return nil,err end
    self.metrics:inc("webhook_duplicates_total"); return true,"duplicate"
  end
  local accepted,err=self:enqueue(u)
  if not accepted then self.webhook_dedup:forget(id); return nil,err end
  local saved,save_err=self.webhook_dedup:commit(id)
  if not saved then self.webhook_dedup:forget(id); return nil,save_err end
  return true,"accepted"
end
function M:validate()
  local mode=self.config.mode or "polling"; assert(mode=="polling" or mode=="webhook","mode must be polling or webhook")
  if self.config.listen_port~=nil then local port=tonumber(self.config.listen_port); assert(port and port>=1 and port<=65535 and port%1==0,"listen_port must be an integer from 1 to 65535"); self.config.listen_port=port end
  local function integer(name,value,min,max,default)
    if value==nil then self.config[name]=default; return default end
    local n=tonumber(value); assert(n and n%1==0 and n>=min and (not max or n<=max),name.." must be an integer from "..min..(max and (" to "..max) or "")); self.config[name]=n; return n
  end
  integer("queue_capacity",self.config.queue_capacity,1,nil,1024)
  integer("webhook_dedup_capacity",self.config.webhook_dedup_capacity,1,nil,100000)
  integer("workers",self.config.workers,1,9,9)
  integer("poll_limit",self.config.poll_limit,1,100,100)
  integer("poll_timeout",self.config.poll_timeout,0,60,25)
  local backoff_min=tonumber(self.config.poll_backoff_min or 1)
  local backoff_max=tonumber(self.config.poll_backoff_max or 30)
  assert(backoff_min and backoff_min>0,"poll_backoff_min must be greater than zero")
  assert(backoff_max and backoff_max>=backoff_min,"poll_backoff_max must be at least poll_backoff_min")
  self.config.poll_backoff_min=backoff_min; self.config.poll_backoff_max=backoff_max
  integer("max_retries",self.config.max_retries,0,100,8)
  integer("retry_base_seconds",self.config.retry_base_seconds,0,nil,1)
  integer("api_retry_max_retries",self.config.api_retry_max_retries,0,5,2)
  integer("api_retry_max_delay_seconds",self.config.api_retry_max_delay_seconds,1,300,30)
  integer("dead_letter_max_bytes",self.config.dead_letter_max_bytes,0,nil,0)
  integer("request_rate_limit",self.config.request_rate_limit,0,nil,0)
  local rate_window=tonumber(self.config.request_rate_window or 1)
  assert(rate_window and rate_window>0,"request_rate_window must be greater than zero")
  self.config.request_rate_window=rate_window
  integer("max_body_bytes",self.config.max_body_bytes,1,16777216,1048576)
  local path=self.config.webhook_path or "/telegram/webhook"
  assert(type(path)=="string" and path:sub(1,1)=="/" and not path:find("%s") and not path:find("%?"),"webhook_path must be an absolute path without whitespace or query")
  self.config.webhook_path=path
  if self.config.webhook_secret~=nil then assert(type(self.config.webhook_secret)=="string" and #self.config.webhook_secret>=1 and #self.config.webhook_secret<=256 and self.config.webhook_secret:match("^[%w_-]+$"),"webhook_secret must contain 1..256 letters, digits, '_' or '-'") end
  if self.config.poller_lease_key~=nil then
    assert(type(self.config.poller_lease_key)=="string" and self.config.poller_lease_key~="","poller_lease_key must be a non-empty string")
    assert(self.coordination~=nil,"poller_lease_key requires a coordination backend")
    assert(self.config.mode==nil or self.config.mode=="polling","poller_lease_key is only valid in polling mode")
    local ttl=tonumber(self.config.poller_lease_ttl or 60)
    assert(ttl and ttl>self.config.poll_timeout,"poller_lease_ttl must exceed poll_timeout")
  end
  if self.config.shared_queue~=nil then
    assert(self.config.shared_queue==true,"shared_queue must be explicitly true when enabled")
    assert(self.coordination~=nil,"shared_queue requires a coordination backend")
    assert(not (self.config.mode=="polling" and self.config.spool_path),
      "shared_queue cannot use polling with a local durable spool; poll offset and remote admission are not atomic")
  end
  self.queue.dead_letter_max_bytes=self.config.dead_letter_max_bytes
  self.queue.retry_base_seconds=self.config.retry_base_seconds
  return true
end
function M:_coordination_start()
  if self.config.shared_queue==true and not self.coordination then return nil,"shared_queue requires a coordination backend" end
  if self.config.shared_queue==true and self.config.mode=="polling" and self.config.spool_path then
    return nil,"shared_queue cannot use polling with a local durable spool; poll offset and remote admission are not atomic"
  end
  if not self.coordination then return true end
  local ok,err=self.coordination:heartbeat()
  if not ok then return nil,"coordination heartbeat failed: "..tostring(err) end
  if self.config.poller_lease_key then
    if self.config.mode~=nil and self.config.mode~="polling" then return nil,"poller lease is only valid in polling mode" end
    local poll_timeout=tonumber(self.config.poll_timeout) or 25
    local ttl=tonumber(self.config.poller_lease_ttl) or self.coordination.lease_ttl or 60
    if ttl<=poll_timeout then return nil,"poller lease ttl must exceed poll timeout" end
    ok,err=self.coordination:acquire(self.config.poller_lease_key,nil,ttl)
    if not ok then return nil,"poller lease unavailable: "..tostring(err) end
  end
  return true
end
function M:_coordination_tick()
  if not self.coordination then return true end
  local ok,err=self.coordination:heartbeat()
  if not ok then return nil,"coordination heartbeat failed: "..tostring(err) end
  if self.config.poller_lease_key then
    ok,err=self.coordination:renew(nil,self.config.poller_lease_ttl)
    if not ok then return nil,"poller lease lost: "..tostring(err) end
  end
  return true
end
function M:_coordination_release()
  if not self.coordination or not self.config.poller_lease_key then return true end
  return self.coordination:release()
end
function M:run()
  local coordinated,coordination_err=self:_coordination_start()
  if not coordinated then return nil,coordination_err end
  local ok,result,err=pcall(function()
    self.life:start(self); self.scheduler:start(); self.running=true; self.ready=true; self:_ensure_workers()
    if self.config.mode=="polling" then return self:run_polling()
    else return self:run_webhook() end
  end)
  self.scheduler:stop()
  if not ok then self.running=false; self.ready=false; error(result,0) end
  return result,err
end
function M:start() return self:run() end
function M:run_polling()
  -- Persisted offsets are used only alongside a persistent queue. Checkpoint
  -- after enqueue so accepted updates are recoverable before Telegram is acked.
  local offset_store=require("ll-lua.offset")
  local offset_path=self.config.poll_offset_path
  if offset_path==nil and self.config.spool_path then offset_path=self.config.spool_path..".offset" end
  local persist_offset=type(self.config.spool_path)=="string" and self.config.spool_path~="" and type(offset_path)=="string" and offset_path~=""
  local offset=persist_offset and ((self.queue.poll_offset or 0)>0 and self.queue.poll_offset or offset_store.load(offset_path)) or 0
  local retry_delay=tonumber(self.config.poll_backoff_min) or 1
  local retry_max=tonumber(self.config.poll_backoff_max) or 30
  while self.running do
    self:_tick_scheduler()
    local coordinated,coordination_err=self:_coordination_tick()
    if not coordinated then self.running=false; self.ready=false; return nil,coordination_err end
    local shared,shared_err=self:_drain_shared_queue()
    if not shared then self.running=false; self.ready=false; return nil,"shared queue drain failed: "..tostring(shared_err) end
    self:drain()
    local ok,updates=pcall(function() return self.transport:poll(offset,self.config.poll_limit or 100,self.config.poll_timeout or 25) end)
    if ok then
      retry_delay=tonumber(self.config.poll_backoff_min) or 1
      for _,u in ipairs(updates) do
        local duplicate=self.queue:has_update(u.update_id)
        local accepted=true
        if persist_offset then
          local journal_update=u
          if duplicate then journal_update=nil
          else
            local prepared,rate_decision=self:_prepare_update(u)
            if not prepared then self.metrics:inc("updates_rejected_total"); journal_update=nil
            else
              journal_update=prepared
              local admitted=self:_admit_update(prepared,rate_decision)
              if not admitted then self.metrics:inc("updates_rejected_total"); journal_update=nil end
            end
          end
          accepted=self.queue:push_poll(journal_update,(u.update_id or 0)+1)
          if accepted and journal_update then self.metrics:inc("updates_enqueued_total") end
        elseif not duplicate then accepted=self:enqueue(u) end
        if accepted then
          local next_offset=math.max(offset,(u.update_id or 0)+1)
          offset=next_offset
        else break end
      end
    else
      self.metrics:inc("poll_errors_total")
      if self.running then poll_sleep(retry_delay); retry_delay=math.min(retry_max,retry_delay*2) end
    end
    self:drain()
    self:_tick_scheduler()
  end
  return true
end
local function response(c,code,body,ctype) body=body or ""; c:send("HTTP/1.1 "..code.."\r\nContent-Type: "..(ctype or "text/plain").."\r\nContent-Length: "..#body.."\r\nConnection: close\r\n\r\n"..body); c:close() end
function M:run_webhook()
  local ok,socket=pcall(require,"socket"); assert(ok,"webhook mode requires LuaSocket")
  local srv=assert(socket.bind(self.config.listen_host or "127.0.0.1",self.config.listen_port or 8080)); srv:settimeout(0.5)
  while self.running do
    self:_tick_scheduler()
    local coordinated,coordination_err=self:_coordination_tick()
    if not coordinated then self.running=false; self.ready=false; srv:close(); return nil,coordination_err end
    local shared,shared_err=self:_drain_shared_queue()
    if not shared then self.running=false; self.ready=false; srv:close(); return nil,"shared queue drain failed: "..tostring(shared_err) end
    self:drain(); local c=srv:accept()
    if c then
      c:settimeout(5); local req=c:receive("*l"); local method,path="",""; if req then method,path=req:match("^(%S+)%s+([^%s]+)") end; local headers={}
      while true do local line=c:receive("*l"); if not line or line=="" then break end; local k,v=line:match("^([^:]+):%s*(.*)"); if k then headers[k:lower()]=v end end
      local max=self.config.max_body_bytes or 1048576; local length=tonumber(headers["content-length"] or "0")
      if path=="/healthz" and method=="GET" then response(c,200,json.encode(self:health()),"application/json")
      elseif path=="/readyz" and method=="GET" then local h=self:health(); response(c,h.ready and 200 or 503,json.encode(h),"application/json")
      elseif path=="/metrics" and method=="GET" then response(c,200,self:metrics_text(),"text/plain; version=0.0.4")
      elseif method~="POST" or path~=(self.config.webhook_path or "/telegram/webhook") then response(c,404,"not found")
      elseif length<0 or length>max then response(c,413,"payload too large")
      elseif self.config.webhook_secret and not ct_equal(headers["x-telegram-bot-api-secret-token"],self.config.webhook_secret) then response(c,403,"forbidden")
      else
        local body=c:receive(length) or ""; local decoded,err=pcall(json.decode,body)
        if not decoded then self.metrics:inc("webhook_malformed_total"); response(c,400,"invalid JSON") else local u=err; local accepted,state=self:accept_webhook_update(u); if accepted then response(c,202,state) elseif state=="invalid update_id" then response(c,400,state) else response(c,503,state or "queue unavailable") end end
      end
    end
  end
  srv:close(); return true
end
function M:stop() self.running=false; self.ready=false; self.scheduler:stop(); self.life:stop(self); while self.queue:depth()+self.queue:inflight()>0 do if self:drain()==0 then break end end; self._workers={}; local released,release_err=self:_coordination_release(); self.transport:close(); if not released then return nil,release_err end; return true end

return M
