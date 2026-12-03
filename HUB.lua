--[[
    ============================================================================
      TEAM AKI - HUB  (Material 3 / Matte Black + Aura Red UI)
      Core (cleanup, HTTP layer, sources, temp-file run flow) is unchanged;
      sections 6-17 are the new UI system, telemetry graph and loader.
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
-- [6] MATERIAL 3 THEME: MATTE BLACK SURFACES + AURA RED ACCENT
-- ============================================================================
local RunService = getService("RunService")
local StatsService = getService("Stats")

local function hex(code)
    return Color3.fromHex(code)
end

local Theme = {
    -- Matte black surface hierarchy
    Canvas = hex("#09090B"),
    Card = hex("#111115"),
    CardHigh = hex("#16161C"),
    Border = hex("#24242D"),
    Control = hex("#1C1C24"),
    ControlHover = hex("#252530"),
    -- Aura red accent
    Primary = hex("#FF2E4C"),
    PrimaryHover = hex("#FF4D67"),
    PrimaryPressed = hex("#C81E37"),
    AuraTint = hex("#2B1117"),
    AuraTintHover = hex("#3A1822"),
    AuraTintPressed = hex("#4A1D2A"),
    DisabledFill = hex("#2A1519"),
    -- Text / icons
    Text = hex("#F4F4F6"),
    TextMuted = hex("#9E9EA8"),
    TextActive = hex("#FF4D67"),
    OnPrimary = hex("#FFFFFF"),
    -- Neutral slate for inactive tracks
    TrackOff = hex("#2E2E3A"),
    OutlineOff = hex("#3A3A48"),
    -- Status
    Ok = hex("#3DDC97"),
    Warn = hex("#FFB547"),
    -- Type
    Regular = Enum.Font.Gotham,
    Medium = Enum.Font.GothamMedium,
    Bold = Enum.Font.GothamBold,
    Mono = Enum.Font.Code,
}

local Radius = { Panel = 20, Card = 14, Control = 12, Pill = 999 }
local Motion = { Fast = 0.12, Medium = 0.22, Slow = 0.34, Reduced = false }

-- ============================================================================
-- [7] ANIMATION + SMALL INSTANCE HELPERS
-- ============================================================================
local runningTweens = setmetatable({}, { __mode = "k" })

-- One tween per (object, property): a new tween cancels the previous one for that property,
-- so rapid clicks / toggles never fight each other.
local function tween(obj, duration, props, style, direction)
    if State.Unloaded or typeof(obj) ~= "Instance" then
        return
    end
    if Motion.Reduced or not duration or duration <= 0 then
        for prop, value in pairs(props) do
            pcall(function()
                obj[prop] = value
            end)
        end
        return
    end
    local slot = runningTweens[obj]
    if not slot then
        slot = {}
        runningTweens[obj] = slot
    end
    local info = TweenInfo.new(duration, style or Enum.EasingStyle.Quint, direction or Enum.EasingDirection.Out)
    for prop, value in pairs(props) do
        local previous = slot[prop]
        if previous then
            previous:Cancel()
            slot[prop] = nil
        end
        local ok, tw = pcall(TweenService.Create, TweenService, obj, info, { [prop] = value })
        if ok and tw then
            slot[prop] = tw
            tw.Completed:Connect(function()
                if slot[prop] == tw then
                    slot[prop] = nil
                end
            end)
            tw:Play()
        end
    end
end

local function corner(inst, radius)
    return new("UICorner", { CornerRadius = UDim.new(0, radius) }, inst)
end

local function stroke(inst, color, thickness, transparency)
    return new("UIStroke", {
        Color = color,
        Thickness = thickness or 1,
        Transparency = transparency or 0,
        ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
    }, inst)
end

local function padding(inst, left, top, right, bottom)
    return new("UIPadding", {
        PaddingLeft = UDim.new(0, left),
        PaddingTop = UDim.new(0, top),
        PaddingRight = UDim.new(0, right),
        PaddingBottom = UDim.new(0, bottom),
    }, inst)
end

local function listLayout(inst, gap, direction, hAlign, vAlign)
    return new("UIListLayout", {
        SortOrder = Enum.SortOrder.LayoutOrder,
        Padding = UDim.new(0, gap or 0),
        FillDirection = direction or Enum.FillDirection.Vertical,
        HorizontalAlignment = hAlign or Enum.HorizontalAlignment.Left,
        VerticalAlignment = vAlign or Enum.VerticalAlignment.Top,
    }, inst)
end

local function label(parent, props)
    local p = {
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        Font = Theme.Regular,
        TextSize = 13,
        TextColor3 = Theme.Text,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Center,
        Text = "",
    }
    for k, v in pairs(props) do
        p[k] = v
    end
    return new("TextLabel", p, parent)
end

local function isPress(input)
    return input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch
end

local function throttle(fn, gap)
    local last = -math.huge
    return function(...)
        local now = os.clock()
        if now - last < gap then
            return
        end
        last = now
        return fn(...)
    end
end

local function fmtNumber(v, decimals)
    return string.format("%." .. tostring(decimals or 0) .. "f", v)
end

local function fmtSize(bytes)
    if type(bytes) ~= "number" then
        return "size unknown"
    end
    if bytes < 1024 then
        return tostring(math.floor(bytes)) .. " B"
    end
    return string.format("%.1f KB", bytes / 1024)
end

-- One global pointer dispatcher (drag + slider share it), plus one frame ticker.
local Pointer = { Moves = {}, Ends = {} }
local Ticker = {}

addConnection(UserInputService.InputChanged:Connect(function(input)
    for fn in pairs(Pointer.Moves) do
        fn(input)
    end
end))
addConnection(UserInputService.InputEnded:Connect(function(input)
    for fn in pairs(Pointer.Ends) do
        fn(input)
    end
end))

-- Drag a target by a handle. Distinguishes a tap from a drag via a movement threshold.
local function makeDraggable(handle, target, opts)
    opts = opts or {}
    local threshold = opts.Threshold or 6
    addConnection(handle.InputBegan:Connect(function(input)
        if not isPress(input) or State.Unloaded then
            return
        end
        local startPointer = Vector2.new(input.Position.X, input.Position.Y)
        local startPos = target.AbsolutePosition
        local moved = false
        local moveFn, endFn
        moveFn = function(i)
            if i.UserInputType ~= Enum.UserInputType.MouseMovement and i ~= input then
                return
            end
            local delta = Vector2.new(i.Position.X, i.Position.Y) - startPointer
            if not moved and delta.Magnitude < threshold then
                return
            end
            moved = true
            local np = startPos + delta
            if opts.Clamp then
                np = opts.Clamp(np)
            end
            target.Position = UDim2.fromOffset(np.X, np.Y)
        end
        endFn = function(i)
            if i.UserInputType ~= input.UserInputType then
                return
            end
            if i.UserInputType == Enum.UserInputType.Touch and i ~= input then
                return
            end
            Pointer.Moves[moveFn] = nil
            Pointer.Ends[endFn] = nil
            if moved then
                if opts.OnDropped then
                    opts.OnDropped()
                end
            elseif opts.OnTap then
                opts.OnTap()
            end
        end
        Pointer.Moves[moveFn] = true
        Pointer.Ends[endFn] = true
    end))
end

-- ============================================================================
-- [8] MATERIAL 3 COMPONENTS
-- ============================================================================
local C = {}

-- hover / press feedback: color + subtle press scale
local function bindInteractive(btn, target, p, state)
    local hovered, pressed = false, false
    local scale = new("UIScale", { Scale = 1 }, target)
    local function apply()
        if state.Disabled then
            tween(target, Motion.Fast, { BackgroundColor3 = p.Disabled or p.Rest })
            tween(scale, Motion.Fast, { Scale = 1 })
            return
        end
        local col = pressed and p.Pressed or (hovered and p.Hover or p.Rest)
        tween(target, Motion.Fast, { BackgroundColor3 = col })
        tween(scale, Motion.Fast, { Scale = pressed and 0.97 or 1 })
    end
    btn.MouseEnter:Connect(function()
        hovered = true
        apply()
    end)
    btn.MouseLeave:Connect(function()
        hovered = false
        pressed = false
        apply()
    end)
    btn.InputBegan:Connect(function(input)
        if isPress(input) then
            pressed = true
            apply()
        end
    end)
    btn.InputEnded:Connect(function(input)
        if isPress(input) then
            pressed = false
            apply()
        end
    end)
    return apply
end

local ButtonPalettes = {
    filled = {
        Rest = Theme.Primary, Hover = Theme.PrimaryHover, Pressed = Theme.PrimaryPressed,
        Disabled = Theme.DisabledFill, Text = Theme.OnPrimary,
    },
    tonal = {
        Rest = Theme.AuraTint, Hover = Theme.AuraTintHover, Pressed = Theme.AuraTintPressed,
        Disabled = Theme.CardHigh, Text = Theme.TextActive, Stroke = Theme.Primary, StrokeTransparency = 0.65,
    },
    outlined = {
        Rest = Theme.CardHigh, Hover = Theme.ControlHover, Pressed = Theme.Control,
        Disabled = Theme.Card, Text = Theme.Text, Stroke = Theme.Border, StrokeTransparency = 0,
    },
}

function C.Button(parent, o)
    local p = table.clone(ButtonPalettes[o.Style or "filled"])
    local state = { Disabled = false }
    local btn = new("TextButton", {
        Name = o.Name or "Button",
        AutoButtonColor = false,
        BackgroundColor3 = p.Rest,
        BorderSizePixel = 0,
        Font = Theme.Medium,
        Text = o.Text or "",
        TextColor3 = p.Text,
        TextSize = o.TextSize or 14,
        Size = o.Size or UDim2.new(1, 0, 0, o.Height or 40),
        LayoutOrder = o.LayoutOrder or 0,
    }, parent)
    corner(btn, Radius.Control)
    if p.Stroke then
        stroke(btn, p.Stroke, 1, p.StrokeTransparency)
    end
    local apply = bindInteractive(btn, btn, p, state)

    local self = { Instance = btn }
    local click = throttle(function()
        if not state.Disabled and not State.Unloaded and o.OnClick then
            o.OnClick(self)
        end
    end, 0.15)
    btn.Activated:Connect(click)

    function self:SetText(text)
        btn.Text = text
    end
    function self:SetEnabled(on)
        state.Disabled = not on
        btn.Active = on
        tween(btn, Motion.Fast, { TextTransparency = on and 0 or 0.55 })
        apply()
    end
    function self:SetStyle(styleName)
        local np = ButtonPalettes[styleName]
        if np then
            p.Rest, p.Hover, p.Pressed, p.Text = np.Rest, np.Hover, np.Pressed, np.Text
            btn.TextColor3 = np.Text
            apply()
        end
    end
    return self
end

function C.Section(parent, text, order)
    return label(parent, {
        Name = "Section",
        Size = UDim2.new(1, 0, 0, 24),
        Font = Theme.Bold,
        TextSize = 11,
        TextColor3 = Theme.TextActive,
        Text = string.upper(text),
        LayoutOrder = order or 0,
    })
end

function C.Card(parent, o)
    o = o or {}
    local card = new("Frame", {
        Name = o.Name or "Card",
        BackgroundColor3 = o.Color or Theme.Card,
        BorderSizePixel = 0,
        Size = o.Size or UDim2.new(1, 0, 0, 0),
        AutomaticSize = o.Size and Enum.AutomaticSize.None or Enum.AutomaticSize.Y,
        LayoutOrder = o.LayoutOrder or 0,
    }, parent)
    corner(card, Radius.Card)
    stroke(card, Theme.Border, 1, 0)
    if o.Padding ~= false then
        padding(card, 14, 12, 14, 12)
    end
    if o.Layout ~= false then
        listLayout(card, o.Gap or 6)
    end
    return card
end

function C.Switch(parent, o)
    local hasDesc = o.Description ~= nil
    local row = new("Frame", {
        Name = o.Name or "Switch",
        BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, hasDesc and 52 or 44),
        LayoutOrder = o.LayoutOrder or 0,
    }, parent)

    label(row, {
        Position = UDim2.fromOffset(0, hasDesc and 4 or 0),
        Size = UDim2.new(1, -68, 0, hasDesc and 22 or 44),
        Font = Theme.Medium,
        TextSize = 14,
        Text = o.Label,
        TextTruncate = Enum.TextTruncate.AtEnd,
    })
    if hasDesc then
        label(row, {
            Position = UDim2.fromOffset(0, 26),
            Size = UDim2.new(1, -68, 0, 18),
            TextSize = 11,
            TextColor3 = Theme.TextMuted,
            Text = o.Description,
            TextTruncate = Enum.TextTruncate.AtEnd,
        })
    end

    local glow = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(1, -24, 0.5, 0),
        Size = UDim2.fromOffset(62, 38),
        BackgroundColor3 = Theme.Primary,
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ZIndex = 1,
    }, row)
    corner(glow, Radius.Pill)

    local track = new("Frame", {
        AnchorPoint = Vector2.new(1, 0.5),
        Position = UDim2.new(1, 0, 0.5, 0),
        Size = UDim2.fromOffset(48, 28),
        BackgroundColor3 = Theme.TrackOff,
        BorderSizePixel = 0,
        ZIndex = 2,
    }, row)
    corner(track, Radius.Pill)
    local trackStroke = stroke(track, Theme.OutlineOff, 1.5, 0)

    local thumb = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0, 14, 0.5, 0),
        Size = UDim2.fromOffset(16, 16),
        BackgroundColor3 = Theme.TextMuted,
        BorderSizePixel = 0,
        ZIndex = 3,
    }, track)
    corner(thumb, Radius.Pill)

    local hit = new("TextButton", {
        BackgroundTransparency = 1,
        Text = "",
        AutoButtonColor = false,
        Size = UDim2.fromScale(1, 1),
        ZIndex = 5,
    }, row)

    local self = { Instance = row, Value = o.Value == true }

    local function render(animated)
        local on = self.Value
        local d = animated and Motion.Medium or 0
        tween(track, d, { BackgroundColor3 = on and Theme.Primary or Theme.TrackOff })
        tween(trackStroke, d, {
            Color = on and Theme.PrimaryHover or Theme.OutlineOff,
            Transparency = on and 0.35 or 0,
        })
        tween(glow, d, { BackgroundTransparency = on and 0.86 or 1 })
        tween(thumb, d, {
            Position = UDim2.new(0, on and 34 or 14, 0.5, 0),
            Size = on and UDim2.fromOffset(20, 20) or UDim2.fromOffset(16, 16),
            BackgroundColor3 = on and Theme.OnPrimary or Theme.TextMuted,
        }, Enum.EasingStyle.Back)
    end

    function self:Set(value, silent)
        value = value == true
        if value == self.Value then
            return
        end
        self.Value = value
        render(true)
        if not silent and o.OnChanged then
            o.OnChanged(value)
        end
    end

    hit.Activated:Connect(throttle(function()
        if not State.Unloaded then
            self:Set(not self.Value)
        end
    end, 0.12))
    render(false)
    return self
