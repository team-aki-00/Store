--!nolint
--[[
    SafeTrace: Defensive HTTP & loadstring Chain Logger for Roblox Executors
    - Logs Depth 0 (initial URL), Depth 1 (URLs inside it), Depth 2+ (nested loadstrings), etc.
    - Intercepts game:HttpGet / game.HttpGet / HttpGetAsync / HttpPost / request / http.request / loadstring
    - Extracts embedded https?:// URLs statically from fetched responses and compiled chunks
    - Blocks suspicious URLs (webhooks, Telegram bots, IP loggers, token/cookie endpoints) & stealer chunks
    - Guards against recursion and loops via visited-URL tracking, max depth, and call limits
]]

local CONFIG = {
	TARGET_URL = "https://get.otterhook.xyz/loader",

	-- Recursion & loop guards
	MAX_DEPTH = 10,
	MAX_HTTP_REQUESTS = 50,
	MAX_LOADSTRING_CALLS = 50,
	BLOCK_DUPLICATE_FETCHES = true, -- Prevent re-fetching already-visited URLs
	ASYNC_WAIT_TIMEOUT = 5,         -- Max seconds to wait for task.spawn/task.delay chains

	-- Safety controls
	DRY_RUN_ONLY = false,           -- If true: fetches Depth 0 only, logs static URLs, executes nothing
	BLOCK_WRITE_REQUESTS = true,    -- Block HttpPost and non-GET/HEAD requests (POST/PUT/PATCH/DELETE)
	BLOCK_SUSPICIOUS_CHUNKS = true, -- Block loadstring chunks flagged for webhooks/stealers
	BLOCK_GETCLIPBOARD = true,      -- Prevent traced code from reading your clipboard

	-- Output controls
	PRINT_LIVE_LOGS = true,
	PRINT_CODE_PREVIEW = true,
	PREVIEW_MAX_CHARS = 400,        -- Set to 0 to print full chunk text at each loadstring step
	COPY_TO_CLIPBOARD = true,
}

--------------------------------------------------------------------------------
-- Environment & Compatibility Helpers
--------------------------------------------------------------------------------

local getgenv_fn = getgenv or function() return _G end
local genv = getgenv_fn()

local pack = table.pack or function(...)
	return { n = select("#", ...), ... }
end
local unpack = table.unpack or unpack
local debugTraceback = (debug and debug.traceback) or tostring
local startClock = os.clock()

local function formatTimestamp()
	local ok, wall = pcall(os.date, "%H:%M:%S")
	local wallStr = ok and tostring(wall) or tostring(os.time())
	return string.format("%s (+%.3fs)", wallStr, os.clock() - startClock)
end

local function logLive(msg)
	if CONFIG.PRINT_LIVE_LOGS then
		print("[SafeTrace] " .. tostring(msg))
	end
end

