local dsl = require("ll-lua.dsl")

local function read(path)
  local file = assert(io.open(path, "rb"))
  local source = file:read("*a")
  file:close()
  return source
end

local parsed = dsl.parse(read("examples/shortest-syntax.lua"))
assert(#parsed.routes == 23, "shortest syntax route count changed")
assert(parsed.routes[1].action.method == "sendMessage", "first route should send a message")

local sequence = dsl.parse('/welcome "Welcome" | photo:https://example.org/a.jpg "A photo"')
assert(sequence.routes[1].action.sequence, "media sequence was not parsed")
assert(#sequence.routes[1].action.sequence == 2, "media sequence length changed")
assert(sequence.routes[1].action.sequence[2].method == "sendPhoto", "typed media action changed")

local ok, err = pcall(dsl.parse, '@python bot {\nprint("no")\n}')
assert(not ok and tostring(err):find("only Lua native blocks", 1, true), "foreign native block was accepted")

ok, err = pcall(dsl.parse, '/start python:welcome')
assert(not ok and tostring(err):find("only Lua language targets", 1, true), "foreign language target was accepted")
