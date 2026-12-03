local app = ll.new({
  token = os.getenv("TELEGRAM_BOT_TOKEN"),
  mode = os.getenv("LL_LUA_MODE") or "polling",
  listen_host = os.getenv("LL_LUA_LISTEN_HOST"),
  listen_port = tonumber(os.getenv("LL_LUA_PORT")),
  spool_path = os.getenv("LL_LUA_SPOOL"),
  file_root = os.getenv("LL_LUA_FILE_ROOT"),
})

app:on_command("start", function(ctx)
  return ctx:reply("Hello from Lua 5.5")
end)

app:on_text(function(ctx)
  return ctx:reply("Echo: " .. ctx.text)
end)

local function apply_args()
  for i = 1, #arg do
    if arg[i] == "--mode" then
      app.config.mode = assert(arg[i + 1], "--mode requires webhook or polling")
    elseif arg[i] == "--port" then
      app.config.listen_port = assert(tonumber(arg[i + 1]), "--port requires a number")
    end
  end
end

-- The launcher supplies a marker when loading this file so it can configure
-- the app before starting it. Direct Lua execution requires the launcher
-- injection described in README.md.
if ... ~= "__ll_lua_cli__" then
  apply_args()
  assert(app:run())
end

return app
