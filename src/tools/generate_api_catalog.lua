-- Refresh native Lua API metadata from upstream. Schema bytes stay in memory
-- (or in a caller-supplied offline fixture); only Lua source outputs are written.
local URL = "https://raw.githubusercontent.com/ll-tg/api/main/api.min.json"
local source_path = debug.getinfo(1, "S").source:gsub("^@", "")
local script_dir = source_path:match("^(.*)/[^/]+$") or "."
local root = script_dir .. "/../.."
package.path = root .. "/src/?.lua;" .. package.path
local json = require("ll-lua.json")
local preferred = {
	sendMessage = "send",
	sendPhoto = "photo",
	sendDocument = "document",
	sendLocation = "location",
	sendPoll = "poll",
	editMessageText = "edit",
	sendMediaGroup = "album",
	forwardMessage = "forward",
	copyMessage = "copy",
	getUpdates = "updates",
	setWebhook = "webhook",
	deleteWebhook = "off",
	banChatMember = "ban",
	getChatMemberCount = "count",
}
local prefixes = {}
for p in
	("add answer approve ban close convert copy create decline delete edit export forward get gift hide leave log open pin post promote read refund remove reopen replace repost restrict revoke save send set stop transfer unban unhide unpin upgrade upload verify"):gmatch(
		"%S+"
	)
do
	prefixes[p] = true
end
local function quote(s)
	return string.format("%q", s)
