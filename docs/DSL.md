# Raw shortest-syntax DSL

The `src/launcher/ll-lua` launcher accepts either ordinary Lua applications or canonical lazygram shortest-syntax text. DSL detection is based on the source content, not the extension. A single `examples/main.lua` or `examples/bot.lua` can therefore contain raw DSL; it does not need a `.lz` companion, an installed lazygram executable, or a runtime schema download.

```sh
# Put raw shortest syntax directly in examples/main.lua
./src/launcher/ll-lua examples/main.lua --check
./src/launcher/ll-lua examples/main.lua
# examples/bot.lua is independent and can be used instead
./src/launcher/ll-lua examples/bot.lua --check
```

For example, `cp examples/shortest-syntax.lua examples/main.lua` creates a complete one-file DSL source. The launcher also continues to load normal Lua files with `ll` and `lazygram` injected.
The repository also includes [`examples/shortest-syntax.lua`](../examples/shortest-syntax.lua), which uses the native `.lua` extension while containing raw DSL; run it with `./src/launcher/ll-lua examples/shortest-syntax.lua --check` (do not run it with `lua` directly). The launcher loads the source, validates it, and starts the bot automatically unless `--check` is supplied.

## Supported grammar

- Exact slash routes and `text`, with quoted inline replies, escaped quotes/backslashes, and multiline quoted text. `{field}` and dotted `{message.chat.id}` placeholders are expanded from the active Telegram update; unavailable fields error at dispatch.
- Direct event names and exact event payload filters (`callback_query:yes`). The supported names follow the shortest-syntax reference. `event:` is rejected.
- Method-free API routes backed by the generated `src/ll-lua/api_catalog.lua`: 192 canonical slash aliases over 194 Telegram API methods, schema-derived parameter lists/order and required-field checks. Parser-time validation also applies the bundled, bounded Telegram semantic checks (types/ranges, array cardinality, text limits, URL/IP/enum constraints, and conditional arguments) without fetching a network schema. Familiar positional profiles include `/send`, `/photo`, `/document`, `/location`, `/edit`, `/poll`, `/album`, `/reply`, `/forward`, `/copy`, `/webhook`, `/off`, `/ban`, and `/count`.
- JSON objects/arrays and scalar values, bare poll option arrays, typed album entries, `/send` inline-keyboard pairs, parse-mode/notification/pin modifiers, the canonical `/pin "text"` send-then-pin action, and local file values. Local upload paths remain subject to the transport's configured `file_root` safety checks.
- `@lua name [requires package, ...] { ... }` declarations, `/route lua:name` targets, and single-block catch-all form. Lua blocks receive `LAZYGRAM_TEXT`, JSON `LAZYGRAM_UPDATE`, and `LAZYGRAM_BOT_TOKEN` (from runtime config or `TELEGRAM_BOT_TOKEN`). This host-language-only runtime rejects foreign-language blocks and targets at parse time; they are not parsed, permission-gated, or executed. Lua block permissions are deny-by-default and must be granted on the command line: `--allow-block lua:bot`.
- Duplicate routes/blocks, unknown routes, malformed values, missing/extra API positional inputs, parser-time semantic/type violations, unsupported `event:` forms, and unterminated blocks produce diagnostics with source line numbers.

## Runtime boundaries

Lua `@lua` blocks run only after explicit permission. Foreign-language blocks and `language:name` targets are rejected during parsing, before permission checks or execution; ordinary Lua API usage remains available. Typed `|` sequences and canonical send-then-pin behavior are executed in order, stopping on the first API error. Schema name/order/required-field checks and the bundled semantic checks are performed locally; placeholders are deferred until dispatch, and detailed validation can differ from the canonical Go/Rust source runner. For the complete DSL contract see the shared `Shortest-Syntax.md` reference in a development checkout.

The route catalog and parameter type map are generated Lua source modules, not schema authorities. Refresh them with `lua tasks.lua refresh-api` (or pass an upstream schema URL / offline fixture path). The native Lua generator downloads `https://raw.githubusercontent.com/ll-tg/api/main/api.min.json`, validates schema version and structure, requires a plausible API method count and unique fields, and atomically replaces only the Lua modules. It neither checks in nor writes a JSON schema/catalog file. A network, decoding, or validation failure leaves the last-known-good Lua outputs in place. An offline schema fixture may be supplied explicitly for local validation; it is never copied into this repository. Telegram HTTP requests/webhook bodies necessarily remain JSON, and DSL object/array literals are JSON grammar; durable queue and webhook-dedup records use a private versioned binary format (`LLP1`), not JSON.

