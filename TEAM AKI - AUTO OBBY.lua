--[[
    ============================================================================
      TEAM AKI - AUTO OBBY   (v5 - Material 3 UI: Matte Black + Aura Red)
      Executors : Delta, Arceus X, Fluxus, Krnl & Universal Luau Executors

      WHAT CHANGED in v5
        * Brand-new Material 3 interface (matte black surfaces, Aura Red accents, TweenService
          animations, floating toggle, real loading screen, live FPS / Ping / Speed graph).
        * Home tab now holds the quick actions: TP Next, Fly Next, Stop, Rescan, Reset, Clear Skips.
        * Utils tab = the Aim & ESP "Move" tab: Speed Boost (Hybrid / Walk / CFrame), Jump Boost,
          Infinite Jump, Bunny Hop, Noclip, Fullbright, Unstick Character.
          (TP Blind and God Mode are intentionally NOT included.)
        * Free Fly + its options moved to the Home tab ("Flight" card).
        * Engine (scanner, solid fly, runner, points, performance) is unchanged from v4.
    ============================================================================
]]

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
    WalkSpeed = 24,
    SpeedMethod = "Hybrid", -- Hybrid | WalkSpeed | CFrame
    JumpOn = false,
    JumpHeight = 16,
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
    ActiveTab = "Home",
    GraphMetric = "FPS",
}

