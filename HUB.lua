--[[
    ============================================================================
      TEAM AKI - HUB
      Quick Script Hub for github.com/team-aki-00/Store
      Executors : Delta, Arceus X, Fluxus, Krnl & Universal Luau Executors
      Flow      : tap a script -> download -> save temp .lua -> run it
                  -> delete the temp .lua -> hub kills itself
      Fetching  : NO raw.githubusercontent.com. Multi-source with automatic
                  fallback (github.com page -> jsDelivr -> GitHub API), a
                  session cache, and per-source rate-limit tracking.
    ============================================================================
]]

if not game:IsLoaded() then
    pcall(function()
        game.Loaded:Wait()
    end)
end

-- ============================================================================
-- [1] CLEANUP OF PREVIOUS INSTANCE & SERVICES
-- ============================================================================
local globalEnv = (type(getgenv) == "function" and getgenv()) or _G

if type(globalEnv.TEAM_AKI_HUB_UNLOAD) == "function" then
    pcall(globalEnv.TEAM_AKI_HUB_UNLOAD)
end
globalEnv.TEAM_AKI_HUB_UNLOAD = nil

local function getService(name)
    local svc = game:GetService(name)
    if type(cloneref) == "function" then
        local ok, cloned = pcall(cloneref, svc)
        if ok and cloned ~= nil then
            return cloned
        end
    end
    return svc
end

local Players = getService("Players")
local UserInputService = getService("UserInputService")
local TweenService = getService("TweenService")
local Workspace = getService("Workspace")
local HttpService = getService("HttpService")
local CoreGui = nil
pcall(function()
    CoreGui = getService("CoreGui")
end)

local LocalPlayer = Players.LocalPlayer
while not LocalPlayer do
    Players.PlayerAdded:Wait()
    LocalPlayer = Players.LocalPlayer
end

-- ============================================================================
-- [2] CONFIG & STATE
-- ============================================================================
local CONFIG = {
    Owner = "team-aki-00",
    Repo = "Store",
    Branch = "main",
    ExcludedFiles = { ["hub.lua"] = true }, -- lower-case compare; the hub never lists itself
    CacheTTL = 300, -- seconds the script list is reused on re-execution (no network call)
    RefreshCooldown = 4, -- seconds between manual refreshes
    SoftBlock = 60, -- seconds a source is skipped after it reports a rate limit with no reset time
    TempPrefix = "TEAMAKI_HUB_",
}

local GUI_TAG = "_akiHubTag"

local State = {
    Unloaded = false,
    Busy = false,
    PanelVisible = false,
    Items = {},
    Connections = {},
    Threads = {},
    Guis = {},
    LastFetchEnd = 0,
    Fetched = false,
    SourceBlocked = {}, -- source id -> epoch time it may be used again
    AnimRunning = false,
    SplashScale = nil,
}

local function addConnection(conn)
    table.insert(State.Connections, conn)
    return conn
end

local function spawnTracked(fn)
    local thread = task.spawn(fn)
    if not State.Unloaded then
        table.insert(State.Threads, thread)
    end
    return thread
end

local function new(class, props, parent)
    local inst = Instance.new(class)
    for k, v in pairs(props) do
        inst[k] = v
    end
    if parent then
        inst.Parent = parent
    end
    return inst
end

local function isActiveState(s)
    return s == Enum.UserInputState.Begin or s == Enum.UserInputState.Change
end

-- ============================================================================
-- [3] GUI MOUNTING HELPERS
-- ============================================================================
local function guiTargets()
    local list = {}
    if type(gethui) == "function" then
        local ok, hui = pcall(gethui)
        if ok and typeof(hui) == "Instance" then
            table.insert(list, hui)
        end
    end
    if CoreGui then
        local okCore = pcall(function()
            return CoreGui.Name
        end)
        if okCore then
            table.insert(list, CoreGui)
        end
    end
    local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if pg then
        table.insert(list, pg)
    end
    return list
end

for _, parent in ipairs(guiTargets()) do
    pcall(function()
        for _, child in ipairs(parent:GetChildren()) do
            if child:GetAttribute(GUI_TAG) == true then
                child:Destroy()
            end
        end
    end)
end

local function protectGui(gui)
    pcall(function()
        gui:SetAttribute(GUI_TAG, true)
    end)
    if type(syn) == "table" and type(syn.protect_gui) == "function" then
        pcall(syn.protect_gui, gui)
    elseif type(protect_gui) == "function" then
        pcall(protect_gui, gui)
    end
end

local function mountGui(gui)
    for _, parent in ipairs(guiTargets()) do
        local ok = pcall(function()
            gui.Parent = parent
        end)
        if ok and gui.Parent ~= nil then
            return true
        end
    end
    local pg = LocalPlayer:WaitForChild("PlayerGui", 5)
    if pg then
        gui.Parent = pg
        return true
    end
    return false
end

local function newScreenGui(name, displayOrder)
    local gui = new("ScreenGui", {
        Name = name,
        IgnoreGuiInset = true,
        ResetOnSpawn = false,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
        DisplayOrder = displayOrder,
    })
    protectGui(gui)
    mountGui(gui)
    table.insert(State.Guis, gui)
    return gui
end

-- ============================================================================
-- [4] TEMP FILE HELPERS (DOWNLOAD -> RUN -> DELETE)
-- ============================================================================
local function fsAvailable()
    return type(writefile) == "function" and type(readfile) == "function" and type(delfile) == "function"
end

local function deleteTempFile(path)
    if not path or type(delfile) ~= "function" then
        return
    end
    pcall(function()
        if type(isfile) ~= "function" or isfile(path) then
            delfile(path)
        end
    end)
end

