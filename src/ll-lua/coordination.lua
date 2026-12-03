-- Coordination backend contract for optional cluster-aware deployments.
-- A production backend MUST make lease operations, heartbeats, and queue claims
-- atomic and durable across every participating process. node_id must uniquely
-- identify a process. The included memory backend is process-local and is only
-- a reference/test implementation.
local M = {}
local Coordinator = {}; Coordinator.__index = Coordinator
local Memory = {}; Memory.__index = Memory

local REQUIRED = {"heartbeat", "members", "acquire_lease", "renew_lease", "release_lease"}

function M.new(backend, node_id, options)
  assert(type(backend) == "table", "coordination backend must be a table")
  assert(type(node_id) == "string" and node_id ~= "", "coordination node_id is required")
  for _, name in ipairs(REQUIRED) do
    assert(type(backend[name]) == "function", "coordination backend missing " .. name)
  end
  options = options or {}
  return setmetatable({backend=backend, node_id=node_id,
    member_ttl=tonumber(options.member_ttl) or 30,
    lease_ttl=tonumber(options.lease_ttl) or 60,
    lease_key=options.lease_key, lease_epoch=nil, clock=options.clock or os.time}, Coordinator)
end

function Coordinator:now() return self.clock() end

local function invoke(backend, name, ...)
  local fn = backend[name]
  if type(fn) ~= "function" then return nil, "coordination backend missing " .. name end
  local ok, a, b = pcall(fn, backend, ...)
  if not ok then return nil, tostring(a) end
  return a, b
end

function Coordinator:heartbeat(now, address)
  return invoke(self.backend, "heartbeat", self.node_id, address, now or self:now())
end

function Coordinator:healthy_nodes(now)
  local nodes, err = invoke(self.backend, "members", now or self:now(), self.member_ttl)
  if not nodes then return nil, err end
  table.sort(nodes, function(a, b) return a.id < b.id end)
  return nodes
end

local function fnv32(text)
  local hash = 2166136261
  for i = 1, #text do hash = ((hash ~ text:byte(i)) * 16777619) & 0xffffffff end
  return hash
end

function Coordinator:owner(key, now)
  if type(key) ~= "string" then key = tostring(key) end
  local nodes, err = self:healthy_nodes(now)
  if not nodes then return nil, err end
  local owner, best
  for _, node in ipairs(nodes) do
    local score = fnv32(key .. "\0" .. node.id)
    if best == nil or score > best then owner, best = node, score end
  end
  return owner
end

function Coordinator:acquire(key, now, ttl)
  key = key or self.lease_key
  if type(key) ~= "string" or key == "" then return nil, "lease key is required" end
  ttl = tonumber(ttl) or self.lease_ttl
  if ttl <= 0 then return nil, "lease ttl must be positive" end
  now = now or self:now()
  local record, err = invoke(self.backend, "acquire_lease", key, self.node_id, now, ttl)
  if not record then return nil, err or "lease not acquired" end
  self.lease_key, self.lease_epoch = key, record.epoch
  return true, record
end

function Coordinator:renew(now, ttl)
  if not self.lease_key or not self.lease_epoch then return nil, "no lease is held" end
  ttl = tonumber(ttl) or self.lease_ttl
  if ttl <= 0 then return nil, "lease ttl must be positive" end
  local record, err = invoke(self.backend, "renew_lease", self.lease_key, self.node_id,
    self.lease_epoch, now or self:now(), ttl)
  if not record then self.lease_epoch = nil; return nil, err or "lease renewal failed" end
  return true, record
end

function Coordinator:release()
  if not self.lease_key or not self.lease_epoch then return true end
  local ok, err = invoke(self.backend, "release_lease", self.lease_key, self.node_id, self.lease_epoch)
  if ok then self.lease_epoch = nil end
  return ok, err
end

function Coordinator:enqueue(owner, item)
  if type(owner) ~= "string" or owner == "" then return nil, "queue owner is required" end
  if type(item) ~= "table" then return nil, "queue item must be a table" end
  return invoke(self.backend, "append_queue", owner, item)
end

function Coordinator:claim(owner, now, ttl, limit)
  if type(owner) ~= "string" or owner == "" then return nil, "queue owner is required" end
  return invoke(self.backend, "claim_queue", owner, self.node_id, now or self:now(),
    tonumber(ttl) or self.lease_ttl, limit)
end

function Coordinator:ack_claim(token)
  return invoke(self.backend, "ack_queue", token, self.node_id)
end