end

function C.Slider(parent, o)
    local min, max, step = o.Min, o.Max, o.Step or 0
    local format = o.Format or function(v)
        return tostring(v)
    end
    local row = new("Frame", {
        Name = o.Name or "Slider",
        BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 58),
        LayoutOrder = o.LayoutOrder or 0,
    }, parent)
    label(row, {
        Size = UDim2.new(0.6, 0, 0, 24),
        Font = Theme.Medium,
        TextSize = 14,
        Text = o.Label,
        TextTruncate = Enum.TextTruncate.AtEnd,
    })
    local readout = label(row, {
        AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, 0, 0, 0),
        Size = UDim2.new(0.4, 0, 0, 24),
        Font = Theme.Mono,
        TextSize = 13,
        TextColor3 = Theme.TextActive,
        TextXAlignment = Enum.TextXAlignment.Right,
    })

    local hit = new("Frame", {
        Position = UDim2.fromOffset(0, 26),
        Size = UDim2.new(1, 0, 0, 30),
        BackgroundTransparency = 1,
        Active = true,
    }, row)
    local track = new("Frame", {
        Position = UDim2.new(0, 11, 0.5, -3),
        Size = UDim2.new(1, -22, 0, 6),
        BackgroundColor3 = Theme.TrackOff,
        BorderSizePixel = 0,
    }, hit)
    corner(track, Radius.Pill)
    local fill = new("Frame", {
        Size = UDim2.fromScale(0, 1),
        BackgroundColor3 = Theme.Primary,
        BorderSizePixel = 0,
    }, track)
    corner(fill, Radius.Pill)
    local thumb = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0, 11, 0.5, 0),
        Size = UDim2.fromOffset(20, 20),
        BackgroundColor3 = Theme.OnPrimary,
        BorderSizePixel = 0,
        ZIndex = 3,
    }, hit)
    corner(thumb, Radius.Pill)
    local thumbStroke = stroke(thumb, Theme.Primary, 2, 0.1)

    local self = { Instance = row, Value = o.Value or min }

    local function snap(v)
        if step > 0 then
            v = min + math.floor((v - min) / step + 0.5) * step
        end
        return math.clamp(v, min, max)
    end

    local function render(animated)
        local ratio = (self.Value - min) / (max - min)
        local d = animated and Motion.Fast or 0
        readout.Text = format(self.Value)
        tween(fill, d, { Size = UDim2.fromScale(ratio, 1) })
        tween(thumb, d, { Position = UDim2.new(ratio, 11 - 22 * ratio, 0.5, 0) })
    end

    function self:Set(value, silent)
        value = snap(value)
        if math.abs(value - self.Value) < 1e-9 then
            return
        end
        self.Value = value
        render(true)
        if not silent and o.OnChanged then
            o.OnChanged(value)
        end
    end

    hit.InputBegan:Connect(function(input)
        if not isPress(input) or State.Unloaded then
            return
        end
        if o.Scroller then
            o.Scroller.ScrollingEnabled = false
        end
        tween(thumb, Motion.Fast, { Size = UDim2.fromOffset(24, 24) })
        tween(thumbStroke, Motion.Fast, { Thickness = 4, Transparency = 0.55 })

        local function fromX(x)
            local w = track.AbsoluteSize.X
            if w <= 0 then
                return
            end
            local ratio = math.clamp((x - track.AbsolutePosition.X) / w, 0, 1)
            local value = snap(min + (max - min) * ratio)
            if math.abs(value - self.Value) > 1e-9 then
                self.Value = value
                readout.Text = format(value)
                local r = (value - min) / (max - min)
                fill.Size = UDim2.fromScale(r, 1)
                thumb.Position = UDim2.new(r, 11 - 22 * r, 0.5, 0)
                if o.OnChanged then
                    o.OnChanged(value)
                end
            end
        end

        local moveFn, endFn
        moveFn = function(i)
            if i.UserInputType == Enum.UserInputType.MouseMovement or i == input then
                fromX(i.Position.X)
            end
        end
        endFn = function(i)
            if i.UserInputType ~= input.UserInputType then
                return
            end
            if i.UserInputType == Enum.UserInputType.Touch and i ~= input then
                return
            end
            Pointer.Moves[moveFn] = nil
            Pointer.Ends[endFn] = nil
            if o.Scroller then
                o.Scroller.ScrollingEnabled = true
            end
            tween(thumb, Motion.Fast, { Size = UDim2.fromOffset(20, 20) })
            tween(thumbStroke, Motion.Fast, { Thickness = 2, Transparency = 0.1 })
            if o.OnCommit then
                o.OnCommit(self.Value)
            end
        end
        Pointer.Moves[moveFn] = true
        Pointer.Ends[endFn] = true
        fromX(input.Position.X)
    end)

    render(false)
    return self
end

function C.Dropdown(parent, o)
    local box = new("Frame", {
        Name = o.Name or "Dropdown",
        BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        LayoutOrder = o.LayoutOrder or 0,
    }, parent)
    listLayout(box, 6)

    local head = new("TextButton", {
        AutoButtonColor = false,
        Text = "",
        BackgroundColor3 = Theme.Control,
        BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 44),
        LayoutOrder = 1,
    }, box)
    corner(head, Radius.Control)
    local headStroke = stroke(head, Theme.Border, 1, 0)
    local palette = { Rest = Theme.Control, Hover = Theme.ControlHover, Pressed = Theme.CardHigh }
    bindInteractive(head, head, palette, { Disabled = false })

    label(head, {
        Position = UDim2.fromOffset(14, 0),
        Size = UDim2.new(0.5, -14, 1, 0),
        Font = Theme.Medium,
        TextSize = 14,
        Text = o.Label,
    })
    local valueLabel = label(head, {
        AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, -36, 0, 0),
        Size = UDim2.new(0.5, -40, 1, 0),
        TextSize = 13,
        TextColor3 = Theme.TextActive,
        TextXAlignment = Enum.TextXAlignment.Right,
        TextTruncate = Enum.TextTruncate.AtEnd,
    })
    local chevron = label(head, {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(1, -18, 0.5, 0),
        Size = UDim2.fromOffset(16, 16),
        Font = Theme.Bold,
        TextSize = 14,
        TextColor3 = Theme.TextMuted,
        TextXAlignment = Enum.TextXAlignment.Center,
        Text = ">",
        Rotation = 90,
    })

    local optionHeight, optionGap, innerPad = 38, 2, 4
    local fullHeight = #o.Options * (optionHeight + optionGap) - optionGap + innerPad * 2
    local holder = new("Frame", {
        BackgroundColor3 = Theme.CardHigh,
        BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 0),
        ClipsDescendants = true,
        Visible = false,
        LayoutOrder = 2,
    }, box)
    corner(holder, Radius.Control)
    stroke(holder, Theme.Border, 1, 0)
    padding(holder, innerPad, innerPad, innerPad, innerPad)
    listLayout(holder, optionGap)

    local self = { Instance = box, Value = o.Value, Open = false, Token = 0 }
    local optionButtons = {}

    local function paintOptions()
        for name, entry in pairs(optionButtons) do
            local selected = name == self.Value
            tween(entry.Button, Motion.Fast, { BackgroundColor3 = selected and Theme.AuraTint or Theme.CardHigh })
            entry.Button.TextColor3 = selected and Theme.TextActive or Theme.Text
        end
        valueLabel.Text = tostring(self.Value)
    end

    local function setOpen(open)
        self.Open = open
        self.Token += 1
        local token = self.Token
        if open then
            holder.Visible = true
            tween(holder, Motion.Medium, { Size = UDim2.new(1, 0, 0, fullHeight) })
            tween(chevron, Motion.Medium, { Rotation = -90 })
            tween(headStroke, Motion.Medium, { Color = Theme.Primary })
        else
            tween(holder, Motion.Medium, { Size = UDim2.new(1, 0, 0, 0) })
            tween(chevron, Motion.Medium, { Rotation = 90 })
            tween(headStroke, Motion.Medium, { Color = Theme.Border })
            task.delay(Motion.Medium + 0.02, function()
                if token == self.Token and not State.Unloaded and holder.Parent then
                    holder.Visible = false
                end
            end)
        end
    end

    for index, name in ipairs(o.Options) do
        local btn = new("TextButton", {
            AutoButtonColor = false,
            BackgroundColor3 = Theme.CardHigh,
            BorderSizePixel = 0,
            Font = Theme.Medium,
            TextSize = 13,
            Text = "   " .. name,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextColor3 = Theme.Text,
            Size = UDim2.new(1, 0, 0, optionHeight),
            LayoutOrder = index,
        }, holder)
        corner(btn, 9)
        optionButtons[name] = { Button = btn }
        btn.Activated:Connect(throttle(function()
            if State.Unloaded then
                return
            end
            self:Set(name)
            setOpen(false)
        end, 0.12))
    end

    function self:Set(value, silent)
        if not optionButtons[value] or value == self.Value then
            return
        end
        self.Value = value
        paintOptions()
        if not silent and o.OnChanged then
            o.OnChanged(value)
        end
    end

    head.Activated:Connect(throttle(function()
        if not State.Unloaded then
            setOpen(not self.Open)
        end
    end, 0.15))

    if not optionButtons[self.Value] then
        self.Value = o.Options[1]
    end
    paintOptions()
    return self