local function truncateText(str, maxLen)
	if maxLen <= 0 or #str <= maxLen then
		return str
	end
	return string.sub(str, 1, maxLen) .. string.format("\n... [truncated %d bytes]", #str - maxLen)
end

--------------------------------------------------------------------------------
-- URL Extraction, Normalization & Threat Classification
--------------------------------------------------------------------------------

local URL_PATTERN = [=[[Hh][Tt][Tt][Pp][Ss]?://[^%s"'`<>%[%]%{%}%\\]+]=]

local IP_LOGGER_DOMAINS = {
	"grabify.link", "iplogger.org", "iplogger.com", "iplogger.ru",
	"2no.co", "yip.su", "blasze.tk", "blasze.com", "ezstat.ru",
	"iplis.ru", "02ip.ru", "ps3cfw.com", "stopify.co", "lovebird.guru",
	"trulove.guru", "dateing.club", "otherhalf.life", "shrekis.life",
	"datasig.io", "datauth.io", "trackip.net",
	"ipify.org", "icanhazip.com", "ifconfig.me", "ipinfo.io",
	"ip-api.com", "myexternalip.com", "checkip.amazonaws.com",
	"ident.me", "ipecho.net", "wtfismyip.com", "seeip.org",
	"ipgeolocation.io", "extreme-ip-lookup.com", "ipstack.com",
}

local CREDENTIAL_DOMAINS = {
	"auth.roblox.com",
	"accountsettings.roblox.com",
	"accountinformation.roblox.com",
	"billing.roblox.com",
	"twostepverification.roblox.com",
}

local function trimUrlTrailing(url)
	url = url:gsub("[.,;:]+$", "")
	while url:sub(-1) == ")" do
		local _, openCount = url:gsub("%(", "")
		local _, closeCount = url:gsub("%)", "")
		if closeCount > openCount then
			url = url:sub(1, -2)
			url = url:gsub("[.,;:]+$", "")
		else
			break
		end
	end
	return url
end

local function normalizeUrl(url)
	local trimmed = trimUrlTrailing((url or ""):gsub("^%s+", ""):gsub("%s+$", ""))
	local scheme, rest = string.match(trimmed, "^([Hh][Tt][Tt][Pp][Ss]?)://(.*)$")
	if not scheme then
		return trimmed
	end
	local hostAndPort, tail = string.match(rest, "^([^/%?#]+)(.*)$")
	if hostAndPort then
		return string.lower(scheme) .. "://" .. string.lower(hostAndPort) .. tail
	end
	return string.lower(scheme) .. "://" .. string.lower(rest)
end

local function extractHost(url)
	local host = string.match(string.lower(url), "^https?://([^/%?:@#]+)")
	if not host then
		return ""
	end
	host = host:gsub("^.*@", ""):gsub(":%d+$", "")
	return host
end

local function hostMatchesDomain(host, domain)
	return host == domain or string.sub(host, -(#domain + 1)) == "." .. domain
end

local function extractUrls(text)
	if type(text) ~= "string" or text == "" then
		return {}
	end
	local found = {}
	local seen = {}
	for raw in string.gmatch(text, URL_PATTERN) do
		local cleaned = trimUrlTrailing(raw)
		local norm = normalizeUrl(cleaned)
		if norm ~= "" and not seen[norm] then
			seen[norm] = true
			table.insert(found, cleaned)
		end
	end
	return found
end

local function classifyUrl(url)
	local reasons = {}
	local lower = string.lower(tostring(url or ""))
	local host = extractHost(lower)

	-- 1. Discord / Slack / Webhook services
	if lower:find("discord%.com/api/webhooks", 1)
		or lower:find("discordapp%.com/api/webhooks", 1)
		or lower:find("discord%.com/api/v%d+/webhooks", 1)
		or lower:find("discordapp%.com/api/v%d+/webhooks", 1)
		or lower:find("hooks%.hyra%.io", 1)
		or lower:find("webhook%.lewisakura%.moe", 1)
		or lower:find("hooks%.slack%.com/services", 1)
		or lower:find("/webhooks?/", 1)
		or lower:find("[?&]webhooks?=", 1)
	then
		table.insert(reasons, "Webhook endpoint")
	end

	-- 2. Telegram Bot API
	if lower:find("api%.telegram%.org/bot", 1) or lower:find("api%.telegram%.org/file/bot", 1) then
		table.insert(reasons, "Telegram Bot API endpoint")
	end

	-- 3. IP loggers and IP lookup endpoints
	for _, domain in ipairs(IP_LOGGER_DOMAINS) do
		if hostMatchesDomain(host, domain) then
			table.insert(reasons, "IP logger/lookup domain (" .. domain .. ")")
			break
		end
	end
	if lower:find("httpbin%.org/ip", 1) or lower:find("httpbin%.org/headers", 1) then
		table.insert(reasons, "IP/header reflection endpoint")
	end

	-- 4. Roblox / Discord credential, cookie, or token endpoints
	for _, domain in ipairs(CREDENTIAL_DOMAINS) do
		if hostMatchesDomain(host, domain) then
			table.insert(reasons, "Sensitive auth/account domain (" .. domain .. ")")
			break
		end
	end
	if lower:find("users%.roblox%.com/v1/users/authenticated", 1)
		or lower:find("discord%.com/api/v%d+/users/@me", 1)
		or lower:find("discordapp%.com/api/v%d+/users/@me", 1)
		or lower:find("discord%.com/api/v%d+/auth", 1)
		or lower:find("discordapp%.com/api/v%d+/auth", 1)
	then
		table.insert(reasons, "Authenticated account/token API")
	end

	local keywordChecks = {
		{ pat = "roblosecurity", label = "ROBLOSECURITY reference in URL" },
		{ pat = "tokengrab",     label = "Suspicious keyword (tokengrab)" },
		{ pat = "grabtoken",     label = "Suspicious keyword (grabtoken)" },
		{ pat = "cookielog",     label = "Suspicious keyword (cookielog)" },
		{ pat = "stealer",       label = "Suspicious keyword (stealer)" },
		{ pat = "keylog",        label = "Suspicious keyword (keylog)" },
		{ pat = "[?&]token=",    label = "Token query parameter" },
		{ pat = "[?&]cookie=",   label = "Cookie query parameter" },
		{ pat = "[?&]password=", label = "Password query parameter" },
		{ pat = "[?&]secret=",   label = "Secret query parameter" },
	}
	for _, check in ipairs(keywordChecks) do
		if lower:find(check.pat, 1) then
			table.insert(reasons, check.label)
		end
	end

	return (#reasons > 0), reasons
end

local function inspectRequestOptions(options)
	local reasons = {}
	local method = string.upper(tostring(options.Method or options.method or "GET"))

	if CONFIG.BLOCK_WRITE_REQUESTS and method ~= "GET" and method ~= "HEAD" then
		table.insert(reasons, "Non-GET HTTP method blocked (" .. method .. ")")
	end

	local headers = options.Headers or options.headers
	if type(headers) == "table" then
		for k, v in pairs(headers) do
			local kl = string.lower(tostring(k))
			local vl = string.lower(tostring(v))
			if kl == "authorization" or kl == "cookie" or vl:find("roblosecurity", 1, true) then
				table.insert(reasons, "Sensitive HTTP header (" .. tostring(k) .. ")")
			end
		end
	end

	local body = options.Body or options.body
	if type(body) == "string" and body ~= "" then
		local bl = string.lower(body)
		if bl:find("roblosecurity", 1, true)
			or bl:find("discord.com/api/webhooks", 1, true)
			or bl:find("api.telegram.org/bot", 1, true)
			or bl:find("local storage", 1, true)
			or bl:find("leveldb", 1, true)
		then
			table.insert(reasons, "Sensitive payload in HTTP Body")
		end
	end

	return (#reasons > 0), reasons
end

local function inspectCodeChunk(code)
	local reasons = {}
	local lower = string.lower(code)

	-- Scan URLs inside the chunk
	local embeddedUrls = extractUrls(code)
	for _, u in ipairs(embeddedUrls) do
		local bad, urlReasons = classifyUrl(u)
		if bad then
			table.insert(reasons, "Embedded suspicious URL: " .. u .. " [" .. table.concat(urlReasons, ", ") .. "]")
		end
	end

	-- Code-level credential/stealer heuristics
	if lower:find("roblosecurity", 1, true) then
		table.insert(reasons, "References .ROBLOSECURITY")
	end
	if lower:find("discord.com/api/webhooks", 1, true) or lower:find("discordapp.com/api/webhooks", 1, true) then
		table.insert(reasons, "Contains Discord webhook string")
	end
	if lower:find("api.telegram.org/bot", 1, true) then
		table.insert(reasons, "Contains Telegram Bot API string")
	end
	if (lower:find("leveldb", 1, true) or lower:find("local storage", 1, true))
		and (lower:find("discord", 1, true) or lower:find("token", 1, true))
	then
		table.insert(reasons, "Browser/Discord local storage token access pattern")
	end
	if (lower:find("readfile", 1, true) or lower:find("listfiles", 1, true))
		and (lower:find("appdata", 1, true) or lower:find("cookies", 1, true) or lower:find("login data", 1, true))
	then
		table.insert(reasons, "Filesystem credential/cookie reading pattern")
	end
	if lower:find("getclipboard", 1, true)
		and (lower:find("httppost", 1, true) or lower:find("request", 1, true) or lower:find("webhook", 1, true))
	then
		table.insert(reasons, "Clipboard read paired with HTTP exfiltration")
	end

	return (#reasons > 0), reasons, embeddedUrls
end

--------------------------------------------------------------------------------
-- State: Deduplicated URL Registry, Depth & Loop Guards
--------------------------------------------------------------------------------

local activeSession = false
local isInternalFetch = false
local httpRequestCount = 0
local loadstringCount = 0
local pendingAsyncTasks = 0
local sequenceCounter = 0

local urlEntries = {}      -- [normalizedUrl] -> entry
local urlEntryList = {}    -- ordered list of entries
local fetchedUrls = {}     -- [normalizedUrl] -> true once HTTP requested
local activeFetchStack = {} -- [normalizedUrl] -> true while on call stack
local loadstringLogs = {}  -- step records

-- Per-coroutine depth tracking (weak keys so finished coroutines are GC'd)
local threadDepths = setmetatable({}, { __mode = "k" })

local function getCurrentDepth()
	local d = threadDepths[coroutine.running()]
	return d or 0
end

local function recordUrl(url, depth, methodTag, blocked, reasons)
	local norm = normalizeUrl(url)
	if norm == "" then
		return nil
	end

	local entry = urlEntries[norm]
	if not entry then
		sequenceCounter += 1
		entry = {
			order = sequenceCounter,
			url = trimUrlTrailing(url),
			normalized = norm,
			minDepth = depth,
			firstTime = formatTimestamp(),
			methods = {},
			methodSet = {},
			blocked = false,
			reasons = {},
			reasonSet = {},
			hits = 0,
		}
		urlEntries[norm] = entry
		table.insert(urlEntryList, entry)
	end

	entry.hits += 1
	if depth < entry.minDepth then
		entry.minDepth = depth
	end
	if methodTag and not entry.methodSet[methodTag] then
		entry.methodSet[methodTag] = true
		table.insert(entry.methods, methodTag)
	end
	if blocked then
		entry.blocked = true
	end
	if type(reasons) == "table" then
		for _, r in ipairs(reasons) do
			if not entry.reasonSet[r] then
				entry.reasonSet[r] = true
				table.insert(entry.reasons, r)
			end
		end
	end
	return entry
end

local function scanAndRecordBodyUrls(text, childDepth, tag)
	local urls = extractUrls(text)
	for _, u in ipairs(urls) do
		local suspicious, reasons = classifyUrl(u)
		recordUrl(u, childDepth, tag or "STATIC_SCAN", suspicious, reasons)
	end
	return urls
end

--------------------------------------------------------------------------------
-- Originals Capture & Restoration Tracking
--------------------------------------------------------------------------------

local restoreCallbacks = {}
local hookedFunctions = {}

local rawGame = game
local okRawHttpGet, rawGameHttpGet = pcall(function() return rawGame.HttpGet end)
if not okRawHttpGet or type(rawGameHttpGet) ~= "function" then
	rawGameHttpGet = nil
end

local origLoadstring = loadstring
local origRequestFns = {}

local function addRestore(fn)
	table.insert(restoreCallbacks, fn)
end

local function restoreAllHooks()
	activeSession = false
	for i = #restoreCallbacks, 1, -1 do
		pcall(restoreCallbacks[i])
	end
	table.clear(restoreCallbacks)
end

--------------------------------------------------------------------------------
-- Core Interception Handlers
--------------------------------------------------------------------------------

local function safeRawHttpGet(url, ...)
	if rawGameHttpGet then
		return rawGameHttpGet(rawGame, url, ...)
	end
	isInternalFetch = true
	local ok, res = pcall(rawGame.HttpGet, rawGame, url, ...)
	isInternalFetch = false
	if not ok then
		error(res, 0)
	end
	return res
end

local function handleHttpGet(methodTag, url, ...)
	local depth = getCurrentDepth()
	if type(url) ~= "string" then
		return ""
	end

	local norm = normalizeUrl(url)
	local suspicious, reasons = classifyUrl(url)

	if suspicious then
		recordUrl(url, depth, methodTag, true, reasons)
		logLive(string.format("[BLOCKED @ Depth %d] %s -> %s (%s)", depth, methodTag, url, table.concat(reasons, "; ")))
		return ""
	end

	if depth > CONFIG.MAX_DEPTH then
		local r = { "Max depth exceeded (" .. CONFIG.MAX_DEPTH .. ")" }
		recordUrl(url, depth, methodTag, true, r)
		logLive(string.format("[BLOCKED @ Depth %d] %s -> %s (%s)", depth, methodTag, url, r[1]))
		return ""
	end

	if activeFetchStack[norm] then
		local r = { "Recursion cycle detected" }
		recordUrl(url, depth, methodTag, true, r)
		logLive(string.format("[SKIPPED_CYCLE @ Depth %d] %s -> %s", depth, methodTag, url))
		return ""
	end

	if CONFIG.BLOCK_DUPLICATE_FETCHES and fetchedUrls[norm] then
		recordUrl(url, depth, methodTag, false, { "Duplicate HTTP fetch skipped (visited-URL guard)" })
		logLive(string.format("[SKIPPED_VISITED @ Depth %d] %s -> %s", depth, methodTag, url))
		return ""
	end

	if httpRequestCount >= CONFIG.MAX_HTTP_REQUESTS then
		local r = { "Max HTTP requests exceeded (" .. CONFIG.MAX_HTTP_REQUESTS .. ")" }
		recordUrl(url, depth, methodTag, true, r)
		logLive(string.format("[BLOCKED @ Depth %d] %s -> %s (%s)", depth, methodTag, url, r[1]))
		return ""
	end

	httpRequestCount += 1
	fetchedUrls[norm] = true
	activeFetchStack[norm] = true
	recordUrl(url, depth, methodTag, false, nil)
	logLive(string.format("[HTTP @ Depth %d] %s -> %s", depth, methodTag, url))

	local args = pack(...)
	local ok, body = pcall(function()
		return safeRawHttpGet(url, unpack(args, 1, args.n))
	end)
	activeFetchStack[norm] = nil

	if not ok then
		logLive(string.format("[HTTP ERROR @ Depth %d] %s: %s", depth, url, tostring(body)))
		return ""
	end

	if type(body) == "string" then
		local staticUrls = scanAndRecordBodyUrls(body, depth + 1, "STATIC_SCAN")
		if #staticUrls > 0 then
			logLive(string.format("[STATIC SCAN @ Depth %d] Found %d URL(s) in response from %s", depth + 1, #staticUrls, url))
		end
	end

	return body
end

local function handleHttpPost(methodTag, url)
	local depth = getCurrentDepth()
	if type(url) ~= "string" then
		return ""
	end
	local suspicious, reasons = classifyUrl(url)
	local blockReasons = {}
	for _, r in ipairs(reasons) do
		table.insert(blockReasons, r)
	end
	if CONFIG.BLOCK_WRITE_REQUESTS then
		table.insert(blockReasons, methodTag .. " blocked by policy")
	end

	if suspicious or CONFIG.BLOCK_WRITE_REQUESTS then
		recordUrl(url, depth, methodTag, true, blockReasons)
		logLive(string.format("[BLOCKED @ Depth %d] %s -> %s (%s)", depth, methodTag, url, table.concat(blockReasons, "; ")))
		return ""
	end

	recordUrl(url, depth, methodTag, true, { "Outbound POST disabled in SafeTrace" })
	return ""
end

local function handleRequest(sourceName, options, origFn)
	local depth = getCurrentDepth()
	if type(options) ~= "table" then
		return { Success = false, StatusCode = 400, StatusMessage = "Invalid request options", Headers = {}, Body = "" }
	end

	local url = options.Url or options.url
	local method = string.upper(tostring(options.Method or options.method or "GET"))
	local methodTag = sourceName .. ":" .. method

	if type(url) ~= "string" or url == "" then
		return { Success = false, StatusCode = 400, StatusMessage = "Missing URL", Headers = {}, Body = "" }
	end

	local norm = normalizeUrl(url)
	local urlBad, urlReasons = classifyUrl(url)
	local reqBad, reqReasons = inspectRequestOptions(options)

	local combinedReasons = {}
	for _, r in ipairs(urlReasons) do table.insert(combinedReasons, r) end
	for _, r in ipairs(reqReasons) do table.insert(combinedReasons, r) end

	if urlBad or reqBad then
		recordUrl(url, depth, methodTag, true, combinedReasons)
		logLive(string.format("[BLOCKED @ Depth %d] %s -> %s (%s)", depth, methodTag, url, table.concat(combinedReasons, "; ")))
		return { Success = false, StatusCode = 403, StatusMessage = "Blocked by SafeTrace", Headers = {}, Body = "" }
	end

	if depth > CONFIG.MAX_DEPTH then
		local r = { "Max depth exceeded (" .. CONFIG.MAX_DEPTH .. ")" }
		recordUrl(url, depth, methodTag, true, r)
		logLive(string.format("[BLOCKED @ Depth %d] %s -> %s (%s)", depth, methodTag, url, r[1]))
		return { Success = false, StatusCode = 429, StatusMessage = r[1], Headers = {}, Body = "" }
	end

	if activeFetchStack[norm] then
		local r = { "Recursion cycle detected" }
		recordUrl(url, depth, methodTag, true, r)
		logLive(string.format("[SKIPPED_CYCLE @ Depth %d] %s -> %s", depth, methodTag, url))
		return { Success = false, StatusCode = 429, StatusMessage = r[1], Headers = {}, Body = "" }
	end

	if CONFIG.BLOCK_DUPLICATE_FETCHES and fetchedUrls[norm] then
		recordUrl(url, depth, methodTag, false, { "Duplicate HTTP fetch skipped (visited-URL guard)" })
		logLive(string.format("[SKIPPED_VISITED @ Depth %d] %s -> %s", depth, methodTag, url))
		return { Success = false, StatusCode = 200, StatusMessage = "Skipped visited URL", Headers = {}, Body = "" }
	end

	if httpRequestCount >= CONFIG.MAX_HTTP_REQUESTS then
		local r = { "Max HTTP requests exceeded (" .. CONFIG.MAX_HTTP_REQUESTS .. ")" }
		recordUrl(url, depth, methodTag, true, r)
		logLive(string.format("[BLOCKED @ Depth %d] %s -> %s (%s)", depth, methodTag, url, r[1]))
		return { Success = false, StatusCode = 429, StatusMessage = r[1], Headers = {}, Body = "" }
	end

	httpRequestCount += 1
	fetchedUrls[norm] = true
	activeFetchStack[norm] = true
	recordUrl(url, depth, methodTag, false, nil)
	logLive(string.format("[HTTP @ Depth %d] %s -> %s", depth, methodTag, url))

	local ok, res = pcall(origFn, options)
	activeFetchStack[norm] = nil

	if not ok then
		logLive(string.format("[HTTP ERROR @ Depth %d] %s: %s", depth, url, tostring(res)))
		return { Success = false, StatusCode = 500, StatusMessage = tostring(res), Headers = {}, Body = "" }
	end

	if type(res) == "table" and type(res.Body) == "string" then
		local staticUrls = scanAndRecordBodyUrls(res.Body, depth + 1, "STATIC_SCAN")
		if #staticUrls > 0 then
			logLive(string.format("[STATIC SCAN @ Depth %d] Found %d URL(s) in response from %s", depth + 1, #staticUrls, url))
		end
	end

	return res
end

--------------------------------------------------------------------------------
-- Sandbox Environment & Chunk Wrapping (handles task/coroutine depth too)
--------------------------------------------------------------------------------

local wrappedLoadstring -- forward declaration
local makeChunkEnv      -- forward declaration

local function makeProxyTable(baseTbl, overrides)
	if type(baseTbl) ~= "table" then
		return nil
	end
	return setmetatable({}, {
		__index = function(_, k)
			if overrides[k] ~= nil then
				return overrides[k]
			end
			return baseTbl[k]
		end,
		__newindex = function(_, k, v)
			if overrides[k] == nil then
				baseTbl[k] = v
			end
		end,
	})
end

local function makeProxyGame(realG)
	local httpGetProxy = function(selfArg, urlArg, ...)
		local url = (type(selfArg) == "string") and selfArg or urlArg
		if type(selfArg) == "string" then
			return handleHttpGet("game.HttpGet", url, urlArg, ...)
		end
		return handleHttpGet("game:HttpGet", url, ...)
	end

	local httpPostProxy = function(selfArg, urlArg, ...)
		local url = (type(selfArg) == "string") and selfArg or urlArg
		return handleHttpPost("game:HttpPost", url)
	end

	return setmetatable({}, {
		__index = function(_, k)
			if k == "HttpGet" or k == "HttpGetAsync" then
				return httpGetProxy
			elseif k == "HttpPost" or k == "HttpPostAsync" then
				return httpPostProxy
			elseif k == "GetService" or k == "getService" then
				return function(_, serviceName)
					local svc = realG:GetService(serviceName)
					if serviceName == "HttpService" then
						return setmetatable({}, {
							__index = function(_, sk)
								if sk == "GetAsync" then
									return function(_, u, ...) return handleHttpGet("HttpService:GetAsync", u, ...) end
								elseif sk == "PostAsync" then
									return function(_, u) return handleHttpPost("HttpService:PostAsync", u) end
								elseif sk == "RequestAsync" then
									return function(_, opts)
										return handleRequest("HttpService:RequestAsync", opts, function(o)
											return svc:RequestAsync(o)
										end)
									end
								end
								local v = svc[sk]
								if type(v) == "function" then
									return function(_, ...) return v(svc, ...) end
								end
								return v
							end,
						})
					end
					return svc
				end
			end
			local val = realG[k]
			if type(val) == "function" then
				return function(_, ...) return val(realG, ...) end
			end
			return val
		end,
	})
end

local function wrapTaskCallback(fn, inheritedDepth)
	return function(...)
		local co = coroutine.running()
		local prev = threadDepths[co]
		threadDepths[co] = inheritedDepth
		pendingAsyncTasks += 1
		local args = pack(...)
		local ok, res = pcall(function()
			return fn(unpack(args, 1, args.n))
		end)
		pendingAsyncTasks -= 1
		threadDepths[co] = prev
		if not ok then
			logLive("[Async Error @ Depth " .. tostring(inheritedDepth) .. "] " .. tostring(res))
		end
		return res
	end
end

local function buildSafeOverrides(hasMetamethodHooks)
	local overrides = {
		loadstring = wrappedLoadstring,
	}

	if not hasMetamethodHooks then
		overrides.game = makeProxyGame(rawGame)
	end

	if CONFIG.BLOCK_GETCLIPBOARD then
		overrides.getclipboard = function()
			logLive("[BLOCKED @ Depth " .. getCurrentDepth() .. "] Blocked getclipboard() call")
			return ""
		end
	end

	if type(request) == "function" then
		local orig = origRequestFns[request] or request
		overrides.request = function(opts) return handleRequest("request", opts, orig) end
	end
	if type(http_request) == "function" then
		local orig = origRequestFns[http_request] or http_request
		overrides.http_request = function(opts) return handleRequest("http_request", opts, orig) end
	end
	if type(http) == "table" and type(http.request) == "function" then
		local orig = origRequestFns[http.request] or http.request
		overrides.http = makeProxyTable(http, {
			request = function(opts) return handleRequest("http.request", opts, orig) end,
		})
	end
	if type(syn) == "table" and type(syn.request) == "function" then
		local orig = origRequestFns[syn.request] or syn.request
		overrides.syn = makeProxyTable(syn, {
			request = function(opts) return handleRequest("syn.request", opts, orig) end,
		})
	end
	if type(fluxus) == "table" and type(fluxus.request) == "function" then
		local orig = origRequestFns[fluxus.request] or fluxus.request
		overrides.fluxus = makeProxyTable(fluxus, {
			request = function(opts) return handleRequest("fluxus.request", opts, orig) end,
		})
	end

	-- Propagate depth across spawned tasks and coroutines
	if type(task) == "table" then
		local taskOverrides = {}
		if type(task.spawn) == "function" then
			local origSpawn = task.spawn
			taskOverrides.spawn = function(fn, ...)
				if type(fn) == "function" then
					return origSpawn(wrapTaskCallback(fn, getCurrentDepth()), ...)
				end
				return origSpawn(fn, ...)
			end
		end
		if type(task.defer) == "function" then
			local origDefer = task.defer
			taskOverrides.defer = function(fn, ...)
				if type(fn) == "function" then
					return origDefer(wrapTaskCallback(fn, getCurrentDepth()), ...)
				end
				return origDefer(fn, ...)
			end
		end
		if type(task.delay) == "function" then
			local origDelay = task.delay
			taskOverrides.delay = function(sec, fn, ...)
				if type(fn) == "function" then
					return origDelay(sec, wrapTaskCallback(fn, getCurrentDepth()), ...)
				end
				return origDelay(sec, fn, ...)
			end
		end
		overrides.task = makeProxyTable(task, taskOverrides)
	end

	if type(spawn) == "function" then
		local origLegacySpawn = spawn
		overrides.spawn = function(fn)
			if type(fn) == "function" then
				return origLegacySpawn(wrapTaskCallback(fn, getCurrentDepth()))
			end
			return origLegacySpawn(fn)
		end
	end

	if type(coroutine) == "table" then
		local coOverrides = {}
		if type(coroutine.create) == "function" then
			local origCreate = coroutine.create
			coOverrides.create = function(fn)
				local d = getCurrentDepth()
				return origCreate(function(...)
					local co = coroutine.running()
					threadDepths[co] = d
					return fn(...)
				end)
			end
		end
		if type(coroutine.wrap) == "function" then
			local origWrap = coroutine.wrap
			coOverrides.wrap = function(fn)
				local d = getCurrentDepth()
				return origWrap(function(...)
					local co = coroutine.running()
					threadDepths[co] = d
					return fn(...)
				end)
			end
		end
		overrides.coroutine = makeProxyTable(coroutine, coOverrides)
	end

	return overrides
end

local activeOverrides = {}

makeChunkEnv = function(parentEnv)
	local base = parentEnv or genv
	return setmetatable({}, {
		__index = function(_, k)
			if activeOverrides[k] ~= nil then
				return activeOverrides[k]
			end
			return base[k]
		end,
		__newindex = function(_, k, v)
			if activeOverrides[k] == nil then
				base[k] = v
			end
		end,
	})
end

wrappedLoadstring = function(code, chunkName)
	local callerDepth = getCurrentDepth()
	local execDepth = callerDepth + 1

	if type(code) ~= "string" then
		return origLoadstring(code, chunkName)
	end

	loadstringCount += 1
	local stepId = loadstringCount
	local label = chunkName and tostring(chunkName) or ("chunk_" .. stepId)

	-- Extract & record any URLs inside the chunk text immediately
	local urls = scanAndRecordBodyUrls(code, execDepth, "STATIC_SCAN")
	local isSuspicious, reasons = inspectCodeChunk(code)

	local status = "ALLOWED"
	if execDepth > CONFIG.MAX_DEPTH then
		status = "BLOCKED_MAX_DEPTH"
		table.insert(reasons, "Max depth exceeded (" .. CONFIG.MAX_DEPTH .. ")")
	elseif stepId > CONFIG.MAX_LOADSTRING_CALLS then
		status = "BLOCKED_MAX_CALLS"
		table.insert(reasons, "Max loadstring count exceeded (" .. CONFIG.MAX_LOADSTRING_CALLS .. ")")
	elseif CONFIG.DRY_RUN_ONLY then
		status = "SKIPPED_DRY_RUN"
	elseif isSuspicious and CONFIG.BLOCK_SUSPICIOUS_CHUNKS then
		status = "BLOCKED_SUSPICIOUS"
	end

	table.insert(loadstringLogs, {
		step = stepId,
		depth = execDepth,
		chunkName = label,
		bytes = #code,
		urls = urls,
		status = status,
		reasons = reasons,
		time = formatTimestamp(),
	})

	logLive(string.format(
		"[loadstring #%d @ Depth %d] name=%s | bytes=%d | urls=%d | status=%s",
		stepId, execDepth, label, #code, #urls, status
	))
	if CONFIG.PRINT_CODE_PREVIEW then
		print("----- [Code Preview #" .. stepId .. "] -----\n" .. truncateText(code, CONFIG.PREVIEW_MAX_CHARS) .. "\n----------------------------------")
	end

	if status ~= "ALLOWED" then
		if #reasons > 0 then
			logLive("[loadstring #" .. stepId .. " Reason] " .. table.concat(reasons, "; "))
		end
		return function()
			return nil
		end
	end

	local compiled, err = origLoadstring(code, chunkName)
	if not compiled then
		logLive(string.format("[loadstring #%d Compile Error] %s", stepId, tostring(err)))
		return nil, err
	end

	if setfenv then
		pcall(setfenv, compiled, makeChunkEnv(getfenv and getfenv(compiled) or genv))
	end

	return function(...)
		local co = coroutine.running()
		local prevDepth = threadDepths[co]
		threadDepths[co] = execDepth

		local callArgs = pack(...)
		local results = pack(xpcall(function()
			return compiled(unpack(callArgs, 1, callArgs.n))
		end, debugTraceback))

		threadDepths[co] = prevDepth

		if not results[1] then
			logLive(string.format("[loadstring #%d Runtime Error @ Depth %d] %s", stepId, execDepth, tostring(results[2])))
			error(results[2], 0)
		end

		return unpack(results, 2, results.n)
	end
end

--------------------------------------------------------------------------------
-- Hook Installation (Executor-Native Hooks + Fallback Overrides)
--------------------------------------------------------------------------------

local function installHooks()
	local hasMetamethodHooks = false
	local wrapC = newcclosure or function(f) return f end

	-- 1. Hook game.__namecall and game.__index if supported
	if type(hookmetamethod) == "function" and type(getnamecallmethod) == "function" then
		local wrappedIndexHttpGet = wrapC(function(selfArg, urlArg, ...)
			if not activeSession then
				if rawGameHttpGet then
					return rawGameHttpGet(selfArg, urlArg, ...)
				end
				return nil
			end
			local url = (type(selfArg) == "string") and selfArg or urlArg
			if type(selfArg) == "string" then
				return handleHttpGet("game.HttpGet", url, urlArg, ...)
			end
			return handleHttpGet("game.HttpGet", url, ...)
		end)

		local wrappedIndexHttpPost = wrapC(function(selfArg, urlArg, ...)
			local url = (type(selfArg) == "string") and selfArg or urlArg
			return handleHttpPost("game.HttpPost", url)
		end)

		local oldNamecall
		local okNc, ncPrev = pcall(hookmetamethod, rawGame, "__namecall", wrapC(function(self, ...)
			if activeSession and not isInternalFetch then
				local method = getnamecallmethod()
				if self == rawGame then
					if method == "HttpGet" or method == "HttpGetAsync" then
						return handleHttpGet("game:" .. method, (...), select(2, ...))
					elseif method == "HttpPost" or method == "HttpPostAsync" then
						return handleHttpPost("game:" .. method, (...))
					end
				elseif typeof and typeof(self) == "Instance" and self.ClassName == "HttpService" then
					if method == "GetAsync" then
						return handleHttpGet("HttpService:GetAsync", (...), select(2, ...))
					elseif method == "PostAsync" then
						return handleHttpPost("HttpService:PostAsync", (...))
					elseif method == "RequestAsync" then
						local opts = (...)
						return handleRequest("HttpService:RequestAsync", opts, function(o)
							return oldNamecall(self, o)
						end)
					end
				end
			end
			return oldNamecall(self, ...)
		end))

		if okNc and type(ncPrev) == "function" then
			oldNamecall = ncPrev
			hasMetamethodHooks = true
			addRestore(function()
				hookmetamethod(rawGame, "__namecall", oldNamecall)
			end)
		end

		local oldIndex
		local okIdx, idxPrev = pcall(hookmetamethod, rawGame, "__index", wrapC(function(self, key)
			if activeSession and self == rawGame then
				if key == "HttpGet" or key == "HttpGetAsync" then
					return wrappedIndexHttpGet
				elseif key == "HttpPost" or key == "HttpPostAsync" then
					return wrappedIndexHttpPost
				end
			end
			return oldIndex(self, key)
		end))

		if okIdx and type(idxPrev) == "function" then
			oldIndex = idxPrev
			addRestore(function()
				hookmetamethod(rawGame, "__index", oldIndex)
			end)
		end
	end

	-- 2. Hook global HTTP request functions and loadstring if hookfunction exists
	local function tryHookFn(fn, name, factory)
		if type(fn) ~= "function" or hookedFunctions[fn] then
			return
		end
		if type(hookfunction) == "function" then
			hookedFunctions[fn] = true
			local origRef
			local wrapper = wrapC(factory(function(...)
				return origRef(...)
			end))
			local ok, prev = pcall(hookfunction, fn, wrapper)
			if ok and type(prev) == "function" then
				origRef = prev
				origRequestFns[fn] = prev
				addRestore(function()
					if type(restorefunction) == "function" then
						restorefunction(fn)
					else
						hookfunction(fn, prev)
					end
				end)
			end
		end
	end

	tryHookFn(loadstring, "loadstring", function(callOrig)
		origLoadstring = callOrig
		return function(code, chunkName)
			if not activeSession then
				return callOrig(code, chunkName)
			end
			return wrappedLoadstring(code, chunkName)
		end
	end)

	local function makeReqHook(label)
		return function(callOrig)
			return function(opts)
				if not activeSession then
					return callOrig(opts)
				end
				return handleRequest(label, opts, callOrig)
			end
		end
	end

	tryHookFn(request, "request", makeReqHook("request"))
	tryHookFn(http_request, "http_request", makeReqHook("http_request"))
	if type(http) == "table" then
		tryHookFn(http.request, "http.request", makeReqHook("http.request"))
	end
	if type(syn) == "table" then
		tryHookFn(syn.request, "syn.request", makeReqHook("syn.request"))
	end
	if type(fluxus) == "table" then
		tryHookFn(fluxus.request, "fluxus.request", makeReqHook("fluxus.request"))
	end

	-- 3. Build sandbox overrides (handles setfenv chunks, task depth propagation, & fallback)
	activeOverrides = buildSafeOverrides(hasMetamethodHooks)

	-- 4. Fallback genv field overrides if hookfunction wasn't available for loadstring/request
	local function overrideGenvField(tbl, key, newVal)
		if type(tbl) == "table" and type(tbl[key]) == "function" and not hookedFunctions[tbl[key]] then
			local prev = tbl[key]
			tbl[key] = newVal
			addRestore(function()
				tbl[key] = prev
			end)
		end
	end

	overrideGenvField(genv, "loadstring", wrappedLoadstring)
	if activeOverrides.request then overrideGenvField(genv, "request", activeOverrides.request) end
	if activeOverrides.http_request then overrideGenvField(genv, "http_request", activeOverrides.http_request) end
	if type(http) == "table" and activeOverrides.http then
		overrideGenvField(http, "request", activeOverrides.http.request)
	end
end

--------------------------------------------------------------------------------
-- Report Formatting & Clipboard Output
--------------------------------------------------------------------------------

local function buildReport()
	local byDepth = {}
	local depths = {}
	local blockedCount = 0

	for _, entry in ipairs(urlEntryList) do
		if entry.blocked then
			blockedCount += 1
		end
		if not byDepth[entry.minDepth] then
			byDepth[entry.minDepth] = {}
			table.insert(depths, entry.minDepth)
		end
		table.insert(byDepth[entry.minDepth], entry)
	end
	table.sort(depths)

	local lines = {}
	table.insert(lines, string.rep("=", 72))
	table.insert(lines, "[SafeTrace] Execution & URL Chain Report")
	table.insert(lines, "Target   : " .. CONFIG.TARGET_URL)
	table.insert(lines, string.format("Elapsed  : %.3fs", os.clock() - startClock))
	table.insert(lines, string.format(
		"Summary  : %d unique URL(s) | %d HTTP request(s) | %d loadstring(s) | %d blocked",
		#urlEntryList, httpRequestCount, loadstringCount, blockedCount
	))
	table.insert(lines, string.rep("=", 72))

	if #depths == 0 then
		table.insert(lines, "\nNo URLs recorded.")
	else
		for _, d in ipairs(depths) do
			local group = byDepth[d]
			table.sort(group, function(a, b) return a.order < b.order end)
			table.insert(lines, string.format("\n[Depth %d] (%d URL%s)", d, #group, #group == 1 and "" or "s"))
			for idx, entry in ipairs(group) do
				local statusText = "ALLOWED"
				if entry.blocked then
					statusText = "BLOCKED (" .. (#entry.reasons > 0 and table.concat(entry.reasons, "; ") or "policy") .. ")"
				elseif #entry.methods == 1 and entry.methods[1] == "STATIC_SCAN" then
					statusText = "STATIC_ONLY (not executed)"
				elseif #entry.reasons > 0 then
					statusText = "ALLOWED (" .. table.concat(entry.reasons, "; ") .. ")"
				end

				table.insert(lines, string.format("  %d. %s", idx, entry.url))
				table.insert(lines, string.format("     Time    : %s | Hits: %d", entry.firstTime, entry.hits))
				table.insert(lines, string.format("     Methods : %s", table.concat(entry.methods, ", ")))
				table.insert(lines, string.format("     Status  : %s", statusText))
			end
		end
	end

	if #loadstringLogs > 0 then
		table.insert(lines, "\n[Loadstring Chain]")
		for _, item in ipairs(loadstringLogs) do
			table.insert(lines, string.format(
				"  #%d [Depth %d] %s (%d bytes, %d URLs) -> %s",
				item.step, item.depth, item.chunkName, item.bytes, #item.urls, item.status
			))
		end
	end

	table.insert(lines, string.rep("=", 72))
	return table.concat(lines, "\n")
end

local function trySetClipboard(text)
	local clipFn = setclipboard or toclipboard or (Clipboard and Clipboard.set)
	if type(clipFn) ~= "function" then
		return false
	end
	local ok = pcall(clipFn, text)
	return ok
end

--------------------------------------------------------------------------------
-- Runner
--------------------------------------------------------------------------------

local function runTrace()
	activeSession = true
	threadDepths[coroutine.running()] = 0

	local okHook, hookErr = pcall(installHooks)
	if not okHook then
		logLive("Warning during hook installation: " .. tostring(hookErr))
	end

	local okRun, runErr = pcall(function()
		logLive("Starting trace on " .. CONFIG.TARGET_URL .. " (Depth 0)")
		local loaderBody = handleHttpGet("InitialLoader", CONFIG.TARGET_URL)

		if type(loaderBody) ~= "string" or loaderBody == "" then
			logLive("No executable loader body returned for initial URL.")
			return
		end

		local loaderFn, compileErr = wrappedLoadstring(loaderBody, "@InitialLoader")
		if not loaderFn then
			logLive("Initial loader compile error: " .. tostring(compileErr))
			return
		end

		loaderFn()

		-- Wait briefly if the loader scheduled async task.spawn / task.delay calls
		local waitStart = os.clock()
		local waitFn = (type(task) == "table" and task.wait) or wait
		while pendingAsyncTasks > 0 and (os.clock() - waitStart) < CONFIG.ASYNC_WAIT_TIMEOUT do
			if type(waitFn) == "function" then
				waitFn(0.05)
			else
				break
			end
		end
	end)

	restoreAllHooks()

	if not okRun then
		logLive("Execution halted with error: " .. tostring(runErr))
	end

	local report = buildReport()
	print("\n" .. report)

	if CONFIG.COPY_TO_CLIPBOARD then
		if trySetClipboard(report) then
			print("[SafeTrace] Final report copied to clipboard.")
		else
			print("[SafeTrace] setclipboard unavailable; report printed to console only.")
		end
	end
end

runTrace()
