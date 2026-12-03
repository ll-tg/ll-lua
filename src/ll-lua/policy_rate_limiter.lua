local M = {}
M.__index = M

local DEFAULT_CAPACITY = 60
local DEFAULT_REFILL_PER_SECOND = 1
local DEFAULT_MAX_BUCKETS = 1024
local MAX_CAPACITY = 1000000
local MAX_BUCKETS = 100000
local MAX_BUCKET_NAME_BYTES = 128

local function finite_number(value)
  return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function default_clock()
  local ok, socket = pcall(require, "socket")
  if ok and type(socket.gettime) == "function" then return socket.gettime() end
  return os.time()
end

function M.new(options)
  options = options or {}
  local capacity = tonumber(options.capacity) or DEFAULT_CAPACITY
  local refill_per_second = tonumber(options.refill_per_second)
  if refill_per_second == nil then refill_per_second = DEFAULT_REFILL_PER_SECOND end
  local max_buckets = tonumber(options.max_buckets) or DEFAULT_MAX_BUCKETS
  local clock = options.clock or default_clock

  assert(finite_number(capacity) and capacity >= 1 and capacity <= MAX_CAPACITY and capacity % 1 == 0,
    "policy_rate_capacity must be an integer from 1 to 1000000")
  assert(finite_number(refill_per_second) and refill_per_second >= 0,
    "policy_rate_refill_per_second must be a finite non-negative number")
  assert(finite_number(max_buckets) and max_buckets >= 1 and max_buckets <= MAX_BUCKETS and max_buckets % 1 == 0,
    "policy_rate_max_buckets must be an integer from 1 to 100000")
  assert(type(clock) == "function", "policy_rate_clock must be a function")

  return setmetatable({capacity=capacity, refill_per_second=refill_per_second,
    max_buckets=max_buckets, clock=clock, buckets={}, bucket_count=0}, M)
end

function M:take(bucket_name, cost)
  if type(bucket_name) ~= "string" then return nil, "policy rate bucket must be a string" end
  if bucket_name == "" then return true end
  if #bucket_name > MAX_BUCKET_NAME_BYTES then
    return nil, "policy rate bucket exceeds 128 bytes"
  end
  if type(cost) ~= "number" or not finite_number(cost) or cost < 1 or cost % 1 ~= 0 then
    return nil, "policy rate cost must be a positive integer"
  end
  if cost > self.capacity then
    return false, "Lua policy rate limit exceeded: cost exceeds bucket capacity"
  end

  local ok, now = pcall(self.clock)
  if not ok or not finite_number(now) then
    return nil, "policy rate clock failed or returned a non-finite time"
  end

  local state = self.buckets[bucket_name]
  if not state then
    if self.bucket_count >= self.max_buckets then
      return false, "Lua policy rate bucket limit exceeded"
    end
    state = {tokens=self.capacity, updated_at=now}
    self.buckets[bucket_name] = state
    self.bucket_count = self.bucket_count + 1
  else
    -- Clock rollback cannot create tokens. Continue from the last observed time.
    if now < state.updated_at then now = state.updated_at end
    local elapsed = now - state.updated_at
    if elapsed > 0 then
      state.tokens = math.min(self.capacity, state.tokens + elapsed * self.refill_per_second)
      state.updated_at = now
    end
  end

  if state.tokens < cost then
    return false, "Lua policy rate limit exceeded for bucket " .. bucket_name
  end
  state.tokens = state.tokens - cost
  return true
end

return M
