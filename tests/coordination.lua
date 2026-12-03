local Coordination = require("ll-lua.coordination")
local ll = require("ll-lua")

local backend = Coordination.memory_backend()
local a = Coordination.new(backend, "node-a", {member_ttl=10, lease_ttl=5})
local b = Coordination.new(backend, "node-b", {member_ttl=10, lease_ttl=5})
assert(a:heartbeat(0, "a") and b:heartbeat(0, "b"))

-- A shared atomic backend permits only one live owner for a lease key.
local acquired, first = a:acquire("bot", 0, 5)
assert(acquired and first.epoch == 1 and first.expires_at == 5)
local denied, denial = b:acquire("bot", 1, 5)
assert(not denied and denial == "lease held by another node")
assert(a:renew(4, 5))
local renewed = backend.leases.bot
assert(renewed.epoch == first.epoch and renewed.expires_at == 9,
  "renewal must extend the same fencing epoch")
local still_denied = b:acquire("bot", 8, 5)
assert(not still_denied, "a lease must remain exclusive before expiry")

local takeover, second = b:acquire("bot", 9, 5)
assert(takeover and second.epoch == 2, "expired lease takeover must advance fencing epoch")
local stale, stale_err = a:renew(10, 5)
assert(not stale and stale_err == "lease lost or expired", "old owner renewal must be fenced out")
assert(b:renew(10, 5) and backend.leases.bot.epoch == 2)
assert(a:release() and backend.leases.bot.node_id == "node-b",
  "a former owner cannot release a successor's lease")
assert(b:release())
local recovered, third = a:acquire("bot", 11, 5)
assert(recovered and third.epoch == 3, "released leases must be recoverable with a newer epoch")
assert(a:release())

