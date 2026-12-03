local Policy = require("ll-lua.policy")

local policy = Policy.new()
assert(policy.version == 0)
local transformed = assert(policy:transform({update_id=4, message={text="hello"}}))
assert(transformed.update_id == 4 and transformed.message.text == "hello")
assert(policy:route(transformed).allow)
assert(policy:authorize("telegram", "telegram.receive", transformed))
local default_rate = assert(policy:rate(transformed))
assert(default_rate.allow and default_rate.cost == 1)
assert(policy:before_update(transformed).allow)
assert(policy:feature_enabled("rollout", {}) == false)

local now = 10
local metered = Policy.new({rate_capacity=3, rate_refill_per_second=1,
  rate_max_buckets=2, rate_clock=function() return now end})
assert(metered:reload("function rate(input) return {bucket=input.update.bucket, cost=input.update.cost} end"))
local function charge(bucket, cost)
  local decision, err = metered:rate({bucket=bucket, cost=cost})
  assert(decision, err)
  return metered:enforce_rate(decision)
end
assert(charge("alpha", 2))
local charged, charge_error = charge("alpha", 2)
assert(charged == false and charge_error:find("rate limit exceeded", 1, true))
assert(charge("alpha", 1), "a rejected over-cost request must not debit remaining tokens")
assert(charge("beta", 3), "rate buckets must account independently")
charged, charge_error = charge("gamma", 1)
assert(charged == false and charge_error:find("bucket limit exceeded", 1, true),
  "the number of per-bucket entries must remain bounded")
now = 11
assert(charge("alpha", 1), "bucket capacity must refill according to the injected clock")
now = 5
charged = charge("alpha", 1)
assert(charged == false, "a backward clock jump must not mint tokens")
local invalid_cost, invalid_cost_error = metered:rate({bucket="alpha", cost=0})
assert(not invalid_cost and invalid_cost_error:find("positive integer", 1, true))
local oversized_bucket, oversized_bucket_error = metered:rate({bucket=string.rep("x", 129), cost=1})
assert(not oversized_bucket and oversized_bucket_error:find("128 bytes", 1, true))

