local ll = require("ll-lua")
local Queue = require("ll-lua.queue")

-- Exercise HTTP construction without contacting Telegram.
local transport_app=ll.new({token="test",request_rate_limit=1000})
local original_popen=io.popen
local commands={}
io.popen=function(command)
  commands[#commands+1]=command
  return {read=function() return '{"ok":true,"result":{}}\n200' end,close=function() return true end}
end
local ok_get=transport_app:call_get("getChat",{chat_id="a b&c",query="x+y"})
assert(ok_get.ok and commands[1]:find("-G ",1,true) and commands[1]:find("--data-urlencode 'chat_id=a b&c'",1,true) and commands[1]:find("--data-urlencode 'query=x+y'",1,true),"GET must pass safely quoted values through curl URL encoding")
transport_app:call_form("sendMessage",{chat_id=7,text="a&b"})
assert(commands[2]:find("%-X POST") and commands[2]:find("--data-urlencode 'chat_id=7'",1,true) and commands[2]:find("--data-urlencode 'text=a&b'",1,true) and not commands[2]:find(" -F ",1,true),"form calls must dispatch URL-encoded POST fields")
transport_app:call("sendMessage",{chat_id=7,text="json"})
assert(commands[3]:find("Content%-Type: application/json"),"call must preserve JSON POST")
transport_app.transport:call("kickChatMember",{chat_id=7,user_id=8})
assert(commands[4]:find("/banChatMember'",1,true),"legacy Telegram methods must be sent using their canonical endpoint")
local before=#commands
local valid,validation_error=pcall(function() transport_app:call_checked("sendMessage",{chat_id=7,unexpected=true}) end)
assert(not valid and tostring(validation_error):find("unknown parameter",1,true) and #commands==before,"schema validation errors must not dispatch")
local invalid_get,invalid_error=pcall(function() transport_app:call_get("sendMessage",{photo="/definitely/not/a/valid/upload"}) end)
assert(not invalid_get and tostring(invalid_error):find("local upload",1,true) and #commands==before,"GET must reject local uploads without dispatch")
io.popen=original_popen

-- Only explicitly classified read-only GET methods receive bounded 429 retries.
local retry_app=ll.new({token="test",api_retry_max_retries=2,api_retry_max_delay_seconds=5})
assert(retry_app:validate())
local retry_sleep, retry_bodies, retry_commands={}, {
  '{"ok":false,"error_code":429,"description":"slow down","parameters":{"retry_after":2}}',
  '{"ok":false,"error_code":429,"description":"still limited","parameters":{"retry_after":3}}',
  '{"ok":true,"result":{"id":1}}',
}, {}
local retry_statuses={429,429,200}
retry_app.transport.limiter.sleep=function(seconds) retry_sleep[#retry_sleep+1]=seconds end
local retry_index=0
io.popen=function(command)
  retry_commands[#retry_commands+1]=command; retry_index=retry_index+1
  local body=assert(retry_bodies[retry_index],"unexpected API retry")
  return {read=function() return body.."\n"..retry_statuses[retry_index] end,close=function() return true end}
end
local retry_result=retry_app:call_get("getChat",{chat_id=7})
assert(retry_result.ok and retry_index==3 and #retry_commands==3 and retry_sleep[1]==2 and retry_sleep[2]==3,
  "safe GET should honor retry_after and stop after bounded successful retries")

-- Mutating API methods stay single-shot even if the caller uses GET; preserve
-- structured Telegram response metadata and legacy-readable error text.
local unsafe_app=ll.new({token="test",api_retry_max_retries=4,api_retry_max_delay_seconds=5})
local unsafe_calls=0
io.popen=function()
  unsafe_calls=unsafe_calls+1
  return {read=function() return '{"ok":false,"error_code":429,"description":"slow down","parameters":{"retry_after":2,"migrate_to_chat_id":99}}\n200' end,close=function() return true end}
end
local unsafe_ok,api_err=pcall(function() unsafe_app:call("sendMessage",{chat_id=7,text="once"}) end)
assert(not unsafe_ok and type(api_err)=="table" and api_err.kind=="telegram_api_error" and
  api_err.method=="sendMessage" and api_err.error_code==429 and api_err.retry_after==2 and api_err.http_status==200 and
  api_err.parameters.migrate_to_chat_id==99 and api_err.attempts==1 and not api_err.retryable and
  tostring(api_err):find("retry_after=2",1,true) and unsafe_calls==1,
  "mutation failures must not retry and must preserve structured metadata")
local post_read_calls=0
io.popen=function()
  post_read_calls=post_read_calls+1
  return {read=function() return '{"ok":false,"error_code":429,"description":"slow down","parameters":{"retry_after":1}}\n429' end,close=function() return true end}
end
local post_read_ok,post_read_err=pcall(function() unsafe_app:call("getChat",{chat_id=7}) end)
assert(not post_read_ok and type(post_read_err)=="table" and post_read_err.method=="getChat" and post_read_calls==1,
  "read-only methods sent as POST must not be retried")

-- Retry-after beyond the configured maximum fails closed instead of retrying
-- sooner than Telegram requested; config limits reject unbounded values.
local overlimit_calls=0
io.popen=function()
  overlimit_calls=overlimit_calls+1
  return {read=function() return '{"ok":false,"error_code":429,"description":"slow down","parameters":{"retry_after":6}}\n429' end,close=function() return true end}
end
local overlimit_ok,overlimit_err=pcall(function() retry_app:call_get("getChat",{chat_id=7}) end)
assert(not overlimit_ok and type(overlimit_err)=="table" and overlimit_err.retry_after==6 and overlimit_err.http_status==429 and overlimit_calls==1,
  "over-limit retry_after must return the structured error without an early retry")
local poll_retry_calls=0
io.popen=function()
  poll_retry_calls=poll_retry_calls+1
  return {read=function() return '{"ok":false,"error_code":429,"description":"slow down","parameters":{"retry_after":1}}\n429' end,close=function() return true end}
end
local poll_retry_ok,poll_retry_err=pcall(function() retry_app:call_get("getUpdates",{offset=10}) end)
assert(not poll_retry_ok and type(poll_retry_err)=="table" and poll_retry_err.method=="getUpdates" and poll_retry_calls==1,
  "getUpdates must remain single-shot because retrying its cursor can duplicate updates")
local non429_calls=0
io.popen=function()
  non429_calls=non429_calls+1
  return {read=function() return '{"ok":false,"error_code":500,"description":"temporary","parameters":{"retry_after":1}}\n500' end,close=function() return true end}
end
local non429_ok,non429_err=pcall(function() retry_app:call_get("getChat",{chat_id=7}) end)
assert(not non429_ok and type(non429_err)=="table" and non429_err.error_code==500 and non429_calls==1,
  "retry_after on non-429 errors must not trigger a retry")
local invalid_retry_config=ll.new({api_retry_max_retries=6})
local invalid_retry_ok,invalid_retry_error=pcall(function() invalid_retry_config:validate() end)
assert(not invalid_retry_ok and tostring(invalid_retry_error):find("api_retry_max_retries",1,true),
  "API retry attempt bound must be validated")
local invalid_delay_config=ll.new({api_retry_max_delay_seconds=0})
local invalid_delay_ok,invalid_delay_error=pcall(function() invalid_delay_config:validate() end)
assert(not invalid_delay_ok and tostring(invalid_delay_error):find("api_retry_max_delay_seconds",1,true),
  "API retry-after delay bound must be validated")
io.popen=original_popen

local audit = {}
local app = ll.new({token="test", acl=function(update) return update.chat_id == 7 end, audit_hook=function(entry) audit[#audit+1]=entry end})
local ok, err = app:enqueue({update_id=1, chat_id=8})
assert(not ok and err == "ACL rejected update")
ok, err = app:enqueue({update_id=2, chat_id=7})
assert(ok and #audit == 2 and audit[1].event == "update.denied" and audit[2].event == "update.authorized")

local old_workers = app.workers
ok, err = app:reload({workers=2, mode="polling"})
assert(ok and app.workers == 2 and app.config.mode == "polling" and old_workers ~= app.workers)
app:drain()
assert(#app._workers == 2, "worker pool should grow to the configured count")
ok, err = app:reload({workers=1})
assert(ok)
app:drain()
assert(#app._workers == 1, "worker pool should shrink after configuration reload")
ok, err = app:reload({workers=0})
assert(not ok and app.workers == 1 and app.config.workers == 1)

local dispatch_app = ll.new({token="test"})
local dispatched = {}
local registration_ok, registration_error = pcall(function() dispatch_app:route("", function() end) end)
assert(not registration_ok and tostring(registration_error):find("non%-empty pattern"),
  "empty routes must be rejected at registration")
registration_ok, registration_error = pcall(function() dispatch_app:event("not_a_telegram_event", function() end) end)
assert(not registration_ok and tostring(registration_error):find("unsupported Telegram update event", 1, true),
  "unknown Telegram update event names must be rejected")
dispatch_app:event("poll_answer", function() end)
registration_ok = pcall(function() dispatch_app:event("poll_answer", function() end) end)
assert(not registration_ok, "duplicate event handlers must be rejected")
local text_test_app = ll.new({token="test"})
text_test_app:text(function() end)
registration_ok = pcall(function() text_test_app:text(function() end) end)
assert(not registration_ok, "duplicate catch-all text handlers must be rejected")
dispatch_app:route("/known", function(ctx) dispatched[#dispatched+1] = "exact:" .. ctx.text end)
dispatch_app:text(function(ctx) dispatched[#dispatched+1] = "text:" .. ctx.text end)
assert(dispatch_app:dispatch({update_id=20,message={text="/unknown",chat={id=7}}}))
assert(#dispatched == 0, "text catch-all must not receive an unmatched slash command")
assert(dispatch_app:dispatch({update_id=21,message={text="/known",chat={id=7}}}))
assert(dispatched[1] == "exact:/known", "an explicit slash route must still match")
assert(dispatch_app:dispatch({update_id=22,message={text="hello",chat={id=7}}}))
assert(dispatched[2] == "text:hello", "text catch-all should receive ordinary text")

local q = Queue.new(4, nil, nil, 1)
assert(q:push({update_id=10}))
local value, token = q:pop()
assert(value.update_id == 10 and q:inflight() == 1)
assert(q:reclaim_expired(os.time() + 2) == 1 and q:inflight() == 0 and q:depth() == 1)

local retry_queue=Queue.new(4)
assert(retry_queue:push({update_id=101}))
local retry_update,retry_token=retry_queue:pop()
local retry_start=os.time()
assert(retry_queue:fail(retry_update,"Telegram rate limited retry_after=17",8,retry_token)=="retry")
assert(retry_queue.ready_at[101]>=retry_start+17 and retry_queue.ready_at[101]<=os.time()+17,
  "Telegram retry_after must set the actual queue retry deadline")

local retained_queue=Queue.new(4)
assert(retained_queue:push({update_id=102}))
local retained_update,retained_token=retained_queue:pop()
assert(retained_queue:fail(retained_update,"handler failed",1,retained_token)=="retry" and
  retained_queue:depth()==1 and retained_queue:inflight()==0,
  "a failed update must keep retrying when no dead-letter spool is configured")
local unlimited_dlq_path=os.tmpname()
os.remove(unlimited_dlq_path)
local unlimited_queue=Queue.new(4,nil,unlimited_dlq_path)
assert(unlimited_queue:push({update_id=103}))
local unlimited_update,unlimited_token=unlimited_queue:pop()
assert(unlimited_queue:fail(unlimited_update,"handler failed",0,unlimited_token)=="retry" and
  unlimited_queue:depth()==1 and io.open(unlimited_dlq_path,"rb")==nil,
  "max_retries=0 must disable dead-lettering and retry without a fixed limit")
local backoff_queue=Queue.new(4,nil,nil,nil,nil,2)
assert(backoff_queue:push({update_id=104}))
local backoff_update,backoff_token=backoff_queue:pop()
local backoff_start=os.time()
assert(backoff_queue:fail(backoff_update,"failed",8,backoff_token)=="retry")
assert(backoff_queue.ready_at[104]>=backoff_start+2 and backoff_queue.ready_at[104]<=os.time()+2,
  "retry_base_seconds must determine the first exponential retry delay")

local tmp = os.tmpname()
local dlq = Queue.new(4, nil, tmp)
assert(dlq:push({update_id=11}))
dlq.retries[11]=1
local v,t = dlq:pop(); assert(v and dlq:fail(v, "permanent", 1, t) == "dlq")
local replay = Queue.new(4, nil, tmp)
assert(replay:replay_dead_letters() == 1)
local recovered = replay:pop(); assert(recovered and recovered.update_id == 11)
os.remove(tmp)

local capped_dlq_path=os.tmpname()
os.remove(capped_dlq_path)
local capped_dlq=Queue.new(4,nil,capped_dlq_path,nil,1)
assert(capped_dlq:push({update_id=12}))
capped_dlq.retries[12]=1
local capped_update,capped_token=capped_dlq:pop()
local dlq_result,dlq_error=capped_dlq:fail(capped_update,"permanent",1,capped_token)
assert(not dlq_result and tostring(dlq_error):find("size limit reached",1,true),"dead-letter byte cap must reject an oversized record")
assert(capped_dlq:inflight()==1 and io.open(capped_dlq_path,"rb")==nil,
  "an update must remain in-flight when its dead-letter record cannot be durably appended")

local metric_app=ll.new({token="test",dead_letter_max_bytes=1024})
assert(metric_app:validate())
local metric_text=metric_app:metrics_text()
for _,metric in ipairs({"queue_depth 0","queue_inflight 0","queue_spool_bytes 0","queue_durable 0","dead_letter_bytes 0","uptime_seconds "}) do
  assert(metric_text:find(metric,1,true),"missing runtime metric: "..metric)
end
local invalid_limit,limit_error=metric_app:reload({dead_letter_max_bytes=-1})
assert(not invalid_limit and tostring(limit_error):find("dead_letter_max_bytes",1,true),"negative dead-letter byte limits must be rejected")

local durable = os.tmpname()
local concurrent = Queue.new(4, durable)
assert(concurrent:push({update_id=31}))
assert(concurrent:push({update_id=32}))
local _, first_token = concurrent:pop()
local second = concurrent:pop()
assert(second.update_id == 32)
assert(concurrent:ack(first_token))
local recovered_queue = Queue.new(4, durable)
local recovered, recovered_token = recovered_queue:pop()
assert(recovered and recovered.update_id == 32,
  "ack compaction must preserve other workers' in-flight updates")
assert(recovered_queue:ack(recovered_token))
os.remove(durable)

print("Lua runtime tests passed")