-- Membership uses heartbeat freshness, and ownership is deterministic for a
-- fixed sorted membership view. Stale members disappear after the TTL.
local owner_a = assert(a:owner("conversation:42", 5))
local owner_b = assert(b:owner("conversation:42", 5))
assert(owner_a.id == owner_b.id, "members must compute the same deterministic owner")
local fresh = assert(a:healthy_nodes(5))
assert(#fresh == 2 and fresh[1].id == "node-a" and fresh[2].id == "node-b")
local stale_nodes = assert(a:healthy_nodes(11))
assert(#stale_nodes == 0, "expired heartbeats must not remain healthy")
assert(a:heartbeat(11, "a"))
local recovered_nodes = assert(a:healthy_nodes(11))
assert(#recovered_nodes == 1 and recovered_nodes[1].id == "node-a")

-- Shared-queue backend contract: an outstanding claim is exclusive; expiry or
-- explicit release restores its records for at-least-once recovery.
assert(a:enqueue("node-a", {update_id=71, value="first"}))
assert(a:enqueue("node-a", {update_id=72, value="second"}))
local claim = assert(a:claim("node-a", 20, 5))
assert(#claim.items == 2 and claim.items[1].update_id == 71)
local stolen_ack, stolen_ack_err = b:ack_claim(claim.token)
assert(not stolen_ack and stolen_ack_err == "queue claim belongs to another node")
local competing_claim, empty_err = b:claim("node-a", 21, 5)
assert(not competing_claim and empty_err == "queue empty")
local recovered_claim = assert(b:claim("node-a", 25, 5))
assert(#recovered_claim.items == 2 and recovered_claim.items[2].update_id == 72)
assert(b:ack_claim(recovered_claim.token))
local no_duplicates, queue_empty = b:claim("node-a", 26, 5)
assert(not no_duplicates and queue_empty == "queue empty")
assert(a:enqueue("node-a", {update_id=73}))
local releasable = assert(a:claim("node-a", 30, 5))
assert(a:release_claim(releasable.token))
local after_release = assert(b:claim("node-a", 31, 5))
assert(after_release.items[1].update_id == 73 and b:ack_claim(after_release.token))

-- Backend failures are surfaced and recover cleanly instead of granting local
-- ownership based on a failed coordination call.
local original_heartbeat = backend.heartbeat
backend.heartbeat = function() return nil, "backend unavailable" end
local healthy, heartbeat_err = a:heartbeat(40)
assert(not healthy and heartbeat_err == "backend unavailable")
backend.heartbeat = original_heartbeat
assert(a:heartbeat(40))

-- Runtime shared_queue opt-in routes ordinary native enqueue by chat ownership,
-- then the owning node claims and transfers it into its worker queue.
local queue_backend = Coordination.memory_backend()
local queue_time = 50
local node_a = ll.new({token="test", mode="webhook", shared_queue=true,
  coordination_backend=queue_backend, node_id="node-a",
  coordination_clock=function() return queue_time end})
local node_b = ll.new({token="test", mode="webhook", shared_queue=true,
  coordination_backend=queue_backend, node_id="node-b",
  coordination_clock=function() return queue_time end})
assert(node_a.coordination:heartbeat() and node_b.coordination:heartbeat())
local remote_chat
for chat_id = 1, 100 do
  local owner = assert(node_a.coordination:owner(tostring(chat_id)))
  if owner.id == "node-b" then remote_chat = chat_id; break end
end
assert(remote_chat, "expected a deterministic chat key owned by the second node")
assert(node_a:enqueue({update_id=81, chat_id=remote_chat}))
assert(node_a.queue:depth() == 0, "remote-owned updates must not be consumed by the sender")
assert(node_b:_drain_shared_queue() == 1)
local routed, routed_token = node_b.queue:pop()
assert(routed and routed.update_id == 81 and routed.chat_id == remote_chat)
assert(node_b.queue:ack(routed_token))

-- Runtime opt-in: one polling runtime holds the lease while another cannot
-- start. Stop releases it, allowing the standby runtime to take over.
local runtime_backend = Coordination.memory_backend()
local runtime_time, primary_polls = 100, 0
local primary = ll.new({token="test", mode="polling", poll_timeout=0,
  poller_lease_key="telegram-bot", poller_lease_ttl=10,
  coordination_backend=runtime_backend, node_id="primary",
  coordination_clock=function() return runtime_time end})
primary.transport.poll = function()
  primary_polls = primary_polls + 1
  if primary_polls == 1 then runtime_time = 104
  else primary.running = false end
  return {}
end
assert(primary:run())
assert(runtime_backend.leases["telegram-bot"].node_id == "primary" and
  runtime_backend.leases["telegram-bot"].expires_at == 114,
  "runtime must renew its poller lease between poll cycles")
local standby = ll.new({token="test", mode="polling", poll_timeout=0,
  poller_lease_key="telegram-bot", poller_lease_ttl=10,
  coordination_backend=runtime_backend, node_id="standby",
  coordination_clock=function() return runtime_time end})
local started, start_err = standby:run()
assert(not started and start_err:match("poller lease unavailable"),
  "a second poller must not start while the shared lease is active")
assert(primary:stop())
standby.transport.poll = function()
  standby.running = false
  return {}
end
assert(standby:run(), "standby should recover ownership after release")
assert(runtime_backend.leases["telegram-bot"].node_id == "standby")
assert(standby:stop())

-- Lease renewal failure is fail-closed in the runtime and cannot be mistaken
-- for continued poller ownership.
local failing_backend = Coordination.memory_backend()
local poller = ll.new({token="test", mode="polling", poll_timeout=0,
  poller_lease_key="failing-bot", poller_lease_ttl=10,
  coordination_backend=failing_backend, node_id="poller"})
assert(poller:_coordination_start())
local original_renew = failing_backend.renew_lease
failing_backend.renew_lease = function() return nil, "simulated storage outage" end
poller.running = true
local tick, tick_err = poller:run_polling()
assert(not tick and tick_err:match("poller lease lost"))
assert(not poller.running and not poller.ready,
  "the polling runtime must stop when it can no longer renew ownership")
failing_backend.renew_lease = original_renew
local successor = Coordination.new(failing_backend, "successor", {lease_ttl=10})
local successor_acquired = successor:acquire("failing-bot", os.time() + 11, 10)
assert(successor_acquired, "another node can recover after failed owner lease expires")
assert(poller:stop())
assert(successor:release())

print("Lua coordination tests passed")
