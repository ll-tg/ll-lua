local M = {}
M.__index = M

local DEFAULT_MAX_BYTES = 1024 * 1024
local DEFAULT_INSTRUCTION_LIMIT = 200000
local MAX_CONVERSION_DEPTH = 64
local MAX_CONVERSION_NODES = 100000

local safe_math = {}
for key, value in pairs(math) do safe_math[key] = value end
safe_math.randomseed = nil
local safe_string = {}
for key, value in pairs(string) do safe_string[key] = value end
local safe_table = {}
for key, value in pairs(table) do safe_table[key] = value end

local function clone(value, seen, depth, nodes)
  depth = depth or 0
  nodes = nodes or {count=0}
  assert(depth <= MAX_CONVERSION_DEPTH, "policy value exceeds conversion depth")
  nodes.count = nodes.count + 1
  assert(nodes.count <= MAX_CONVERSION_NODES, "policy value exceeds conversion node limit")
  if type(value) ~= "table" then
    local kind = type(value)
    assert(kind == "nil" or kind == "boolean" or kind == "string" or kind == "number",
      "policy values must contain only JSON-compatible values")
    assert(kind ~= "number" or value == value and value ~= math.huge and value ~= -math.huge,
      "policy values cannot contain non-finite numbers")
    return value
  end
  seen = seen or {}
  assert(not seen[value], "policy value contains a cycle")
  seen[value] = true
  local result = {}
  for key, item in pairs(value) do
    local key_type = type(key)
    assert(key_type == "string" or key_type == "number", "policy table keys must be strings or numbers")
    result[key] = clone(item, seen, depth + 1, nodes)
  end
  seen[value] = nil
  return result
end

local function policy_environment()
  local env = {
    assert=assert, error=error, ipairs=ipairs, next=next, pairs=pairs,
    select=select, tonumber=tonumber, tostring=tostring, type=type,
    unpack=table.unpack or unpack,
    math=safe_math, string=safe_string, table=safe_table,
  }
  env._G = env
  return env
end

local function bounded_call(limit, fn)
  local quantum = 1000
  local remaining = limit
  local old_hook, old_mask, old_count = debug.gethook()
  debug.sethook(function()
    remaining = remaining - quantum
    if remaining <= 0 then error("policy instruction limit exceeded", 0) end
  end, "", quantum)
  local result = table.pack(xpcall(fn, function(err) return tostring(err) end))
  debug.sethook(old_hook, old_mask, old_count)
  if not result[1] then return false, result[2] end
  return true, result[2]
end