end

-- Sliding-pill segmented control
function C.Segmented(parent, o)
    local count = #o.Options
    local bar = new("Frame", {
        Name = o.Name or "Segmented",
        BackgroundColor3 = Theme.Control,
        BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, o.Height or 38),
        LayoutOrder = o.LayoutOrder or 0,
    }, parent)
    corner(bar, Radius.Pill)
    stroke(bar, Theme.Border, 1, 0)

    local pillFrame = new("Frame", {
        BackgroundColor3 = Theme.AuraTint,
        BorderSizePixel = 0,
        Size = UDim2.new(1 / count, -6, 1, -6),
        Position = UDim2.new(0, 3, 0, 3),
        ZIndex = 1,
    }, bar)
    corner(pillFrame, Radius.Pill)
    stroke(pillFrame, Theme.Primary, 1, 0.55)

    local self = { Instance = bar, Value = o.Value, Buttons = {} }

    local function paint(animated)
        local d = animated and Motion.Medium or 0
        for index, opt in ipairs(o.Options) do
            local selected = opt.Id == self.Value
            local entry = self.Buttons[opt.Id]
            tween(entry, d, { TextColor3 = selected and Theme.TextActive or Theme.TextMuted })
            if selected then
                tween(pillFrame, d, { Position = UDim2.new((index - 1) / count, 3, 0, 3) })
            end
        end
    end

    function self:Set(id, silent)
        if id == self.Value or not self.Buttons[id] then
            return
        end
        self.Value = id
        paint(true)
        if not silent and o.OnChanged then
            o.OnChanged(id)
        end
    end

    for index, opt in ipairs(o.Options) do
        local btn = new("TextButton", {
            AutoButtonColor = false,
            BackgroundTransparency = 1,
            Text = opt.Label,
            Font = Theme.Medium,
            TextSize = 12,
            TextColor3 = Theme.TextMuted,
            Position = UDim2.new((index - 1) / count, 0, 0, 0),
            Size = UDim2.new(1 / count, 0, 1, 0),
            ZIndex = 2,
        }, bar)
        self.Buttons[opt.Id] = btn
        btn.Activated:Connect(throttle(function()
            if not State.Unloaded then
                self:Set(opt.Id)
            end
        end, 0.1))
    end

    if not self.Buttons[self.Value] then
        self.Value = o.Options[1].Id
    end
    paint(false)
    return self
end

-- ============================================================================
-- [9] LIVE LINE / AREA GRAPH (FRAMES + UIGRADIENT ONLY, NO IMAGES)
-- ============================================================================
local Graph = {}
Graph.__index = Graph

local GRAPH_MAX_SAMPLES = 90

local function niceCeil(x)
    if x <= 0 then
        return 1
    end
    local e = 10 ^ math.floor(math.log10(x))
    local f = x / e
    local nice = (f <= 1 and 1) or (f <= 2 and 2) or (f <= 5 and 5) or 10
    return nice * e
end

function Graph.new(parent, o)
    local self = setmetatable({}, Graph)
    self.Series = {}
    self.Current = nil
    self.Samples = math.clamp(o.Samples or 60, 20, GRAPH_MAX_SAMPLES)
    self.Lo, self.Hi = 0, 1
    self.Snap = true
    self.Cols, self.Segs = {}, {}
    self.ShownCols, self.ShownSegs = 0, 0
    self.OnRender = o.OnRender

    local plot = new("Frame", {
        Name = "GraphPlot",
        BackgroundColor3 = Theme.Canvas,
        BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, o.Height or 150),
        ClipsDescendants = true,
        LayoutOrder = o.LayoutOrder or 0,
    }, parent)
    corner(plot, 10)
    stroke(plot, Theme.Border, 1, 0.1)
    self.Plot = plot

    -- 100x100 probe: AbsoluteSize/100 is the exact on-screen scale of the whole UIScale chain
    self.Probe = new("Frame", {
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        Size = UDim2.fromOffset(100, 100),
    }, plot)

    self.Grid = {}
    for i = 1, 3 do
        local line = new("Frame", {
            BackgroundColor3 = Theme.Border,
            BackgroundTransparency = 0.35,
            BorderSizePixel = 0,
            Size = UDim2.new(1, 0, 0, 1),
            ZIndex = 1,
        }, plot)
        local text = label(plot, {
            Size = UDim2.fromOffset(70, 12),
            TextSize = 10,
            Font = Theme.Mono,
            TextColor3 = Theme.TextMuted,
            ZIndex = 6,
        })
        self.Grid[i] = { Line = line, Text = text }
    end

    self.FillLayer = new("Frame", {
        BackgroundTransparency = 1,
        Size = UDim2.fromScale(1, 1),
        ZIndex = 2,
    }, plot)
    self.LineLayer = new("Frame", {
        BackgroundTransparency = 1,
        Size = UDim2.fromScale(1, 1),
        ZIndex = 3,
    }, plot)

    self.Glow = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Size = UDim2.fromOffset(22, 22),
        BackgroundColor3 = Theme.Primary,
        BackgroundTransparency = 0.82,
        BorderSizePixel = 0,
        Visible = false,
        ZIndex = 4,
    }, plot)
    corner(self.Glow, Radius.Pill)
    self.Dot = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Size = UDim2.fromOffset(9, 9),
        BackgroundColor3 = Theme.OnPrimary,
        BorderSizePixel = 0,
        Visible = false,
        ZIndex = 5,
    }, plot)
    corner(self.Dot, Radius.Pill)
    stroke(self.Dot, Theme.Primary, 2, 0)

    self.Empty = label(plot, {
        Size = UDim2.fromScale(1, 1),
        TextXAlignment = Enum.TextXAlignment.Center,
        TextColor3 = Theme.TextMuted,
        TextSize = 12,
        Text = "Collecting samples...",
        ZIndex = 7,
    })

    plot:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
        self:Render()
    end)
    return self
end

function Graph:AddSeries(id, cfg)
    self.Series[id] = {
        Values = {},
        Label = cfg.Label or id,
        Unit = cfg.Unit or "",
        Decimals = cfg.Decimals or 0,
        ZeroBased = cfg.ZeroBased ~= false,
    }
    if not self.Current then
        self.Current = id
    end
end

function Graph:Push(id, value)
    local s = self.Series[id]
    if not s or type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
        return
    end
    local values = s.Values
    values[#values + 1] = value
    if #values > GRAPH_MAX_SAMPLES then
        table.remove(values, 1)
    end
    if id == self.Current then
        self:Render()
    end
end

function Graph:Select(id)
    if not self.Series[id] then
        return
    end
    self.Current = id
    self.Snap = true
    self:Render()
end

function Graph:SetSamples(count)
    self.Samples = math.clamp(math.floor(count), 20, GRAPH_MAX_SAMPLES)
    self:Render()
end

function Graph:Clear()
    for _, s in pairs(self.Series) do
        table.clear(s.Values)
    end
    self.Snap = true
    self:Render()
end

local function makeColumn(layer)
    local col = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 1),
        BackgroundColor3 = Theme.Primary,
        BorderSizePixel = 0,
        Visible = false,
    }, layer)
    new("UIGradient", {
        Rotation = 90,
        Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 0.72),
            NumberSequenceKeypoint.new(1, 0.97),
        }),
    }, col)
    return col
end

local function makeSegment(layer)
    local seg = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        BackgroundColor3 = Theme.Primary,
        BorderSizePixel = 0,
        Visible = false,
    }, layer)
    corner(seg, 2)
    return seg
end