local PERSIST = {
    "Delay", "FlySpeed", "Dwell", "ForceTouch", "RouteMode", "RouteLoop", "FlyGhost", "FlyGuard", "FlyPad",
    "WalkSpeed", "JumpHeight", "PerfPlayers", "PerfTextures", "StatsLocked", "StatsScale", "StatsPosX",
    "StatsPosY", "AutoRescan", "RescanDelay", "SpeedMethod", "GraphMetric",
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
            CP.Progress = i / #desc
            task.wait()
        end
    end
    CP.Progress = 1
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
-- [8] UTILITIES  (ported from TEAM AKI - AIM & ESP "Move" tab)
--     Speed Boost (Hybrid / Walk / CFrame), Jump Boost, Infinite Jump, Bunny Hop,
--     Noclip, Fullbright, Unstick Character.
--     NOT ported (by request): TP Blind, God Mode (and its Touch Shield).
--     Noclip runs through the shared ref-counted Noclip manager ([5]) so it can
--     never fight with flight; movement tweaks pause themselves while flying / running.
-- ============================================================================
local function isFiniteNumber(n)
    return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
end

local function isFiniteVector3(v)
    return typeof(v) == "Vector3" and isFiniteNumber(v.X) and isFiniteNumber(v.Y) and isFiniteNumber(v.Z)
end

local Util = {
    OrigWalkSpeed = nil, OrigJump = nil,
    WalkSpeedClamped = false, ClampStrikes = 0, LastWrittenWS = nil, LastSpeedWrite = 0,
    BHopMomentum = 0, LastJumpTime = 0, LastJumpBoost = 0, LastGrounded = 0, LastAutoHop = 0,
    JumpHeld = false, JumpTouch = nil, HookedBtn = nil, TouchConns = {}, LastHookCheck = 0,
}

local function moveRefs()
    local model, root, hum = getChar()
    if not model then
        return nil, nil, nil
    end
    return model, hum, root
end

local function humState(hum)
    local ok, st = pcall(hum.GetState, hum)
    return ok and st or nil
end

local function keyDown(code)
    local ok, down = pcall(UIS.IsKeyDown, UIS, code)
    return ok and down == true
end

local function isAirborneState(hum, st)
    return hum.FloorMaterial == Enum.Material.Air
        or st == Enum.HumanoidStateType.Freefall
        or st == Enum.HumanoidStateType.Jumping
        or st == Enum.HumanoidStateType.FallingDown
end

-- ---------------------------------------------------------------- Fullbright --
local Fullbright = { Saved = nil, Conn = nil, Applying = false }

local function fbValues()
    if Fullbright.Applying then
        return
    end
    Fullbright.Applying = true
    pcall(function()
        Lighting.Ambient = Color3.fromRGB(220, 220, 220)
        Lighting.OutdoorAmbient = Color3.fromRGB(220, 220, 220)
        Lighting.Brightness = 2
        Lighting.ClockTime = 14
        Lighting.GlobalShadows = false
        Lighting.FogEnd = 100000
        Lighting.FogStart = 100000
        pcall(function()
            Lighting.ExposureCompensation = 0
        end)
    end)
    Fullbright.Applying = false
end

function Fullbright.set(on)
    on = on == true
    S.Fullbright = on
    if on then
        if not Fullbright.Saved then
            local sv = {}
            pcall(function()
                sv.Ambient, sv.OutdoorAmbient = Lighting.Ambient, Lighting.OutdoorAmbient
                sv.Brightness, sv.ClockTime, sv.FogStart = Lighting.Brightness, Lighting.ClockTime, Lighting.FogStart
                -- Max FPS mode already changed these two: keep the REAL originals it saved
                sv.FogEnd = (Perf.Saved and Perf.Saved.FogEnd ~= nil) and Perf.Saved.FogEnd or Lighting.FogEnd
                sv.GlobalShadows = (Perf.Saved and Perf.Saved.GlobalShadows ~= nil) and Perf.Saved.GlobalShadows or Lighting.GlobalShadows
                pcall(function()
                    sv.Exposure = Lighting.ExposureCompensation
                end)
            end)
            Fullbright.Saved = sv
        end
        fbValues()
        if not Fullbright.Conn then
            Fullbright.Conn = Lighting.Changed:Connect(function(prop)
                if S.Fullbright and not State.Unloaded and not Fullbright.Applying then
                    if prop == "Ambient" or prop == "OutdoorAmbient" or prop == "Brightness" or prop == "ClockTime"
                        or prop == "GlobalShadows" or prop == "FogEnd" or prop == "FogStart" then
                        fbValues()
                    end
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
        local sv = Fullbright.Saved
        Fullbright.Saved = nil
        if sv then
            Fullbright.Applying = true
            pcall(function()
                if sv.Ambient ~= nil then Lighting.Ambient = sv.Ambient end
                if sv.OutdoorAmbient ~= nil then Lighting.OutdoorAmbient = sv.OutdoorAmbient end
                if sv.Brightness ~= nil then Lighting.Brightness = sv.Brightness end
                if sv.ClockTime ~= nil then Lighting.ClockTime = sv.ClockTime end
                if sv.FogStart ~= nil then Lighting.FogStart = sv.FogStart end
                if not S.Perf then
                    if sv.FogEnd ~= nil then Lighting.FogEnd = sv.FogEnd end
                    if sv.GlobalShadows ~= nil then Lighting.GlobalShadows = sv.GlobalShadows end
                elseif Perf.Saved then -- Max FPS is on: hand the originals to it so turning it off restores them
                    if sv.FogEnd ~= nil then Perf.Saved.FogEnd = sv.FogEnd end
                    if sv.GlobalShadows ~= nil then Perf.Saved.GlobalShadows = sv.GlobalShadows end
                end
                pcall(function()
                    if sv.Exposure ~= nil then Lighting.ExposureCompensation = sv.Exposure end
                end)
            end)
            Fullbright.Applying = false
        end
    end
end

-- -------------------------------------------------------------------- Noclip --
function Util.applyNoclip(on)
    S.Noclip = on == true
    Noclip.set("util", S.Noclip, true, false)
end

-- ----------------------------------------------------------------- Jump / speed
function Util.syncJumpProps(hum)
    if not hum or not hum.Parent then
        return
    end
    if Util.OrigJump == nil then
        local sv = {}
        pcall(function()
            sv.UseJumpPower, sv.JumpPower, sv.JumpHeight = hum.UseJumpPower, hum.JumpPower, hum.JumpHeight
        end)
        Util.OrigJump = sv
    end
    local targetH = math.clamp(tonumber(S.JumpHeight) or 16, 7, 120)
    local g = math.max(Workspace.Gravity, 1)
    local targetPower = math.sqrt(2 * g * targetH)
    pcall(function()
        if hum.UseJumpPower == false then
            if math.abs(hum.JumpHeight - targetH) > 0.1 then
                hum.JumpHeight = targetH
            end
        elseif math.abs(hum.JumpPower - targetPower) > 0.25 then
            hum.JumpPower = targetPower
        end
    end)
end

function Util.applyJump(on)
    S.JumpOn = on == true
    local _, hum = moveRefs()
    if not on then
        local orig = Util.OrigJump
        Util.OrigJump = nil
        if hum and hum.Parent and orig then
            pcall(function()
                if orig.UseJumpPower ~= nil then hum.UseJumpPower = orig.UseJumpPower end
                if orig.JumpPower ~= nil then hum.JumpPower = orig.JumpPower end
                if orig.JumpHeight ~= nil then hum.JumpHeight = orig.JumpHeight end
            end)
        end
    elseif hum and hum.Parent then
        Util.syncJumpProps(hum)
    end
end

function Util.applyBunny(on)
    S.Bunny = on == true
    if not on then
        Util.BHopMomentum = 0
    end
end

function Util.applySpeed(on)
    S.SpeedOn = on == true
    Util.WalkSpeedClamped, Util.ClampStrikes, Util.LastWrittenWS = false, 0, nil
    if not on then
        local orig = Util.OrigWalkSpeed
        Util.OrigWalkSpeed = nil
        local _, hum = moveRefs()
        if hum and hum.Parent and orig ~= nil then
            pcall(function()
                hum.WalkSpeed = orig
            end)
        end
    end
end

function Util.jumpVelocity(hum)
    local g = math.max(Workspace.Gravity, 1)
    if S.JumpOn then
        return math.sqrt(2 * g * math.clamp(tonumber(S.JumpHeight) or 16, 7, 120))
    end
    if hum and hum.Parent then
        local okH, useJP, jp, jh = pcall(function()
            return hum.UseJumpPower, hum.JumpPower, hum.JumpHeight
        end)
        if okH then
            if useJP == false and isFiniteNumber(jh) and jh > 0.5 then
                return math.sqrt(2 * g * math.clamp(jh, 1, 200))
            elseif isFiniteNumber(jp) and jp > 1 then
                return math.clamp(jp, 10, 400)
            end
        end
    end
    local o = Util.OrigJump
    if o then
        if o.UseJumpPower == false and isFiniteNumber(o.JumpHeight) and o.JumpHeight > 0.5 then
            return math.sqrt(2 * g * math.clamp(o.JumpHeight, 1, 200))
        elseif isFiniteNumber(o.JumpPower) and o.JumpPower > 1 then
            return math.clamp(o.JumpPower, 10, 400)
        end
    end
    return 50
end

function Util.performJump(source)
    if State.Unloaded then
        return false
    end
    local _, hum, root = moveRefs()
    if not hum or not root then
        return false
    end
    local st = humState(hum)
    if st == Enum.HumanoidStateType.Dead then
        return false
    end
    local curVel = Vector3.zero
    pcall(function()
        curVel = root.AssemblyLinearVelocity
    end)
    local launchX = isFiniteVector3(curVel) and curVel.X or 0
    local launchZ = isFiniteVector3(curVel) and curVel.Z or 0
    local curY = isFiniteVector3(curVel) and curVel.Y or 0
    local targetVelY = math.max(Util.jumpVelocity(hum), 24)
    local airborne = isAirborneState(hum, st)

    local function setVel(x, y, z)
        pcall(function()
            root.AssemblyLinearVelocity = Vector3.new(x, y, z)
        end)
    end

    if source == "BunnyHop" then
        local md = hum.MoveDirection
        local flat = Vector3.new(md.X, 0, md.Z)
        if flat.Magnitude > 0.05 then
            local dir = flat.Unit
            local baseSpd = S.SpeedOn and math.clamp(tonumber(S.WalkSpeed) or 24, 16, 150) or (Util.OrigWalkSpeed or 16)
            Util.BHopMomentum = math.min(Util.BHopMomentum + 3.6, 18)
            local hopHoriz = baseSpd + (S.SpeedOn and (Util.BHopMomentum * 0.6) or Util.BHopMomentum)
            launchX, launchZ = dir.X * hopHoriz, dir.Z * hopHoriz
        end
        if curY < 0 then
            setVel(launchX, 0, launchZ)
        end
        pcall(function()
            hum:SetStateEnabled(Enum.HumanoidStateType.Jumping, true)
            hum:ChangeState(Enum.HumanoidStateType.Jumping)
        end)
        setVel(launchX, targetVelY, launchZ)
    elseif airborne then
        -- mid-air jump: cancel the fall first, then apply the upward impulse directly
        if curY < 0 then
            setVel(launchX, 0, launchZ)
        end
        if st == Enum.HumanoidStateType.FallingDown or st == Enum.HumanoidStateType.PlatformStanding or st == Enum.HumanoidStateType.Ragdoll then
            pcall(hum.ChangeState, hum, Enum.HumanoidStateType.Freefall)
        end
        setVel(launchX, math.max(curY, targetVelY), launchZ)
    else
        if curY < 0 then
            setVel(launchX, 0, launchZ)
        end
        pcall(function()
            hum:SetStateEnabled(Enum.HumanoidStateType.Jumping, true)
            hum:ChangeState(Enum.HumanoidStateType.Jumping)
        end)
        setVel(launchX, targetVelY, launchZ)
    end
    Util.LastJumpTime = os.clock()
    Util.LastJumpBoost = Util.LastJumpTime
    return true
end

function Util.triggerAirJump()
    if State.Unloaded or not S.InfJump or Fly.Active then
        return false
    end
    local now = os.clock()
    if now - Util.LastJumpTime < 0.10 then
        return false
    end
    local _, hum, root = moveRefs()
    if not hum or not root then
        return false
    end
    local st = humState(hum)
    if st == Enum.HumanoidStateType.Dead then
        return false
    end
    if not isAirborneState(hum, st) then
        -- first jump from the ground: let Roblox do the takeoff, only rescue a locked jump
        pcall(hum.SetStateEnabled, hum, Enum.HumanoidStateType.Jumping, true)
        local okJ, useJP, jp, jh = pcall(function()
            return hum.UseJumpPower, hum.JumpPower, hum.JumpHeight
        end)
        local locked = okJ and ((useJP == false and (jh or 0) <= 0.5) or (useJP ~= false and (jp or 0) <= 1))
        if locked then
            return Util.performJump("InfiniteJump")
        end
        Util.LastJumpTime = now
        return false
    end
    return Util.performJump("InfiniteJump")
end

function Util.hookTouchJump()
    if not UIS.TouchEnabled then
        return
    end
    local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    local touchGui = pg and pg:FindFirstChild("TouchGui")
    local frame = touchGui and touchGui:FindFirstChild("TouchControlFrame")
    local btn = frame and frame:FindFirstChild("JumpButton")
    if not (btn and btn:IsA("GuiObject")) or Util.HookedBtn == btn then
        return
    end
    for _, c in ipairs(Util.TouchConns) do
        pcall(function()
            c:Disconnect()
        end)
    end
    Util.TouchConns = {}
    Util.HookedBtn = btn
    local tc = Util.TouchConns
    tc[#tc + 1] = btn.InputBegan:Connect(function(input)
        if State.Unloaded then
            return
        end
        if input.UserInputState == Enum.UserInputState.Begin
            and (input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1) then
            Util.JumpHeld, Util.JumpTouch = true, input
            if S.InfJump then
                Util.triggerAirJump(true)
            end
        end
    end)
    tc[#tc + 1] = btn.InputEnded:Connect(function(input)
        if input == Util.JumpTouch or input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
            Util.JumpHeld, Util.JumpTouch = false, nil
        end
    end)
    tc[#tc + 1] = UIS.TouchEnded:Connect(function(input)
        if Util.JumpTouch and input == Util.JumpTouch then
            Util.JumpHeld, Util.JumpTouch = false, nil
        end
    end)
end

function Util.anyActive()
    return S.SpeedOn or S.JumpOn or S.Bunny or S.InfJump
end

function Util.step(dt)
    if State.Unloaded then
        return
    end
    if not Util.anyActive() then
        Util.BHopMomentum = 0
        return
    end
    local now = os.clock()
    if now - Util.LastHookCheck > 1 then
        Util.LastHookCheck = now
        Util.hookTouchJump()
    end
    local _, hum, root = moveRefs()
    if not hum or not root then
        return
    end
    local st = humState(hum)
    if st == Enum.HumanoidStateType.Dead then
        return
    end
    local flightBusy = Fly.Active or Runner.Busy -- never fight the flight engine / the auto runner

    local curVel = root.AssemblyLinearVelocity
    local onGround = hum.FloorMaterial ~= Enum.Material.Air and st ~= Enum.HumanoidStateType.Freefall and st ~= Enum.HumanoidStateType.Jumping
    if onGround then
        Util.LastGrounded = now
    end

    -- 1. Jump Boost: keep jump properties synced, rescue a takeoff that the game capped
    if S.JumpOn then
        Util.syncJumpProps(hum)
        local targetVelY = Util.jumpVelocity(hum)
        local nearTakeoff = now - Util.LastGrounded <= 0.05
        if not Fly.Active and st == Enum.HumanoidStateType.Jumping and nearTakeoff and isFiniteVector3(curVel)
            and curVel.Y > 2 and curVel.Y < targetVelY * 0.65 and now - Util.LastJumpBoost >= 0.25 then
            Util.LastJumpBoost = now
            root.AssemblyLinearVelocity = Vector3.new(curVel.X, targetVelY, curVel.Z)
            curVel = Vector3.new(curVel.X, targetVelY, curVel.Z)
        end
    end

    -- 2. Infinite Jump: holding jump while falling keeps climbing
    local airborne = isAirborneState(hum, st)
    if S.InfJump and airborne and not Fly.Active then
        local held = Util.JumpHeld or keyDown(Enum.KeyCode.Space) or hum.Jump
        if held and isFiniteVector3(curVel) and curVel.Y < -2 and now - Util.LastJumpTime >= 0.24 then
            Util.performJump("InfiniteJump")
            curVel = root.AssemblyLinearVelocity
        end
    end

    -- 3. Speed Boost + Bunny Hop (strict X/Z separation from the Y jump physics)
    if Util.OrigWalkSpeed == nil then
        local cur = hum.WalkSpeed
        Util.OrigWalkSpeed = (isFiniteNumber(cur) and cur > 0) and cur or 16
    end
    local moveDir = hum.MoveDirection
    local flatDir = isFiniteVector3(moveDir) and Vector3.new(moveDir.X, 0, moveDir.Z) or Vector3.zero
    local moving = flatDir.Magnitude > 0.05

    if S.Bunny and not flightBusy then
        local grounded = onGround and isFiniteVector3(curVel) and curVel.Y <= 4.5 and curVel.Y >= -14
        local wantsJump = moving or hum.Jump or Util.JumpHeld or keyDown(Enum.KeyCode.Space)
        if wantsJump and grounded and now - Util.LastAutoHop >= 0.11 then
            Util.LastAutoHop = now
            Util.performJump("BunnyHop")
            curVel = root.AssemblyLinearVelocity
            airborne = true
        end
        if not moving then
            Util.BHopMomentum = math.max(Util.BHopMomentum - (dt or 0.016) * 28, 0)
        end
    else
        Util.BHopMomentum = 0
    end

    if S.SpeedOn or (S.Bunny and not flightBusy) then
        local base = Util.OrigWalkSpeed or 16
        local configured = S.SpeedOn and math.clamp(tonumber(S.WalkSpeed) or 24, 16, 150) or base
        local bonus = (S.Bunny and moving and not flightBusy) and (S.SpeedOn and Util.BHopMomentum * 0.6 or Util.BHopMomentum) or 0
        local desired = configured + bonus
        local method = S.SpeedMethod
        local useWS = method == "WalkSpeed" or (method == "Hybrid" and not Util.WalkSpeedClamped)

        if useWS then
            if method == "Hybrid" and Util.LastWrittenWS ~= nil
                and math.abs(Util.LastWrittenWS - desired) < 0.25
                and now - Util.LastSpeedWrite > 0.05 and now - Util.LastSpeedWrite < 0.35
                and hum.WalkSpeed < desired - 1.5 then
                -- the game keeps resetting WalkSpeed: after 5 strikes fall back to CFrame stepping
                Util.ClampStrikes = Util.ClampStrikes + 1
                if Util.ClampStrikes >= 5 then
                    Util.WalkSpeedClamped = true
                    useWS = false
                end
            elseif math.abs(hum.WalkSpeed - desired) > 0.15 then
                Util.ClampStrikes = 0
                hum.WalkSpeed = desired
                Util.LastWrittenWS = desired
                Util.LastSpeedWrite = now
            else
                Util.ClampStrikes = 0
            end
        end

        if moving and not flightBusy then
            local dirUnit = flatDir.Unit
            local extra = desired - math.max(hum.WalkSpeed, 0)
            if not useWS and extra > 0.25 then
                local step = extra * math.clamp(dt or (1 / 60), 0.001, 0.05)
                root.CFrame = root.CFrame + Vector3.new(dirUnit.X * step, 0, dirUnit.Z * step)
            end
            if S.Bunny and airborne then
                local live = root.AssemblyLinearVelocity
                if isFiniteVector3(live) then
                    local blended = Vector3.new(live.X, 0, live.Z):Lerp(dirUnit * desired, 0.32)
                    root.AssemblyLinearVelocity = Vector3.new(blended.X, live.Y, blended.Z)
                end
            end
        end
    end
end

-- Unstick Character: restore movement states, respawn a character stuck in the Dead state
function Util.unstick()
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not hum then
        return false
    end
    for _, st in ipairs({ Enum.HumanoidStateType.FallingDown, Enum.HumanoidStateType.Ragdoll, Enum.HumanoidStateType.GettingUp }) do
        pcall(hum.SetStateEnabled, hum, st, true)
    end
    if hum.Health > 0 and humState(hum) == Enum.HumanoidStateType.Dead then
        pcall(function()
            hum.Health = 0
        end)
        pcall(function()
            char:BreakJoints()
        end)
        return true
    end
    pcall(function()
        hum.PlatformStand = false
        hum.Sit = false
        hum.AutoRotate = true
    end)
    if hum.Health > 0 then
        pcall(hum.ChangeState, hum, Enum.HumanoidStateType.GettingUp)
    end
    return true
end

function Util.restoreAll()
    Util.applySpeed(false)
    Util.applyJump(false)
    Util.BHopMomentum = 0
    for _, c in ipairs(Util.TouchConns) do
        pcall(function()
            c:Disconnect()
        end)
    end
    Util.TouchConns, Util.HookedBtn = {}, nil
    Noclip.set("util", false)
    if S.Fullbright then
        Fullbright.set(false)
    end
end

addConn(UIS.JumpRequest:Connect(function()
    if S.InfJump and not State.Unloaded then
        Util.triggerAirJump(true)
    end
end))

addConn(UIS.InputBegan:Connect(function(input, processed)
    if State.Unloaded or processed or not S.InfJump then
        return
    end
    if input.KeyCode == Enum.KeyCode.Space or input.KeyCode == Enum.KeyCode.ButtonA then
        Util.triggerAirJump(false)
    end
end))

-- a new character starts from a clean slate; the per-frame step re-applies every active tweak
CharHooks[#CharHooks + 1] = function()
    Util.OrigWalkSpeed, Util.OrigJump = nil, nil
    Util.WalkSpeedClamped, Util.ClampStrikes, Util.LastWrittenWS = false, 0, nil
    Util.BHopMomentum, Util.JumpHeld, Util.JumpTouch = 0, false, nil
    Util.LastHookCheck = 0
end



-- ============================================================================
-- [10] THEME & COMPONENT TOOLKIT  (Material 3 - Matte Black surfaces, Aura Red accent)
--      tokens (T), shapes (R), fonts (F), tween manager (Anim), buttons / switches /
--      sliders / segmented controls / inputs / cards (Kit)
-- ============================================================================
local function hex(h)
    return Color3.fromRGB(tonumber(string.sub(h, 2, 3), 16), tonumber(string.sub(h, 4, 5), 16), tonumber(string.sub(h, 6, 7), 16))
end

local T = {
    Canvas = hex("#09090B"), Surface1 = hex("#111115"), Surface2 = hex("#16161C"),
    Outline = hex("#24242D"), OutlineHi = hex("#3A3A46"),
    Control = hex("#1C1C24"), ControlHover = hex("#252530"),
    Primary = hex("#FF2E4C"), PrimaryHover = hex("#FF4D67"), PrimaryPressed = hex("#C81E37"),
    Container = hex("#2B1117"), ContainerHover = hex("#3A1620"), ContainerPressed = hex("#4A1B27"),
    Text = hex("#F4F4F6"), Muted = hex("#9E9EA8"), Highlight = hex("#FF4D67"), OnPrimary = hex("#FFFFFF"),
    TrackOff = hex("#2E2E3A"),
}
local R = { XL = 20, LG = 14, MD = 12, SM = 10, FULL = 999 }
local F = { Reg = Enum.Font.Gotham, Med = Enum.Font.GothamMedium, Bold = Enum.Font.GothamBold, Mono = Enum.Font.Code }
local PANEL_NAME = "TEAM AKI - AUTO OBBY"
local PW, PH = 440, 560 -- panel size in design pixels (UIScale makes it fit any screen)
local XL, XR = Enum.TextXAlignment.Left, Enum.TextXAlignment.Right

local function new(class, props, parent)
    local o = Instance.new(class)
    for k, v in pairs(props) do
        o[k] = v
    end
    o.Parent = parent
    return o
end

local function corner(o, r)
    return new("UICorner", { CornerRadius = UDim.new(0, r) }, o)
end

local function stroke(o, color, thickness, transparency)
    return new("UIStroke", {
        Color = color, Thickness = thickness or 1, Transparency = transparency or 0,
        ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
    }, o)
end

local function pad(o, l, t, r, b)
    return new("UIPadding", {
        PaddingLeft = UDim.new(0, l or 0), PaddingTop = UDim.new(0, t or 0),
        PaddingRight = UDim.new(0, r or 0), PaddingBottom = UDim.new(0, b or 0),
    }, o)
end

local function text(parent, str, size, color, font, align)
    return new("TextLabel", {
        BackgroundTransparency = 1, Text = str, TextSize = size or 13, TextColor3 = color or T.Text, Font = font or F.Med,
        TextXAlignment = align or XL, TextYAlignment = Enum.TextYAlignment.Center, TextTruncate = Enum.TextTruncate.AtEnd,
        Size = UDim2.new(1, 0, 0, (size or 13) + 4), BorderSizePixel = 0,
    }, parent)
end

local function nextOrder(parent)
    local n = (parent:GetAttribute("_o") or 0) + 1
    parent:SetAttribute("_o", n)
    return n
end

-- ---- tween manager: one live tween per (instance, key); everything cancelled on unload ----
local Anim = { Live = setmetatable({}, { __mode = "k" }) }

function Anim.cancel(inst, key)
    local map = Anim.Live[inst]
    local tw = map and map[key or "main"]
    if tw then
        pcall(function()
            tw:Cancel()
        end)
        map[key or "main"] = nil
    end
end

-- dur <= 0 (or nil instance parent) assigns instantly
function Anim.to(inst, goal, dur, style, dir, key)
    if not inst then
        return nil
    end
    key = key or "main"
    Anim.cancel(inst, key)
    if not dur or dur <= 0 or not inst.Parent then
        for k, v in pairs(goal) do
            pcall(function()
                inst[k] = v
            end)
        end
        return nil
    end
    local ok, tw = pcall(function()
        return TweenService:Create(inst, TweenInfo.new(dur, style or Enum.EasingStyle.Quint, dir or Enum.EasingDirection.Out), goal)
    end)
    if not ok then
        return nil
    end
    local map = Anim.Live[inst]
    if not map then
        map = {}
        Anim.Live[inst] = map
    end
    map[key] = tw
    tw:Play()
    return tw
end

function Anim.cancelAll()
    for _, map in pairs(Anim.Live) do
        for _, tw in pairs(map) do
            pcall(function()
                tw:Cancel()
            end)
        end
    end
    Anim.Live = setmetatable({}, { __mode = "k" })
end

-- ---- input helpers -------------------------------------------------------------------
local function isPointer(input)
    return input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch
end

local function isLive(st)
    return st == Enum.UserInputState.Begin or st == Enum.UserInputState.Change
end

local function sameInput(active, input)
    return input == active or (active.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement)
end

local Press = nil
addConn(UIS.InputChanged:Connect(function(input)
    if Press and sameInput(Press.input, input) then
        local d = (input.Position - Press.pos).Magnitude
        if d > Press.max then
            Press.max = d
        end
    end
end))

local Kit = { Sync = {}, Scroll = nil, Elements = {} }

-- scroll-guarded tap: a vertical drag on mobile never fires the callback; double-fire guard 0.12s
function Kit.tap(btn, callback)
    local scroll = Kit.Scroll
    local last = 0
    btn.InputBegan:Connect(function(input)
        if input.UserInputState == Enum.UserInputState.Begin and isPointer(input) then
            Press = { input = input, pos = input.Position, max = 0, y = scroll and scroll.CanvasPosition.Y or 0 }
        end
    end)
    btn.Activated:Connect(function()
        local p = Press
        Press = nil
        if p and not (p.max <= 10 and (not scroll or math.abs(scroll.CanvasPosition.Y - p.y) <= 4)) then
            return
        end
        local now = os.clock()
        if now - last < 0.12 or State.Unloaded then
            return
        end
        last = now
        local ok, err = pcall(callback, btn)
        if not ok then
            State.Status = "Action failed"
            warn("[TEAM AKI] " .. tostring(err))
        end
    end)
end

function Kit.onSync(fn)
    Kit.Sync[#Kit.Sync + 1] = fn
end

-- generic drag helper: onStart(input) -> state|nil, onMove(state, dx, dy, moved), onEnd(state, moved)
function Kit.drag(handle, onStart, onMove, onEnd)
    local active, startIn, st, moved = nil, nil, nil, 0
    handle.InputBegan:Connect(function(input)
        if active or not isPointer(input) or input.UserInputState ~= Enum.UserInputState.Begin then
            return
        end
        local s = onStart(input)
        if s then
            active, startIn, st, moved = input, input.Position, s, 0
        end
    end)
    addConn(UIS.InputChanged:Connect(function(input)
        if active and sameInput(active, input) then
            local d = input.Position - startIn
            moved = math.max(moved, d.Magnitude)
            onMove(st, d.X, d.Y, moved)
        end
    end))
    addConn(UIS.InputEnded:Connect(function(input)
        if active and (input == active or not isLive(active.UserInputState)) then
            local s, m = st, moved
            active = nil
            if onEnd then
                onEnd(s, m)
            end
        end
    end))
end

-- ONE global listener pair for every slider
local SD = nil
addConn(UIS.InputChanged:Connect(function(input)
    local d = SD
    if not d or not sameInput(d.input, input) then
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
            d.release()
        elseif dx > 7 and dx >= dy then
            d.drag = true
            if d.scroll then
                d.scroll.ScrollingEnabled = false
            end
            d.grab()
            d.apply(input.Position.X)
        end
    else
        d.apply(input.Position.X)
    end
end))
addConn(UIS.InputEnded:Connect(function(input)
    local d = SD
    if d and (input == d.input or not isLive(d.input.UserInputState)) then
        SD = nil
        if not d.drag and math.abs(input.Position.X - d.p0.X) <= 7 and math.abs(input.Position.Y - d.p0.Y) <= 7 then
            d.apply(input.Position.X)
        end
        if d.scroll then
            d.scroll.ScrollingEnabled = true
        end
        d.release()
    end
end))

function UI.syncAll()
    for _, fn in ipairs(Kit.Sync) do
        pcall(fn)
    end
end

-- ---- buttons: filled (Aura Red) / tonal (dark red) / outlined (matte) ----------------------
local Variants = {
    filled = { bg = T.Primary, hover = T.PrimaryHover, press = T.PrimaryPressed, fg = T.OnPrimary },
    tonal = { bg = T.Container, hover = T.ContainerHover, press = T.ContainerPressed, fg = T.Highlight, stroke = T.Primary, strokeT = 0.6 },
    outlined = { bg = T.Surface2, hover = T.Control, press = T.ControlHover, fg = T.Text, stroke = T.Outline, strokeHover = T.OutlineHi },
}

function Kit.button(parent, str, variant, size, textSize)
    local v = Variants[variant] or Variants.outlined
    local b = new("TextButton", {
        Size = size or UDim2.new(1, 0, 0, 44), BackgroundColor3 = v.bg, AutoButtonColor = false, BorderSizePixel = 0,
        Text = str, TextColor3 = v.fg, Font = F.Bold, TextSize = textSize or 13, TextTruncate = Enum.TextTruncate.AtEnd,
    }, parent)
    corner(b, R.MD)
    local st = v.stroke and stroke(b, v.stroke, 1, v.strokeT or 0) or nil
    local sc = new("UIScale", { Scale = 1 }, b)
    local hovering, pressing = false, false
    local function paint()
        Anim.to(b, { BackgroundColor3 = pressing and v.press or (hovering and v.hover or v.bg) }, 0.12, nil, nil, "c")
        if st and v.strokeHover then
            Anim.to(st, { Color = hovering and v.strokeHover or v.stroke }, 0.12, nil, nil, "c")
        end
        Anim.to(sc, { Scale = pressing and 0.96 or 1 }, 0.1, nil, nil, "s")
    end
    b.MouseEnter:Connect(function()
        hovering = true
        paint()
    end)
    b.MouseLeave:Connect(function()
        hovering, pressing = false, false
        paint()
    end)
    b.InputBegan:Connect(function(input)
        if isPointer(input) and input.UserInputState == Enum.UserInputState.Begin then
            pressing = true
            paint()
        end
    end)
    b.InputEnded:Connect(function(input)
        if isPointer(input) then
            pressing = false
            if input.UserInputType == Enum.UserInputType.Touch then
                hovering = false
            end
            paint()
        end
    end)
    return b
end

-- ---- layout containers ----------------------------------------------------------------------
function Kit.page()
    local sf = new("ScrollingFrame", {
        Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, Visible = false,
        CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, ScrollingDirection = Enum.ScrollingDirection.Y,
        ScrollBarThickness = 3, ScrollBarImageColor3 = T.Primary, ScrollBarImageTransparency = 0.45,
        ElasticBehavior = Enum.ElasticBehavior.Never,
    }, nil)
    new("UIListLayout", { Padding = UDim.new(0, 10), SortOrder = Enum.SortOrder.LayoutOrder }, sf)
    pad(sf, 14, 12, 14, 18)
    return sf
end

-- card with a title header; rows are added with Kit.* row builders. returns card, titleLabel
function Kit.card(page, title)
    local f = new("Frame", {
        LayoutOrder = nextOrder(page), Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
        BackgroundColor3 = T.Surface1, BorderSizePixel = 0,
    }, page)
    corner(f, R.LG)
    stroke(f, T.Outline, 1, 0)
    new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }, f)
    pad(f, 0, 0, 0, 6)
    local head = new("Frame", { LayoutOrder = 0, Size = UDim2.new(1, 0, 0, 40), BackgroundTransparency = 1, BorderSizePixel = 0 }, f)
    local t = text(head, title, 12, T.Highlight, F.Bold)
    t.Position, t.Size = UDim2.fromOffset(14, 0), UDim2.new(1, -28, 1, 0)
    return f, t
end

local function divider(row)
    new("Frame", {
        Size = UDim2.new(1, -28, 0, 1), Position = UDim2.fromOffset(14, 0), BackgroundColor3 = T.Outline,
        BackgroundTransparency = 0.35, BorderSizePixel = 0, ZIndex = 1,
    }, row)
end

-- non-interactive row
function Kit.plain(parent, h, withDivider)
    local f = new("Frame", {
        LayoutOrder = nextOrder(parent), Size = UDim2.new(1, 0, 0, h), BackgroundTransparency = 1, BorderSizePixel = 0,
    }, parent)
    if withDivider ~= false then
        divider(f)
    end
    return f
end

-- tappable row with hover / press surface
local function tapRow(parent, h, order)
    local b = new("TextButton", {
        LayoutOrder = order or nextOrder(parent), Size = UDim2.new(1, 0, 0, h), BackgroundColor3 = T.Surface2,
        BackgroundTransparency = 1, AutoButtonColor = false, Text = "", BorderSizePixel = 0,
    }, parent)
    divider(b)
    b.MouseEnter:Connect(function()
        Anim.to(b, { BackgroundTransparency = 0.35 }, 0.12, nil, nil, "h")
    end)
    b.MouseLeave:Connect(function()
        Anim.to(b, { BackgroundTransparency = 1 }, 0.12, nil, nil, "h")
    end)
    b.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.Touch then
            Anim.to(b, { BackgroundTransparency = 1 }, 0.15, nil, nil, "h")
        end
    end)
    return b
end

local function titleSub(row, title, sub, rightInset)
    local t = text(row, title, 14, T.Text, F.Med)
    t.Position = UDim2.fromOffset(14, sub and 11 or 0)
    t.Size = UDim2.new(1, -(rightInset or 90), 0, sub and 18 or row.Size.Y.Offset)
    local s = nil
    if sub then
        s = text(row, sub, 11, T.Muted, F.Reg)
        s.Position, s.Size = UDim2.fromOffset(14, 31), UDim2.new(1, -(rightInset or 90), 0, 16)
    end
    return t, s
end

-- ---- M3 switch ---------------------------------------------------------------------------------
function Kit.toggle(parent, title, sub, get, set)
    local row = tapRow(parent, sub and 62 or 52)
    titleSub(row, title, sub, 96)
    local glow = new("Frame", {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -7, 0.5, 0), Size = UDim2.fromOffset(62, 38),
        BackgroundColor3 = T.Primary, BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 1,
    }, row)
    corner(glow, R.FULL)
    local track = new("Frame", {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -14, 0.5, 0), Size = UDim2.fromOffset(48, 28),
        BackgroundColor3 = T.TrackOff, BorderSizePixel = 0, ZIndex = 2,
    }, row)
    corner(track, R.FULL)
    local ts = stroke(track, T.OutlineHi, 1.5, 0)
    local thumb = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0, 14, 0.5, 0), Size = UDim2.fromOffset(16, 16),
        BackgroundColor3 = T.Muted, BorderSizePixel = 0, ZIndex = 3,
    }, track)
    corner(thumb, R.FULL)

    local shown = nil
    local function render(on, animate)
        if on == shown then
            return
        end
        shown = on
        local d = animate and 0.22 or 0
        Anim.to(track, { BackgroundColor3 = on and T.Primary or T.TrackOff }, d, nil, nil, "c")
        Anim.to(ts, { Color = on and T.PrimaryHover or T.OutlineHi }, d, nil, nil, "c")
        Anim.to(thumb, {
            Position = UDim2.new(0, on and 34 or 14, 0.5, 0), Size = on and UDim2.fromOffset(20, 20) or UDim2.fromOffset(16, 16),
            BackgroundColor3 = on and T.OnPrimary or T.Muted,
        }, d, nil, nil, "t")
        Anim.to(glow, { BackgroundTransparency = on and 0.86 or 1 }, d, nil, nil, "g")
    end
    row.InputBegan:Connect(function(input)
        if isPointer(input) and input.UserInputState == Enum.UserInputState.Begin then
            Anim.to(thumb, { Size = UDim2.fromOffset(24, 24) }, 0.1, nil, nil, "t")
        end
    end)
    row.InputEnded:Connect(function(input)
        if isPointer(input) then
            Anim.to(thumb, { Size = shown and UDim2.fromOffset(20, 20) or UDim2.fromOffset(16, 16) }, 0.12, nil, nil, "t")
        end
    end)
    Kit.tap(row, function()
        set(not (get() == true))
        render(get() == true, true)
    end)
    Kit.onSync(function()
        render(get() == true, true)
    end)
    render(get() == true, false)
    return row