## Parity boundary (non-language-block features)

The target implements raw `.lua` entrypoints for both `examples/main.lua` and `examples/bot.lua`, auto-run through `src/launcher/ll-lua`, shortest routes and event payload filters, placeholders, schema-ordered API routes, JSON DSL values, compact actions/modifiers, action sequences, media upload path restrictions, callbacks, polling/webhook ingress, retries, queueing, deduplication, health/readiness/metrics, rate limiting, lifecycle hooks, and native Lua tests. `@language` blocks and language-specific block targets are the sole feature-family exclusion from the parity comparison; Lua blocks themselves remain permission-gated because this target supports them.

The implementation is not literally feature-identical to lazygram's non-block runtime. Precisely unresolved gaps: (1) Go/Rust API semantic validation and compatibility coverage is broader than the target's bounded local validator, so unimplemented method-specific constraints can be rejected by Telegram rather than locally; (2) daemon features such as TLS termination/configuration, mTLS gRPC bridge/cluster coordination, resource/process isolation, rolling deployment/TLS-renew tools, and host-native VPS/systemd installers are absent or intentionally delegated to an external reverse proxy/service manager; (3) the Lua runtime uses cooperative coroutines and blocking I/O, not the Go/Rust daemon's parallel workers and process controls; (4) retry deadlines/attempt counts and dead-letter/reload state have narrower crash-recovery semantics than the durable Go daemon, and external handler side effects are not exactly-once; (5) no Windows/macOS production validation or cross-platform guarantees are claimed. The Lua policy manager implements all named hooks and policy reload in `src/ll-lua/policy.lua`, but its sandbox and execution/runtime semantics are not identical to the Go implementation. These are implementation/architecture limitations, not merely documentation omissions. The user-visible route/API grammar and deployment capabilities implemented here are described above and in [deployment](DEPLOYMENT.md).

Set `LL_REPO_TESTS_DIR` to the external preserved test-copy root; run `lua "$LL_REPO_TESTS_DIR/tests/dsl.lua"` for focused parser/launcher regression coverage and `lua tasks.lua test` for the full suite.

## Policy and coordination

The Lua runtime includes a policy manager with the stages `transform`, `route`, `authorize`, `rate`, `before_update`, `render_rich`, and `feature_enabled`. Configure it with `policy_source`, `policy_path`, or `lua_policy_path`; reloads preserve the previous policy when the new source fails validation. Policy failures are fail-closed for authorization and update admission, and policy/rate limits are bounded by the configured runtime limits.

Coordination is configured with `coordination_backend`, `node_id`, `member_ttl`, `poller_lease_key`, `poller_lease_ttl`, `shared_queue`, `shared_queue_key`, and `shared_queue_claim_ttl`. A shared queue requires a coordination backend; it cannot be combined with a local durable spool while polling. Production deployments must provide a backend implementing the coordination contract rather than relying on the file-ledger development backend.

The complete sample is in `configs/config.lua.example`. Operational keys that should be reviewed before deployment include webhook deduplication, policy, coordination/shared queue, poller lease, and polling backoff settings.

## Lua ecosystem dependencies

Bot code uses the normal Lua module mechanism: `require("module.name")`, resolved by `package.path` for Lua modules and `package.cpath` for native modules. The launcher retains Lua's configured search paths; the repository task entrypoint prepends only this checkout's `src/` module paths. Install any third-party package separately with the Lua ecosystem toolchain appropriate to the deployment (for example LuaRocks), and configure its paths in the service environment (`LUA_PATH`/`LUA_CPATH`, or `luarocks path --lua-version 5.4`). There is no arbitrary dependency auto-install or cross-language bridge.

For example, the existing optional LuaSocket runtime dependency is loaded natively with `require("socket")` for polling backoff and webhook listening. Application modules can use the same mechanism; the `examples/lua-library.lua` example demonstrates the standard import pattern. Run or validate it only in an environment where that module is already present; this repository does not install it.
