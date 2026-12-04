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
local before=#commands
local valid,validation_error=pcall(function() transport_app:call_checked("sendMessage",{chat_id=7,unexpected=true}) end)
assert(not valid and tostring(validation_error):find("unknown parameter",1,true) and #commands==before,"schema validation errors must not dispatch")
local invalid_get,invalid_error=pcall(function() transport_app:call_get("sendMessage",{photo="/definitely/not/a/valid/upload"}) end)
assert(not invalid_get and tostring(invalid_error):find("local upload",1,true) and #commands==before,"GET must reject local uploads without dispatch")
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

local tmp = os.tmpname()
local dlq = Queue.new(4, nil, tmp)
assert(dlq:push({update_id=11}))
local v,t = dlq:pop(); assert(v and dlq:fail(v, "permanent", 0, t) == "dlq")
local replay = Queue.new(4, nil, tmp)
assert(replay:replay_dead_letters() == 1)
local recovered = replay:pop(); assert(recovered and recovered.update_id == 11)
os.remove(tmp)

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