end

-- ---- M3 slider with live value chip ---------------------------------------------------------
function Kit.slider(parent, title, min, max, step, fmt, get, set)
    local scroll = Kit.Scroll
    local row = Kit.plain(parent, 70)
    local t = text(row, title, 14, T.Text, F.Med)
    t.Position, t.Size = UDim2.fromOffset(14, 10), UDim2.new(1, -110, 0, 20)
    local chip = new("TextLabel", {
        AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 9), Size = UDim2.fromOffset(0, 24), AutomaticSize = Enum.AutomaticSize.X,
        BackgroundTransparency = 1, BorderSizePixel = 0, Text = "", TextColor3 = T.Highlight, Font = F.Mono, TextSize = 13,
    }, row)
    local track = new("Frame", {
        Position = UDim2.fromOffset(14, 50), Size = UDim2.new(1, -28, 0, 6), BackgroundColor3 = T.Control, BorderSizePixel = 0,
    }, row)
    corner(track, R.FULL)
    local fill = new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = T.Primary, BorderSizePixel = 0 }, track)
    corner(fill, R.FULL)
    local halo = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0, 0.5), Size = UDim2.fromOffset(36, 36),
        BackgroundColor3 = T.Primary, BackgroundTransparency = 1, BorderSizePixel = 0,
    }, track)
    corner(halo, R.FULL)
    local thumb = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0, 0.5), Size = UDim2.fromOffset(20, 20),
        BackgroundColor3 = T.OnPrimary, BorderSizePixel = 0, ZIndex = 2,
    }, track)
    corner(thumb, R.FULL)
    stroke(thumb, T.Primary, 2, 0)
    local hit = new("Frame", { Position = UDim2.fromOffset(0, 30), Size = UDim2.new(1, 0, 0, 40), BackgroundTransparency = 1, Active = true }, row)

    local cur = nil
    local function paint(v)
        local ratio = math.clamp((v - min) / (max - min), 0, 1)
        fill.Size = UDim2.fromScale(ratio, 1)
        thumb.Position = UDim2.fromScale(ratio, 0.5)
        halo.Position = UDim2.fromScale(ratio, 0.5)
        chip.Text = fmt(v)
    end
    local function apply(x)
        local w = math.max(track.AbsoluteSize.X, 1)
        local ratio = math.clamp((x - track.AbsolutePosition.X) / w, 0, 1)
        local v = min + math.floor(ratio * (max - min) / step + 0.5) * step
        v = math.clamp(v, min, max)
        v = tonumber(string.format("%.4f", v)) or v
        if v ~= cur then
            cur = v
            local ok, err = pcall(set, v)
            if not ok then
                warn("[TEAM AKI] " .. tostring(err))
            end
        end
        paint(v)
    end
    hit.InputBegan:Connect(function(input)
        if SD or not isPointer(input) or input.UserInputState ~= Enum.UserInputState.Begin then
            return
        end
        SD = {
            input = input, p0 = input.Position, scroll = scroll, y0 = scroll and scroll.CanvasPosition.Y or 0, drag = false, apply = apply,
            grab = function()
                Anim.to(halo, { BackgroundTransparency = 0.72 }, 0.12, nil, nil, "h")
            end,
            release = function()
                Anim.to(halo, { BackgroundTransparency = 1 }, 0.2, nil, nil, "h")
            end,
        }
    end)
    Kit.onSync(function()
        cur = get()
        paint(math.clamp(cur, min, max))
    end)
    cur = get()
    paint(math.clamp(cur, min, max))
    return row