-- Remove temp files left behind by a crashed/aborted run
local function sweepTempFiles()
    if type(listfiles) ~= "function" or type(delfile) ~= "function" then
        return
    end
    local ok, files = pcall(listfiles, "")
    if not ok or type(files) ~= "table" then
        return
    end
    for _, f in ipairs(files) do
        local name = string.match(tostring(f), "([^/\\]+)$")
        if name and string.sub(name, 1, #CONFIG.TempPrefix) == CONFIG.TempPrefix then
            pcall(delfile, f)
        end
    end
end

-- ============================================================================
-- [5] HTTP LAYER
-- ============================================================================
local function getRequestFn()
    if type(request) == "function" then
        return request
    end
    if type(http_request) == "function" then
        return http_request
    end
    if type(syn) == "table" and type(syn.request) == "function" then
        return syn.request
    end
    if type(http) == "table" and type(http.request) == "function" then
        return http.request
    end
    if type(fluxus) == "table" and type(fluxus.request) == "function" then
        return fluxus.request
    end
    return nil
end

local function getHeader(headers, name)
    if type(headers) ~= "table" then
        return nil
    end
    name = string.lower(name)
    for k, v in pairs(headers) do
        if type(k) == "string" and string.lower(k) == name then
            return v
        end
    end
    return nil
end

-- returns ok, body, status, headers, errText
local function httpFetch(url)
    local okGet, got = pcall(function()
        return game:HttpGet(url, true)
    end)
    if okGet and type(got) == "string" then
        return true, got, 200, nil, nil
    end
    local errText = tostring(got)

    local req = getRequestFn()
    if req then
        local okReq, res = pcall(req, {
            Url = url,
            Method = "GET",
            Headers = {
                ["User-Agent"] = "Mozilla/5.0 (TEAM-AKI-HUB)",
                ["Accept"] = "*/*",
            },
        })
        if okReq and type(res) == "table" then
            local status = tonumber(res.StatusCode or res.Status)
            local body = res.Body
            local success = res.Success
            if success == nil and status then
                success = status >= 200 and status < 300
            end
            if success and type(body) == "string" then
                return true, body, status, res.Headers, nil
            end
            return false, body, status, res.Headers, "HTTP " .. tostring(status)
        end
    end

    local okSvc, svcBody = pcall(function()
        return HttpService:GetAsync(url)
    end)
    if okSvc and type(svcBody) == "string" then
        return true, svcBody, 200, nil, nil
    end

    return false, nil, nil, nil, errText
end

local function fmtDuration(sec)
    sec = math.max(0, math.ceil(sec))
    if sec >= 60 then
        return string.format("%dm %02ds", sec // 60, sec % 60)
    end
    return tostring(sec) .. "s"
end

local function escapePattern(s)
    return (string.gsub(s, "[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"))
end

local function urlDecode(s)
    return (string.gsub(s, "%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end))
end

local function encodePath(path)
    return (string.gsub(path, "[^%w%-%._~/]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

-- Turns any failure into { Kind, Message, RetryAt }
local function describeFailure(status, errText, body, headers)
    local apiMessage = ""
    if type(body) == "string" and #body > 0 and #body < 4000 then
        local okJ, decoded = pcall(function()
            return HttpService:JSONDecode(body)
        end)
        if okJ and type(decoded) == "table" and type(decoded.message) == "string" then
            apiMessage = decoded.message
        end
    end

    local blob = string.lower(tostring(errText or "") .. " " .. apiMessage)
    local remaining = getHeader(headers, "x-ratelimit-remaining")
    local reset = tonumber(getHeader(headers, "x-ratelimit-reset"))
    local retryAfter = tonumber(getHeader(headers, "retry-after"))

    local limited = status == 429
        or (status == 403 and tostring(remaining) == "0")
        or string.find(blob, "rate limit", 1, true) ~= nil
        or string.find(blob, "too many requests", 1, true) ~= nil
        or string.find(blob, "429", 1, true) ~= nil
        or string.find(blob, "403", 1, true) ~= nil

    if limited then
        local retryAt = reset or (retryAfter and (os.time() + retryAfter)) or (os.time() + CONFIG.SoftBlock)
        return { Kind = "rate", RetryAt = retryAt, Message = "Rate limited" }
    end

    if status == 404 or string.find(blob, "404", 1, true) or string.find(blob, "not found", 1, true) then
        return { Kind = "notfound", Message = "Not found (404) — is the repository public?" }
    end

    if status == nil then
        if string.find(blob, "not enabled", 1, true) or string.find(blob, "not allowed", 1, true) then
            return { Kind = "error", Message = "HTTP requests are blocked in this executor" }
        end
        return { Kind = "offline", Message = "Can't reach GitHub — check your connection" }
    end

    return { Kind = "error", Message = "Request failed (HTTP " .. tostring(status) .. ")" }
end

local function looksInvalidSource(body)
    if type(body) ~= "string" or #body == 0 then
        return true
    end
    if string.match(body, "^%s*404: Not Found") or string.match(body, "^%s*Couldn't find") then
        return true
    end
    if string.match(body, "^%s*<!DOCTYPE") or string.match(body, "^%s*<html") then
        return true
    end
    return false
end

-- Walks a decoded JSON tree and returns the first value stored under `key` that passes `validate`
local function deepFind(node, key, validate, depth)
    if type(node) ~= "table" or depth > 9 then
        return nil
    end
    local direct = node[key]
    if direct ~= nil and (not validate or validate(direct)) then
        return direct
    end
    for _, child in pairs(node) do
        if type(child) == "table" then
            local found = deepFind(child, key, validate, depth + 1)
            if found ~= nil then
                return found
            end
        end
    end
    return nil
end

-- GitHub's own pages embed their data as JSON; read it instead of scraping fragile markup
local function findInEmbedded(html, key, validate)
    local marker = 'data-target="react-app.embeddedData">'
    local from = 1
    while true do
        local s, e = string.find(html, marker, from, true)
        if not s then
            return nil
        end
        local close = string.find(html, "</script>", e + 1, true)
        if not close then
            return nil
        end
        local chunk = string.sub(html, e + 1, close - 1)
        local okJ, data = pcall(function()
            return HttpService:JSONDecode(chunk)
        end)
        if okJ and type(data) == "table" then
            local found = deepFind(data, key, validate, 0)
            if found ~= nil then
                return found, data
            end
        end
        from = close + 9
    end
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function b64decode(data)
    data = string.gsub(data, "[^" .. B64 .. "=]", "")
    local bits = string.gsub(data, ".", function(x)
        if x == "=" then
            return ""
        end
        local f = string.find(B64, x, 1, true) - 1
        local r = ""
        for i = 6, 1, -1 do
            r = r .. ((f % 2 ^ i - f % 2 ^ (i - 1) > 0) and "1" or "0")
        end
        return r
    end)
    local out = string.gsub(bits, "%d%d%d?%d?%d?%d?%d?%d?", function(x)
        if #x ~= 8 then
            return ""
        end
        local c = 0
        for i = 1, 8 do
            if string.sub(x, i, i) == "1" then
                c = c + 2 ^ (8 - i)
            end
        end
        return string.char(c)
    end)
    return out
end

-- ----------------------------------------------------------------------------
-- Source registry. Each source has an id used for rate-limit tracking.
--   github-web : https://github.com/<owner>/<repo>            (the page itself)
--   jsdelivr   : data.jsdelivr.com / cdn.jsdelivr.net         (CDN, separate quota)
--   github-api : https://api.github.com                       (60 req/hr, last resort)
-- ----------------------------------------------------------------------------
local SOURCES = {
    { Id = "github-web", Label = "github.com" },
    { Id = "jsdelivr", Label = "jsDelivr" },
    { Id = "github-api", Label = "GitHub API" },
}

local function sourceBlockedFor(id)
    local untilT = State.SourceBlocked[id]
    if untilT and untilT > os.time() then
        return untilT - os.time()
    end
    return nil
end

local function noteFailure(id, failure)
    if failure and failure.Kind == "rate" and failure.RetryAt then
        State.SourceBlocked[id] = failure.RetryAt
    end
end

local function addItem(items, seen, name, path, size, branch)
    if type(name) ~= "string" or type(path) ~= "string" then
        return
    end
    local lowerName = string.lower(name)
    if string.sub(lowerName, -4) ~= ".lua" or CONFIG.ExcludedFiles[lowerName] or seen[lowerName] then
        return
    end
    seen[lowerName] = true
    table.insert(items, {
        Name = string.sub(name, 1, #name - 4),
        File = name,
        Path = path,
        Size = tonumber(size),
        Branch = branch or CONFIG.Branch,
    })
end

local function sortItems(items)
    table.sort(items, function(a, b)
        return string.lower(a.Name) < string.lower(b.Name)
    end)
    return items
end

-- ---------------------------- LIST: github.com ------------------------------
local function listFromGithubWeb()
    local url = "https://github.com/" .. CONFIG.Owner .. "/" .. CONFIG.Repo
    local ok, body, status, headers, err = httpFetch(url)
    if not ok then
        return nil, describeFailure(status, err, body, headers)
    end

    local items, seen = {}, {}
    local branch = CONFIG.Branch

    local refInfo = findInEmbedded(body, "refInfo", function(v)
        return type(v) == "table" and type(v.name) == "string"
    end)
    if refInfo then
        branch = refInfo.name
    end

    local tree = findInEmbedded(body, "tree", function(v)
        return type(v) == "table" and type(v.items) == "table"
    end)
    if tree then
        for _, it in ipairs(tree.items) do
            if type(it) == "table" and it.contentType == "file" then
                addItem(items, seen, it.name, it.path or it.name, nil, branch)
            end
        end
    end

    if #items == 0 then
        -- Fallback: read the file links straight out of the page markup
        local pattern = 'href="/' .. escapePattern(CONFIG.Owner) .. "/" .. escapePattern(CONFIG.Repo) .. '/blob/([^/"]+)/([^"?#/]+)"'
        for linkBranch, file in string.gmatch(body, pattern) do
            local decoded = urlDecode(file)
            addItem(items, seen, decoded, decoded, nil, linkBranch)
        end
    end

    return sortItems(items), nil
end

-- ----------------------------- LIST: jsDelivr -------------------------------
local function listFromJsDelivr()
    local url = "https://data.jsdelivr.com/v1/package/gh/" .. CONFIG.Owner .. "/" .. CONFIG.Repo .. "@" .. CONFIG.Branch .. "/flat"
    local ok, body, status, headers, err = httpFetch(url)
    if not ok then
        return nil, describeFailure(status, err, body, headers)
    end
    local okJ, data = pcall(function()
        return HttpService:JSONDecode(body)
    end)
    if not okJ or type(data) ~= "table" or type(data.files) ~= "table" then
        return nil, { Kind = "error", Message = "jsDelivr returned an unreadable list" }
    end
    local items, seen = {}, {}
    for _, f in ipairs(data.files) do
        if type(f) == "table" and type(f.name) == "string" then
            local path = string.gsub(f.name, "^/", "")
            if not string.find(path, "/", 1, true) then
                addItem(items, seen, path, path, f.size, CONFIG.Branch)
            end
        end
    end
    return sortItems(items), nil
end

-- ----------------------------- LIST: GitHub API -----------------------------
local function listFromApi()
    local url = "https://api.github.com/repos/" .. CONFIG.Owner .. "/" .. CONFIG.Repo .. "/contents/"
    local ok, body, status, headers, err = httpFetch(url)
    if not ok then
        return nil, describeFailure(status, err, body, headers)
    end
    local okJ, data = pcall(function()
        return HttpService:JSONDecode(body)
    end)
    if not okJ or type(data) ~= "table" then
        return nil, { Kind = "error", Message = "GitHub returned an unreadable response" }
    end
    if data[1] == nil and type(data.message) == "string" then
        return nil, describeFailure(nil, nil, body, nil)
    end
    local items, seen = {}, {}
    for _, entry in ipairs(data) do
        if type(entry) == "table" and entry.type == "file" then
            addItem(items, seen, entry.name, entry.path or entry.name, entry.size, CONFIG.Branch)
        end
    end
    return sortItems(items), nil
end

local LIST_FUNCS = {
    ["github-web"] = listFromGithubWeb,
    ["jsdelivr"] = listFromJsDelivr,
    ["github-api"] = listFromApi,
}

-- Tries every source in order; first one that yields scripts wins.
local function fetchListing(onSource)
    local lastFailure = nil
    local sawValidEmpty = false
    local skipped = 0
    local soonest = nil

    for _, src in ipairs(SOURCES) do
        local wait = sourceBlockedFor(src.Id)
        if wait then
            skipped = skipped + 1
            if not soonest or wait < soonest then
                soonest = wait
            end
        else
            if onSource then
                onSource(src)
            end
            local items, failure = LIST_FUNCS[src.Id]()
            if State.Unloaded then
                return nil, nil
            end
            if items then
                if #items > 0 then
                    return items, src.Label
                end
                sawValidEmpty = true
            else
                lastFailure = failure
                noteFailure(src.Id, failure)
            end
        end
    end

    if sawValidEmpty then
        return {}, "none"
    end
    if skipped == #SOURCES then
        return nil, {
            Kind = "rate",
            Message = "All sources are rate limited — retry in " .. fmtDuration(soonest or CONFIG.SoftBlock),
        }
    end
    if lastFailure and lastFailure.Kind == "rate" then
        return nil, {
            Kind = "rate",
            Message = "Sources rate limited — retry in " .. fmtDuration(math.max(0, (lastFailure.RetryAt or os.time()) - os.time())),
        }
    end
    return nil, lastFailure or { Kind = "error", Message = "Couldn't load the script list" }
end

-- ---------------------------- DOWNLOAD (no raw) -----------------------------
local function downloadFromGithubWeb(item)
    local url = "https://github.com/" .. CONFIG.Owner .. "/" .. CONFIG.Repo .. "/blob/" .. item.Branch .. "/" .. encodePath(item.Path)
    local ok, body, status, headers, err = httpFetch(url)
    if not ok then
        return nil, describeFailure(status, err, body, headers)
    end
    local lines = findInEmbedded(body, "rawLines", function(v)
        return type(v) == "table" and #v > 0
    end)
    if not lines then
        return nil, { Kind = "error", Message = "github.com page had no readable source" }
    end
    local parts = {}
    for i, line in ipairs(lines) do
        parts[i] = tostring(line)
    end
    return table.concat(parts, "\n"), nil
end

local function downloadFromJsDelivr(item)
    local url = "https://cdn.jsdelivr.net/gh/" .. CONFIG.Owner .. "/" .. CONFIG.Repo .. "@" .. item.Branch .. "/" .. encodePath(item.Path)
    local ok, body, status, headers, err = httpFetch(url)
    if not ok then
        return nil, describeFailure(status, err, body, headers)
    end
    return body, nil
end

local function downloadFromApi(item)
    local url = "https://api.github.com/repos/" .. CONFIG.Owner .. "/" .. CONFIG.Repo .. "/contents/" .. encodePath(item.Path) .. "?ref=" .. item.Branch
    local ok, body, status, headers, err = httpFetch(url)
    if not ok then
        return nil, describeFailure(status, err, body, headers)
    end
    local okJ, data = pcall(function()
        return HttpService:JSONDecode(body)
    end)
    if not okJ or type(data) ~= "table" or type(data.content) ~= "string" then
        return nil, { Kind = "error", Message = "GitHub API returned no file content" }
    end
    local okD, decoded = pcall(b64decode, data.content)
    if not okD then
        return nil, { Kind = "error", Message = "Couldn't decode file content" }
    end
    return decoded, nil
end

local DOWNLOAD_FUNCS = {
    ["github-web"] = downloadFromGithubWeb,
    ["jsdelivr"] = downloadFromJsDelivr,
    ["github-api"] = downloadFromApi,
}

local function downloadSource(item)
    local lastFailure = { Kind = "error", Message = "Download failed" }
    local skipped = 0
    for _, src in ipairs(SOURCES) do
        if sourceBlockedFor(src.Id) then
            skipped = skipped + 1
        else
            local body, failure = DOWNLOAD_FUNCS[src.Id](item)
            if body and not looksInvalidSource(body) then
                return body, src.Label
            end
            if body then
                failure = { Kind = "error", Message = "Got a web page instead of Lua code" }
            end
            lastFailure = failure or lastFailure
            noteFailure(src.Id, failure)
        end
    end
    if skipped == #SOURCES then
        lastFailure = { Kind = "rate", Message = "All sources are rate limited — try again shortly" }
    end
    return nil, lastFailure
end

-- ============================================================================
-- [6] LIQUID-GLASS THEME (COPIED FROM aki.lua)
-- ============================================================================
local Palette = {
    GlassBase = Color3.fromRGB(12, 16, 26),
    CardElevated = Color3.fromRGB(22, 30, 48),
    SurfaceSoft = Color3.fromRGB(38, 50, 78),
    GlassEdge = Color3.fromRGB(165, 212, 255),
    GlassSpecular = Color3.fromRGB(235, 246, 255),
    PrimaryAccent = Color3.fromRGB(88, 164, 255),
    ActiveGlow = Color3.fromRGB(56, 232, 198),
    TextHeader = Color3.fromRGB(246, 249, 255),
    TextSilver = Color3.fromRGB(184, 196, 222),
    ToggleOff = Color3.fromRGB(52, 66, 94),
    Danger = Color3.fromRGB(244, 63, 94),
    Amber = Color3.fromRGB(251, 146, 60),
}

local function tween(obj, duration, props)
    local info = TweenInfo.new(duration, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
    local tw = TweenService:Create(obj, info, props)
    tw:Play()
    return tw
end

local function corner(target, radius)
    return new("UICorner", {
        CornerRadius = (radius == -1) and UDim.new(1, 0) or UDim.new(0, radius),
    }, target)
end

local function applyGlassStroke(target, thickness, transparency, color)
    local stroke = new("UIStroke", {
        Thickness = thickness or 1.15,
        Transparency = transparency or 0.58,
        Color = color or Palette.GlassEdge,
        ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
    }, target)

    new("UIGradient", {
        Rotation = 42,
        Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 0.0),
            NumberSequenceKeypoint.new(0.42, 0.42),
            NumberSequenceKeypoint.new(1, 0.80),
        }),
    }, stroke)

    return stroke
end

local function applyFrostedSurface(target, cornerRadius, bgColor, bgTransparency, strokeTransparency, addInnerSheen)
    target.BackgroundColor3 = bgColor or Palette.CardElevated
    target.BackgroundTransparency = bgTransparency or 0.58
    target.BorderSizePixel = 0

    corner(target, cornerRadius or 14)
    local stroke = applyGlassStroke(target, 1.1, strokeTransparency or 0.62, Palette.GlassEdge)

    if addInnerSheen ~= false then
        new("UIGradient", {
            Rotation = 135,
            Color = ColorSequence.new({
                ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 255, 255)),
                ColorSequenceKeypoint.new(0.55, Color3.fromRGB(214, 228, 255)),
                ColorSequenceKeypoint.new(1, Color3.fromRGB(186, 212, 250)),
            }),
            Transparency = NumberSequence.new({
                NumberSequenceKeypoint.new(0, 0.0),
                NumberSequenceKeypoint.new(0.5, 0.18),
                NumberSequenceKeypoint.new(1, 0.06),
            }),
        }, target)
    end

    return stroke
end

local function newLabel(parent, props)
    local defaults = {
        BackgroundTransparency = 1,
        Font = Enum.Font.Gotham,
        TextSize = 11,
        TextColor3 = Palette.TextSilver,
        TextXAlignment = Enum.TextXAlignment.Left,
        ZIndex = 5,
    }
    for k, v in pairs(props) do
        defaults[k] = v
    end
    return new("TextLabel", defaults, parent)
end

-- ============================================================================
-- [7] ADAPTIVE LIQUID-GLASS UI SHELL (IDENTICAL GEOMETRY TO aki.lua)
-- ============================================================================
local MainGui = newScreenGui("AKIHUB_" .. string.sub(string.gsub(HttpService:GenerateGUID(false), "-", ""), 1, 10), 1000)
local RootScale = new("UIScale", {}, MainGui)

local BASE_CARD_W = 508
local BASE_CARD_H = 458

local CardShadow = new("Frame", {
    Name = "CardShadow",
    AnchorPoint = Vector2.new(0.5, 0.5),
    Position = UDim2.new(0.5, 0, 0.5, 10),
    Size = UDim2.fromOffset(BASE_CARD_W + 26, BASE_CARD_H + 26),
    BackgroundColor3 = Color3.fromRGB(3, 6, 14),
    BackgroundTransparency = 0.68,
    BorderSizePixel = 0,
    Active = false,
    Visible = false,
    ZIndex = 1,
}, MainGui)

local MainCard = new("Frame", {
    Name = "MainCard",
    AnchorPoint = Vector2.new(0.5, 0.5),
    Position = UDim2.fromScale(0.5, 0.5),
    Size = UDim2.fromOffset(BASE_CARD_W, BASE_CARD_H),
    BackgroundColor3 = Palette.GlassBase,
    BackgroundTransparency = 0.38,
    BorderSizePixel = 0,
    ClipsDescendants = true,
    Active = true,
    Visible = false,
    ZIndex = 2,
}, MainGui)

do
    new("UIAspectRatioConstraint", {
        AspectRatio = BASE_CARD_W / BASE_CARD_H,
        AspectType = Enum.AspectType.ScaleWithParentSize,
        DominantAxis = Enum.DominantAxis.Width,
    }, MainCard)
    new("UIAspectRatioConstraint", {
        AspectRatio = (BASE_CARD_W + 26) / (BASE_CARD_H + 26),
        AspectType = Enum.AspectType.ScaleWithParentSize,
        DominantAxis = Enum.DominantAxis.Width,
    }, CardShadow)

    corner(CardShadow, 30)
    corner(MainCard, 24)
    applyGlassStroke(MainCard, 1.4, 0.46, Palette.GlassEdge)

    new("UIGradient", {
        Color = ColorSequence.new({
            ColorSequenceKeypoint.new(0, Color3.fromRGB(30, 44, 72)),
            ColorSequenceKeypoint.new(0.5, Color3.fromRGB(13, 18, 30)),
            ColorSequenceKeypoint.new(1, Color3.fromRGB(20, 32, 54)),
        }),
        Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 0.04),
            NumberSequenceKeypoint.new(0.52, 0.18),
            NumberSequenceKeypoint.new(1, 0.08),
        }),
        Rotation = 135,
    }, MainCard)

    local innerRim = new("Frame", {
        Name = "InnerGlassRim",
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(0.5, 0.5),
        Size = UDim2.new(1, -2, 1, -2),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ZIndex = 2,
    }, MainCard)
    corner(innerRim, 23)
    applyGlassStroke(innerRim, 1, 0.76, Palette.GlassSpecular)

    local frosted = new("Frame", {
        Name = "FrostedOverlay",
        AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, -56),
        Size = UDim2.new(0.90, 0, 0, 114),
        BackgroundColor3 = Color3.fromRGB(185, 224, 255),
        BackgroundTransparency = 0.88,
        BorderSizePixel = 0,
        ZIndex = 2,
    }, MainCard)
    corner(frosted, -1)

    local bottomSheen = new("Frame", {
        Name = "BottomSheen",
        AnchorPoint = Vector2.new(0.5, 1),
        Position = UDim2.new(0.5, 0, 1, 48),
        Size = UDim2.new(0.78, 0, 0, 92),
        BackgroundColor3 = Palette.ActiveGlow,
        BackgroundTransparency = 0.91,
        BorderSizePixel = 0,
        ZIndex = 2,
    }, MainCard)
    corner(bottomSheen, -1)
