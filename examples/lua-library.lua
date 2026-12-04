-- Demonstrates native Lua ecosystem imports (install LuaSocket separately).
-- Run with the deployment's Lua 5.4+ paths configured and TELEGRAM_BOT_TOKEN set.
local socket = require("socket")
local ll = require("ll-lua")

local app = ll.new({token=os.getenv("TELEGRAM_BOT_TOKEN")})
app:command("uptime", function(ctx)
  return ctx:reply("LuaSocket clock: " .. tostring(socket.gettime()))
end)
return app