end

-- ---- M3 segmented button (sliding indicator) ---------------------------------------------------
function Kit.segmented(parent, title, options, get, set)
    local n = #options
    local row = Kit.plain(parent, title and 80 or 58)
    if title then
        local t = text(row, title, 14, T.Text, F.Med)
        t.Position, t.Size = UDim2.fromOffset(14, 9), UDim2.new(1, -28, 0, 20)
    end
    local box = new("Frame", {
        Position = UDim2.fromOffset(14, title and 34 or 11), Size = UDim2.new(1, -28, 0, 38), BackgroundColor3 = T.Control, BorderSizePixel = 0,
    }, row)
    corner(box, R.FULL)
    stroke(box, T.Outline, 1, 0)
    local ind = new("Frame", {
        Position = UDim2.new(0, 3, 0, 3), Size = UDim2.new(1 / n, -6, 1, -6), BackgroundColor3 = T.Container, BorderSizePixel = 0,
    }, box)
    corner(ind, R.FULL)
    stroke(ind, T.Primary, 1, 0.35)
    local btns = {}
    local shown = nil
    local function render(animate)
        local cur = get()
        if cur == shown then
            return
        end
        shown = cur
        for i, o in ipairs(options) do
            local val = type(o) == "table" and o.Value or o
            local active = val == cur
            if active then
                Anim.to(ind, { Position = UDim2.new((i - 1) / n, 3, 0, 3) }, animate and 0.25 or 0, nil, nil, "p")
            end
            Anim.to(btns[i], { TextColor3 = active and T.Highlight or T.Muted }, animate and 0.18 or 0, nil, nil, "c")
        end
    end
    for i, o in ipairs(options) do
        local val = type(o) == "table" and o.Value or o
        local lbl = type(o) == "table" and o.Label or o
        local b = new("TextButton", {
            Position = UDim2.fromScale((i - 1) / n, 0), Size = UDim2.fromScale(1 / n, 1), BackgroundTransparency = 1, AutoButtonColor = false,
            Text = lbl, Font = F.Bold, TextSize = 12, TextColor3 = T.Muted, BorderSizePixel = 0, ZIndex = 2,
        }, box)
        btns[i] = b
        Kit.tap(b, function()
            set(val)
            render(true)
        end)
    end
    Kit.onSync(function()
        render(true)
    end)
    render(false)
    return row
end

-- ---- text input ------------------------------------------------------------------------------------
function Kit.textbox(parent, placeholder)
    local tb = new("TextBox", {
        BackgroundColor3 = T.Control, BorderSizePixel = 0, Font = F.Med, PlaceholderText = placeholder, PlaceholderColor3 = T.Muted,
        Text = "", TextSize = 13, TextColor3 = T.Text, ClearTextOnFocus = false, TextXAlignment = XL, TextTruncate = Enum.TextTruncate.AtEnd,
    }, parent)
    corner(tb, R.SM)
    pad(tb, 12, 0, 12, 0)
    local st = stroke(tb, T.Outline, 1, 0)
    tb.Focused:Connect(function()
        Anim.to(st, { Color = T.Primary }, 0.15, nil, nil, "c")
    end)
    tb.FocusLost:Connect(function()
        Anim.to(st, { Color = T.Outline }, 0.15, nil, nil, "c")
    end)
    return tb
end

-- row: title + subtitle on the left, one button on the right
function Kit.action(parent, title, sub, btnText, variant, callback, btnWidth)
    local row = Kit.plain(parent, sub and 62 or 56)
    local w = btnWidth or 96
    titleSub(row, title, sub, w + 30)
    local b = Kit.button(row, btnText, variant, UDim2.fromOffset(w, 38), 12)
    b.AnchorPoint, b.Position = Vector2.new(1, 0.5), UDim2.new(1, -14, 0.5, 0)
    Kit.tap(b, callback)
    return row, b
end

-- row with text on the left and small buttons on the right: btns = { {text, variant, fn}, ... }
function Kit.listRow(parent, order, title, sub, btns, titleColor)
    local row = new("Frame", { LayoutOrder = order, Size = UDim2.new(1, 0, 0, 60), BackgroundTransparency = 1, BorderSizePixel = 0 }, parent)
    divider(row)
    local right = #btns * 52 + 18
    local t = text(row, title, 13, titleColor or T.Text, F.Med)
    t.Position, t.Size = UDim2.fromOffset(14, 10), UDim2.new(1, -right - 14, 0, 18)
    local s = text(row, sub, 11, T.Muted, F.Reg)
    s.Position, s.Size = UDim2.fromOffset(14, 31), UDim2.new(1, -right - 14, 0, 16)
    local holder = new("Frame", {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(#btns * 52, 36), BackgroundTransparency = 1,
    }, row)
    new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, holder)
    local made = {}
    for i, def in ipairs(btns) do
        local b = Kit.button(holder, def[1], def[2], UDim2.fromOffset(48, 36), 11)
        b.LayoutOrder = i
        Kit.tap(b, def[3])
        made[i] = b
    end
    return row, t, s, made
end



-- ============================================================================
-- [11] LIVE GRAPH  (line + gradient area built from frames; real telemetry only)
--      FPS  = measured frame rate        Ping = Roblox "Data Ping"
--      Speed = real horizontal velocity of your character (walk / speed boost / fly / runner)
-- ============================================================================
local Graph = {
    N = 60, H = 112, Hi = 60, Segs = {}, Bars = {},
    Hist = { FPS = {}, Ping = {}, Speed = {} },
    Metrics = {
        FPS = { unit = "FPS", minHi = 60, dec = 0 },
        Ping = { unit = "ms", minHi = 100, dec = 0 },
        Speed = { unit = "st/s", minHi = 32, dec = 1 },
    },
}

local function niceCeil(x)
    if x <= 0 then
        return 1
    end
    local e = 10 ^ math.floor(math.log10(x))
    local f = x / e
    local nf = (f <= 1 and 1) or (f <= 2 and 2) or (f <= 2.5 and 2.5) or (f <= 5 and 5) or 10
    return nf * e
end

local function fmtNum(v, dec)
    return string.format("%." .. tostring(dec or 0) .. "f", v)
end

function Graph.push(name, v)
    local h = Graph.Hist[name]
    h[#h + 1] = v
    if #h > Graph.N then
        table.remove(h, 1)
    end
end

function Graph.build(row)
    local H = Graph.H
    Graph.Now = text(row, "-", 24, T.Text, F.Bold)
    Graph.Now.Position, Graph.Now.Size = UDim2.fromOffset(14, 6), UDim2.new(0.5, -14, 0, 32)
    Graph.Sub = text(row, "", 11, T.Muted, F.Reg, XR)
    Graph.Sub.Position, Graph.Sub.Size = UDim2.new(0.5, 0, 0, 14), UDim2.new(0.5, -14, 0, 18)
    local plot = new("Frame", {
        Position = UDim2.fromOffset(14, 46), Size = UDim2.new(1, -28, 0, H), BackgroundColor3 = T.Surface2,
        BorderSizePixel = 0, ClipsDescendants = true,
    }, row)
    corner(plot, R.MD)
    stroke(plot, T.Outline, 1, 0)
    for _, f in ipairs({ 0.25, 0.5, 0.75 }) do
        new("Frame", {
            Position = UDim2.new(0, 6, f, 0), Size = UDim2.new(1, -12, 0, 1), BackgroundColor3 = T.Outline,
            BackgroundTransparency = 0.35, BorderSizePixel = 0,
        }, plot)
    end
    local gradKeys = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.6), NumberSequenceKeypoint.new(1, 1) })
    for i = 1, (Graph.N - 1) * 2 do
        local bar = new("Frame", {
            AnchorPoint = Vector2.new(0, 1), BackgroundColor3 = T.Primary, BorderSizePixel = 0, Visible = false, ZIndex = 2,
        }, plot)
        new("UIGradient", { Rotation = 90, Transparency = gradKeys }, bar)
        Graph.Bars[i] = bar
    end
    for i = 1, Graph.N - 1 do
        local seg = new("Frame", {
            AnchorPoint = Vector2.new(0.5, 0.5), BackgroundColor3 = T.Primary, BorderSizePixel = 0, Visible = false, ZIndex = 3,
        }, plot)
        corner(seg, 1)
        Graph.Segs[i] = seg
    end
    Graph.Halo = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(18, 18), BackgroundColor3 = T.Primary,
        BackgroundTransparency = 0.78, BorderSizePixel = 0, Visible = false, ZIndex = 4,
    }, plot)
    corner(Graph.Halo, R.FULL)
    Graph.Dot = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(8, 8), BackgroundColor3 = T.OnPrimary,
        BorderSizePixel = 0, Visible = false, ZIndex = 5,
    }, plot)
    corner(Graph.Dot, R.FULL)
    Graph.Top = text(plot, "", 10, T.Muted, F.Mono)
    Graph.Top.Position, Graph.Top.Size, Graph.Top.ZIndex = UDim2.fromOffset(8, 3), UDim2.new(0.5, 0, 0, 12), 6
    Graph.Bot = text(plot, "0", 10, T.Muted, F.Mono)
    Graph.Bot.Position, Graph.Bot.Size, Graph.Bot.ZIndex = UDim2.new(0, 8, 1, -15), UDim2.new(0.5, 0, 0, 12), 6
    Graph.Plot = plot
    plot:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
        Graph.render()
    end)
end

function Graph.render()
    local plot = Graph.Plot
    if not plot or not plot.Parent or State.Unloaded then
        return
    end
    local aw, ah = plot.AbsoluteSize.X, plot.AbsoluteSize.Y
    if ah < 2 or aw < 2 then
        return
    end
    local name = S.GraphMetric
    local m, h = Graph.Metrics[name], Graph.Hist[name]
    if not m or not h then
        return
    end
    local H = Graph.H
    local W = H * aw / ah -- local (unscaled) width: UIScale keeps the aspect ratio
    local N, n = Graph.N, #h
    local peak, sum, last = 0, 0, h[n] or 0
    for i = 1, n do
        local v = h[i]
        sum = sum + v
        if v > peak then
            peak = v
        end
    end
    local target = niceCeil(math.max(m.minHi, peak * 1.12))
    Graph.Hi = Graph.Hi + (target - Graph.Hi) * 0.4
    if math.abs(Graph.Hi - target) < target * 0.01 then
        Graph.Hi = target
    end
    local hi = Graph.Hi

    Graph.Now.Text = fmtNum(last, m.dec) .. " " .. m.unit
    Graph.Sub.Text = n > 0 and ("avg " .. fmtNum(sum / n, m.dec) .. "  |  peak " .. fmtNum(peak, m.dec)) or ""
    Graph.Top.Text = fmtNum(hi, hi < 10 and 1 or 0)

    local padL, padR, padT, padB = 8, 8, 18, 8
    local pw, ph = W - padL - padR, H - padT - padB
    local base = H - padB
    local function px(k) -- k = sample index 1..n, newest sample is always the right edge
        return padL + ((N - n + k - 1) / (N - 1)) * pw
    end
    local function py(v)
        return padT + ph * (1 - math.clamp(v, 0, hi) / hi)
    end
    for i = 1, N - 1 do
        local seg, b1, b2 = Graph.Segs[i], Graph.Bars[i * 2 - 1], Graph.Bars[i * 2]
        local k = i - (N - n)
        if k >= 1 and k < n then
            local x1, y1, x2, y2 = px(k), py(h[k]), px(k + 1), py(h[k + 1])
            local dx, dy = x2 - x1, y2 - y1
            seg.Position = UDim2.fromOffset((x1 + x2) / 2, (y1 + y2) / 2)
            seg.Size = UDim2.fromOffset(math.sqrt(dx * dx + dy * dy) + 1.2, 2)
            seg.Rotation = math.deg(math.atan2(dy, dx))
            seg.Visible = true
            local xm, ym1, ym2 = x1 + dx * 0.5, y1 + dy * 0.25, y1 + dy * 0.75
            b1.Position, b1.Size = UDim2.fromOffset(x1, base), UDim2.fromOffset(dx * 0.5 + 0.8, math.max(base - ym1, 0))
            b2.Position, b2.Size = UDim2.fromOffset(xm, base), UDim2.fromOffset(dx * 0.5 + 0.8, math.max(base - ym2, 0))
            b1.Visible, b2.Visible = true, true
        else
            seg.Visible, b1.Visible, b2.Visible = false, false, false
        end
    end
    if n >= 1 then
        local p = UDim2.fromOffset(px(n), py(h[n]))
        Graph.Dot.Position, Graph.Halo.Position = p, p
        Graph.Dot.Visible, Graph.Halo.Visible = true, true
    else
        Graph.Dot.Visible, Graph.Halo.Visible = false, false
    end
end

-- ============================================================================
-- [12] PANEL SHELL  (header, tab bar, pages, floating toggle, open / close animation)
-- ============================================================================
local Shell = {
    Open = false, Token = 0, Tab = nil, Pages = {}, TabBtns = {}, Built = false,
    onTab = function() end, onShown = function() end,
}
local TAB_NAMES = { "Home", "Points", "Utils", "FPS", "Setup" }