end

local function clampPanelToViewport()
    local cam = Workspace.CurrentCamera
    if not cam then
        return
    end
    local scale = math.max(RootScale.Scale, 0.5)
    local vp = cam.ViewportSize / scale
    local maxX = math.max((vp.X * 0.5) - (BASE_CARD_W * 0.5) + 40, 20)
    local maxY = math.max((vp.Y * 0.5) - (BASE_CARD_H * 0.5) + 40, 20)
    local pos = MainCard.Position
    local cx = math.clamp(pos.X.Offset, -maxX, maxX)
    local cy = math.clamp(pos.Y.Offset, -maxY, maxY)
    MainCard.Position = UDim2.new(0.5, cx, 0.5, cy)
    CardShadow.Position = UDim2.new(0.5, cx, 0.5, cy + 10)
end

local function updateResponsiveLayout()
    local cam = Workspace.CurrentCamera
    if not cam then
        return
    end
    local vp = cam.ViewportSize
    local scale = math.clamp(math.min((vp.X * 0.92) / BASE_CARD_W, (vp.Y * 0.86) / BASE_CARD_H), 0.56, 1.15)
    RootScale.Scale = scale
    if State.SplashScale then
        State.SplashScale.Scale = scale
    end
    clampPanelToViewport()
end

do
    local viewportConn = nil
    local function bindCameraViewport()
        if viewportConn then
            pcall(function()
                viewportConn:Disconnect()
            end)
            viewportConn = nil
        end
        local cam = Workspace.CurrentCamera
        if cam then
            viewportConn = addConnection(cam:GetPropertyChangedSignal("ViewportSize"):Connect(updateResponsiveLayout))
        end
        updateResponsiveLayout()
    end
    bindCameraViewport()
    addConnection(Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindCameraViewport))
