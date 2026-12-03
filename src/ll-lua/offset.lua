local M = {}

function M.load(path)
  if not path or path == "" then return 0 end
  local f = io.open(path, "rb")
  if not f then return 0 end
  local value = f:read("*a")
  f:close()
  local digits = value:match("^(%d+)\n?$")
  assert(digits, "invalid polling offset file")
  local offset = tonumber(digits)
  assert(offset and offset >= 0 and offset % 1 == 0, "invalid polling offset file")
  return offset
end

function M.save(path, offset)
  if not path or path == "" then return true end
  assert(type(offset) == "number" and offset >= 0 and offset % 1 == 0, "polling offset must be a non-negative integer")
  local tmp = path .. ".tmp"
  local f, err = io.open(tmp, "wb")
  if not f then return nil, "polling offset temp file open failed: " .. tostring(err) end
  local ok, write_err = f:write(string.format("%.0f\n", offset))
  if ok then ok, write_err = f:flush() end
  local closed, close_err = f:close()
  if not ok then os.remove(tmp); return nil, "polling offset write failed: " .. tostring(write_err) end
  if not closed then os.remove(tmp); return nil, "polling offset close failed: " .. tostring(close_err) end
  local renamed, rename_err = os.rename(tmp, path)
  if not renamed then os.remove(tmp); return nil, "polling offset replace failed: " .. tostring(rename_err) end
  return true
end

return M
