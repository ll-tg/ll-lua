local api = require("ll-lua.api")
local catalog = require("ll-lua.api_catalog")

local route_count = 0
for _ in pairs(catalog.method_to_route) do
  route_count = route_count + 1
end
assert(route_count == 192, "unexpected canonical route count: " .. route_count)
assert(catalog.methods.sendMessage, "sendMessage missing from generated catalog")
local send_message_fields = {}
for _, name in ipairs(catalog.methods.sendMessage.params) do
  send_message_fields[name] = true
end
assert(send_message_fields.chat_id and send_message_fields.text, "sendMessage schema missing")

local params = api.positional_params("sendLocation", 16.8409, 96.1735)
assert(params.latitude == 16.8409 and params.longitude == 96.1735, "location positional order changed")
assert(api.canonical_method("send_message") == "sendMessage", "snake_case canonicalization changed")
api.validate_params("sendLocation", params)