local function clampToScreen(obj, margin)
    local gui = Shell.Gui
    if not gui or not obj or not obj.Parent then
        return
    end
    local vp, sz, pos, anc = gui.AbsoluteSize, obj.AbsoluteSize, obj.AbsolutePosition, obj.AnchorPoint
    if vp.X < 1 or vp.Y < 1 then
        return
    end
    local x = math.clamp(pos.X, margin, math.max(vp.X - sz.X - margin, margin))
    local y = math.clamp(pos.Y, margin, math.max(vp.Y - sz.Y - margin, margin))
    obj.Position = UDim2.fromOffset(x + sz.X * anc.X, y + sz.Y * anc.Y)
end

local function iconButton(parent, kind)
    local b = Kit.button(parent, "", "outlined", UDim2.fromOffset(38, 38))
    for i = 1, (kind == "close") and 2 or 1 do
        new("Frame", {
            AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(kind == "close" and 15 or 13, 2),
            Rotation = (kind == "close") and (i == 1 and 45 or -45) or 0, BackgroundColor3 = (kind == "close") and T.Highlight or T.Text, BorderSizePixel = 0,
        }, b)
    end
    return b
end

function Shell.setBadge(str, running)
    local b = Shell.Badge
    if not b then
        return
    end
    if b.text.Text ~= str then
        b.text.Text = str
    end
    if b.running ~= running then
        b.running = running
        Anim.to(b.frame, { BackgroundColor3 = running and T.Container or T.Control }, 0.2, nil, nil, "c")
        Anim.to(b.stroke, { Color = running and T.Primary or T.Outline, Transparency = running and 0.6 or 0 }, 0.2, nil, nil, "c")
        Anim.to(b.text, { TextColor3 = running and T.Highlight or T.Text }, 0.2, nil, nil, "c")
        Anim.to(b.dot, { BackgroundColor3 = running and T.Primary or T.Muted }, 0.2, nil, nil, "c")
    end
end

function Shell.selectTab(name, instant)
    if Shell.Tab == name or not Shell.Pages[name] then
        return
    end
    local old, page = Shell.Pages[Shell.Tab], Shell.Pages[name]
    Shell.Tab = name
    S.ActiveTab = name
    for i, tabName in ipairs(TAB_NAMES) do
        local active = tabName == name
        Anim.to(Shell.TabBtns[tabName], { TextColor3 = active and T.Highlight or T.Muted }, instant and 0 or 0.18, nil, nil, "c")
        if active then
            Anim.to(Shell.Indicator, { Position = UDim2.new((i - 0.5) / #TAB_NAMES, 0, 1, 0) }, instant and 0 or 0.3, nil, nil, "p")
        end
    end
    if old then
        old.Visible = false
    end
    page.Position = instant and UDim2.fromOffset(0, 0) or UDim2.fromOffset(0, 14)
    page.Visible = true
    if not instant then
        Anim.to(page, { Position = UDim2.fromOffset(0, 0) }, 0.3, nil, nil, "p")
    end
    Shell.onTab(name)
end

function Shell.renderPill()
    local p = Shell.Pill
    if not p then
        return
    end
    Anim.to(p.frame, { BackgroundColor3 = Shell.Open and T.Container or T.Surface1 }, 0.2, nil, nil, "c")
    Anim.to(p.stroke, { Color = Shell.Open and T.Primary or T.OutlineHi }, 0.2, nil, nil, "c")
    Anim.to(p.glow, { BackgroundTransparency = Shell.Open and 0.86 or 0.95 }, 0.25, nil, nil, "g")
end

function Shell.setOpen(v)
    local holder = Shell.Holder
    if State.Unloaded or not holder then
        return
    end
    v = v and true or false
    Shell.Open = v
    Shell.Token = Shell.Token + 1
    local tok = Shell.Token
    local panel, ps = Shell.Panel, Shell.PanelScale
    if v then
        holder.Visible = true
        Anim.to(panel, { GroupTransparency = 0 }, 0.28, nil, nil, "g")
        Anim.to(ps, { Scale = 1 }, 0.34, nil, nil, "s")
        Anim.to(panel, { Position = UDim2.fromScale(0.5, 0.5) }, 0.34, nil, nil, "p")
        Anim.to(Shell.Aura, { BackgroundTransparency = 0.93 }, 0.34, nil, nil, "g")
        Anim.to(Shell.BorderStroke, { Transparency = 0 }, 0.3, nil, nil, "g")
        clampToScreen(holder, 6)
        Shell.onShown()
    else
        local qi, ei = Enum.EasingStyle.Quad, Enum.EasingDirection.In
        Anim.to(panel, { GroupTransparency = 1 }, 0.2, qi, ei, "g")
        Anim.to(ps, { Scale = 0.94 }, 0.22, qi, ei, "s")
        Anim.to(panel, { Position = UDim2.new(0.5, 0, 0.5, 12) }, 0.22, qi, ei, "p")
        Anim.to(Shell.Aura, { BackgroundTransparency = 1 }, 0.2, qi, ei, "g")
        Anim.to(Shell.BorderStroke, { Transparency = 1 }, 0.2, qi, ei, "g")
        task.delay(0.24, function()
            if tok == Shell.Token and not State.Unloaded and holder.Parent then
                holder.Visible = false
            end
        end)
    end
    Shell.renderPill()
end

function Shell.toggle()
    Shell.setOpen(not Shell.Open)
end

function Shell.fit()
    local gui = Shell.Gui
    if not gui then
        return
    end
    local vp = gui.AbsoluteSize
    if vp.X < 1 then
        return
    end
    local s = math.clamp(math.min((vp.X - 16) / PW, (vp.Y - 16) / PH, 1.15), 0.45, 1.15)
    if Shell.Fit then
        Shell.Fit.Scale = s
    end
    if Shell.LoaderFit then
        Shell.LoaderFit.Scale = math.clamp(math.min((vp.X - 24) / 340, 1.15), 0.6, 1.15)
    end
    clampToScreen(Shell.Holder, 6)
    clampToScreen(Shell.Pill and Shell.Pill.frame, 6)
end

-- builds the empty shell (header, tabs, empty pages). Pages are filled by Pages.* afterwards.
function Shell.build()
    local gui = new("ScreenGui", {
        Name = "TEAM_AKI_OBBY_Hub", IgnoreGuiInset = true, ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 1000,
    }, nil)
    mountGui(gui)
    Shell.Gui = gui

    local holder = new("Frame", {
        Name = "Holder", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(PW, PH),
        BackgroundTransparency = 1, Visible = false,
    }, gui)
    Shell.Holder = holder
    Shell.Fit = new("UIScale", { Scale = 1 }, holder)
    Shell.Aura = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(1, 30, 1, 30),
        BackgroundColor3 = T.Primary, BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 0,
    }, holder)
    corner(Shell.Aura, R.XL + 12)

    local panel = new("CanvasGroup", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 0, 0.5, 12), Size = UDim2.fromScale(1, 1),
        BackgroundColor3 = T.Canvas, BorderSizePixel = 0, GroupTransparency = 1, ZIndex = 1,
    }, holder)
    corner(panel, R.XL)
    Shell.Panel = panel
    Shell.PanelScale = new("UIScale", { Scale = 0.94 }, panel)
    local border = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 5 }, holder)
    corner(border, R.XL)
    Shell.BorderStroke = stroke(border, T.Outline, 1.5, 1)

    -- header ---------------------------------------------------------------
    local topGlow = new("Frame", { Size = UDim2.new(1, 0, 0, 150), BackgroundColor3 = T.Primary, BorderSizePixel = 0, ZIndex = 0 }, panel)
    new("UIGradient", {
        Rotation = 90,
        Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.9), NumberSequenceKeypoint.new(1, 1) }),
    }, topGlow)
    local header = new("Frame", { Size = UDim2.new(1, 0, 0, 56), BackgroundTransparency = 1, BorderSizePixel = 0, Active = true }, panel)
    local mark = new("Frame", {
        Position = UDim2.fromOffset(16, 13), Size = UDim2.fromOffset(30, 30), BackgroundColor3 = T.Primary, BorderSizePixel = 0,
    }, header)
    corner(mark, 10)
    local mt = text(mark, "A", 16, T.OnPrimary, F.Bold, Enum.TextXAlignment.Center)
    mt.Size = UDim2.fromScale(1, 1)
    local t1 = text(header, "TEAM AKI", 15, T.Text, F.Bold)
    t1.Position, t1.Size = UDim2.fromOffset(56, 10), UDim2.fromOffset(130, 20)
    local t2 = text(header, "Auto Obby", 11, T.Muted, F.Reg)
    t2.Position, t2.Size = UDim2.fromOffset(56, 29), UDim2.fromOffset(130, 16)

    local close = iconButton(header, "close")
    close.AnchorPoint, close.Position = Vector2.new(1, 0.5), UDim2.new(1, -12, 0.5, 0)
    local mini = iconButton(header, "mini")
    mini.AnchorPoint, mini.Position = Vector2.new(1, 0.5), UDim2.new(1, -56, 0.5, 0)
    Shell.CloseBtn, Shell.MiniBtn = close, mini

    -- status badge: auto-width pill (idle = matte, running = aura tint)
    local bf = new("Frame", {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -102, 0.5, 0), Size = UDim2.fromOffset(0, 28),
        AutomaticSize = Enum.AutomaticSize.X, BackgroundColor3 = T.Control, BorderSizePixel = 0, ClipsDescendants = true,
    }, header)
    corner(bf, R.FULL)
    local bst = stroke(bf, T.Outline, 1, 0)
    new("UISizeConstraint", { MaxSize = Vector2.new(150, 28) }, bf)
    pad(bf, 10, 0, 10, 0)
    new("UIListLayout", {
        FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6),
        VerticalAlignment = Enum.VerticalAlignment.Center, SortOrder = Enum.SortOrder.LayoutOrder,
    }, bf)
    local bdot = new("Frame", { Size = UDim2.fromOffset(8, 8), BackgroundColor3 = T.Muted, BorderSizePixel = 0, LayoutOrder = 1 }, bf)
    corner(bdot, R.FULL)
    local btxt = text(bf, "Idle", 12, T.Text, F.Med)
    btxt.Size, btxt.AutomaticSize, btxt.TextTruncate, btxt.LayoutOrder = UDim2.fromOffset(0, 28), Enum.AutomaticSize.X, Enum.TextTruncate.None, 2
    Shell.Badge = { frame = bf, dot = bdot, text = btxt, stroke = bst, running = false }

    Kit.drag(header, function()
        return { pos = holder.Position }
    end, function(st, dx, dy)
        holder.Position = UDim2.new(st.pos.X.Scale, st.pos.X.Offset + dx, st.pos.Y.Scale, st.pos.Y.Offset + dy)
    end, function()
        clampToScreen(holder, 6)
    end)

    -- tab bar --------------------------------------------------------------
    new("Frame", { Position = UDim2.fromOffset(0, 56), Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = T.Outline, BorderSizePixel = 0 }, panel)
    local bar = new("Frame", { Position = UDim2.fromOffset(0, 57), Size = UDim2.new(1, 0, 0, 46), BackgroundTransparency = 1, BorderSizePixel = 0 }, panel)
    new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = T.Outline, BorderSizePixel = 0 }, bar)
    Kit.Scroll = nil
    for i, name in ipairs(TAB_NAMES) do
        local b = new("TextButton", {
            Position = UDim2.fromScale((i - 1) / #TAB_NAMES, 0), Size = UDim2.fromScale(1 / #TAB_NAMES, 1), BackgroundTransparency = 1,
            AutoButtonColor = false, Text = name, Font = F.Med, TextSize = 13, TextColor3 = T.Muted, BorderSizePixel = 0,
        }, bar)
        Shell.TabBtns[name] = b
        Kit.tap(b, function()
            Shell.selectTab(name, false)
        end)
    end
    Shell.Indicator = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5 / #TAB_NAMES, 0, 1, 0), Size = UDim2.new(1 / #TAB_NAMES, -28, 0, 3),
        BackgroundColor3 = T.Primary, BorderSizePixel = 0, ZIndex = 2,
    }, bar)
    corner(Shell.Indicator, R.FULL)

    -- pages ----------------------------------------------------------------
    local body = new("Frame", {
        Position = UDim2.fromOffset(0, 104), Size = UDim2.new(1, 0, 1, -104), BackgroundTransparency = 1, BorderSizePixel = 0, ClipsDescendants = true,
    }, panel)
    for _, name in ipairs(TAB_NAMES) do
        local page = Kit.page()
        page.Parent = body
        Shell.Pages[name] = page
    end

    -- floating toggle ------------------------------------------------------------
    local pglow = new("Frame", {
        AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 8, 0.3, 0), Size = UDim2.fromOffset(136, 56),
        BackgroundColor3 = T.Primary, BackgroundTransparency = 0.95, BorderSizePixel = 0, Visible = false, ZIndex = 19,
    }, gui)
    corner(pglow, R.FULL)
    local pill = new("TextButton", {
        Name = "Toggle", AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 14, 0.3, 0), Size = UDim2.fromOffset(124, 44),
        BackgroundColor3 = T.Surface1, AutoButtonColor = false, Text = "", Visible = false, ZIndex = 20, BorderSizePixel = 0,
    }, gui)
    corner(pill, R.FULL)
    local pst = stroke(pill, T.OutlineHi, 1.5, 0)
    local phalo = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0, 26, 0.5, 0), Size = UDim2.fromOffset(26, 26),
        BackgroundColor3 = T.Primary, BackgroundTransparency = 0.85, BorderSizePixel = 0, ZIndex = 20,
    }, pill)
    corner(phalo, R.FULL)
    local pdot = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0, 26, 0.5, 0), Size = UDim2.fromOffset(10, 10),
        BackgroundColor3 = T.Primary, BorderSizePixel = 0, ZIndex = 21,
    }, pill)
    corner(pdot, R.FULL)
    local plbl = text(pill, "AKI OBBY", 14, T.Text, F.Bold)
    plbl.Position, plbl.Size, plbl.ZIndex = UDim2.fromOffset(46, 0), UDim2.new(1, -56, 1, 0), 21
    Shell.Pill = { frame = pill, glow = pglow, stroke = pst, dot = pdot }
    pill:GetPropertyChangedSignal("Position"):Connect(function()
        pglow.Position = UDim2.new(pill.Position.X.Scale, pill.Position.X.Offset - 6, pill.Position.Y.Scale, pill.Position.Y.Offset)
    end)
    pill:GetPropertyChangedSignal("Visible"):Connect(function()
        pglow.Visible = pill.Visible
    end)
    Kit.drag(pill, function()
        return { pos = pill.Position }
    end, function(st, dx, dy, moved)
        if moved > 6 then
            pill.Position = UDim2.new(st.pos.X.Scale, st.pos.X.Offset + dx, st.pos.Y.Scale, st.pos.Y.Offset + dy)
        end
    end, function(_, moved)
        if moved <= 7 then
            Shell.toggle()
        else
            clampToScreen(pill, 6)
        end
    end)

    Kit.tap(mini, function()
        Shell.setOpen(false)
    end)

    addConn(gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(Shell.fit))
    Shell.fit()
    Shell.Built = true
