local M = {
  null = setmetatable({}, { __tostring = function() return "null" end }),
  array_metatable = {}, object_metatable = {},
}
function M.is_array(value) return type(value) == "table" and getmetatable(value) == M.array_metatable end

local function skip(s, i)
  return s:find("%S", i) or (#s + 1)
end

local function valid_number(w)
  local mantissa, exponent = w:match("^(.-)[eE]([+-]?%d+)$")
  if not mantissa then mantissa = w elseif exponent == "" then return false end
  local integer, fraction = mantissa:match("^(-?%d+)%.(%d+)$")
  if not integer then integer = mantissa:match("^(-?%d+)$") end
  if not integer then return false end
  local digits = integer:gsub("^-", "")
  if digits ~= "0" and digits:sub(1, 1) == "0" then return false end
  return not (mantissa:find("%.") and not fraction)
end

local function parse_value(s, i)
  i = skip(s, i)
  local c = s:sub(i, i)
  if c == '"' then
    local out, j = {}, i + 1
    while j <= #s do
      local x = s:sub(j, j)
      if x == '"' then
        return table.concat(out), j + 1
      end
      assert(x:byte() >= 32, "unescaped control character in JSON string")
      if x == "\\" then
        local e = s:sub(j + 1, j + 1)
        local map = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }
        if e == 'u' then
          local h = s:sub(j + 2, j + 5)
          local cp = tonumber(h, 16)
          if utf8 and utf8.char then
            out[#out + 1] = utf8.char(cp)
          else
            if cp < 128 then out[#out + 1] = string.char(cp)
            elseif cp < 2048 then out[#out + 1] = string.char(192 + math.floor(cp / 64), 128 + cp % 64)
            elseif cp < 65536 then out[#out + 1] = string.char(224 + math.floor(cp / 4096), 128 + math.floor(cp / 64) % 64, 128 + cp % 64)
            else out[#out + 1] = string.char(240 + math.floor(cp / 262144), 128 + math.floor(cp / 4096) % 64, 128 + math.floor(cp / 64) % 64, 128 + cp % 64) end
          end
          j = j + 6
        else
          out[#out + 1] = map[e] or error("invalid JSON escape")
          j = j + 2
        end
      else
        out[#out + 1] = x
        j = j + 1
      end
    end
    error("unterminated JSON string")
  elseif c == '{' then
    local t, j = setmetatable({}, M.object_metatable), skip(s, i + 1)
    if s:sub(j, j) == '}' then return t, j + 1 end
    while true do
      local k
      k, j = parse_value(s, j)
      assert(type(k) == "string", "JSON object key must be a string")
      j = skip(s, j)
      assert(s:sub(j, j) == ':', "expected colon")
      local v
      v, j = parse_value(s, skip(s, j + 1))
      t[k] = v
      j = skip(s, j)
      if s:sub(j, j) == '}' then return t, j + 1 end
      assert(s:sub(j, j) == ',', "expected comma")
      j = skip(s, j + 1)
    end
  elseif c == '[' then
    local t, j = setmetatable({}, M.array_metatable), skip(s, i + 1)
    if s:sub(j, j) == ']' then return t, j + 1 end
    while true do
      local v
      v, j = parse_value(s, j)
      t[#t + 1] = v
      j = skip(s, j)
      if s:sub(j, j) == ']' then return t, j + 1 end
      assert(s:sub(j, j) == ',', "expected comma")
      j = skip(s, j + 1)
    end
  else
    local w = s:match("^[%-%w%.]+", i)
    assert(w, "invalid JSON value")
    if w == "true" then return true, i + #w end
    if w == "false" then return false, i + #w end
    if w == "null" then return M.null, i + #w end
    assert(valid_number(w), "invalid JSON number")
    return assert(tonumber(w), "invalid JSON number"), i + #w
  end
end

function M.decode(s)
  local v, i = parse_value(s, 1)
  assert(skip(s, i) > #s, "trailing JSON")
  return v
end

function M.encode(v)
  if v == M.null then return "null" end
  local t = type(v)
  if t == "nil" then return "null" end
  if t == "boolean" or t == "number" then return tostring(v) end
  if t == "string" then
    local escaped = v:gsub("[%z\1-\31\\\"]", function(c)
      local map = { ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t", ["\\"] = "\\\\", ["\""] = "\\\"" }
      return map[c] or string.format("\\u%04x", c:byte())
    end)
    return '"' .. escaped .. '"'
  end
  if t == "table" then
    local a, n = {}, 0
    for k in pairs(v) do if type(k) == "number" then n = math.max(n, k) end end
    if getmetatable(v) == M.array_metatable or n > 0 then
      for i = 1, n do a[#a + 1] = M.encode(v[i]) end
      return '[' .. table.concat(a, ',') .. ']'
    end
    for k, x in pairs(v) do a[#a + 1] = M.encode(tostring(k)) .. ':' .. M.encode(x) end
    return '{' .. table.concat(a, ',') .. '}'
  end
  error("unsupported JSON type")
end

return M
