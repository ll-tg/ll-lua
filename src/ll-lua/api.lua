local json = require("ll-lua.json")
local parameter_types = require("ll-lua.api_parameter_types")
local M = { URL = "https://raw.githubusercontent.com/ll-tg/api/main/api.min.json" }

local profiles = {
  sendMessage={"text","parse_mode","disable_notification"}, sendPhoto={"photo","caption"},
  sendDocument={"document","caption"}, sendAudio={"audio","caption"}, sendVideo={"video","caption"},
  sendAnimation={"animation","caption"}, sendVoice={"voice","caption"}, sendPoll={"question","options"},
  sendLocation={"latitude","longitude"}, editMessageLiveLocation={"latitude","longitude"},
  editMessageText={"text","chat_id","message_id"}, editMessageCaption={"caption","chat_id","message_id"},
  editMessageReplyMarkup={"chat_id","message_id","reply_markup"}, forwardMessage={"chat_id","from_chat_id","message_id"},
  copyMessage={"chat_id","from_chat_id","message_id"}, answerCallbackQuery={"callback_query_id","text"},
  answerInlineQuery={"inline_query_id","results"}, pinChatMessage={"chat_id","message_id"}
}
function M.canonical_method(method)
  assert(type(method) == "string" and method ~= "", "API method must be a non-empty string")
  method = (method:gsub("_([a-zA-Z])", string.upper))
  local aliases = {kickChatMember = "banChatMember", getChatMembersCount = "getChatMemberCount"}
  return aliases[method] or method
end
local function text_length(value)
  if utf8 and utf8.len then return assert(utf8.len(value), "parameter text must be valid UTF-8") end
  local _, count = value:gsub("[^\128-\193]", "")
  return count
end
local function check_int(value, name, min, max)
  if value~=nil then assert(type(value)=="number" and value%1==0 and value>=min and value<=max, "Telegram parameter "..name.." must be an integer in "..min..".."..max) end
end
local function json_shape(value)
  if type(value)~="string" then return value end
  local first=value:match("^%s*(.)")
  if first~="[" and first~="{" then return value end
  local ok, decoded=pcall(json.decode,value)
  return ok and decoded or value
end
local function is_array(value)
  if type(value)~="table" then return false end
  local n=0
  for k in pairs(value) do if type(k)~="number" or k<1 or k%1~=0 then return false end; n=math.max(n,k) end
  for i=1,n do if value[i]==nil then return false end end
  return true
end
local function metadata_type_matches(value, expected)
  value=json_shape(value)
  if expected=="String" then return type(value)=="string" end
  if expected=="Integer" then
    if type(value)=="number" then return value==value and value%1==0 end
    return type(value)=="string" and value:match("^[+-]?%d+$")~=nil
  end
  if expected=="Float" then
    if type(value)=="number" then return value==value and value~=math.huge and value~=-math.huge end
    return type(value)=="string" and tonumber(value)~=nil
  end
  if expected=="Boolean" or expected=="True" then
    return type(value)=="boolean" or (type(value)=="string" and (value=="true" or value=="false"))
  end
  if expected:match("^Array of ") then return is_array(value) end
  if expected:find("|",1,true) then
    for choice in expected:gmatch("[^|]+") do if metadata_type_matches(value,choice) then return true end end
    return false
  end
  -- Telegram object parameters are JSON objects; file-like parameters are
  -- intentionally accepted as strings for file_id/URL/file(...) forms.
  if expected=="InputFile" then return type(value)=="string" or type(value)=="table" end
  return type(value)=="table"
end
local function validate_parameter_metadata(method, params)
  local method_types=parameter_types[method]
  if not method_types then return end
  for name,value in pairs(params) do
    local expected=method_types[name]
    if expected and value~=nil and value~=json.null and not metadata_type_matches(value,expected) then
      error("Telegram parameter "..name.." must be "..expected)
    end
  end
end
local function either_target(params)
  local inline=params.inline_message_id~=nil
  if inline then assert(params.inline_message_id~="" and params.chat_id==nil and params.message_id==nil, "Telegram inline_message_id cannot be combined with chat_id/message_id")
  else assert(params.chat_id~=nil and params.chat_id~="" and params.message_id~=nil and params.message_id~="", "Telegram method requires either inline_message_id or chat_id with message_id") end