end

-- ============================================================================
-- [8] TOUCH HELPERS (DRAG + SCROLL-SAFE TAP, SAME BEHAVIOUR AS aki.lua)
-- ============================================================================
local function bindDrag(handle, opts)
    local activeInput = nil
    local dragStart = nil
    local startState = nil
    local moved = 0
    local threshold = opts.threshold or 0

    local function reset()
        activeInput = nil
        dragStart = nil
        startState = nil
    end

    handle.InputBegan:Connect(function(input)
        if activeInput or not handle.Visible then
            return
        end
        if input.UserInputState ~= Enum.UserInputState.Begin then
            return
        end
        if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
            return
        end
        activeInput = input
        dragStart = Vector2.new(input.Position.X, input.Position.Y)
        startState = opts.onBegin()
        moved = 0
    end)

    addConnection(UserInputService.InputChanged:Connect(function(input)
        if not activeInput or not dragStart then
            return
        end
        if not isActiveState(activeInput.UserInputState) then
            reset()
            return
        end
        local valid = (input == activeInput)
            or (activeInput.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement)
        if not valid then
            return
        end
        local scale = math.max(RootScale.Scale, 0.5)
        local delta = (Vector2.new(input.Position.X, input.Position.Y) - dragStart) / scale
        if delta.Magnitude > moved then
            moved = delta.Magnitude
        end
        if moved > threshold then
            opts.onMove(startState, delta)
        end
    end))

    local function finish(input)
        if not activeInput then
            return
        end
        if input == activeInput or not isActiveState(activeInput.UserInputState) then
            local wasTap = (input == activeInput) and (moved <= 7)
            reset()
            if wasTap and opts.onTap then
                opts.onTap()
            end
        end
    end
    addConnection(UserInputService.InputEnded:Connect(finish))
    addConnection(UserInputService.TouchEnded:Connect(finish))
