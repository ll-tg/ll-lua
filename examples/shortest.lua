-- Native Lua equivalent of the shortest routes; launcher owns startup.
-- Run with: ll-lua examples/shortest.lua --check
local app = ll.new({
  token = os.getenv("TELEGRAM_BOT_TOKEN"),
  mode = os.getenv("LL_LUA_MODE") or "polling",
})

app:command("start", function(ctx)
  return ctx:reply("Welcome")
end)

-- Exact text and event payload matching are expressed as registrations.
app:route("ping", function(ctx) return ctx:reply("pong") end)
app:event("callback_query", "yes", function(ctx)
  return ctx:callback_query("Accepted", "alert")
end)
app:route("/help", function(ctx)
  return ctx:reply("Use /start to begin.")
end)
app:text(function(ctx)
  return ctx:reply("You wrote: " .. ctx.text)
end)
app:inline_query(function(ctx)
  return ctx:inline_query({})
end)

return app