end
local function kebab(s)
	local o, prev = {}, false
	for i = 1, #s do
		local c = s:sub(i, i)
		if c:match("%u") and prev then
			o[#o + 1] = "-"
		end
		o[#o + 1] = c:lower()
		prev = c:match("[%l%d]") ~= nil
	end
	return table.concat(o)
end
local function candidate(method)
	local full = kebab(method)
	local pre, suf = full:match("^([^-]+)%-(.+)$")
	if pre and prefixes[pre] and suf and method:match("^[a-z]+") then
		return suf
	end
	return full
end
local function fields_for(obj, label)
	local fs = obj.fields or obj.params or {}
	assert(type(fs) == "table", label .. " fields must be an array")
	local field_count = 0
	for k in pairs(fs) do
		assert(type(k) == "number" and k >= 1 and k % 1 == 0, label .. " fields must be a dense array")
		field_count = field_count + 1
	end
	assert(field_count <= 2048, label .. " has too many fields")
	local names, params, required = {}, {}, {}
	for i = 1, field_count do
		local f = fs[i]
		assert(f ~= nil, label .. " fields must be a dense array")
		local name, req
		if type(f) == "string" then
			name, req = f, false
		else
			assert(
				type(f) == "table" and type(f.name) == "string" and f.name ~= "",
				label .. " field " .. i .. " lacks a name"
			)
			name, req = f.name, f.required == true
			if f.types ~= nil then
				assert(type(f.types) == "table" and #f.types <= 64, label .. " field " .. i .. " has invalid types")
				for _, t in ipairs(f.types) do
					assert(
						type(t) == "string" and #t > 0 and #t <= 256,
						label .. " field " .. i .. " has invalid type name"
					)
				end
			end
		end
		assert(not names[name], label .. " has duplicate field " .. name)
		names[name] = true
		params[#params + 1] = name
		if req then
			required[#required + 1] = name
		end
	end
	return params, required
end
local function validate(s)
	assert(
		type(s) == "table" and type(s.version) == "string" and s.version:match("Bot API %d+%.%d+"),
		"schema version is missing or invalid"
	)
	assert(type(s.methods) == "table" and type(s.types) == "table", "schema methods/types tables are required")
	local n = 0
	for name, obj in pairs(s.methods) do
		n = n + 1
		assert(
			type(name) == "string" and name:match("^[A-Za-z][A-Za-z0-9]*$") and type(obj) == "table",
			"invalid method entry"
		)
		fields_for(obj, name)
	end
	assert(n >= 100, "schema method count implausibly small: " .. n)
	assert(n <= 1000, "schema method count exceeds safety bound: " .. n)
	for name, obj in pairs(s.types) do
		assert(type(name) == "string" and type(obj) == "table", "invalid type entry")
		fields_for(obj, "type " .. name)
	end
	return n
end
local function render(s)
	local candidates, counts = {}, {}
	for m in pairs(s.methods) do
		if m ~= "answerCallbackQuery" and m ~= "answerInlineQuery" then
			local a = preferred[m] or candidate(m)
			candidates[m] = a
			counts[a] = (counts[a] or 0) + 1
		end
	end
	local routes = {}
	for m, a in pairs(candidates) do
		routes[preferred[m] or (counts[a] == 1 and a or kebab(m))] = m
	end
	local route_count, method_count = 0, 0
	for _ in pairs(routes) do
		route_count = route_count + 1
	end
	for _ in pairs(s.methods) do
		method_count = method_count + 1
	end
	assert(route_count == method_count - 2, "canonical route count mismatch")
	local methods = {}
	for m in pairs(s.methods) do
		methods[#methods + 1] = m
	end
	table.sort(methods)
	local rnames = {}
	for r in pairs(routes) do
		rnames[#rnames + 1] = r
	end
	table.sort(rnames)
	local c = {
		"-- Generated from ll-tg/api api.min.json; do not edit manually.",
		"-- API schema version: " .. s.version,
		"return {",
		"  method_to_route = {",
	}
	for _, r in ipairs(rnames) do
		c[#c + 1] = "    [" .. quote(r) .. "] = " .. quote(routes[r]) .. ","
	end
	c[#c + 1] = "  },"
	c[#c + 1] = "  methods = {"
	for _, m in ipairs(methods) do
		local p, req = fields_for(s.methods[m], m)
		local pp, rr = {}, {}
		for _, v in ipairs(p) do
			pp[#pp + 1] = quote(v)
		end
		for _, v in ipairs(req) do
			rr[#rr + 1] = quote(v)
		end
		c[#c + 1] = string.format(
			"    [%s] = { params = {%s}, required = {%s} },",
			quote(m),
			table.concat(pp, ", "),
			table.concat(rr, ", ")
		)
	end
	c[#c + 1] = "  },"
	c[#c + 1] = "}"
	local t = {
		"-- Generated from ll-tg/api api.min.json; do not edit manually.",
		"-- API schema version: " .. s.version,
		"return {",
	}
	for _, m in ipairs(methods) do
		t[#t + 1] = "  [" .. quote(m) .. "] = {"
		for _, f in ipairs(s.methods[m].fields or {}) do
			if type(f) == "table" and f.name and type(f.types) == "table" and #f.types > 0 then
				t[#t + 1] = "    [" .. quote(f.name) .. "] = " .. quote(table.concat(f.types, "|")) .. ","
			end
		end
		t[#t + 1] = "  },"
	end
	t[#t + 1] = "}"
	return table.concat(c, "\n") .. "\n", table.concat(t, "\n") .. "\n", route_count
end
local function read_source(source)
	if source and (source:sub(1, 1) == "/" or source:sub(1, 7) == "file://") then
		local path = source:sub(1, 7) == "file://" and source:sub(8) or source
		local f, e = io.open(path, "rb")
		assert(f, "cannot open schema fixture: " .. tostring(e))
		local d = f:read("*a")
		f:close()
		assert(#d <= 32 * 1024 * 1024, "schema fixture exceeds 32 MiB safety bound")
		return d
	end
	local tmp = os.tmpname()
	local cmd = "curl --fail --location --silent --show-error --max-time 30 "
		.. string.format("%q", source or URL)
		.. " --output "
		.. string.format("%q", tmp)
	local ok, why, code = os.execute(cmd)
	if not (ok == true or ok == 0) then
		os.remove(tmp)
		error("schema fetch failed (" .. tostring(why) .. " " .. tostring(code) .. ")")
	end
	local f, e = io.open(tmp, "rb")
	if not f then
		os.remove(tmp)
		error("cannot read fetched schema: " .. tostring(e))
	end
	local d = f:read(32 * 1024 * 1024 + 1)
	f:close()
	os.remove(tmp)
	assert(#d <= 32 * 1024 * 1024, "fetched schema exceeds 32 MiB safety bound")
	return d
end
local function atomic(path, data)
	local tmp = path .. ".tmp"
	local f, e = io.open(tmp, "wb")
	assert(f, "cannot write " .. tmp .. ": " .. tostring(e))
	assert(f:write(data))
	assert(f:flush())
	assert(f:close())
	local ok, err = os.rename(tmp, path)
	if not ok then
		os.remove(tmp)
		error("atomic replace failed: " .. tostring(err))
	end
end
local raw = read_source(arg[1])
local ok, s = pcall(json.decode, raw)
assert(ok, "schema JSON decode failed: " .. tostring(s))
local n = validate(s)
local catalog, types, routes = render(s)
atomic(root .. "/src/ll-lua/api_catalog.lua", catalog)
atomic(root .. "/src/ll-lua/api_parameter_types.lua", types)
print(("generated %d routes across %d methods from %s (%s); Lua files only"):format(routes, n, URL, s.version))