end

local function bindSafeTap(btn, scrollParent, callback)
    local isScrolling = scrollParent ~= nil and scrollParent:IsA("ScrollingFrame")
    local trackedInput = nil
    local startPos = nil
    local startCanvasY = 0
    local maxMove = 0
    local hadValidPress = false

    btn.InputBegan:Connect(function(input)
        if input.UserInputState ~= Enum.UserInputState.Begin then
            return
        end
        if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
            hadValidPress = true
            trackedInput = input
            startPos = Vector2.new(input.Position.X, input.Position.Y)
            startCanvasY = isScrolling and scrollParent.CanvasPosition.Y or 0
            maxMove = 0
        end
    end)

    addConnection(UserInputService.InputChanged:Connect(function(input)
        if not trackedInput or not startPos then
            return
        end
        if not isActiveState(trackedInput.UserInputState) then
            trackedInput = nil
            return
        end
        if input == trackedInput or (trackedInput.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement) then
            local dist = (Vector2.new(input.Position.X, input.Position.Y) - startPos).Magnitude
            if dist > maxMove then
                maxMove = dist
            end
        end
    end))

    local function finishTrackedTap(input)
        if input == trackedInput then
            if startPos then
                local dist = (Vector2.new(input.Position.X, input.Position.Y) - startPos).Magnitude
                if dist > maxMove then
                    maxMove = dist
                end
            end
            trackedInput = nil
        end
    end
    addConnection(UserInputService.InputEnded:Connect(finishTrackedTap))
    addConnection(UserInputService.TouchEnded:Connect(finishTrackedTap))

    btn.Activated:Connect(function()
        local canvasDelta = isScrolling and math.abs(scrollParent.CanvasPosition.Y - startCanvasY) or 0
        local wasCleanTap = hadValidPress and (maxMove <= 10) and (canvasDelta <= 4)
        hadValidPress = false
        trackedInput = nil
        startPos = nil
        maxMove = 0
        if wasCleanTap then
            callback()
        end
    end)
end

-- ============================================================================
-- [9] HEADER (BRAND + REFRESH / MINIMIZE / CLOSE), STATUS STRIP, SCRIPT LIST
-- ============================================================================
local UI = {}
local StatusUI = {}

do
    local headerBar = new("Frame", {
        Name = "HeaderBar",
        AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, 10),
        Size = UDim2.new(1, -24, 0, 52),
        Active = true,
        ZIndex = 3,
    }, MainCard)
    applyFrostedSurface(headerBar, 16, Palette.CardElevated, 0.52, 0.56)

    local divider = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 1),
        Size = UDim2.new(1, -28, 0, 1),
        Position = UDim2.new(0.5, 0, 1, -1),
        BackgroundColor3 = Palette.GlassSpecular,
        BackgroundTransparency = 0.82,
        BorderSizePixel = 0,
    }, headerBar)
    corner(divider, -1)

    local brandBadge = new("Frame", {
        AnchorPoint = Vector2.new(0, 0.5),
        Position = UDim2.new(0, 12, 0.5, 0),
        Size = UDim2.fromOffset(94, 30),
        BackgroundColor3 = Palette.PrimaryAccent,
        BackgroundTransparency = 0.68,
        BorderSizePixel = 0,
        ZIndex = 4,
    }, headerBar)
    corner(brandBadge, 10)
    new("UIStroke", { Thickness = 1.1, Transparency = 0.34, Color = Palette.ActiveGlow }, brandBadge)

    newLabel(brandBadge, {
        Name = "BrandTitle",
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(0.5, 0.5),
        Size = UDim2.fromScale(1, 1),
        Font = Enum.Font.GothamBold,
        Text = "TEAM AKI",
        TextSize = 14,
        TextColor3 = Palette.TextHeader,
        TextXAlignment = Enum.TextXAlignment.Center,
    })

    newLabel(headerBar, {
        Name = "BrandSubtitle",
        AnchorPoint = Vector2.new(0, 0.5),
        Position = UDim2.new(0, 114, 0.5, 0),
        Size = UDim2.new(1, -270, 0, 18),
        Font = Enum.Font.GothamMedium,
        Text = "Script Hub",
        TextSize = 11.5,
        TextTruncate = Enum.TextTruncate.AtEnd,
        ZIndex = 4,
    })

    local actions = new("Frame", {
        BackgroundTransparency = 1,
        AnchorPoint = Vector2.new(1, 0.5),
        Position = UDim2.new(1, -10, 0.5, 0),
        Size = UDim2.fromOffset(142, 32),
        ZIndex = 4,
    }, headerBar)
    new("UIListLayout", {
        FillDirection = Enum.FillDirection.Horizontal,
        HorizontalAlignment = Enum.HorizontalAlignment.Right,
        VerticalAlignment = Enum.VerticalAlignment.Center,
        SortOrder = Enum.SortOrder.LayoutOrder,
        Padding = UDim.new(0, 8),
    }, actions)

    local function createHeaderButton(symbol, bg, trans, order, width, textSize)
        local btn = new("TextButton", {
            LayoutOrder = order,
            Size = UDim2.fromOffset(width, 32),
            BackgroundColor3 = bg,
            BackgroundTransparency = trans,
            Font = Enum.Font.GothamBold,
            Text = symbol,
            TextSize = textSize,
            TextColor3 = Palette.TextHeader,
            AutoButtonColor = false,
            BorderSizePixel = 0,
            ZIndex = 5,
        }, actions)
        corner(btn, 10)
        applyGlassStroke(btn, 1, 0.56, Palette.GlassEdge)
        return btn
    end

    UI.RefreshBtn = createHeaderButton("Refresh", Palette.PrimaryAccent, 0.38, 1, 62, 10.5)
    UI.MinimizeBtn = createHeaderButton("-", Palette.SurfaceSoft, 0.42, 2, 32, 15)
    UI.CloseBtn = createHeaderButton("×", Palette.Danger, 0.34, 3, 32, 15)

    bindDrag(headerBar, {
        threshold = 0,
        onBegin = function()
            return MainCard.Position
        end,
        onMove = function(startPos, delta)
            local nextPos = UDim2.new(
                startPos.X.Scale,
                startPos.X.Offset + delta.X,
                startPos.Y.Scale,
                startPos.Y.Offset + delta.Y
            )
            MainCard.Position = nextPos
            CardShadow.Position = UDim2.new(nextPos.X.Scale, nextPos.X.Offset, nextPos.Y.Scale, nextPos.Y.Offset + 10)
            clampPanelToViewport()
        end,
    })
end