end
local function file_reference(value)
  local inner=value:match("^%s*file%((.*)%)%s*$")
  if inner then
    inner=inner:match('^%s*"(.*)"%s*$') or inner:match("^%s*'(.*)'%s*$") or inner:match("^%s*(.-)%s*$")
    assert(inner~="" and not inner:find("%z"), "invalid empty/NUL file reference")
    if inner:match("^attach://") or inner:match("^file_id:") or inner:match("^https?://") then return end
    if inner:match("^/") then local f=io.open(inner,"rb"); assert(f,"Telegram local file is not readable: "..inner); f:close() end
  elseif value:match("^%s*file%(") then error("invalid Telegram file reference") end
end
function M.validate_params(method, params)
  method=M.canonical_method(method); params=params or {}
  validate_parameter_metadata(method, params)
  local function text(name, min, max)
    local value=params[name]
    if value~=nil then assert(type(value)=="string", "Telegram parameter "..name.." must be a string"); local length=text_length(value); assert(length>=min and length<=max, "Telegram parameter "..name.." must contain "..min..".."..max.." characters") end
  end
  local function number(name,min,max) local v=params[name]; if v~=nil then assert(type(v)=="number" and v==v and v>=min and v<=max,"Telegram parameter "..name.." must be a number in "..min..".."..max) end end
  local function array(name,min,max)
    local v=params[name]; if v~=nil then assert(type(v)=="table" and #v>=min and #v<=max,"Telegram parameter "..name.." must contain "..min..".."..max.." items") end
  end
  if method=="getUpdates" then check_int(params.limit,"limit",1,100); check_int(params.timeout,"timeout",0,math.huge)
  elseif method=="setWebhook" then
    check_int(params.max_connections,"max_connections",1,100)
    local u=params.url; if u~=nil and u~="" then assert(type(u)=="string" and u:match("^https://[^/%s?#]+"),"Telegram setWebhook url must be a valid HTTPS URL") end
    local ip=params.ip_address; if ip~=nil and ip~="" then
      local valid=false
      if type(ip)=="string" then
        local octets={}; for part in ip:gmatch("[^%.]+") do octets[#octets+1]=part end
        valid=#octets==4
        for _,part in ipairs(octets) do local n=tonumber(part); if not part:match("^%d+$") or not n or n>255 then valid=false end end
        if ip:find(":",1,true) then valid=ip:match("^[%x:%.]+$")~=nil and ip:find("::",1,true)~=nil end
      end
      assert(valid,"Telegram setWebhook ip_address must be a valid IP address")
    end
    text("secret_token",1,256); if params.secret_token then assert(not params.secret_token:find("[^%w_%-]"),"Telegram setWebhook secret_token contains an unsupported character") end
  elseif method=="sendMessage" or method=="editMessageText" then text("text",1,4096); if method=="editMessageText" then either_target(params) end
  elseif method=="sendPhoto" or method=="sendAudio" or method=="sendDocument" or method=="sendVideo" or method=="sendAnimation" or method=="sendVoice" then text("caption",0,1024)
  elseif method=="editMessageCaption" then text("caption",0,1024); either_target(params)
  elseif method=="editMessageReplyMarkup" then either_target(params)
  elseif method=="answerCallbackQuery" then text("text",0,200); check_int(params.cache_time,"cache_time",0,math.huge)
  elseif method=="sendMediaGroup" then
    array("media",2,10); if params.media then local group=params.media[1] and params.media[1].type; assert(group,"Telegram media group item type is required"); for _,m in ipairs(params.media) do assert(type(m)=="table" and m.type,"Telegram media group item type is required"); if group=="audio" or group=="document" then assert(m.type==group,"Telegram "..group.." media groups cannot mix types") else assert((group=="photo" or group=="video") and (m.type=="photo" or m.type=="video"),"Telegram media group only allows photo/video combinations") end end end
  elseif method=="answerInlineQuery" then array("results",0,50); text("next_offset",0,64)
  elseif method=="sendPoll" then text("question",1,300); array("options",2,10); text("explanation",0,200); check_int(params.open_period,"open_period",5,600)
  elseif method=="sendDice" then if params.emoji~=nil then local ok={ ["🎲"]=true,["🎯"]=true,["🏀"]=true,["⚽"]=true,["🎰"]=true,["🏈"]=true }; assert(ok[params.emoji],"Telegram sendDice emoji is unsupported") end
  elseif method=="sendChatAction" then if params.action~=nil then local ok={typing=true,upload_photo=true,record_video=true,upload_video=true,record_voice=true,upload_voice=true,upload_document=true,choose_sticker=true,find_location=true,record_video_note=true,upload_video_note=true}; assert(ok[params.action],"Telegram sendChatAction action is unsupported") end
  elseif method=="sendVideoNote" then check_int(params.length,"length",1,640)
  elseif method=="sendLocation" or method=="editMessageLiveLocation" then number("latitude",-90,90); number("longitude",-180,180); number("horizontal_accuracy",0,1500); check_int(params.live_period,"live_period",60,86400)
  elseif method=="setMyName" then text("name",0,64)
  elseif method=="setMyDescription" then text("description",0,512)
  elseif method=="setMyShortDescription" then text("short_description",0,120)
  elseif method=="setChatTitle" then text("title",1,128)
  elseif method=="setChatDescription" then text("description",0,255)
  elseif method=="setMyCommands" then array("commands",1,100); if params.commands then for _,c in ipairs(params.commands) do assert(type(c)=="table","Telegram command must be an object"); text_length(c.command or ""); local n=text_length(c.command or ""); local d=text_length(c.description or ""); assert(n>=1 and n<=32,"Telegram command must contain 1..32 characters"); assert(d>=1 and d<=256,"Telegram command description must contain 1..256 characters") end end
  elseif method=="answerPreCheckoutQuery" or method=="answerShippingQuery" then if params.ok==false or params.ok=="false" then assert(type(params.error_message)=="string" and params.error_message:match("%S"),"Telegram error_message is required when ok is false") end
  end
  for _,v in pairs(params) do if type(v)=="string" then file_reference(v) end end
  return true
end
function M.positional_params(method, ...)
  method=M.canonical_method(method)
  local args={...}; if #args==1 and type(args[1])=="table" then return args[1] end
  local names=profiles[method]; assert(names,"positional profile unavailable for "..method.."; pass a parameter table")
  if #args==0 then return {} end
  local out={}; local used={}
  if method=="editMessageText" and #args>=3 then
    local a,b=tonumber(args[2]),tonumber(args[3]); local chat,msg=args[2],args[3]
    if a and b and a>0 and b>0 and b>a then chat,msg=msg,chat end
    out.text=args[1]; out.chat_id=chat; out.message_id=msg; used[1],used[2],used[3]=true,true,true
  end
  if method=="sendMessage" then
    out.text=args[1]; used[1]=true
    for i=2,#args do local v=args[i]; local s=type(v)=="string" and v:upper()
      if s=="HTML" or s=="MARKDOWN" or s=="MARKDOWNV2" then out.parse_mode=s=="MARKDOWN" and "Markdown" or s=="MARKDOWNV2" and "MarkdownV2" or "HTML"
      elseif s=="MUTE" or s=="QUIET" or s=="SILENT" or s=="TRUE" then out.disable_notification=true
      elseif s=="UNMUTE" or s=="NOTIFY" or s=="FALSE" then out.disable_notification=false
      elseif type(v)=="table" then for k,x in pairs(v) do out[k]=x end
      else local n=names[i]; if n then out[n]=v end end
    end
    return out
  end
  local media={sendPhoto="photo",sendDocument="document",sendAudio="audio",sendVideo="video",sendAnimation="animation",sendVoice="voice"}
  local field=media[method]
  if field and #args>=2 and type(args[1])=="string" and type(args[2])=="string" then
    local function media_ref(x) return x:match("^[/%.~]") or x:match("^https?://") or x:match("^attach://") end
    assert(not (media_ref(args[1]) and not media_ref(args[2])),"media positional form is caption first, then media")
    out.caption,out[field]=args[1],args[2]
    used[1],used[2]=true,true
  end
  for i,v in ipairs(args) do if not used[i] then
    if method=="sendPoll" and i==2 and type(v)=="table" then out.options=v
    elseif method=="sendLocation" or method=="editMessageLiveLocation" then out[names[i]]=v
    else local n=names[i]; if n then out[n]=v end end
  end end
  return out
end
return M
