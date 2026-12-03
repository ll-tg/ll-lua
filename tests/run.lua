local function load(path)
  local chunk = assert(loadfile(path))
  return chunk()
end

load("tests/dsl.lua")
load("tests/schema.lua")
print("Lua smoke tests passed")
