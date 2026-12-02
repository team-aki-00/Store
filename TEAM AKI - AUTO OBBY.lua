--[[
    ============================================================================
      TEAM AKI - AUTO OBBY   (v4 - solid fly + bug-fix pass)
      Executors : Delta, Arceus X, Fluxus, Krnl & Universal Luau Executors

      WHAT CHANGED in v4
        * Flight is SOLID: every move is swept against the map and slides along walls and
          floors, so you can no longer tunnel through geometry.  Noclip is opt-in
          (Utils > Fly Noclip) and applies to ALL flying.  Fly-to climbs over obstacles and
          only ghosts through when it is truly blocked.
        * Flight velocity is smoothed and always zeroed when flight ends (no more fling).
        * Free fly: correct camera-relative direction, PC keys (Space = up, Shift/Ctrl = down).
        * Runner: fixed busy-flag corruption after Stop / rapid taps, cleanup after errors.

      WHAT CHANGED in v3 (vs v2)
        * ONE fly engine (LinearVelocity) is shared by Free Fly, Fly-to-checkpoint,
          Fly-to-point and Routes.  No more PlatformStand / Physics-state ragdoll,
          no more per-frame CFrame spam.
        * ONE runner is shared by Auto TP, Auto Fly and Routes.
        * ONE noclip manager that caches the character parts (no GetDescendants
          every frame).
        * ONE Heartbeat connection for flight / utilities / FPS stats / UI refresh.
        * No periodic workspace rescans, no O(n^2) sorting on huge maps, far fewer
          GUI instances, only ONE global listener for every button / slider.

      MY POINTS (Points tab)  -  every point is fully configurable:
        MODE   TP or FLY for that point            SPEED  fly speed (blank = global)
        DELAY  seconds to wait after it (blank = global)
        ON/OFF skip a point without deleting it    UP/DN  change the route order
        SET    move the point to where you stand   TP/FLY buttons test it instantly
        Route Mode AUTO = each point uses its own mode, TP / FLY = force all points.
        IMPORT turns the detected checkpoints into points so you can edit them.
    ============================================================================
]]

if not game:IsLoaded() then
    pcall(function()
        game.Loaded:Wait()
    end)
end

-- ============================================================================
-- [1] CLEANUP, SERVICES & HELPERS
-- ============================================================================
local env = (type(getgenv) == "function" and getgenv()) or _G
if type(env.TEAM_AKI_OBBY_UNLOAD) == "function" then
    pcall(env.TEAM_AKI_OBBY_UNLOAD)
end