function Coordinator:release_claim(token)
  return invoke(self.backend, "release_queue", token, self.node_id)
end

function M.memory_backend()
  return setmetatable({nodes={}, leases={}, queues={}, claims={}, next_claim=0}, Memory)
end

local function valid_time_ttl(now, ttl)
  return type(now) == "number" and type(ttl) == "number" and ttl > 0
end

function Memory:heartbeat(id, address, now)
  if type(id) ~= "string" or id == "" or type(now) ~= "number" then return nil, "invalid heartbeat" end
  self.nodes[id] = {id=id, address=address, healthy=true, last_seen=now}
  return true
end

function Memory:members(now, ttl)
  if not valid_time_ttl(now, ttl) then return nil, "invalid membership window" end
  local out = {}
  for id, node in pairs(self.nodes) do
    if node.healthy and now - node.last_seen < ttl then
      out[#out+1] = {id=id, address=node.address, healthy=true, last_seen=node.last_seen}
    end
  end
  return out
end

function Memory:acquire_lease(key, id, now, ttl)
  if type(key) ~= "string" or key == "" or not valid_time_ttl(now, ttl) then return nil, "invalid lease request" end
  local old = self.leases[key]
  if old and old.expires_at > now and old.node_id ~= id then return nil, "lease held by another node" end
  local epoch = old and old.epoch or 0
  if not old or old.expires_at <= now then epoch = epoch + 1 end
  local record = {key=key, node_id=id, epoch=epoch, expires_at=now+ttl}
  self.leases[key] = record
  return {key=key, node_id=id, epoch=epoch, expires_at=now+ttl}
end

function Memory:renew_lease(key, id, epoch, now, ttl)
  if not valid_time_ttl(now, ttl) then return nil, "invalid lease renewal" end
  local old = self.leases[key]
  if not old or old.node_id ~= id or old.epoch ~= epoch or old.expires_at <= now then
    return nil, "lease lost or expired"
  end
  old.expires_at = now + ttl
  return {key=key, node_id=id, epoch=epoch, expires_at=old.expires_at}
end

function Memory:release_lease(key, id, epoch)
  local old = self.leases[key]
  if not old then return true end
  if old.node_id ~= id or old.epoch ~= epoch then return nil, "lease owned by another node or epoch" end
  -- Keep an expired tombstone: dropping the epoch would let a later owner
  -- reuse a fencing token after a graceful release.
  old.node_id, old.expires_at = nil, 0
  return true
end

function Memory:append_queue(owner, item)
  local queue = self.queues[owner] or {}
  self.queues[owner] = queue
  queue[#queue+1] = item
  return true
end

function Memory:claim_queue(owner, claimant, now, ttl, limit)
  if not valid_time_ttl(now, ttl) then return nil, "invalid queue claim" end
  local queue = self.queues[owner] or {}
  self.queues[owner] = queue
  for token, claim in pairs(self.claims) do
    if claim.owner == owner and claim.expires_at <= now then
      for i = #claim.items, 1, -1 do table.insert(queue, 1, claim.items[i]) end
      self.claims[token] = nil
    end
  end
  if #queue == 0 then return nil, "queue empty" end
  local count = math.min(#queue, math.max(1, tonumber(limit) or #queue))
  self.next_claim = self.next_claim + 1
  local token = tostring(self.next_claim)
  local items = {}
  for i = 1, count do items[i] = queue[i] end
  local remaining = {}
  for i = count + 1, #queue do remaining[#remaining+1] = queue[i] end
  self.queues[owner] = remaining
  self.claims[token] = {owner=owner, claimant=claimant, items=items, expires_at=now+ttl}
  local copy = {}
  for i, item in ipairs(items) do copy[i] = item end
  return {token=token, items=copy, expires_at=now+ttl}
end

function Memory:ack_queue(token, claimant)
  local claim = self.claims[token]
  if not claim then return nil, "unknown queue claim" end
  if claim.claimant ~= claimant then return nil, "queue claim belongs to another node" end
  self.claims[token] = nil
  return true
end

function Memory:release_queue(token, claimant)
  local claim = self.claims[token]
  if not claim then return nil, "unknown queue claim" end
  if claim.claimant ~= claimant then return nil, "queue claim belongs to another node" end
  local queue = self.queues[claim.owner] or {}
  self.queues[claim.owner] = queue
  for i = #claim.items, 1, -1 do table.insert(queue, 1, claim.items[i]) end
  self.claims[token] = nil
  return true
end

M.Coordinator = Coordinator
M.MemoryBackend = Memory
return M