-- Status strip (same frosted bar as aki.lua's tab bar)
do
    local strip = new("Frame", {
        Name = "StatusStrip",
        AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, 70),
        Size = UDim2.new(1, -24, 0, 40),
        ZIndex = 3,
    }, MainCard)
    applyFrostedSurface(strip, 14, Palette.CardElevated, 0.56, 0.58)

    StatusUI.Dot = new("Frame", {
        AnchorPoint = Vector2.new(0, 0.5),
        Position = UDim2.new(0, 14, 0.5, -2),
        Size = UDim2.fromOffset(8, 8),
        BackgroundColor3 = Palette.PrimaryAccent,
        BorderSizePixel = 0,
        ZIndex = 5,
    }, strip)
    corner(StatusUI.Dot, -1)

    StatusUI.Text = newLabel(strip, {
        AnchorPoint = Vector2.new(0, 0.5),
        Position = UDim2.new(0, 30, 0.5, -2),
        Size = UDim2.new(1, -110, 0, 16),
        Font = Enum.Font.GothamMedium,
        Text = "Starting...",
        TextSize = 11,
        TextTruncate = Enum.TextTruncate.AtEnd,
    })

    StatusUI.Count = newLabel(strip, {
        AnchorPoint = Vector2.new(1, 0.5),
        Position = UDim2.new(1, -14, 0.5, -2),
        Size = UDim2.fromOffset(70, 16),
        Font = Enum.Font.Code,
        Text = "",
        TextSize = 11.5,
        TextColor3 = Palette.TextHeader,
        TextXAlignment = Enum.TextXAlignment.Right,
    })

    StatusUI.Track = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 1),
        Position = UDim2.new(0.5, 0, 1, -5),
        Size = UDim2.new(1, -28, 0, 3),
        BackgroundColor3 = Palette.ToggleOff,
        BackgroundTransparency = 0.40,
        BorderSizePixel = 0,
        ClipsDescendants = true,
        Visible = false,
        ZIndex = 5,
    }, strip)
    corner(StatusUI.Track, -1)

    StatusUI.Fill = new("Frame", {
        Position = UDim2.fromScale(-0.35, 0),
        Size = UDim2.fromScale(0.35, 1),
        BackgroundColor3 = Palette.ActiveGlow,
        BorderSizePixel = 0,
        ZIndex = 6,
    }, StatusUI.Track)
    corner(StatusUI.Fill, -1)
    new("UIGradient", {
        Color = ColorSequence.new({
            ColorSequenceKeypoint.new(0, Palette.PrimaryAccent),
            ColorSequenceKeypoint.new(1, Palette.ActiveGlow),
        }),
    }, StatusUI.Fill)
end

local function startBusyAnimation()
    if State.AnimRunning then
        return
    end
    State.AnimRunning = true
    spawnTracked(function()
        while State.Busy and not State.Unloaded do
            StatusUI.Fill.Position = UDim2.fromScale(-0.35, 0)
            local tw = TweenService:Create(
                StatusUI.Fill,
                TweenInfo.new(0.85, Enum.EasingStyle.Linear, Enum.EasingDirection.Out),
                { Position = UDim2.fromScale(1, 0) }
            )
            tw:Play()
            tw.Completed:Wait()
        end
        State.AnimRunning = false
    end)
end

local function setBusy(on)
    State.Busy = on
    if State.Unloaded then
        return
    end
    StatusUI.Track.Visible = on
    UI.RefreshBtn.Text = on and "..." or "Refresh"
    tween(UI.RefreshBtn, 0.15, {
        BackgroundTransparency = on and 0.72 or 0.38,
        TextColor3 = on and Palette.TextSilver or Palette.TextHeader,
    })
    if on then
        startBusyAnimation()
    end
end

local function setStatus(text, kind)
    if State.Unloaded then
        return
    end
    local dotColor = Palette.PrimaryAccent
    local textColor = Palette.TextSilver
    if kind == "ok" then
        dotColor = Palette.ActiveGlow
    elseif kind == "warn" then
        dotColor = Palette.Amber
        textColor = Palette.Amber
    elseif kind == "error" then
        dotColor = Palette.Danger
        textColor = Palette.Danger
    end
    StatusUI.Text.Text = text
    tween(StatusUI.Text, 0.15, { TextColor3 = textColor })
    tween(StatusUI.Dot, 0.15, { BackgroundColor3 = dotColor })
end