local Conns = {}
local function addConn(c)
    Conns[#Conns + 1] = c
    return c
end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")
local Lighting = game:GetService("Lighting")
local HttpService = game:GetService("HttpService")
local CollectionService = game:GetService("CollectionService")
local StatsService = nil
pcall(function()
    StatsService = game:GetService("Stats")
end)
local CoreGui = nil
pcall(function()
    CoreGui = game:GetService("CoreGui")
    local _ = CoreGui.Name
end)

local LocalPlayer = Players.LocalPlayer
while not LocalPlayer do
    Players.PlayerAdded:Wait()
    LocalPlayer = Players.LocalPlayer
end

local State = { Unloaded = false, Status = "Idle" }
local UI = {}
UI.syncAll = function() end
UI.markListDirty = function() end
UI.markState = function() end
UI.refreshFlyPad = function() end
UI.refreshHud = function() end

local function guiParents(wait)
    local t = {}
    if type(gethui) == "function" then
        local ok, h = pcall(gethui)
        if ok and typeof(h) == "Instance" then
            t[#t + 1] = h
        end
    end
    if CoreGui then
        t[#t + 1] = CoreGui
    end
    local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if not pg and wait then
        pg = LocalPlayer:WaitForChild("PlayerGui", 5)
    end
    if pg then
        t[#t + 1] = pg
    end
    return t
end

local function mountGui(gui)
    pcall(function()
        gui:SetAttribute("_obbyTag", true)
    end)
    if type(syn) == "table" and type(syn.protect_gui) == "function" then
        pcall(syn.protect_gui, gui)
    end
    for _, parent in ipairs(guiParents(true)) do
        local ok = pcall(function()
            gui.Parent = parent
        end)
        if ok and gui.Parent ~= nil then
            return true
        end
    end
    return false
end

for _, parent in ipairs(guiParents(false)) do -- remove orphan GUIs of a previous run
    pcall(function()
        for _, c in ipairs(parent:GetChildren()) do
            if c:GetAttribute("_obbyTag") == true then
                c:Destroy()
            end
        end
    end)
end

-- ============================================================================
-- [2] SETTINGS & PER-GAME SAVE FILE
-- ============================================================================
local S = {
    Delay = 0.4,            -- seconds between targets (TP and Fly, per-point override possible)
    FlySpeed = 100,         -- studs/s: Free Fly AND the default for Fly-to
    Dwell = 0.25,           -- seconds spent on a checkpoint so it registers
    ForceTouch = true,
    AutoTP = false,
    AutoFly = false,
    RouteRun = false,
    RouteMode = "AUTO",     -- AUTO (per point) | TP | FLY
    RouteLoop = false,
    FreeFly = false,
    FlyGhost = false,       -- Fly Noclip: pass through walls while flying (OFF = solid flight)
    FlyGuard = false,       -- Damage Shield: ignore touch damage while flying (OFF by default)
    FlyPad = true,
    SpeedOn = false,
    WalkSpeed = 32,
    JumpOn = false,
    JumpHeight = 30,
    InfJump = false,
    Bunny = false,
    Noclip = false,
    Fullbright = false,
    Perf = false,
    PerfPlayers = false,
    PerfTextures = true,
    FpsUnlock = false,
    Stats = false,
    StatsLocked = true,
    StatsScale = 1.0,
    StatsPosX = 0.5,
    StatsPosY = 0.012,
    AutoRescan = false,
    RescanDelay = 10,
    ActiveTab = "Obby",
}

local PERSIST = {
    "Delay", "FlySpeed", "Dwell", "ForceTouch", "RouteMode", "RouteLoop", "FlyGhost", "FlyGuard", "FlyPad",
    "WalkSpeed", "JumpHeight", "PerfPlayers", "PerfTextures", "StatsLocked", "StatsScale", "StatsPosX",
    "StatsPosY", "AutoRescan", "RescanDelay",
}

-- Point = { Name, Pos = Vector3, Mode = "TP"|"FLY", Speed = number|nil, Delay = number|nil, On = bool }
local Points = {}
local function newPoint(name, pos)
    return { Name = name, Pos = pos, Mode = (S.RouteMode == "FLY") and "FLY" or "TP", On = true }
end

local SAVE_FILE = "TEAM_AKI_OBBY_" .. tostring(game.PlaceId) .. ".json"
local canFS = type(writefile) == "function" and type(readfile) == "function"
local saveQueued = false

local function saveNow()
    if not canFS then
        return
    end
    pcall(function()
        local data = { settings = {}, points = {} }
        for _, k in ipairs(PERSIST) do
            data.settings[k] = S[k]
        end
        for _, p in ipairs(Points) do
            data.points[#data.points + 1] = {
                n = p.Name, x = p.Pos.X, y = p.Pos.Y, z = p.Pos.Z,
                m = p.Mode, s = p.Speed, d = p.Delay, o = p.On,
            }
        end
        writefile(SAVE_FILE, HttpService:JSONEncode(data))
    end)
end

local function scheduleSave()
    if saveQueued or not canFS then
        return
    end
    saveQueued = true
    task.delay(1, function()
        saveQueued = false
        if not State.Unloaded then
            saveNow()
        end
    end)
end

pcall(function()
    if not canFS or (type(isfile) == "function" and not isfile(SAVE_FILE)) then
        return
    end
    local data = HttpService:JSONDecode(readfile(SAVE_FILE))
    if type(data) ~= "table" then
        return
    end
    if type(data.settings) == "table" then
        for _, k in ipairs(PERSIST) do
            local v = data.settings[k]
            if v ~= nil and type(v) == type(S[k]) then
                S[k] = v
            end
        end
    end
    if type(data.points) == "table" then
        for _, p in ipairs(data.points) do
            if type(p) == "table" and type(p.x) == "number" and type(p.y) == "number" and type(p.z) == "number" then
                local pt = newPoint(tostring(p.n or ("Point " .. (#Points + 1))), Vector3.new(p.x, p.y, p.z))
                if p.m == "FLY" or p.m == "TP" then
                    pt.Mode = p.m
                end
                pt.Speed = tonumber(p.s)
                pt.Delay = tonumber(p.d)
                pt.On = p.o ~= false
                Points[#Points + 1] = pt
            end
        end
    end
end)

-- ============================================================================
-- [3] CHARACTER CACHE  (no FindFirstChild / GetDescendants in hot loops)
-- ============================================================================
local Char = { Model = nil, Root = nil, Hum = nil, Parts = {}, Conn = nil }
local CharHooks = {}

local function getChar()
    local h, r = Char.Hum, Char.Root
    if h and r and h.Parent and r.Parent and h.Health > 0 then
        return Char.Model, r, h
    end
    return nil
end

local function withPos(cf, pos)
    return CFrame.new(pos) * (cf - cf.Position)
end

local function bindChar(m)
    if Char.Conn then
        pcall(function()
            Char.Conn:Disconnect()
        end)
        Char.Conn = nil
    end
    Char.Model, Char.Root, Char.Hum, Char.Parts = nil, nil, nil, {}
    if not m then
        return
    end
    local root = m:WaitForChild("HumanoidRootPart", 10)
    local hum = m:FindFirstChildOfClass("Humanoid") or m:WaitForChild("Humanoid", 10)
    if not root or not hum or LocalPlayer.Character ~= m or State.Unloaded then
        return
    end
    local parts = {}
    for _, d in ipairs(m:GetDescendants()) do
        if d:IsA("BasePart") then
            parts[#parts + 1] = d
        end
    end
    Char.Model, Char.Root, Char.Hum, Char.Parts = m, root, hum, parts
    Char.Conn = m.DescendantAdded:Connect(function(d)
        if d:IsA("BasePart") then
            parts[#parts + 1] = d
        end
    end)
    for _, fn in ipairs(CharHooks) do
        pcall(fn)
    end
end
addConn(LocalPlayer.CharacterAdded:Connect(function(m)
    task.spawn(bindChar, m)
end))
if LocalPlayer.Character then
    task.spawn(bindChar, LocalPlayer.Character)
end

-- ============================================================================
-- [4] UNIVERSAL CHECKPOINT SCANNER  (memoised names, no periodic rescans)
-- ============================================================================
local CP = {
    Set = {}, List = {}, Visited = {}, Skipped = {}, Tries = {},
    Dirty = false, LastBuild = 0, StartPos = nil, TagWords = {},
}

local STRONG = { "checkpoint", "savepoint", "chkpt", "checkpt", "chkpnt" }
local MEDIUM = { "stage", "finish", "spawn", "section", "victory", "level", "lvl", "stg" }
local MEDTOK = { cp = true, goal = true, win = true, flag = true, ["end"] = true }
local DENY = { "kill", "lava", "damage", "death", "hurt", "acid", "spike", "laser", "poison", "deadly", "shop", "gamepass", "coin", "spawner", "trap" }

local NameCache, nameCount = {}, 0

-- returns (score, denied) for any name; results are cached per unique string
local function nameInfo(name)
    local c = NameCache[name]
    if c then
        return c[1], c[2]
    end
    local s = string.gsub(name, "(%l)(%u)", "%1 %2")
    s = string.gsub(s, "(%a)(%d)", "%1 %2")
    s = string.gsub(s, "(%d)(%a)", "%1 %2")
    s = string.gsub(s, "[^%w]+", " ")
    local norm = string.lower(s)
    local joined = string.gsub(norm, " ", "")
    local score, den = 0, false
    if norm ~= "" then
        for _, w in ipairs(DENY) do
            if string.find(joined, w, 1, true) then
                den = true
                break
            end
        end
        for _, w in ipairs(STRONG) do
            if string.find(joined, w, 1, true) then
                score = 6
                break
            end
        end
        if score == 0 then
            for _, w in ipairs(MEDIUM) do
                if string.find(joined, w, 1, true) then
                    score = 3
                    break
                end
            end
        end
        if score == 0 then
            for tok in string.gmatch(norm, "%S+") do
                if MEDTOK[tok] then
                    score = 3
                    break
                end
            end
        end
    end
    nameCount = nameCount + 1
    if nameCount > 30000 then
        NameCache, nameCount = {}, 0
    end
    NameCache[name] = { score, den }
    return score, den
end

local function firstNumber(name)
    local d = string.match(name, "%d+")
    if d and #d <= 9 then
        return tonumber(d)
    end
    return nil
end

local function makeSig(name, pos)
    return name .. "@" .. math.floor(pos.X / 4) .. "," .. math.floor(pos.Y / 4) .. "," .. math.floor(pos.Z / 4)
end

local function classify(part)
    if not part.CanTouch then
        return nil
    end
    local name = part.Name
    local own, ownDen = nameInfo(name)
    if ownDen then
        return nil
    end
    local parent1 = part.Parent
    if parent1 == Workspace then
        parent1 = nil
    end
    local p1Name = parent1 and parent1.Name or ""
    local pw, pDen = nameInfo(p1Name)
    if pDen then
        return nil
    end
    local isSpawn = part:IsA("SpawnLocation")
    local numericName = string.match(name, "^%s*%d+%s*$") ~= nil
    local base = own
    if isSpawn then
        base = base + 5
    end
    if own == 0 then
        if pw > 0 then
            base = base + 3
        elseif numericName then
            local a2 = parent1 and parent1.Parent
            if a2 and a2 ~= Workspace and nameInfo(a2.Name) > 0 then
                base = base + 3
            end
        end
        if numericName then
            base = base + 2
        end
    end
    local tagHit = false
    for _, tag in ipairs(CP.TagWords) do
        if CollectionService:HasTag(part, tag) then
            tagHit = true
            break
        end
    end
    if base < 3 and not tagHit then
        return nil -- cheap early exit: nothing below can reach the score of 5
    end
    local score = base
    if part:FindFirstChild("TouchInterest") then
        score = score + 2
    end
    if score < 5 and tagHit then
        score = score + 6
    end
    if score < 5 then
        return nil
    end

    -- must live in Workspace and not belong to a character / camera
    local anc, p, n = {}, part.Parent, 0
    local cam = Workspace.CurrentCamera
    while p and p ~= Workspace and n < 40 do
        if p == cam then
            return nil
        end
        if p:IsA("Model") and p:FindFirstChildOfClass("Humanoid") then
            return nil
        end
        n = n + 1
        anc[n] = p
        p = p.Parent
    end
    if p ~= Workspace then
        return nil
    end

    local num = firstNumber(name)
    if not num and parent1 and (pw > 0 or string.match(p1Name, "^%d+$")) then
        num = firstNumber(p1Name)
    end
    if not num and anc[2] and nameInfo(anc[2].Name) > 0 then
        num = firstNumber(anc[2].Name)
    end
    local label = name
    if own == 0 and not firstNumber(label) and parent1 then
        label = p1Name
    end
    local pos = part.Position
    return { Part = part, Name = label, Num = num, Score = score, Spawn = isSpawn, Pos = pos, Sig = makeSig(label, pos) }
end

local function consider(inst)
    if CP.Set[inst] or State.Unloaded then
        return
    end
    local ok, entry = pcall(classify, inst)
    if ok and entry then
        CP.Set[inst] = entry
        CP.Dirty = true
    end
end

local function rebuildList()
    CP.Dirty = false
    CP.LastBuild = os.clock()
    local arr = {}
    for part, e in pairs(CP.Set) do
        if part.Parent then
            arr[#arr + 1] = e
        else
            CP.Set[part] = nil
        end
    end
    table.sort(arr, function(a, b)
        if a.Score ~= b.Score then
            return a.Score > b.Score
        end
        return a.Sig < b.Sig
    end)

    local seen, uniq = {}, {}
    for _, e in ipairs(arr) do
        local key = tostring(e.Num) .. ":" .. math.floor(e.Pos.X / 6) .. ":" .. math.floor(e.Pos.Y / 6) .. ":" .. math.floor(e.Pos.Z / 6)
        if not seen[key] then
            seen[key] = true
            uniq[#uniq + 1] = e
        end
    end

    local numbered, plain = {}, {}
    for _, e in ipairs(uniq) do
        if e.Num then
            numbered[#numbered + 1] = e
        else
            plain[#plain + 1] = e
        end
    end

    local out = {}
    if #numbered > 0 and #numbered >= #uniq * 0.5 then
        table.sort(numbered, function(a, b)
            if a.Num ~= b.Num then
                return a.Num < b.Num
            end
            if a.Pos.Y ~= b.Pos.Y then
                return a.Pos.Y < b.Pos.Y
            end
            return a.Sig < b.Sig
        end)
        local front, buckets = {}, {}
        for _, e in ipairs(plain) do
            local bi, bd = 1, math.huge
            for i, nm in ipairs(numbered) do
                local d = (nm.Pos - e.Pos).Magnitude
                if d < bd then
                    bd, bi = d, i
                end
            end
            if bi == 1 and e.Spawn then
                front[#front + 1] = e
            else
                buckets[bi] = buckets[bi] or {}
                table.insert(buckets[bi], e)
            end
        end
        for _, e in ipairs(front) do
            out[#out + 1] = e
        end
        for i, nm in ipairs(numbered) do
            out[#out + 1] = nm
            local b = buckets[i]
            if b then
                table.sort(b, function(x, y)
                    return (x.Pos - nm.Pos).Magnitude < (y.Pos - nm.Pos).Magnitude
                end)
                for _, e in ipairs(b) do
                    out[#out + 1] = e
                end
            end
        end
    else
        local remaining = uniq
        local cur = CP.StartPos or Vector3.zero
        if #remaining > 600 then -- nearest-neighbour is O(n^2): big maps just sort by height
            table.sort(remaining, function(a, b)
                return a.Pos.Y < b.Pos.Y
            end)
            out = remaining
        else
            while #remaining > 0 do
                local bi, bd = 1, math.huge
                for i, e in ipairs(remaining) do
                    local d = (e.Pos - cur).Magnitude
                    if d < bd then
                        bd, bi = d, i
                    end
                end
                local pick = table.remove(remaining, bi)
                out[#out + 1] = pick
                cur = pick.Pos
            end
        end
    end
    CP.List = out
    UI.markListDirty()
end

local function fullScan()
    pcall(function()
        local words = {}
        for _, tag in ipairs(CollectionService:GetAllTags()) do
            if nameInfo(tag) > 0 then
                words[#words + 1] = tag
            end
        end
        CP.TagWords = words
    end)
    local ok, desc = pcall(Workspace.GetDescendants, Workspace)
    if not ok then
        return
    end
    for i = 1, #desc do
        if State.Unloaded then
            return
        end
        local inst = desc[i]
        if inst:IsA("BasePart") then
            consider(inst)
        end
        if i % 3000 == 0 then
            task.wait()
        end
    end
    CP.Dirty = true
end

local function nextEntry()
    for _, e in ipairs(CP.List) do
        if e.Part.Parent and not CP.Visited[e.Sig] and not CP.Skipped[e.Sig] and (CP.Tries[e.Sig] or 0) < 3 then
            return e
        end
    end
    return nil
end

local function countProgress()
    local total, done = 0, 0
    for _, e in ipairs(CP.List) do
        if not CP.Skipped[e.Sig] then
            total = total + 1
            if CP.Visited[e.Sig] then
                done = done + 1
            end
        end
    end
    return total, done
end

local function rescanNow()
    if CP.Scanning then
        return
    end
    CP.Scanning = true
    pcall(fullScan)
    CP.Scanning = false
    CP.DoneSince = nil
    CP.Dirty = true
end

-- Auto Rescan: once everything is done wait RescanDelay seconds, then rescan.
-- Returns a status text, or nil when not waiting.
local function rescanStatus()
    if not S.AutoRescan or State.Unloaded or nextEntry() then
        CP.DoneSince = nil
        return nil
    end
    CP.DoneSince = CP.DoneSince or os.clock()
    local left = S.RescanDelay - (os.clock() - CP.DoneSince)
    if left <= 0 then
        if not CP.Scanning then
            task.spawn(function()
                rescanNow()
                pcall(rebuildList)
            end)
        end
        return "Rescanning..."
    end
    return string.format("All done - rescan in %ds", math.ceil(left))
end

-- first use: mark everything well behind the player as done (never skips the 2 nearest)
local function syncProgress()
    if next(CP.Visited) ~= nil or #CP.List == 0 then
        return
    end
    local _, root = getChar()
    if not root then
        return
    end
    local bi, bd = 1, math.huge
    for i, e in ipairs(CP.List) do
        local d = (e.Part.Position - root.Position).Magnitude
        if d < bd then
            bd, bi = d, i
        end
    end
    if bd < 200 then
        for i = 1, bi - 2 do
            CP.Visited[CP.List[i].Sig] = true
        end
    end
end

addConn(Workspace.DescendantAdded:Connect(function(inst)
    if State.Unloaded then
        return
    end
    if inst:IsA("BasePart") then
        consider(inst)
    elseif inst.Name == "TouchInterest" then
        local par = inst.Parent
        if par and par:IsA("BasePart") then
            consider(par)
        end
    end
end))

-- ============================================================================
-- [5] NOCLIP MANAGER  (ref-counted: "fly" / "util"; cached part list)
-- ============================================================================
local Runner = { Token = 0, Busy = false, Count = 0 }

local function cancelled(token)
    return token ~= Runner.Token or State.Unloaded
end

local Noclip = { R = {}, Saved = {}, Conn = nil, Paused = false, Collide = false, Touch = false }

local function noclipStep()
    if Noclip.Paused then
        return
    end
    local parts, saved, col, tch = Char.Parts, Noclip.Saved, Noclip.Collide, Noclip.Touch
    for i = 1, #parts do
        local p = parts[i]
        if p.Parent then
            local s = saved[p]
            if not s then
                s = { p.CanCollide, p.CanTouch }
                saved[p] = s
            end
            if col then
                if p.CanCollide then
                    p.CanCollide = false
                end
            elseif s[1] and not p.CanCollide then
                p.CanCollide = true
            end
            if tch then
                if p.CanTouch then
                    p.CanTouch = false
                end
            elseif s[2] and not p.CanTouch then
                p.CanTouch = true
            end
        end
    end
end

function Noclip.restore()
    for p, o in pairs(Noclip.Saved) do
        if p.Parent then
            pcall(function()
                p.CanCollide = o[1]
                p.CanTouch = o[2]
            end)
        end
    end
    Noclip.Saved = {}
end

function Noclip.refresh()
    local c, t = false, false
    for _, r in pairs(Noclip.R) do
        c = c or r[1]
        t = t or r[2]
    end
    Noclip.Collide, Noclip.Touch = c, t
    if c or t then
        if not Noclip.Conn then
            Noclip.Conn = RunService.Stepped:Connect(noclipStep)
        end
        noclipStep()
    else
        if Noclip.Conn then
            pcall(function()
                Noclip.Conn:Disconnect()
            end)
            Noclip.Conn = nil
        end
        Noclip.restore()
    end
end

-- reason: "fly" | "util";  collide = pass through walls;  touch = ignore touch damage
function Noclip.set(reason, on, collide, touch)
    if on and (collide or touch) then
        Noclip.R[reason] = { collide and true or false, touch and true or false }
    else
        Noclip.R[reason] = nil
    end
    Noclip.refresh()
end

function Noclip.pause(paused)
    Noclip.Paused = paused
    if paused then
        Noclip.restore()
    elseif Noclip.Conn then
        noclipStep()
    end
end

CharHooks[#CharHooks + 1] = function()
    Noclip.Saved = {}
end

-- ============================================================================
-- [6] FLY ENGINE  (ONE LinearVelocity - used by Free Fly, Fly-to and Routes)
--     * SOLID by default: every move is swept (Blockcast) against the map and slides along
--       walls / floors.  Noclip is opt-in (Fly Noclip).  Fly-to climbs over obstacles and
--       only ghosts through for that single hop when it is blocked for more than ~1.2s.
--     * Free-fly velocity is smoothed; velocity is zeroed whenever flight ends (no fling).
--     * No PlatformStand / Physics state => no ragdoll.
-- ============================================================================
local Fly = {
    Active = false, Up = false, Down = false, KUp = false, KDown = false,
    Target = nil, Speed = 100, Arrived = false, Ghost = false, Stuck = 0, Vel = Vector3.zero,
    LV = nil, Att = nil, Params = nil, Box = nil, NoBlockcast = false,
}
local FSTATES = { Enum.HumanoidStateType.FallingDown, Enum.HumanoidStateType.Ragdoll }
local stopRunner -- assigned in [7]

function Fly.clear()
    local had = Fly.LV ~= nil
    if Fly.LV then
        pcall(function()
            Fly.LV:Destroy()
        end)
        Fly.LV = nil
    end
    if Fly.Att then
        pcall(function()
            Fly.Att:Destroy()
        end)
        Fly.Att = nil
    end
    local _, root, hum = getChar()
    if hum then
        for _, st in ipairs(FSTATES) do
            pcall(hum.SetStateEnabled, hum, st, true)
        end
    end
    if had and root then -- never keep the flight speed after the constraint is gone (would fling us)
        root.AssemblyLinearVelocity = Vector3.zero
        root.AssemblyAngularVelocity = Vector3.zero
    end
end

function Fly.applyNoclip()
    Noclip.set("fly", Fly.Active, Fly.Ghost or S.FlyGhost, S.FlyGuard)
end

function Fly.build()
    local model, root, hum = getChar()
    if not root then
        return false
    end
    if Fly.LV and Fly.LV.Parent == root then
        return true
    end
    Fly.clear()
    local att = Instance.new("Attachment")
    att.Name = "AkiFlyAtt"
    att.Parent = root
    local lv = Instance.new("LinearVelocity")
    lv.Name = "AkiFly"
    lv.Attachment0 = att
    lv.RelativeTo = Enum.ActuatorRelativeTo.World
    lv.MaxForce = math.huge
    lv.VectorVelocity = Vector3.zero
    pcall(function()
        lv.ForceLimitsEnabled = false
    end)
    lv.Parent = root
    Fly.Att, Fly.LV = att, lv
    for _, st in ipairs(FSTATES) do
        pcall(hum.SetStateEnabled, hum, st, false) -- no fall-down / ragdoll state while flying
    end

    -- collision body: lifted 0.15 at the bottom/top so standing on the floor is not a "hit"
    local half = root.Size.Y * 0.5
    local down = math.max(hum.HipHeight, 2) + half -- root centre -> soles of the feet
    local up = half + 1.4                           -- root centre -> top of the head
    Fly.Box = { size = Vector3.new(1.9, down + up - 0.3, 1.9), cy = (up - down) * 0.5 }
    local p = RaycastParams.new()
    p.FilterType = Enum.RaycastFilterType.Exclude
    p.FilterDescendantsInstances = { model }
    p.IgnoreWater = true
    pcall(function()
        p.RespectCanCollide = true
    end)
    pcall(function()
        p.CollisionGroup = root.CollisionGroup
    end)
    Fly.Params = p
    Fly.Vel = Vector3.zero
    return true
end

-- clip a displacement against solid geometry (up to 3 slide passes); returns the allowed displacement
function Fly.sweep(root, disp)
    if disp.Magnitude < 1e-4 or not Fly.Params or not Fly.Box then
        return disp
    end
    local origin = root.Position + Vector3.new(0, Fly.Box.cy, 0)
    local total, remaining = Vector3.zero, disp
    for _ = 1, 3 do
        local len = remaining.Magnitude
        if len < 1e-3 then
            break
        end
        local travel, normal
        local ok, hit = false, nil
        if not Fly.NoBlockcast then
            ok, hit = pcall(Workspace.Blockcast, Workspace, CFrame.new(origin), Fly.Box.size, remaining, Fly.Params)
            if not ok then
                Fly.NoBlockcast = true
            elseif hit then
                travel, normal = math.max(hit.Distance - 0.06, 0), hit.Normal
            end
        end
        if Fly.NoBlockcast then -- fallback: a single ray from the centre of the body
            local r = Workspace:Raycast(origin, remaining.Unit * (len + 1.2), Fly.Params)
            if r then
                travel, normal = math.max(r.Distance - 1.2, 0), r.Normal
            end
        end
        if not travel then
            total = total + remaining
            break
        end
        if normal.Magnitude < 0.1 then -- we start inside something: allow the move so we can get out
            total = total + remaining
            break
        end
        travel = math.min(travel, len)
        local step = remaining.Unit * travel
        total = total + step
        origin = origin + step
        local left = remaining - step
        remaining = left - normal * left:Dot(normal) -- slide along the surface
    end
    return total
end

function Fly.step(dt)
    local _, root, hum = getChar()
    if not root then
        return
    end
    if not (Fly.LV and Fly.LV.Parent == root) and not Fly.build() then
        return
    end
    dt = math.clamp(dt, 0.004, 0.1)
    local want = Vector3.zero
    local tf = Fly.Target

    if tf then -- flying to a checkpoint / point
        local tgt = tf()
        if tgt then
            local delta = tgt - root.Position
            local dist = delta.Magnitude
            if dist <= 1.2 then
                root.CFrame = withPos(root.CFrame, tgt)
                root.AssemblyLinearVelocity = Vector3.zero
                Fly.Arrived = true
            else
                local dir = delta.Unit
                if Fly.Stuck > 0.25 and not Fly.Ghost then
                    dir = (dir + Vector3.new(0, 1.2, 0)).Unit -- blocked: climb over it
                end
                want = dir * math.min(Fly.Speed, dist / dt)
            end
        end
        Fly.Vel = want
    else -- free fly: joystick = move, camera = direction (pitch included)
        local cam = Workspace.CurrentCamera
        local md = hum.MoveDirection
        if cam and md.Magnitude > 0.05 then
            local cf = cam.CFrame
            local flat = Vector3.new(cf.LookVector.X, 0, cf.LookVector.Z)
            if flat.Magnitude < 0.01 then -- looking straight up / down
                flat = Vector3.new(cf.UpVector.X, 0, cf.UpVector.Z)
            end
            if flat.Magnitude > 0.001 then
                flat = flat.Unit
                local right = Vector3.new(-flat.Z, 0, flat.X)
                want = (cf.LookVector * md:Dot(flat) + right * md:Dot(right)) * S.FlySpeed
            end
        end
        local y = 0
        if Fly.Up or Fly.KUp then
            y = y + 1
        end
        if Fly.Down or Fly.KDown then
            y = y - 1
        end
        want = want + Vector3.new(0, y * S.FlySpeed, 0)
        if want.Magnitude > S.FlySpeed then
            want = want.Unit * S.FlySpeed
        end
        Fly.Vel = Fly.Vel:Lerp(want, 1 - math.exp(-dt * 16)) -- smooth start / stop
        if want.Magnitude < 0.01 and Fly.Vel.Magnitude < 1 then
            Fly.Vel = Vector3.zero
        end
        want = Fly.Vel
    end

    local vel = want
    local solid = not (Fly.Ghost or S.FlyGhost)
    if solid and vel.Magnitude > 0.01 then
        local desired = vel * dt
        local allowed = Fly.sweep(root, desired)
        vel = allowed / dt
        if tf then -- stuck detection for fly-to
            if allowed.Magnitude / math.max(desired.Magnitude, 1e-4) < 0.3 then
                Fly.Stuck = Fly.Stuck + dt
            else
                Fly.Stuck = math.max(Fly.Stuck - dt * 2, 0)
            end
            if Fly.Stuck > 1.2 and not Fly.Ghost then
                Fly.Ghost = true -- last resort: ghost through for THIS hop only
                Fly.applyNoclip()
            end
        end
    end
    Fly.LV.VectorVelocity = vel
end

function Fly.enable(on)
    if on then
        Fly.Active = true
        Fly.Ghost, Fly.Stuck = false, 0
        Fly.applyNoclip()
        Fly.build()
    else
        Fly.Active, Fly.Up, Fly.Down, Fly.KUp, Fly.KDown = false, false, false, false, false
        Fly.Target, Fly.Ghost, Fly.Stuck, Fly.Vel = nil, false, 0, Vector3.zero
        Noclip.set("fly", false)
        Fly.clear()
    end
end

-- fly to a moving/static target until arrival; returns true on arrival
function Fly.moveTo(tf, speed, token)
    local _, root = getChar()
    local first = tf()
    if not root or not first then
        return false
    end
    local limit = (root.Position - first).Magnitude / math.max(speed, 1) * 2.5 + 6
    Fly.enable(true)
    Fly.Target, Fly.Speed, Fly.Arrived = tf, speed, false
    local t0 = os.clock()
    while not Fly.Arrived do
        RunService.Heartbeat:Wait()
        if cancelled(token) or not getChar() or not tf() or os.clock() - t0 > limit then
            break
        end
    end
    local ok = Fly.Arrived
    Fly.Target = nil
    if S.FreeFly then
        Fly.enable(true)
    else
        Fly.enable(false) -- flight off so the checkpoint registers normally
    end
    return ok
end

local function setFreeFly(on)
    if on and (Runner.Busy or S.AutoTP or S.AutoFly or S.RouteRun) then
        stopRunner()
    end
    S.FreeFly = on
    Fly.enable(on)
    UI.refreshFlyPad()
end

CharHooks[#CharHooks + 1] = function()
    Fly.LV, Fly.Att = nil, nil -- destroyed with the old character
    if Fly.Active then
        Fly.build()
    end
end

-- ============================================================================
-- [7] MOVEMENT: TP / FLY-TO / REGISTRATION + ONE RUNNER (auto + routes)
-- ============================================================================
local function standPos(t, root, hum)
    local part = t.Part
    if not part then
        return t.Pos + Vector3.new(0, 0.6, 0)
    end
    if not part.Parent then
        return nil
    end
    local cf, size, pos = part.CFrame, part.Size, part.Position
    local halfY = (math.abs(cf.RightVector.Y) * size.X + math.abs(cf.UpVector.Y) * size.Y + math.abs(cf.LookVector.Y) * size.Z) / 2
    if part.CanCollide then
        return Vector3.new(pos.X, pos.Y + halfY + math.max(hum.HipHeight, 2) + root.Size.Y * 0.5 + 1.0, pos.Z)
    end
    if halfY < 2 then
        return Vector3.new(pos.X, pos.Y + 1.5, pos.Z)
    end
    return pos
end

local function touchPart(part)
    if type(firetouchinterest) ~= "function" or not Char.Model then
        return
    end
    local limbs = {}
    for _, n in ipairs({ "HumanoidRootPart", "LeftFoot", "RightFoot", "Left Leg", "Right Leg" }) do
        local l = Char.Model:FindFirstChild(n)
        if l and l:IsA("BasePart") then
            limbs[#limbs + 1] = l
        end
    end
    for _, l in ipairs(limbs) do
        pcall(firetouchinterest, l, part, 0)
    end
    task.wait(0.03)
    for _, l in ipairs(limbs) do
        pcall(firetouchinterest, l, part, 1)
    end
end

local function holdAt(t, secs, token)
    local t0 = os.clock()
    while os.clock() - t0 < secs do
        if cancelled(token) then
            return
        end
        local _, root, hum = getChar()
        if not root then
            return
        end
        if t.Part and t.Part.Parent and not t.Part.CanCollide then
            local want = standPos(t, root, hum)
            if want and (root.Position - want).Magnitude > 0.4 then
                root.CFrame = withPos(root.CFrame, want)
                root.AssemblyLinearVelocity = Vector3.zero
            end
        end
        RunService.Heartbeat:Wait()
    end
end

-- stand on the checkpoint with collisions + touch ENABLED so it registers
local function register(t, token)
    if not getChar() then
        return false
    end
    if not t.Part then
        task.wait(0.05)
        return true
    end
    Noclip.pause(true)
    if S.ForceTouch then
        touchPart(t.Part)
    end
    holdAt(t, S.Dwell, token)
    Noclip.pause(false)
    if t.Sig and not cancelled(token) then
        CP.Visited[t.Sig] = true
        CP.Tries[t.Sig] = nil
        UI.markState()
    end
    return true
end

-- StreamingEnabled: ask for the area but never wait longer than 1.5s
local function streamAt(pos, block)
    if not Workspace.StreamingEnabled then
        return
    end
    local done = false
    task.spawn(function()
        pcall(function()
            LocalPlayer:RequestStreamAroundAsync(pos)
        end)
        done = true
    end)
    if block then
        local t0 = os.clock()
        while not done and os.clock() - t0 < 1.5 do
            task.wait()
        end
    end
end

local function tpTo(t, _, token)
    if t.Part and not t.Part.Parent then
        return false
    end
    if not t.Part then
        streamAt(t.Pos, true)
    end
    local _, root, hum = getChar()
    if not root then
        return false
    end
    local want = standPos(t, root, hum)
    if not want then
        return false
    end
    root.CFrame = withPos(root.CFrame, want)
    root.AssemblyLinearVelocity = Vector3.zero
    return register(t, token)
end

local function flyTo(t, speed, token)
    if not getChar() or (t.Part and not t.Part.Parent) then
        return false
    end
    streamAt(t.Part and t.Part.Position or t.Pos, false)
    local ok = Fly.moveTo(function()
        local _, root, hum = getChar()
        return root and standPos(t, root, hum) or nil
    end, speed, token)
    if not ok then
        return false
    end
    return register(t, token)
end

local function runnerEnter()
    Runner.Count = Runner.Count + 1
    Runner.Busy = true
end

local function runnerLeave()
    Runner.Count = math.max(Runner.Count - 1, 0)
    Runner.Busy = Runner.Count > 0
end

-- one entry point for EVERYTHING that moves the player to a target
local function perform(t, mode, speed, token)
    local ok, res = pcall(mode == "fly" and flyTo or tpTo, t, speed, token)
    if Noclip.Paused then
        Noclip.pause(false) -- an error can never leave noclip paused
    end
    if not S.FreeFly and Fly.Active then
        Fly.enable(false) -- ...or leave flight stuck on
    end
    if not (ok and res) and t.Sig and not cancelled(token) and getChar() then
        CP.Tries[t.Sig] = (CP.Tries[t.Sig] or 0) + 1
    end
    return ok and res
end

local function sleep(token, secs)
    if secs <= 0 then
        task.wait()
        return
    end
    local t0 = os.clock()
    while os.clock() - t0 < secs and not cancelled(token) do
        task.wait(math.min(0.1, secs))
    end
end

stopRunner = function()
    Runner.Token = Runner.Token + 1
    S.AutoTP, S.AutoFly, S.RouteRun = false, false, false
end

local function autoLoop(mode, token)
    syncProgress()
    local idle = 0
    while not cancelled(token) do
        if not getChar() then
            State.Status = "Waiting for respawn..."
            task.wait(0.3)
        else
            local e = nextEntry()
            if e then
                idle = 0
                State.Status = (mode == "fly" and "Flying to " or "Teleporting to ") .. e.Name
                perform(e, mode, S.FlySpeed, token)
                sleep(token, S.Delay)
            elseif S.AutoRescan then
                State.Status = rescanStatus() or "Looking for new stages..."
                task.wait(0.4)
            else
                idle = idle + 0.5
                State.Status = "Looking for new stages..."
                if idle >= 4 then
                    State.Status = "Finished - no more checkpoints"
                    return
                end
                task.wait(0.5)
            end
        end
    end
end

local function routeLoop(_, token)
    repeat
        local list = {}
        for _, p in ipairs(Points) do
            if p.On ~= false then
                list[#list + 1] = p
            end
        end
        if #list == 0 then
            State.Status = "No enabled points"
            return
        end
        for i, p in ipairs(list) do
            if cancelled(token) then
                return
            end
            while not getChar() and not cancelled(token) do
                task.wait(0.3)
            end
            local mode
            if S.RouteMode == "TP" then
                mode = "tp"
            elseif S.RouteMode == "FLY" then
                mode = "fly"
            else
                mode = (p.Mode == "FLY") and "fly" or "tp"
            end
            State.Status = "Route " .. i .. "/" .. #list .. ": " .. p.Name
            perform(p, mode, p.Speed or S.FlySpeed, token)
            sleep(token, p.Delay or S.Delay)
        end
    until not S.RouteLoop or cancelled(token)
    State.Status = "Route finished"
end

local function startRun(kind, mode)
    stopRunner()
    if kind == "auto" then
        if mode == "tp" then
            S.AutoTP = true
        else
            S.AutoFly = true
        end
    else
        S.RouteRun = true
    end
    if S.FreeFly then
        setFreeFly(false)
    end
    local tok = Runner.Token
    task.spawn(function()
        local t0 = os.clock()
        while Runner.Busy and os.clock() - t0 < 3 do
            task.wait(0.05)
        end
        if tok ~= Runner.Token then
            return
        end
        runnerEnter()
        pcall(kind == "auto" and autoLoop or routeLoop, mode, tok)
        runnerLeave()
        if tok == Runner.Token then
            S.AutoTP, S.AutoFly, S.RouteRun = false, false, false
            UI.syncAll()
        end
    end)
end

local function stopAll()
    stopRunner()
    State.Status = "Stopped"
    UI.syncAll()
end

-- single manual action (checkpoint entry or saved point)
local function runSingle(mode, t, speed)
    if Runner.Busy then
        State.Status = "Busy - press STOP first"
        return
    end
    if not t then
        State.Status = "No more checkpoints"
        return
    end
    if S.FreeFly then
        setFreeFly(false)
        UI.syncAll()
    end
    Runner.Token = Runner.Token + 1
    local tok = Runner.Token
    runnerEnter()
    task.spawn(function()
        State.Status = (mode == "fly" and "Flying to " or "Teleporting to ") .. t.Name
        perform(t, mode, speed or S.FlySpeed, tok)
        runnerLeave()
        if tok == Runner.Token then
            State.Status = "Idle"
        end
    end)
end

local function runNext(mode)
    syncProgress()
    runSingle(mode, nextEntry())
end

-- ============================================================================
-- [8] UTILITIES: SPEED, JUMP, INF JUMP, BUNNY HOP, FULLBRIGHT
-- ============================================================================
local Util = { OrigWS = nil, OrigJump = nil, LastHop = 0 }

local function jumpValue(hum)
    if hum.UseJumpPower then
        return math.sqrt(2 * Workspace.Gravity * S.JumpHeight)
    end
    return S.JumpHeight
end

local function restoreSpeed()
    local _, _, hum = getChar()
    if hum and Util.OrigWS then
        hum.WalkSpeed = Util.OrigWS
    end
    Util.OrigWS = nil
end

local function restoreJump()
    local _, _, hum = getChar()
    if hum and Util.OrigJump then
        if hum.UseJumpPower then
            hum.JumpPower = Util.OrigJump
        else
            hum.JumpHeight = Util.OrigJump
        end
    end
    Util.OrigJump = nil
end

function Util.step()
    local _, _, hum = getChar()
    if not hum then
        return
    end
    if S.SpeedOn then
        Util.OrigWS = Util.OrigWS or hum.WalkSpeed
        if hum.WalkSpeed ~= S.WalkSpeed then
            hum.WalkSpeed = S.WalkSpeed
        end
    elseif Util.OrigWS then
        restoreSpeed()
    end
    if S.JumpOn then
        Util.OrigJump = Util.OrigJump or (hum.UseJumpPower and hum.JumpPower or hum.JumpHeight)
        local want = jumpValue(hum)
        if hum.UseJumpPower then
            if math.abs(hum.JumpPower - want) > 0.05 then
                hum.JumpPower = want
            end
        elseif math.abs(hum.JumpHeight - S.JumpHeight) > 0.05 then
            hum.JumpHeight = S.JumpHeight
        end
    elseif Util.OrigJump then
        restoreJump()
    end
    if S.Bunny and not S.FreeFly and not Runner.Busy then
        if hum.MoveDirection.Magnitude > 0.1 and hum.FloorMaterial ~= Enum.Material.Air and os.clock() - Util.LastHop > 0.12 then
            Util.LastHop = os.clock()
            hum:ChangeState(Enum.HumanoidStateType.Jumping)
        end
    end
end

addConn(UIS.JumpRequest:Connect(function()
    if not S.InfJump or State.Unloaded or Fly.Active then
        return
    end
    local _, root, hum = getChar()
    if hum then
        hum:ChangeState(Enum.HumanoidStateType.Jumping)
        if S.JumpOn then
            local v = root.AssemblyLinearVelocity
            root.AssemblyLinearVelocity = Vector3.new(v.X, math.max(v.Y, jumpValue(hum)), v.Z)
        end
    end
end))

CharHooks[#CharHooks + 1] = function()
    Util.OrigWS, Util.OrigJump = nil, nil
end

-- Fullbright (restores the exact previous lighting when turned off)
local FB_ON = {
    Ambient = Color3.fromRGB(220, 220, 220), OutdoorAmbient = Color3.fromRGB(220, 220, 220),
    Brightness = 2, ClockTime = 14, GlobalShadows = false, FogEnd = 100000, FogStart = 100000,
}
local Fullbright = { Saved = nil, Conn = nil }

local function fbApply()
    for k, v in pairs(FB_ON) do
        pcall(function()
            if Lighting[k] ~= v then
                Lighting[k] = v
            end
        end)
    end
end

function Fullbright.set(on)
    S.Fullbright = on
    if on then
        if not Fullbright.Saved then
            Fullbright.Saved = {}
            for k in pairs(FB_ON) do
                Fullbright.Saved[k] = Lighting[k]
            end
        end
        fbApply()
        if not Fullbright.Conn then
            Fullbright.Conn = Lighting.Changed:Connect(function(prop)
                if S.Fullbright and not State.Unloaded and FB_ON[prop] ~= nil then
                    fbApply()
                end
            end)
        end
    else
        if Fullbright.Conn then
            pcall(function()
                Fullbright.Conn:Disconnect()
            end)
            Fullbright.Conn = nil
        end
        if Fullbright.Saved then
            for k, v in pairs(Fullbright.Saved) do
                pcall(function()
                    Lighting[k] = v
                end)
            end
        end
        Fullbright.Saved = nil
    end
end

-- ============================================================================
-- [9] PERFORMANCE: MAX FPS MODE, HIDE PLAYERS, FPS UNLOCK, FPS/PING STATS
-- ============================================================================
local function weak()
    return setmetatable({}, { __mode = "k" })
end

local FX = { ParticleEmitter = true, Trail = true, Beam = true, Smoke = true, Fire = true, Sparkles = true }
local Perf = { Saved = nil, Token = 0, Conns = {} }

local function perfOptimize(inst, sv)
    if inst:IsA("BasePart") then
        if inst.ClassName ~= "Terrain" and not sv.Parts[inst] then
            sv.Parts[inst] = { inst.Material, inst.Reflectance, inst.CastShadow }
            inst.Material = Enum.Material.SmoothPlastic
            inst.Reflectance = 0
            inst.CastShadow = false
            if inst:IsA("MeshPart") then
                pcall(function()
                    inst.RenderFidelity = Enum.RenderFidelity.Performance
                end)
            end
        end
    elseif FX[inst.ClassName] then
        if inst.Enabled then
            sv.Fx[inst] = true
            inst.Enabled = false
        end
    elseif inst:IsA("PostEffect") then
        if inst.Enabled then
            sv.Post[inst] = true
            inst.Enabled = false
        end
    elseif inst:IsA("Atmosphere") then
        if not sv.Atmos[inst] then
            sv.Atmos[inst] = { inst.Density, inst.Haze, inst.Glare }
            inst.Density, inst.Haze, inst.Glare = 0, 0, 0
        end
    elseif inst:IsA("Light") then
        if sv.Lights[inst] == nil then
            sv.Lights[inst] = inst.Shadows
            inst.Shadows = false
        end
    elseif inst:IsA("Decal") then
        if S.PerfTextures and sv.Decals[inst] == nil then
            sv.Decals[inst] = inst.Transparency
            inst.Transparency = 1
        end
    end
end

local function dropConns(list)
    for _, c in ipairs(list) do
        pcall(function()
            c:Disconnect()
        end)
    end
end

function Perf.set(on)
    S.Perf = on
    Perf.Token = Perf.Token + 1
    local tok = Perf.Token
    local terrain = Workspace:FindFirstChildOfClass("Terrain")
    dropConns(Perf.Conns)
    Perf.Conns = {}
    if on then
        if not Perf.Saved then
            local sv = { Fx = weak(), Post = weak(), Atmos = weak(), Lights = weak(), Decals = weak(), Parts = weak() }
            pcall(function()
                sv.Quality = settings().Rendering.QualityLevel
            end)
            pcall(function()
                sv.GlobalShadows, sv.FogEnd, sv.ShadowSoftness = Lighting.GlobalShadows, Lighting.FogEnd, Lighting.ShadowSoftness
                sv.EnvDiffuse, sv.EnvSpecular = Lighting.EnvironmentDiffuseScale, Lighting.EnvironmentSpecularScale
            end)
            if terrain then
                pcall(function()
                    sv.Terrain = { terrain.WaterWaveSize, terrain.WaterWaveSpeed, terrain.WaterReflectance, terrain.WaterTransparency, terrain.Decoration }
                end)
            end
            if type(gethiddenproperty) == "function" and type(sethiddenproperty) == "function" then
                pcall(function()
                    sv.Tech = gethiddenproperty(Lighting, "Technology")
                end)
            end
            Perf.Saved = sv
        end
        local sv = Perf.Saved
        pcall(function()
            settings().Rendering.QualityLevel = Enum.QualityLevel.Level01
        end)
        pcall(function()
            Lighting.GlobalShadows, Lighting.ShadowSoftness, Lighting.FogEnd = false, 0, 9e8
            Lighting.EnvironmentDiffuseScale, Lighting.EnvironmentSpecularScale = 0, 0
        end)
        if sv.Tech ~= nil then
            pcall(function()
                sethiddenproperty(Lighting, "Technology", Enum.Technology.Compatibility)
            end)
        end
        if terrain then
            pcall(function()
                terrain.WaterWaveSize, terrain.WaterWaveSpeed, terrain.WaterReflectance = 0, 0, 0
                terrain.WaterTransparency, terrain.Decoration = 1, false
            end)
        end
        local function hook(d)
            if S.Perf and not State.Unloaded then
                pcall(perfOptimize, d, sv)
            end
        end
        Perf.Conns[1] = Workspace.DescendantAdded:Connect(hook)
        Perf.Conns[2] = Lighting.DescendantAdded:Connect(hook)
        task.spawn(function()
            for _, d in ipairs(Lighting:GetDescendants()) do
                pcall(perfOptimize, d, sv)
            end
            local list = Workspace:GetDescendants()
            for i = 1, #list do
                if Perf.Token ~= tok or State.Unloaded then
                    return
                end
                pcall(perfOptimize, list[i], sv)
                if i % 500 == 0 then
                    task.wait()
                end
            end
        end)
    else
        local sv = Perf.Saved
        Perf.Saved = nil
        if not sv then
            return
        end
        task.spawn(function()
            local n = 0
            local function slice()
                n = n + 1
                if n % 500 == 0 then
                    task.wait()
                end
            end
            pcall(function()
                if sv.Quality then
                    settings().Rendering.QualityLevel = sv.Quality
                end
            end)
            pcall(function()
                if not S.Fullbright then
                    Lighting.GlobalShadows, Lighting.FogEnd = sv.GlobalShadows, sv.FogEnd
                end
                Lighting.ShadowSoftness = sv.ShadowSoftness
                Lighting.EnvironmentDiffuseScale, Lighting.EnvironmentSpecularScale = sv.EnvDiffuse, sv.EnvSpecular
            end)
            if sv.Tech ~= nil then
                pcall(function()
                    sethiddenproperty(Lighting, "Technology", sv.Tech)
                end)
            end
            if terrain and sv.Terrain then
                pcall(function()
                    terrain.WaterWaveSize, terrain.WaterWaveSpeed, terrain.WaterReflectance = sv.Terrain[1], sv.Terrain[2], sv.Terrain[3]
                    terrain.WaterTransparency, terrain.Decoration = sv.Terrain[4], sv.Terrain[5]
                end)
            end
            for i in pairs(sv.Fx) do
                pcall(function() i.Enabled = true end)
                slice()
            end
            for i in pairs(sv.Post) do
                pcall(function() i.Enabled = true end)
                slice()
            end
            for i, v in pairs(sv.Atmos) do
                pcall(function() i.Density, i.Haze, i.Glare = v[1], v[2], v[3] end)
                slice()
            end
            for i, v in pairs(sv.Lights) do
                pcall(function() i.Shadows = v end)
                slice()
            end
            for i, v in pairs(sv.Decals) do
                pcall(function() i.Transparency = v end)
                slice()
            end
            for i, v in pairs(sv.Parts) do
                pcall(function() i.Material, i.Reflectance, i.CastShadow = v[1], v[2], v[3] end)
                slice()
            end
        end)
    end
end

-- hide other players (big FPS win on crowded servers)
local Hide = { Saved = weak(), Conns = {}, On = false }

local function hideInst(i)
    if i:IsA("BasePart") or i:IsA("Decal") then
        if Hide.Saved[i] == nil then
            Hide.Saved[i] = i.Transparency
        end
        i.Transparency = 1
    end
end

local function hideChar(char)
    for _, d in ipairs(char:GetDescendants()) do
        pcall(hideInst, d)
    end
    Hide.Conns[#Hide.Conns + 1] = char.DescendantAdded:Connect(function(d)
        if Hide.On then
            pcall(hideInst, d)
        end
    end)
end

local function hideWatch(plr)
    if plr == LocalPlayer then
        return
    end
    if plr.Character then
        hideChar(plr.Character)
    end
    Hide.Conns[#Hide.Conns + 1] = plr.CharacterAdded:Connect(function(ch)
        if Hide.On then
            task.wait(0.3)
            hideChar(ch)
        end
    end)
end

function Perf.hidePlayers(on)
    S.PerfPlayers = on
    Hide.On = on
    if on then
        for _, plr in ipairs(Players:GetPlayers()) do
            hideWatch(plr)
        end
        Hide.Conns[#Hide.Conns + 1] = Players.PlayerAdded:Connect(function(plr)
            if Hide.On then
                hideWatch(plr)
            end
        end)
    else
        dropConns(Hide.Conns)
        Hide.Conns = {}
        for inst, v in pairs(Hide.Saved) do
            pcall(function()
                inst.Transparency = v
            end)
        end
        Hide.Saved = weak()
    end
end

function Perf.fpsUnlock(on)
    S.FpsUnlock = on
    if type(setfpscap) == "function" then
        pcall(setfpscap, on and 999 or 60)
    end
end

local Stat = { fps = 60, ping = 0, acc = 0, frames = 0 }

-- ============================================================================
-- [10] UI TOOLKIT  (few instances: no gradient strokes, ONE global tap/slider listener)
-- ============================================================================
local P = {
    Base = Color3.fromRGB(12, 16, 26), Card = Color3.fromRGB(22, 30, 48), Soft = Color3.fromRGB(38, 50, 78),
    Edge = Color3.fromRGB(165, 212, 255), Accent = Color3.fromRGB(88, 164, 255), Glow = Color3.fromRGB(56, 232, 198),
    Text = Color3.fromRGB(246, 249, 255), Sub = Color3.fromRGB(184, 196, 222), Off = Color3.fromRGB(52, 66, 94),
    Danger = Color3.fromRGB(244, 63, 94), Amber = Color3.fromRGB(251, 146, 60),
}
local FM, FB, FR, FC = Enum.Font.GothamMedium, Enum.Font.GothamBold, Enum.Font.Gotham, Enum.Font.Code
local PANEL_NAME = "TEAM AKI - AUTO OBBY"

local function mk(class, props, parent)
    local o = Instance.new(class)
    for k, v in pairs(props) do
        o[k] = v
    end
    o.Parent = parent
    return o
end

local function corner(o, r)
    return mk("UICorner", { CornerRadius = (r == -1) and UDim.new(1, 0) or UDim.new(0, r) }, o)
end

local function stroke(o, th, tr, col)
    return mk("UIStroke", { Thickness = th, Transparency = tr, Color = col or P.Edge, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, o)
end

local function label(parent, text, size, font, color)
    return mk("TextLabel", {
        BackgroundTransparency = 1, Text = text, TextSize = size or 12, Font = font or FM, TextColor3 = color or P.Text,
        TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd, Size = UDim2.new(1, 0, 0, 16),
    }, parent)
end

local function pill(parent, text, w, h, accent)
    local b = mk("TextButton", {
        Size = UDim2.fromOffset(w, h), BackgroundColor3 = accent or P.Soft, BackgroundTransparency = 0.35, Font = FB,
        Text = text, TextSize = 10.5, TextColor3 = P.Text, AutoButtonColor = false, BorderSizePixel = 0,
    }, parent)
    corner(b, 8)
    return b
end

local function card(parent, h, order)
    local f = mk("Frame", { LayoutOrder = order, Size = UDim2.new(1, 0, 0, h), BackgroundColor3 = P.Card, BackgroundTransparency = 0.5, BorderSizePixel = 0 }, parent)
    corner(f, 10)
    mk("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10), PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6) }, f)
    return f
end

local function textbox(parent, placeholder)
    local b = mk("TextBox", {
        BackgroundColor3 = P.Base, BackgroundTransparency = 0.35, BorderSizePixel = 0, Font = FR, PlaceholderText = placeholder,
        PlaceholderColor3 = P.Sub, Text = "", TextSize = 11.5, TextColor3 = P.Text, ClearTextOnFocus = false,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, parent)
    corner(b, 8)
    mk("UIPadding", { PaddingLeft = UDim.new(0, 8) }, b)
    return b
end

local function isActive(st)
    return st == Enum.UserInputState.Begin or st == Enum.UserInputState.Change
end

local function isPointer(input)
    return input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch
end

local function matches(active, input)
    return input == active or (active.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement)
end

-- ---- ONE global listener pair for every button -------------------------------------
local Press = nil
addConn(UIS.InputChanged:Connect(function(input)
    if Press and matches(Press.input, input) then
        local d = (input.Position - Press.pos).Magnitude
        if d > Press.max then
            Press.max = d
        end
    end
end))

-- scroll-guarded tap so vertical scrolling on mobile never triggers a press
local function tap(btn, scroll, callback)
    btn.InputBegan:Connect(function(input)
        if input.UserInputState == Enum.UserInputState.Begin and isPointer(input) then
            Press = { input = input, pos = input.Position, max = 0, y = scroll and scroll.CanvasPosition.Y or 0 }
        end
    end)
    btn.Activated:Connect(function()
        local p = Press
        Press = nil
        if not p or (p.max <= 10 and (not scroll or math.abs(scroll.CanvasPosition.Y - p.y) <= 4)) then
            callback()
        end
    end)
end

-- generic drag helper: onStart(input) -> state|nil, onMove(state, dx, dy, moved), onEnd(state, moved)
local function makeDrag(handle, onStart, onMove, onEnd)
    local active, startIn, st, moved = nil, nil, nil, 0
    handle.InputBegan:Connect(function(input)
        if active or not isPointer(input) then
            return
        end
        local s = onStart(input)
        if s then
            active, startIn, st, moved = input, input.Position, s, 0
        end
    end)
    addConn(UIS.InputChanged:Connect(function(input)
        if active and matches(active, input) then
            local d = input.Position - startIn
            moved = math.max(moved, d.Magnitude)
            onMove(st, d.X, d.Y, moved)
        end
    end))
    addConn(UIS.InputEnded:Connect(function(input)
        if active and (input == active or not isActive(active.UserInputState)) then
            active = nil
            if onEnd then
                onEnd(st, moved)
            end
        end
    end))
end

-- ---- ONE global listener pair for every slider ---------------------------------------
local SD = nil
addConn(UIS.InputChanged:Connect(function(input)
    local d = SD
    if not d or not matches(d.input, input) then
        return
    end
    local dx, dy = math.abs(input.Position.X - d.p0.X), math.abs(input.Position.Y - d.p0.Y)
    local scrolled = d.scroll and math.abs(d.scroll.CanvasPosition.Y - d.y0) > 4
    if not d.drag then
        if scrolled or (dy > 7 and dy > dx) then
            SD = nil
            if d.scroll then
                d.scroll.ScrollingEnabled = true
            end
        elseif dx > 7 and dx >= dy then
            d.drag = true
            if d.scroll then
                d.scroll.ScrollingEnabled = false
            end
            d.apply(input.Position.X)
        end
    else
        d.apply(input.Position.X)
    end
end))
addConn(UIS.InputEnded:Connect(function(input)
    local d = SD
    if d and (input == d.input or not isActive(d.input.UserInputState)) then
        if not d.drag and math.abs(input.Position.X - d.p0.X) <= 7 and math.abs(input.Position.Y - d.p0.Y) <= 7 then
            d.apply(input.Position.X)
        end
        if d.scroll then
            d.scroll.ScrollingEnabled = true
        end
        SD = nil
    end
end))

local SyncCallbacks = {}
function UI.syncAll()
    for _, fn in ipairs(SyncCallbacks) do
        pcall(fn)
    end
end

-- ============================================================================
-- [11] PANEL SHELL
-- ============================================================================
local MainGui = mk("ScreenGui", { Name = "TEAM_AKI_OBBY_Hub", IgnoreGuiInset = true, ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 1000 })
mountGui(MainGui)
local RootScale = mk("UIScale", {}, MainGui)
local BASE_W, BASE_H = 330, 400

local MainCard = mk("Frame", {
    Name = "MainCard", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(BASE_W, BASE_H),
    BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 0.12, BorderSizePixel = 0, ClipsDescendants = true,
    Active = true, Visible = false, ZIndex = 2,
}, MainGui)
corner(MainCard, 18)
stroke(MainCard, 1.4, 0.45)
mk("UIGradient", {
    Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0, Color3.fromRGB(30, 44, 72)),
        ColorSequenceKeypoint.new(0.5, Color3.fromRGB(13, 18, 30)),
        ColorSequenceKeypoint.new(1, Color3.fromRGB(20, 32, 54)),
    }),
    Rotation = 135,
}, MainCard)

local function clampPanel()
    local cam = Workspace.CurrentCamera
    if not cam then
        return
    end
    local vp = cam.ViewportSize / math.max(RootScale.Scale, 0.5)
    local maxX = math.max(vp.X * 0.5 - BASE_W * 0.5 + 40, 20)
    local maxY = math.max(vp.Y * 0.5 - BASE_H * 0.5 + 40, 20)
    local pos = MainCard.Position
    MainCard.Position = UDim2.new(0.5, math.clamp(pos.X.Offset, -maxX, maxX), 0.5, math.clamp(pos.Y.Offset, -maxY, maxY))
end

local function updateLayout()
    local cam = Workspace.CurrentCamera
    if cam then
        local vp = cam.ViewportSize
        RootScale.Scale = math.clamp(math.min((vp.X * 0.86) / BASE_W, (vp.Y * 0.80) / BASE_H), 0.55, 1.1)
        clampPanel()
    end
end

do
    local viewportConn = nil
    local function bindCam()
        if viewportConn then
            pcall(function()
                viewportConn:Disconnect()
            end)
        end
        local cam = Workspace.CurrentCamera
        if cam then
            viewportConn = addConn(cam:GetPropertyChangedSignal("ViewportSize"):Connect(updateLayout))
        end
        updateLayout()
    end
    bindCam()
    addConn(Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindCam))
end

local function pointIn(gui, pos, pad)
    local p, s = gui.AbsolutePosition, gui.AbsoluteSize
    return pos.X >= p.X - pad and pos.X <= p.X + s.X + pad and pos.Y >= p.Y - pad and pos.Y <= p.Y + s.Y + pad
end

local TabPages, TabButtons = {}, {}

do -- header (drag handle + minimize + close)
    local header = mk("Frame", {
        AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 8), Size = UDim2.new(1, -16, 0, 38),
        BackgroundColor3 = P.Card, BackgroundTransparency = 0.45, BorderSizePixel = 0,
    }, MainCard)
    corner(header, 13)
    stroke(header, 1, 0.6)
    local badge = mk("Frame", {
        AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 8, 0.5, 0), Size = UDim2.fromOffset(176, 24),
        BackgroundColor3 = P.Accent, BackgroundTransparency = 0.68, BorderSizePixel = 0,
    }, header)
    corner(badge, 8)
    stroke(badge, 1.1, 0.34, P.Glow)
    mk("TextLabel", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Font = FB, Text = PANEL_NAME, TextSize = 11.5, TextColor3 = P.Text }, badge)

    local actions = mk("Frame", { BackgroundTransparency = 1, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(62, 26) }, header)
    mk("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, HorizontalAlignment = Enum.HorizontalAlignment.Right, VerticalAlignment = Enum.VerticalAlignment.Center, Padding = UDim.new(0, 6) }, actions)
    UI.MinimizeBtn = pill(actions, "-", 26, 26, P.Soft)
    UI.MinimizeBtn.TextSize = 14
    UI.CloseBtn = pill(actions, "x", 26, 26, P.Danger)
    UI.CloseBtn.TextSize = 14

    makeDrag(header, function(input)
        if not MainCard.Visible or pointIn(UI.MinimizeBtn, input.Position, 3) or pointIn(UI.CloseBtn, input.Position, 3) then
            return nil
        end
        return { pos = MainCard.Position }
    end, function(st, dx, dy)
        local s = math.max(RootScale.Scale, 0.5)
        MainCard.Position = UDim2.new(st.pos.X.Scale, st.pos.X.Offset + dx / s, st.pos.Y.Scale, st.pos.Y.Offset + dy / s)
        clampPanel()
    end)
end

do -- tabs
    local tabBar = mk("Frame", {
        AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 52), Size = UDim2.new(1, -16, 0, 28),
        BackgroundColor3 = P.Card, BackgroundTransparency = 0.5, BorderSizePixel = 0,
    }, MainCard)
    corner(tabBar, 11)
    mk("UIPadding", { PaddingLeft = UDim.new(0, 3), PaddingRight = UDim.new(0, 3), PaddingTop = UDim.new(0, 3), PaddingBottom = UDim.new(0, 3) }, tabBar)
    local tabOrder = { "Obby", "Points", "Utils", "FPS", "Setup" }
    mk("UIGridLayout", {
        CellSize = UDim2.new(1 / #tabOrder, -3, 1, 0), CellPadding = UDim2.fromOffset(3, 0),
        HorizontalAlignment = Enum.HorizontalAlignment.Center, VerticalAlignment = Enum.VerticalAlignment.Center, SortOrder = Enum.SortOrder.LayoutOrder,
    }, tabBar)
    local holder = mk("Frame", {
        AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 86), Size = UDim2.new(1, -16, 1, -94), BackgroundTransparency = 1,
    }, MainCard)

    local function switchTab(name)
        S.ActiveTab = name
        for n, page in pairs(TabPages) do
            page.Visible = (n == name)
        end
        for n, btn in pairs(TabButtons) do
            local act = (n == name)
            btn.BackgroundColor3 = act and P.Accent or P.Card
            btn.BackgroundTransparency = act and 0.32 or 1
            btn.TextColor3 = act and P.Text or P.Sub
        end
        UI.markListDirty()
    end

    for idx, name in ipairs(tabOrder) do
        local page = mk("ScrollingFrame", {
            AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1,
            BorderSizePixel = 0, ScrollBarThickness = 4, ScrollBarImageColor3 = P.Accent, ScrollBarImageTransparency = 0.35,
            ElasticBehavior = Enum.ElasticBehavior.WhenScrollable, CanvasSize = UDim2.fromOffset(0, 0),
            AutomaticCanvasSize = Enum.AutomaticSize.Y, Visible = (name == S.ActiveTab),
        }, holder)
        mk("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, HorizontalAlignment = Enum.HorizontalAlignment.Center, Padding = UDim.new(0, 6) }, page)
        mk("UIPadding", { PaddingTop = UDim.new(0, 2), PaddingBottom = UDim.new(0, 10), PaddingLeft = UDim.new(0, 1), PaddingRight = UDim.new(0, 6) }, page)
        TabPages[name] = page

        local act = (name == S.ActiveTab)
        local btn = mk("TextButton", {
            LayoutOrder = idx, Font = FM, Text = name, TextSize = 10, AutoButtonColor = false, BorderSizePixel = 0,
            BackgroundColor3 = act and P.Accent or P.Card, BackgroundTransparency = act and 0.32 or 1, TextColor3 = act and P.Text or P.Sub,
        }, tabBar)
        corner(btn, 8)
        btn.Activated:Connect(function()
            switchTab(name)
        end)
        TabButtons[name] = btn
    end
end

-- ============================================================================
-- [12] COMPONENT BUILDERS
-- ============================================================================
local function addSection(page, order, title)
    local h = mk("Frame", { LayoutOrder = order, Size = UDim2.new(1, 0, 0, 20), BackgroundTransparency = 1 }, page)
    corner(mk("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 2, 0.5, 0), Size = UDim2.fromOffset(3, 10), BackgroundColor3 = P.Glow, BorderSizePixel = 0 }, h), -1)
    local l = label(h, string.upper(title), 10, FB, P.Edge)
    l.AnchorPoint, l.Position, l.Size = Vector2.new(0, 0.5), UDim2.new(0, 10, 0.5, 0), UDim2.new(1, -12, 1, 0)
    mk("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 2, 1, 0), Size = UDim2.new(1, -4, 0, 1), BackgroundColor3 = P.Edge, BackgroundTransparency = 0.8, BorderSizePixel = 0 }, h)
    return h, l
end

-- card with a title (+ optional subtitle) reserving rightW pixels for controls
local function titled(page, order, title, sub, rightW)
    local r = card(page, sub and 44 or 36, order)
    local l = label(r, title, 12, FM, P.Text)
    l.AnchorPoint, l.Position, l.Size = Vector2.new(0, 0.5), UDim2.new(0, 0, sub and 0.28 or 0.5, 0), UDim2.new(1, -rightW, 0, 16)
    if sub then
        local s = label(r, sub, 10, FR, P.Sub)
        s.AnchorPoint, s.Position, s.Size = Vector2.new(0, 0.5), UDim2.new(0, 0, 0.76, 0), UDim2.new(1, -rightW, 0, 13)
    end
    return r, l
end

local function addToggle(page, order, title, sub, get, set)
    local r = titled(page, order, title, sub, 50)
    local sw = mk("TextButton", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.fromOffset(40, 22), Text = "", AutoButtonColor = false, BorderSizePixel = 0 }, r)
    corner(sw, -1)
    local knob = mk("Frame", { AnchorPoint = Vector2.new(0, 0.5), Size = UDim2.fromOffset(16, 16), BackgroundColor3 = P.Text, BorderSizePixel = 0 }, sw)
    corner(knob, -1)
    local function sync()
        local on = get()
        sw.BackgroundColor3 = on and P.Glow or P.Off
        sw.BackgroundTransparency = on and 0.14 or 0.38
        knob.Position = on and UDim2.new(1, -19, 0.5, 0) or UDim2.new(0, 3, 0.5, 0)
    end
    sync()
    SyncCallbacks[#SyncCallbacks + 1] = sync
    tap(sw, page, function()
        set(not get())
        UI.syncAll()
        scheduleSave()
    end)
end

local function addAction(page, order, title, sub, btnText, cb, accent, w)
    w = w or 74
    local r = titled(page, order, title, sub, w + 8)
    local b = pill(r, btnText, w, 24, accent or P.Accent)
    b.AnchorPoint, b.Position = Vector2.new(1, 0.5), UDim2.new(1, 0, 0.5, 0)
    tap(b, page, function()
        cb(b)
    end)
    return r, b
end

local function addSegment(page, order, title, options, get, set)
    local r = card(page, 36, order)
    local l = label(r, title, 12, FM, P.Text)
    l.AnchorPoint, l.Position, l.Size = Vector2.new(0, 0.5), UDim2.new(0, 0, 0.5, 0), UDim2.new(1, -(#options * 50 + 6), 0, 16)
    local btns = {}
    for i, opt in ipairs(options) do
        local b = pill(r, opt, 46, 24)
        b.AnchorPoint, b.Position = Vector2.new(1, 0.5), UDim2.new(1, -((#options - i) * 50), 0.5, 0)
        btns[opt] = b
        tap(b, page, function()
            set(opt)
            UI.syncAll()
            scheduleSave()
        end)
    end
    SyncCallbacks[#SyncCallbacks + 1] = function()
        for opt, b in pairs(btns) do
            local on = (get() == opt)
            b.BackgroundColor3 = on and P.Accent or P.Soft
            b.BackgroundTransparency = on and 0.2 or 0.45
        end
    end
    UI.syncAll()
end

local function addInput(page, order, placeholder, btnText, cb)
    local r = card(page, 38, order)
    local box = textbox(r, placeholder)
    box.AnchorPoint, box.Position, box.Size = Vector2.new(0, 0.5), UDim2.new(0, 0, 0.5, 0), UDim2.new(1, -86, 0, 24)
    local b = pill(r, btnText, 78, 24, P.Accent)
    b.AnchorPoint, b.Position = Vector2.new(1, 0.5), UDim2.new(1, 0, 0.5, 0)
    tap(b, page, function()
        cb(box)
    end)
    return box
end

local function addSlider(page, order, title, lo, hi, step, fmt, get, set)
    local r = card(page, 52, order)
    local l = label(r, title, 12, FM, P.Text)
    l.Size = UDim2.new(1, -112, 0, 18)
    local minus = pill(r, "-", 22, 20)
    minus.AnchorPoint, minus.Position, minus.TextSize = Vector2.new(1, 0), UDim2.new(1, -84, 0, 0), 13
    local plus = pill(r, "+", 22, 20)
    plus.AnchorPoint, plus.Position, plus.TextSize = Vector2.new(1, 0), UDim2.new(1, 0, 0, 0), 13
    local val = label(r, "", 11, FC, P.Glow)
    val.AnchorPoint, val.Position, val.Size, val.TextXAlignment = Vector2.new(1, 0), UDim2.new(1, -24, 0, 0), UDim2.fromOffset(58, 20), Enum.TextXAlignment.Center
    local hit = mk("TextButton", { BackgroundTransparency = 1, Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, 2), Size = UDim2.new(1, 0, 0, 24) }, r)
    local track = mk("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(1, 0, 0, 6), BackgroundColor3 = P.Off, BackgroundTransparency = 0.4, BorderSizePixel = 0 }, hit)
    corner(track, -1)
    local fill = mk("Frame", { Size = UDim2.fromScale(0.5, 1), BackgroundColor3 = P.Accent, BorderSizePixel = 0 }, track)
    corner(fill, -1)
    local thumb = mk("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(14, 14), BackgroundColor3 = P.Text, BorderSizePixel = 0 }, track)
    corner(thumb, -1)
    stroke(thumb, 1.2, 0.3, P.Accent)

    local function sync()
        local v = math.clamp(get(), lo, hi)
        local ratio = (v - lo) / math.max(hi - lo, 0.0001)
        fill.Size = UDim2.fromScale(ratio, 1)
        thumb.Position = UDim2.fromScale(ratio, 0.5)
        val.Text = fmt(v)
    end
    sync()
    SyncCallbacks[#SyncCallbacks + 1] = sync

    local function apply(raw)
        local stepped = math.round((raw - lo) / step) * step + lo
        set(math.clamp(math.round(stepped * 1000) / 1000, lo, hi))
        sync()
        scheduleSave()
    end
    local function fromX(x)
        apply(lo + (hi - lo) * math.clamp((x - track.AbsolutePosition.X) / math.max(track.AbsoluteSize.X, 1), 0, 1))
    end
    tap(minus, page, function()
        apply(get() - step)
    end)
    tap(plus, page, function()
        apply(get() + step)
    end)
    hit.InputBegan:Connect(function(input)
        if SD or input.UserInputState ~= Enum.UserInputState.Begin or not isPointer(input) then
            return
        end
        SD = { input = input, p0 = input.Position, scroll = page, y0 = page.CanvasPosition.Y, apply = fromX, drag = false }
        if input.UserInputType == Enum.UserInputType.MouseButton1 then
            SD.drag = true
            page.ScrollingEnabled = false
            fromX(input.Position.X)
        end
    end)
end

-- list row: title + subtitle + up to 4 small buttons { {text, accent, callback}, ... }
local function addListRow(page, order, title, sub, buttons, color)
    local r = card(page, 40, order)
    local reserve = #buttons * 36 + 4
    local t = label(r, title, 11.5, FM, color or P.Text)
    t.AnchorPoint, t.Position, t.Size = Vector2.new(0, 0.5), UDim2.new(0, 0, 0.30, 0), UDim2.new(1, -reserve, 0, 15)
    local s = label(r, sub or "", 9.5, FR, P.Sub)
    s.AnchorPoint, s.Position, s.Size = Vector2.new(0, 0.5), UDim2.new(0, 0, 0.74, 0), UDim2.new(1, -reserve, 0, 12)
    local btns = {}
    for i, def in ipairs(buttons) do
        local b = pill(r, def[1], 32, 24, def[2])
        b.AnchorPoint, b.Position, b.TextSize = Vector2.new(1, 0.5), UDim2.new(1, -((#buttons - i) * 36), 0.5, 0), 9.5
        tap(b, page, def[3])
        btns[i] = b
    end
    return r, t, s, btns
end

-- ============================================================================
-- [13] TAB PAGES
-- ============================================================================
local statusLabels = {}

-- ----------------------------------------------------------------- OBBY ------
do
    local page = TabPages["Obby"]
    addSection(page, 1, "Status")
    local c = card(page, 66, 2)
    for i, n in ipairs({ "Checkpoints", "Next target", "Status" }) do
        local y = (i - 1) * 18
        local l = label(c, n, 11, FR, P.Sub)
        l.Position, l.Size = UDim2.fromOffset(0, y), UDim2.fromOffset(86, 16)
        local v = label(c, "-", 11, FC, i == 3 and P.Glow or P.Text)
        v.Position, v.Size, v.TextXAlignment = UDim2.fromOffset(88, y), UDim2.new(1, -88, 0, 16), Enum.TextXAlignment.Right
        statusLabels[i] = v
    end

    addSection(page, 3, "Teleport / Fly to Checkpoints")
    addAction(page, 4, "TP to Next Stage", "Instantly to the next unvisited checkpoint", "TP", function()
        runNext("tp")
    end)
    addAction(page, 5, "Fly to Next Checkpoint", "Solid flight - climbs over / ghosts only if blocked", "FLY", function()
        runNext("fly")
    end)
    addToggle(page, 6, "Auto TP All Stages", "Runs every checkpoint in order", function()
        return S.AutoTP
    end, function(v)
        if v then
            startRun("auto", "tp")
        else
            stopAll()
        end
    end)
    addToggle(page, 7, "Auto Fly All Checkpoints", "Flies every checkpoint in order", function()
        return S.AutoFly
    end, function(v)
        if v then
            startRun("auto", "fly")
        else
            stopAll()
        end
    end)
    addSlider(page, 8, "Delay Between Targets", 0, 5, 0.05, function(v)
        return string.format("%.2fs", v)
    end, function()
        return S.Delay
    end, function(v)
        S.Delay = v
    end)
    addSlider(page, 9, "Fly Speed (all flying)", 10, 500, 5, function(v)
        return string.format("%d st/s", v)
    end, function()
        return S.FlySpeed
    end, function(v)
        S.FlySpeed = v
    end)
    addAction(page, 10, "Stop Everything", "Cancels TP / fly / route runs", "STOP", stopAll, P.Danger)

    addSection(page, 11, "Auto Rescan")
    addToggle(page, 12, "Auto Rescan When Done", "Rescans once every checkpoint is done", function()
        return S.AutoRescan
    end, function(v)
        S.AutoRescan = v
        CP.DoneSince = nil
    end)
    addSlider(page, 13, "Rescan Delay", 3, 120, 1, function(v)
        return string.format("%ds", v)
    end, function()
        return S.RescanDelay
    end, function(v)
        S.RescanDelay = v
        CP.DoneSince = nil
    end)
end

-- --------------------------------------------------------------- POINTS ------
local PointsPage = TabPages["Points"]
local pointsHeader, cpHeader, pagerLabel
local Sel = nil          -- point being edited
local PageNo, PAGE = 1, 20
local dyn, cpRows = {}, {}
local listDirty, stateDirty, clearArmed = true, false, 0
local Ed = {}

UI.markListDirty = function()
    listDirty = true
end
UI.markState = function()
    stateDirty = true
end

local function indexOf(p)
    for i, q in ipairs(Points) do
        if q == p then
            return i
        end
    end
    return nil
end

local function trim(s)
    return (string.gsub(string.gsub(s, "^%s+", ""), "%s+$", ""))
end

local function loadEditor()
    if Sel and not indexOf(Sel) then
        Sel = nil
    end
    local p = Sel
    Ed.title.Text = p and ("EDITING #" .. indexOf(p)) or "Press EDIT on a point to configure it"
    Ed.name.Text = p and p.Name or ""
    Ed.speed.Text = (p and p.Speed) and tostring(p.Speed) or ""
    Ed.delay.Text = (p and p.Delay) and tostring(p.Delay) or ""
    Ed.mode.Text = p and p.Mode or "TP"
    Ed.on.Text = (p and p.On == false) and "OFF" or "ON"
    Ed.on.BackgroundColor3 = (p and p.On == false) and P.Off or P.Glow
end

local function edited()
    scheduleSave()
    UI.markListDirty()
    loadEditor()
end

local function pointSub(p)
    local s = string.format("%.0f, %.0f, %.0f", p.Pos.X, p.Pos.Y, p.Pos.Z)
    s = s .. "  |  " .. p.Mode
    if p.Mode == "FLY" then
        s = s .. " " .. string.format("%g", p.Speed or S.FlySpeed)
    end
    s = s .. "  d" .. string.format("%g", p.Delay or S.Delay)
    if p.On == false then
        s = s .. "  OFF"
    end
    return s
end

local function rebuildLists()
    listDirty, stateDirty = false, false
    for _, r in ipairs(dyn) do
        r:Destroy()
    end
    dyn, cpRows = {}, {}
    pointsHeader.Text = "MY POINTS (" .. #Points .. ")"

    for i, p in ipairs(Points) do
        local row = addListRow(PointsPage, 100 + i, i .. ". " .. p.Name, pointSub(p), {
            { "TP", P.Accent, function()
                runSingle("tp", p)
            end },
            { "FLY", P.Glow, function()
                runSingle("fly", p, p.Speed)
            end },
            { "EDIT", P.Amber, function()
                Sel = p
                loadEditor()
                UI.markListDirty()
            end },
        }, (p == Sel) and P.Glow or (p.On == false and P.Sub or P.Text))
        dyn[#dyn + 1] = row
    end

    local pages = math.max(1, math.ceil(#CP.List / PAGE))
    PageNo = math.clamp(PageNo, 1, pages)
    pagerLabel.Text = "Page " .. PageNo .. "/" .. pages
    for i = (PageNo - 1) * PAGE + 1, math.min(#CP.List, PageNo * PAGE) do
        local e = CP.List[i]
        local row, t, s, btns = addListRow(PointsPage, 300 + i, i .. ". " .. e.Name, "", {
            { "TP", P.Accent, function()
                runSingle("tp", e)
            end },
            { "FLY", P.Glow, function()
                runSingle("fly", e)
            end },
            { "SKIP", P.Amber, function()
                CP.Skipped[e.Sig] = (not CP.Skipped[e.Sig]) or nil
                UI.markState()
            end },
        })
        dyn[#dyn + 1] = row
        cpRows[#cpRows + 1] = { e = e, title = t, sub = s, skip = btns[3] }
    end
    UI.markState()
end

local function refreshStates()
    stateDirty = false
    local total, done = countProgress()
    cpHeader.Text = "DETECTED CHECKPOINTS (" .. done .. "/" .. total .. ")"
    for _, r in ipairs(cpRows) do
        local e = r.e
        local sk, vis = CP.Skipped[e.Sig], CP.Visited[e.Sig]
        r.sub.Text = (e.Num and ("#" .. e.Num .. "  ") or "") .. (sk and "skipped" or (vis and "done" or "pending"))
        r.title.TextColor3 = sk and P.Sub or (vis and P.Glow or P.Text)
        r.skip.Text = sk and "USE" or "SKIP"
    end
end

do
    local page = PointsPage
    local _, l1 = addSection(page, 1, "My Points")
    pointsHeader = l1
    addInput(page, 2, "Point name (optional)", "ADD HERE", function(box)
        local _, root = getChar()
        if not root then
            State.Status = "Character not ready"
            return
        end
        local txt = trim(box.Text)
        if txt == "" then
            txt = "Point " .. (#Points + 1)
        end
        Points[#Points + 1] = newPoint(string.sub(txt, 1, 28), root.Position)
        Sel = Points[#Points]
        box.Text = ""
        loadEditor()
        scheduleSave()
        UI.markListDirty()
    end)
    addSegment(page, 3, "Route Mode", { "AUTO", "TP", "FLY" }, function()
        return S.RouteMode
    end, function(v)
        S.RouteMode = v
    end)
    addToggle(page, 4, "Run Route", "Visits all ON points in list order", function()
        return S.RouteRun
    end, function(v)
        if v then
            startRun("route", "route")
        else
            stopAll()
        end
    end)
    addToggle(page, 5, "Loop Route", nil, function()
        return S.RouteLoop
    end, function(v)
        S.RouteLoop = v
    end)
    addAction(page, 6, "Clear All Points", "Tap twice to confirm", "CLEAR", function(btn)
        if os.clock() - clearArmed < 2.5 then
            Points, Sel, clearArmed = {}, nil, 0
            btn.Text = "CLEAR"
            loadEditor()
            scheduleSave()
            UI.markListDirty()
        else
            clearArmed = os.clock()
            btn.Text = "SURE?"
            task.delay(2.5, function()
                if btn.Parent and os.clock() - clearArmed >= 2.4 then
                    btn.Text = "CLEAR"
                end
            end)
        end
    end, P.Danger)
    local _, l = addSection(page, 7, "Point Editor")
    l.Text = "POINT EDITOR  (blank speed / delay = global)"

    -- editor card ---------------------------------------------------------------
    local c = card(page, 132, 8)
    Ed.title = label(c, "", 10.5, FB, P.Glow)
    Ed.title.Size = UDim2.new(1, 0, 0, 14)
    Ed.name = textbox(c, "Point name")
    Ed.name.Position, Ed.name.Size = UDim2.fromOffset(0, 18), UDim2.new(1, 0, 0, 24)
    local ls = label(c, "Speed", 10.5, FR, P.Sub)
    ls.Position, ls.Size = UDim2.fromOffset(0, 48), UDim2.fromOffset(38, 24)
    Ed.speed = textbox(c, "default")
    Ed.speed.Position, Ed.speed.Size = UDim2.fromOffset(38, 48), UDim2.new(0.5, -44, 0, 24)
    local ld = label(c, "Delay", 10.5, FR, P.Sub)
    ld.Position, ld.Size = UDim2.new(0.5, 0, 0, 48), UDim2.fromOffset(38, 24)
    Ed.delay = textbox(c, "default")
    Ed.delay.Position, Ed.delay.Size = UDim2.new(0.5, 38, 0, 48), UDim2.new(0.5, -38, 0, 24)
    local hint = label(c, "Speed = studs/s (FLY only)   Delay = seconds after arriving", 9, FR, P.Sub)
    hint.Position, hint.Size = UDim2.fromOffset(0, 76), UDim2.new(1, 0, 0, 12)
    local br = mk("Frame", { BackgroundTransparency = 1, Position = UDim2.fromOffset(0, 94), Size = UDim2.new(1, 0, 0, 24) }, c)
    mk("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, br)
    local function eb(text, accent, order, fn)
        local b = pill(br, text, 44, 24, accent)
        b.LayoutOrder = order
        tap(b, page, function()
            if Sel and indexOf(Sel) then
                fn(Sel)
            end
        end)
        return b
    end
    Ed.mode = eb("TP", P.Accent, 1, function(p)
        p.Mode = (p.Mode == "TP") and "FLY" or "TP"
        edited()
    end)
    Ed.on = eb("ON", P.Glow, 2, function(p)
        p.On = (p.On == false)
        edited()
    end)
    eb("UP", P.Soft, 3, function(p)
        local i = indexOf(p)
        if i > 1 then
            Points[i], Points[i - 1] = Points[i - 1], Points[i]
            edited()
        end
    end)
    eb("DN", P.Soft, 4, function(p)
        local i = indexOf(p)
        if i < #Points then
            Points[i], Points[i + 1] = Points[i + 1], Points[i]
            edited()
        end
    end)
    eb("SET", P.Amber, 5, function(p)
        local _, root = getChar()
        if root then
            p.Pos = root.Position
            edited()
        end
    end)
    eb("DEL", P.Danger, 6, function(p)
        table.remove(Points, indexOf(p))
        Sel = nil
        edited()
    end)
    Ed.name.FocusLost:Connect(function()
        local txt = trim(Ed.name.Text)
        if Sel and txt ~= "" then
            Sel.Name = string.sub(txt, 1, 28)
        end
        edited()
    end)
    Ed.speed.FocusLost:Connect(function()
        if Sel then
            local txt = trim(Ed.speed.Text)
            local v = tonumber(txt)
            if txt == "" then
                Sel.Speed = nil
            elseif v then
                Sel.Speed = math.clamp(v, 5, 1000)
            end
        end
        edited()
    end)
    Ed.delay.FocusLost:Connect(function()
        if Sel then
            local txt = trim(Ed.delay.Text)
            local v = tonumber(txt)
            if txt == "" then
                Sel.Delay = nil
            elseif v then
                Sel.Delay = math.clamp(v, 0, 120)
            end
        end
        edited()
    end)
    loadEditor()

    -- detected checkpoints ---------------------------------------------------------
    local _, l2 = addSection(page, 299, "Detected Checkpoints")
    cpHeader = l2
    local pr = card(page, 36, 300)
    pagerLabel = label(pr, "Page 1/1", 11, FC, P.Text)
    pagerLabel.AnchorPoint, pagerLabel.Position, pagerLabel.Size = Vector2.new(0, 0.5), UDim2.new(0, 0, 0.5, 0), UDim2.new(1, -130, 0, 16)
    local function pg(text, x, w, accent, fn)
        local b = pill(pr, text, w, 24, accent)
        b.AnchorPoint, b.Position = Vector2.new(1, 0.5), UDim2.new(1, -x, 0.5, 0)
        tap(b, page, fn)
    end
    pg("IMPORT", 0, 56, P.Glow, function()
        local _, root, hum = getChar()
        if not root then
            State.Status = "Character not ready"
            return
        end
        for _, e in ipairs(CP.List) do
            local want = e.Part.Parent and not CP.Skipped[e.Sig] and standPos(e, root, hum)
            if want then
                local dup = false
                for _, q in ipairs(Points) do
                    if (q.Pos - want).Magnitude < 1.5 then
                        dup = true
                        break
                    end
                end
                if not dup then
                    Points[#Points + 1] = newPoint(string.sub(e.Name .. (e.Num and (" #" .. e.Num) or ""), 1, 28), want)
                end
            end
        end
        scheduleSave()
        UI.markListDirty()
    end)
    pg(">", 60, 28, P.Soft, function()
        PageNo = PageNo + 1
        UI.markListDirty()
    end)
    pg("<", 92, 28, P.Soft, function()
        PageNo = math.max(1, PageNo - 1)
        UI.markListDirty()
    end)
end

-- ---------------------------------------------------------------- UTILS ------
do
    local page = TabPages["Utils"]
    addSection(page, 1, "Free Fly")
    addToggle(page, 2, "Fly", "Joystick = move, camera = direction", function()
        return S.FreeFly
    end, setFreeFly)
    addSlider(page, 3, "Fly Speed (all flying)", 10, 500, 5, function(v)
        return string.format("%d st/s", v)
    end, function()
        return S.FlySpeed
    end, function(v)
        S.FlySpeed = v
    end)
    addToggle(page, 4, "Fly Noclip", "OFF = solid (bump into walls) - applies to all flying", function()
        return S.FlyGhost
    end, function(v)
        S.FlyGhost = v
        if Fly.Active then
            Fly.applyNoclip()
        end
    end)
    addToggle(page, 5, "Damage Shield", "Ignore touch damage while flying (also touch triggers)", function()
        return S.FlyGuard
    end, function(v)
        S.FlyGuard = v
        if Fly.Active then
            Fly.applyNoclip()
        end
    end)
    addToggle(page, 6, "Up / Down Buttons", "Show UP / DOWN pad while flying", function()
        return S.FlyPad
    end, function(v)
        S.FlyPad = v
        UI.refreshFlyPad()
    end)

    addSection(page, 10, "Movement")
    addToggle(page, 11, "Speed Boost", nil, function()
        return S.SpeedOn
    end, function(v)
        S.SpeedOn = v
    end)
    addSlider(page, 12, "Walk Speed", 16, 200, 2, function(v)
        return string.format("%d", v)
    end, function()
        return S.WalkSpeed
    end, function(v)
        S.WalkSpeed = v
    end)
    addToggle(page, 13, "Jump Height", nil, function()
        return S.JumpOn
    end, function(v)
        S.JumpOn = v
    end)
    addSlider(page, 14, "Jump Studs", 7, 120, 1, function(v)
        return string.format("%d", v)
    end, function()
        return S.JumpHeight
    end, function(v)
        S.JumpHeight = v
    end)
    addToggle(page, 15, "Infinite Jump", "Jump again in mid-air", function()
        return S.InfJump
    end, function(v)
        S.InfJump = v
    end)
    addToggle(page, 16, "Bunny Hop", "Auto-jump while moving on ground", function()
        return S.Bunny
    end, function(v)
        S.Bunny = v
    end)
    addToggle(page, 17, "Noclip", "Walk through walls", function()
        return S.Noclip
    end, function(v)
        S.Noclip = v
        Noclip.set("util", v, true, false)
    end)

    addSection(page, 20, "Visual")
    addToggle(page, 21, "Fullbright", "Bright, shadow-free lighting", function()
        return S.Fullbright
    end, Fullbright.set)
end

-- ------------------------------------------------------------------ FPS ------
do
    local page = TabPages["FPS"]
    addSection(page, 1, "Performance Mode")
    addToggle(page, 2, "Max FPS Mode", "Low quality, no shadows/effects/particles", function()
        return S.Perf
    end, Perf.set)
    addToggle(page, 3, "Hide Textures & Decals", "Applies the next time Max FPS is enabled", function()
        return S.PerfTextures
    end, function(v)
        S.PerfTextures = v
    end)
    addToggle(page, 4, "Hide Other Players", "Big FPS gain on full servers", function()
        return S.PerfPlayers
    end, Perf.hidePlayers)
    addToggle(page, 5, "Unlock FPS Cap", type(setfpscap) == "function" and "Removes the 60 FPS limit" or "Not supported by this executor", function()
        return S.FpsUnlock
    end, Perf.fpsUnlock)
    addSection(page, 10, "Monitor")
    addToggle(page, 11, "FPS / Ping HUD", "Small live readout", function()
        return S.Stats
    end, function(v)
        S.Stats = v
        Stat.acc, Stat.frames = 0, 0
        UI.refreshHud()
    end)
    addToggle(page, 12, "Lock HUD Position", "Off = drag the HUD anywhere", function()
        return S.StatsLocked
    end, function(v)
        S.StatsLocked = v
        UI.refreshHud()
    end)
    addSlider(page, 13, "HUD Size", 0.6, 2.5, 0.1, function(v)
        return string.format("x%.1f", v)
    end, function()
        return S.StatsScale
    end, function(v)
        S.StatsScale = v
        UI.refreshHud()
    end)
    addAction(page, 14, "Reset HUD Position", nil, "RESET", function()
        S.StatsPosX, S.StatsPosY = 0.5, 0.012
        UI.refreshHud()
        scheduleSave()
    end, P.Amber)
end

-- ---------------------------------------------------------------- SETUP ------
do
    local page = TabPages["Setup"]
    addSection(page, 1, "Registration")
    addSlider(page, 2, "Checkpoint Dwell", 0.05, 2, 0.05, function(v)
        return string.format("%.2fs", v)
    end, function()
        return S.Dwell
    end, function(v)
        S.Dwell = v
    end)
    addToggle(page, 3, "Force Touch Signal", "Fires touch events when available", function()
        return S.ForceTouch
    end, function(v)
        S.ForceTouch = v
    end)
    addSection(page, 10, "Checkpoint Scanner")
    addAction(page, 11, "Rescan Workspace", "Looks for checkpoints again", "RESCAN", function()
        State.Status = "Rescanning..."
        task.spawn(function()
            rescanNow()
            pcall(rebuildList)
            State.Status = "Scan done"
        end)
    end)
    addAction(page, 12, "Reset Progress", "Start from the first checkpoint again", "RESET", function()
        CP.Visited, CP.Tries = {}, {}
        UI.markState()
        State.Status = "Progress reset"
    end, P.Amber)
    addAction(page, 13, "Clear Skip List", nil, "CLEAR", function()
        CP.Skipped = {}
        UI.markState()
    end, P.Amber)
end

-- ============================================================================
-- [14] FLOATING PILL, FLY PAD, STATS HUD
-- ============================================================================
local function setPanelVisible(v)
    MainCard.Visible = v
    if v then
        clampPanel()
        UI.markListDirty()
    end
end

local Pill = mk("TextButton", {
    Name = "TEAM_AKI_OBBY_Pill", AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 12, 0.22, 0), Size = UDim2.fromOffset(160, 30),
    Font = FB, Text = PANEL_NAME, TextSize = 10.5, TextColor3 = P.Text, AutoButtonColor = false, Visible = false, ZIndex = 20,
    BackgroundColor3 = P.Base, BackgroundTransparency = 0.3, BorderSizePixel = 0,
}, MainGui)
corner(Pill, -1)
stroke(Pill, 1.4, 0.3, P.Glow)

makeDrag(Pill, function()
    return { pos = Pill.Position }
end, function(st, dx, dy, moved)
    if moved > 6 then
        local s = math.max(RootScale.Scale, 0.5)
        Pill.Position = UDim2.new(st.pos.X.Scale, st.pos.X.Offset + dx / s, st.pos.Y.Scale, st.pos.Y.Offset + dy / s)
    end
end, function(_, moved)
    if moved <= 7 then
        setPanelVisible(not MainCard.Visible)
    end
end)
tap(UI.MinimizeBtn, nil, function()
    setPanelVisible(false)
end)

-- Up / Down pad for free fly
local FlyPad = mk("Frame", { BackgroundTransparency = 1, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -14, 0.5, 0), Size = UDim2.fromOffset(54, 98), Visible = false, ZIndex = 20 }, MainGui)
do
    local held = {}
    for _, def in ipairs({ { "UP", 0, "Up" }, { "DOWN", 52, "Down" } }) do
        local b = mk("TextButton", {
            Position = UDim2.fromOffset(0, def[2]), Size = UDim2.fromOffset(54, 46), Font = FB, Text = def[1], TextSize = 12, TextColor3 = P.Text,
            AutoButtonColor = false, BackgroundColor3 = P.Base, BackgroundTransparency = 0.3, BorderSizePixel = 0,
        }, FlyPad)
        corner(b, 14)
        stroke(b, 1.1, 0.4)
        b.InputBegan:Connect(function(input)
            if isPointer(input) then
                held[def[3]] = input
                Fly[def[3]] = true
            end
        end)
    end
    addConn(UIS.InputEnded:Connect(function(input)
        for key, tr in pairs(held) do
            if tr == input or not isActive(tr.UserInputState) then
                held[key] = nil
                Fly[key] = false
            end
        end
    end))
end
UI.refreshFlyPad = function()
    FlyPad.Visible = S.FreeFly and S.FlyPad and not State.Unloaded
end

-- PC keys: Space = up, Shift / Ctrl = down
local function flyKey(input, state)
    local k = input.KeyCode
    if k == Enum.KeyCode.Space then
        Fly.KUp = state
    elseif k == Enum.KeyCode.LeftShift or k == Enum.KeyCode.LeftControl then
        Fly.KDown = state
    end
end
addConn(UIS.InputBegan:Connect(function(input, processed)
    if not processed and S.FreeFly and not State.Unloaded then
        flyKey(input, true)
    end
end))
addConn(UIS.InputEnded:Connect(function(input)
    flyKey(input, false)
end))

-- stats HUD (own ScreenGui so it is independent of the panel scale)
local HudGui = mk("ScreenGui", { Name = "TEAM_AKI_OBBY_Hud", IgnoreGuiInset = true, ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 1001 })
mountGui(HudGui)
local StatsHud = mk("TextLabel", {
    Name = "StatsHud", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromScale(S.StatsPosX, S.StatsPosY), Size = UDim2.fromOffset(150, 22),
    Font = FC, Text = "FPS 60 | 0ms", TextSize = 11.5, TextColor3 = P.Glow, Visible = false, Active = false, ZIndex = 20,
    BackgroundColor3 = P.Base, BackgroundTransparency = 0.35, BorderSizePixel = 0,
}, HudGui)
corner(StatsHud, -1)
local HudStroke = stroke(StatsHud, 1.1, 0.5)
local HudScale = mk("UIScale", { Scale = S.StatsScale }, StatsHud)

UI.refreshHud = function()
    S.StatsScale = math.clamp(S.StatsScale, 0.6, 2.5)
    StatsHud.Visible = S.Stats
    StatsHud.Active = S.Stats and not S.StatsLocked
    StatsHud.Position = UDim2.fromScale(S.StatsPosX, S.StatsPosY)
    HudScale.Scale = S.StatsScale
    HudStroke.Color = S.StatsLocked and P.Edge or P.Amber
    HudStroke.Transparency = S.StatsLocked and 0.5 or 0.05
    StatsHud.TextColor3 = S.StatsLocked and P.Glow or P.Amber
    StatsHud.Text = "FPS " .. Stat.fps .. " | " .. Stat.ping .. "ms"
end

makeDrag(StatsHud, function()
    if S.StatsLocked then
        return nil
    end
    return { x = S.StatsPosX, y = S.StatsPosY }
end, function(st, dx, dy)
    local cam = Workspace.CurrentCamera
    if cam then
        local vp = cam.ViewportSize
        S.StatsPosX = math.clamp(st.x + dx / math.max(vp.X, 1), 0.03, 0.97)
        S.StatsPosY = math.clamp(st.y + dy / math.max(vp.Y, 1), 0, 0.96)
        StatsHud.Position = UDim2.fromScale(S.StatsPosX, S.StatsPosY)
    end
end, scheduleSave)

-- ============================================================================
-- [15] UNLOAD, LOADER, MASTER LOOP & STARTUP
-- ============================================================================
local function unload()
    if State.Unloaded then
        return
    end
    State.Unloaded = true
    Runner.Token = Runner.Token + 1
    pcall(Fly.enable, false)
    Noclip.R = {}
    pcall(Noclip.refresh)
    pcall(restoreSpeed)
    pcall(restoreJump)
    if S.Fullbright then
        pcall(Fullbright.set, false)
    end
    if S.Perf then
        pcall(Perf.set, false)
    end
    if S.PerfPlayers then
        pcall(Perf.hidePlayers, false)
    end
    if S.FpsUnlock then
        pcall(Perf.fpsUnlock, false)
    end
    saveNow()
    for _, c in ipairs(Conns) do
        pcall(function()
            c:Disconnect()
        end)
    end
    if Char.Conn then
        pcall(function()
            Char.Conn:Disconnect()
        end)
    end
    pcall(function() MainGui:Destroy() end)
    pcall(function() HudGui:Destroy() end)
    if UI.LoaderGui then
        pcall(function() UI.LoaderGui:Destroy() end)
    end
    env.TEAM_AKI_OBBY_UNLOAD = nil
end
env.TEAM_AKI_OBBY_UNLOAD = unload
tap(UI.CloseBtn, nil, unload)

local function runLoader(onDone)
    local gui = mk("ScreenGui", { Name = "TEAM_AKI_OBBY_Loader", IgnoreGuiInset = true, ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 1050 })
    mountGui(gui)
    UI.LoaderGui = gui
    mk("UIScale", { Scale = RootScale.Scale }, gui)
    local c = mk("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(292, 96),
        BackgroundColor3 = P.Base, BackgroundTransparency = 0.2, BorderSizePixel = 0,
    }, gui)
    corner(c, 18)
    stroke(c, 1.35, 0.44)
    local t1 = label(c, PANEL_NAME, 16, FB, P.Text)
    t1.Position, t1.Size = UDim2.fromOffset(18, 14), UDim2.new(1, -36, 0, 22)
    local status = label(c, "Scanning checkpoints...", 10.5, FR, P.Sub)
    status.Position, status.Size = UDim2.fromOffset(18, 42), UDim2.new(1, -36, 0, 14)
    local track = mk("Frame", { Position = UDim2.fromOffset(18, 68), Size = UDim2.new(1, -36, 0, 8), BackgroundColor3 = P.Off, BackgroundTransparency = 0.4, BorderSizePixel = 0 }, c)
    corner(track, -1)
    local fill = mk("Frame", { Size = UDim2.fromScale(0.04, 1), BackgroundColor3 = P.Glow, BorderSizePixel = 0 }, track)
    corner(fill, -1)
    task.spawn(function()
        for _, st in ipairs({ { 0.4, "Indexing stages & spawns..." }, { 0.75, "Loading saved points..." }, { 1, "Ready" } }) do
            if State.Unloaded or not gui.Parent then
                return
            end
            status.Text = st[2]
            TweenService:Create(fill, TweenInfo.new(0.2, Enum.EasingStyle.Quint), { Size = UDim2.fromScale(st[1], 1) }):Play()
            task.wait(0.22)
        end
        pcall(function()
            gui:Destroy()
        end)
        UI.LoaderGui = nil
        if not State.Unloaded and onDone then
            onDone()
        end
    end)
end

-- ONE slow tick (0.5s): status, list refresh, HUD text, checkpoint list rebuild
local function slowTick()
    if CP.Dirty and os.clock() - CP.LastBuild > 2 then
        rebuildList()
    end
    if S.AutoRescan and not Runner.Busy then
        State.Status = rescanStatus() or State.Status
    end
    if MainCard.Visible then
        local total, done = countProgress()
        statusLabels[1].Text = total .. " found, " .. done .. " done"
        local e = nextEntry()
        statusLabels[2].Text = e and (e.Name .. (e.Num and (" #" .. e.Num) or "")) or "none"
        statusLabels[3].Text = State.Status
        if S.ActiveTab == "Points" then
            if listDirty then
                rebuildLists()
            end
            if stateDirty then
                refreshStates()
            end
        end
    end
    if S.Stats then
        StatsHud.Text = "FPS " .. Stat.fps .. " | " .. Stat.ping .. "ms"
    end
end

-- ONE Heartbeat connection for everything that runs every frame
do
    local slow = 0
    addConn(RunService.Heartbeat:Connect(function(dt)
        if State.Unloaded then
            return
        end
        if Fly.Active then
            Fly.step(dt)
        end
        Util.step()
        if S.Stats then
            Stat.acc, Stat.frames = Stat.acc + dt, Stat.frames + 1
            if Stat.acc >= 0.5 then
                Stat.fps = math.floor(Stat.frames / Stat.acc + 0.5)
                Stat.acc, Stat.frames = 0, 0
                if StatsService then
                    pcall(function()
                        Stat.ping = math.floor(StatsService.Network.ServerStatsItem["Data Ping"]:GetValue() + 0.5)
                    end)
                end
            end
        end
        slow = slow + dt
        if slow >= 0.5 then
            slow = 0
            pcall(slowTick)
        end
    end))
end

do
    local c = LocalPlayer.Character
    local hrp = c and c:FindFirstChild("HumanoidRootPart")
    if hrp then
        CP.StartPos = hrp.Position
    end
end

task.spawn(fullScan)
if S.PerfPlayers then
    Perf.hidePlayers(true)
end
UI.refreshHud()

runLoader(function()
    Pill.Visible = true
    setPanelVisible(true)
    UI.syncAll()
    UI.markListDirty()
end)