local function normalize_source(source, max_bytes)
  assert(type(source) == "string" and #source > 0, "Lua policy is empty")
  assert(#source <= max_bytes, "Lua policy exceeds size limit")
  return source
end

function M.new(options)
  options = options or {}
  local max_bytes = tonumber(options.max_bytes) or DEFAULT_MAX_BYTES
  local instruction_limit = tonumber(options.instruction_limit) or DEFAULT_INSTRUCTION_LIMIT
  local RateLimiter = require("ll-lua.policy_rate_limiter")
  assert(max_bytes > 0 and max_bytes % 1 == 0, "policy max_bytes must be a positive integer")
  assert(instruction_limit >= 1000 and instruction_limit % 1 == 0,
    "policy instruction_limit must be an integer of at least 1000")
  return setmetatable({active=nil, version=0, max_bytes=max_bytes,
    instruction_limit=instruction_limit, source=nil, path=nil,
    rate_limiter=RateLimiter.new({capacity=options.rate_capacity,
      refill_per_second=options.rate_refill_per_second,
      max_buckets=options.rate_max_buckets, clock=options.rate_clock})}, M)
end

function M:prepare(source)
  source = normalize_source(source, self.max_bytes)
  local env = policy_environment()
  local chunk, compile_error = load(source, "@lua-policy", "t", env)
  assert(chunk, "Lua policy compile: " .. tostring(compile_error))
  local ran, run_error = bounded_call(self.instruction_limit, chunk)
  assert(ran, "Lua policy initialization: " .. tostring(run_error))
  return {env=env, source=source}
end

function M:install(candidate, path)
  assert(type(candidate) == "table" and type(candidate.env) == "table", "invalid prepared policy")
  self.active = candidate.env
  self.source = candidate.source
  self.path = path
  self.version = self.version + 1
  return self.version
end

function M:reload(source)
  local ok, candidate = pcall(self.prepare, self, source)
  if not ok then return nil, candidate end
  self:install(candidate)
  return true
end

function M:prepare_file(path)
  assert(type(path) == "string" and path ~= "", "Lua policy path is required")
  local handle, err = io.open(path, "rb")
  assert(handle, "read Lua policy: " .. tostring(err))
  local source = handle:read(self.max_bytes + 1)
  handle:close()
  source = normalize_source(source, self.max_bytes)
  local candidate = self:prepare(source)
  candidate.path = path
  return candidate
end

function M:reload_file(path)
  local ok, candidate = pcall(self.prepare_file, self, path)
  if not ok then return nil, candidate end
  self:install(candidate, path)
  return true
end

function M:close()
  self.active, self.source, self.path = nil, nil, nil
end

function M:_call(name, input)
  local env = self.active
  if not env then return nil end
  local fn = env[name]
  if fn == nil then return nil end
  if type(fn) ~= "function" then return nil, "Lua policy " .. name .. " must be a function" end
  local argument = clone(input)
  local ran, result = bounded_call(self.instruction_limit, function() return fn(argument) end)
  if not ran then return nil, "Lua " .. name .. ": " .. tostring(result) end
  if result ~= nil then
    local copied, conversion_error = pcall(clone, result)
    if not copied then return nil, "Lua " .. name .. " output: " .. tostring(conversion_error) end
    result = conversion_error
  end
  return result
end

function M:transform(update)
  local input, copy_error = pcall(clone, update)
  if not input then return nil, "Lua transform input: " .. tostring(copy_error) end
  local output, err = self:_call("transform", copy_error)
  if err then return nil, err end
  if output == nil then return copy_error end
  if type(output) ~= "table" then return nil, "Lua transform output must be an object" end
  return output
end

function M:route(update)
  local output, err = self:_call("route", update)
  if err then return nil, err end
  local decision = {allow=true, handler="", priority=0}
  if output == nil then return decision end
  if type(output) == "table" then
    if output.allow ~= nil then decision.allow = output.allow == true end
    if output.handler ~= nil then decision.handler = tostring(output.handler) end
    if output.priority ~= nil then decision.priority = math.tointeger(tonumber(output.priority) or 0) or 0 end
  end
  return decision
end

function M:authorize(principal, capability, update)
  local output, err = self:_call("authorize", {principal=principal, capability=capability, update=update})
  if err then return nil, err end
  return output == nil or output == true
end

function M:rate(update)
  local output, err = self:_call("rate", {update=update})
  if err then return nil, err end
  local decision = {allow=true, bucket="", cost=1}
  if type(output) == "table" then
    if output.allow ~= nil then decision.allow = output.allow == true end
    if output.bucket ~= nil then decision.bucket = tostring(output.bucket) end
    if output.cost ~= nil then
      local cost = tonumber(output.cost)
      decision.cost = cost and math.tointeger(cost) or nil
      if not decision.cost or decision.cost < 1 then
        return nil, "Lua rate cost must be a positive integer"
      end
    end
  end
  if #decision.bucket > 128 then return nil, "Lua rate bucket exceeds 128 bytes" end
  return decision
end

function M:enforce_rate(decision)
  if type(decision) ~= "table" or decision.allow ~= true then
    return nil, "invalid Lua rate decision"
  end
  return self.rate_limiter:take(decision.bucket, decision.cost)
end

function M:before_update(update)
  local output, err = self:_call("before_update", update)
  if err then return nil, err end
  local decision = {allow=true, reason="", tags={}}
  if type(output) == "table" then
    if output.allow ~= nil then decision.allow = output.allow == true end
    if output.reason ~= nil then decision.reason = tostring(output.reason):sub(1, 256) end
    if type(output.tags) == "table" then
      for i=1, math.min(#output.tags, 16) do
        local tag = tostring(output.tags[i]):sub(1, 64)
        if tag ~= "" then decision.tags[#decision.tags+1] = tag end
      end
    end
  end
  return decision
end

function M:feature_enabled(name, context)
  if type(name) ~= "string" or name:match("^%s*$") or #name > 128 then
    return nil, "invalid feature name"
  end
  local output, err = self:_call("feature_enabled", {name=name, context=context or {}})
  if err then return nil, err end
  return output == true
end

function M:render_rich(input)
  local output, err = self:_call("render_rich", input)
  if err then return nil, err end
  if output == nil then return clone(input) end
  if type(output) ~= "table" then return nil, "Lua render_rich output must be an object" end
  local encoded_ok, encoded = pcall(require("ll-lua.json").encode, output)
  if not encoded_ok then return nil, "Lua render_rich output: " .. tostring(encoded) end
  if #encoded > 256 * 1024 then return nil, "Lua render_rich output exceeds 256 KiB" end
  return output
end

return M