-- Content area (same geometry as aki.lua's tab pages)
local ContentHolder = new("Frame", {
    Name = "ContentHolder",
    AnchorPoint = Vector2.new(0.5, 0),
    Position = UDim2.new(0.5, 0, 0, 116),
    Size = UDim2.new(1, -24, 1, -126),
    BackgroundTransparency = 1,
    ZIndex = 3,
}, MainCard)

local ScriptPage = new("ScrollingFrame", {
    Name = "ScriptPage",
    AnchorPoint = Vector2.new(0.5, 0.5),
    Position = UDim2.fromScale(0.5, 0.5),
    Size = UDim2.fromScale(1, 1),
    BackgroundTransparency = 1,
    BorderSizePixel = 0,
    ScrollBarThickness = 5,
    ScrollBarImageColor3 = Palette.PrimaryAccent,
    ScrollBarImageTransparency = 0.35,
    ElasticBehavior = Enum.ElasticBehavior.WhenScrollable,
    CanvasSize = UDim2.fromOffset(0, 0),
    AutomaticCanvasSize = Enum.AutomaticSize.Y,
    ZIndex = 3,
}, ContentHolder)

new("UIListLayout", {
    SortOrder = Enum.SortOrder.LayoutOrder,
    HorizontalAlignment = Enum.HorizontalAlignment.Center,
    Padding = UDim.new(0, 8),
}, ScriptPage)
new("UIPadding", {
    PaddingTop = UDim.new(0, 3),
    PaddingBottom = UDim.new(0, 12),
    PaddingLeft = UDim.new(0, 2),
    PaddingRight = UDim.new(0, 8),
}, ScriptPage)

-- Section header (copied from aki.lua's addSectionHeader)
do
    local holder = new("Frame", {
        Name = "SectionHeader",
        LayoutOrder = 0,
        Size = UDim2.new(1, 0, 0, 24),
        BackgroundTransparency = 1,
        ZIndex = 4,
    }, ScriptPage)

    local pip = new("Frame", {
        AnchorPoint = Vector2.new(0, 0.5),
        Position = UDim2.new(0, 2, 0.5, 0),
        Size = UDim2.fromOffset(3, 12),
        BackgroundColor3 = Palette.ActiveGlow,
        BorderSizePixel = 0,
        ZIndex = 5,
    }, holder)
    corner(pip, -1)

    newLabel(holder, {
        AnchorPoint = Vector2.new(0, 0.5),
        Position = UDim2.new(0, 10, 0.5, 0),
        Size = UDim2.new(1, -12, 1, 0),
        Font = Enum.Font.GothamBold,
        Text = "SCRIPTS — TAP TO RUN",
        TextSize = 10.5,
        TextColor3 = Palette.GlassEdge,
    })

    local rule = new("Frame", {
        AnchorPoint = Vector2.new(0, 1),
        Position = UDim2.new(0, 2, 1, 0),
        Size = UDim2.new(1, -4, 0, 1),
        BackgroundColor3 = Palette.GlassEdge,
        BackgroundTransparency = 0.80,
        BorderSizePixel = 0,
        ZIndex = 4,
    }, holder)
    corner(rule, -1)
end

local EmptyLabel = newLabel(ContentHolder, {
    AnchorPoint = Vector2.new(0.5, 0.5),
    Position = UDim2.new(0.5, 0, 0.55, 0),
    Size = UDim2.new(1, -40, 0, 60),
    Font = Enum.Font.GothamMedium,
    Text = "Loading...",
    TextSize = 12,
    TextWrapped = true,
    TextXAlignment = Enum.TextXAlignment.Center,
})

local function updateEmptyState()
    if State.Unloaded then
        return
    end
    if #State.Items > 0 then
        EmptyLabel.Visible = false
        return
    end
    EmptyLabel.Visible = true
    if State.Fetched then
        EmptyLabel.Text = "No Lua scripts found in the repository."
    elseif State.LastFetchEnd > 0 then
        EmptyLabel.Text = "Couldn't load the script list.\nTap Refresh to try again."
    else
        EmptyLabel.Text = "Loading..."
    end
end

-- ============================================================================
-- [10] FLOATING PILL + PANEL OPEN/CLOSE (SAME ANIMATION AS aki.lua)
-- ============================================================================
local Pill = new("TextButton", {
    Name = "AKIHUB_Toggle",
    AnchorPoint = Vector2.new(0, 0.5),
    Position = UDim2.new(0, 18, 0.25, 0),
    Size = UDim2.fromOffset(124, 40),
    Font = Enum.Font.GothamBold,
    Text = "AKI HUB",
    TextSize = 13,
    TextColor3 = Palette.TextHeader,
    AutoButtonColor = false,
    Active = true,
    Visible = false,
    ZIndex = 20,
}, MainGui)
local PillStroke = applyFrostedSurface(Pill, -1, Palette.GlassBase, 0.34, 0.36, true)
PillStroke.Thickness = 1.4
PillStroke.Color = Palette.ActiveGlow

local function setPanelVisible(visible)
    if State.Unloaded then
        return
    end
    State.PanelVisible = visible
    if visible then
        MainCard.Visible = true
        CardShadow.Visible = true
        MainCard.Size = UDim2.fromOffset(BASE_CARD_W - 24, BASE_CARD_H - 24)
        MainCard.BackgroundTransparency = 0.68
        CardShadow.BackgroundTransparency = 0.88
        tween(MainCard, 0.22, {
            Size = UDim2.fromOffset(BASE_CARD_W, BASE_CARD_H),
            BackgroundTransparency = 0.38,
        })
        tween(CardShadow, 0.22, { BackgroundTransparency = 0.68 })
        tween(PillStroke, 0.18, { Color = Palette.ActiveGlow })
    else
        local tw = tween(MainCard, 0.16, {
            Size = UDim2.fromOffset(BASE_CARD_W - 24, BASE_CARD_H - 24),
            BackgroundTransparency = 0.86,
        })
        tween(CardShadow, 0.16, { BackgroundTransparency = 1 })
        local completedConn
        completedConn = tw.Completed:Connect(function()
            if completedConn then
                completedConn:Disconnect()
            end
            if not State.PanelVisible and not State.Unloaded then
                MainCard.Visible = false
                CardShadow.Visible = false
            end
        end)
        tween(PillStroke, 0.18, { Color = Palette.GlassEdge })
    end
end

bindDrag(Pill, {
    threshold = 6,
    onBegin = function()
        return Pill.Position
    end,
    onMove = function(startPos, delta)
        local nextX = startPos.X.Offset + delta.X
        local nextY = startPos.Y.Offset + delta.Y
        local cam = Workspace.CurrentCamera
        if cam then
            local scale = math.max(RootScale.Scale, 0.5)
            local vp = cam.ViewportSize / scale
            local w = Pill.Size.X.Offset
            local h = Pill.Size.Y.Offset
            local minX = -(startPos.X.Scale * vp.X) + 6
            local maxX = ((1 - startPos.X.Scale) * vp.X) - w - 6
            local minY = -(startPos.Y.Scale * vp.Y) + (h * 0.5) + 6
            local maxY = ((1 - startPos.Y.Scale) * vp.Y) - (h * 0.5) - 6
            if maxX >= minX then
                nextX = math.clamp(nextX, minX, maxX)
            end
            if maxY >= minY then
                nextY = math.clamp(nextY, minY, maxY)
            end
        end
        Pill.Position = UDim2.new(startPos.X.Scale, nextX, startPos.Y.Scale, nextY)
    end,
    onTap = function()
        setPanelVisible(not State.PanelVisible)
    end,
})

addConnection(UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if not gameProcessed and input.KeyCode == Enum.KeyCode.RightShift and Pill.Visible then
        setPanelVisible(not State.PanelVisible)
    end
end))

-- ============================================================================
-- [11] CLEAN SELF-DESTRUCT ("KILL ITSELF")
-- ============================================================================
local function unloadHub()
    if State.Unloaded then
        return
    end
    State.Unloaded = true
    State.Busy = false

    for _, conn in ipairs(State.Connections) do
        pcall(function()
            conn:Disconnect()
        end)
    end

    local current = coroutine.running()
    for _, thread in ipairs(State.Threads) do
        if thread ~= current then
            pcall(task.cancel, thread)
        end
    end

    for _, gui in ipairs(State.Guis) do
        pcall(function()
            gui:Destroy()
        end)
    end

    State.Connections = {}
    State.Threads = {}
    State.Guis = {}
    State.Items = {}
    State.SplashScale = nil

    if globalEnv.TEAM_AKI_HUB_UNLOAD == unloadHub then
        globalEnv.TEAM_AKI_HUB_UNLOAD = nil
    end
end
globalEnv.TEAM_AKI_HUB_UNLOAD = unloadHub

-- ============================================================================
-- [12] RUN FLOW: DOWNLOAD -> TEMP FILE -> RUN -> DELETE FILE -> KILL HUB
-- ============================================================================
local function launchScript(item)
    if State.Busy or State.Unloaded then
        return
    end
    setBusy(true)
    setStatus("Downloading " .. item.Name .. "...", "info")

    spawnTracked(function()
        local source, via = downloadSource(item)
        if State.Unloaded then
            return
        end
        if not source then
            setBusy(false)
            local failure = via
            setStatus((failure and failure.Message) or "Download failed", (failure and failure.Kind == "rate") and "warn" or "error")
            return
        end

        -- Save to a temp .lua so it is read back from disk exactly like a local script
        local tempPath = nil
        local code = source
        if fsAvailable() then
            tempPath = CONFIG.TempPrefix .. string.gsub(item.Name, "[^%w_%-]", "_") .. ".lua"
            local okW = pcall(writefile, tempPath, source)
            if okW then
                local okR, back = pcall(readfile, tempPath)
                if okR and type(back) == "string" and #back > 0 then
                    code = back
                end
            else
                tempPath = nil
            end
        end

        local loader = (type(getgenv) == "function" and getgenv().loadstring) or loadstring
        if type(loader) ~= "function" then
            deleteTempFile(tempPath)
            setBusy(false)
            setStatus("This executor doesn't support loadstring", "error")
            return
        end

        local fn, compileErr = loader(code)
        if type(fn) ~= "function" then
            deleteTempFile(tempPath)
            setBusy(false)
            setStatus("Script failed to compile: " .. string.sub(tostring(compileErr or "unknown error"), 1, 60), "error")
            return
        end

        setStatus("Running " .. item.Name .. "...", "ok")

        -- Run on its own untracked thread so it survives the hub's destruction
        task.spawn(function()
            local ok, runtimeErr = xpcall(fn, function(e)
                return tostring(e)
            end)
            if not ok then
                warn("[TEAM AKI - HUB] " .. item.File .. " errored: " .. tostring(runtimeErr))
            end
        end)

        -- The code is already in memory, so the downloaded file is deleted right away
        deleteTempFile(tempPath)

        -- Then the hub kills itself: GUI, connections, threads and state
        unloadHub()
    end)
end

-- ============================================================================
-- [13] SCRIPT ROWS & LIST FETCH FLOW
-- ============================================================================
local function clearRows()
    for _, child in ipairs(ScriptPage:GetChildren()) do
        if child:IsA("Frame") and string.sub(child.Name, 1, 4) == "Row_" then
            child:Destroy()
        end
    end
end

local function createRow(item, order)
    local row = new("Frame", {
        Name = "Row_" .. item.File,
        LayoutOrder = order,
        Size = UDim2.new(1, 0, 0, 44),
        ZIndex = 4,
    }, ScriptPage)
    applyFrostedSurface(row, 14, Palette.CardElevated, 0.62, 0.60, true)

    new("UIPadding", {
        PaddingLeft = UDim.new(0, 14),
        PaddingRight = UDim.new(0, 14),
        PaddingTop = UDim.new(0, 9),
        PaddingBottom = UDim.new(0, 9),
    }, row)

    newLabel(row, {
        AnchorPoint = Vector2.new(0, 0.5),
        Position = UDim2.new(0, 0, 0.5, 0),
        Size = UDim2.new(1, -66, 0, 18),
        Font = Enum.Font.GothamMedium,
        Text = item.Name,
        TextSize = 13,
        TextColor3 = Palette.TextHeader,
        TextTruncate = Enum.TextTruncate.AtEnd,
    })

    local runPill = newLabel(row, {
        AnchorPoint = Vector2.new(1, 0.5),
        Position = UDim2.new(1, 0, 0.5, 0),
        Size = UDim2.fromOffset(52, 26),
        BackgroundTransparency = 0.38,
        BackgroundColor3 = Palette.PrimaryAccent,
        Font = Enum.Font.GothamMedium,
        Text = "Run",
        TextSize = 11.5,
        TextColor3 = Palette.TextHeader,
        TextXAlignment = Enum.TextXAlignment.Center,
    })
    corner(runPill, 10)
    applyGlassStroke(runPill, 1, 0.52, Palette.GlassEdge)

    local hit = new("TextButton", {
        BackgroundTransparency = 1,
        Text = "",
        AutoButtonColor = false,
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(0.5, 0.5),
        Size = UDim2.new(1, 28, 1, 18),
        ZIndex = 7,
    }, row)

    hit.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
            tween(row, 0.10, { BackgroundTransparency = 0.40 })
        end
    end)
    hit.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
            tween(row, 0.18, { BackgroundTransparency = 0.62 })
        end
    end)

    bindSafeTap(hit, ScriptPage, function()
        launchScript(item)
    end)
