-- Private persistence encoding for durable queue and deduplication records.
-- Telegram transport JSON remains handled by ll-lua.json; this format is not JSON.
local json = require("ll-lua.json")
local M = {}

local function pack_length(n)
  return tostring(n) .. ":"
end

local function encode_value(value, seen, out)
  local kind = type(value)
  if value == json.null then
    out[#out + 1] = "z"
  elseif kind == "nil" then
    out[#out + 1] = "n"
  elseif kind == "boolean" then
    out[#out + 1] = value and "t" or "f"
  elseif kind == "number" then
    local text = string.format("%.17g", value)
    out[#out + 1] = "d" .. pack_length(#text) .. text
  elseif kind == "string" then
    out[#out + 1] = "s" .. pack_length(#value) .. value
  elseif kind == "table" then
    assert(not seen[value], "cyclic persistence value")
    seen[value] = true
    local entries = {}
    for key, item in pairs(value) do
      assert(type(key) == "string" or type(key) == "number", "unsupported persistence key")
      entries[#entries + 1] = { key, item }
    end
    out[#out + 1] = "m" .. pack_length(#entries)
    for _, entry in ipairs(entries) do
      encode_value(entry[1], seen, out)
      encode_value(entry[2], seen, out)
    end
    seen[value] = nil
  else
    error("unsupported persistence type: " .. kind)
  end
end

function M.encode(value)
  local out = { "LLP1" }
  encode_value(value, {}, out)
  return table.concat(out)
end

local function read_length(data, position)
  local colon = data:find(":", position, true)
  assert(colon, "truncated persistence length")
  local text = data:sub(position, colon - 1)
  assert(text:match("^%d+$"), "invalid persistence length")
  return tonumber(text), colon + 1
end

local function decode_value(data, position)
  local tag = data:sub(position, position)
  assert(tag ~= "", "truncated persistence value")
  position = position + 1
  if tag == "z" then return json.null, position end
  if tag == "n" then return nil, position end
  if tag == "t" then return true, position end
  if tag == "f" then return false, position end
  if tag == "s" or tag == "d" then
    local length
    length, position = read_length(data, position)
    local text = data:sub(position, position + length - 1)
    assert(#text == length, "truncated persistence scalar")
    if tag == "d" then
      local value = tonumber(text)
      assert(value ~= nil, "invalid persisted number")
      return value, position + length
    end
    return text, position + length
  end
  if tag == "m" then
    local count
    count, position = read_length(data, position)
    assert(count <= #data, "invalid persistence map size")
    local value = {}
    for _ = 1, count do
      local key, item
      key, position = decode_value(data, position)
      item, position = decode_value(data, position)
      assert(type(key) == "string" or type(key) == "number", "invalid persistence key")
      value[key] = item
    end
    return value, position
  end
  error("invalid persistence tag: " .. tag)
end

function M.decode(data)
  assert(type(data) == "string" and data:sub(1, 4) == "LLP1", "invalid persistence header")
  local value, position = decode_value(data, 5)
  assert(position == #data + 1, "trailing persistence data")
  return value
end

return M