function Graph:Render()
    if State.Unloaded or not self.Plot.Parent then
        return
    end
    local absW, absH = self.Plot.AbsoluteSize.X, self.Plot.AbsoluteSize.Y
    local probe = self.Probe.AbsoluteSize.X
    if absW <= 0 or probe <= 0 then
        return
    end
    local k = probe / 100
    local w, h = absW / k, absH / k

    local s = self.Series[self.Current]
    local values = s and s.Values or {}
    local n = self.Samples
    local count = math.min(#values, n)

    if count < 2 then
        self.Empty.Visible = true
        for i = 1, self.ShownCols do
            self.Cols[i].Visible = false
        end
        for i = 1, self.ShownSegs do
            self.Segs[i].Visible = false
        end
        self.ShownCols, self.ShownSegs = 0, 0
        self.Dot.Visible, self.Glow.Visible = false, false
        for _, g in ipairs(self.Grid) do
            g.Line.Visible, g.Text.Visible = false, false
        end
        if self.OnRender then
            self.OnRender(nil, s)
        end
        return
    end
    self.Empty.Visible = false

    local first = #values - count + 1
    local vmax, vmin, sum = -math.huge, math.huge, 0
    for i = first, #values do
        local v = values[i]
        vmax = math.max(vmax, v)
        vmin = math.min(vmin, v)
        sum += v
    end

    local targetLo, targetHi
    if s.ZeroBased then
        targetLo, targetHi = 0, niceCeil(vmax * 1.12)
    else
        local pad = math.max((vmax - vmin) * 0.3, math.abs(vmax) * 0.01, 0.5)
        targetLo, targetHi = math.max(0, vmin - pad), vmax + pad
    end
    if self.Snap then
        self.Lo, self.Hi = targetLo, targetHi
        self.Snap = false
    else
        self.Lo += (targetLo - self.Lo) * 0.4
        self.Hi += (targetHi - self.Hi) * 0.4
    end
    local lo, hi = self.Lo, math.max(self.Hi, self.Lo + 1e-6)

    local padTop, padBottom = 16, 8
    local usable = h - padTop - padBottom
    local function yOf(v)
        local t = math.clamp((v - lo) / (hi - lo), 0, 1)
        return (h - padBottom) - t * usable
    end

    for i, g in ipairs(self.Grid) do
        local frac = (i - 1) / 2 -- 0 top, 0.5 mid, 1 bottom
        local gy = padTop + frac * usable
        g.Line.Visible, g.Text.Visible = true, true
        g.Line.Position = UDim2.fromOffset(0, gy)
        g.Text.Position = UDim2.fromOffset(6, gy - 13)
        g.Text.Text = fmtNumber(hi - (hi - lo) * frac, s.Decimals)
    end

    local step = w / (n - 1)
    local px, py = {}, {}
    for idx = 1, count do
        px[idx] = w - (count - idx) * step
        py[idx] = yOf(values[first + idx - 1])
    end

    while #self.Cols < count do
        self.Cols[#self.Cols + 1] = makeColumn(self.FillLayer)
    end
    while #self.Segs < count - 1 do
        self.Segs[#self.Segs + 1] = makeSegment(self.LineLayer)
    end

    for idx = 1, count do
        local col = self.Cols[idx]
        col.Visible = true
        col.Position = UDim2.fromOffset(px[idx], h)
        col.Size = UDim2.fromOffset(step + 1, math.max(h - py[idx], 1))
    end
    for i = count + 1, self.ShownCols do
        self.Cols[i].Visible = false
    end
    self.ShownCols = count

    for idx = 1, count - 1 do
        local dx, dy = px[idx + 1] - px[idx], py[idx + 1] - py[idx]
        local seg = self.Segs[idx]
        seg.Visible = true
        seg.Size = UDim2.fromOffset(math.sqrt(dx * dx + dy * dy) + 1.5, 2)
        seg.Position = UDim2.fromOffset((px[idx] + px[idx + 1]) / 2, (py[idx] + py[idx + 1]) / 2)
        seg.Rotation = math.deg(math.atan2(dy, dx))
    end
    for i = count, self.ShownSegs do
        if self.Segs[i] then
            self.Segs[i].Visible = false
        end
    end
    self.ShownSegs = count - 1

    self.Dot.Visible, self.Glow.Visible = true, true
    self.Dot.Position = UDim2.fromOffset(px[count], py[count])
    self.Glow.Position = self.Dot.Position

    if self.OnRender then
        self.OnRender({
            Last = values[#values],
            Avg = sum / count,
            Min = vmin,
            Max = vmax,
            Count = count,
        }, s)
    end
end

-- ============================================================================
-- [10] SETTINGS (PERSISTED WHEN THE EXECUTOR HAS FILE ACCESS)
-- ============================================================================
local SETTINGS_FILE = "TEAMAKI_M3_settings.json" -- deliberately NOT the TEAMAKI_HUB_ temp prefix
local SORT_OPTIONS = { "Name (A-Z)", "Name (Z-A)", "Size (large first)", "Size (small first)" }

local Defaults = {
    UIScale = 1,
    SampleInterval = 0.5,
    History = 60,
    Telemetry = true,
    ReduceMotion = false,
    Metric = "FPS",
    Sort = "Name (A-Z)",
}

local Settings = {}
for k, v in pairs(Defaults) do
    Settings[k] = v
end

local function loadSettings()
    if type(readfile) ~= "function" or type(isfile) ~= "function" then
        return
    end
    local ok, raw = pcall(function()
        if isfile(SETTINGS_FILE) then
            return readfile(SETTINGS_FILE)
        end
        return nil
    end)
    if not ok or type(raw) ~= "string" then
        return
    end
    local okDecode, data = pcall(HttpService.JSONDecode, HttpService, raw)
    if not okDecode or type(data) ~= "table" then
        return
    end
    for key, default in pairs(Defaults) do
        local value = data[key]
        if type(value) == type(default) then
            Settings[key] = value
        end
    end
    Settings.UIScale = math.clamp(Settings.UIScale, 0.8, 1.2)
    Settings.SampleInterval = math.clamp(Settings.SampleInterval, 0.25, 2)
    Settings.History = math.clamp(Settings.History, 20, 90)
    if not table.find(SORT_OPTIONS, Settings.Sort) then
        Settings.Sort = Defaults.Sort
    end
end

local saveToken = 0
local function saveSettings()
    if type(writefile) ~= "function" then
        return
    end
    saveToken += 1
    local token = saveToken
    task.delay(0.6, function()
        if token ~= saveToken then
            return
        end
        local ok, encoded = pcall(HttpService.JSONEncode, HttpService, Settings)
        if ok then
            pcall(writefile, SETTINGS_FILE, encoded)
        end
    end)
end

-- ============================================================================
-- [11] SELF-DESTRUCT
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
    table.clear(Pointer.Moves)
    table.clear(Pointer.Ends)
    table.clear(Ticker)

    if globalEnv.TEAM_AKI_HUB_UNLOAD == unloadHub then
        globalEnv.TEAM_AKI_HUB_UNLOAD = nil
    end
end
globalEnv.TEAM_AKI_HUB_UNLOAD = unloadHub

-- ============================================================================
-- [12] PROVIDER: THE REAL HUB ACTIONS THE UI IS WIRED TO
--      (list scripts from the repo, run one: download -> temp file -> run -> delete -> unload)
-- ============================================================================
local Provider = { LastFetchMs = nil, LastSource = nil }

-- returns items, sourceLabel, elapsedMs   |   nil, failure
function Provider.List(force, onSource)
    if not force then
        local cache = globalEnv.TEAM_AKI_HUB_CACHE
        if type(cache) == "table" and type(cache.Items) == "table" and type(cache.Time) == "number"
            and (os.time() - cache.Time) < CONFIG.CacheTTL then
            return cache.Items, "session cache", nil
        end
    end
    local t0 = os.clock()
    local items, info = fetchListing(onSource)
    if State.Unloaded then
        return nil, nil
    end
    if not items then
        return nil, info or { Kind = "error", Message = "Couldn't load the script list" }
    end
    globalEnv.TEAM_AKI_HUB_CACHE = { Items = items, Time = os.time() }
    return items, tostring(info), (os.clock() - t0) * 1000
end

-- report(kind, badgeLabel, detail, finished)
function Provider.Run(item, report)
    spawnTracked(function()
        report("info", "Working", "Downloading " .. item.Name .. "...", false)
        local source, via = downloadSource(item)
        if State.Unloaded then
            return
        end
        if not source then
            local failure = via
            report((failure and failure.Kind == "rate") and "warn" or "error",
                (failure and failure.Kind == "rate") and "Rate limited" or "Error",
                (failure and failure.Message) or "Download failed", true)
            return
        end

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
            report("error", "Error", "This executor doesn't support loadstring", true)
            return
        end

        local fn, compileErr = loader(code)
        if type(fn) ~= "function" then
            deleteTempFile(tempPath)
            report("error", "Error", "Script failed to compile: " .. string.sub(tostring(compileErr or "unknown error"), 1, 60), true)
            return
        end

        report("ok", "Running", "Running " .. item.Name .. "...", false)

        -- untracked thread so the script outlives the hub
        task.spawn(function()
            local ok, runtimeErr = xpcall(fn, function(e)
                return tostring(e)
            end)
            if not ok then
                warn("[TEAM AKI - HUB] " .. item.File .. " errored: " .. tostring(runtimeErr))
            end
        end)

        deleteTempFile(tempPath)
        unloadHub()
    end)
end

-- ============================================================================
-- [13] INTERFACE
-- ============================================================================
local UI = {}
local Telemetry = {}
local Metrics = {}

local function screenSizeOf(gui)
    local s = gui.AbsoluteSize
    if s.X < 50 or s.Y < 50 then
        local cam = Workspace.CurrentCamera
        return cam and cam.ViewportSize or Vector2.new(1280, 720)
    end
    return s
end

local function buildInterface()
    local gui = newScreenGui("M3HUB_Main", 1000)
    UI.Gui = gui

    local function viewport()
        return screenSizeOf(gui)
    end

    -- ------------------------------------------------------------------ panel
    local panel = new("Frame", {
        Name = "Panel",
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        Size = UDim2.fromOffset(440, 560),
        Position = UDim2.fromOffset(40, 40),
        Visible = false,
        ZIndex = 10,
    }, gui)
    local userScale = new("UIScale", { Scale = 1 }, panel)

    local surface = new("CanvasGroup", {
        Name = "Surface",
        BackgroundColor3 = Theme.Canvas,
        BorderSizePixel = 0,
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(0.5, 0.5),
        Size = UDim2.fromScale(1, 1),
        GroupTransparency = 1,
    }, panel)
    local animScale = new("UIScale", { Scale = 0.94 }, surface)
    corner(surface, Radius.Panel)
    stroke(surface, Theme.Border, 1, 0)

    local aura = new("Frame", {
        Name = "AuraGlow",
        BackgroundColor3 = Theme.Primary,
        BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 150),
        ZIndex = 0,
    }, surface)
    new("UIGradient", {
        Rotation = 90,
        Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 0.9),
            NumberSequenceKeypoint.new(1, 1),
        }),
    }, aura)

    -- ----------------------------------------------------------------- header
    local header = new("Frame", {
        Name = "Header",
        BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 56),
    }, surface)

    local mark = new("Frame", {
        Position = UDim2.fromOffset(16, 13),
        Size = UDim2.fromOffset(30, 30),
        BackgroundColor3 = Theme.Primary,
        BorderSizePixel = 0,
    }, header)
    corner(mark, 10)
    label(mark, {
        Size = UDim2.fromScale(1, 1),
        Font = Theme.Bold,
        TextSize = 16,
        TextColor3 = Theme.OnPrimary,
        TextXAlignment = Enum.TextXAlignment.Center,
        Text = "A",
    })
    label(header, {
        Position = UDim2.fromOffset(56, 10),
        Size = UDim2.new(1, -240, 0, 20),
        Font = Theme.Bold,
        TextSize = 15,
        Text = "TEAM AKI",
    })
    label(header, {
        Position = UDim2.fromOffset(56, 29),
        Size = UDim2.new(1, -240, 0, 16),
        TextSize = 11,
        TextColor3 = Theme.TextMuted,
        Text = "Script Hub",
    })

    local function iconButton(rightOffset, drawIcon, onClick)
        local btn = new("TextButton", {
            AutoButtonColor = false,
            Text = "",
            AnchorPoint = Vector2.new(1, 0.5),
            Position = UDim2.new(1, rightOffset, 0.5, 0),
            Size = UDim2.fromOffset(38, 38),
            BackgroundColor3 = Theme.CardHigh,
            BorderSizePixel = 0,
        }, header)
        corner(btn, Radius.Control)
        bindInteractive(btn, btn, { Rest = Theme.CardHigh, Hover = Theme.ControlHover, Pressed = Theme.Control }, { Disabled = false })
        drawIcon(btn)
        btn.Activated:Connect(throttle(function()
            if not State.Unloaded then
                onClick()
            end
        end, 0.2))
        return btn
    end

    local function bar(parent, rotation, color)
        local f = new("Frame", {
            AnchorPoint = Vector2.new(0.5, 0.5),
            Position = UDim2.fromScale(0.5, 0.5),
            Size = UDim2.fromOffset(rotation == 0 and 12 or 16, 2),
            Rotation = rotation,
            BackgroundColor3 = color,
            BorderSizePixel = 0,
        }, parent)
        corner(f, 1)
        return f
    end

    UI.CloseBtn = iconButton(-12, function(btn)
        bar(btn, 45, Theme.TextActive)
        bar(btn, -45, Theme.TextActive)
    end, function()
        unloadHub()
    end)
    UI.MinBtn = iconButton(-56, function(btn)
        bar(btn, 0, Theme.Text)
    end, function()
        UI.SetPanelVisible(false)
    end)

    -- status badge (pill, auto width)
    local badge = new("Frame", {
        Name = "StatusBadge",
        AnchorPoint = Vector2.new(1, 0.5),
        Position = UDim2.new(1, -102, 0.5, 0),
        Size = UDim2.fromOffset(0, 28),
        AutomaticSize = Enum.AutomaticSize.X,
        BackgroundColor3 = Theme.Control,
        BorderSizePixel = 0,
    }, header)
    corner(badge, Radius.Pill)
    stroke(badge, Theme.Border, 1, 0)
    padding(badge, 10, 0, 10, 0)
    listLayout(badge, 6, Enum.FillDirection.Horizontal, Enum.HorizontalAlignment.Left, Enum.VerticalAlignment.Center)
    local badgeDot = new("Frame", {
        Size = UDim2.fromOffset(8, 8),
        BackgroundColor3 = Theme.TextMuted,
        BorderSizePixel = 0,
        LayoutOrder = 1,
    }, badge)
    corner(badgeDot, Radius.Pill)
    local badgeText = label(badge, {
        Size = UDim2.fromOffset(0, 28),
        AutomaticSize = Enum.AutomaticSize.X,
        Font = Theme.Medium,
        TextSize = 12,
        Text = "Starting",
        LayoutOrder = 2,
    })

    local function divider(y)
        return new("Frame", {
            Position = UDim2.fromOffset(0, y),
            Size = UDim2.new(1, 0, 0, 1),
            BackgroundColor3 = Theme.Border,
            BorderSizePixel = 0,
        }, surface)
    end
    divider(56)

    -- --------------------------------------------------------------- tab bar
    local TABS = {
        { Id = "Scripts", Label = "Scripts" },
        { Id = "Telemetry", Label = "Telemetry" },
        { Id = "Settings", Label = "Settings" },
    }
    local tabBar = new("Frame", {
        Name = "Tabs",
        Position = UDim2.fromOffset(0, 57),
        Size = UDim2.new(1, 0, 0, 46),
        BackgroundTransparency = 1,
    }, surface)
    local indicator = new("Frame", {
        Size = UDim2.new(1 / #TABS, -28, 0, 3),
        Position = UDim2.new(0, 14, 1, -3),
        BackgroundColor3 = Theme.Primary,
        BorderSizePixel = 0,
        ZIndex = 3,
    }, tabBar)
    corner(indicator, Radius.Pill)
    divider(103)

    local content = new("Frame", {
        Name = "Content",
        Position = UDim2.fromOffset(0, 104),
        Size = UDim2.new(1, 0, 1, -104),
        BackgroundTransparency = 1,
        ClipsDescendants = true,
    }, surface)

    local function newPage(name)
        return new("Frame", {
            Name = name,
            BackgroundTransparency = 1,
            Size = UDim2.fromScale(1, 1),
            Visible = false,
        }, content)
    end
    local function newScroller(parent, position, size)
        local sf = new("ScrollingFrame", {
            BackgroundTransparency = 1,
            BorderSizePixel = 0,
            Position = position or UDim2.fromScale(0, 0),
            Size = size or UDim2.fromScale(1, 1),
            CanvasSize = UDim2.new(),
            AutomaticCanvasSize = Enum.AutomaticSize.Y,
            ScrollingDirection = Enum.ScrollingDirection.Y,
            ScrollBarThickness = 3,
            ScrollBarImageColor3 = Theme.Primary,
            ScrollBarImageTransparency = 0.35,
            ElasticBehavior = Enum.ElasticBehavior.Never,
        }, parent)
        padding(sf, 14, 12, 14, 18)
        listLayout(sf, 10)
        return sf
    end

    local pages = {
        Scripts = newPage("ScriptsPage"),
        Telemetry = newPage("TelemetryPage"),
        Settings = newPage("SettingsPage"),
    }
    local tabButtons = {}
    local activeTab = nil

    function UI.SelectTab(id)
        if State.Unloaded or id == activeTab or not pages[id] then
            return
        end
        local previous = activeTab
        activeTab = id
        if previous then
            pages[previous].Visible = false
        end
        local page = pages[id]
        page.Position = UDim2.fromOffset(0, 10)
        page.Visible = true
        tween(page, Motion.Medium, { Position = UDim2.fromOffset(0, 0) })
        for index, tab in ipairs(TABS) do
            tween(tabButtons[tab.Id], Motion.Medium, { TextColor3 = tab.Id == id and Theme.TextActive or Theme.TextMuted })
            if tab.Id == id then
                tween(indicator, Motion.Slow, { Position = UDim2.new((index - 1) / #TABS, 14, 1, -3) })
            end
        end
        if id == "Telemetry" and UI.Graph then
            UI.Graph:Render()
        end
    end

    for index, tab in ipairs(TABS) do
        local btn = new("TextButton", {
            AutoButtonColor = false,
            BackgroundTransparency = 1,
            Text = tab.Label,
            Font = Theme.Medium,
            TextSize = 14,
            TextColor3 = Theme.TextMuted,
            Position = UDim2.new((index - 1) / #TABS, 0, 0, 0),
            Size = UDim2.new(1 / #TABS, 0, 1, 0),
        }, tabBar)
        tabButtons[tab.Id] = btn
        btn.Activated:Connect(throttle(function()
            UI.SelectTab(tab.Id)
        end, 0.1))
    end

    -- ----------------------------------------------------------------- toast
    local toast = new("Frame", {
        Name = "Snackbar",
        AnchorPoint = Vector2.new(0.5, 1),
        Position = UDim2.new(0.5, 0, 1, 70),
        Size = UDim2.new(1, -28, 0, 46),
        BackgroundColor3 = Theme.CardHigh,
        BorderSizePixel = 0,
        ZIndex = 40,
    }, surface)
    corner(toast, Radius.Control)
    local toastStroke = stroke(toast, Theme.Border, 1, 0)
    local toastText = label(toast, {
        Position = UDim2.fromOffset(14, 0),
        Size = UDim2.new(1, -28, 1, 0),
        TextSize = 13,
        TextTruncate = Enum.TextTruncate.AtEnd,
        ZIndex = 41,
    })
    local toastToken = 0
    local KIND_COLOR = { ok = Theme.Ok, info = Theme.TextActive, warn = Theme.Warn, error = Theme.Primary }

    function UI.Toast(text, kind)
        if State.Unloaded then
            return
        end
        toastToken += 1
        local token = toastToken
        toastText.Text = text
        toastStroke.Color = KIND_COLOR[kind or "info"] or Theme.Border
        tween(toast, Motion.Medium, { Position = UDim2.new(0.5, 0, 1, -14) })
        task.delay(2.8, function()
            if token == toastToken and not State.Unloaded then
                tween(toast, Motion.Medium, { Position = UDim2.new(0.5, 0, 1, 70) })
            end
        end)
    end

    -- ---------------------------------------------------------- status system
    UI.StatusDetail = nil -- assigned by the Scripts page
    local busyDotPulse = false

    function UI.SetStatus(kind, badgeLabel, detail)
        if State.Unloaded then
            return
        end
        local color = (kind == "ok" and Theme.Ok) or (kind == "warn" and Theme.Warn) or (kind == "error" and Theme.Primary) or Theme.TextActive
        badgeDot.BackgroundColor3 = color
        badgeText.Text = badgeLabel
        if UI.StatusDetail then
            UI.StatusDetail.Text = detail or badgeLabel
            UI.StatusDetail.TextColor3 = (kind == "error" and Theme.TextActive) or (kind == "warn" and Theme.Warn) or Theme.TextMuted
        end
    end

    Ticker[function()
        if State.Busy then
            busyDotPulse = true
            badgeDot.BackgroundTransparency = Motion.Reduced and 0.35 or (0.5 - 0.5 * math.sin(os.clock() * 7))
        elseif busyDotPulse then
            busyDotPulse = false
            badgeDot.BackgroundTransparency = 0
        end
    end] = true

    -- ----------------------------------------------------------- scripts page
    local scriptsPage = pages.Scripts
    local toolbar = new("Frame", {
        Position = UDim2.fromOffset(14, 12),
        Size = UDim2.new(1, -28, 0, 42),
        BackgroundTransparency = 1,
    }, scriptsPage)

    local searchBox = new("Frame", {
        Size = UDim2.new(1, -98, 1, 0),
        BackgroundColor3 = Theme.Control,
        BorderSizePixel = 0,
    }, toolbar)
    corner(searchBox, Radius.Control)
    local searchStroke = stroke(searchBox, Theme.Border, 1, 0)
    local search = new("TextBox", {
        BackgroundTransparency = 1,
        Position = UDim2.fromOffset(14, 0),
        Size = UDim2.new(1, -28, 1, 0),
        Font = Theme.Medium,
        TextSize = 14,
        TextColor3 = Theme.Text,
        PlaceholderText = "Search scripts",
        PlaceholderColor3 = Theme.TextMuted,
        Text = "",
        TextXAlignment = Enum.TextXAlignment.Left,
        ClearTextOnFocus = false,
    }, searchBox)
    search.Focused:Connect(function()
        tween(searchStroke, Motion.Fast, { Color = Theme.Primary })
        tween(searchBox, Motion.Fast, { BackgroundColor3 = Theme.ControlHover })
    end)
    search.FocusLost:Connect(function()
        tween(searchStroke, Motion.Fast, { Color = Theme.Border })
        tween(searchBox, Motion.Fast, { BackgroundColor3 = Theme.Control })
    end)

    UI.RefreshBtn = C.Button(toolbar, {
        Name = "Refresh",
        Text = "Refresh",
        Style = "tonal",
        Size = UDim2.new(0, 88, 1, 0),
        OnClick = function()
            UI.RequestRefresh()
        end,
    })
    UI.RefreshBtn.Instance.AnchorPoint = Vector2.new(1, 0)
    UI.RefreshBtn.Instance.Position = UDim2.new(1, 0, 0, 0)

    local statusRow = new("Frame", {
        Position = UDim2.fromOffset(14, 60),
        Size = UDim2.new(1, -28, 0, 20),
        BackgroundTransparency = 1,
    }, scriptsPage)
    UI.StatusDetail = label(statusRow, {
        Size = UDim2.new(1, -90, 1, 0),
        TextSize = 12,
        TextColor3 = Theme.TextMuted,
        TextTruncate = Enum.TextTruncate.AtEnd,
        Text = "Starting...",
    })
    UI.CountLabel = label(statusRow, {
        AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, 0, 0, 0),
        Size = UDim2.fromOffset(86, 20),
        Font = Theme.Mono,
        TextSize = 12,
        TextColor3 = Theme.TextActive,
        TextXAlignment = Enum.TextXAlignment.Right,
        Text = "0 scripts",
    })

    local listScroller = newScroller(scriptsPage, UDim2.fromOffset(0, 86), UDim2.new(1, 0, 1, -86))
    UI.ListScroller = listScroller
    local emptyLabel = label(scriptsPage, {
        Position = UDim2.fromOffset(14, 120),
        Size = UDim2.new(1, -28, 0, 60),
        TextXAlignment = Enum.TextXAlignment.Center,
        TextColor3 = Theme.TextMuted,
        TextSize = 13,
        TextWrapped = true,
        Text = "",
        Visible = false,
    })

    local rows = {} -- array of { Item, Frame, Run, Armed, Token }

    local function sortedItems()
        local list = table.clone(State.Items)
        local mode = Settings.Sort
        table.sort(list, function(a, b)
            local an, bn = string.lower(a.Name), string.lower(b.Name)
            if mode == "Name (Z-A)" then
                return an > bn
            elseif mode == "Size (large first)" then
                local as, bs = a.Size or -1, b.Size or -1
                if as ~= bs then
                    return as > bs
                end
            elseif mode == "Size (small first)" then
                local as, bs = a.Size or math.huge, b.Size or math.huge
                if as ~= bs then
                    return as < bs
                end
            end
            return an < bn
        end)
        return list
    end

    function UI.ApplyFilter()
        if State.Unloaded then
            return
        end
        local query = string.lower(search.Text)
        local order = {}
        for position, item in ipairs(sortedItems()) do
            order[item] = position
        end
        local visible = 0
        for _, row in ipairs(rows) do
            row.Frame.LayoutOrder = order[row.Item] or 0
            local match = query == "" or string.find(string.lower(row.Item.Name), query, 1, true) ~= nil
            row.Frame.Visible = match
            if match then
                visible += 1
            end
        end
        if #rows == 0 then
            emptyLabel.Text = State.Fetched and "No Lua scripts found in the repository." or "No scripts loaded yet."
            emptyLabel.Visible = true
        elseif visible == 0 then
            emptyLabel.Text = "No scripts match \"" .. search.Text .. "\"."
            emptyLabel.Visible = true
        else
            emptyLabel.Visible = false
        end
        UI.CountLabel.Text = query == "" and (tostring(#rows) .. (#rows == 1 and " script" or " scripts"))
            or (tostring(visible) .. "/" .. tostring(#rows))
    end
    search:GetPropertyChangedSignal("Text"):Connect(UI.ApplyFilter)

    function UI.SetBusy(on)
        State.Busy = on
        UI.RefreshBtn:SetEnabled(not on)
        for _, row in ipairs(rows) do
            row.Run:SetEnabled(not on)
        end
    end

    local function disarm(row)
        row.Armed = false
        row.Token += 1
        row.Run:SetText("Run")
        row.Run:SetStyle("filled")
    end

    local function createRow(item)
        local frame = new("Frame", {
            Name = "Row_" .. item.Name,
            BackgroundColor3 = Theme.CardHigh,
            BorderSizePixel = 0,
            Size = UDim2.new(1, 0, 0, 64),
        }, listScroller)
        corner(frame, Radius.Card)
        stroke(frame, Theme.Border, 1, 0)

        local avatar = new("Frame", {
            AnchorPoint = Vector2.new(0, 0.5),
            Position = UDim2.new(0, 12, 0.5, 0),
            Size = UDim2.fromOffset(38, 38),
            BackgroundColor3 = Theme.AuraTint,
            BorderSizePixel = 0,
        }, frame)
        corner(avatar, Radius.Pill)
        stroke(avatar, Theme.Primary, 1, 0.65)
        label(avatar, {
            Size = UDim2.fromScale(1, 1),
            Font = Theme.Bold,
            TextSize = 15,
            TextColor3 = Theme.TextActive,
            TextXAlignment = Enum.TextXAlignment.Center,
            Text = string.upper(string.sub(item.Name, 1, 1)),
        })
        label(frame, {
            Position = UDim2.fromOffset(60, 11),
            Size = UDim2.new(1, -150, 0, 22),
            Font = Theme.Medium,
            TextSize = 14,
            TextTruncate = Enum.TextTruncate.AtEnd,
            Text = item.Name,
        })
        label(frame, {
            Position = UDim2.fromOffset(60, 33),
            Size = UDim2.new(1, -150, 0, 18),
            TextSize = 11,
            TextColor3 = Theme.TextMuted,
            TextTruncate = Enum.TextTruncate.AtEnd,
            Text = "Lua  -  " .. fmtSize(item.Size),
        })

        local row = { Item = item, Frame = frame, Armed = false, Token = 0 }
        row.Run = C.Button(frame, {
            Name = "Run",
            Text = "Run",
            Style = "filled",
            Size = UDim2.fromOffset(76, 38),
            OnClick = function()
                if State.Busy then
                    return
                end
                if not row.Armed then
                    row.Armed = true
                    row.Token += 1
                    local token = row.Token
                    row.Run:SetText("Confirm?")
                    row.Run:SetStyle("tonal")
                    task.delay(2.5, function()
                        if not State.Unloaded and row.Token == token and row.Armed then
                            disarm(row)
                        end
                    end)
                    return
                end
                disarm(row)
                UI.RunItem(item)
            end,
        })
        row.Run.Instance.AnchorPoint = Vector2.new(1, 0.5)
        row.Run.Instance.Position = UDim2.new(1, -12, 0.5, 0)
        row.Run:SetEnabled(not State.Busy)

        frame.MouseEnter:Connect(function()
            tween(frame, Motion.Fast, { BackgroundColor3 = Theme.ControlHover })
        end)
        frame.MouseLeave:Connect(function()
            tween(frame, Motion.Fast, { BackgroundColor3 = Theme.CardHigh })
        end)
        rows[#rows + 1] = row
    end

    function UI.Populate(items)
        for _, row in ipairs(rows) do
            row.Frame:Destroy()
        end
        table.clear(rows)
        State.Items = items
        for _, item in ipairs(items) do
            createRow(item)
        end
        listScroller.CanvasPosition = Vector2.new(0, 0)
        UI.ApplyFilter()
    end

    -- ---------------------------------------------------------- telemetry page
    local telePage = pages.Telemetry
    local teleScroller = newScroller(telePage)

    local graphCard = C.Card(teleScroller, { Name = "GraphCard", LayoutOrder = 1, Gap = 10 })

    local graphHead = new("Frame", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 46),
        LayoutOrder = 1,
    }, graphCard)
    local metricCaption = label(graphHead, {
        Size = UDim2.new(1, -90, 0, 16),
        TextSize = 11,
        TextColor3 = Theme.TextMuted,
        Text = "FRAMES PER SECOND",
    })
    local metricValue = label(graphHead, {
        Position = UDim2.fromOffset(0, 16),
        Size = UDim2.new(1, -90, 0, 30),
        Font = Theme.Bold,
        TextSize = 24,
        Text = "--",
    })
    local liveBadge = new("Frame", {
        AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, 0, 0, 4),
        Size = UDim2.fromOffset(74, 24),
        BackgroundColor3 = Theme.AuraTint,
        BorderSizePixel = 0,
    }, graphHead)
    corner(liveBadge, Radius.Pill)
    stroke(liveBadge, Theme.Primary, 1, 0.6)
    local liveDot = new("Frame", {
        AnchorPoint = Vector2.new(0, 0.5),
        Position = UDim2.new(0, 10, 0.5, 0),
        Size = UDim2.fromOffset(8, 8),
        BackgroundColor3 = Theme.Primary,
        BorderSizePixel = 0,
    }, liveBadge)
    corner(liveDot, Radius.Pill)
    local liveText = label(liveBadge, {
        Position = UDim2.fromOffset(24, 0),
        Size = UDim2.new(1, -28, 1, 0),
        Font = Theme.Bold,
        TextSize = 11,
        TextColor3 = Theme.TextActive,
        Text = "LIVE",
    })

    local function paintLive()
        local live = Settings.Telemetry
        liveText.Text = live and "LIVE" or "PAUSED"
        liveText.TextColor3 = live and Theme.TextActive or Theme.TextMuted
        liveDot.BackgroundColor3 = live and Theme.Primary or Theme.TextMuted
    end
    UI.PaintLive = paintLive
    Ticker[function()
        if Settings.Telemetry and not Motion.Reduced then
            liveDot.BackgroundTransparency = 0.45 - 0.45 * math.sin(os.clock() * 4)
        else
            liveDot.BackgroundTransparency = 0
        end
    end] = true

    local segmentOptions = {}
    for _, m in ipairs(Metrics) do
        segmentOptions[#segmentOptions + 1] = { Id = m.Id, Label = m.Short }
    end
    local initialMetric = Settings.Metric
    local metricKnown = false
    for _, m in ipairs(Metrics) do
        if m.Id == initialMetric then
            metricKnown = true
        end
    end
    if not metricKnown then
        initialMetric = Metrics[1].Id
        Settings.Metric = initialMetric
    end

    UI.MetricSwitch = C.Segmented(graphCard, {
        Name = "MetricSwitch",
        Options = segmentOptions,
        Value = initialMetric,
        LayoutOrder = 2,
        OnChanged = function(id)
            Settings.Metric = id
            saveSettings()
            UI.Graph:Select(id)
        end,
    })

    UI.Graph = Graph.new(graphCard, {
        Height = 156,
        Samples = Settings.History,
        LayoutOrder = 3,
        OnRender = function(stats, series)
            if not series then
                return
            end
            metricCaption.Text = string.upper(series.Label)
            if stats then
                metricValue.Text = fmtNumber(stats.Last, series.Decimals) .. series.Unit
                UI.StatAvg.Text = fmtNumber(stats.Avg, series.Decimals) .. series.Unit
                UI.StatMin.Text = fmtNumber(stats.Min, series.Decimals) .. series.Unit
                UI.StatMax.Text = fmtNumber(stats.Max, series.Decimals) .. series.Unit
            else
                metricValue.Text = "--"
                UI.StatAvg.Text, UI.StatMin.Text, UI.StatMax.Text = "--", "--", "--"
            end
        end,
    })
    for _, m in ipairs(Metrics) do
        UI.Graph:AddSeries(m.Id, m)
    end

    local statsRow = new("Frame", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 38),
        LayoutOrder = 4,
    }, graphCard)
    local function statCell(index, caption)
        local cell = new("Frame", {
            BackgroundTransparency = 1,
            Position = UDim2.new((index - 1) / 3, 0, 0, 0),
            Size = UDim2.new(1 / 3, 0, 1, 0),
        }, statsRow)
        label(cell, {
            Size = UDim2.new(1, 0, 0, 14),
            TextSize = 10,
            TextColor3 = Theme.TextMuted,
            Text = caption,
        })
        return label(cell, {
            Position = UDim2.fromOffset(0, 14),
            Size = UDim2.new(1, 0, 0, 22),
            Font = Theme.Mono,
            TextSize = 14,
            Text = "--",
        })
    end
    UI.StatAvg = statCell(1, "AVERAGE")
    UI.StatMin = statCell(2, "MINIMUM")
    UI.StatMax = statCell(3, "MAXIMUM")

    -- live script stats (real hub state)
    local grid = new("Frame", {
        Name = "StatGrid",
        BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        LayoutOrder = 2,
    }, teleScroller)
    new("UIGridLayout", {
        CellSize = UDim2.new(0.5, -5, 0, 66),
        CellPadding = UDim2.fromOffset(10, 10),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, grid)

    local function statCard(order, caption)
        local card = C.Card(grid, { Name = "Stat", LayoutOrder = order, Size = UDim2.new(1, 0, 1, 0), Color = Theme.CardHigh, Layout = false, Padding = false })
        label(card, {
            Position = UDim2.fromOffset(14, 10),
            Size = UDim2.new(1, -28, 0, 16),
            TextSize = 11,
            TextColor3 = Theme.TextMuted,
            Text = caption,
        })
        return label(card, {
            Position = UDim2.fromOffset(14, 30),
            Size = UDim2.new(1, -28, 0, 26),
            Font = Theme.Bold,
            TextSize = 17,
            TextTruncate = Enum.TextTruncate.AtEnd,
            Text = "--",
        })
    end
    UI.StatScripts = statCard(1, "SCRIPTS INDEXED")
    UI.StatFetch = statCard(2, "LAST FETCH")
    UI.StatSource = statCard(3, "SOURCE")
    UI.StatSession = statCard(4, "SESSION")

    function UI.UpdateScriptStats()
        UI.StatScripts.Text = tostring(#State.Items)
        UI.StatFetch.Text = Provider.LastFetchMs and string.format("%d ms", math.floor(Provider.LastFetchMs + 0.5)) or "cached"
        UI.StatSource.Text = Provider.LastSource or "--"
    end

    -- ------------------------------------------------------------ settings page
    local setPage = pages.Settings
    local setScroller = newScroller(setPage)
    local controls = {}

    C.Section(setScroller, "Display", 1)
    local displayCard = C.Card(setScroller, { LayoutOrder = 2, Gap = 4 })
    controls.UIScale = C.Slider(displayCard, {
        Label = "Interface scale",
        Min = 0.8, Max = 1.2, Step = 0.05, Value = Settings.UIScale,
        Format = function(v) return string.format("%d%%", math.floor(v * 100 + 0.5)) end,
        Scroller = setScroller,
        LayoutOrder = 1,
        OnCommit = function(v)
            Settings.UIScale = v
            saveSettings()
            UI.ApplyLayout()
        end,
    })
    controls.ReduceMotion = C.Switch(displayCard, {
        Label = "Reduce motion",
        Description = "Skip transitions and glow animation",
        Value = Settings.ReduceMotion,
        LayoutOrder = 2,
        OnChanged = function(v)
            Settings.ReduceMotion = v
            Motion.Reduced = v
            saveSettings()
        end,
    })

    C.Section(setScroller, "Telemetry", 3)
    local teleCard = C.Card(setScroller, { LayoutOrder = 4, Gap = 4 })
    controls.Telemetry = C.Switch(teleCard, {
        Label = "Live telemetry",
        Description = "Sample FPS, frame time, ping and memory",
        Value = Settings.Telemetry,
        LayoutOrder = 1,
        OnChanged = function(v)
            Settings.Telemetry = v
            saveSettings()
            paintLive()
            UI.Toast(v and "Telemetry resumed" or "Telemetry paused", "info")
        end,
    })
    controls.SampleInterval = C.Slider(teleCard, {
        Label = "Sample interval",
        Min = 0.25, Max = 2, Step = 0.25, Value = Settings.SampleInterval,
        Format = function(v) return string.format("%.2f s", v) end,
        Scroller = setScroller,
        LayoutOrder = 2,
        OnChanged = function(v)
            Settings.SampleInterval = v
            saveSettings()
        end,
    })
    controls.History = C.Slider(teleCard, {
        Label = "Graph history",
        Min = 20, Max = 90, Step = 10, Value = Settings.History,
        Format = function(v) return string.format("%d samples", v) end,
        Scroller = setScroller,
        LayoutOrder = 3,
        OnChanged = function(v)
            Settings.History = v
            saveSettings()
            UI.Graph:SetSamples(v)
        end,
    })

    C.Section(setScroller, "Scripts", 5)
    local scriptCard = C.Card(setScroller, { LayoutOrder = 6, Gap = 10 })
    controls.Sort = C.Dropdown(scriptCard, {
        Label = "Order",
        Options = SORT_OPTIONS,
        Value = Settings.Sort,
        LayoutOrder = 1,
        OnChanged = function(v)
            Settings.Sort = v
            saveSettings()
            UI.ApplyFilter()
        end,
    })
    C.Button(scriptCard, {
        Text = "Clear script cache",
        Style = "tonal",
        LayoutOrder = 2,
        OnClick = function()
            globalEnv.TEAM_AKI_HUB_CACHE = nil
            UI.Toast("Cache cleared - next refresh hits the network", "ok")
        end,
    })

    C.Section(setScroller, "Hub", 7)
    local hubCard = C.Card(setScroller, { LayoutOrder = 8, Gap = 10 })
    C.Button(hubCard, {
        Text = "Reset settings",
        Style = "outlined",
        LayoutOrder = 1,
        OnClick = function()
            controls.UIScale:Set(Defaults.UIScale, true)
            controls.ReduceMotion:Set(Defaults.ReduceMotion, true)
            controls.Telemetry:Set(Defaults.Telemetry, true)
            controls.SampleInterval:Set(Defaults.SampleInterval, true)
            controls.History:Set(Defaults.History, true)
            controls.Sort:Set(Defaults.Sort, true)
            for key, value in pairs(Defaults) do
                Settings[key] = value
            end
            Motion.Reduced = false
            UI.Graph:SetSamples(Settings.History)
            UI.MetricSwitch:Set(Settings.Metric)
            UI.Graph:Select(Settings.Metric)
            paintLive()
            UI.ApplyFilter()
            UI.ApplyLayout()
            saveSettings()
            UI.Toast("Settings restored to defaults", "ok")
        end,
    })
    C.Button(hubCard, {
        Text = "Unload hub",
        Style = "filled",
        LayoutOrder = 2,
        OnClick = function()
            unloadHub()
        end,
    })

    -- ----------------------------------------------------- floating toggle pill
    local pill = new("TextButton", {
        Name = "FloatingToggle",
        AutoButtonColor = false,
        Text = "",
        BackgroundColor3 = Theme.CardHigh,
        BorderSizePixel = 0,
        Size = UDim2.fromOffset(112, 44),
        Position = UDim2.fromOffset(16, 120),
        Visible = false,
        ZIndex = 50,
    }, gui)
    corner(pill, Radius.Pill)
    local pillStroke = stroke(pill, Theme.Primary, 1.5, 0.55)
    local pillGlow = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromOffset(26, 22),
        Size = UDim2.fromOffset(26, 26),
        BackgroundColor3 = Theme.Primary,
        BackgroundTransparency = 0.85,
        BorderSizePixel = 0,
        ZIndex = 51,
    }, pill)
    corner(pillGlow, Radius.Pill)
    local pillDot = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromOffset(26, 22),
        Size = UDim2.fromOffset(10, 10),
        BackgroundColor3 = Theme.Primary,
        BorderSizePixel = 0,
        ZIndex = 52,
    }, pill)
    corner(pillDot, Radius.Pill)
    label(pill, {
        Position = UDim2.fromOffset(46, 0),
        Size = UDim2.new(1, -56, 1, 0),
        Font = Theme.Bold,
        TextSize = 14,
        Text = "AKI HUB",
        ZIndex = 52,
    })
    UI.Pill = pill

    local function paintPill(open)
        tween(pill, Motion.Medium, { BackgroundColor3 = open and Theme.AuraTint or Theme.CardHigh })
        tween(pillStroke, Motion.Medium, { Transparency = open and 0.1 or 0.55 })
        tween(pillGlow, Motion.Medium, { BackgroundTransparency = open and 0.7 or 0.88 })
    end
    paintPill(false)
    Ticker[function()
        if State.PanelVisible and not Motion.Reduced then
            pillGlow.BackgroundTransparency = 0.78 + 0.1 * math.sin(os.clock() * 3)
        end
    end] = true

    -- ------------------------------------------------- layout, clamp, open/close
    local panelPos = Vector2.new(40, 40)
    local pillPos = Vector2.new(16, 120)
    local PILL_SIZE = Vector2.new(112, 44)

    local function clampPosition(pos, size)
        local vp = viewport()
        local maxX = math.max(vp.X - size.X - 8, 8)
        local maxY = math.max(vp.Y - size.Y - 8, 8)
        return Vector2.new(math.clamp(pos.X, 8, maxX), math.clamp(pos.Y, 8, maxY))
    end

    local function panelVisualSize()
        local logical = panel.Size
        return Vector2.new(logical.X.Offset * userScale.Scale, logical.Y.Offset * userScale.Scale)
    end

    function UI.ApplyLayout()
        if State.Unloaded then
            return
        end
        local vp = viewport()
        local s = Settings.UIScale
        local w = math.clamp(vp.X / s - 20, 300, 440)
        local h = math.clamp(vp.Y / s - 20, 340, 580)
        local fit = math.min(1, vp.X / (w * s), vp.Y / (h * s))
        userScale.Scale = s * fit
        panel.Size = UDim2.fromOffset(w, h)
        badgeText.Visible = w >= 380
        panelPos = clampPosition(panelPos, panelVisualSize())
        panel.Position = UDim2.fromOffset(panelPos.X, panelPos.Y)
        pillPos = clampPosition(pillPos, PILL_SIZE)
        pill.Position = UDim2.fromOffset(pillPos.X, pillPos.Y)
        UI.Graph:Render()
    end
    addConnection(gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
        UI.ApplyLayout()
    end))

    local panelToken = 0
    function UI.SetPanelVisible(visible)
        if State.Unloaded or State.PanelVisible == visible then
            return
        end
        State.PanelVisible = visible
        panelToken += 1
        local token = panelToken
        paintPill(visible)
        if visible then
            panel.Visible = true
            UI.ApplyLayout()
            tween(surface, Motion.Slow, { GroupTransparency = 0 })
            tween(animScale, Motion.Slow, { Scale = 1 })
            UI.Graph:Render()
        else
            tween(surface, Motion.Medium, { GroupTransparency = 1 })
            tween(animScale, Motion.Medium, { Scale = 0.94 })
            task.delay(Motion.Medium + 0.03, function()
                if not State.Unloaded and token == panelToken then
                    panel.Visible = false
                end
            end)
        end
    end

    makeDraggable(header, panel, {
        Threshold = 4,
        Clamp = function(p)
            panelPos = clampPosition(p, panelVisualSize())
            return panelPos
        end,
    })
    makeDraggable(pill, pill, {
        Threshold = 8,
        Clamp = function(p)
            pillPos = clampPosition(p, PILL_SIZE)
            return pillPos
        end,
        OnTap = function()
            UI.SetPanelVisible(not State.PanelVisible)
        end,
    })

    -- initial placement: panel centered, pill at left edge
    local vp = viewport()
    pillPos = Vector2.new(16, math.floor(vp.Y * 0.35))
    UI.ApplyLayout()
    local ps = panelVisualSize()
    panelPos = Vector2.new(math.floor((vp.X - ps.X) / 2), math.floor((vp.Y - ps.Y) / 2))
    UI.ApplyLayout()

    Motion.Reduced = Settings.ReduceMotion
    paintLive()
    UI.SelectTab("Scripts")
end

-- ============================================================================
-- [14] REAL TELEMETRY SAMPLER
-- ============================================================================
local function detectMetrics()
    table.insert(Metrics, { Id = "FPS", Short = "FPS", Label = "Frames per second", Unit = "", Decimals = 0, ZeroBased = true })
    table.insert(Metrics, { Id = "FrameTime", Short = "Frame", Label = "Frame time", Unit = " ms", Decimals = 1, ZeroBased = true })

    local pingItem = nil
    pcall(function()
        pingItem = StatsService.Network.ServerStatsItem["Data Ping"]
    end)
    if pingItem then
        local ok, v = pcall(function()
            return pingItem:GetValue()
        end)
        if ok and type(v) == "number" then
            table.insert(Metrics, { Id = "Ping", Short = "Ping", Label = "Network ping", Unit = " ms", Decimals = 0, ZeroBased = true })
            Telemetry.PingItem = pingItem
        end
    end

    local okMem, mem = pcall(function()
        return StatsService:GetTotalMemoryUsageMb()
    end)
    if okMem and type(mem) == "number" then
        table.insert(Metrics, { Id = "Memory", Short = "Memory", Label = "Client memory", Unit = " MB", Decimals = 0, ZeroBased = false })
        Telemetry.HasMemory = true
    end
end

local function startRuntime()
    Telemetry.Acc, Telemetry.Frames, Telemetry.Started = 0, 0, os.clock()
    addConnection(RunService.Heartbeat:Connect(function(dt)
        for fn in pairs(Ticker) do
            fn(dt)
        end

        Telemetry.Acc += dt
        Telemetry.Frames += 1
        if Telemetry.Acc < Settings.SampleInterval then
            return
        end
        local acc, frames = Telemetry.Acc, Telemetry.Frames
        Telemetry.Acc, Telemetry.Frames = 0, 0

        local elapsed = os.clock() - Telemetry.Started
        UI.StatSession.Text = string.format("%02d:%02d", math.floor(elapsed / 60), math.floor(elapsed % 60))

        if not Settings.Telemetry then
            return
        end
        local graph = UI.Graph
        graph:Push("FPS", frames / acc)
        graph:Push("FrameTime", acc / frames * 1000)
        if Telemetry.PingItem then
            local ok, v = pcall(function()
                return Telemetry.PingItem:GetValue()
            end)
            if ok then
                graph:Push("Ping", v)
            end
        end
        if Telemetry.HasMemory then
            local ok, v = pcall(function()
                return StatsService:GetTotalMemoryUsageMb()
            end)
            if ok then
                graph:Push("Memory", v)
            end
        end
    end))
end

-- ============================================================================
-- [15] SCRIPT LIST FLOW + UI <-> PROVIDER WIRING
-- ============================================================================
local function fetchScriptList(force, onStage)
    if State.Busy or State.Unloaded then
        return false
    end
    if force and State.LastFetchEnd > 0 and (os.clock() - State.LastFetchEnd) < CONFIG.RefreshCooldown then
        UI.Toast("Just refreshed - give it a few seconds", "info")
        return false
    end

    UI.SetBusy(true)
    UI.SetStatus("info", "Working", "Fetching script list...")
    if onStage then
        onStage(0.6, "Fetching repository contents...")
    end

    local items, via, ms = Provider.List(force, function(src)
        UI.SetStatus("info", "Working", "Fetching via " .. src.Label .. "...")
    end)
    if State.Unloaded then
        return false
    end
    State.LastFetchEnd = os.clock()

    if not items then
        local failure = via
        UI.SetBusy(false)
        local rate = failure and failure.Kind == "rate"
        UI.SetStatus(rate and "warn" or "error", rate and "Rate limited" or "Error",
            (failure and failure.Message) or "Couldn't load the script list")
        UI.ApplyFilter()
        UI.Toast((failure and failure.Message) or "Couldn't load the script list", rate and "warn" or "error")
        return false
    end

    State.Fetched = true
    Provider.LastFetchMs, Provider.LastSource = ms, via
    UI.Populate(items)
    UI.UpdateScriptStats()
    UI.SetBusy(false)
    if #items > 0 then
        UI.SetStatus("ok", "Ready", "Loaded via " .. via .. " - tap Run, then confirm")
    else
        UI.SetStatus("warn", "Empty", "No Lua scripts found in the repository")
    end
    if onStage then
        onStage(0.9, "Ready - " .. tostring(#items) .. " script(s)")
    end
    return true
end

function UI.RequestRefresh()
    if State.Busy or State.Unloaded then
        return
    end
    spawnTracked(function()
        fetchScriptList(true, nil)
    end)
end

function UI.RunItem(item)
    if State.Busy or State.Unloaded then
        return
    end
    UI.SetBusy(true)
    Provider.Run(item, function(kind, badgeLabel, detail, finished)
        if State.Unloaded then
            return
        end
        UI.SetStatus(kind, badgeLabel, detail)
        if finished then
            UI.SetBusy(false)
            UI.Toast(detail, kind)
        end
    end)
end

-- ============================================================================
-- [16] STARTUP LOADER (PROGRESS IS DRIVEN BY THE REAL INIT STAGES)
-- ============================================================================
local function buildLoader()
    local loaderGui = newScreenGui("M3HUB_Loader", 1050)

    local card = new("Frame", {
        Name = "LoaderCard",
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(0.5, 0.5),
        Size = UDim2.fromOffset(340, 168),
        BackgroundColor3 = Theme.Card,
        BorderSizePixel = 0,
    }, loaderGui)
    corner(card, Radius.Panel)
    stroke(card, Theme.Border, 1, 0)
    local cardScale = new("UIScale", { Scale = 0.94 }, card)
    local function fitScale()
        local vp = screenSizeOf(loaderGui)
        return math.min(1, math.max(vp.X - 24, 100) / 340, math.max(vp.Y - 24, 100) / 168)
    end
    tween(cardScale, Motion.Slow, { Scale = fitScale() })
    addConnection(loaderGui:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
        cardScale.Scale = fitScale()
    end))

    -- spinning aura ring: stroke gradient rotated every frame
    local ring = new("Frame", {
        Position = UDim2.fromOffset(22, 22),
        Size = UDim2.fromOffset(40, 40),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
    }, card)
    corner(ring, Radius.Pill)
    local ringStroke = stroke(ring, Theme.Primary, 4, 0)
    local ringGradient = new("UIGradient", {
        Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 1),
            NumberSequenceKeypoint.new(0.2, 1),
            NumberSequenceKeypoint.new(0.8, 0),
            NumberSequenceKeypoint.new(1, 0),
        }),
    }, ringStroke)
    local ringTick = function()
        ringGradient.Rotation = (os.clock() * 360) % 360
    end
    Ticker[ringTick] = true

    label(card, {
        Position = UDim2.fromOffset(76, 20),
        Size = UDim2.new(1, -98, 0, 24),
        Font = Theme.Bold,
        TextSize = 18,
        Text = "TEAM AKI",
    })
    label(card, {
        Position = UDim2.fromOffset(76, 44),
        Size = UDim2.new(1, -98, 0, 18),
        TextSize = 12,
        TextColor3 = Theme.TextActive,
        Text = "Script Hub  -  initializing",
    })

    local stageLabel = label(card, {
        Position = UDim2.fromOffset(22, 90),
        Size = UDim2.new(1, -90, 0, 18),
        TextSize = 12,
        TextColor3 = Theme.TextMuted,
        TextTruncate = Enum.TextTruncate.AtEnd,
        Text = "Starting...",
    })
    local percentLabel = label(card, {
        AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, -22, 0, 90),
        Size = UDim2.fromOffset(56, 18),
        Font = Theme.Mono,
        TextSize = 12,
        TextXAlignment = Enum.TextXAlignment.Right,
        Text = "0%",
    })

    local track = new("Frame", {
        Position = UDim2.new(0, 22, 0, 122),
        Size = UDim2.new(1, -44, 0, 8),
        BackgroundColor3 = Theme.TrackOff,
        BorderSizePixel = 0,
    }, card)
    corner(track, Radius.Pill)
    local fill = new("Frame", {
        Size = UDim2.fromScale(0, 1),
        BackgroundColor3 = Theme.Primary,
        BorderSizePixel = 0,
    }, track)
    corner(fill, Radius.Pill)

    return {
        Set = function(ratio, text)
            if State.Unloaded then
                return
            end
            stageLabel.Text = text
            percentLabel.Text = string.format("%d%%", math.floor(ratio * 100 + 0.5))
            tween(fill, Motion.Medium, { Size = UDim2.fromScale(math.clamp(ratio, 0, 1), 1) })
        end,
        Fail = function(text)
            if State.Unloaded then
                return
            end
            stageLabel.Text = text
            stageLabel.TextColor3 = Theme.TextActive
            fill.BackgroundColor3 = Theme.PrimaryPressed
        end,
        Close = function()
            if State.Unloaded then
                return
            end
            tween(cardScale, Motion.Medium, { Scale = 0.9 })
            tween(card, Motion.Medium, { BackgroundTransparency = 1 })
            task.wait(Motion.Medium + 0.03)
            Ticker[ringTick] = nil
            pcall(function()
                loaderGui:Destroy()
            end)
        end,
    }
