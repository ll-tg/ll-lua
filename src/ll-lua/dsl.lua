local ll = require("ll-lua")
local json = require("ll-lua.json")
local api = require("ll-lua.api")
local catalog = require("ll-lua.api_catalog")
local M = {}
local function load_source(source, name, env)
  if _VERSION == "Lua 5.1" then
    local chunk, err = loadstring(source, name)
    if not chunk then return nil, err end
    setfenv(chunk, env)
    return chunk
  end
  return load(source, name, "t", env)
end
local events = {message=true,edited_message=true,channel_post=true,edited_channel_post=true,business_message=true,edited_business_message=true,callback_query=true,inline_query=true,chosen_inline_result=true,shipping_query=true,pre_checkout_query=true,my_chat_member=true,chat_member=true,chat_join_request=true,poll=true,poll_answer=true,message_reaction=true,message_reaction_count=true,chat_boost=true,removed_chat_boost=true,business_connection=true,purchased_paid_media=true,deleted_business_messages=true,guest_message=true,widget_query=true,shared_widget_query=true,managed_bot=true,subscription=true,stopped_message_generation=true}
local preferred = {
  sendMessage={"text","parse_mode","disable_notification"}, sendPhoto={"photo","caption"}, sendDocument={"document","caption"}, sendAudio={"audio","caption"}, sendVideo={"video","caption"}, sendAnimation={"animation","caption"}, sendVoice={"voice","caption"}, sendPoll={"question","options"}, sendLocation={"latitude","longitude"}, editMessageLiveLocation={"latitude","longitude"}, editMessageText={"text","chat_id","message_id"}, editMessageCaption={"caption","chat_id","message_id"}, editMessageReplyMarkup={"chat_id","message_id","reply_markup"}, forwardMessage={"chat_id","from_chat_id","message_id"}, copyMessage={"chat_id","from_chat_id","message_id"}, answerCallbackQuery={"callback_query_id","text"}, answerInlineQuery={"inline_query_id","results"}, pinChatMessage={"chat_id","message_id"}
}
local function fail(line, msg) error(("DSL line %d: %s"):format(line,msg),0) end
local function split_top(s, separators)
  local out,buf={},{}; local quote,esc=nil,false; local stack={}; local i=1
  while i<=#s do local c=s:sub(i,i)
    if quote then buf[#buf+1]=c; if esc then esc=false elseif c=="\\" then esc=true elseif c==quote then quote=nil end
    elseif c=='"' or c=="'" then quote=c; buf[#buf+1]=c
    elseif c=="[" or c=="{" or c=="(" then stack[#stack+1]=c; buf[#buf+1]=c
    elseif c=="]" or c=="}" or c==")" then local want=({["]"]="[",["}"]="{",[")"]="("})[c]; if stack[#stack]~=want then return nil end; stack[#stack]=nil; buf[#buf+1]=c
    elseif #stack==0 and separators[c] then out[#out+1]=table.concat(buf):match("^%s*(.-)%s*$"); buf={}
    elseif #stack==0 and c:match("%s") then
      local rest=s:sub(i):match("^%s*(.*)$") or ""; local first=rest:sub(1,1)
      if #buf>0 and not (table.concat(buf):match("=$") or first=="=") then out[#out+1]=table.concat(buf):match("^%s*(.-)%s*$"); buf={} else buf[#buf+1]=c end
    else buf[#buf+1]=c end
    i=i+1
  end
  if quote or #stack>0 then return nil end
  local tail=table.concat(buf):match("^%s*(.-)%s*$"); if tail~="" then out[#out+1]=tail end
  return out
end
local function quoted(s,line)
  if type(s)~="string" or s:sub(1,1)~='"' or s:sub(-1)~='"' or #s<2 then fail(line,"malformed quoted string") end
  local inner=s:sub(2,-2); local out={}; local esc=false
  for i=1,#inner do local c=inner:sub(i,i); if esc then out[#out+1]="\\"..c; esc=false elseif c=="\\" then esc=true elseif c=="\n" then out[#out+1]="\\n" elseif c=="\r" then out[#out+1]="\\r" else out[#out+1]=c end end
  if esc then fail(line,"malformed quoted string escape") end
  local ok,v=pcall(json.decode,'"'..table.concat(out)..'"'); if not ok then fail(line,"malformed quoted string") end; if type(v)~="string" then fail(line,"expected quoted string") end; return v
end
local function parse_value(s,line)
  s=s:match("^%s*(.-)%s*$")
  if s:sub(1,1)=="'" then fail(line,"only double-quoted strings are canonical") end
  if s:sub(1,1)=='"' then if s:sub(-1)~='"' or #s<2 then fail(line,"malformed quoted string") end; return quoted(s,line) end
  if s:sub(1,1)=="[" or s:sub(1,1)=="{" then local ok,v=pcall(json.decode,s); if not ok then fail(line,"malformed JSON value") end; return v end
  if s=="true" then return true elseif s=="false" then return false elseif s=="null" then return json.null or nil end
  if s:match("^[%a_][%w_]*=") then fail(line,"named API parameter assignments are not canonical; use positional values") end
  if s:match("^[%a_][%w_]*%s*%(") then fail(line,"API method-call wrappers are not canonical; use the method-free route") end
  local n=tonumber(s); if n then return n end
  if s=="" or s:find("%s") then fail(line,"malformed positional value: "..s) end
  return s
end
local function profile(method)
  local s=catalog.methods[method]; if not s then return nil end
  local out={}; local has={}
  local function add(p) if p~="chat_id" and not has[p] then for _,known in ipairs(s.params) do if known==p then out[#out+1]=p; has[p]=true; return end end end end
  for _,p in ipairs(preferred[method] or {}) do add(p) end
  for _,p in ipairs(s.required) do add(p) end
  if #out==0 and #s.required>0 then out[1]=s.required[1] end
  for _,p in ipairs(s.params) do add(p) end
  return out
end
local function has_parameter(method,name)
  local schema=catalog.methods[method]
  if not schema then return false end
  for _,parameter in ipairs(schema.params) do if parameter==name then return true end end
  return false
end
local function poll_modifier(value)
  if type(value)~="string" then return nil end
  local word=value:lower()
  if word=="html" or word=="markdown" or word=="markdownv2" then
    local name=has_parameter("sendPoll","parse_mode") and "parse_mode" or has_parameter("sendPoll","question_parse_mode") and "question_parse_mode" or nil
    if not name then return nil end
    return name,word=="html" and "HTML" or word=="markdown" and "Markdown" or "MarkdownV2"
  elseif word=="mute" or word=="silent" or word=="quiet" then
    if has_parameter("sendPoll","disable_notification") then return "disable_notification",true end
  elseif word=="unmute" or word=="notify" then
    if has_parameter("sendPoll","disable_notification") then return "disable_notification",false end
  end
  return nil
end
local function route_method(pattern,line)
  if pattern=="callback_query" or pattern:match("^callback_query:") then return "answerCallbackQuery" end
  if pattern=="inline_query" or pattern:match("^inline_query:") then return "answerInlineQuery" end
  local name=pattern:match("^/(.+)$"); if not name then return nil end
  local aliases={send="sendMessage",pin="sendMessage",photo="sendPhoto",document="sendDocument",location="sendLocation",edit="editMessageText",poll="sendPoll",album="sendMediaGroup",reply="sendMessage",forward="forwardMessage",copy="copyMessage",webhook="setWebhook",off="deleteWebhook",ban="banChatMember",count="getChatMemberCount"}
  local method=aliases[name] or catalog.method_to_route[name]
  if not method then fail(line,"unknown API route "..name) end
  return method
end
local function shortcut_value(method,param,v,line)
  if method=="sendPoll" and param=="options" and type(v)=="string" and v:sub(1,1)=="[" then
    local inner=v:sub(2,-2); local xs=split_top(inner,{[","]=true}); local out={}; for _,x in ipairs(xs or {}) do out[#out+1]=parse_value(x,line) end; return out
  end
  if method=="sendMediaGroup" and param=="media" and type(v)=="string" and v:sub(1,1)=="[" then
    local xs=split_top(v:sub(2,-2),{[","]=true}) or {}; local out={}
    for _,x in ipairs(xs) do local k,m=x:match("^%s*(%w+)%s*:%s*(.-)%s*$"); if not k or not ({photo=true,video=true,audio=true,document=true})[k] then fail(line,"invalid album media item") end; out[#out+1]={type=k,media=parse_value(m,line)} end
    if #out<2 or #out>10 then fail(line,"album requires 2–10 entries") end
    local first=out[1].type; for _,item in ipairs(out) do if first=="audio" or first=="document" then if item.type~=first then fail(line,"audio and document albums cannot mix media types") end elseif item.type~="photo" and item.type~="video" then fail(line,"photo/video albums may only mix photos and videos") end end
    return out
  end
  return v
end
local function semantic_validate(method,p,line)
  local target_method=method=="editMessageText" or method=="editMessageCaption" or method=="editMessageReplyMarkup" or method=="editMessageLiveLocation"
  if target_method and not p.chat_id and not p.message_id and not p.inline_message_id then return end
  local deferred={}
  for k,v in pairs(p) do if type(v)=="string" and v:match("^%b{}$") then deferred[k]=v; p[k]=nil end end
  local ok,err=pcall(api.validate_params,method,p)
  for k,v in pairs(deferred) do p[k]=v end
  if not ok then fail(line,"invalid "..method.." argument: "..tostring(err)) end
end
local function inferred(method,args,line)
  local schema=catalog.methods[method]; if not schema then fail(line,"unknown Telegram API method "..method) end
  local names=profile(method); if #args>#names then fail(line,"too many positional arguments for "..method) end
  local p={}
  if method=="sendMessage" and args[1] then
    p.text=args[1]
    for i=2,#args do local v=args[i]; local low=type(v)=="boolean" and tostring(v) or type(v)=="string" and v:lower() or ""
      if low=="html" or low=="markdown" or low=="markdownv2" then if p.parse_mode then fail(line,"duplicate parse mode") end; p.parse_mode=low=="html" and "HTML" or low=="markdown" and "Markdown" or "MarkdownV2"
      elseif low=="mute" or low=="silent" or low=="quiet" or low=="true" then if p.disable_notification~=nil then fail(line,"duplicate notification modifier") end; p.disable_notification=true
      elseif low=="unmute" or low=="notify" or low=="false" then if p.disable_notification~=nil then fail(line,"duplicate notification modifier") end; p.disable_notification=false
      elseif type(v)=="table" then if json.is_array(v) then p.entities=v else p.reply_markup=v end
      else local name=names[i]; if name then p[name]=v end end
    end
  elseif method=="editMessageText" and #args==2 then
    p.text=args[1]; local t=args[2]; if type(t)=="string" and not tonumber(t) and t:sub(1,1)~="-" and t:sub(1,1)~="@" and t~="{chat_id}" then p.inline_message_id=t else p.chat_id=t end
  elseif method=="editMessageText" and #args==3 then
    local a,b=args[2],args[3]; p.text=args[1]
    if type(a)=="string" and (a=="{chat_id}" or a:sub(1,1)=="-" or a:sub(1,1)=="@") then p.chat_id,p.message_id=a,b
    elseif type(b)=="string" and (b=="{chat_id}" or b:sub(1,1)=="-" or b:sub(1,1)=="@") then p.chat_id,p.message_id=b,a
    elseif tonumber(a) and tonumber(b) then if tonumber(a)>tonumber(b) then p.chat_id,p.message_id=a,b else p.chat_id,p.message_id=b,a end
    else p.chat_id,p.message_id=a,b end
  elseif method=="sendPoll" then
    if args[1]~=nil then p.question=args[1] end
    if args[2]~=nil then p.options=shortcut_value(method,"options",args[2],line) end
    for i=3,#args do
      local name,value=poll_modifier(args[i])
      if name then
        if p[name]~=nil then fail(line,"duplicate poll modifier for "..name) end
        p[name]=value
      else
        local next_name
        for j=3,#names do if p[names[j]]==nil then next_name=names[j]; break end end
        if not next_name then fail(line,"too many positional values") end
        p[next_name]=shortcut_value(method,next_name,args[i],line)
      end
    end
  else
    if ({sendPhoto=true,sendDocument=true,sendAudio=true,sendVideo=true,sendAnimation=true,sendVoice=true})[method] and #args>=2 then
      local function media(v) return type(v)=="string" and (v:match("^https?://") or v:match("^file_id:") or v:match("^attach://") or v:match("^[./~]")) end
      if media(args[1]) and not media(args[2]) then fail(line,"media syntax is caption first, then media") end
      local field=({sendPhoto="photo",sendDocument="document",sendAudio="audio",sendVideo="video",sendAnimation="animation",sendVoice="voice"})[method]
      p.caption=args[1]; p[field]=args[2]
    else for i,v in ipairs(args) do local name=names[i]; if not name then fail(line,"too many positional values") end; p[name]=shortcut_value(method,name,v,line) end end
  end
  for _,k in ipairs(schema.required) do if k~="chat_id" and p[k]==nil then fail(line,"missing required parameter "..k.." for "..method) end end
  for k in pairs(p) do local known=false; for _,x in ipairs(schema.params) do if x==k then known=true end end; if not known then fail(line,"unknown parameter "..k.." for "..method) end end
  -- Keep parse/startup validation offline: api.validate_params contains the
  -- bundled, bounded Telegram semantic checks used by the transport. Values
  -- containing placeholders are intentionally deferred until dispatch.
  semantic_validate(method,p,line)
  return p
end
local function modifiers(text,tail,line)
  local p={text=text}; local pin=false
  for _,v in ipairs(tail) do local x=type(v)=="boolean" and tostring(v) or type(v)=="string" and v:lower() or ""
    if x=="pin" then if pin then fail(line,"duplicate pin modifier") end; pin=true
    elseif x=="html" or x=="markdown" or x=="markdownv2" then if p.parse_mode then fail(line,"duplicate parse mode") end; p.parse_mode=x=="html" and "HTML" or x=="markdown" and "Markdown" or "MarkdownV2"
    elseif x=="mute" or x=="silent" or x=="quiet" or x=="true" then if p.disable_notification~=nil then fail(line,"duplicate notification modifier") end; p.disable_notification=true
    elseif x=="unmute" or x=="notify" or x=="false" then if p.disable_notification~=nil then fail(line,"duplicate notification modifier") end; p.disable_notification=false
    else fail(line,"unknown message modifier") end
  end
  return p,pin
end
local function sequence_parts(s,line)
  local out,buf={},{}; local quote,esc=nil,false; local stack={}
  for i=1,#s do local c=s:sub(i,i)
    if quote then buf[#buf+1]=c; if esc then esc=false elseif c=="\\" then esc=true elseif c==quote then quote=nil end
    elseif c=='"' or c=="'" then quote=c; buf[#buf+1]=c
    elseif c=="[" or c=="{" or c=="(" then stack[#stack+1]=c; buf[#buf+1]=c
    elseif c=="]" or c=="}" or c==")" then local want=({["]"]="[",["}"]="{",[")"]="("})[c]; if stack[#stack]~=want then fail(line,"unbalanced action sequence") end; stack[#stack]=nil; buf[#buf+1]=c
    elseif c=="|" and #stack==0 then local part=table.concat(buf):match("^%s*(.-)%s*$"); if part=="" then fail(line,"empty action in sequence") end; out[#out+1]=part; buf={}
    else buf[#buf+1]=c end
  end
  if quote or #stack>0 then fail(line,"unbalanced action sequence") end
  local tail=table.concat(buf):match("^%s*(.-)%s*$"); if tail=="" then fail(line,"empty action in sequence") end; out[#out+1]=tail
  return out
end
local function typed_media_action(s,line)
  local kind,tail=s:match("^%s*(%w+)%s*:%s*(.-)%s*$")
  local methods={photo="sendPhoto",video="sendVideo",audio="sendAudio",document="sendDocument"}
  if not kind or not methods[kind] or tail=="" then fail(line,"sequence actions after | must be typed photo, video, audio, or document media") end
  local media,caption=tail,nil
  local m,c=tail:match("^(%S+)%s+(.+)$")
  if m then media=m; caption=quoted(c,line) end
  local args={}
  if caption then args={caption,parse_value(media,line)} else args={parse_value(media,line)} end
  return {method=methods[kind],params=inferred(methods[kind],args,line)}
end
local function has_removed_separator(s)
  local quote,esc=nil,false; local depth=0
  for i=1,#s do local c=s:sub(i,i)
    if quote then if esc then esc=false elseif c=="\\" then esc=true elseif c==quote then quote=nil end
    elseif c=='"' or c=="'" then quote=c
    elseif c=="[" or c=="{" or c=="(" then depth=depth+1
    elseif c=="]" or c=="}" or c==")" then depth=depth-1
    elseif c==">" and depth==0 then return true end
  end
  return false
end
local function parse_route(pattern,rest,line)
  if pattern:match("^event:") then fail(line,"event: prefix is not canonical; use the event name") end
  if rest:match("^[%a_][%w_]*%s*%(") or rest:match("^api%.[%w_%.]+%s*%(") then fail(line,"API method-call wrappers are not canonical; use the method-free route") end
  if has_removed_separator(rest) then fail(line,"the > and => route separators are not canonical") end
  if pattern:find(":",1,true) then local kind,payload=pattern:match("^([^:]+):(.*)$"); if not events[kind] or payload=="" then fail(line,"unknown or malformed event payload route") end end
  if not pattern:match("^/") and pattern~="text" and not events[pattern:match("^([^:]+)") or ""] then fail(line,"unknown route pattern "..pattern) end
  if rest:find("|",1,true) then
    local parts=sequence_parts(rest,line); if #parts>1 then
    local first=parse_route(pattern,parts[1],line)
    if first.method~="sendMessage" or first.block then fail(line,"the first sequence action must be a message send") end
    local sequence={{method=first.method,params=first.params or {},pin=first.pin,keyboard=first.keyboard}}
    for i=2,#parts do sequence[#sequence+1]=typed_media_action(parts[i],line) end
    return {sequence=sequence}
    end
  end
  if rest=="" then
    local method=route_method(pattern,line)
    if method then
      if pattern=="/forward" then return {method=method,params={from_chat_id="{chat_id}",message_id="{message_id}"}} end
      if pattern=="/copy" then return {method=method,params={from_chat_id="{chat_id}",message_id="{message_id}"}} end
      return {method=method,params=inferred(method,{},line)}
    end
    return {block=pattern}
  end
  if (pattern=="callback_query" or pattern:match("^callback_query:")) and rest:sub(1,1)=='"' then
    local close,esc=nil,false; for i=2,#rest do local c=rest:sub(i,i); if esc then esc=false elseif c=="\\" then esc=true elseif c=='"' then close=i; break end end
    if not close then fail(line,"unterminated callback reply") end
    local msg=quoted(rest:sub(1,close),line); local suffix=rest:sub(close+1):match("^%s*(.-)%s*$"); local alert=suffix:lower()=="alert"; if suffix~="" and not alert then fail(line,"only alert is valid for callback_query") end
    local p={text=msg,show_alert=alert}; semantic_validate("answerCallbackQuery",p,line); return {method="answerCallbackQuery",params=p}
  end
  if rest:sub(1,1)=='"' then
    local close,esc=nil,false; for i=2,#rest do local c=rest:sub(i,i); if esc then esc=false elseif c=="\\" then esc=true elseif c=='"' then close=i; break end end
    if not close then fail(line,"unterminated quoted reply") end
    local text=quoted(rest:sub(1,close),line); local tail=rest:sub(close+1):match("^%s*(.-)%s*$"); local args={}
    if tail~="" then
      if tail:sub(1,1)=="[" and pattern=="/send" then
        local ok,decoded=pcall(json.decode,tail)
        if ok and json.is_array(decoded) then args={decoded}
        else
          local inner=tail:sub(2,-2); local xs=split_top(inner,{[","]=true}) or {}; local buttons={}
          for _,b in ipairs(xs) do local a,c=b:match("^%s*(.-)%s*:%s*(.-)%s*$"); if not a then fail(line,"invalid keyboard button") end; buttons[#buttons+1]={text=parse_value(a,line),callback_data=parse_value(c,line)} end
          args={"KEYBOARD",buttons}
        end
      else args=split_top(tail,{[","]=true}) or {}; for i,v in ipairs(args) do if (pattern=="/poll" and i==1 or pattern=="/album" and i==1) and v:sub(1,1)=="[" then args[i]=v else args[i]=parse_value(v,line) end end end
    end
    local keyboard; if args[1]=="KEYBOARD" then keyboard=args[2]; args={} end
    if pattern=="/send" and not keyboard then
      local mods,markup,entities={},nil,nil
      for _,v in ipairs(args) do
        if type(v)=="table" then
          if json.is_array(v) then if entities then fail(line,"duplicate entities value") end; entities=v
          else if markup then fail(line,"duplicate reply markup value") end; markup=v end
        else mods[#mods+1]=v end
      end
      local p,pin=modifiers(text,mods,line); if markup then p.reply_markup=markup end; if entities then p.entities=entities end; semantic_validate("sendMessage",p,line)
      return {method="sendMessage",params=p,pin=pin}
    end
    local api_name=pattern:match("^/(.+)$")
    local aliases={send="sendMessage",pin="sendMessage",photo="sendPhoto",document="sendDocument",location="sendLocation",edit="editMessageText",poll="sendPoll",album="sendMediaGroup",reply="sendMessage",forward="forwardMessage",copy="copyMessage",webhook="setWebhook",off="deleteWebhook",ban="banChatMember",count="getChatMemberCount"}
    local mapped=api_name and (aliases[api_name] or catalog.method_to_route[api_name])
    if mapped and pattern~="/send" then
      local values={text}; for _,v in ipairs(args) do values[#values+1]=v end
      if mapped=="sendPoll" and type(args[1])=="string" and args[1]:sub(1,1)=="[" then values[2]=args[1] end
      if pattern=="/pin" then
        local p=modifiers(text,args,line); semantic_validate("sendMessage",p,line); return {method="sendMessage",params=p,pin=true}
      end
      local params=inferred(mapped,values,line)
      if pattern=="/reply" then params.reply_parameters={message_id="{message_id}"} end
      return {method=mapped,params=params}
    end
    local p,pin=modifiers(text,args,line); semantic_validate("sendMessage",p,line)
    return {method="sendMessage",params=p,pin=pin,keyboard=keyboard}
  end
  if pattern=="callback_query" or pattern:match("^callback_query:") then
    local args=split_top(rest,{[","]=true}) or {}; if #args<1 or #args>2 then fail(line,"callback_query expects quoted text [alert]") end
    local msg=quoted(args[1],line); local alert=args[2] and args[2]:lower()=="alert"; if args[2] and not alert then fail(line,"only alert is valid for callback_query") end
    return {method="answerCallbackQuery",params={text=msg,show_alert=alert}}
  elseif pattern=="inline_query" or pattern:match("^inline_query:") then
    local results=parse_value(rest,line); if not json.is_array(results) then fail(line,"inline_query expects a JSON result array") end
    if #results>50 then fail(line,"inline_query result array must contain 0–50 items") end
    return {method="answerInlineQuery",params={results=results}}
  end
  local lang,name=rest:match("^([%w_]+):([%w_%.%-]+)$"); if lang then if lang~="lua" then fail(line,"only Lua language targets are supported") end; return {block=lang..":"..name} end
  local method=route_method(pattern,line)
  if not method then fail(line,"expected quoted reply, API route, or language target") end
  local args=split_top(rest,{[","]=true}); if not args then fail(line,"unbalanced positional arguments") end
  for i,x in ipairs(args) do if (method=="sendPoll" and i==2 or method=="sendMediaGroup" and i==1) and x:sub(1,1)=="[" then args[i]=x else args[i]=parse_value(x,line) end end
  return {method=method,params=inferred(method,args,line)}
end
local function collect_native_block(lines,start,open)
  local depth,quote,escaped,block_comment=1,nil,false,false; local body={}
  for row=start,#lines do
    local content=row==start and lines[row]:sub(open+1) or lines[row]
    local close_at=nil; local i=1
    while i<=#content do local c=content:sub(i,i); local n=content:sub(i,i+1)
      if block_comment then if n=="*/" then block_comment=false; i=i+2 else i=i+1 end
      elseif quote then if escaped then escaped=false; i=i+1 elseif c=="\\" then escaped=true; i=i+1 elseif c==quote then quote=nil; i=i+1 else i=i+1 end
      elseif n=="//" or (n=="--") then break
      elseif n=="/*" then block_comment=true; i=i+2
      elseif c=='"' or c=="'" or c=="`" then quote=c; i=i+1
      elseif c=="{" then depth=depth+1; i=i+1
      elseif c=="}" then depth=depth-1; if depth==0 then close_at=i; break else i=i+1 end
      else i=i+1 end
    end
    local part=close_at and content:sub(1,close_at-1) or content
    body[#body+1]=part
    if close_at then
      local tail=content:sub(close_at+1):match("^%s*(.-)%s*$")
      if tail~="" and tail:sub(1,2)~="//" and tail:sub(1,2)~="--" and tail:sub(1,1)~="#" then return nil,row,false end
      return table.concat(body,"\n"),row,true
    end
  end
  return table.concat(body,"\n"),#lines,false
end
local function collect(source)
  local lines={}; for s in (source.."\n"):gmatch("(.-)\n") do lines[#lines+1]=s end
  local stmts={}; local i=1
  while i<=#lines do local raw=lines[i]; local trim=raw:match("^%s*(.-)%s*$")
    if trim=="" or trim:sub(1,2)=="//" then i=i+1
    elseif trim:sub(1,1)=="@" then
      local first=i; local op=raw:find("{",1,true); if not op then fail(first,"block header must end with {") end
      local head=raw:sub(1,op-1):match("^%s*(.-)%s*$"); local body,next_line,closed=collect_native_block(lines,first,op)
      if not closed then fail(first,"unclosed native language block") end
      stmts[#stmts+1]={block=true,head=head,body=body,line=first}; i=next_line+1
    else
      local first=i; local buf={raw}; local quote=nil; local esc=false; local stack={}
      local function state(s) for j=1,#s do local c=s:sub(j,j); if quote then if esc then esc=false elseif c=="\\" then esc=true elseif c==quote then quote=nil end elseif c=='"' or c=="'" then quote=c elseif c=="[" or c=="{" or c=="(" then stack[#stack+1]=c elseif c=="]" or c=="}" or c==")" then stack[#stack]=nil end end end
      state(raw); i=i+1; while i<=#lines and (quote or #stack>0) do buf[#buf+1]=lines[i]; state(lines[i]); i=i+1 end
      if quote or #stack>0 then fail(first,"unclosed quote or delimiter") end
      stmts[#stmts+1]={text=table.concat(buf,"\n"),line=first}
    end
  end
  return stmts
end
function M.parse(source)
  local routes,blocks,seen={}, {}, {}
  for _,s in ipairs(collect(source)) do
    if s.block then
      local lang,name,suffix=s.head:match("^@([%w_]+)%s+([%w_%.%-]+)%s*(.-)%s*$")
      if not lang or lang~="lua" then fail(s.line,"only Lua native blocks are supported") end
      local deps={}; if suffix~="" then local d=suffix:match("^requires%s+(.+)$"); if not d then fail(s.line,"extra block header syntax must use requires") end; local seen={}; for item in (d..","):gmatch("(.-),") do item=item:match("^%s*(.-)%s*$"); if item=="" or item:find('["\']') then fail(s.line,"empty or malformed dependency") end; if seen[item] then fail(s.line,"duplicate dependency "..item) end; seen[item]=true; deps[#deps+1]=item end end
      local k=lang..":"..name; if blocks[k] then fail(s.line,"duplicate block "..k) end; blocks[k]={lang=lang,name=name,source=s.body,deps=deps,line=s.line}
    else
      local pattern,rest=s.text:match("^%s*(%S+)%s*(.-)%s*$"); if not pattern then fail(s.line,"empty route") end
      if seen[pattern] then fail(s.line,"duplicate route "..pattern) end; seen[pattern]=true
      routes[#routes+1]={pattern=pattern,action=parse_route(pattern,rest,s.line),line=s.line}
    end
  end
  for _,r in ipairs(routes) do if r.action.block and not blocks[r.action.block] then fail(r.line,"unknown language block target "..r.action.block) end end
  if #routes==0 and (function() local n=0; for _ in pairs(blocks) do n=n+1 end; return n~=1 end)() then fail(1,"a route-free bot requires exactly one language block") end
  return {routes=routes,blocks=blocks}
end
local function clone(v) if v==json.null then return v end; if type(v)~="table" then return v end; local t=setmetatable({},getmetatable(v)); for k,x in pairs(v) do t[k]=clone(x) end; return t end
function M.load(source,filename,opts)
  opts=opts or {}; local program=M.parse(source); local app=ll.new(opts.config or {token=os.getenv("TELEGRAM_BOT_TOKEN"),mode=os.getenv("LL_LUA_MODE") or "polling",file_root=os.getenv("LL_LUA_FILE_ROOT")})
  local grants={}; for _,v in ipairs(opts.allow_blocks or {}) do grants[v]=true end
  for key,b in pairs(program.blocks) do if not grants[key] then fail(b.line,"permission denied: block."..key.." (use --allow-block "..key..")") end end
  local function execute_block(key,ctx)
    local b=program.blocks[key]
    assert(b.lang=="lua","native block runtime unavailable in ll-lua: "..b.lang)
    local output={}; local env=setmetatable({LAZYGRAM_TEXT=ctx.text or "",LAZYGRAM_UPDATE=json.encode(ctx.update),LAZYGRAM_BOT_TOKEN=app.config.token or os.getenv("TELEGRAM_BOT_TOKEN"),print=function(...) local a={...}; for i,v in ipairs(a) do a[i]=tostring(v) end; output[#output+1]=table.concat(a,"\t") end,require=require,ll=ll,lazygram=ll},{__index=_G})
    local fn,err=load_source(b.source,"@"..filename..":"..b.line,env); assert(fn,err); local out=fn(); if out~=nil then return out end; return table.concat(output,"\n")
  end
  local function bind(r)
    local a=r.action; local function handler(ctx)
      if a.sequence then
        local results={}
        for _,step in ipairs(a.sequence) do
          local p=clone(step.params or {})
          if step.keyboard then p.reply_markup={inline_keyboard={step.keyboard}} end
          local function expand(v) if type(v)=="string" then return (v:gsub("{([%w_%.]+)}",function(key) local x=ctx.update_values[key]; if x==nil then x=ctx.update; for part in key:gmatch("[^%.]+") do if type(x)~="table" then x=nil; break end; x=x[part] or (tonumber(part) and x[tonumber(part)]) end end; assert(x~=nil,"placeholder {"..key.."} unavailable"); return tostring(x) end)) elseif type(v)=="table" then for k,x in pairs(v) do v[k]=expand(x) end end; return v end
          p=expand(p); local ms=catalog.methods[step.method]
          if ms and ctx.chat_id and p.chat_id==nil then for _,key in ipairs(ms.params) do if key=="chat_id" then p.chat_id=ctx.chat_id; break end end end
          if step.method=="sendMessage" or step.method=="sendPhoto" or step.method=="sendDocument" or step.method=="sendPoll" or step.method=="sendMediaGroup" or step.method=="sendVideo" or step.method=="sendAudio" then p.chat_id=p.chat_id or ctx.chat_id end
          local result=ctx.app:call(step.method,p); results[#results+1]=result
          if step.pin then local m=result and result.result; assert(m and m.message_id,"pin requires sendMessage result message_id"); ctx.app:call("pinChatMessage",{chat_id=p.chat_id or (m.chat and m.chat.id),message_id=m.message_id,disable_notification=p.disable_notification}) end
        end
        return results[#results]
      end
      if a.block then return execute_block(a.block,ctx) end
      local p=clone(a.params or {})
      if a.keyboard then p.reply_markup={inline_keyboard={a.keyboard}} end
      local function expand(v) if type(v)=="string" then return (v:gsub("{([%w_%.]+)}",function(key) local x=ctx.update_values[key]; if x==nil then x=ctx.update; for part in key:gmatch("[^%.]+") do if type(x)~="table" then x=nil; break end; x=x[part] or (tonumber(part) and x[tonumber(part)]) end end; assert(x~=nil,"placeholder {"..key.."} unavailable"); return tostring(x) end)) elseif type(v)=="table" then for k,x in pairs(v) do v[k]=expand(x) end end; return v end
      p=expand(p)
      local method_schema=catalog.methods[a.method]; if method_schema and ctx.chat_id and p.chat_id==nil then for _,key in ipairs(method_schema.params) do if key=="chat_id" then p.chat_id=ctx.chat_id; break end end end
      if a.method=="answerCallbackQuery" then p.callback_query_id=ctx.callback_query_id
      elseif a.method=="answerInlineQuery" then p.inline_query_id=ctx.inline_query_id
      elseif a.method=="sendMessage" then p.chat_id=p.chat_id or ctx.chat_id
      elseif a.method=="sendPhoto" or a.method=="sendDocument" or a.method=="sendPoll" or a.method=="sendMediaGroup" then p.chat_id=p.chat_id or ctx.chat_id end
      local result=ctx.app:call(a.method,p)
      if a.pin then local m=result and result.result; assert(m and m.message_id,"pin requires sendMessage result message_id"); ctx.app:call("pinChatMessage",{chat_id=p.chat_id or (m.chat and m.chat.id),message_id=m.message_id,disable_notification=p.disable_notification}) end
      return result
    end
    local pattern=r.pattern
    if pattern=="text" then app:text(handler)
    elseif events[pattern:match("^([^:]+)") or ""] then local kind,payload=pattern:match("^([^:]+):(.*)$"); if payload then app:event(kind,payload,handler) else app:event(pattern,handler) end
    elseif pattern:sub(1,1)=="/" then app:route(pattern,handler)
    else app:route(pattern,handler) end
  end
  for _,r in ipairs(program.routes) do bind(r) end
  local count=0; local only
  for k in pairs(program.blocks) do count=count+1; only=k end
  if #program.routes==0 and count==1 then app:text(function(ctx) return execute_block(only,ctx) end) end
  return app
end
return M
