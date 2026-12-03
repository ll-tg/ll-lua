local M = {}
M.__index = M

function M.new(limit, window, clock, sleep)
  limit = tonumber(limit) or 0
  window = tonumber(window) or 1
  assert(limit >= 0 and limit % 1 == 0, "request_rate_limit must be a non-negative integer")
  assert(window > 0, "request_rate_window must be greater than zero")
  return setmetatable({limit=limit, window=window, clock=clock or os.time, sleep=sleep, started=nil, count=0}, M)
end

function M:acquire()
  if self.limit == 0 then return 0 end
  local now = self.clock()
  if not self.started or now - self.started >= self.window then
    self.started, self.count = now, 0
  end
  if self.count >= self.limit then
    local delay = self.window - (now - self.started)
    if delay > 0 then
      local sleep = self.sleep
      if not sleep then
        local ok, socket = pcall(require, "socket")
        assert(ok and type(socket.sleep) == "function", "request rate limit reached; rate-limited calls require LuaSocket")
        sleep = socket.sleep
      end
      sleep(delay)
      now = self.clock()
      if now - self.started < self.window then
        -- Accommodate coarse wall clocks without spinning or releasing early.
        self.started = now - self.window
      end
    end
    self.started, self.count = now, 0
  end
  self.count = self.count + 1
  return 0
end

return M