end



-- ============================================================================
-- [13] TAB PAGES
-- ============================================================================
local Pages = {}
local Home = { Status = {}, Chips = {} }
local Pts = { Sel = nil, PageNo = 1, PAGE = 20, dyn = {}, cpRows = {}, listDirty = true, stateDirty = false, clearArmed = 0, Ed = {} }

UI.markListDirty = function()
    Pts.listDirty = true
end
UI.markState = function()
    Pts.stateDirty = true
end

local function grid(row, cellH)
    local g = new("Frame", {
        Position = UDim2.fromOffset(14, 12), Size = UDim2.new(1, -28, 1, -12), BackgroundTransparency = 1, BorderSizePixel = 0,
    }, row)
    new("UIGridLayout", {
        CellSize = UDim2.new(1 / 3, -6, 0, cellH), CellPadding = UDim2.fromOffset(9, 8), SortOrder = Enum.SortOrder.LayoutOrder,
        HorizontalAlignment = Enum.HorizontalAlignment.Left, VerticalAlignment = Enum.VerticalAlignment.Top,
    }, g)
    return g
end

local function quickRescan()
    if CP.Scanning then
        State.Status = "Scan already running"
        return
    end
    State.Status = "Rescanning..."
    task.spawn(function()
        rescanNow()
        pcall(rebuildList)
        UI.markState()
        State.Status = "Scan done"
    end)
end

-- ---------------------------------------------------------------- HOME ------------
function Pages.Home(page)
    -- status ---------------------------------------------------------------
    local sc = Kit.card(page, "Status")
    local sr = Kit.plain(sc, 100)
    for i, n in ipairs({ "Checkpoints", "Next target", "Status" }) do
        local y = 8 + (i - 1) * 22
        local l = text(sr, n, 12, T.Muted, F.Reg)
        l.Position, l.Size = UDim2.fromOffset(14, y), UDim2.fromOffset(96, 20)
        local v = text(sr, "-", 12, i == 3 and T.Highlight or T.Text, F.Med, XR)
        v.Position, v.Size = UDim2.new(0, 110, 0, y), UDim2.new(1, -124, 0, 20)
        Home.Status[i] = v
    end
    local track = new("Frame", { Position = UDim2.fromOffset(14, 84), Size = UDim2.new(1, -28, 0, 6), BackgroundColor3 = T.Control, BorderSizePixel = 0 }, sr)
    corner(track, R.FULL)
    Home.Fill = new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = T.Primary, BorderSizePixel = 0 }, track)
    corner(Home.Fill, R.FULL)

    -- quick actions (moved here from Setup: one tap away) --------------------
    local qc = Kit.card(page, "Quick Actions")
    local qr = Kit.plain(qc, 2 * 44 + 8 + 24)
    local g = grid(qr, 44)
    local defs = {
        { "TP Next", "filled", function()
            runNext("tp")
        end },
        { "Fly Next", "filled", function()
            runNext("fly")
        end },
        { "Stop", "tonal", stopAll },
        { "Rescan", "outlined", quickRescan },
        { "Reset", "outlined", function()
            CP.Visited, CP.Tries = {}, {}
            UI.markState()
            State.Status = "Progress reset"
        end },
        { "Clear Skips", "outlined", function()
            CP.Skipped = {}
            UI.markState()
            State.Status = "Skip list cleared"
        end },
    }
    for i, d in ipairs(defs) do
        local b = Kit.button(g, d[1], d[2], nil, 12)
        b.LayoutOrder = i
        Kit.tap(b, d[3])
    end

    -- live telemetry -----------------------------------------------------------
    local tc = Kit.card(page, "Live Telemetry")
    Kit.segmented(tc, nil, { "FPS", "Ping", "Speed" }, function()
        return S.GraphMetric
    end, function(v)
        S.GraphMetric = v
        Graph.Hi = Graph.Metrics[v].minHi
        Graph.render()
    end)
    local gr = Kit.plain(tc, 46 + Graph.H + 14)
    Graph.build(gr)
    local cr = Kit.plain(tc, 3 * 30 + 2 * 8 + 24)
    local cg = grid(cr, 30)
    local chipDefs = {
        { "Fly", function() return Fly.Active end },
        { "Runner", function() return Runner.Busy end },
        { "Speed", function() return S.SpeedOn end },
        { "Jump", function() return S.JumpOn end },
        { "Inf Jump", function() return S.InfJump end },
        { "Bunny", function() return S.Bunny end },
        { "Noclip", function() return S.Noclip end },
        { "Fullbright", function() return S.Fullbright end },
        { "Max FPS", function() return S.Perf end },
    }
    for i, d in ipairs(chipDefs) do
        local f = new("Frame", { LayoutOrder = i, BackgroundColor3 = T.Surface2, BorderSizePixel = 0 }, cg)
        corner(f, R.FULL)
        local st = stroke(f, T.Outline, 1, 0)
        local lb = text(f, d[1], 11, T.Muted, F.Bold, Enum.TextXAlignment.Center)
        lb.Size = UDim2.fromScale(1, 1)
        Home.Chips[i] = { get = d[2], frame = f, stroke = st, label = lb, on = false }
    end

    -- auto run -----------------------------------------------------------------
    local ac = Kit.card(page, "Auto Run")
    Kit.toggle(ac, "Auto TP All Stages", "Runs every checkpoint in order", function()
        return S.AutoTP
    end, function(v)
        if v then
            startRun("auto", "tp")
        else
            stopAll()
        end
        UI.syncAll()
    end)
    Kit.toggle(ac, "Auto Fly All Checkpoints", "Flies every checkpoint in order", function()
        return S.AutoFly
    end, function(v)
        if v then
            startRun("auto", "fly")
        else
            stopAll()
        end
        UI.syncAll()
    end)
    Kit.slider(ac, "Delay Between Targets", 0, 5, 0.05, function(v)
        return string.format("%.2fs", v)
    end, function()
        return S.Delay
    end, function(v)
        S.Delay = v
    end)
    Kit.slider(ac, "Fly Speed (all flying)", 10, 500, 5, function(v)
        return string.format("%d st/s", v)
    end, function()
        return S.FlySpeed
    end, function(v)
        S.FlySpeed = v
    end)

    -- flight -----------------------------------------------------------------------
    local fc = Kit.card(page, "Flight")
    Kit.toggle(fc, "Free Fly", "Joystick = move, camera = direction", function()
        return S.FreeFly
    end, function(v)
        setFreeFly(v)
        UI.syncAll()
    end)
    Kit.toggle(fc, "Fly Noclip", "OFF = solid (bump into walls) - applies to all flying", function()
        return S.FlyGhost
    end, function(v)
        S.FlyGhost = v
        if Fly.Active then
            Fly.applyNoclip()
        end
    end)
    Kit.toggle(fc, "Damage Shield", "Ignore touch damage while flying (also touch triggers)", function()
        return S.FlyGuard
    end, function(v)
        S.FlyGuard = v
        if Fly.Active then
            Fly.applyNoclip()
        end
    end)
    Kit.toggle(fc, "Up / Down Buttons", "Show UP / DOWN pad while flying", function()
        return S.FlyPad
    end, function(v)
        S.FlyPad = v
        UI.refreshFlyPad()
    end)
end

-- ---------------------------------------------------------------- POINTS ----------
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
    local Ed = Pts.Ed
    if Pts.Sel and not indexOf(Pts.Sel) then
        Pts.Sel = nil
    end
    local p = Pts.Sel
    Ed.title.Text = p and ("EDITING #" .. indexOf(p)) or "Press EDIT on a point to configure it"
    Ed.name.Text = p and p.Name or ""
    Ed.speed.Text = (p and p.Speed) and tostring(p.Speed) or ""
    Ed.delay.Text = (p and p.Delay) and tostring(p.Delay) or ""
    Ed.mode.Text = p and p.Mode or "TP"
    Ed.on.Text = (p and p.On == false) and "OFF" or "ON"
end

local function edited()
    scheduleSave()
    UI.markListDirty()
    loadEditor()
end

local function pointSub(p)
    local s = string.format("%.0f, %.0f, %.0f", p.Pos.X, p.Pos.Y, p.Pos.Z) .. "  |  " .. p.Mode
    if p.Mode == "FLY" then
        s = s .. " " .. string.format("%g", p.Speed or S.FlySpeed)
    end
    s = s .. "  d" .. string.format("%g", p.Delay or S.Delay)
    if p.On == false then
        s = s .. "  OFF"
    end
    return s
end

