-- Native task entrypoint: lua tasks.lua [check|test|refresh-api]
-- Keep repository-local module loading deterministic for clean invocations.
local root = arg[0]:match("^(.*)/[^/]+$") or "."
package.path = root .. "/src/?.lua;" .. root .. "/src/?/init.lua;" .. package.path
local action = arg[1] or "test"
local test_root = os.getenv("LL_REPO_TESTS_DIR") or "."
local source_files = {
	"src/ll-lua.lua",
	"src/ll-lua/api.lua",
	"src/ll-lua/api_catalog.lua",
	"src/ll-lua/api_parameter_types.lua",
	"src/ll-lua/dsl.lua",
	"src/ll-lua/json.lua",
	"src/ll-lua/codec.lua",
	"src/ll-lua/lifecycle.lua",
	"src/ll-lua/scheduler.lua",
	"src/ll-lua/coordination.lua",
	"src/ll-lua/metrics.lua",
	"src/ll-lua/policy.lua",
	"src/ll-lua/policy_rate_limiter.lua",
	"src/ll-lua/queue.lua",
	"src/ll-lua/dedup.lua",
	"src/ll-lua/storage.lua",
	"src/ll-lua/offset.lua",
	"src/ll-lua/transport.lua",
	"src/launcher/ll-lua",
	"examples/main.lua",
	"examples/bot.lua",
	"examples/echo.lua",
	"examples/shortest.lua",
	"examples/routing-policy.lua",
	"src/tools/generate_api_catalog.lua",
}
local function check_files(files)
	for _, path in ipairs(files) do
		local chunk, err = loadfile(path)
		assert(chunk, path .. ": " .. tostring(err))
	end
end
check_files(source_files)
print("syntax: " .. #source_files .. " Lua source files OK")
if action == "check" then
	return
end
if action == "refresh-api" then
	arg[1] = arg[2]
	dofile("src/tools/generate_api_catalog.lua")
	return
end
assert(action == "test", "usage: lua tasks.lua [check|test|refresh-api]")
local test_files = {
	test_root .. "/tests/run.lua",
	test_root .. "/tests/dsl.lua",
	test_root .. "/tests/schema.lua",
	test_root .. "/tests/conformance.lua",
	test_root .. "/tests/runtime.lua",
	test_root .. "/tests/scheduler.lua",
	test_root .. "/tests/coordination.lua",
	test_root .. "/tests/policy.lua",
}
check_files(test_files)
print("syntax: " .. #test_files .. " Lua test files OK")
for _, path in ipairs(test_files) do
	dofile(path)
end
