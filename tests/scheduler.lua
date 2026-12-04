local Scheduler = require("ll-lua.scheduler")

local now = 0
local scheduler = Scheduler.new(function() return now end)
local valid = pcall(function() scheduler:add(0, function() end) end)
assert(not valid, "zero intervals must be rejected")
valid = pcall(function() scheduler:add(1, true) end)
assert(not valid, "non-function callbacks must be rejected")

local calls, got_owner, owner = 0, nil, {}
scheduler:add(2, function(app) calls = calls + 1; got_owner = app end)
scheduler:add(1, function() error("isolated task failure") end)
scheduler:start()
local n, errors = scheduler:tick(owner)
assert(n == 0 and #errors == 0 and calls == 0, "tasks must wait for the first interval")
now = 1
n, errors = scheduler:tick(owner)
assert(n == 1 and #errors == 1 and calls == 0, "due tasks should run and isolate callback failures")
now = 2
n, errors = scheduler:tick(owner)
assert(n == 2 and #errors == 1 and calls == 1 and got_owner == owner,
  "the task should run with its owner when due")
now = 20
n = scheduler:tick(owner)
assert(n == 2 and calls == 2, "missed intervals should be coalesced to one execution per tick")
scheduler:stop()
n = scheduler:tick(owner)
assert(n == 0, "stopped schedules must not run")
scheduler:start()
now = 20.5
n = scheduler:tick(owner)
assert(n == 0, "restart should reset task deadlines")
now = 22
n = scheduler:tick(owner)
assert(n == 2 and calls == 3, "restarted schedules should resume after their intervals")
local ll = require("ll-lua")
local app_now, app_calls = 30, 0
local app = ll.new({scheduler_clock=function() return app_now end})
assert(app:every(2, function(runtime) assert(runtime == app); app_calls = app_calls + 1 end) == app)
app.scheduler:start()
app_now = 32
app:_tick_scheduler()
assert(app_calls == 1, "app:every should wire callbacks into runtime scheduler ticks")
app:every(1, function() error("runtime callback failure") end)
app_now = 33
app:_tick_scheduler()
assert(app_calls == 1 and app.last_scheduler_error:find("runtime callback failure", 1, true),
  "runtime tick should expose callback failures without stopping other tasks")
app.scheduler:stop()

local runtime_now, runtime_calls = 40, 0
local runtime_app = ll.new({scheduler_clock=function() return runtime_now end})
runtime_app:every(1, function() runtime_calls = runtime_calls + 1 end)
runtime_app.run_webhook = function(self)
  assert(self.scheduler.active, "Bot:run should start scheduled tasks before entering the runtime loop")
  runtime_now = 41
  self:_tick_scheduler()
  self.running = false
  self.ready = false
  return true
end
local run_ok = runtime_app:run()
assert(run_ok and runtime_calls == 1 and not runtime_app.scheduler.active,
  "Bot:run should tick and stop its scheduler when the runtime loop returns")

local failing_app = ll.new({scheduler_clock=function() return runtime_now end})
failing_app:every(1, function() end)
failing_app.run_webhook = function() error("runtime startup failure") end
local run_succeeded, run_error = pcall(function() failing_app:run() end)
assert(not run_succeeded and tostring(run_error):find("runtime startup failure", 1, true)
  and not failing_app.scheduler.active and not failing_app.running and not failing_app.ready,
  "Bot:run should stop the scheduler and reset readiness when runtime startup fails")

print("Lua scheduler tests passed")