function Pts.rebuild()
    Pts.listDirty, Pts.stateDirty = false, false
    for _, r in ipairs(Pts.dyn) do
        r:Destroy()
    end
    Pts.dyn, Pts.cpRows = {}, {}
    Pts.ptsTitle.Text = "Saved Points (" .. #Points .. ")"
    local scrollKeep = Kit.Scroll
    Kit.Scroll = Shell.Pages.Points

    for i, p in ipairs(Points) do
        local row = Kit.listRow(Pts.ptsCard, 100 + i, i .. ". " .. p.Name, pointSub(p), {
            { "TP", "filled", function()
                runSingle("tp", p)
            end },
            { "FLY", "tonal", function()
                runSingle("fly", p, p.Speed)
            end },
            { "EDIT", "outlined", function()
                Pts.Sel = p
                loadEditor()
                UI.markListDirty()
            end },
        }, (p == Pts.Sel) and T.Highlight or (p.On == false and T.Muted or T.Text))
        Pts.dyn[#Pts.dyn + 1] = row
    end

    local pages = math.max(1, math.ceil(#CP.List / Pts.PAGE))
    Pts.PageNo = math.clamp(Pts.PageNo, 1, pages)
    Pts.pager.Text = "Page " .. Pts.PageNo .. "/" .. pages
    for i = (Pts.PageNo - 1) * Pts.PAGE + 1, math.min(#CP.List, Pts.PageNo * Pts.PAGE) do
        local e = CP.List[i]
        local row, t, s, btns = Kit.listRow(Pts.cpCard, 300 + i, i .. ". " .. e.Name, "", {
            { "TP", "filled", function()
                runSingle("tp", e)
            end },
            { "FLY", "tonal", function()
                runSingle("fly", e)
            end },
            { "SKIP", "outlined", function()
                CP.Skipped[e.Sig] = (not CP.Skipped[e.Sig]) or nil
                UI.markState()
            end },
        })
        Pts.dyn[#Pts.dyn + 1] = row
        Pts.cpRows[#Pts.cpRows + 1] = { e = e, title = t, sub = s, skip = btns[3] }
    end
    Kit.Scroll = scrollKeep
    UI.markState()
end

function Pts.refresh()
    Pts.stateDirty = false
    local total, done = countProgress()
    Pts.cpTitle.Text = "Detected Checkpoints (" .. done .. "/" .. total .. ")"
    for _, r in ipairs(Pts.cpRows) do
        local e = r.e
        local sk, vis = CP.Skipped[e.Sig], CP.Visited[e.Sig]
        r.sub.Text = (e.Num and ("#" .. e.Num .. "  ") or "") .. (sk and "skipped" or (vis and "done" or "pending"))
        r.title.TextColor3 = sk and T.Muted or (vis and T.Highlight or T.Text)
        r.skip.Text = sk and "USE" or "SKIP"
    end
end

function Pages.Points(page)
    local Ed = Pts.Ed
    local mc = Kit.card(page, "Route")
    local ir = Kit.plain(mc, 62)
    local nameBox = Kit.textbox(ir, "Point name (optional)")
    nameBox.Position, nameBox.Size = UDim2.fromOffset(14, 11), UDim2.new(1, -132, 0, 40)
    local addBtn = Kit.button(ir, "ADD HERE", "filled", UDim2.fromOffset(94, 40), 12)
    addBtn.AnchorPoint, addBtn.Position = Vector2.new(1, 0), UDim2.new(1, -14, 0, 11)
    Kit.tap(addBtn, function()
        local _, root = getChar()
        if not root then
            State.Status = "Character not ready"
            return
        end
        local txt = trim(nameBox.Text)
        if txt == "" then
            txt = "Point " .. (#Points + 1)
        end
        Points[#Points + 1] = newPoint(string.sub(txt, 1, 28), root.Position)
        Pts.Sel = Points[#Points]
        nameBox.Text = ""
        loadEditor()
        scheduleSave()
        UI.markListDirty()
    end)
    Kit.segmented(mc, "Route Mode", { "AUTO", "TP", "FLY" }, function()
        return S.RouteMode
    end, function(v)
        S.RouteMode = v
    end)
    Kit.toggle(mc, "Run Route", "Visits all ON points in list order", function()
        return S.RouteRun
    end, function(v)
        if v then
            startRun("route", "route")
        else
            stopAll()
        end
        UI.syncAll()
    end)
    Kit.toggle(mc, "Loop Route", nil, function()
        return S.RouteLoop
    end, function(v)
        S.RouteLoop = v
    end)
    Kit.action(mc, "Clear All Points", "Tap twice to confirm", "CLEAR", "tonal", function(btn)
        if os.clock() - Pts.clearArmed < 2.5 then
            Points, Pts.Sel, Pts.clearArmed = {}, nil, 0
            btn.Text = "CLEAR"
            loadEditor()
            scheduleSave()
            UI.markListDirty()
        else
            Pts.clearArmed = os.clock()
            btn.Text = "SURE?"
            task.delay(2.5, function()
                if btn.Parent and os.clock() - Pts.clearArmed >= 2.4 then
                    btn.Text = "CLEAR"
                end
            end)
        end
    end)

    -- editor ---------------------------------------------------------------------
    local ec = Kit.card(page, "Point Editor")
    local er = Kit.plain(ec, 164)
    Ed.title = text(er, "", 12, T.Highlight, F.Bold)
    Ed.title.Position, Ed.title.Size = UDim2.fromOffset(14, 8), UDim2.new(1, -28, 0, 18)
    Ed.name = Kit.textbox(er, "Point name")
    Ed.name.Position, Ed.name.Size = UDim2.fromOffset(14, 30), UDim2.new(1, -28, 0, 36)
    local ls = text(er, "Speed", 12, T.Muted, F.Reg)
    ls.Position, ls.Size = UDim2.fromOffset(14, 74), UDim2.fromOffset(44, 34)
    Ed.speed = Kit.textbox(er, "default")
    Ed.speed.Position, Ed.speed.Size = UDim2.fromOffset(58, 74), UDim2.new(0.5, -66, 0, 34)
    local ld = text(er, "Delay", 12, T.Muted, F.Reg)
    ld.Position, ld.Size = UDim2.new(0.5, 8, 0, 74), UDim2.fromOffset(44, 34)
    Ed.delay = Kit.textbox(er, "default")
    Ed.delay.Position, Ed.delay.Size = UDim2.new(0.5, 52, 0, 74), UDim2.new(0.5, -66, 0, 34)
    local br = new("Frame", { Position = UDim2.fromOffset(14, 118), Size = UDim2.new(1, -28, 0, 38), BackgroundTransparency = 1 }, er)
    new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder }, br)
    local function eb(label, variant, order, fn)
        local b = Kit.button(br, label, variant, UDim2.new(1 / 6, -5, 1, 0), 11)
        b.LayoutOrder = order
        Kit.tap(b, function()
            if Pts.Sel and indexOf(Pts.Sel) then
                fn(Pts.Sel)
            end
        end)
        return b
    end
    Ed.mode = eb("TP", "tonal", 1, function(p)
        p.Mode = (p.Mode == "TP") and "FLY" or "TP"
        edited()
    end)
    Ed.on = eb("ON", "filled", 2, function(p)
        p.On = (p.On == false)
        edited()
    end)
    eb("UP", "outlined", 3, function(p)
        local i = indexOf(p)
        if i > 1 then
            Points[i], Points[i - 1] = Points[i - 1], Points[i]
            edited()
        end
    end)
    eb("DN", "outlined", 4, function(p)
        local i = indexOf(p)
        if i < #Points then
            Points[i], Points[i + 1] = Points[i + 1], Points[i]
            edited()
        end
    end)
    eb("SET", "outlined", 5, function(p)
        local _, root = getChar()
        if root then
            p.Pos = root.Position
            edited()
        end
    end)
    eb("DEL", "tonal", 6, function(p)
        table.remove(Points, indexOf(p))
        Pts.Sel = nil
        edited()
    end)
    local hint = text(ec, "Blank speed / delay = global.  Speed = studs/s (FLY only), Delay = seconds after arriving.", 11, T.Muted, F.Reg)
    hint.Size, hint.TextWrapped, hint.TextTruncate, hint.LayoutOrder = UDim2.new(1, 0, 0, 36), true, Enum.TextTruncate.None, nextOrder(ec)
    hint.TextYAlignment = Enum.TextYAlignment.Top
    pad(hint, 14, 4, 14, 0)

    Ed.name.FocusLost:Connect(function()
        local txt = trim(Ed.name.Text)
        if Pts.Sel and txt ~= "" then
            Pts.Sel.Name = string.sub(txt, 1, 28)
        end
        edited()
    end)
    Ed.speed.FocusLost:Connect(function()
        if Pts.Sel then
            local txt = trim(Ed.speed.Text)
            local v = tonumber(txt)
            if txt == "" then
                Pts.Sel.Speed = nil
            elseif v then
                Pts.Sel.Speed = math.clamp(v, 5, 1000)
            end
        end
        edited()
    end)
    Ed.delay.FocusLost:Connect(function()
        if Pts.Sel then
            local txt = trim(Ed.delay.Text)
            local v = tonumber(txt)
            if txt == "" then
                Pts.Sel.Delay = nil
            elseif v then
                Pts.Sel.Delay = math.clamp(v, 0, 120)
            end
        end
        edited()
    end)
    loadEditor()

    -- lists ------------------------------------------------------------------------
    Pts.ptsCard, Pts.ptsTitle = Kit.card(page, "Saved Points (0)")
    Pts.cpCard, Pts.cpTitle = Kit.card(page, "Detected Checkpoints")
    local pr = Kit.plain(Pts.cpCard, 56)
    pr.LayoutOrder = 1
    Pts.pager = text(pr, "Page 1/1", 13, T.Text, F.Med)
    Pts.pager.Position, Pts.pager.Size = UDim2.fromOffset(14, 0), UDim2.new(1, -200, 1, 0)
    local function pg(label, x, w, variant, fn)
        local b = Kit.button(pr, label, variant, UDim2.fromOffset(w, 36), 12)
        b.AnchorPoint, b.Position = Vector2.new(1, 0.5), UDim2.new(1, -x, 0.5, 0)
        Kit.tap(b, fn)
    end
    pg("IMPORT", 14, 80, "filled", function()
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
    pg(">", 100, 40, "outlined", function()
        Pts.PageNo = Pts.PageNo + 1
        UI.markListDirty()
    end)
    pg("<", 146, 40, "outlined", function()
        Pts.PageNo = math.max(1, Pts.PageNo - 1)
        UI.markListDirty()
    end)
end

-- ---------------------------------------------------------------- UTILS -----------
-- Exactly the features of the Aim & ESP "Move" tab (no TP Blind, no God Mode).
function Pages.Utils(page)
    local sc = Kit.card(page, "Speed")
    Kit.toggle(sc, "Speed Boost", nil, function()
        return S.SpeedOn
    end, function(v)
        Util.applySpeed(v)
    end)
    Kit.segmented(sc, "Method", { "Hybrid", { Value = "WalkSpeed", Label = "Walk" }, "CFrame" }, function()
        return S.SpeedMethod
    end, function(v)
        S.SpeedMethod = v
        Util.applySpeed(S.SpeedOn)
    end)
    Kit.slider(sc, "Speed", 16, 150, 1, function(v)
        return string.format("%d st/s", math.round(v))
    end, function()
        return S.WalkSpeed
    end, function(v)
        S.WalkSpeed = math.round(v)
    end)

    local jc = Kit.card(page, "Jump")
    Kit.toggle(jc, "Jump Boost", nil, function()
        return S.JumpOn
    end, function(v)
        Util.applyJump(v)
    end)
    Kit.slider(jc, "Jump Height", 7, 120, 1, function(v)
        return string.format("%d st", math.round(v))
    end, function()
        return S.JumpHeight
    end, function(v)
        S.JumpHeight = math.round(v)
        if S.JumpOn then
            Util.applyJump(true)
        end
    end)
    Kit.toggle(jc, "Infinite Jump", nil, function()
        return S.InfJump
    end, function(v)
        S.InfJump = v
    end)
    Kit.toggle(jc, "Bunny Hop", "Auto-hop with carried momentum", function()
        return S.Bunny
    end, function(v)
        Util.applyBunny(v)
    end)

    local wc = Kit.card(page, "World")
    Kit.toggle(wc, "Noclip", "Pass through walls", function()
        return S.Noclip
    end, function(v)
        Util.applyNoclip(v)
    end)
    Kit.toggle(wc, "Fullbright", "Clears fog & shadows locally", function()
        return S.Fullbright
    end, function(v)
        Fullbright.set(v)
    end)
    Kit.action(wc, "Unstick Character", "Fixes a frozen / dead-on-ground character", "UNSTICK", "tonal", function()
        if Util.unstick() then
            State.Status = "Character unstuck"
        else
            State.Status = "No character found"
        end
    end, 104)
end

-- ---------------------------------------------------------------- FPS -------------
function Pages.FPS(page)
    local pc = Kit.card(page, "Performance Mode")
    Kit.toggle(pc, "Max FPS Mode", "Low quality, no shadows / effects / particles", function()
        return S.Perf
    end, function(v)
        Perf.set(v)
    end)
    Kit.toggle(pc, "Hide Textures & Decals", "Applies the next time Max FPS is enabled", function()
        return S.PerfTextures
    end, function(v)
        S.PerfTextures = v
    end)
    Kit.toggle(pc, "Hide Other Players", "Big FPS gain on full servers", function()
        return S.PerfPlayers
    end, function(v)
        Perf.hidePlayers(v)
    end)
    Kit.toggle(pc, "Unlock FPS Cap", type(setfpscap) == "function" and "Removes the 60 FPS limit" or "Not supported by this executor", function()
        return S.FpsUnlock
    end, function(v)
        Perf.fpsUnlock(v)
    end)

    local mc = Kit.card(page, "Monitor")
    Kit.toggle(mc, "FPS / Ping HUD", "Small live readout on screen", function()
        return S.Stats
    end, function(v)
        S.Stats = v
        UI.refreshHud()
    end)
    Kit.toggle(mc, "Lock HUD Position", "Off = drag the HUD anywhere", function()
        return S.StatsLocked
    end, function(v)
        S.StatsLocked = v
        UI.refreshHud()
    end)
    Kit.slider(mc, "HUD Size", 0.6, 2.5, 0.1, function(v)
        return string.format("x%.1f", v)
    end, function()
        return S.StatsScale
    end, function(v)
        S.StatsScale = v
        UI.refreshHud()
    end)
    Kit.action(mc, "Reset HUD Position", nil, "RESET", "outlined", function()
        S.StatsPosX, S.StatsPosY = 0.5, 0.012
        UI.refreshHud()
        scheduleSave()
    end)
end

-- ---------------------------------------------------------------- SETUP -----------
local requestUnload -- assigned in [15]

function Pages.Setup(page)
    local rc = Kit.card(page, "Registration")
    Kit.slider(rc, "Checkpoint Dwell", 0.05, 2, 0.05, function(v)
        return string.format("%.2fs", v)
    end, function()
        return S.Dwell
    end, function(v)
        S.Dwell = v
    end)
    Kit.toggle(rc, "Force Touch Signal", "Fires touch events when available", function()
        return S.ForceTouch
    end, function(v)
        S.ForceTouch = v
    end)

    local sc = Kit.card(page, "Checkpoint Scanner")
    Kit.toggle(sc, "Auto Rescan When Done", "Rescans once every checkpoint is done", function()
        return S.AutoRescan
    end, function(v)
        S.AutoRescan = v
        CP.DoneSince = nil
    end)
    Kit.slider(sc, "Rescan Delay", 3, 120, 1, function(v)
        return string.format("%ds", v)
    end, function()
        return S.RescanDelay
    end, function(v)
        S.RescanDelay = v
        CP.DoneSince = nil
    end)

    local uc = Kit.card(page, "Script")
    Kit.action(uc, "Unload Script", "Restores everything and removes the UI", "UNLOAD", "tonal", function()
        requestUnload()
    end, 100)
end

-- ============================================================================
-- [14] FLOATING WIDGETS: STATS HUD, FLY PAD, FLY KEYS
-- ============================================================================
local Hud = {}

function Hud.build()
    local gui = new("ScreenGui", {
        Name = "TEAM_AKI_OBBY_Hud", IgnoreGuiInset = true, ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 1001,
    }, nil)
    mountGui(gui)
    Hud.Gui = gui
    local lbl = new("TextLabel", {
        Name = "StatsHud", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromScale(S.StatsPosX, S.StatsPosY), Size = UDim2.fromOffset(150, 28),
        Font = F.Mono, Text = "FPS 60 | 0ms", TextSize = 12, TextColor3 = T.Highlight, Visible = false, Active = false, ZIndex = 20,
        BackgroundColor3 = T.Surface1, BackgroundTransparency = 0.08, BorderSizePixel = 0,
    }, gui)
    corner(lbl, R.FULL)
    Hud.Stroke = stroke(lbl, T.Primary, 1.2, 0.55)
    Hud.Scale = new("UIScale", { Scale = S.StatsScale }, lbl)
    Hud.Label = lbl
    Kit.drag(lbl, function()
        if S.StatsLocked then
            return nil
        end
        return { x = S.StatsPosX, y = S.StatsPosY }
    end, function(st, dx, dy)
        local vp = gui.AbsoluteSize
        S.StatsPosX = math.clamp(st.x + dx / math.max(vp.X, 1), 0.03, 0.97)
        S.StatsPosY = math.clamp(st.y + dy / math.max(vp.Y, 1), 0, 0.96)
        lbl.Position = UDim2.fromScale(S.StatsPosX, S.StatsPosY)
    end, scheduleSave)
end

UI.refreshHud = function()
    local lbl = Hud.Label
    if not lbl or not lbl.Parent then
        return
    end
    S.StatsScale = math.clamp(S.StatsScale, 0.6, 2.5)
    lbl.Visible = S.Stats and not State.Unloaded
    lbl.Active = S.Stats and not S.StatsLocked
    lbl.Position = UDim2.fromScale(S.StatsPosX, S.StatsPosY)
    Hud.Scale.Scale = S.StatsScale
    Hud.Stroke.Color = S.StatsLocked and T.Primary or T.Highlight
    Hud.Stroke.Transparency = S.StatsLocked and 0.55 or 0
    lbl.TextColor3 = S.StatsLocked and T.Highlight or T.Text
    lbl.Text = "FPS " .. Stat.fps .. " | " .. Stat.ping .. "ms"
end

local FlyPad = {}

function FlyPad.build()
    local frame = new("Frame", {
        BackgroundTransparency = 1, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -16, 0.5, 0),
        Size = UDim2.fromOffset(60, 128), Visible = false, ZIndex = 20,
    }, Hud.Gui)
    FlyPad.Frame = frame
    local held = {}
    for _, def in ipairs({ { "UP", 0, "Up" }, { "DOWN", 68, "Down" } }) do
        local b = Kit.button(frame, def[1], "tonal", UDim2.fromOffset(60, 60), 12)
        b.Position = UDim2.fromOffset(0, def[2])
        b.ZIndex = 21
        corner(b, R.FULL)
        b.InputBegan:Connect(function(input)
            if isPointer(input) and input.UserInputState == Enum.UserInputState.Begin then
                held[def[3]] = input
                Fly[def[3]] = true
            end
        end)
    end
    addConn(UIS.InputEnded:Connect(function(input)
        for key, tr in pairs(held) do
            if tr == input or not isLive(tr.UserInputState) then
                held[key] = nil
                Fly[key] = false
            end
        end
    end))
end

UI.refreshFlyPad = function()
    if FlyPad.Frame and FlyPad.Frame.Parent then
        FlyPad.Frame.Visible = S.FreeFly and S.FlyPad and not State.Unloaded
    end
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



-- ============================================================================
-- [15] TELEMETRY, MASTER LOOP, UNLOAD, LOADER & STARTUP
-- ============================================================================
Shell.onTab = function(name)
    if name == "Points" then
        Pts.listDirty, Pts.stateDirty = true, true
    elseif name == "Home" then
        Graph.render()
    end
end
Shell.onShown = function()
    Pts.listDirty, Pts.stateDirty = true, true
    Graph.render()
end

-- one real sample per tick: FPS (measured), Ping (Roblox stats), Speed (character velocity)
local Tel = { pingT = 0, flip = false }
local function sampleTelemetry(win)
    local fps = Stat.frames / math.max(Stat.acc, 1e-3)
    Stat.acc, Stat.frames = 0, 0
    Stat.fps = math.floor(fps + 0.5)
    Tel.pingT = Tel.pingT + win
    if StatsService and Tel.pingT >= 0.5 then
        Tel.pingT = 0
        pcall(function()
            Stat.ping = math.floor(StatsService.Network.ServerStatsItem["Data Ping"]:GetValue() + 0.5)
        end)
    end
    local spd = 0
    local _, root = getChar()
    if root then
        local v = root.AssemblyLinearVelocity
        spd = Vector3.new(v.X, 0, v.Z).Magnitude
    end
    Graph.push("FPS", fps)
    Graph.push("Ping", Stat.ping)
    Graph.push("Speed", spd)
end

local function updateHome()
    local total, done = countProgress()
    Home.Status[1].Text = total .. " found, " .. done .. " done"
    local e = nextEntry()
    Home.Status[2].Text = e and (e.Name .. (e.Num and (" #" .. e.Num) or "")) or "none"
    Home.Status[3].Text = State.Status or "Idle"
    local ratio = total > 0 and (done / total) or 0
    if ratio ~= Home.LastRatio then
        Home.LastRatio = ratio
        Anim.to(Home.Fill, { Size = UDim2.fromScale(ratio, 1) }, 0.3, nil, nil, "w")
    end
    for _, c in ipairs(Home.Chips) do
        local on = c.get() and true or false
        if on ~= c.on then
            c.on = on
            Anim.to(c.frame, { BackgroundColor3 = on and T.Container or T.Surface2 }, 0.18, nil, nil, "c")
            Anim.to(c.stroke, { Color = on and T.Primary or T.Outline }, 0.18, nil, nil, "c")
            Anim.to(c.label, { TextColor3 = on and T.Highlight or T.Muted }, 0.18, nil, nil, "c")
        end
    end
end

local function tick4(win)
    sampleTelemetry(win)
    if not Shell.Built then
        return
    end
    local busy = (Runner.Busy or Fly.Active) and true or false
    Shell.setBadge(State.Status or "Idle", busy)
    local dot = Shell.Pill and Shell.Pill.dot
    if dot then
        Tel.flip = not Tel.flip
        Anim.to(dot, { BackgroundTransparency = (busy and Tel.flip) and 0.65 or 0 }, 0.24, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, "p")
    end
    if Shell.Open and Shell.Tab == "Home" then
        updateHome()
        Graph.render()
    end
end

local function tick2()
    if CP.Dirty and os.clock() - CP.LastBuild > 2 then
        rebuildList()
    end
    if S.AutoRescan and not Runner.Busy then
        State.Status = rescanStatus() or State.Status
    end
    if Shell.Open and Shell.Tab == "Points" then
        if Pts.listDirty then
            Pts.rebuild()
        end
        if Pts.stateDirty then
            Pts.refresh()
        end
    end
    if S.Stats and Hud.Label then
        Hud.Label.Text = "FPS " .. Stat.fps .. " | " .. Stat.ping .. "ms"
    end
end

-- ONE Heartbeat connection for everything that runs every frame
do
    local t4, t2 = 0, 0
    addConn(RunService.Heartbeat:Connect(function(dt)
        if State.Unloaded then
            return
        end
        if Fly.Active then
            pcall(Fly.step, dt)
        end
        if Util.anyActive() then
            pcall(Util.step, dt)
        end
        Stat.acc, Stat.frames = Stat.acc + dt, Stat.frames + 1
        t4 = t4 + dt
        if t4 >= 0.25 then
            local w = t4
            t4 = 0
            pcall(tick4, w)
            t2 = t2 + w
            if t2 >= 0.5 then
                t2 = 0
                pcall(tick2)
            end
        end
    end))
end

-- ---- unload ---------------------------------------------------------------------------------
local Loader = {}

local function unload()
    if State.Unloaded then
        return
    end
    State.Unloaded = true
    Runner.Token = Runner.Token + 1
    pcall(Fly.enable, false)
    pcall(Util.restoreAll)
    Noclip.R = {}
    pcall(Noclip.refresh)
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
    pcall(Anim.cancelAll)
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
    for _, g in ipairs({ Shell.Gui or false, Hud.Gui or false, Loader.Gui or false }) do
        if g then
            pcall(function()
                g:Destroy()
            end)
        end
    end
    env.TEAM_AKI_OBBY_UNLOAD = nil
end
env.TEAM_AKI_OBBY_UNLOAD = unload

-- two taps within 2.5s (the header X and the Setup button share this)
requestUnload = function()
    if State.Unloaded then
        return
    end
    if os.clock() - (Shell.UnloadArmed or 0) < 2.5 then
        unload()
        return
    end
    Shell.UnloadArmed = os.clock()
    State.Status = "Tap again to unload"
end

-- ---- loader: progress is driven by the real startup steps ------------------------------------
function Loader.show()
    local gui = new("ScreenGui", {
        Name = "TEAM_AKI_OBBY_Loader", IgnoreGuiInset = true, ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 1050,
    }, nil)
    mountGui(gui)
    Loader.Gui = gui
    local holder = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(340, 168), BackgroundTransparency = 1,
    }, gui)
    local vp = gui.AbsoluteSize
    Shell.LoaderFit = new("UIScale", { Scale = math.clamp(math.min((math.max(vp.X, 400) - 24) / 340, 1.15), 0.6, 1.15) }, holder)
    local aura = new("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(1, 26, 1, 26),
        BackgroundColor3 = T.Primary, BackgroundTransparency = 1, BorderSizePixel = 0,
    }, holder)
    corner(aura, R.XL + 10)
    local card = new("CanvasGroup", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 0, 0.5, 14), Size = UDim2.fromScale(1, 1),
        BackgroundColor3 = T.Surface1, BorderSizePixel = 0, GroupTransparency = 1,
    }, holder)
    corner(card, R.XL)
    local border = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 4 }, holder)
    corner(border, R.XL)
    local bst = stroke(border, T.Outline, 1.5, 1)

    local ring = new("Frame", {
        Position = UDim2.fromOffset(22, 22), Size = UDim2.fromOffset(40, 40), BackgroundTransparency = 1, BorderSizePixel = 0,
    }, card)
    corner(ring, R.FULL)
    local rs = stroke(ring, T.Primary, 4, 0)
    local grad = new("UIGradient", {
        Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.2, 1), NumberSequenceKeypoint.new(0.8, 0), NumberSequenceKeypoint.new(1, 0),
        }),
    }, rs)
    Loader.Conn = RunService.Heartbeat:Connect(function()
        grad.Rotation = (os.clock() * 360) % 360
    end)
    addConn(Loader.Conn)

    local t1 = text(card, "TEAM AKI", 18, T.Text, F.Bold)
    t1.Position, t1.Size = UDim2.fromOffset(76, 20), UDim2.new(1, -98, 0, 24)
    local t2 = text(card, "Auto Obby  -  initializing", 12, T.Highlight, F.Reg)
    t2.Position, t2.Size = UDim2.fromOffset(76, 44), UDim2.new(1, -98, 0, 18)
    Loader.Status = text(card, "Starting...", 12, T.Muted, F.Reg)
    Loader.Status.Position, Loader.Status.Size = UDim2.fromOffset(22, 90), UDim2.new(1, -90, 0, 18)
    Loader.Pct = text(card, "0%", 12, T.Text, F.Mono, XR)
    Loader.Pct.AnchorPoint, Loader.Pct.Position, Loader.Pct.Size = Vector2.new(1, 0), UDim2.new(1, -22, 0, 90), UDim2.fromOffset(56, 18)
    local track = new("Frame", {
        Position = UDim2.fromOffset(22, 122), Size = UDim2.new(1, -44, 0, 8), BackgroundColor3 = T.TrackOff, BorderSizePixel = 0,
    }, card)
    corner(track, R.FULL)
    Loader.Fill = new("Frame", { Size = UDim2.fromScale(0.02, 1), BackgroundColor3 = T.Primary, BorderSizePixel = 0 }, track)
    corner(Loader.Fill, R.FULL)
    Loader.Card, Loader.BorderStroke, Loader.Frac = card, bst, 0.02

    Anim.to(card, { GroupTransparency = 0, Position = UDim2.fromScale(0.5, 0.5) }, 0.35, nil, nil, "g")
    Anim.to(bst, { Transparency = 0 }, 0.35, nil, nil, "g")
    Anim.to(aura, { BackgroundTransparency = 0.93 }, 0.4, nil, nil, "g")
