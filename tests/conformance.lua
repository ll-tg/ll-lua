local dsl = require("ll-lua.dsl")
local catalog = require("ll-lua.api_catalog")

local function parse(source)
  return dsl.parse(source)
end

local function rejects(source, needle)
  local ok, err = pcall(parse, source)
  assert(not ok, "expected rejection: " .. source)
  if needle then assert(tostring(err):find(needle, 1, true), tostring(err)) end
end

-- Canonical shortest routes and event response forms.
local p = parse([[
/start "Hello {text}"
text "Echo {text}"
callback_query "Done" alert
inline_query []
/photo "Caption" https://example.org/p.jpg
/document ./guide.pdf
/location 16.8409 96.1735
/edit "Updated" 12345 7
/poll "Tea?" [Yes, No]
/reply "Reply"
/forward
/copy
/updates
/webhook https://example.org/hook
/off
/ban 67890
/count 12345
]])
assert(#p.routes == 17)
assert(p.routes[1].action.method == "sendMessage")
assert(p.routes[3].action.method == "answerCallbackQuery")
assert(p.routes[4].action.method == "answerInlineQuery")
assert(p.routes[5].action.params.caption == "Caption")
assert(p.routes[5].action.params.photo == "https://example.org/p.jpg")
assert(p.routes[8].action.params.chat_id == 12345)
assert(p.routes[8].action.params.message_id == 7)
assert(p.routes[9].action.params.options[1] == "Yes")
assert(p.routes[10].action.params.reply_parameters.message_id == "{message_id}")
assert(p.routes[11].action.params.message_id == "{message_id}")
assert(p.routes[14].action.method == "setWebhook")
assert(p.routes[15].action.method == "deleteWebhook")

local poll_modifiers = parse('/poll "Tea?" [Yes, No] MarkdownV2 quiet')
local poll_params = poll_modifiers.routes[1].action.params
assert(poll_params.question_parse_mode == "MarkdownV2")
assert(poll_params.disable_notification == true)
assert(poll_params.options[2] == "No")
local poll_notify = parse('/poll "Tea?" [Yes, No] notify')
assert(poll_notify.routes[1].action.params.disable_notification == false)

-- Nested update placeholders remain available in addition to scalar aliases.
local nested = parse('/start "chat={message.chat.id} user={message.from.id}"')
assert(nested.routes[1].action.params.text == "chat={message.chat.id} user={message.from.id}")

-- Native Lua exposes the same common action aliases as the shortest syntax.
local ll = require("ll-lua")
local app = ll.new({token="test"})
for _, name in ipairs({"reply", "forward", "copy", "delete", "delete_message"}) do
  assert(type(app[name]) == "function", "missing native alias: " .. name)
end

-- Webhook update IDs are non-negative Telegram integers; zero is valid and
-- must still participate in durable duplicate admission.
local webhook_app = ll.new({token="test"})
local accepted_zero, zero_state = webhook_app:accept_webhook_update({update_id=0, message={text="zero", chat={id=7}}})
assert(accepted_zero and zero_state == "accepted")
local duplicate_zero, duplicate_state = webhook_app:accept_webhook_update({update_id=0, message={text="zero", chat={id=7}}})
assert(duplicate_zero and duplicate_state == "duplicate")
local negative_zero, negative_error = webhook_app:accept_webhook_update({update_id=-1})
assert(not negative_zero and negative_error == "invalid update_id")

-- Telegram's legacy request_user keyboard spelling is normalized recursively
-- at the outbound transport boundary without rewriting unrelated objects.
local Transport = require("ll-lua.transport")
local normalized = Transport.normalize_compatibility({reply_markup={keyboard={{
  {type="KeyboardButtonRequestUser", text="Pick", request_user={request_id=7}},
  {type="Other", request_user="keep"},
}}}})
local first_button = normalized.reply_markup.keyboard[1][1]
assert(first_button.type == "KeyboardButtonRequestUsers")
assert(first_button.request_users.request_id == 7 and first_button.request_user == nil)
assert(normalized.reply_markup.keyboard[1][2].request_user == "keep")
local both_ok, both_error = pcall(Transport.normalize_compatibility, {
  type="KeyboardButtonRequestUser", request_user={}, request_users={}
})
assert(not both_ok and tostring(both_error):find("both request_user and request_users", 1, true))

-- Modifier order is intentionally flexible and normalized.
local modifiers = parse('/send "Hello" pin mute HTML')
local a = modifiers.routes[1].action
assert(a.method == "sendMessage" and a.pin)
assert(a.params.parse_mode == "HTML" and a.params.disable_notification == true)
local modifiers2 = parse('/send "Hello" MARKDOWNV2 notify')
assert(modifiers2.routes[1].action.params.parse_mode == "MarkdownV2")
assert(modifiers2.routes[1].action.params.disable_notification == false)
local bool_notify = parse('/send Hello true')
assert(bool_notify.routes[1].action.params.disable_notification == true)
local bool_unnotify = parse('/send "Hello" false')
assert(bool_unnotify.routes[1].action.params.disable_notification == false)
local poll_app = ll.new({token="test"})
local poll_call
poll_app.call = function(_,method,params) poll_call={method=method,params=params}; return {ok=true} end
poll_app:poll("Tea?", {"Yes", "No"}, "MarkdownV2", "mute")
assert(poll_call.method == "sendPoll" and poll_call.params.question_parse_mode == "MarkdownV2")
assert(poll_call.params.disable_notification == true)
poll_app:poll("Tea?", {"Yes", "No"}, "notify", "HTML")
assert(poll_call.params.question_parse_mode == "HTML" and poll_call.params.disable_notification == false)
local entities = parse('/send "Styled" [{"type":"bold","offset":0,"length":6}]').routes[1].action.params
assert(#entities.entities == 1 and entities.entities[1].type == "bold")
assert(entities.reply_markup == nil)
local markup = parse('/send "Choose" {"inline_keyboard":[[{"text":"Yes","callback_data":"yes"}]]}').routes[1].action.params
assert(markup.reply_markup.inline_keyboard[1][1].callback_data == "yes")
local keyboard = parse('/send "Choose" ["Button one":"callback one, and more"]').routes[1].action
assert(keyboard.keyboard[1].text == "Button one")
assert(keyboard.keyboard[1].callback_data == "callback one, and more")

-- Typed action sequences and album constraints.
local seq = parse('/welcome "Welcome" | photo:https://example.org/a.jpg "A photo" | video:BAACAg')
assert(#seq.routes[1].action.sequence == 3)
assert(seq.routes[1].action.sequence[2].params.caption == "A photo")
rejects('/location 16.8409 96.1735 | photo:https://example.org/a.jpg',
  "first sequence action must be a message send")
rejects('/photo https://example.org/a.jpg | video:BAACAg',
  "first sequence action must be a message send")
local album = parse('/album [photo:https://example.org/a.jpg, video:BAACAg]')
assert(#album.routes[1].action.params.media == 2)
assert(album.routes[1].action.params.media[2].type == "video")

-- Every generated canonical route resolves to a method-free API action.
local routes = 0
for route, method in pairs(catalog.method_to_route) do
  routes = routes + 1
  assert(type(route) == "string" and route ~= "", "empty canonical route")
  assert(type(method) == "string" and catalog.methods[method], route .. " has no schema method")
end
assert(routes == 192)

-- Invalid forms match lazygram's canonical rejection families.
rejects('event:/start "no"', "event:")
rejects('/start sendMessage("no")', "method-call wrappers")
rejects('/start "no" > /other', "separators")
rejects('/unknown', "unknown API route")
rejects('/send "no" mute mute', "duplicate notification")
rejects('/send "no" HTML HTML', "duplicate parse mode")
rejects('/album [photo:https://example.org/a.jpg]', "2–10")
rejects('/album [audio:A, document:B]', "cannot mix")
rejects('callback_query "done" bad', "only alert")
rejects('inline_query {"not":"an array"}', "result array")
rejects('@python bot { print("no") }', "only Lua native blocks")
rejects('/start python:bot', "only Lua language targets")

print("Lua conformance tests passed")
