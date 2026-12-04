local M = {}
M.__index = M

local function default_clock()
  local ok, socket = pcall(require, "socket")
  if ok and type(socket.gettime) == "function" then return socket.gettime() end
  return os.time()
end

function M.new(clock)
  assert(clock == nil or type(clock) == "function", "scheduler clock must be a function")
  return setmetatable({tasks = {}, clock = clock or default_clock, active = false}, M)
end

-- Add a callback invoked with owner whenever interval seconds have elapsed.
-- Tasks are cooperative and execute synchronously when tick() is called.
function M:add(interval, callback)
  interval = tonumber(interval)
  assert(interval and interval > 0 and interval < math.huge, "scheduler interval must be positive and finite")
  assert(type(callback) == "function", "scheduler callback must be a function")
  local task = {interval = interval, callback = callback}
  self.tasks[#self.tasks + 1] = task
  if self.active then task.next_at = self.clock() + interval end
  return task
end

-- Start (or restart) the schedule, counting intervals from this point.
function M:start()
  local now = self.clock()
  self.active = true
  for _, task in ipairs(self.tasks) do task.next_at = now + task.interval end
end

function M:stop()
  self.active = false
  for _, task in ipairs(self.tasks) do task.next_at = nil end
end

-- Run due callbacks once. Missed intervals are coalesced rather than replayed.
-- Returns the number run and a list of callback errors.
function M:tick(owner)
  if not self.active then return 0, {} end
  local now, ran, errors = self.clock(), 0, {}
  for _, task in ipairs(self.tasks) do
    if not self.active then break end
    if task.next_at and now >= task.next_at then
      task.next_at = now + task.interval
      ran = ran + 1
      local ok, err = pcall(task.callback, owner)
      if not ok then errors[#errors + 1] = tostring(err) end
    end
  end
  return ran, errors
end

return M