end

function Loader.set(frac, label)
    if not Loader.Fill or not Loader.Fill.Parent then
        return
    end
    Loader.Frac = math.max(Loader.Frac, math.clamp(frac, 0, 1))
    Anim.to(Loader.Fill, { Size = UDim2.fromScale(Loader.Frac, 1) }, 0.25, nil, nil, "w")
    if Loader.Pct then
        Loader.Pct.Text = string.format("%d%%", math.floor(Loader.Frac * 100 + 0.5))
    end
    if label then
        Loader.Status.Text = label
    end
end

function Loader.finish()
    local gui, card = Loader.Gui, Loader.Card
    if not gui then
        return
    end
    Anim.to(card, { GroupTransparency = 1, Position = UDim2.new(0.5, 0, 0.5, -10) }, 0.28, Enum.EasingStyle.Quad, Enum.EasingDirection.In, "g")
    Anim.to(Loader.BorderStroke, { Transparency = 1 }, 0.25, nil, nil, "g")
    task.delay(0.32, function()
        if Loader.Conn then
            pcall(function()
                Loader.Conn:Disconnect()
            end)
        end
        pcall(function()
            gui:Destroy()
        end)
        if Loader.Gui == gui then
            Loader.Gui = nil
        end
    end)
end

-- ---- startup ---------------------------------------------------------------------------------------
local function startup()
    -- sanitise persisted / default values
    if S.SpeedMethod ~= "Hybrid" and S.SpeedMethod ~= "WalkSpeed" and S.SpeedMethod ~= "CFrame" then
        S.SpeedMethod = "Hybrid"
    end
    if not Graph.Metrics[S.GraphMetric] then
        S.GraphMetric = "FPS"
    end
    S.WalkSpeed = math.clamp(S.WalkSpeed, 16, 150)
    S.JumpHeight = math.clamp(S.JumpHeight, 7, 120)
    Graph.Hi = Graph.Metrics[S.GraphMetric].minHi

    do
        local c = LocalPlayer.Character
        local hrp = c and c:FindFirstChild("HumanoidRootPart")
        if hrp then
            CP.StartPos = hrp.Position
        end
    end
    task.spawn(function() -- the real checkpoint scan; the loader reads CP.Progress from it
        pcall(fullScan)
        CP.Progress, CP.ScanDone = 1, true
    end)

    Loader.show()
    Loader.set(0.05, "Waiting for character...")
    local t0 = os.clock()
    while not Char.Root and os.clock() - t0 < 8 and not State.Unloaded do
        task.wait(0.1)
    end
    if State.Unloaded then
        return
    end

    Loader.set(0.12, "Building interface...")
    Shell.build()
    task.wait()
    for i, name in ipairs(TAB_NAMES) do
        if State.Unloaded then
            return
        end
        Loader.set(0.12 + 0.46 * (i - 1) / #TAB_NAMES, "Building " .. name .. " tab...")
        Kit.Scroll = Shell.Pages[name]
        local ok, err = pcall(Pages[name], Shell.Pages[name])
        if not ok then
            warn("[TEAM AKI] " .. name .. " tab failed: " .. tostring(err))
        end
        task.wait()
    end
    Kit.Scroll = nil
    pcall(Hud.build)
    pcall(FlyPad.build)
    Kit.tap(Shell.CloseBtn, requestUnload)
    Loader.set(0.6, "Scanning checkpoints...")

    local t1 = os.clock()
    while not CP.ScanDone and os.clock() - t1 < 6 and not State.Unloaded do
        local p = CP.Progress or 0
        Loader.set(0.6 + 0.32 * p, "Scanning checkpoints... " .. math.floor(p * 100) .. "%")
        task.wait(0.1)
    end
    if State.Unloaded then
        return
    end
    if not CP.ScanDone then
        Loader.set(0.92, "Scan continues in the background...")
    end

    Loader.set(0.95, "Applying settings...")
    if S.PerfPlayers then
        Perf.hidePlayers(true)
    end
    UI.refreshHud()
    Shell.selectTab("Home", true)
    UI.syncAll()
    pcall(rebuildList)
    task.wait(0.15)
    Loader.set(1, "Ready")
    task.wait(0.3)
    Loader.finish()
    Shell.Pill.frame.Visible = true
    Shell.setOpen(true)
end

task.spawn(function()
    local ok, err = pcall(startup)
    if not ok then
        warn("[TEAM AKI] startup failed: " .. tostring(err))
        if Loader.Gui then
            Loader.finish()
        end
    end
end)


