# lazygram Lua API

This port uses ordinary Lua functions and tables, not a mandatory `.lz` parser. The launcher injects `ll`/`lazygram`, loads exactly the selected bot file, validates its app, and starts it. A launcher entrypoint may simply `return app`; it does not call `run()` or `start()`. `require("ll-lua")` and explicit `app:run()` remain available for ordinary library use.

## Routes and events

```lua
local app = ll.new({token=os.getenv("TELEGRAM_BOT_TOKEN")})
app:command("start", function(ctx) return ctx:reply("Welcome") end)
app:route("ping", function(ctx) return ctx:reply("pong") end) -- exact message
app:text(function(ctx) return ctx:reply("You wrote: {text}", "HTML") end)
app:event("poll_answer", function(ctx) print(ctx.user_id) end)
app:event("callback_query", "yes", function(ctx)
  return ctx:callback_query("Accepted", "alert")
end)
return app
```

`command(name, fn)` accepts `start` or `/start`; the bot suffix is ignored and trailing command arguments do not change the command match. `route(pattern, fn)` matches an exact ordinary message string (including slash patterns); `text(fn)` handles other ordinary, non-command message text. `event(name, fn)` and `on_<event>(fn)` support the full currently decoded update-key set: `message`, `edited_message`, `channel_post`, `edited_channel_post`, `business_message`, `edited_business_message`, `callback_query`, `inline_query`, `chosen_inline_result`, `shipping_query`, `pre_checkout_query`, `my_chat_member`, `chat_member`, `chat_join_request`, `poll`, `poll_answer`, `message_reaction`, `message_reaction_count`, `chat_boost`, `removed_chat_boost`, `business_connection`, `purchased_paid_media`, `deleted_business_messages`, `guest_message`, `widget_query`, `shared_widget_query`, `managed_bot`, `subscription`, and `stopped_message_generation`. `event(name, scalar, fn)` / `on_event(name, scalar, fn)` filters on the extracted payload scalar by exact string comparison. The filter is bounded extraction, not arbitrary nested JSON or compound predicates.

Context fields include `update`, `message`, `user`, `text`, `chat_id`, and extracted scalar fields such as `data`, `query`, `message_id`, and `update_id`. `{field}` and dotted `{message.chat.id}` placeholders in context send/API helpers expand once from the active update; unavailable values error. `ctx:reply(text, modifiers...)` sends to the current chat. `ctx:callback_query(text, alert)` answers the triggering callback query, and `ctx:inline_query(results)` answers the triggering inline query (including an empty result list). `ctx:forward()` and `ctx:copy()` infer the source chat/message from message context.

## Short actions and explicit API calls

Short native names map common canonical actions: `send`, `reply`, `photo`, `document`, `location`, `poll`, `edit`, `updates`, `webhook`, `webhook_info`, `pin`, `ban`, `unban`, `count`, `chat`, `user`, `sticker`, `dice`, `contact`, `venue`, `invoice`, `game`, `paid_media`, `album`, `forward`, `copy`, `delete`, and `delete_message`. On an update context, relevant actions infer the current chat. Common positional forms are text plus bare modifiers, media `(caption, media)` or a single media, location `(latitude, longitude)`, poll `(question, options)`, and edit `(text, chat_id, message_id)`; parameter tables remain available. Media-first/caption-second values are rejected when recognized. The supported positional profiles are limited; see the gaps below.

```lua
ctx:send("Choose", {"Yes:yes", "No:no"}, "mute", "HTML")
ctx:photo("Cover", "https://example.org/cover.jpg")
ctx:location(16.8409, 96.1735)
ctx:poll("Tea?", {"Yes", "No"})
ctx:album({{type="photo",media="https://example.org/a.jpg"},
           {type="video",media="BAACAg"}})
ctx:call("sendMessage", {text="Hello {text}", parse_mode="HTML"})
app:sendMessage({chat_id=42, text="Hello", parse_mode="HTML"})
app:send_message({chat_id=42, text="Hello", disable_notification=true})
app:call_get("getChat", {chat_id=42})
app:call_form("sendMessage", {chat_id=42, text="Hello"})
app:call_checked("sendMessage", {chat_id=42, text="Hello"})
```

Message modifiers `HTML`, `MARKDOWN`, `MARKDOWNV2`, `mute`/`silent`/`quiet`, `unmute`/`notify`, and `pin` are case-insensitive and order-independent. `pin` sends first and pins the returned message; `mute` also suppresses the pin notification. `ll.keyboard({...})` and the compact button list create a single-row inline keyboard; explicit `reply_markup` tables express other layouts. Sequential Lua statements express ordered API actions.

Local paths are safe uploads only when `config.file_root` (or `LL_LUA_FILE_ROOT` in the starter files) is set. Paths must be relative, remain below that resolved root (including through symlinks), and refer to regular files no larger than 16 MiB. Album entries use multipart attachments too. URLs and Telegram file IDs are sent as ordinary references. The runtime does not expand uploads into arbitrary filesystem access.

`app:call(method, params)` sends JSON POST unless local uploads require multipart. `app:call_get(method, params)` uses URL-encoded query parameters, and rejects local file uploads. `app:call_form(method, params)` sends `application/x-www-form-urlencoded` POST for ordinary fields and multipart only when local files require it; table-valued parameters are JSON-encoded. The corresponding `call_checked`, `call_get_checked`, and `call_form_checked` methods additionally require the generated `api_catalog` module and enforce that the method exists and its required/allowed parameter names match the local generated catalog; ordinary calls remain usable without that strict catalog gate. All paths retain request pacing and API error metadata; no automatic retry is performed.

## Parity limitations

The method-free DSL catalog is generated from the authoritative upstream schema and includes 192 canonical slash routes for 194 API methods; the two query-answer methods use event routes. Parser positional order, required-field checks, unknown-field checks, invocation mapping, and metadata type checks consume these generated Lua modules. Ordinary startup is offline; `lua tasks.lua refresh-api` is the native Lua refresh path. API method-specific semantic constraints remain intentionally bounded and incomplete: where no local semantic rule exists, Telegram may reject the request. The schema type map is used for compatible broad type checking, not a full implementation of every Bot API conditional constraint. See [the DSL parity boundary](DSL.md#parity-boundary-non-language-block-features) for known parser, policy, and deployment gaps. Explicit native API calls may use parameter tables for shapes without a convenient positional profile.

## Runtime and policy

`on_start`, `on_stop`, and `on_reload` register hooks. `run()`/`start()` is still the library lifecycle entrypoint; the repo launcher calls it for an entrypoint automatically. Polling/webhook settings, queue capacity, retries and credentials are runtime configuration, not route declarations. Queue consumers are cooperative Lua coroutines. The HTTP webhook listener requires LuaSocket and should sit behind TLS termination. See [deployment](DEPLOYMENT.md), [security](SECURITY.md), and [the example config](../../configs/config.lua.example).

`app:every(seconds, callback)` registers a process-local periodic task before `run()`; callbacks receive the app and run cooperatively on the main event loop. The scheduler starts and stops with the app lifecycle, coalesces missed intervals rather than replaying them, and isolates callback errors (available as `app.last_scheduler_error` and the `scheduler_errors_total` metric). Webhook mode checks tasks on its socket timeout cadence; polling mode can defer tasks until a long poll returns, so this is not a parallel or real-time scheduler and does not reproduce daemon-level scheduler configuration.
