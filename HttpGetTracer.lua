-- HttpGetTracer.lua
-- Captures and logs URLs passed to HttpGet (and optionally request/http.request)
-- before and after running the target loader script.

local CONFIG = {
	TARGET_URL = "https://get.otterhook.xyz/loader",
	EXECUTE_TARGET = true,

	-- Hook request/http.request as a fallback in case a secondary payload avoids HttpGet.
	HOOK_REQUEST_APIS = true,
	REQUEST_GET_ONLY = true,

	-- Re-print a clean summary after delayed/post-load scripts settle (seconds).
	DELAYED_SUMMARIES = { 5, 15 },

	-- Optional helpers (kept off by default so console output stays URL-only).
	AUTO_COPY_UNIQUE = false,
	-- DUMP_BODY_PREVIEW = false,
}

local env = (type(getgenv) == "function" and getgenv()) or _G

-- Capture clean print/warn references before the target script can hook globals.
local safePrint = print
local safeWarn = warn
local pack = table.pack or function(...)
	return { n = select("#", ...), ... }
end
local unpack = table.unpack or unpack

local wrapCClosure = (type(newcclosure) == "function" and newcclosure) or function(fn)
	return fn
end
local getNamecall = (type(getnamecallmethod) == "function" and getnamecallmethod) or nil
local setNamecall = (type(setnamecallmethod) == "function" and setnamecallmethod) or nil
local hookFn = (type(hookfunction) == "function" and hookfunction)
	or (type(replaceclosure) == "function" and replaceclosure)
	or nil
local hookMeta = (type(hookmetamethod) == "function" and hookmetamethod) or nil

-- Reuse state across re-executions so hooks are never stacked twice.
local state = env.__HttpGetTracerState
if not state then
	state = {
		installed = false,
		active = true,
		startClock = os.clock(),
		sequence = {},
		uniqueHttpGet = {},
		seenHttpGet = {},
		uniqueRequest = {},
		seenRequest = {},
		hookedTargets = {},
		activeThreads = setmetatable({}, { __mode = "k" }),
	}
	env.__HttpGetTracerState = state
else
	state.active = true
	state.startClock = os.clock()
	state.sequence = {}
	state.uniqueHttpGet = {}
	state.seenHttpGet = {}
	state.uniqueRequest = {}
	state.seenRequest = {}
end

local function extractHttpGetUrl(first, second)
	if first == game and type(second) == "string" then
		return second
	end
	if type(first) == "string" then
		return first
	end
	return nil
end

local function recordUrl(kind, url, method)
	if not state.active then
		return
	end
	if type(url) ~= "string" or url == "" then
		return
	end

	local index = #state.sequence + 1
	local isDuplicate

	if kind == "HttpGet" then
		isDuplicate = state.seenHttpGet[url] == true
		if not isDuplicate then
			state.seenHttpGet[url] = true
			table.insert(state.uniqueHttpGet, url)
		end
	else
		isDuplicate = state.seenRequest[url] == true
		if not isDuplicate then
			state.seenRequest[url] = true
			table.insert(state.uniqueRequest, url)
		end
	end

	local entry = {
		index = index,
		kind = kind,
		method = method or "GET",
		url = url,
		elapsed = os.clock() - state.startClock,
		duplicate = isDuplicate,
	}
	table.insert(state.sequence, entry)

	local tag = (kind == "HttpGet") and "[HttpGet]" or string.format("[Request:%s]", entry.method)
	local dupNote = isDuplicate and " (repeat)" or ""
	safePrint(string.format("%s [%d] %s%s", tag, index, url, dupNote))
end

local function callGuarded(orig, ...)
	local co = coroutine.running()
	if state.activeThreads[co] then
		return orig(...)
	end

	state.activeThreads[co] = true
	local results = pack(pcall(orig, ...))
	state.activeThreads[co] = nil

	if not results[1] then
		error(results[2], 0)
	end
	return unpack(results, 2, results.n)
end

