# Lua target conformance notes

This document inventories the Lua implementation and its known boundaries; it does not claim complete feature or behavioral coverage. See [DSL.md](DSL.md), [API.md](API.md), and the shared shortest-syntax guide for detailed syntax rules.

## Confirmed capabilities

| Area | Lua target behavior | Qualification |
|---|---|---|
| Shortest syntax | Raw method-free DSL may be placed directly in a `.lua`-named entrypoint; the launcher detects it by content. | This is Lua-target support, not a cross-runtime source compatibility guarantee. |
| API catalog/schema | Generated Lua catalog and parameter metadata support route/method mapping, positional order, required/unknown-field checks, and broad metadata type checks. | Semantic validation is bounded; Telegram remains authoritative for constraints not locally implemented. |
| Requests and forms | `app:call` keeps JSON POST (or multipart for local uploads); `app:call_get` uses curl `-G`/`--data-urlencode`; `app:call_form` uses URL-encoded POST fields, switching to multipart only when local uploads require it. Each has a `_checked` variant that additionally enforces the generated method catalog's required and allowed fields. | GET rejects local file uploads. These are Telegram Bot API request methods, not HTTP form submissions from bot users. The schema-checked variants depend on the generated local catalog; semantic validation remains bounded. |
| File upload | Relative local upload paths are restricted to `file_root`, including symlink containment checks, regular-file checks, and a 16 MiB bound. URLs and Telegram file IDs remain references. | See `docs/API.md`; this is not arbitrary filesystem access. |
| Request pacing and errors | The transport uses a configured request rate limiter. Telegram API failures are raised as structured Lua error tables (including method, description, error code, response parameters, `retry_after`, attempts, and retryability); `tostring(error)` remains descriptive for existing handlers and the worker queue. Direct GET calls automatically honor valid 429 `retry_after` responses for a conservative read-only method allowlist, with bounded attempts and delay. | `api_retry_max_retries` defaults to 2 (0 disables direct retries; valid range 0–5); `api_retry_max_delay_seconds` defaults to 30 (valid range 1–300). Only allowlisted read-only methods through `call_get` / `call_get_checked` are eligible; POST/form calls, mutations, and `getUpdates` are never retried. An invalid or over-limit `retry_after` fails immediately without retry. This Lua behavior is an intentional extension, not verified parity with the Go reference, whose direct API transport makes one request and exposes response metadata without automatic retry. |
| Third-party Lua modules | Application code can use Lua's ordinary `require`; `package.path` resolves Lua modules and `package.cpath` native modules. | Dependencies are not inferred or automatically installed. See the dependency guidance in `docs/DSL.md`. |
| Runtime | Polling/webhook, queues/retries, binary queue/dedup persistence, size-bounded optional dead-letter storage, health/metrics (including queue depth/in-flight, durability, spool bytes, and uptime), policy hooks, cooperative coroutine workers, and process-local interval tasks exist. | With no DLQ path, exhausted updates are retained and retried; `max_retries=0` is unlimited. Scheduled callbacks run synchronously on the event loop and may be delayed by blocking polling; there is no parallel worker/process scheduler. |

## Deliberate or known gaps

- Foreign-language `@language` blocks and language-specific route targets are rejected; no cross-language execution shim is provided. Lua blocks are a separate supported, permission-gated feature.
- The Lua semantic validator is intentionally bounded. API constraints without a local validation rule can be rejected by Telegram.
- This implementation does not provide an mTLS gRPC bridge, process isolation, rolling deployment tooling, or host-native installers; deployments may provide these through external infrastructure.
- Exact reference gap: the Go API client does not automatically retry a direct API call; its response type carries `retry_after`, while its worker retry loop uses configured exponential backoff and does not consume that Telegram value. Lua now adds bounded direct retries only for allowlisted read-only GET methods, but this new behavior is not a claim of Go parity. The allowlist is intentionally conservative and excludes `getUpdates` because it advances a polling cursor. Lua worker retry behavior remains separate and can still repeat handler side effects; handlers must remain duplicate-safe.
- No Windows/macOS production validation or cross-platform guarantee is claimed.

## Dependency installation

Use native Lua modules and the target deployment's Lua package tooling. For example, install an application dependency with LuaRocks, then expose its module paths through `LUA_PATH` and/or `LUA_CPATH` (or the environment emitted by `luarocks path --lua-version 5.4`). The runtime's optional LuaSocket requirement is also a native Lua module loaded with `require("socket")`; it is needed for webhook listening and polling backoff. The repository does not provision dependencies automatically. Do not add a foreign-language package manager or bridge to satisfy Lua imports.

## Verification record

In the disposable sandbox, Lua 5.4 and the native LuaSocket 3.1.0 package were installed for the first-pass verification; neither installation changed repository dependency manifests. The recorded baseline passed `lua tasks.lua check`, `lua tasks.lua test` (smoke, conformance, runtime, scheduler, coordination, and policy suites), and `git diff --check`. This run does not certify Windows/macOS or production deployments.
