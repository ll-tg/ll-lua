# lazygram for Lua

Lazygram for Lua supports both regular Lua callbacks and the canonical lazygram shortest-syntax DSL. DSL text can be stored directly in a file named `main.lua` or `bot.lua`; it needs no `.lz` file, second source file, external lazygram binary, or network schema fetch. The launcher detects DSL text and otherwise preserves the existing native Lua entrypoint behavior. Either filename can run by itself.

## Requirements and launch

Use Lua 5.4+ and `curl`; LuaSocket is additionally required for webhook mode. From the checkout:

```sh
export LUA_PATH="./src/?.lua;./src/?/init.lua;;"
export TELEGRAM_BOT_TOKEN='123:replace-me'
./src/launcher/ll-lua main.lua
# or, independently:
./src/launcher/ll-lua bot.lua
```

`ll-lua main.lua --check` loads and validates without contacting Telegram. The starter files are not coupled; the launcher loads only the selected file. For module/library use, `require("ll-lua")` remains supported and `app:run()` is still available to applications that intentionally manage lifecycle themselves.

For a raw DSL file (the extension is deliberately unimportant), put syntax such as `/start "Hello"` in `main.lua`, then run:

```sh
./src/launcher/ll-lua main.lua --check
./src/launcher/ll-lua main.lua
```

The raw shortest-syntax example shortest-syntax-bot.lua uses the same extension-independent loader. From the repository root, validate it without starting the bot or contacting Telegram with `lua src/launcher/ll-lua examples/shortest-syntax-bot.lua --check`; to run it, set `TELEGRAM_BOT_TOKEN` and invoke `lua src/launcher/ll-lua examples/shortest-syntax-bot.lua` (this starts the runtime and may contact Telegram). The `.lua` suffix does not make the file Lua wrapper code; its contents are raw DSL.

`bot.lua` works the same way. Only Lua native blocks and `lua:name` targets are supported; foreign-language blocks/targets are rejected during parsing. Lua native blocks are deny-by-default; authorize one explicitly, e.g. `./src/launcher/ll-lua examples/main.lua --allow-block lua:bot --check`. See DSL.md for supported forms and current runtime boundaries.

## Short native Lua syntax

A command, an exact text route, a catch-all text route, and Telegram event registrations are regular Lua methods:

```lua
local app = ll.new({token=os.getenv("TELEGRAM_BOT_TOKEN")})
app:command("start", function(ctx) return ctx:reply("Welcome") end)
app:route("ping", function(ctx) return ctx:reply("pong") end)
app:text(function(ctx) return ctx:reply("You wrote: " .. ctx.text) end)
app:event("shipping_query", function(ctx) print(ctx.user_id) end)
app:event("callback_query", "yes", function(ctx)
  return ctx:callback_query("Accepted", "alert")
end)
return app -- launcher starts it; no app:run() needed
```

Slash command patterns are exact (bot addressing and trailing command arguments are normalized). `route(pattern, fn)` matches an exact ordinary message; `text(fn)` catches other non-command message text. `event(name, fn)` registers any supported Telegram update key, while `event(name, payload, fn)` compares the update's extracted scalar payload exactly. Available event keys match the reference list: `message`, `edited_message`, `channel_post`, `edited_channel_post`, `business_message`, `edited_business_message`, `callback_query`, `inline_query`, `chosen_inline_result`, `shipping_query`, `pre_checkout_query`, `my_chat_member`, `chat_member`, `chat_join_request`, `poll`, `poll_answer`, `message_reaction`, `message_reaction_count`, `chat_boost`, `removed_chat_boost`, `business_connection`, `purchased_paid_media`, `deleted_business_messages`, `guest_message`, `widget_query`, `shared_widget_query`, `managed_bot`, `subscription`, and `stopped_message_generation`. `on_<event>(fn)` is also available.

## Short Telegram actions

The Lua counterpart to `/send "Choose" [Yes:yes]` is `ctx:send("Choose", {"Yes:yes"})`. Compact method-free action aliases include `send`, `photo`, `document`, `location`, `poll`, `edit`, `updates`, `webhook`, `ban`, `unban`, `count`, `chat`, `user`, `sticker`, `dice`, `contact`, `venue`, `invoice`, `game`, `paid_media`, and `album`. Generic API methods remain available in Telegram camelCase or snake_case via `app:sendMessage(...)` / `app:send_message(...)`; explicit request modes are `app:call_get(...)` and `app:call_form(...)`, with generated-catalog strict variants `app:call_checked(...)`, `app:call_get_checked(...)`, and `app:call_form_checked(...)`. See API.md for semantics and limits.

```lua
ctx:reply("Hello {text}", "HTML", "mute") -- placeholders/modifiers
ctx:photo("Cover", "https://example.org/cover.jpg") -- caption, then media
ctx:location(16.8409, 96.1735) -- latitude, then longitude
ctx:poll("Tea?", {"Yes", "No"})
ctx:album({{type="photo", media="https://example.org/a.jpg"},
           {type="video", media="BAACAg"}})
ctx:forward() -- or ctx:copy(), current message context
app:send("Choose", {"Yes:yes"}, "mute", "HTML", "pin")
```

Text modifiers `HTML`, `MARKDOWN`, `MARKDOWNV2`, `mute`/`silent`/`quiet`, `unmute`/`notify`, and `pin` may be in any order. `pin` sends before pinning and carries the mute choice through. Local upload paths must be relative to configured `file_root`; absolute paths, traversal and symlink escapes are rejected, only regular files up to 16 MiB are accepted, and the same rules apply to album media. Set `LL_LUA_FILE_ROOT` or `config.file_root`. Never treat user-supplied paths as trusted.

## Compatibility and current gaps

The DSL parser uses generated native Lua route/parameter modules (192 slash routes, 194 API methods); ordinary startup remains offline. Refresh from the authoritative upstream schema with `lua tasks.lua refresh-api`; the Lua generator fetches and validates schema version/shape, then atomically replaces only Lua source modules. Schema JSON is held transiently in memory/temp transport output and is never retained in the repository. On fetch or validation failure, existing generated modules remain untouched. The checked-in Lua catalog is a generated cache, not an authority. See DSL.md and API.md.

The DSL supports route and event-payload forms, inline replies, placeholders, positional schema-order inference, JSON values, shorthand modifiers, keyboard/poll/media/album values, typed `|` media sequences, Lua native block declarations and grants, and source-line diagnostics. It is not a full replacement for lazygram's multi-runtime daemon: foreign-language blocks and targets are rejected at parse time. The language-block feature family (including block dependency provisioning) is outside this implementation's parity claim. Telegram itself requires JSON for API requests and webhook updates, and DSL object/array values are JSON grammar; these are protocol/grammar uses, not internal framework JSON files. Internal durable queue/dedup files use a private binary Lua codec, not JSON. No framework-owned JSON config, sample, schema, catalog, or persistence file is retained. This runtime does implement Lua policy hooks; their limits and the remaining Go/Rust deployment/security gaps are documented in DSL.md. Third-party integrations use ordinary Lua `require` and externally configured `package.path`/`package.cpath`; see the Lua ecosystem dependency guidance there.

## Runtime, configuration and tests

Polling/webhook, bounded queues, retries, binary persistence, health/metrics and lifecycle hooks are library/runtime facilities. Configure daemon settings outside source routes; see config.lua.example, DEPLOYMENT.md, and SECURITY.md. Run `lua tasks.lua check` and `lua tasks.lua test`; refresh the API metadata with `lua tasks.lua refresh-api` (optional URL/path argument supports offline fixtures).