assert(policy:reload([[
function transform(update)
  update.message.text = "changed"
  return update
end
function route(update) return {allow=true, handler="support", priority=3} end
function authorize(input)
  return input.principal == "telegram" and input.capability == "telegram.receive" and input.update.update_id == 4
end
function rate(input) return {allow=true, bucket="chat", cost=2} end
function before_update(update) return {allow=true, reason="accepted", tags={"one", "two"}} end
function feature_enabled(input) return input.name == "new-ui" end
function render_rich(input) return {text="<b>" .. input.text .. "</b>"} end
]]))
assert(policy.version == 1)
transformed = assert(policy:transform({update_id=4, message={text="hello"}}))
assert(transformed.message.text == "changed")
local route = assert(policy:route(transformed))
assert(route.allow and route.handler == "support" and route.priority == 3)
assert(policy:authorize("telegram", "telegram.receive", transformed))
local rate = assert(policy:rate(transformed))
assert(rate.allow and rate.bucket == "chat" and rate.cost == 2)
local middleware = assert(policy:before_update(transformed))
assert(middleware.allow and middleware.reason == "accepted" and #middleware.tags == 2)
assert(policy:feature_enabled("new-ui", {}) == true)
assert(policy:render_rich({text="hello"}).text == "<b>hello</b>")

local ok, reload_error = policy:reload("function transform( ")
assert(not ok and reload_error and policy.version == 1, "invalid reload must not replace the active policy")
local after_failed_reload = assert(policy:transform({update_id=4, message={text="still active"}}))
assert(after_failed_reload.message.text == "changed")

local denying = Policy.new()
assert(denying:reload([[
function before_update() return {allow=false, reason=string.rep("x", 300), tags={"a", "b"}} end
function route() return {allow=false} end
function authorize() return false end
function rate() return {allow=false} end
]]))
local decision = assert(denying:before_update({update_id=1}))
assert(not decision.allow and #decision.reason == 256 and #decision.tags == 2)
assert(not denying:route({}).allow)
assert(not denying:authorize("telegram", "telegram.receive", {}))
assert(not denying:rate({}).allow)

local restricted = Policy.new()
assert(restricted:reload("function authorize() return require == nil and os == nil and io == nil and debug == nil end"))
assert(restricted:authorize("telegram", "telegram.receive", {}))
local blocked_module = Policy.new()
assert(blocked_module:reload("function authorize() return require('os') end"))
local allowed, hook_error = blocked_module:authorize("telegram", "telegram.receive", {})
assert(allowed == nil and hook_error:find("Lua authorize:", 1, true))
local malformed_hook = Policy.new()
assert(malformed_hook:reload("authorize = true"))
local malformed_allowed, malformed_error = malformed_hook:authorize("telegram", "telegram.receive", {})
assert(malformed_allowed == nil and malformed_error:find("must be a function", 1, true))

local limited = Policy.new({instruction_limit=5000})
assert(limited:reload("function before_update(update) while true do end end"))
local started = os.clock()
local runaway, timeout_error = limited:before_update({})
assert(runaway == nil and timeout_error:find("instruction limit", 1, true))
assert(os.clock() - started < 2, "policy execution budget was not enforced")
local oversized = Policy.new({max_bytes=8})
local oversized_ok, oversized_error = oversized:reload("function bad() end")
assert(not oversized_ok and oversized_error:find("size limit", 1, true))

local source_path = os.tmpname()
local file = assert(io.open(source_path, "wb"))
file:write("function transform(update) update.marker='file'; return update end")
file:close()
assert(policy:reload_file(source_path))
assert(policy.path == source_path)
local from_file = assert(policy:transform({update_id=7}))
assert(from_file.marker == "file")
local file_version = policy.version
local file_reload, file_error = policy:reload_file(source_path .. ".missing")
assert(not file_reload and file_error and policy.version == file_version,
  "a missing file must not replace the active policy")
os.remove(source_path)

local ll = require("ll-lua")
local app = ll.new({token="test", policy_source=[[
function transform(update) update.message.text = "normalized"; return update end
function route(update) return {allow=true, handler="routed"} end
function before_update(update) return {allow=true, tags={"checked"}} end
function authorize(input) return input.update.message.text == "normalized" end
function rate(input) return {allow=true, bucket="one", cost=1} end
]]})
local app_update = {update_id=21, message={text="raw", chat={id=7}}}
local routed = false
app:route("routed", function(ctx) routed = ctx.text == "normalized" end)
local accepted, enqueue_error = app:enqueue(app_update)
assert(accepted, enqueue_error)
local queued, token = app.queue:pop()
assert(queued.update_id == 21 and queued.message.text == "normalized")
assert(queued._ll_lua_policy_handler == "routed")
assert(app.metrics.last_policy_tags[1] == "checked")
assert(app:dispatch(queued) and routed, "policy handler did not select its registered native route")
assert(app.queue:ack(token))

local policy_now = 100
local acl_allowed = false
local metered_app = ll.new({token="test", acl=function() return acl_allowed end,
  policy_rate_capacity=1, policy_rate_refill_per_second=0,
  policy_rate_clock=function() return policy_now end,
  policy_source=[[
local phase = 0
function transform(update) assert(phase == 0); phase = 1; return update end
function before_update(update) assert(phase == 1); phase = 2; return true end
function route(update) assert(phase == 2); phase = 3; return {allow=true} end
function authorize(input) assert(phase == 3); phase = 4; return true end
function rate(input) assert(phase == 4); phase = 0; return {allow=true, bucket="shared", cost=1} end
]]})
metered_app:use(function(update) return update.middleware_ok end)
local admitted, admission_error = metered_app:enqueue({update_id=201, middleware_ok=true})
assert(not admitted and admission_error == "ACL rejected update")
acl_allowed = true
admitted, admission_error = metered_app:enqueue({update_id=202, middleware_ok=false})
assert(not admitted and admission_error == "middleware rejected update")
admitted, admission_error = metered_app:enqueue({update_id=203, middleware_ok=true})
assert(admitted, admission_error)
admitted, admission_error = metered_app:enqueue({update_id=204, middleware_ok=true})
assert(not admitted and admission_error:find("rate limit exceeded", 1, true),
  "policy rate cost must be charged after transform, Lua hooks, ACL and middleware")

local changed_id = ll.new({token="test", policy_source="function transform(update) update.update_id=99; return update end"})
local admitted, changed_error = changed_id:enqueue({update_id=22})
assert(not admitted and changed_error:find("cannot change update_id", 1, true))

local deny_app = ll.new({token="test", policy_source="function before_update() return {allow=false} end"})
local denied, denied_error = deny_app:enqueue({update_id=23})
assert(not denied and denied_error == "Lua middleware rejected update")

local safe_reload_app = ll.new({token="test", policy_source="function authorize() return true end"})
local reload_ok, reload_error = safe_reload_app:reload({policy_source="function authorize( "})
assert(not reload_ok and safe_reload_app.policy.version == 1)
assert(safe_reload_app:enqueue({update_id=24}))
safe_reload_app:on_reload(function() error("refuse reload") end)
local lifecycle_ok = safe_reload_app:reload({policy_source="function authorize() return false end"})
assert(not lifecycle_ok and safe_reload_app.policy.version == 1,
  "failed lifecycle reload must preserve the active policy")
assert(safe_reload_app:enqueue({update_id=25}), "failed lifecycle reload changed active authorization")

local poll_spool = os.tmpname()
local poll_app = ll.new({token="test", spool_path=poll_spool, policy_source=[[
function transform(update) update.message.text = "poll-normalized"; return update end
function route() return {allow=true, handler="poll-route"} end
]]})
local poll_routed = false
poll_app:route("poll-route", function(ctx) poll_routed = ctx.text == "poll-normalized" end)
poll_app.running = true
poll_app.transport.poll = function() poll_app.running=false; return {{update_id=31, message={text="raw", chat={id=7}}}} end
assert(poll_app:run_polling())
assert(poll_app.queue.poll_offset == 32 and poll_routed,
  "durable polling must apply transform and policy route before checkpointing")
os.remove(poll_spool); os.remove(poll_spool .. ".offset")

local dropped_spool = os.tmpname()
local dropped_poll = ll.new({token="test", spool_path=dropped_spool,
  policy_source="function transform(update) update.update_id=999; return update end"})
dropped_poll.running = true
dropped_poll.transport.poll = function() dropped_poll.running=false; return {{update_id=32}} end
assert(dropped_poll:run_polling())
assert(dropped_poll.queue.depth and dropped_poll.queue:depth() == 0 and dropped_poll.queue.poll_offset == 33,
  "a transform that changes update_id must be dropped while safely advancing polling offset")
os.remove(dropped_spool); os.remove(dropped_spool .. ".offset")

local rich_limit = Policy.new()
assert(rich_limit:reload("function render_rich(input) return input end"))
local rich, rich_error = rich_limit:render_rich({text=string.rep("x", 270000)})
assert(rich == nil and rich_error:find("256 KiB", 1, true))

print("Lua policy tests passed")