local function printSummary(headerLabel)
	safePrint("")
	safePrint("========================================")
	safePrint(string.format("HttpGet Tracer Summary (%s)", headerLabel or "manual"))
	safePrint("========================================")

	if #state.sequence == 0 then
		safePrint("No URLs captured yet.")
		safePrint("========================================")
		return
	end

	safePrint("-- Call Sequence --")
	for _, entry in ipairs(state.sequence) do
		local tag = (entry.kind == "HttpGet") and "HttpGet" or ("Request:" .. entry.method)
		local dup = entry.duplicate and " (repeat)" or ""
		safePrint(string.format("[%d] (%s | %.2fs) %s%s", entry.index, tag, entry.elapsed, entry.url, dup))
	end

	safePrint("")
	safePrint(string.format("-- Unique HttpGet URLs (%d) --", #state.uniqueHttpGet))
	for i, url in ipairs(state.uniqueHttpGet) do
		safePrint(string.format("[%d] %s", i, url))
	end

	if CONFIG.HOOK_REQUEST_APIS and #state.uniqueRequest > 0 then
		safePrint("")
		safePrint(string.format("-- Unique Request URLs (%d) --", #state.uniqueRequest))
		for i, url in ipairs(state.uniqueRequest) do
			safePrint(string.format("[%d] %s", i, url))
		end
	end

	safePrint("========================================")

	if CONFIG.AUTO_COPY_UNIQUE and type(setclipboard) == "function" and #state.uniqueHttpGet > 0 then
		pcall(setclipboard, table.concat(state.uniqueHttpGet, "\n"))
	end
end

local function makeNamecallWrapper(oldNamecall)
	return wrapCClosure(function(self, ...)
		local method = getNamecall()
		if state.active and self == game and (method == "HttpGet" or method == "HttpGetAsync") then
			local co = coroutine.running()
			if not state.activeThreads[co] then
				local url = ...
				-- Record via plain function calls before oldNamecall so namecallmethod stays intact.
				recordUrl("HttpGet", url)
				if setNamecall then
					setNamecall(method)
				end
				return callGuarded(oldNamecall, self, ...)
			end
		end
		return oldNamecall(self, ...)
	end)
end

local function installHooks()
	if state.installed then
		safePrint("[HttpGetTracer] Hooks already active; reset log state.")
		return
	end

	local installedAny = false

	-- 1) Hook direct HttpGet and request functions before __index so we hook original closures.
	if hookFn then
		local function tryHookHttpGet(fn, label)
			if type(fn) ~= "function" or state.hookedTargets[fn] then
				return
			end
			state.hookedTargets[fn] = true
			local ok, err = pcall(function()
				local orig
				orig = hookFn(fn, wrapCClosure(function(arg1, arg2, ...)
					if state.active then
						local co = coroutine.running()
						if not state.activeThreads[co] then
							local url = extractHttpGetUrl(arg1, arg2)
							recordUrl("HttpGet", url)
							return callGuarded(orig, arg1, arg2, ...)
						end
					end
					return orig(arg1, arg2, ...)
				end))
			end)
			if ok then
				installedAny = true
			else
				safeWarn("[HttpGetTracer] Failed to hook " .. label .. ":", err)
			end
		end

		local okGet, gameHttpGet = pcall(function() return game.HttpGet end)
		if okGet then tryHookHttpGet(gameHttpGet, "game.HttpGet") end

		local okGetAsync, gameHttpGetAsync = pcall(function() return game.HttpGetAsync end)
		if okGetAsync then tryHookHttpGet(gameHttpGetAsync, "game.HttpGetAsync") end

		tryHookHttpGet(HttpGet or env.HttpGet, "HttpGet")
		tryHookHttpGet(HttpGetAsync or env.HttpGetAsync, "HttpGetAsync")

		if CONFIG.HOOK_REQUEST_APIS then
			local function tryHookRequest(fn, label)
				if type(fn) ~= "function" or state.hookedTargets[fn] then
					return
				end
				state.hookedTargets[fn] = true
				local ok, err = pcall(function()
					local orig
					orig = hookFn(fn, wrapCClosure(function(opts, ...)
						if state.active and type(opts) == "table" then
							local co = coroutine.running()
							if not state.activeThreads[co] then
								local url = opts.Url or opts.url
								local method = string.upper(tostring(opts.Method or opts.method or "GET"))
								if not CONFIG.REQUEST_GET_ONLY or method == "GET" then
									recordUrl("Request", url, method)
								end
								return callGuarded(orig, opts, ...)
							end
						end
						return orig(opts, ...)
					end))
				end)
				if not ok then
					safeWarn("[HttpGetTracer] Failed to hook " .. label .. ":", err)
				end
			end

			tryHookRequest(request or env.request, "request")
			tryHookRequest(http_request or env.http_request, "http_request")
			local httpTbl = (type(http) == "table" and http) or (type(env.http) == "table" and env.http)
			if httpTbl then
				tryHookRequest(httpTbl.request, "http.request")
			end
			local synTbl = (type(syn) == "table" and syn) or (type(env.syn) == "table" and env.syn)
			if synTbl then
				tryHookRequest(synTbl.request, "syn.request")
			end
		end
	end

	-- 2) Hook game.__namecall (handles `game:HttpGet(url)`), then game.__index for unhooked getters.
	if hookMeta and getNamecall then
		local okNamecall, errNamecall = pcall(function()
			local oldNamecall
			oldNamecall = hookMeta(game, "__namecall", makeNamecallWrapper(function(...)
				return oldNamecall(...)
			end))
		end)
		if okNamecall then
			installedAny = true
		else
			safeWarn("[HttpGetTracer] __namecall hook failed:", errNamecall)
		end

		local wrappedIndexFns = setmetatable({}, { __mode = "k" })
		local okIndex, errIndex = pcall(function()
			local oldIndex
			oldIndex = hookMeta(game, "__index", wrapCClosure(function(self, key)
				if self == game and (key == "HttpGet" or key == "HttpGetAsync") then
					local fn = oldIndex(self, key)
					if type(fn) ~= "function" or state.hookedTargets[fn] then
						return fn
					end
					if not wrappedIndexFns[fn] then
						wrappedIndexFns[fn] = function(arg1, arg2, ...)
							if state.active then
								local co = coroutine.running()
								if not state.activeThreads[co] then
									local url = extractHttpGetUrl(arg1, arg2)
									recordUrl("HttpGet", url)
									return callGuarded(fn, arg1, arg2, ...)
								end
							end
							return fn(arg1, arg2, ...)
						end
					end
					return wrappedIndexFns[fn]
				end
				return oldIndex(self, key)
			end))
		end)
		if not okIndex then
			safeWarn("[HttpGetTracer] __index hook skipped:", errIndex)
		end
	elseif type(getrawmetatable) == "function" and type(setreadonly) == "function" and getNamecall then
		-- Fallback for executors without hookmetamethod.
		local okFallback, errFallback = pcall(function()
			local mt = getrawmetatable(game)
			local oldNamecall = mt.__namecall
			setreadonly(mt, false)
			mt.__namecall = makeNamecallWrapper(oldNamecall)
			setreadonly(mt, true)
		end)
		if okFallback then
			installedAny = true
		else
			safeWarn("[HttpGetTracer] metatable fallback failed:", errFallback)
		end
	end

	state.installed = installedAny
	if not installedAny then
		safeWarn("[HttpGetTracer] No supported hooking API found (hookmetamethod/hookfunction missing).")
	else
		safePrint("[HttpGetTracer] Background hooks active.")
	end
end

-- Public controller exposed on getgenv()/_G for manual inspection or toggling.
env.HttpGetTracer = {
	Summary = function()
		printSummary("manual")
	end,
	GetUrls = function()
		local copy = {}
		for i, u in ipairs(state.uniqueHttpGet) do
			copy[i] = u
		end
		return copy
	end,
	GetSequence = function()
		local copy = {}
		for i, entry in ipairs(state.sequence) do
			copy[i] = entry
		end
		return copy
	end,
	CopyUnique = function()
		if type(setclipboard) == "function" then
			setclipboard(table.concat(state.uniqueHttpGet, "\n"))
			safePrint("[HttpGetTracer] Copied unique HttpGet URLs to clipboard.")
		else
			safeWarn("[HttpGetTracer] setclipboard is not available in this executor.")
		end
	end,
	Stop = function()
		state.active = false
		safePrint("[HttpGetTracer] Capture paused.")
	end,
	Start = function()
		state.active = true
		safePrint("[HttpGetTracer] Capture resumed.")
	end,
}

installHooks()

if CONFIG.EXECUTE_TARGET and CONFIG.TARGET_URL ~= "" then
	safePrint("[HttpGetTracer] Running loader:", CONFIG.TARGET_URL)
	local ok, err = pcall(function()
		local body = game:HttpGet(CONFIG.TARGET_URL)
		local fn, loadErr = loadstring(body)
		if not fn then
			error("loadstring failed: " .. tostring(loadErr))
		end
		fn()
	end)
	if not ok then
		safeWarn("[HttpGetTracer] Loader execution error:", err)
	end

	printSummary("post-loader")

	-- Keep printing updated summaries for delayed/async HttpGet calls.
	local runToken = state.startClock
	for _, seconds in ipairs(CONFIG.DELAYED_SUMMARIES) do
		task.delay(seconds, function()
			if state.active and state.startClock == runToken then
				printSummary(string.format("+%ds background check", seconds))
			end
		end)
	end
end