end

-- ============================================================================
-- [17] STARTUP
-- ============================================================================
Motion.Reduced = false
sweepTempFiles()

spawnTracked(function()
    local loader = buildLoader()
    -- the loader's ring is driven by Ticker, which runs from the Heartbeat started in startRuntime();
    -- start a minimal early heartbeat so the spinner moves during the first stages
    local earlyTick = RunService.Heartbeat:Connect(function(dt)
        for fn in pairs(Ticker) do
            fn(dt)
        end
    end)
    addConnection(earlyTick)

    local okAll, err = pcall(function()
        loader.Set(0.1, "Loading preferences...")
        loadSettings()
        Motion.Reduced = Settings.ReduceMotion
        task.wait()

        loader.Set(0.25, "Detecting telemetry sources...")
        detectMetrics()
        task.wait()

        loader.Set(0.4, "Building interface...")
        buildInterface()
        task.wait()

        loader.Set(0.55, "Starting live telemetry...")
        earlyTick:Disconnect() -- the main runtime loop takes over from here
        startRuntime()
        task.wait()

        fetchScriptList(false, function(ratio, text)
            loader.Set(ratio, text)
        end)
    end)

    if State.Unloaded then
        return
    end
    if not okAll then
        warn("[TEAM AKI - HUB] startup failed: " .. tostring(err))
        loader.Fail("Startup failed: " .. string.sub(tostring(err), 1, 70))
        task.wait(3)
        unloadHub()
        return
    end

    loader.Set(1, "Ready")
    task.wait(0.25)
    loader.Close()

    if not State.Unloaded then
        UI.Pill.Visible = true
        UI.SetPanelVisible(true)
    end
end)
