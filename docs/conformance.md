# Lua target conformance notes

This document records the practical comparison with the sibling `lazygram` implementation as of this checkout. It describes the behavior present in this Lua repository; it is not a claim of complete feature or behavioral identity. See [DSL.md](DSL.md), [API.md](API.md), and the reference project's `docs/Shortest-Syntax.md` for their detailed syntax contracts.

## Confirmed capabilities

| Area | Lua target behavior | Qualification |
|---|---|---|
| Shortest syntax | Raw method-free DSL may be placed directly in a `.lua`-named entrypoint; the launcher detects it by content. | This is Lua-target support, not a cross-runtime source compatibility guarantee. |
| API catalog/schema | Generated Lua catalog and parameter metadata support route/method mapping, positional order, required/unknown-field checks, and broad metadata type checks. | Semantic validation is bounded; Telegram remains authoritative for constraints not locally implemented. |
| Requests and forms | `app:call` keeps JSON POST (or multipart for local uploads); `app:call_get` uses curl `-G`/`--data-urlencode`; `app:call_form` uses URL-encoded POST fields, switching to multipart only when local uploads require it. Each has a `_checked` variant that additionally enforces the generated method catalog's required and allowed fields. | GET rejects local file uploads. These are Telegram Bot API request methods, not HTTP form submissions from bot users. The schema-checked variants depend on the generated local catalog; semantic validation remains bounded. |
| File upload | Relative local upload paths are restricted to `file_root`, including symlink containment checks, regular-file checks, and a 16 MiB bound. URLs and Telegram file IDs remain references. | See `docs/API.md`; this is not arbitrary filesystem access. |
| Request pacing and errors | The transport uses a configured request rate limiter. Telegram API failure errors include method, description, error code, and `retry_after` when supplied. | Error details are represented in the raised error text; this is not a structured retry/backoff contract for API calls. |
| Third-party Lua modules | Application code can use Lua's ordinary `require`; `package.path` resolves Lua modules and `package.cpath` native modules. | Dependencies are not inferred or automatically installed. See the dependency guidance in `docs/DSL.md`. |
| Runtime | Polling/webhook, queues/retries, binary queue/dedup persistence, health/metrics, policy hooks, cooperative coroutine workers, and process-local interval tasks exist. | Scheduled callbacks run synchronously on the event loop and may be delayed by blocking polling; this is not the reference daemon's parallel worker/process scheduler. |

## Deliberate or known gaps

- Foreign-language `@language` blocks and language-specific route targets are rejected; no cross-language execution shim is provided. Lua blocks are a separate supported, permission-gated feature.
- The Lua semantic validator is not a complete reproduction of Go/Rust API validation. Cases without a local rule can be rejected by Telegram.
- Daemon-level facilities such as the reference deployment/cluster/security stack, mTLS gRPC bridge, process isolation, rolling deployment tooling, and host-native installers are not supplied here or are delegated to external infrastructure.
- API failures expose useful metadata in error text, but API transport errors are not yet a typed result with a built-in retry schedule. Request pacing does not imply automatic retry-after handling.
- No Windows/macOS production validation or cross-platform guarantee is claimed.

## Dependency installation

Use native Lua modules and the target deployment's Lua package tooling. For example, install an application dependency with LuaRocks, then expose its module paths through `LUA_PATH` and/or `LUA_CPATH` (or the environment emitted by `luarocks path --lua-version 5.4`). The runtime's optional LuaSocket requirement is also a native Lua module loaded with `require("socket")`; it is needed for webhook listening and polling backoff. The repository does not provision dependencies automatically. Do not add a foreign-language package manager or bridge to satisfy Lua imports.

## Verification record

In the disposable sandbox, Lua 5.4 and the native LuaSocket 3.1.0 package were installed for the first-pass verification; neither installation changed repository dependency manifests. `lua tasks.lua check` passed (24 Lua source files and 7 test files), `lua tasks.lua test` passed smoke, conformance, runtime, coordination, and policy suites, and `git diff --check` passed. After adding the explicit transport modes, this checkout was reverified under Lua 5.4.6 with native LuaSocket 3.0.0: `lua tasks.lua check`, `lua tasks.lua test` (including hermetic request-construction tests), and `git diff --check` all passed. This run does not certify Windows/macOS or production deployments.