end

local function populateList(items)
    clearRows()
    for i, item in ipairs(items) do
        createRow(item, i)
    end
    ScriptPage.CanvasPosition = Vector2.new(0, 0)
    StatusUI.Count.Text = tostring(#items) .. ((#items == 1) and " script" or " scripts")
    updateEmptyState()
end

-- force=false: first open (uses the session cache when fresh, so no network call)
-- force=true : Refresh button (always hits the network, skipping rate-limited sources)
local function fetchScriptList(force, onStage)
    if State.Busy or State.Unloaded then
        return false
    end

    if not force then
        local cache = globalEnv.TEAM_AKI_HUB_CACHE
        if type(cache) == "table" and type(cache.Items) == "table" and type(cache.Time) == "number" and (os.time() - cache.Time) < CONFIG.CacheTTL then
            State.Items = cache.Items
            State.Fetched = true
            populateList(State.Items)
            setStatus("Ready • cached list • tap a script to run", "ok")
            if onStage then
                onStage(1, "100%", "Ready — " .. tostring(#State.Items) .. " script(s) (cached)")
            end
            return true
        end
    else
        if State.LastFetchEnd > 0 and (os.clock() - State.LastFetchEnd) < CONFIG.RefreshCooldown then
            setStatus("Just refreshed — give it a few seconds", "info")
            return false
        end
    end

    setBusy(true)
    setStatus("Fetching script list...", "info")
    if onStage then
        onStage(0.34, "34%", "Fetching repository contents...")
    end

    local items, info = fetchListing(function(src)
        setStatus("Fetching list via " .. src.Label .. "...", "info")
    end)
    if State.Unloaded then
        return false
    end
    State.LastFetchEnd = os.clock()

    if not items then
        setBusy(false)
        setStatus((info and info.Message) or "Couldn't load the script list", (info and info.Kind == "rate") and "warn" or "error")
        updateEmptyState()
        if onStage then
            onStage(1, "100%", "Couldn't reach repository")
        end
        return false
    end

    if onStage then
        onStage(0.72, "72%", "Reading script list...")
    end
    State.Items = items
    State.Fetched = true
    globalEnv.TEAM_AKI_HUB_CACHE = { Items = items, Time = os.time() }
    populateList(items)
    setBusy(false)
    if #items > 0 then
        setStatus("Loaded via " .. tostring(info) .. " • tap a script to run", "ok")
    else
        setStatus("No Lua scripts found in repository", "warn")
    end
    if onStage then
        onStage(1, "100%", "Ready — " .. tostring(#items) .. " script(s) found")
    end
    return true
end

bindSafeTap(UI.RefreshBtn, nil, function()
    if State.Busy or State.Unloaded then
        return
    end
    spawnTracked(function()
        fetchScriptList(true, nil)
    end)
end)

bindSafeTap(UI.MinimizeBtn, nil, function()
    setPanelVisible(false)
end)

bindSafeTap(UI.CloseBtn, nil, unloadHub)

-- ============================================================================
-- [14] STARTUP LOADER (IDENTICAL CARD TO aki.lua) + FIRST LOAD
-- ============================================================================
local function buildSplash()
    local loaderGui = newScreenGui("AKIHUB_Loader", 1050)
    local loaderScale = new("UIScale", { Scale = RootScale.Scale }, loaderGui)
    State.SplashScale = loaderScale

    local card = new("Frame", {
        Name = "LoaderCard",
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(0.5, 0.5),
        Size = UDim2.fromOffset(336, 158),
        BackgroundColor3 = Palette.GlassBase,
        BackgroundTransparency = 0.30,
        BorderSizePixel = 0,
        ClipsDescendants = true,
    }, loaderGui)

    new("UIAspectRatioConstraint", {
        AspectRatio = 336 / 158,
        AspectType = Enum.AspectType.ScaleWithParentSize,
    }, card)
    corner(card, 22)
    applyGlassStroke(card, 1.35, 0.44, Palette.GlassEdge)

    new("UIGradient", {
        Color = ColorSequence.new({
            ColorSequenceKeypoint.new(0, Color3.fromRGB(32, 46, 74)),
            ColorSequenceKeypoint.new(0.55, Color3.fromRGB(14, 19, 32)),
            ColorSequenceKeypoint.new(1, Color3.fromRGB(22, 34, 56)),
        }),
        Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 0.05),
            NumberSequenceKeypoint.new(0.5, 0.16),
            NumberSequenceKeypoint.new(1, 0.08),
        }),
        Rotation = 135,
    }, card)

    local rim = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(0.5, 0.5),
        Size = UDim2.new(1, -2, 1, -2),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
    }, card)
    corner(rim, 21)
    applyGlassStroke(rim, 1, 0.78, Palette.GlassSpecular)

    newLabel(card, {
        Position = UDim2.fromOffset(22, 22),
        Size = UDim2.new(1, -44, 0, 26),
        Font = Enum.Font.GothamBold,
        Text = "TEAM AKI",
        TextSize = 20,
        TextColor3 = Palette.TextHeader,
        ZIndex = 1,
    })
    newLabel(card, {
        Position = UDim2.fromOffset(22, 50),
        Size = UDim2.new(1, -44, 0, 16),
        Font = Enum.Font.GothamMedium,
        Text = "Script Hub",
        TextSize = 11.5,
        TextColor3 = Palette.ActiveGlow,
        ZIndex = 1,
    })

    local statusLbl = newLabel(card, {
        Position = UDim2.fromOffset(22, 86),
        Size = UDim2.new(1, -92, 0, 16),
        Text = "Loading script list...",
        TextSize = 11,
        TextTruncate = Enum.TextTruncate.AtEnd,
        ZIndex = 1,
    })
    local pctLbl = newLabel(card, {
        AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, -22, 0, 86),
        Size = UDim2.fromOffset(56, 16),
        Font = Enum.Font.Code,
        Text = "12%",
        TextSize = 11.5,
        TextColor3 = Palette.TextHeader,
        TextXAlignment = Enum.TextXAlignment.Right,
        ZIndex = 1,
    })

    local track = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, 114),
        Size = UDim2.new(1, -44, 0, 9),
        BackgroundColor3 = Palette.ToggleOff,
        BackgroundTransparency = 0.40,
        BorderSizePixel = 0,
    }, card)
    corner(track, -1)
    applyGlassStroke(track, 1, 0.74, Palette.GlassEdge)

    local fill = new("Frame", {
        Size = UDim2.fromScale(0.12, 1),
        BackgroundColor3 = Palette.ActiveGlow,
        BorderSizePixel = 0,
    }, track)
    corner(fill, -1)
    new("UIGradient", {
        Color = ColorSequence.new({
            ColorSequenceKeypoint.new(0, Palette.PrimaryAccent),
            ColorSequenceKeypoint.new(1, Palette.ActiveGlow),
        }),
    }, fill)

    return {
        Set = function(ratio, pct, text)
            if State.Unloaded then
                return
            end
            statusLbl.Text = text
            pctLbl.Text = pct
            tween(fill, 0.22, { Size = UDim2.fromScale(ratio, 1) })
        end,
        Close = function()
            if State.Unloaded then
                return
            end
            tween(card, 0.20, {
                Size = UDim2.fromOffset(312, 144),
                BackgroundTransparency = 0.92,
            })
            task.wait(0.22)
            pcall(function()
                loaderGui:Destroy()
            end)
            State.SplashScale = nil
        end,
    }
end

setStatus("Starting...", "info")
updateEmptyState()
sweepTempFiles()

spawnTracked(function()
    local splash = buildSplash()
    splash.Set(0.12, "12%", "Loading script list...")
    task.wait(0.15)

    fetchScriptList(false, function(ratio, pct, text)
        splash.Set(ratio, pct, text)
    end)

    task.wait(0.28)
    splash.Close()

    if not State.Unloaded then
        Pill.Visible = true
        setPanelVisible(true)
    end
end)
