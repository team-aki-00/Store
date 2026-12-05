--[[
    ============================================================================
      TEAM AKI - AIM & ESP
      Executors : Delta, Arceus X, Fluxus, Krnl & Universal Luau Executors
      Features  : Material 3 panel (matte black + Aura Red): navigation rail with Aim / Trigger / ESP /
                  Move / Colors / FPS Boost / Telemetry / Config, live FPS graph, floating quick buttons,
                  Per-Game Auto-Save Config, Touch-Safe 3-Mode TriggerBot, Adaptive ESP rate,
                  unified FPS Boost engine (Max FPS Mode, Light Players, FPS cap unlock) with before/after telemetry
    ============================================================================
]]

if not game:IsLoaded() then
    pcall(function()
        game.Loaded:Wait()
    end)
end

-- ============================================================================
-- [SECTION 1] CLEANUP OF PREVIOUS INSTANCE & EXECUTOR SHIMS
-- ============================================================================
local globalEnv = (type(getgenv) == "function" and getgenv()) or _G
local unpackFn = table.unpack or unpack

if type(globalEnv.TEAM_AKI_UNLOAD) == "function" then
    pcall(globalEnv.TEAM_AKI_UNLOAD)
end
-- Belt and braces: if the previous instance's unload failed midway, drop every connection / render step it left behind
if type(globalEnv.TEAM_AKI_CONNS) == "table" then
    for _, leftover in ipairs(globalEnv.TEAM_AKI_CONNS) do
        pcall(function()
            leftover:Disconnect()
        end)
    end
end
globalEnv.TEAM_AKI_CONNS = {}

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

local function tryGetService(name)
    local ok, svc = pcall(getService, name)
    if ok then
        return svc
    end
    return nil
end

local Players = getService("Players")
local RunService = getService("RunService")
local UserInputService = getService("UserInputService")
local TweenService = getService("TweenService")
local Workspace = getService("Workspace")
local CoreGui = tryGetService("CoreGui")
local Teams = tryGetService("Teams")
local Lighting = tryGetService("Lighting")
local StatsService = tryGetService("Stats")
local HttpService = tryGetService("HttpService")
local ContextActionService = tryGetService("ContextActionService")
local VirtualInputManager = tryGetService("VirtualInputManager")

local LocalPlayer = Players.LocalPlayer
while not LocalPlayer do
    Players.PlayerAdded:Wait()
    LocalPlayer = Players.LocalPlayer
end

local function shallowClone(tbl)
    local copy = {}
    for k, v in pairs(tbl) do
        if type(v) == "table" then
            local inner = {}
            for ik, iv in pairs(v) do
                inner[ik] = iv
            end
            copy[k] = inner
        else
            copy[k] = v
        end
    end
    return copy
end

local function clearTable(tbl)
    for k in pairs(tbl) do
        tbl[k] = nil
    end
end

local function isFiniteNumber(n)
    return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
end

local function isFiniteVector3(v)
    return typeof(v) == "Vector3"
        and isFiniteNumber(v.X)
        and isFiniteNumber(v.Y)
        and isFiniteNumber(v.Z)
end

local function getSafeGuiParent()
    if type(gethui) == "function" then
        local ok, hui = pcall(gethui)
        if ok and typeof(hui) == "Instance" then
            return hui
        end
    end
    if CoreGui then
        local okCore = pcall(function()
            return CoreGui.Name
        end)
        if okCore then
            return CoreGui
        end
    end
    return LocalPlayer:FindFirstChildOfClass("PlayerGui") or LocalPlayer:WaitForChild("PlayerGui", 5) or CoreGui
end

local function mountGuiSafely(gui)
    local candidates = {}
    if type(gethui) == "function" then
        local ok, hui = pcall(gethui)
        if ok and typeof(hui) == "Instance" then
            table.insert(candidates, hui)
        end
    end
    if CoreGui then
        table.insert(candidates, CoreGui)
    end
    local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui") or LocalPlayer:WaitForChild("PlayerGui", 5)
    if pg then
        table.insert(candidates, pg)
    end
    for _, parent in ipairs(candidates) do
        local ok = pcall(function()
            gui.Parent = parent
        end)
        if ok and gui.Parent ~= nil then
            return true
        end
    end
    return false
end

local STEALTH_UID = nil
do
    local okGuid, guid = pcall(function()
        return HttpService and string.sub(string.gsub(HttpService:GenerateGUID(false), "-", ""), 1, 10) or nil
    end)
    if okGuid and type(guid) == "string" and #guid >= 6 then
        STEALTH_UID = guid
    else
        STEALTH_UID = string.format("%06x%04x", math.random(0, 16777215), math.floor((os.clock() * 1000) % 65535))
    end
end

local function cleanupOrphanGuis()
    local targets = {}
    if type(gethui) == "function" then
        local ok, hui = pcall(gethui)
        if ok and typeof(hui) == "Instance" then
            table.insert(targets, hui)
        end
    end
    if CoreGui then
        table.insert(targets, CoreGui)
    end
    local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if pg then
        table.insert(targets, pg)
    end
    if Workspace then
        table.insert(targets, Workspace)
    end
    local orphanNames = {
        TEAM_AKI_Overlay = true,
        TEAM_AKI_Hub = true,
        TEAM_AKI_Highlights = true,
        TEAM_AKI_Loader = true,
    }
    for _, parent in ipairs(targets) do
        pcall(function()
            for _, child in ipairs(parent:GetChildren()) do
                if orphanNames[child.Name] or child:GetAttribute("_rLayerTag") == true then
                    child:Destroy()
                end
            end
        end)
    end
end

cleanupOrphanGuis()

local function protectGui(gui)
    pcall(function()
        gui:SetAttribute("_rLayerTag", true)
    end)
    if type(syn) == "table" and type(syn.protect_gui) == "function" then
        pcall(syn.protect_gui, gui)
    elseif type(protect_gui) == "function" then
        pcall(protect_gui, gui)
    end
end

-- ============================================================================
-- [SECTION 2] SINGLE SOURCE OF TRUTH (CONFIG, PERSISTENCE, INPUT GUARD & STATE)
-- ============================================================================
local Config = {
    Aimbot = {
        Enabled = false,
        ActivationMode = "GUI Toggle",  -- "GUI Toggle" | "Hold"
        TargetPart = "Head",            -- "Head" | "Chest" | "HumanoidRootPart" | "Closest"
        Smoothness = 6,                 -- 1 (instant) .. 20 (smooth)
        Prediction = 0.08,              -- 0.00 .. 0.30 seconds lead time
        AutoPredict = true,             -- Automatically scales prediction with ping, distance & target velocity
        ProjectileSpeed = 0,            -- 0 = pure lead time; >0 adds Distance / Speed
        PingCompensation = false,
        FOVRadius = 135,                -- pixels
        FOVThickness = 1.5,             -- 0.1 .. 10.0 pixels
        ShowFOV = true,
        TeamCheck = true,
        VisibleCheck = true,
        StickyTarget = true,
        IgnoreBots = false,
        MaxDistance = 2000,
    },
    TriggerBot = {
        Enabled = false,
        Mode = "VirtualInputManager",   -- "VirtualInputManager" | "firesignal" | "Tool:Activate()"
        PointerLocked = true,           -- Lock/Unlock Floating VIM Pointer position
        PointerScaleX = 0.84,           -- Normalized viewport X (0.04 .. 0.96)
        PointerScaleY = 0.68,           -- Normalized viewport Y (0.06 .. 0.94)
        SavedFireSignalKey = "",        -- Confirmed firesignal candidate key for current PlaceId
        BrokenFireSignals = {},         -- Map<string, boolean> blacklisted per PlaceId
        SavedToolCallKey = "",          -- Confirmed Tool:Activate() candidate key for current PlaceId
        BrokenToolCalls = {},           -- Map<string, boolean> blacklisted per PlaceId
        SyncWithAimbot = true,          -- Syncs lead prediction, Auto Predict, ProjectileSpeed & lock target with Aimbot
        TargetFilter = "Any Part",      -- "Any Part" | "Head & Chest" | "Head Only"
        HoldToFire = false,             -- true = hold trigger while locked; false = timed tap shots
        ReactionDelay = 0.03,           -- 0.00 .. 0.30 seconds
        ShotCooldown = 0.09,            -- 0.02 .. 0.60 seconds
        CrosshairTolerance = 6,         -- 0 .. 28 px proximity sweep
        TeamCheck = true,
        VisibleCheck = true,
        IgnoreBots = false,
        MaxDistance = 1200,
        ShowIndicator = true,
    },
    ESP = {
        Enabled = true,
        RenderEngine = "ScreenGui",     -- "ScreenGui" (100% reliable mobile) | "Drawing"
        BoxESP = true,
        BoxStyle = "Corner",            -- "Corner" | "Full"
        BoxThickness = 1.5,             -- 0.1 .. 10.0 pixels
        HealthBar = true,
        ShowHealthPercent = true,
        TracerESP = true,
        TracerOrigin = "Bottom",        -- "Bottom" | "Center" | "Top"
        LineThickness = 1.5,            -- 0.1 .. 10.0 pixels
        Alert360 = true,
        Alert360VisibleOnly = false,
        Alert360Thickness = 1.5,        -- 0.1 .. 10.0 pixels (dedicated 360 Alert thickness)
        AlertRingRadius = 155,
        HighlightESP = true,
        HighlightVisibleOnly = false,
        TeamCheck = true,
        VisibleCheck = false,
        IgnoreBots = false,
        SyncIgnoreBots = false,
        ColorByVisibility = true,
        ShowName = true,
        ShowDistance = true,            -- Renders distance right beneath enemy feet
        IgnoreGlassWater = true,
        MaxDistance = 2200,
        HighlightFillTransparency = 0.62,
        HighlightOutlineTransparency = 0.10,
    },
    Resolver = {
        TeamCheckMode = "Auto",         -- "Auto" (FFA-aware) | "Team Property" | "TeamColor" | "Off"
        CustomContainerScan = true,
    },
    Utilities = {
        SpeedEnabled = false,
        WalkSpeed = 24,
        SpeedMethod = "Hybrid",         -- "Hybrid" | "WalkSpeed" | "CFrame"
        JumpEnabled = false,
        JumpHeight = 16,                -- 7 .. 120 studs (synced with Infinite Jump & Bunny Hop)
        InfiniteJump = false,
        BunnyHop = false,               -- Auto-hops on landing & builds air momentum synced with Speed & Jump
        Noclip = false,
        Fullbright = false,
        GodMode = false,                -- Layered client-side immunity (health lock, touch/void shield, anti-ragdoll)
        TPBlind = false,                -- Sticks to the back of the closest enemy, re-targets when it dies
        TPBlindIgnoreBots = false,      -- true = only real players are targeted
        TPBlindDistance = 3,            -- 1 .. 25 studs kept between the enemy's back and you
        TPBlindLookCam = true,          -- camera also looks at the enemy's back while stuck to them
        GodTouchShield = true,          -- God Mode: ignore touch damage (kill bricks / lava)
    },
    Performance = {
        PotatoGraphics = false,         -- MAX FPS MODE master switch (lowers quality, shadows, effects; key kept for old profiles)
        FpsSimplifyMaterials = true,    -- Max FPS: smooth plastic (glass / see-through parts are never touched)
        FpsHideTextures = true,         -- Max FPS: hide decals, textures, surface maps
        FpsLightPlayers = false,        -- hide accessories / clothing / decals on OTHER players (body parts untouched)
        FpsUnlockCap = false,           -- executor setfpscap(999), previous cap restored when turned off
        TelemetryRecord = true,         -- sample FPS / frame time / ping / module cost for the live graph
        TelemetrySeries = "fps",        -- series shown by the live graph
        ShowStats = false,              -- Live FPS / ping / target-count overlay
        StatsShowFPS = true,            -- HUD item toggles
        StatsShowPing = true,
        StatsShowTargets = true,
        StatsShowESP = true,            -- measured ESP Hz + ms cost
        StatsShowCost = false,          -- per-module ms cost (Aim / ESP / Trigger)
        StatsShowPeak = false,          -- worst frame spike of the last ~8s + which module caused it
        StatsShowErrors = true,
        StatsShowLastError = false,
        StatsLocked = true,             -- false = drag the HUD to move it
        StatsScale = 1.0,               -- 0.6 .. 2.5
        StatsPosX = 0.5,                -- normalized anchor (centre-top by default)
        StatsPosY = 0.01,
        StatsUpdateRate = 2,            -- HUD refresh, Hz (1 .. 10)
        EspUpdateRate = 0,              -- ESP refresh, Hz. 0 = Auto (adaptive), 120 = every frame
    },
    Colors = {
        Visible = Color3.fromRGB(56, 232, 198),     -- Mint-Cyan (Unobstructed)
        Hidden = Color3.fromRGB(244, 63, 94),       -- Crimson (Behind Cover)
        Box = Color3.fromRGB(88, 156, 255),         -- Electric Cyan-Indigo
        Tracer = Color3.fromRGB(125, 211, 252),     -- Ice-Blue Tracer
        Alert360 = Color3.fromRGB(251, 146, 60),    -- Amber Fallback Alert
        FOV = Color3.fromRGB(255, 46, 76),          -- Aura Red FOV Ring
    },
    UI = {
        Visible = true,
        ActiveTab = "Aimbot",
        SelectedColorKey = "Visible",
        ShowMobileAimButton = true,
        MobileAimLocked = false,
        ShowMobileTriggerButton = true,
        MobileTriggerLocked = false,
        ShowMobileEspButton = false,
        AutoSaveConfig = true,
        Collapsed = {},                 -- Map<"Page/Section", boolean> remembered per profile
    },
}

local DefaultConfig = {
    Aimbot = shallowClone(Config.Aimbot),
    TriggerBot = shallowClone(Config.TriggerBot),
    ESP = shallowClone(Config.ESP),
    Resolver = shallowClone(Config.Resolver),
    Utilities = shallowClone(Config.Utilities),
    Performance = shallowClone(Config.Performance),
    Colors = shallowClone(Config.Colors),
    UI = shallowClone(Config.UI),
}

local Registry = {}

local State = {
    Unloaded = false,
    MainGui = nil,
    MainCard = nil,
    OverlayGui = nil,
    Connections = {},
    LocalConns = {},
    LocalCharacter = nil,
    LocalHumanoid = nil,
    LocalRootPart = nil,
    LocalAlive = false,
    LastLocalPos = nil,
    Camera = Workspace.CurrentCamera,
    CurrentAimTarget = nil,
    CurrentAimPart = nil,
    CurrentAimPredictedPos = nil,
    CurrentAimFrame = 0,
    IsHoldingAim = false,
    TriggerTarget = nil,
    TriggerAcquireTime = 0,
    LastTriggerFire = 0,
    TriggerHolding = false,
    TriggerVimTouchDown = false,
    TriggerVimTouchPos = Vector2.zero,
    TriggerToolRef = nil,
    ColorListeners = {},
    SavedGraphics = nil,
    PotatoDescConn = nil,
    SavedFullbright = nil,
    FullbrightConn = nil,
    ApplyingFullbright = false,
    SavedNoclipParts = {},
    NoclipParts = {},
    OriginalWalkSpeed = nil,
    WalkSpeedClamped = false,
    WalkSpeedClampStrikes = 0,
    LastSpeedWrite = 0,
    LastWrittenWalkSpeed = nil,
    OriginalJump = nil,
    LastJumpTime = 0,
    LastAutoHopTime = 0,
    LastJumpBoostTime = 0,
    LastGroundedTime = 0,
    BHopMomentum = 0,
    GodHum = nil,
    GodTouchParts = {},
    GodLastSafe = nil,
    GodSafeTick = 0,
    BlindKey = nil,
    BlindNextAcquire = 0,
    BlindNextVerify = 0,
    BlindLastLook = nil,
    BlindRotateHum = nil,
    BlindSaved = {},
    BlindBound = false,
    GodActive = false,
    GodVoidTick = 0,
    ApplyingJumpImpulse = false,
    JumpButtonHeld = false,
    JumpTouchInput = nil,
    OnHumanoidJumpChanged = nil,
    OnLocalCharacterBound = nil,
    OnSystemsReloaded = nil,
    HookedJumpButton = nil,
    FrameIndex = 0,
    LastRenderTick = 0,
    ReloadCount = 0,
    ReloadToken = 0,
    LastSafetySync = 0,
    LastWorkspaceDeepScan = 0,
    LastBotScan = 0,
    LastDeepBotScan = 0,
    ExternalHighlightCount = 0,
    LastExternalHighlightScan = 0,
    LastTeamScan = -1,
    DetectedTeamScheme = "FFA",
    TeamSignals = nil,
    TeamIgnoreNeutral = false,
    ColorIgnoreNeutral = false,
    TeamZeroIsNeutral = false,
    SingleTeamNonCombatActive = true,
    ExternalPlayerTeams = {},
    ExternalCharTeams = {},
    CollectionTeamTags = {},
    VisualTeamTags = {},
    VisualAllyFlags = {},
    LastReloadReason = "Startup",
    ActiveDragCount = 0,
    DragSinkBound = false,
    ConfigSaveToken = 0,
    ConfigStatusText = "Defaults",
}

local function addConnection(conn)
    table.insert(State.Connections, conn)
    if type(globalEnv.TEAM_AKI_CONNS) == "table" then
        table.insert(globalEnv.TEAM_AKI_CONNS, conn)
    end
    return conn
end

local function notifyColorUpdated()
    for _, callback in ipairs(State.ColorListeners) do
        pcall(callback)
    end
end

-- Direct-touch drag ownership guard (uses native GuiObject.Active = true instead of global Touch camera sinking)
local InputGuard = {}
InputGuard.ACTION_NAME = "TEAM_AKI_DragCameraSink"
InputGuard.ActiveOwner = nil
InputGuard.ActiveInput = nil

function InputGuard.isActiveState(userInputState)
    return userInputState == Enum.UserInputState.Begin or userInputState == Enum.UserInputState.Change
end

function InputGuard.isPointInGui(gui, pos, pad)
    if not gui or not pos or not gui.Visible or not gui.Parent then
        return false
    end
    local absPos = gui.AbsolutePosition
    local absSize = gui.AbsoluteSize
    if absSize.X <= 0 or absSize.Y <= 0 then
        return false
    end
    local margin = pad or 0
    return pos.X >= (absPos.X - margin)
        and pos.X <= (absPos.X + absSize.X + margin)
        and pos.Y >= (absPos.Y - margin)
        and pos.Y <= (absPos.Y + absSize.Y + margin)
end

function InputGuard.beginDrag(owner, input)
    if not owner or not input then
        return false
    end
    if input.UserInputState ~= Enum.UserInputState.Begin then
        return false
    end
    if InputGuard.ActiveOwner and InputGuard.ActiveOwner ~= owner then
        local existing = InputGuard.ActiveInput
        local okVis, ownerVisible = pcall(function()
            return InputGuard.ActiveOwner.Visible and InputGuard.ActiveOwner.Parent ~= nil
        end)
        local alive = existing and InputGuard.isActiveState(existing.UserInputState) and (okVis and ownerVisible)
        if alive then
            return false
        end
        InputGuard.ActiveOwner = nil
        InputGuard.ActiveInput = nil
    end
    InputGuard.ActiveOwner = owner
    InputGuard.ActiveInput = input
    State.ActiveDragCount = 1
    return true
end

function InputGuard.isOwner(owner, input)
    if InputGuard.ActiveOwner ~= owner or not InputGuard.ActiveInput then
        return false
    end
    if not InputGuard.isActiveState(InputGuard.ActiveInput.UserInputState) then
        InputGuard.ActiveOwner = nil
        InputGuard.ActiveInput = nil
        State.ActiveDragCount = 0
        return false
    end
    if input == InputGuard.ActiveInput then
        return InputGuard.isActiveState(input.UserInputState)
    end
    if InputGuard.ActiveInput.UserInputType == Enum.UserInputType.MouseButton1
        and input and input.UserInputType == Enum.UserInputType.MouseMovement then
        return true
    end
    return false
end

function InputGuard.endDrag(owner)
    if owner == nil or InputGuard.ActiveOwner == owner then
        InputGuard.ActiveOwner = nil
        InputGuard.ActiveInput = nil
        State.ActiveDragCount = 0
    end
end

function InputGuard.forceReleaseAll()
    InputGuard.ActiveOwner = nil
    InputGuard.ActiveInput = nil
    State.ActiveDragCount = 0
    if State.DragSinkBound and ContextActionService then
        pcall(function()
            ContextActionService:UnbindAction(InputGuard.ACTION_NAME)
        end)
    end
    State.DragSinkBound = false
end

-- Deterministic per-game (GameId, falling back to PlaceId if GameId == 0) config persistence with zero duplicates
local ConfigStore = {}
ConfigStore.FOLDER = "TEAM_AKI_Configs"
ConfigStore.StatusListeners = {}

function ConfigStore.hasFileApi()
    return type(writefile) == "function"
        and type(readfile) == "function"
        and type(isfile) == "function"
        and HttpService ~= nil
end

function ConfigStore.getGameKey()
    local gid = tonumber(game and game.GameId) or 0
    if gid > 0 then
        return "game_" .. tostring(math.floor(gid))
    end
    local pid = tonumber(game and game.PlaceId) or 0
    return "place_" .. tostring(math.floor(pid))
end

function ConfigStore.getDisplayId()
    local gid = tonumber(game and game.GameId) or 0
    if gid > 0 then
        return string.format("Game %d", math.floor(gid))
    end
    local pid = tonumber(game and game.PlaceId) or 0
    return string.format("Place %d", math.floor(pid))
end

function ConfigStore.getLegacyPlacePath()
    local pid = tonumber(game and game.PlaceId) or 0
    return string.format("%s/place_%d.json", ConfigStore.FOLDER, math.floor(pid))
end

function ConfigStore.getFilePath()
    return string.format("%s/%s.json", ConfigStore.FOLDER, ConfigStore.getGameKey())
end

function ConfigStore.cleanupLegacyDuplicate()
    local gid = tonumber(game and game.GameId) or 0
    if gid <= 0 or type(delfile) ~= "function" then
        return
    end
    local currentPath = ConfigStore.getFilePath()
    local legacyPath = ConfigStore.getLegacyPlacePath()
    if legacyPath ~= currentPath then
        pcall(function()
            if isfile(legacyPath) then
                delfile(legacyPath)
            end
        end)
    end
end

function ConfigStore.notifyStatus()
    for _, cb in ipairs(ConfigStore.StatusListeners) do
        pcall(cb, State.ConfigStatusText)
    end
end

function ConfigStore.serializeValue(val)
    if typeof(val) == "Color3" then
        return {
            __type = "Color3",
            r = math.round(val.R * 255),
            g = math.round(val.G * 255),
            b = math.round(val.B * 255),
        }
    elseif type(val) == "table" then
        local out = {}
        for k, v in pairs(val) do
            if type(k) == "string" then
                out[k] = ConfigStore.serializeValue(v)
            end
        end
        return out
    elseif type(val) == "number" or type(val) == "boolean" or type(val) == "string" then
        return val
    end
    return nil
end

function ConfigStore.applyTable(dst, src)
    if type(dst) ~= "table" or type(src) ~= "table" then
        return
    end
    for k, dv in pairs(dst) do
        local sv = src[k]
        if sv ~= nil then
            if typeof(dv) == "Color3" and type(sv) == "table" and sv.__type == "Color3" then
                local r = math.clamp(tonumber(sv.r) or 255, 0, 255)
                local g = math.clamp(tonumber(sv.g) or 255, 0, 255)
                local b = math.clamp(tonumber(sv.b) or 255, 0, 255)
                dst[k] = Color3.fromRGB(r, g, b)
            elseif type(dv) == "table" and type(sv) == "table" then
                -- For open-ended maps like BrokenFireSignals / BrokenToolCalls, copy keys directly
                if next(dv) == nil then
                    for mk, mv in pairs(sv) do
                        if type(mk) == "string" and type(mv) == "boolean" then
                            dv[mk] = mv
                        end
                    end
                else
                    ConfigStore.applyTable(dv, sv)
                end
            elseif type(dv) == type(sv) then
                dst[k] = sv
            end
        end
    end
end

function ConfigStore.sanitizeConfig()
    Config.Aimbot.FOVThickness = math.clamp(math.round((Config.Aimbot.FOVThickness or 1.5) * 10) / 10, 0.1, 10.0)
    Config.ESP.BoxThickness = math.clamp(math.round((Config.ESP.BoxThickness or 1.5) * 10) / 10, 0.1, 10.0)
    Config.ESP.LineThickness = math.clamp(math.round((Config.ESP.LineThickness or 1.5) * 10) / 10, 0.1, 10.0)
    Config.ESP.Alert360Thickness = math.clamp(math.round((Config.ESP.Alert360Thickness or 1.5) * 10) / 10, 0.1, 10.0)
    Config.TriggerBot.PointerScaleX = math.clamp(Config.TriggerBot.PointerScaleX or 0.84, 0.04, 0.96)
    Config.TriggerBot.PointerScaleY = math.clamp(Config.TriggerBot.PointerScaleY or 0.68, 0.06, 0.94)
    do
        local P = Config.Performance
        P.StatsScale = math.clamp(tonumber(P.StatsScale) or 1, 0.6, 2.5)
        P.StatsPosX = math.clamp(tonumber(P.StatsPosX) or 0.5, 0, 1)
        P.StatsPosY = math.clamp(tonumber(P.StatsPosY) or 0.01, 0, 1)
        P.StatsUpdateRate = math.clamp(math.round(tonumber(P.StatsUpdateRate) or 2), 1, 10)
        P.EspUpdateRate = math.clamp(math.round(tonumber(P.EspUpdateRate) or 0), 0, 120)
    end
    Config.Utilities.WalkSpeed = math.clamp(math.round(tonumber(Config.Utilities.WalkSpeed) or 24), 16, 150)
    Config.Utilities.JumpHeight = math.clamp(math.round(tonumber(Config.Utilities.JumpHeight) or 16), 7, 120)
    Config.Utilities.TPBlindDistance = math.clamp(math.round((tonumber(Config.Utilities.TPBlindDistance) or 3) * 2) / 2, 1, 25)
    Config.Utilities.TPBlind = false -- like the combat arms: never auto-sticks to an enemy at join
    if Config.Utilities.SpeedMethod ~= "Hybrid"
        and Config.Utilities.SpeedMethod ~= "WalkSpeed"
        and Config.Utilities.SpeedMethod ~= "CFrame"
    then
        Config.Utilities.SpeedMethod = "Hybrid"
    end
    if Config.Aimbot.TargetPart == "Nearest Visible" then
        Config.Aimbot.TargetPart = "Closest"
    end
    if Config.UI.ActiveTab ~= "Aimbot"
        and Config.UI.ActiveTab ~= "Trigger"
        and Config.UI.ActiveTab ~= "ESP"
        and Config.UI.ActiveTab ~= "Utilities"
        and Config.UI.ActiveTab ~= "Colors"
        and Config.UI.ActiveTab ~= "Performance"
        and Config.UI.ActiveTab ~= "Telemetry"
        and Config.UI.ActiveTab ~= "Settings"
    then
        Config.UI.ActiveTab = "Aimbot"
    end
    if Config.TriggerBot.Mode ~= "VirtualInputManager"
        and Config.TriggerBot.Mode ~= "firesignal"
        and Config.TriggerBot.Mode ~= "Tool:Activate()"
    then
        Config.TriggerBot.Mode = "VirtualInputManager"
    end
    -- Always keep combat arms off at fresh game join for mobile safety unless user toggles ON
    Config.Aimbot.Enabled = false
    Config.UI.MobileAimLocked = false
    Config.TriggerBot.Enabled = false
    Config.UI.MobileTriggerLocked = false
    Config.UI.Visible = true
end

function ConfigStore.saveNow()
    -- Cancel any pending debounced write so explicit saves never collide or duplicate
    State.ConfigSaveToken = (State.ConfigSaveToken or 0) + 1
    ConfigStore.pending = false
    if not ConfigStore.hasFileApi() then
        State.ConfigStatusText = "Memory Only (No File API)"
        ConfigStore.notifyStatus()
        return false
    end
    local path = ConfigStore.getFilePath()
    local ok = pcall(function()
        if type(isfolder) == "function" and type(makefolder) == "function" then
            if not isfolder(ConfigStore.FOLDER) then
                makefolder(ConfigStore.FOLDER)
            end
        end
        local payload = ConfigStore.serializeValue({
            Aimbot = Config.Aimbot,
            TriggerBot = Config.TriggerBot,
            ESP = Config.ESP,
            Resolver = Config.Resolver,
            Utilities = Config.Utilities,
            Performance = Config.Performance,
            Colors = Config.Colors,
            UI = Config.UI,
        })
        local encoded = HttpService:JSONEncode(payload)
        writefile(path, encoded)
    end)
    if ok then
        ConfigStore.cleanupLegacyDuplicate()
        State.ConfigStatusText = string.format("Saved (%s)", ConfigStore.getDisplayId())
    else
        State.ConfigStatusText = "Save Skipped"
    end
    ConfigStore.notifyStatus()
    return ok
end

-- Debounced: a single worker waits until edits stop for 0.35 s, so dragging a slider
-- never spawns a task per tick and never writes the file mid-drag (no stutter).
function ConfigStore.scheduleSave()
    if State.Unloaded or not Config.UI.AutoSaveConfig then
        return
    end
    ConfigStore.pending = true
    ConfigStore.lastEdit = os.clock()
    if ConfigStore.workerRunning then
        return
    end
    ConfigStore.workerRunning = true
    task.spawn(function()
        while ConfigStore.pending and not State.Unloaded do
            task.wait(0.35)
            if ConfigStore.pending and (os.clock() - ConfigStore.lastEdit) >= 0.35 then
                ConfigStore.pending = false
                if (not State.Unloaded) and Config.UI.AutoSaveConfig then
                    ConfigStore.saveNow()
                end
            end
        end
        ConfigStore.workerRunning = false
    end)
end

function ConfigStore.loadNow()
    if not ConfigStore.hasFileApi() then
        State.ConfigStatusText = "Defaults (No File API)"
        return false
    end
    local path = ConfigStore.getFilePath()
    local okExists, exists = pcall(isfile, path)
    local migratedFromLegacy = false
    if not okExists or not exists then
        local legacyPath = ConfigStore.getLegacyPlacePath()
        if legacyPath ~= path then
            local okLeg, legExists = pcall(isfile, legacyPath)
            if okLeg and legExists then
                path = legacyPath
                exists = true
                migratedFromLegacy = true
            end
        end
    end
    if not exists then
        State.ConfigStatusText = string.format("New Profile (%s)", ConfigStore.getDisplayId())
        return false
    end
    local okRead, raw = pcall(readfile, path)
    if not okRead or type(raw) ~= "string" or raw == "" then
        State.ConfigStatusText = "Defaults (Empty Save)"
        return false
    end
    local okDec, decoded = pcall(function()
        return HttpService:JSONDecode(raw)
    end)
    if not okDec or type(decoded) ~= "table" then
        State.ConfigStatusText = "Defaults (Invalid JSON)"
        return false
    end
    ConfigStore.applyTable(Config.Aimbot, decoded.Aimbot)
    ConfigStore.applyTable(Config.TriggerBot, decoded.TriggerBot)
    ConfigStore.applyTable(Config.ESP, decoded.ESP)
    ConfigStore.applyTable(Config.Resolver, decoded.Resolver)
    ConfigStore.applyTable(Config.Utilities, decoded.Utilities)
    ConfigStore.applyTable(Config.Performance, decoded.Performance)
    ConfigStore.applyTable(Config.Colors, decoded.Colors)
    ConfigStore.applyTable(Config.UI, decoded.UI)
    ConfigStore.sanitizeConfig()
    if migratedFromLegacy then
        pcall(function()
            writefile(ConfigStore.getFilePath(), HttpService:JSONEncode(ConfigStore.serializeValue({
                Aimbot = Config.Aimbot,
                TriggerBot = Config.TriggerBot,
                ESP = Config.ESP,
                Resolver = Config.Resolver,
                Utilities = Config.Utilities,
                Performance = Config.Performance,
                Colors = Config.Colors,
                UI = Config.UI,
            })))
        end)
        ConfigStore.cleanupLegacyDuplicate()
    end
    State.ConfigStatusText = string.format("Loaded (%s)", ConfigStore.getDisplayId())
    return true
end

ConfigStore.loadNow()

-- ============================================================================
-- [SECTION 3] RELIABLE SCREENGUI-FIRST + OPTIONAL DRAWING OVERLAY ENGINE
-- ============================================================================
local OverlayGui = Instance.new("ScreenGui")
OverlayGui.Name = "CoreOverlay_" .. STEALTH_UID
OverlayGui.IgnoreGuiInset = true
OverlayGui.ResetOnSpawn = false
OverlayGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
OverlayGui.DisplayOrder = 999
protectGui(OverlayGui)
mountGuiSafely(OverlayGui)
State.OverlayGui = OverlayGui

local EspContainer = Instance.new("Folder")
EspContainer.Name = "Layer_" .. STEALTH_UID
EspContainer.Parent = OverlayGui

local function getHighlightParent()
    if Workspace then
        return Workspace
    end
    local okCore = pcall(function()
        return CoreGui.Name
    end)
    if okCore then
        return CoreGui
    end
    local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if pg then
        return pg
    end
    return OverlayGui
end

local HighlightContainer = Instance.new("Folder")
HighlightContainer.Name = "Hl_" .. STEALTH_UID
pcall(function()
    HighlightContainer:SetAttribute("_rLayerTag", true)
end)
do
    local okHighlightParent = pcall(function()
        HighlightContainer.Parent = getHighlightParent()
    end)
    if not okHighlightParent or not HighlightContainer.Parent then
        HighlightContainer.Parent = OverlayGui
    end
end

local DrawingSupported = false
do
    local ok, res = pcall(function()
        if Drawing and type(Drawing.new) == "function" then
            local probe = Drawing.new("Line")
            if probe ~= nil then
                probe.Visible = false
                if type(probe.Remove) == "function" then
                    probe:Remove()
                elseif type(probe.Destroy) == "function" then
                    probe:Destroy()
                end
                return true
            end
        end
        return false
    end)
    DrawingSupported = ok and res == true
end

local function safeNewDrawing(kind)
    local ok, obj = pcall(function()
        local inst = Drawing.new(kind)
        if inst ~= nil then
            inst.Visible = false
            pcall(function()
                inst.Transparency = 1
            end)
        end
        return inst
    end)
    if ok then
        return obj
    end
    return nil
end

local function safeDestroyDrawing(obj)
    if not obj then
        return
    end
    pcall(function()
        obj.Visible = false
        if type(obj.Remove) == "function" then
            obj:Remove()
        elseif type(obj.Destroy) == "function" then
            obj:Destroy()
        end
    end)
end

local function shouldUseDrawing()
    return DrawingSupported and Config.ESP.RenderEngine == "Drawing"
end

-- Optical hairline resolver: prevents <1.0 px lines/strokes from vanishing on mobile DPI or Drawing APIs
local VisualHelper = {}

function VisualHelper.resolveFrameThickness(rawT)
    local t = math.clamp(tonumber(rawT) or 1, 0.1, 10.0)
    local phys = math.max(t, 1)
    local opticalTrans = (t < 1.0) and math.clamp((1 - t) * 0.58, 0, 0.54) or 0
    return phys, opticalTrans
end

function VisualHelper.resolveStrokeThickness(rawT, baseTrans)
    local t = math.clamp(tonumber(rawT) or 1, 0.1, 10.0)
    local phys = math.max(t, 0.85)
    local base = baseTrans or 0
    local opticalTrans = (t < 1.0) and math.clamp(base + (1 - t) * 0.54, base, 0.72) or base
    return phys, opticalTrans
end

function VisualHelper.resolveDrawingThickness(rawT, baseOpacity)
    local t = math.clamp(tonumber(rawT) or 1, 0.1, 10.0)
    local phys = math.max(t, 1)
    local op = baseOpacity or 1
    if t < 1.0 then
        op = math.clamp(op * (0.42 + t * 0.58), 0.35, op)
    end
    return phys, op
end

-- ============================================================================
-- PERFORMANCE HELPERS: shared scratch tables + change-detected property writes
-- (kept on VisualHelper so the main chunk's local-variable budget is untouched)
-- ============================================================================
VisualHelper.tclear = table.clear or function(t)
    for k in pairs(t) do
        t[k] = nil
    end
end
VisualHelper.EMPTY_LIST = {}
VisualHelper.visFilter = {}
VisualHelper.moveFilter = {}
VisualHelper.trigFilter = {}
VisualHelper.seenScratch = {}
VisualHelper.botHints = setmetatable({}, { __mode = "k" })       -- models that own a Humanoid / rig (event-fed)
VisualHelper.botNeg = setmetatable({}, { __mode = "k" })         -- recently rejected models (skip for a few seconds)
VisualHelper.extHighlights = setmetatable({}, { __mode = "k" })  -- foreign Highlight instances (event-fed)
-- profiler gate: modules time themselves while the HUD is on OR telemetry is recording (cost: two os.clock calls)
VisualHelper.profOn = function()
    return Config.Performance.ShowStats == true or Config.Performance.TelemetryRecord ~= false
end
VisualHelper.OWNER_CHILD_NAMES = { "Player", "Owner", "Creator", "PlayerName", "Username", "UserId", "PlayerId", "OwnerId" }
VisualHelper.espOpts = {}
VisualHelper.espState = {}
VisualHelper.espCands = {}
VisualHelper.espCandPool = {}
VisualHelper.espCandCount = 0
VisualHelper.healthColors = {}
VisualHelper.missingScratch = {}
VisualHelper.fovLast = {}

do
    local propCache = setmetatable({}, { __mode = "k" })

    local function cacheOf(obj)
        local c = propCache[obj]
        if c == nil then
            c = {}
            propCache[obj] = c
        end
        return c
    end

    -- Generic "write only if changed" setter (Instances and Drawing objects)
    function VisualHelper.dset(obj, prop, val)
        local c = propCache[obj]
        if c == nil then
            c = {}
            propCache[obj] = c
        end
        if c[prop] ~= val then
            c[prop] = val
            obj[prop] = val
        end
    end

    -- Drawing: Vector2 Position from numbers (Vector2 only allocated when values change)
    function VisualHelper.setPos(obj, x, y)
        local c = cacheOf(obj)
        if c.px ~= x or c.py ~= y then
            c.px = x
            c.py = y
            obj.Position = Vector2.new(x, y)
        end
    end

    -- Drawing: Vector2 Size from numbers
    function VisualHelper.setSize2(obj, w, h)
        local c = cacheOf(obj)
        if c.sw ~= w or c.sh ~= h then
            c.sw = w
            c.sh = h
            obj.Size = Vector2.new(w, h)
        end
    end

    -- Gui: UDim2 offset Position from numbers
    function VisualHelper.setPosUD(obj, x, y)
        local c = cacheOf(obj)
        if c.px ~= x or c.py ~= y then
            c.px = x
            c.py = y
            obj.Position = UDim2.fromOffset(x, y)
        end
    end

    -- Gui: UDim2 offset Size from numbers
    function VisualHelper.setSizeUD(obj, w, h)
        local c = cacheOf(obj)
        if c.sw ~= w or c.sh ~= h then
            c.sw = w
            c.sh = h
            obj.Size = UDim2.fromOffset(w, h)
        end
    end

    -- Drawing Line From/To from numbers
    function VisualHelper.setLineSeg(ln, x1, y1, x2, y2)
        local c = cacheOf(ln)
        if c.fx ~= x1 or c.fy ~= y1 then
            c.fx = x1
            c.fy = y1
            ln.From = Vector2.new(x1, y1)
        end
        if c.tx ~= x2 or c.ty ~= y2 then
            c.tx = x2
            c.ty = y2
            ln.To = Vector2.new(x2, y2)
        end
    end

    -- Drawing Triangle points from numbers
    function VisualHelper.setTri(tri, ax, ay, bx, by, cx, cy)
        local c = cacheOf(tri)
        if c.ax ~= ax or c.ay ~= ay then
            c.ax = ax
            c.ay = ay
            tri.PointA = Vector2.new(ax, ay)
        end
        if c.bx ~= bx or c.by ~= by then
            c.bx = bx
            c.by = by
            tri.PointB = Vector2.new(bx, by)
        end
        if c.cx ~= cx or c.cy ~= cy then
            c.cx = cx
            c.cy = cy
            tri.PointC = Vector2.new(cx, cy)
        end
    end

    function VisualHelper.drawSeg(ln, x1, y1, x2, y2, col, t, op)
        local dset = VisualHelper.dset
        dset(ln, "Visible", true)
        VisualHelper.setLineSeg(ln, x1, y1, x2, y2)
        dset(ln, "Color", col)
        dset(ln, "Thickness", t)
        dset(ln, "Transparency", op)
    end
end

-- ---------------------------------------------------------------------------
-- Event-fed target hints: replaces repeated Workspace:GetDescendants() scans
-- ---------------------------------------------------------------------------
function VisualHelper.classifyHintInstance(desc, fullScan)
    local cn = desc.ClassName
    if cn == "Humanoid" then
        local p = desc.Parent
        if p and (p:IsA("Model") or p:IsA("BasePart")) then
            VisualHelper.botHints[p] = true
            VisualHelper.botNeg[p] = nil
        end
    elseif cn == "AnimationController" then
        local p = desc.Parent
        if p and p:IsA("Model") then
            VisualHelper.botHints[p] = true
            VisualHelper.botNeg[p] = nil
        end
    elseif cn == "Highlight" then
        VisualHelper.extHighlights[desc] = true
    elseif cn == "Model" then
        if desc:GetAttribute("IsBot") == true or desc:GetAttribute("IsNPC") == true or desc:GetAttribute("Enemy") == true then
            VisualHelper.botHints[desc] = true
            VisualHelper.botNeg[desc] = nil
        end
    elseif fullScan then
        -- single-part bots are only expected directly under Workspace / a folder
        local p = desc.Parent
        if p and (p == Workspace or p.ClassName == "Folder") and desc:IsA("BasePart") then
            if desc:GetAttribute("IsBot") == true or desc:GetAttribute("IsNPC") == true or desc:GetAttribute("Enemy") == true then
                VisualHelper.botHints[desc] = true
                VisualHelper.botNeg[desc] = nil
            end
        end
    end
end

-- Time-sliced scan (yields every 300 instances) so it never causes a frame hitch
function VisualHelper.startBotHintScan()
    if VisualHelper.hintScanActive or State.Unloaded then
        return
    end
    VisualHelper.hintScanActive = true
    task.spawn(function()
        pcall(function()
            local list = Workspace:GetDescendants()
            for i = 1, #list do
                if State.Unloaded then
                    break
                end
                local d = list[i]
                if d.Parent then
                    VisualHelper.classifyHintInstance(d, true)
                end
                if i % 300 == 0 then
                    task.wait()
                end
            end
        end)
        VisualHelper.hintScanActive = false
    end)
end

-- One-time, time-sliced scan of CoreGui for foreign Highlights (live updates come from events)
function VisualHelper.startCoreGuiHighlightScan()
    if not CoreGui or VisualHelper.coreScanDone then
        return
    end
    VisualHelper.coreScanDone = true
    task.spawn(function()
        pcall(function()
            local list = CoreGui:GetDescendants()
            for i = 1, #list do
                if State.Unloaded then
                    break
                end
                if list[i].ClassName == "Highlight" then
                    VisualHelper.extHighlights[list[i]] = true
                end
                if i % 300 == 0 then
                    task.wait()
                end
            end
        end)
    end)
end

-- ---------------------------------------------------------------------------
-- Custom health readers (no per-call table/closure allocation, cached per entry)
-- ---------------------------------------------------------------------------
do
    local HP_KEYS = { "CurrentHealth", "CurrHealth", "CurHealth", "CurrentHP", "Health", "HP" }
    local MAX_KEYS = { "MaxHealth", "MaxHP", "Max_Health" }
    local SHIELD_KEYS = { "Shield", "Shields", "Armor", "Overshield" }
    local MAXSHIELD_KEYS = { "MaxShield", "MaxShields", "MaxArmor" }
    local SUB_NAMES = { "Stats", "Values", "Status", "Data", "HealthValues", "leaderstats", "Attributes" }
    local containers = {}

    function VisualHelper.readHealthNumeric(inst, keys)
        if not inst then
            return nil
        end
        for i = 1, #keys do
            local attr = inst:GetAttribute(keys[i])
            if type(attr) == "number" and isFiniteNumber(attr) then
                return attr
            end
        end
        for i = 1, #keys do
            local child = inst:FindFirstChild(keys[i])
            if child and (child:IsA("NumberValue") or child:IsA("IntValue")) then
                local val = child.Value
                if isFiniteNumber(val) then
                    return val
                end
            end
        end
        return nil
    end

    local function computeCustomHealth(entry)
        local tclear = VisualHelper.tclear
        tclear(containers)
        local n = 0
        for s = 1, 3 do
            local c
            if s == 1 then
                c = entry.Character
            elseif s == 2 then
                c = entry.Humanoid
            else
                c = entry.Player
            end
            if c then
                n = n + 1
                containers[n] = c
                for i = 1, #SUB_NAMES do
                    local sub = c:FindFirstChild(SUB_NAMES[i])
                    if sub then
                        n = n + 1
                        containers[n] = sub
                    end
                end
            end
        end
        local read = VisualHelper.readHealthNumeric
        local hp, maxHp, shield, maxShield = nil, nil, nil, nil
        for i = 1, n do
            local c = containers[i]
            if hp == nil then hp = read(c, HP_KEYS) end
            if maxHp == nil then maxHp = read(c, MAX_KEYS) end
            if shield == nil then shield = read(c, SHIELD_KEYS) end
            if maxShield == nil then maxShield = read(c, MAXSHIELD_KEYS) end
        end
        tclear(containers)
        return hp, maxHp, shield, maxShield
    end

    -- Cached ~8 Hz when a custom health system exists, ~1.6 Hz when none was found
    function VisualHelper.readCustomHealth(entry)
        local now = os.clock()
        local c = entry.CHCache
        if c and c.char == entry.Character and now < c.exp then
            return c[1], c[2], c[3], c[4]
        end
        local ok, hp, mx, sh, msh = pcall(computeCustomHealth, entry)
        if not ok then
            hp, mx, sh, msh = nil, nil, nil, nil
        end
        if not c then
            c = {}
            entry.CHCache = c
        end
        c.char = entry.Character
        c[1], c[2], c[3], c[4] = hp, mx, sh, msh
        c.exp = now + ((hp ~= nil or mx ~= nil or sh ~= nil or msh ~= nil) and 0.12 or 0.6)
        return hp, mx, sh, msh
    end
end

function VisualHelper.isRayPartNonBlocking(hitPart, distFromCam, allowViewmodel)
    if not hitPart then
        return true
    end
    if (State.OverlayGui and hitPart:IsDescendantOf(State.OverlayGui))
        or (string.find(hitPart.Name, "TEAM_AKI", 1, true) ~= nil)
    then
        return true
    end
    if hitPart:FindFirstAncestorOfClass("Accessory") ~= nil then
        return true
    end

    local nl = string.lower(hitPart.Name)
    local parentName = hitPart.Parent and string.lower(hitPart.Parent.Name) or ""
    if allowViewmodel and (distFromCam or 999) < 5.0 then
        if hitPart:FindFirstAncestorOfClass("Tool") ~= nil
            or string.find(nl, "viewmodel", 1, true) ~= nil
            or string.find(parentName, "viewmodel", 1, true) ~= nil
            or string.find(parentName, "arms", 1, true) ~= nil
        then
            return true
        end
    end

    local isVfxName = string.find(parentName, "bullet", 1, true) ~= nil
        or string.find(parentName, "effect", 1, true) ~= nil
        or string.find(parentName, "debris", 1, true) ~= nil
        or string.find(parentName, "vfx", 1, true) ~= nil
        or string.find(parentName, "tracer", 1, true) ~= nil
        or string.find(parentName, "projectile", 1, true) ~= nil
        or string.find(parentName, "muzzle", 1, true) ~= nil
        or string.find(nl, "bullet", 1, true) ~= nil
        or string.find(nl, "tracer", 1, true) ~= nil
        or string.find(nl, "muzzle", 1, true) ~= nil
    if isVfxName then
        local s = hitPart.Size
        if (not hitPart.CanCollide) or (s.X <= 16 and s.Y <= 16 and s.Z <= 16) then
            return true
        end
    end

    if Config.ESP.IgnoreGlassWater
        and (hitPart.Material == Enum.Material.Glass or hitPart.Material == Enum.Material.ForceField)
        and hitPart.Transparency >= 0.30
    then
        return true
    end

    if hitPart.Transparency >= 0.95 then
        return true
    end

    -- Never bypass opaque CanCollide=false visual walls/props; only bypass truly transparent non-colliding volumes
    if (not hitPart.CanCollide) and (hitPart.Transparency >= 0.70) then
        return true
    end

    return false
end

-- FOV Circle (ScreenGui + optional Drawing synced cleanly)
local DrawingFOV = nil
if DrawingSupported then
    DrawingFOV = safeNewDrawing("Circle")
    if DrawingFOV then
        pcall(function()
            local fovT, fovOp = VisualHelper.resolveDrawingThickness(Config.Aimbot.FOVThickness, 0.9)
            DrawingFOV.Filled = false
            DrawingFOV.NumSides = 64
            DrawingFOV.Transparency = fovOp
            DrawingFOV.Thickness = fovT
            DrawingFOV.Color = Config.Colors.FOV
        end)
    end
end

local FOVRingFrame = Instance.new("Frame")
FOVRingFrame.Name = "FOVRing"
FOVRingFrame.AnchorPoint = Vector2.new(0.5, 0.5)
FOVRingFrame.Position = UDim2.fromScale(0.5, 0.5)
FOVRingFrame.BackgroundTransparency = 1
FOVRingFrame.Visible = false
FOVRingFrame.Parent = OverlayGui

local FOVStroke = Instance.new("UIStroke")
do
    local st, strans = VisualHelper.resolveStrokeThickness(Config.Aimbot.FOVThickness, 0.15)
    FOVStroke.Thickness = st
    FOVStroke.Transparency = strans
end
FOVStroke.Color = Config.Colors.FOV
FOVStroke.Parent = FOVRingFrame

local TriggerDot = Instance.new("Frame")
TriggerDot.Name = "TriggerCrosshairDot"
TriggerDot.AnchorPoint = Vector2.new(0.5, 0.5)
TriggerDot.Position = UDim2.fromScale(0.5, 0.5)
TriggerDot.Size = UDim2.fromOffset(7, 7)
TriggerDot.BackgroundColor3 = Color3.fromRGB(251, 146, 60)
TriggerDot.BackgroundTransparency = 0.15
TriggerDot.BorderSizePixel = 0
TriggerDot.Visible = false
TriggerDot.ZIndex = 6
TriggerDot.Parent = OverlayGui

do
    local fovCorner = Instance.new("UICorner")
    fovCorner.CornerRadius = UDim.new(1, 0)
    fovCorner.Parent = FOVRingFrame

    local dotCorner = Instance.new("UICorner")
    dotCorner.CornerRadius = UDim.new(1, 0)
    dotCorner.Parent = TriggerDot

    local dotStroke = Instance.new("UIStroke")
    dotStroke.Thickness = 1.2
    dotStroke.Color = Color3.fromRGB(11, 13, 20)
    dotStroke.Transparency = 0.2
    dotStroke.Parent = TriggerDot
end

-- Drawing-API render path: zero allocations in steady state, writes only on change
function VisualHelper.renderDrawingState(d, state)
    local dset = VisualHelper.dset
    local setPos = VisualHelper.setPos
    local setSize2 = VisualHelper.setSize2
    local drawSeg = VisualHelper.drawSeg
    local C = d.Corners

    if state.ShowBox then
        local x, y, w, h = state.BX, state.BY, state.BW, state.BH
        local t, boxOp = VisualHelper.resolveDrawingThickness(state.BoxThickness, 0.96)
        local col = state.BoxColor
        if state.BoxStyle == "Full" then
            local b = d.Box
            dset(b, "Visible", true)
            setPos(b, x, y)
            setSize2(b, w, h)
            dset(b, "Color", col)
            dset(b, "Thickness", t)
            dset(b, "Transparency", boxOp)
            for i = 1, 8 do dset(C[i], "Visible", false) end
        else
            dset(d.Box, "Visible", false)
            local cw = math.max(math.clamp(w * 0.25, 4, 24), t + 2)
            local ch = math.max(math.clamp(h * 0.22, 4, 24), t + 2)
            local x2, y2 = x + w, y + h
            drawSeg(C[1], x, y, x + cw, y, col, t, boxOp)
            drawSeg(C[2], x, y, x, y + ch, col, t, boxOp)
            drawSeg(C[3], x2, y, x2 - cw, y, col, t, boxOp)
            drawSeg(C[4], x2, y, x2, y + ch, col, t, boxOp)
            drawSeg(C[5], x, y2, x + cw, y2, col, t, boxOp)
            drawSeg(C[6], x, y2, x, y2 - ch, col, t, boxOp)
            drawSeg(C[7], x2, y2, x2 - cw, y2, col, t, boxOp)
            drawSeg(C[8], x2, y2, x2, y2 - ch, col, t, boxOp)
        end
    else
        dset(d.Box, "Visible", false)
        for i = 1, 8 do dset(C[i], "Visible", false) end
    end

    if state.ShowHealth then
        local barX = state.BX - 6
        local barY = state.BY
        local barH = math.max(state.BH, 2)
        local fillH = barH * state.HealthRatio
        dset(d.HpBack, "Visible", true)
        setPos(d.HpBack, barX - 1, barY - 1)
        setSize2(d.HpBack, 5, barH + 2)
        dset(d.HpFill, "Visible", fillH > 0.5)
        setPos(d.HpFill, barX, barY + (barH - fillH))
        setSize2(d.HpFill, 3, fillH)
        dset(d.HpFill, "Color", state.HealthColor)

        local ht = d.HpText
        if ht then
            if state.ShowHealthText and state.BH >= 14 then
                local pct = math.round(state.HealthRatio * 100)
                local sh = (state.ShieldAmount and state.ShieldAmount >= 1) and math.round(state.ShieldAmount) or -1
                if d.hpPct ~= pct or d.hpSh ~= sh then
                    d.hpPct = pct
                    d.hpSh = sh
                    d.hpStr = (sh >= 0) and string.format("%d%%+%d", pct, sh) or string.format("%d%%", pct)
                end
                dset(ht, "Visible", true)
                dset(ht, "Text", d.hpStr)
                dset(ht, "Color", state.HealthColor)
                setPos(ht, barX - 30, math.clamp(barY + (barH - fillH) - 6, barY - 2, barY + barH - 10))
            else
                dset(ht, "Visible", false)
            end
        end
    else
        dset(d.HpBack, "Visible", false)
        dset(d.HpFill, "Visible", false)
        if d.HpText then dset(d.HpText, "Visible", false) end
    end

    if state.ShowName then
        dset(d.Label, "Visible", true)
        setPos(d.Label, state.BX + state.BW * 0.5, state.BY - 16)
        dset(d.Label, "Text", state.NameText)
        dset(d.Label, "Color", state.BoxColor)
    else
        dset(d.Label, "Visible", false)
    end

    if d.DistLabel then
        if state.ShowDist then
            dset(d.DistLabel, "Visible", true)
            setPos(d.DistLabel, state.FeetX, state.FeetY)
            dset(d.DistLabel, "Text", state.DistText)
            dset(d.DistLabel, "Color", state.BoxColor)
        else
            dset(d.DistLabel, "Visible", false)
        end
    end

    if state.ShowTracer then
        local lt, lineOp = VisualHelper.resolveDrawingThickness(state.LineThickness, 0.94)
        local tr = d.Tracer
        dset(tr, "Visible", true)
        VisualHelper.setLineSeg(tr, state.TracerFX, state.TracerFY, state.TracerTX, state.TracerTY)
        dset(tr, "Color", state.TracerColor)
        dset(tr, "Thickness", lt)
        dset(tr, "Transparency", lineOp)
    else
        dset(d.Tracer, "Visible", false)
    end

    if d.Arrow then
        if state.ShowArrow then
            local ang = state.ArrowAngle
            local dx, dy = math.cos(ang), math.sin(ang)
            local px, py = -dy, dx
            local tipX, tipY = state.ArrowX, state.ArrowY
            local rawArrowT = math.clamp(state.Alert360Thickness or 1.5, 0.1, 10.0)
            local at, aOp = VisualHelper.resolveDrawingThickness(rawArrowT, 0.96)
            local arrowLen = 12 + math.clamp(rawArrowT - 1, 0, 9) * 0.65
            local arrowHalfW = 6.5 + math.clamp(rawArrowT - 1, 0, 9) * 0.35
            local bcx, bcy = tipX - dx * arrowLen, tipY - dy * arrowLen
            local ar = d.Arrow
            dset(ar, "Visible", true)
            VisualHelper.setTri(ar, tipX, tipY, bcx + px * arrowHalfW, bcy + py * arrowHalfW, bcx - px * arrowHalfW, bcy - py * arrowHalfW)
            dset(ar, "Color", state.ArrowColor)
            dset(ar, "Thickness", at)
            dset(ar, "Transparency", aOp)
        else
            dset(d.Arrow, "Visible", false)
        end
    end
end

local function createRegistryVisualBundle()
    local guiRoot = Instance.new("Folder")
    guiRoot.Parent = EspContainer

    local fullBoxFrame = Instance.new("Frame")
    fullBoxFrame.BackgroundTransparency = 1
    fullBoxFrame.BorderSizePixel = 0
    fullBoxFrame.Visible = false
    fullBoxFrame.Parent = guiRoot

    local fullBoxStroke = Instance.new("UIStroke")
    fullBoxStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    fullBoxStroke.Thickness = Config.ESP.BoxThickness
    fullBoxStroke.Color = Config.Colors.Box
    fullBoxStroke.Parent = fullBoxFrame

    local cornerSegs = {}
    for i = 1, 8 do
        local seg = Instance.new("Frame")
        seg.BorderSizePixel = 0
        seg.Visible = false
        seg.ZIndex = 2
        seg.Parent = guiRoot
        cornerSegs[i] = seg
    end

    local hpBack = Instance.new("Frame")
    hpBack.BackgroundColor3 = Color3.fromRGB(11, 13, 20)
    hpBack.BackgroundTransparency = 0.22
    hpBack.BorderSizePixel = 0
    hpBack.Visible = false
    hpBack.ZIndex = 2
    hpBack.Parent = guiRoot

    local hpBackStroke = Instance.new("UIStroke")
    hpBackStroke.Thickness = 1
    hpBackStroke.Color = Color3.fromRGB(0, 0, 0)
    hpBackStroke.Transparency = 0.3
    hpBackStroke.Parent = hpBack

    local hpFill = Instance.new("Frame")
    hpFill.AnchorPoint = Vector2.new(0, 1)
    hpFill.Position = UDim2.fromScale(0, 1)
    hpFill.Size = UDim2.fromScale(1, 1)
    hpFill.BorderSizePixel = 0
    hpFill.ZIndex = 3
    hpFill.Parent = hpBack

    local hpTextLabel = Instance.new("TextLabel")
    hpTextLabel.BackgroundTransparency = 1
    hpTextLabel.AnchorPoint = Vector2.new(1, 0.5)
    hpTextLabel.Size = UDim2.fromOffset(40, 14)
    hpTextLabel.Font = Enum.Font.Code
    hpTextLabel.TextSize = 10
    hpTextLabel.TextColor3 = Color3.fromRGB(242, 245, 252)
    hpTextLabel.TextStrokeTransparency = 0.25
    hpTextLabel.TextStrokeColor3 = Color3.new(0, 0, 0)
    hpTextLabel.TextXAlignment = Enum.TextXAlignment.Right
    hpTextLabel.Visible = false
    hpTextLabel.ZIndex = 3
    hpTextLabel.Parent = guiRoot

    local tracerFrame = Instance.new("Frame")
    tracerFrame.AnchorPoint = Vector2.new(0.5, 0.5)
    tracerFrame.BorderSizePixel = 0
    tracerFrame.Visible = false
    tracerFrame.ZIndex = 1
    tracerFrame.Parent = guiRoot

    local nameLabel = Instance.new("TextLabel")
    nameLabel.BackgroundTransparency = 1
    nameLabel.AnchorPoint = Vector2.new(0.5, 1)
    nameLabel.Size = UDim2.fromOffset(220, 18)
    nameLabel.Font = Enum.Font.GothamMedium
    nameLabel.TextSize = 12
    nameLabel.TextColor3 = Color3.fromRGB(242, 245, 252)
    nameLabel.TextStrokeTransparency = 0.25
    nameLabel.TextStrokeColor3 = Color3.new(0, 0, 0)
    nameLabel.Visible = false
    nameLabel.ZIndex = 3
    nameLabel.Parent = guiRoot

    local distLabel = Instance.new("TextLabel")
    distLabel.Name = "DistLabel"
    distLabel.BackgroundTransparency = 1
    distLabel.AnchorPoint = Vector2.new(0.5, 0)
    distLabel.Size = UDim2.fromOffset(140, 16)
    distLabel.Font = Enum.Font.Code
    distLabel.TextSize = 11
    distLabel.TextColor3 = Color3.fromRGB(205, 224, 255)
    distLabel.TextStrokeTransparency = 0.22
    distLabel.TextStrokeColor3 = Color3.new(0, 0, 0)
    distLabel.Visible = false
    distLabel.ZIndex = 3
    distLabel.Parent = guiRoot

    local arrowHolder = Instance.new("Frame")
    arrowHolder.BackgroundTransparency = 1
    arrowHolder.AnchorPoint = Vector2.new(0.5, 0.5)
    arrowHolder.Size = UDim2.fromOffset(18, 18)
    arrowHolder.Visible = false
    arrowHolder.ZIndex = 4
    arrowHolder.Parent = guiRoot

    local arrowLeft = Instance.new("Frame")
    arrowLeft.BorderSizePixel = 0
    arrowLeft.AnchorPoint = Vector2.new(0.5, 0.5)
    arrowLeft.Position = UDim2.fromScale(0.35, 0.5)
    arrowLeft.Size = UDim2.fromOffset(11, 3)
    arrowLeft.Rotation = -45
    arrowLeft.ZIndex = 4
    arrowLeft.Parent = arrowHolder

    local arrowLeftCorner = Instance.new("UICorner")
    arrowLeftCorner.CornerRadius = UDim.new(1, 0)
    arrowLeftCorner.Parent = arrowLeft

    local arrowRight = Instance.new("Frame")
    arrowRight.BorderSizePixel = 0
    arrowRight.AnchorPoint = Vector2.new(0.5, 0.5)
    arrowRight.Position = UDim2.fromScale(0.65, 0.5)
    arrowRight.Size = UDim2.fromOffset(11, 3)
    arrowRight.Rotation = 45
    arrowRight.ZIndex = 4
    arrowRight.Parent = arrowHolder

    local arrowRightCorner = Instance.new("UICorner")
    arrowRightCorner.CornerRadius = UDim.new(1, 0)
    arrowRightCorner.Parent = arrowRight

    local drawCache = nil
    local function ensureDrawingCache()
        if drawCache then
            return drawCache
        end
        if not DrawingSupported then
            return nil
        end

        local boxObj = safeNewDrawing("Square")
        local hpBackObj = safeNewDrawing("Square")
        local hpFillObj = safeNewDrawing("Square")
        local tracerObj = safeNewDrawing("Line")
        local labelObj = safeNewDrawing("Text")
        local distObj = safeNewDrawing("Text")
        local hpTextObj = safeNewDrawing("Text")
        local arrowObj = safeNewDrawing("Triangle")

        if not (boxObj and hpBackObj and hpFillObj and tracerObj and labelObj) then
            safeDestroyDrawing(boxObj)
            safeDestroyDrawing(hpBackObj)
            safeDestroyDrawing(hpFillObj)
            safeDestroyDrawing(tracerObj)
            safeDestroyDrawing(labelObj)
            safeDestroyDrawing(distObj)
            safeDestroyDrawing(hpTextObj)
            safeDestroyDrawing(arrowObj)
            return nil
        end

        local corners = {}
        for i = 1, 8 do
            local ln = safeNewDrawing("Line")
            if not ln then
                for j = 1, i - 1 do safeDestroyDrawing(corners[j]) end
                safeDestroyDrawing(boxObj)
                safeDestroyDrawing(hpBackObj)
                safeDestroyDrawing(hpFillObj)
                safeDestroyDrawing(tracerObj)
                safeDestroyDrawing(labelObj)
                safeDestroyDrawing(distObj)
                safeDestroyDrawing(hpTextObj)
                safeDestroyDrawing(arrowObj)
                return nil
            end
            corners[i] = ln
        end

        pcall(function()
            boxObj.Filled = false
            hpBackObj.Filled = true
            hpBackObj.Color = Color3.fromRGB(11, 13, 20)
            hpFillObj.Filled = true
            labelObj.Center = true
            labelObj.Outline = true
            labelObj.Size = 13
            if Drawing.Fonts and Drawing.Fonts.UI then
                labelObj.Font = Drawing.Fonts.UI
            else
                labelObj.Font = 2
            end
            if distObj then
                distObj.Center = true
                distObj.Outline = true
                distObj.Size = 12
                distObj.Color = Color3.fromRGB(205, 224, 255)
                distObj.Font = 2
            end
            if hpTextObj then
                hpTextObj.Center = false
                hpTextObj.Outline = true
                hpTextObj.Size = 11
                hpTextObj.Color = Color3.fromRGB(242, 245, 252)
                hpTextObj.Font = 2
            end
            if arrowObj then
                arrowObj.Filled = true
                arrowObj.Thickness = 1
            end
        end)

        drawCache = {
            Box = boxObj,
            Corners = corners,
            HpBack = hpBackObj,
            HpFill = hpFillObj,
            HpText = hpTextObj,
            Tracer = tracerObj,
            Arrow = arrowObj,
            Label = labelObj,
            DistLabel = distObj,
        }
        return drawCache
    end

    local dset = VisualHelper.dset
    local setPosUD = VisualHelper.setPosUD
    local setSizeUD = VisualHelper.setSizeUD

    local function hideDrawing()
        if not drawCache then
            return
        end
        pcall(function()
            dset(drawCache.Box, "Visible", false)
            for i = 1, 8 do
                dset(drawCache.Corners[i], "Visible", false)
            end
            dset(drawCache.HpBack, "Visible", false)
            dset(drawCache.HpFill, "Visible", false)
            if drawCache.HpText then dset(drawCache.HpText, "Visible", false) end
            dset(drawCache.Tracer, "Visible", false)
            if drawCache.Arrow then dset(drawCache.Arrow, "Visible", false) end
            dset(drawCache.Label, "Visible", false)
            if drawCache.DistLabel then dset(drawCache.DistLabel, "Visible", false) end
        end)
    end

    local function hideGui()
        dset(fullBoxFrame, "Visible", false)
        for i = 1, 8 do
            dset(cornerSegs[i], "Visible", false)
        end
        dset(hpBack, "Visible", false)
        dset(hpTextLabel, "Visible", false)
        dset(tracerFrame, "Visible", false)
        dset(nameLabel, "Visible", false)
        dset(distLabel, "Visible", false)
        dset(arrowHolder, "Visible", false)
    end

    local isHidden = true
    local lastMode = nil
    local gc = {}

    -- Native ScreenGui path: only touches properties whose values changed
    local function renderGui(state)
        if state.ShowBox then
            local x, y, w, h = state.BX, state.BY, state.BW, state.BH
            local col = state.BoxColor
            if state.BoxStyle == "Full" then
                local strokeT, strokeTrans = VisualHelper.resolveStrokeThickness(state.BoxThickness, 0.04)
                dset(fullBoxFrame, "Visible", true)
                setPosUD(fullBoxFrame, x, y)
                setSizeUD(fullBoxFrame, w, h)
                dset(fullBoxStroke, "Color", col)
                dset(fullBoxStroke, "Thickness", strokeT)
                dset(fullBoxStroke, "Transparency", strokeTrans)
                for i = 1, 8 do dset(cornerSegs[i], "Visible", false) end
            else
                local t, barTrans = VisualHelper.resolveFrameThickness(state.BoxThickness)
                dset(fullBoxFrame, "Visible", false)
                local cw = math.max(math.clamp(w * 0.25, 4, 24), t + 2)
                local ch = math.max(math.clamp(h * 0.22, 4, 24), t + 2)
                local s = cornerSegs

                setPosUD(s[1], x, y)
                setSizeUD(s[1], cw, t)
                setPosUD(s[2], x, y)
                setSizeUD(s[2], t, ch)

                setPosUD(s[3], x + w - cw, y)
                setSizeUD(s[3], cw, t)
                setPosUD(s[4], x + w - t, y)
                setSizeUD(s[4], t, ch)

                setPosUD(s[5], x, y + h - t)
                setSizeUD(s[5], cw, t)
                setPosUD(s[6], x, y + h - ch)
                setSizeUD(s[6], t, ch)

                setPosUD(s[7], x + w - cw, y + h - t)
                setSizeUD(s[7], cw, t)
                setPosUD(s[8], x + w - t, y + h - ch)
                setSizeUD(s[8], t, ch)

                for i = 1, 8 do
                    dset(s[i], "BackgroundColor3", col)
                    dset(s[i], "BackgroundTransparency", barTrans)
                    dset(s[i], "Visible", true)
                end
            end
        else
            dset(fullBoxFrame, "Visible", false)
            for i = 1, 8 do dset(cornerSegs[i], "Visible", false) end
        end

        if state.ShowHealth then
            local barH = math.max(state.BH, 2)
            local ratio = state.HealthRatio
            dset(hpBack, "Visible", true)
            setPosUD(hpBack, state.BX - 6, state.BY)
            setSizeUD(hpBack, 3, barH)
            if gc.hr ~= ratio then
                gc.hr = ratio
                hpFill.Size = UDim2.fromScale(1, ratio)
            end
            dset(hpFill, "BackgroundColor3", state.HealthColor)

            if state.ShowHealthText and state.BH >= 14 then
                local pct = math.round(ratio * 100)
                local sh = (state.ShieldAmount and state.ShieldAmount >= 1) and math.round(state.ShieldAmount) or -1
                if gc.pct ~= pct or gc.sh ~= sh then
                    gc.pct = pct
                    gc.sh = sh
                    gc.str = (sh >= 0) and string.format("%d%%+%d", pct, sh) or string.format("%d%%", pct)
                end
                dset(hpTextLabel, "Visible", true)
                dset(hpTextLabel, "Text", gc.str)
                dset(hpTextLabel, "TextColor3", state.HealthColor)
                setPosUD(hpTextLabel, state.BX - 9, math.clamp(state.BY + barH * (1 - ratio), state.BY, state.BY + barH))
            else
                dset(hpTextLabel, "Visible", false)
            end
        else
            dset(hpBack, "Visible", false)
            dset(hpTextLabel, "Visible", false)
        end

        if state.ShowName then
            dset(nameLabel, "Visible", true)
            setPosUD(nameLabel, state.BX + state.BW * 0.5, state.BY - 3)
            dset(nameLabel, "Text", state.NameText)
            dset(nameLabel, "TextColor3", state.BoxColor)
        else
            dset(nameLabel, "Visible", false)
        end

        if state.ShowDist then
            dset(distLabel, "Visible", true)
            setPosUD(distLabel, state.FeetX, state.FeetY)
            dset(distLabel, "Text", state.DistText)
            dset(distLabel, "TextColor3", state.BoxColor)
        else
            dset(distLabel, "Visible", false)
        end

        if state.ShowTracer then
            local ddx = state.TracerTX - state.TracerFX
            local ddy = state.TracerTY - state.TracerFY
            local midX = (state.TracerFX + state.TracerTX) * 0.5
            local midY = (state.TracerFY + state.TracerTY) * 0.5
            local lineT, lineTrans = VisualHelper.resolveFrameThickness(state.LineThickness)
            dset(tracerFrame, "Visible", true)
            setPosUD(tracerFrame, midX, midY)
            setSizeUD(tracerFrame, math.max(math.sqrt(ddx * ddx + ddy * ddy), 1), lineT)
            dset(tracerFrame, "Rotation", math.deg(math.atan2(ddy, ddx)))
            dset(tracerFrame, "BackgroundColor3", state.TracerColor)
            dset(tracerFrame, "BackgroundTransparency", lineTrans)
        else
            dset(tracerFrame, "Visible", false)
        end

        if state.ShowArrow then
            local rawArrowT = math.clamp(state.Alert360Thickness or 1.5, 0.1, 10.0)
            local arrowT, arrowTrans = VisualHelper.resolveFrameThickness(rawArrowT)
            local wingLen = math.clamp(10 + math.max(rawArrowT - 1, 0) * 0.7, 10, 17)
            dset(arrowHolder, "Visible", true)
            setPosUD(arrowHolder, state.ArrowX, state.ArrowY)
            dset(arrowHolder, "Rotation", math.deg(state.ArrowAngle) + 90)
            setSizeUD(arrowLeft, wingLen, arrowT)
            setSizeUD(arrowRight, wingLen, arrowT)
            dset(arrowLeft, "BackgroundColor3", state.ArrowColor)
            dset(arrowRight, "BackgroundColor3", state.ArrowColor)
            dset(arrowLeft, "BackgroundTransparency", arrowTrans)
            dset(arrowRight, "BackgroundTransparency", arrowTrans)
        else
            dset(arrowHolder, "Visible", false)
        end
    end

    return {
        BoxLines = cornerSegs,
        TracerLine = tracerFrame,
        HealthBg = hpBack,
        HealthFill = hpFill,
        AlertArrow = arrowHolder,
        IsGuiAlive = function()
            return guiRoot ~= nil and guiRoot.Parent ~= nil
        end,
        HideAll = function()
            if isHidden then
                return
            end
            isHidden = true
            lastMode = nil
            hideGui()
            hideDrawing()
        end,
        Render = function(self, state)
            isHidden = false
            local useDraw = shouldUseDrawing() and ensureDrawingCache() ~= nil
            if useDraw then
                if lastMode ~= "draw" then
                    lastMode = "draw"
                    hideGui()
                end
                pcall(VisualHelper.renderDrawingState, drawCache, state)
                return
            end
            if lastMode ~= "gui" then
                lastMode = "gui"
                hideDrawing()
            end
            renderGui(state)
        end,
        Destroy = function()
            pcall(function()
                guiRoot:Destroy()
            end)
            if drawCache then
                safeDestroyDrawing(drawCache.Box)
                for i = 1, 8 do safeDestroyDrawing(drawCache.Corners[i]) end
                safeDestroyDrawing(drawCache.HpBack)
                safeDestroyDrawing(drawCache.HpFill)
                safeDestroyDrawing(drawCache.HpText)
                safeDestroyDrawing(drawCache.Tracer)
                safeDestroyDrawing(drawCache.Arrow)
                safeDestroyDrawing(drawCache.Label)
                safeDestroyDrawing(drawCache.DistLabel)
                drawCache = nil
            end
        end,
    }
end

-- ============================================================================
-- [SECTION 4] EVENT-DRIVEN REGISTRY, CHARACTER RESOLVER & FULL RELOAD
-- ============================================================================
local RIG_PART_NAMES = {
    Head = true,
    UpperTorso = true,
    LowerTorso = true,
    Torso = true,
    HumanoidRootPart = true,
    LeftUpperArm = true,
    LeftLowerArm = true,
    LeftHand = true,
    RightUpperArm = true,
    RightLowerArm = true,
    RightHand = true,
    LeftArm = true,
    ["Left Arm"] = true,
    RightArm = true,
    ["Right Arm"] = true,
    LeftUpperLeg = true,
    LeftLowerLeg = true,
    LeftFoot = true,
    RightUpperLeg = true,
    RightLowerLeg = true,
    RightFoot = true,
    LeftLeg = true,
    ["Left Leg"] = true,
    RightLeg = true,
    ["Right Leg"] = true,
}

local CUSTOM_CHAR_FOLDERS = {
    "Players", "Characters", "Entities", "ActivePlayers", "Rigs",
    "GamePlayers", "Living", "Bots", "Units", "Models", "WorkspacePlayers", "Targets",
}
local SAFETY_SYNC_INTERVAL = 5.0

local ScheduleReload
local ReloadAllSystems

local function hasInstanceParts(inst)
    if not inst then
        return false
    end
    if inst:IsA("BasePart") then
        return true
    end
    return inst:FindFirstChildWhichIsA("BasePart", true) ~= nil
end

local function isCandidateModelForPlayer(model, player)
    if not model or (not model:IsA("Model") and not model:IsA("BasePart")) or not model:IsDescendantOf(Workspace) then
        return false, false
    end
    local matched = false
    if model:IsA("Model") and Players:GetPlayerFromCharacter(model) == player then
        matched = true
    end

    local name = model.Name
    if not matched and (name == player.Name or name == player.DisplayName or name == tostring(player.UserId)) then
        matched = true
    end
    if not matched then
        local uid = model:GetAttribute("UserId") or model:GetAttribute("PlayerId") or model:GetAttribute("OwnerId")
        if uid == player.UserId then
            matched = true
        end
    end
    if not matched then
        local strAttr = model:GetAttribute("PlayerName") or model:GetAttribute("Owner") or model:GetAttribute("Player") or model:GetAttribute("Username") or model:GetAttribute("CharacterOwner")
        if type(strAttr) == "string" and (strAttr == player.Name or strAttr == player.DisplayName or strAttr == tostring(player.UserId)) then
            matched = true
        end
    end
    if not matched then
        for _, childName in ipairs(VisualHelper.OWNER_CHILD_NAMES) do
            local valObj = model:FindFirstChild(childName)
            if valObj then
                if valObj:IsA("ObjectValue") and valObj.Value == player then
                    matched = true
                    break
                elseif valObj:IsA("StringValue") and (valObj.Value == player.Name or valObj.Value == player.DisplayName or valObj.Value == tostring(player.UserId)) then
                    matched = true
                    break
                elseif (valObj:IsA("IntValue") or valObj:IsA("NumberValue")) and valObj.Value == player.UserId then
                    matched = true
                    break
                end
            end
        end
    end

    local hum = model:FindFirstChildOfClass("Humanoid")
    if not matched and hum and model:GetAttribute("IsBot") ~= true and model:GetAttribute("IsNPC") ~= true then
        local okDn, dn = pcall(function()
            return hum.DisplayName
        end)
        if okDn and type(dn) == "string" and dn ~= "" and (dn == player.Name or dn == player.DisplayName) then
            matched = true
        end
    end
    if not matched and hum and model.Parent and model.Parent ~= Workspace and (model.Parent:IsA("Folder") or model.Parent:IsA("Model")) then
        local pName = model.Parent.Name
        if pName == player.Name or pName == tostring(player.UserId) then
            matched = true
        end
    end
    if not matched or not hasInstanceParts(model) then
        return false, false
    end

    local isAlive = (hum == nil) or (hum.MaxHealth <= 0) or (hum.Health > 0) or (model:GetAttribute("Alive") == true)
    return true, isAlive
end

function VisualHelper.isLocalTargetOrOwnedRaw(candidate, entry)
    if candidate == LocalPlayer then
        return true
    end
    if entry and (entry.Player == LocalPlayer or entry.Key == LocalPlayer) then
        return true
    end

    local lc1 = State.LocalCharacter
    local lc2 = LocalPlayer and LocalPlayer.Character
    local cam = State.Camera or Workspace.CurrentCamera

    local function checkObj(obj)
        if obj == nil then
            return false
        end
        if obj == LocalPlayer then
            return true
        end
        if typeof(obj) ~= "Instance" then
            return false
        end
        if obj == lc1 or obj == lc2 or obj == cam or obj:IsDescendantOf(LocalPlayer) then
            return true
        end
        if lc1 and obj:IsDescendantOf(lc1) then
            return true
        end
        if lc2 and obj:IsDescendantOf(lc2) then
            return true
        end
        if cam and obj:IsDescendantOf(cam) then
            return true
        end
        if obj:IsA("Model") then
            local owner = Players:GetPlayerFromCharacter(obj)
            if owner == LocalPlayer then
                return true
            end
        end
        if obj:IsA("Model") or obj:IsA("BasePart") then
            local okMatch = isCandidateModelForPlayer(obj, LocalPlayer)
            if okMatch then
                return true
            end
        end
        return false
    end

    if checkObj(candidate) then
        return true
    end
    if entry and entry.Character and checkObj(entry.Character) then
        return true
    end
    return false
end

-- Catches duplicates of the local character (viewmodels, ghost / client clones, rigs sharing your Humanoid)
function VisualHelper.looksLikeLocalClone(candidate, entry)
    local model = nil
    if entry and entry.Character then
        model = entry.Character
    elseif typeof(candidate) == "Instance" then
        model = candidate
    end
    local lhum = State.LocalHumanoid
    if model and lhum and lhum.Parent and model:IsA("Model") and model ~= State.LocalCharacter then
        if model:FindFirstChildOfClass("Humanoid") == lhum then
            return true
        end
    end
    local lroot = State.LocalRootPart
    if lroot and lroot.Parent then
        local p = nil
        local r = entry and entry.RootPart
        if r and r.Parent then
            p = r.Position
        elseif model then
            if model:IsA("BasePart") then
                p = model.Position
            elseif model:IsA("Model") then
                local rr = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
                if rr then
                    p = rr.Position
                end
            end
        end
        if p and (p - lroot.Position).Magnitude < 1.25 then
            return true
        end
    end
    return false
end

-- Cached wrapper: the same target is queried by ESP, aimbot, trigger and the registry many times per frame
do
    local byCand = setmetatable({}, { __mode = "k" })
    local byEntry = setmetatable({}, { __mode = "k" })
    local stampT, stampLc1, stampLc2 = -1, nil, nil
    function VisualHelper.isLocalTargetOrOwned(candidate, entry)
        if candidate == LocalPlayer then
            return true
        end
        local lc1 = State.LocalCharacter
        local lc2 = LocalPlayer.Character
        local now = os.clock()
        if (now - stampT) > 0.05 or lc1 ~= stampLc1 or lc2 ~= stampLc2 then
            VisualHelper.tclear(byCand)
            VisualHelper.tclear(byEntry)
            stampT, stampLc1, stampLc2 = now, lc1, lc2
        end
        local cache, key
        if entry == nil then
            if candidate == nil then
                return false
            end
            cache, key = byCand, candidate
        elseif candidate == entry.Key or candidate == entry.Player then
            cache, key = byEntry, entry
        else
            return VisualHelper.isLocalTargetOrOwnedRaw(candidate, entry)
        end
        local v = cache[key]
        if v == nil then
            v = VisualHelper.isLocalTargetOrOwnedRaw(candidate, entry) == true
            if not v then
                v = VisualHelper.looksLikeLocalClone(candidate, entry)
            end
            cache[key] = v
        end
        return v
    end
    function VisualHelper.resetLocalOwnedCache()
        VisualHelper.tclear(byCand)
        VisualHelper.tclear(byEntry)
        stampT = -1
    end
end

local function scanContainerForPlayer(container, player)
    if not container then
        return nil
    end
    local fallback = nil
    local byName = container:FindFirstChild(player.Name) or container:FindFirstChild(player.DisplayName)
    if byName then
        local ok, alive = isCandidateModelForPlayer(byName, player)
        if ok then
            if alive then
                return byName
            end
            fallback = byName
        end
    end
    for _, child in ipairs(container:GetChildren()) do
        if child:IsA("Model") or child:IsA("BasePart") then
            local ok, alive = isCandidateModelForPlayer(child, player)
            if ok then
                if alive then
                    return child
                end
                fallback = fallback or child
            end
        end
    end
    return fallback
end

local function resolveCharacterForPlayer(player, allowDeepScan)
    if not player or player == LocalPlayer then
        return nil
    end
    local directChar = player.Character
    if directChar and directChar.Parent then
        if directChar:IsDescendantOf(Workspace) and hasInstanceParts(directChar) then
            return directChar
        end
    end

    if not Config.Resolver.CustomContainerScan then
        if directChar and directChar.Parent then
            return directChar
        end
        return nil
    end

    for _, folderName in ipairs(CUSTOM_CHAR_FOLDERS) do
        local found = scanContainerForPlayer(Workspace:FindFirstChild(folderName), player)
        if found then
            return found
        end
    end

    local wsDirect = Workspace:FindFirstChild(player.Name) or Workspace:FindFirstChild(player.DisplayName)
    if wsDirect then
        local okDirect = isCandidateModelForPlayer(wsDirect, player)
        if okDirect then
            return wsDirect
        end
    end

    if allowDeepScan then
        for _, child in ipairs(Workspace:GetChildren()) do
            if child:IsA("Folder") or child:IsA("Model") or child:IsA("BasePart") then
                if child ~= directChar then
                    local okSelf, aliveSelf = isCandidateModelForPlayer(child, player)
                    if okSelf and aliveSelf then
                        return child
                    end
                    if (child:IsA("Folder") or child:IsA("Model")) and #child:GetChildren() <= 500 then
                        local nested = scanContainerForPlayer(child, player)
                        if nested then
                            return nested
                        end
                    end
                end
            end
        end
    end

    -- Preserve newly spawning character even before its limbs finish streaming into Workspace
    if directChar and directChar.Parent then
        return directChar
    end

    return nil
end

local function cacheCharacterParts(entry, character)
    local rigParts = {}
    local seenRigParts = {}
    local bones = {}
    local allBodyParts = {}
    local targetCandidates = {}

    local primaryProp = character:IsA("Model") and character.PrimaryPart or nil
    local rootAnchor = character:FindFirstChild("HumanoidRootPart")
        or character:FindFirstChild("RootPart")
        or character:FindFirstChild("Torso")
        or character:FindFirstChild("UpperTorso")
        or primaryProp
        or (character:IsA("BasePart") and character or nil)
    local anchorPos = (rootAnchor and rootAnchor:IsA("BasePart") and isFiniteVector3(rootAnchor.Position)) and rootAnchor.Position or nil

    local function isNearAnchor(desc)
        local pos = desc.Position
        if not isFiniteVector3(pos) then
            return false
        end
        if not anchorPos then
            return true
        end
        return (pos - anchorPos).Magnitude <= 32
    end

    local largestTorso = nil
    local largestVol = 0
    local highestPart = nil
    local highestY = -math.huge
    local lowestPart = nil
    local lowestY = math.huge

    local function processPart(desc)
        if not desc:IsA("BasePart") then
            return
        end
        if desc:FindFirstAncestorOfClass("Tool") then
            return
        end
        if not isFiniteVector3(desc.Position) then
            return
        end

        table.insert(allBodyParts, desc)
        local n = desc.Name
        local nl = string.lower(n)
        local nearRoot = isNearAnchor(desc)

        if n == "Head" then
            targetCandidates.Head = desc
        elseif nearRoot and not targetCandidates.Head and (nl == "fakehead" or nl == "headhitbox" or nl == "skull" or nl == "face" or nl == "visor" or nl == "helmet" or nl == "cockpit" or string.find(nl, "head", 1, true)) then
            targetCandidates.Head = desc
        end

        if n == "UpperTorso" then
            targetCandidates.UpperTorso = desc
        elseif n == "Torso" or n == "Chest" then
            targetCandidates.Torso = desc
        elseif nearRoot and not targetCandidates.Torso and (nl == "lowertorso" or nl == "body" or nl == "upperbody" or nl == "core" or nl == "spine" or nl == "pelvis" or nl == "hull" or nl == "chassis" or nl == "main" or nl == "cab" or string.find(nl, "torso", 1, true) or string.find(nl, "chest", 1, true)) then
            targetCandidates.Torso = desc
        end

        if n == "HumanoidRootPart" or n == "RootPart" then
            targetCandidates.HumanoidRootPart = desc
        elseif nearRoot and not targetCandidates.HumanoidRootPart and (nl == "root" or nl == "center" or nl == "primary" or nl == "hitbox" or nl == "base") then
            targetCandidates.HumanoidRootPart = desc
        end

        if n == "LeftFoot" or n == "RightFoot" or n == "Left Leg" or n == "Right Leg" then
            targetCandidates.Foot = targetCandidates.Foot or desc
        elseif nearRoot and not targetCandidates.Foot and (string.find(nl, "foot", 1, true) or string.find(nl, "leg", 1, true) or string.find(nl, "wheel", 1, true) or string.find(nl, "hoof", 1, true)) then
            targetCandidates.Foot = desc
        end

        local inAccessory = desc:FindFirstAncestorOfClass("Accessory") ~= nil
        local isVisibleBodyPart = (desc.Transparency < 1) and (not inAccessory)
        if nearRoot and (RIG_PART_NAMES[n] or isVisibleBodyPart) then
            if not seenRigParts[desc] then
                seenRigParts[desc] = true
                table.insert(rigParts, desc)
            end
        end

        if nearRoot and isVisibleBodyPart then
            local s = desc.Size
            local vol = s.X * s.Y * s.Z
            if vol > largestVol then
                largestVol = vol
                largestTorso = desc
            end
            local py = desc.Position.Y
            if py > highestY then
                highestY = py
                highestPart = desc
            end
            if py < lowestY then
                lowestY = py
                lowestPart = desc
            end
        end
    end

    if character:IsA("BasePart") then
        processPart(character)
    end
    for _, desc in ipairs(character:GetDescendants()) do
        if desc:IsA("BasePart") then
            processPart(desc)
        elseif desc:IsA("Bone") then
            table.insert(bones, desc)
        end
    end

    -- Support custom morphs whose visible geometry lives inside Accessories or uses non-standard transparent root shells
    if #rigParts == 0 or (#rigParts == 1 and rigParts[1] == targetCandidates.HumanoidRootPart and #allBodyParts > 1) then
        for _, desc in ipairs(allBodyParts) do
            if desc.Transparency < 1 and not seenRigParts[desc] and isNearAnchor(desc) then
                seenRigParts[desc] = true
                table.insert(rigParts, desc)
                local s = desc.Size
                local vol = s.X * s.Y * s.Z
                if vol > largestVol then
                    largestVol = vol
                    largestTorso = desc
                end
                local py = desc.Position.Y
                if py > highestY then
                    highestY = py
                    highestPart = desc
                end
                if py < lowestY then
                    lowestY = py
                    lowestPart = desc
                end
            end
        end
    end

    if #rigParts == 0 then
        for _, desc in ipairs(allBodyParts) do
            if not seenRigParts[desc] and isNearAnchor(desc) then
                seenRigParts[desc] = true
                table.insert(rigParts, desc)
            end
        end
    end

    if #rigParts == 0 and #allBodyParts > 0 then
        table.insert(rigParts, allBodyParts[1])
    end

    if #rigParts == 0 and character:IsA("BasePart") then
        table.insert(rigParts, character)
    end

    entry.RigParts = rigParts
    entry.Bones = bones
    entry.TargetCandidates = targetCandidates
    entry.Humanoid = character:FindFirstChildOfClass("Humanoid")
    entry.Torso = targetCandidates.UpperTorso or targetCandidates.Torso or largestTorso or targetCandidates.HumanoidRootPart or primaryProp or rigParts[1]
    entry.Head = targetCandidates.Head or highestPart or entry.Torso
    if not targetCandidates.Foot then
        targetCandidates.Foot = lowestPart
    end
    entry.RootPart = targetCandidates.HumanoidRootPart
        or primaryProp
        or entry.Torso
        or entry.Head
        or rigParts[1]
        or (character:IsA("BasePart") and character or character:FindFirstChildWhichIsA("BasePart", true))
    entry.LastChildCount = #character:GetChildren()
    entry.LastScanTime = os.clock()
end

-- Deep arbitrary-depth Workspace descendant scan used for players whose Character isn't bound yet
local function deepWorkspaceScanForMissingPlayers(missingPlayers)
    local foundMap = {}
    if not missingPlayers or #missingPlayers == 0 or not Config.Resolver.CustomContainerScan then
        return foundMap
    end

    local remaining = {}
    local remainingCount = 0
    for _, plr in ipairs(missingPlayers) do
        if plr and plr ~= LocalPlayer and plr.Parent == Players then
            local direct = plr.Character
            if direct and direct.Parent and direct:IsDescendantOf(Workspace) and hasInstanceParts(direct) then
                foundMap[plr] = direct
            else
                remaining[plr] = true
                remainingCount = remainingCount + 1
            end
        end
    end
    if remainingCount == 0 then
        return foundMap
    end

    local function consider(desc)
        if (desc:IsA("Model") or desc:IsA("BasePart")) and not VisualHelper.isLocalTargetOrOwned(desc) then
            local directOwner = desc:IsA("Model") and Players:GetPlayerFromCharacter(desc) or nil
            if directOwner and remaining[directOwner] and hasInstanceParts(desc) then
                foundMap[directOwner] = desc
                remaining[directOwner] = nil
                remainingCount = remainingCount - 1
            else
                for plr in pairs(remaining) do
                    local ok, alive = isCandidateModelForPlayer(desc, plr)
                    if ok then
                        if alive or not foundMap[plr] then
                            foundMap[plr] = desc
                        end
                        if alive then
                            remaining[plr] = nil
                            remainingCount = remainingCount - 1
                            break
                        end
                    end
                end
            end
            if remainingCount == 0 then
                return true
            end
        end
        return false
    end

    -- Fast path: only models that own a Humanoid / rig (event-fed hint set) instead of every descendant
    local done = false
    for model in pairs(VisualHelper.botHints) do
        if model.Parent and consider(model) then
            done = true
            break
        end
    end
    -- Rare full scan fallback (custom rigs without Humanoid), at most once per 10s
    if not done then
        local nowScan = os.clock()
        if (nowScan - (VisualHelper.lastFullMissScan or 0)) >= 10 then
            VisualHelper.lastFullMissScan = nowScan
            for _, desc in ipairs(Workspace:GetDescendants()) do
                if consider(desc) then
                    break
                end
            end
        end
    end

    return foundMap
end

local function destroyHighlight(entry)
    if entry.Highlight then
        pcall(function()
            entry.Highlight:Destroy()
        end)
        entry.Highlight = nil
    end
end

local function getEntryDisplayName(entry, targetKey)
    if entry and entry.IsBot then
        return entry.DisplayName or ((typeof(targetKey) == "Instance" and targetKey.Name) or "Bot")
    end
    if entry and entry.Player then
        return entry.Player.DisplayName or entry.Player.Name
    end
    return "Target"
end

local function attachRemoteHumanoidDeath(entry)
    local hum = entry.Humanoid
    if not hum or not hum.Parent or entry.DiedHookedHumanoid == hum then
        return
    end
    entry.DiedHookedHumanoid = hum
    table.insert(entry.CharConns, hum.Died:Connect(function()
        local key = entry.Key or entry.Player
        if State.CurrentAimTarget == key then
            State.CurrentAimTarget = nil
        end
        destroyHighlight(entry)
        if entry.Visuals then
            entry.Visuals:HideAll()
        end
        if not State.Unloaded then
            ScheduleReload("RemoteDied:" .. getEntryDisplayName(entry, key), false)
        end
    end))
end

local function clearCharacterFromEntry(entry)
    entry.Character = nil
    entry.Humanoid = nil
    entry.DiedHookedHumanoid = nil
    entry.RootPart = nil
    entry.Head = nil
    entry.Torso = nil
    entry.LastTrackedPart = nil
    entry.LastTrackedPos = nil
    entry.LastKnownWorldPos = nil
    entry.EstimatedVel = Vector3.zero
    entry.FrameVisualCache = nil
    clearTable(entry.RigParts)
    clearTable(entry.Bones)
    clearTable(entry.TargetCandidates)

    for _, c in ipairs(entry.CharConns) do
        pcall(function()
            c:Disconnect()
        end)
    end
    clearTable(entry.CharConns)

    destroyHighlight(entry)
    if entry.Visuals then
        entry.Visuals:HideAll()
    end
end

local function bindCharacterToEntry(entry, character)
    clearCharacterFromEntry(entry)
    if not character or State.Unloaded or entry.Player == LocalPlayer or VisualHelper.isLocalTargetOrOwned(character, entry) then
        return
    end

    entry.Character = character
    cacheCharacterParts(entry, character)
    attachRemoteHumanoidDeath(entry)
    if entry.RootPart and entry.RootPart.Parent then
        entry.LastKnownWorldPos = entry.RootPart.Position
    end

    local function onDescendantChanged(desc)
        if entry.Character == character and character.Parent and not State.Unloaded then
            if desc:IsA("BasePart") or desc:IsA("Humanoid") or desc:IsA("Bone") then
                entry.NeedsRescan = true
                entry.HighlightDirty = true
            end
        end
    end

    table.insert(entry.CharConns, character.DescendantAdded:Connect(onDescendantChanged))
    table.insert(entry.CharConns, character.DescendantRemoving:Connect(onDescendantChanged))
    table.insert(entry.CharConns, character.AncestryChanged:Connect(function(_, newParent)
        if not newParent then
            local key = entry.Key or entry.Player
            clearCharacterFromEntry(entry)
            if not State.Unloaded then
                ScheduleReload("RemoteCharRemoved:" .. getEntryDisplayName(entry, key), false)
            end
        end
    end))
end

local function destroyPlayerEntry(targetKey)
    local entry = Registry[targetKey]
    if not entry then
        return
    end

    if State.CurrentAimTarget == targetKey then
        State.CurrentAimTarget = nil
    end

    clearCharacterFromEntry(entry)

    for _, c in ipairs(entry.PlayerConns) do
        pcall(function()
            c:Disconnect()
        end)
    end
    clearTable(entry.PlayerConns)

    if entry.Visuals then
        entry.Visuals:Destroy()
        entry.Visuals = nil
    end
    Registry[targetKey] = nil
end

local function registerPlayerEntry(player)
    if not player or player == LocalPlayer or Registry[player] or State.Unloaded then
        return
    end

    local bundle = createRegistryVisualBundle()
    local entry = {
        Key = player,
        Player = player,
        IsBot = false,
        DisplayName = player.DisplayName or player.Name,
        Character = nil,
        Humanoid = nil,
        DiedHookedHumanoid = nil,
        RootPart = nil,
        Head = nil,
        Torso = nil,
        RigParts = {},
        Bones = {},
        TargetCandidates = {},
        BoxLines = bundle.BoxLines,
        TracerLine = bundle.TracerLine,
        HealthBg = bundle.HealthBg,
        HealthFill = bundle.HealthFill,
        Highlight = nil,
        AlertArrow = bundle.AlertArrow,
        Visuals = bundle,
        NeedsRescan = false,
        LastScanTime = 0,
        LastDeepScan = 0,
        LastTrackedPart = nil,
        LastTrackedPos = nil,
        LastKnownWorldPos = nil,
        EstimatedVel = Vector3.zero,
        FrameVisualCache = nil,
        FrameVisualId = -1,
        PlayerConns = {},
        CharConns = {},
    }

    Registry[player] = entry

    table.insert(entry.PlayerConns, player.CharacterAdded:Connect(function(char)
        if not State.Unloaded then
            bindCharacterToEntry(entry, char)
            entry.NeedsRescan = true
            ScheduleReload("RemoteCharacterAdded:" .. player.Name, false)
        end
    end))

    table.insert(entry.PlayerConns, player:GetPropertyChangedSignal("Character"):Connect(function()
        if State.Unloaded then
            return
        end
        local nextChar = player.Character
        if nextChar and nextChar.Parent then
            if entry.Character ~= nextChar then
                bindCharacterToEntry(entry, nextChar)
                entry.NeedsRescan = true
                ScheduleReload("RemoteCharacterProp:" .. player.Name, false)
            end
        elseif not nextChar and entry.Character ~= nil then
            clearCharacterFromEntry(entry)
        end
    end))

    table.insert(entry.PlayerConns, player.CharacterRemoving:Connect(function()
        clearCharacterFromEntry(entry)
        if not State.Unloaded then
            ScheduleReload("RemoteCharacterRemoving:" .. player.Name, false)
        end
    end))

    table.insert(entry.PlayerConns, player:GetPropertyChangedSignal("Team"):Connect(function()
        State.LastTeamScan = -1
    end))
    table.insert(entry.PlayerConns, player:GetPropertyChangedSignal("TeamColor"):Connect(function()
        State.LastTeamScan = -1
    end))
    table.insert(entry.PlayerConns, player:GetPropertyChangedSignal("Neutral"):Connect(function()
        State.LastTeamScan = -1
    end))
    table.insert(entry.PlayerConns, player.AttributeChanged:Connect(function()
        State.LastTeamScan = -1
    end))
    table.insert(entry.PlayerConns, player.ChildAdded:Connect(function(ch)
        if ch:IsA("ValueBase") or ch:IsA("Folder") or ch:IsA("Configuration") then
            State.LastTeamScan = -1
        end
    end))
    table.insert(entry.PlayerConns, player.ChildRemoved:Connect(function(ch)
        if ch:IsA("ValueBase") or ch:IsA("Folder") or ch:IsA("Configuration") then
            State.LastTeamScan = -1
        end
    end))

    local initialChar = resolveCharacterForPlayer(player, true)
    if initialChar then
        bindCharacterToEntry(entry, initialChar)
    end
end

local BOT_CONTAINER_NAMES = {
    "Bots", "NPCs", "NPC", "Enemies", "Zombies", "Mobs", "Dummies",
    "Targets", "Units", "Living", "Entities", "Monsters", "AI",
    "Guards", "Soldiers", "Bosses", "Creeps", "Bandits", "Raiders", "Practice", "Rigs",
}

function VisualHelper.hasBotRigStructure(model, fromBotFolder)
    if not model then
        return false
    end
    if model:FindFirstChildOfClass("Humanoid") ~= nil then
        return true
    end
    if (model:GetAttribute("IsBot") == true) or (model:GetAttribute("IsNPC") == true) or (model:GetAttribute("Enemy") == true) then
        return true
    end
    local hasAnimCtrl = model:FindFirstChildOfClass("AnimationController") ~= nil
    local hasHead = model:FindFirstChild("Head") ~= nil
    local hasBody = (model:FindFirstChild("HumanoidRootPart") ~= nil)
        or (model:FindFirstChild("Torso") ~= nil)
        or (model:FindFirstChild("UpperTorso") ~= nil)
    if hasAnimCtrl and (hasHead or hasBody) then
        return true
    end
    if fromBotFolder and hasHead and hasBody then
        return true
    end
    return false
end

local function isModelBotAlive(model)
    if not model or not model.Parent or not model:IsDescendantOf(Workspace) then
        return false
    end
    if not hasInstanceParts(model) then
        return false
    end
    if model:GetAttribute("Alive") == false then
        return false
    end
    local hum = model:FindFirstChildOfClass("Humanoid")
    if hum then
        if hum.MaxHealth > 0 and hum.Health <= 0 then
            local customAlive = (model:GetAttribute("Alive") == true) or (type(model:GetAttribute("Health")) == "number" and model:GetAttribute("Health") > 0)
            return customAlive
        end
        return true
    end
    local hpVal = model:FindFirstChild("Health") or model:FindFirstChild("HP")
    if hpVal and (hpVal:IsA("NumberValue") or hpVal:IsA("IntValue")) and hpVal.Value <= 0 then
        return false
    end
    local hpAttr = model:GetAttribute("Health") or model:GetAttribute("HP")
    if type(hpAttr) == "number" and hpAttr <= 0 then
        return false
    end
    return true
end

local function registerBotEntry(botModel)
    if not botModel or Registry[botModel] or State.Unloaded or VisualHelper.isLocalTargetOrOwned(botModel) then
        return
    end
    local bundle = createRegistryVisualBundle()
    local entry = {
        Key = botModel,
        Player = nil,
        IsBot = true,
        DisplayName = "[BOT] " .. botModel.Name,
        Character = nil,
        Humanoid = nil,
        DiedHookedHumanoid = nil,
        RootPart = nil,
        Head = nil,
        Torso = nil,
        RigParts = {},
        Bones = {},
        TargetCandidates = {},
        BoxLines = bundle.BoxLines,
        TracerLine = bundle.TracerLine,
        HealthBg = bundle.HealthBg,
        HealthFill = bundle.HealthFill,
        Highlight = nil,
        HighlightDirty = false,
        LastHighlightRefresh = 0,
        AlertArrow = bundle.AlertArrow,
        Visuals = bundle,
        NeedsRescan = false,
        LastScanTime = 0,
        LastDeepScan = 0,
        LastTrackedPart = nil,
        LastTrackedPos = nil,
        LastKnownWorldPos = nil,
        EstimatedVel = Vector3.zero,
        FrameVisualCache = nil,
        FrameVisualId = -1,
        PlayerConns = {},
        CharConns = {},
    }
    Registry[botModel] = entry
    bindCharacterToEntry(entry, botModel)
end

local MAX_TRACKED_BOTS = 64

local function syncWorkspaceBots(playerCharSet, forceDeepScan)
    if State.Unloaded then
        return
    end

    local charLookup = playerCharSet or {}
    if not playerCharSet then
        if State.LocalCharacter then
            charLookup[State.LocalCharacter] = true
        end
        if LocalPlayer.Character then
            charLookup[LocalPlayer.Character] = true
        end
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr.Character then
                charLookup[plr.Character] = true
            end
            local existing = Registry[plr]
            if existing and existing.Character then
                charLookup[existing.Character] = true
            end
        end
    end

    local blindNeedsBots = Config.Utilities.TPBlind and not Config.Utilities.TPBlindIgnoreBots
    local botsDisabledEverywhere = Config.Aimbot.IgnoreBots and Config.TriggerBot.IgnoreBots and Config.ESP.IgnoreBots
        and not blindNeedsBots
    if botsDisabledEverywhere then
        local toDrop = {}
        for key, entry in pairs(Registry) do
            if entry.IsBot then
                table.insert(toDrop, key)
            end
        end
        for _, key in ipairs(toDrop) do
            destroyPlayerEntry(key)
        end
    elseif Config.ESP.IgnoreBots then
        for _, entry in pairs(Registry) do
            if entry.IsBot then
                destroyHighlight(entry)
                if entry.Visuals then
                    entry.Visuals:HideAll()
                end
            end
        end
    end

    local cam = State.Camera or Workspace.CurrentCamera
    local camPos = cam and cam.CFrame.Position or nil
    local candidates = {}
    local candidateSeen = {}
    local playerList = Players:GetPlayers()

    local localPurge = {}
    for key, entry in pairs(Registry) do
        if VisualHelper.isLocalTargetOrOwned(key, entry) then
            table.insert(localPurge, key)
        end
    end
    for _, key in ipairs(localPurge) do
        destroyPlayerEntry(key)
    end

    local function considerModel(model, fromBotFolder)
        if model then
            local negT = VisualHelper.botNeg[model]
            if negT and (os.clock() - negT) < 4 then
                return
            end
        end
        if not model or candidateSeen[model] or charLookup[model] or VisualHelper.isLocalTargetOrOwned(model) then
            return
        end
        if not (model:IsA("Model") or model:IsA("BasePart")) then
            return
        end
        if model == Workspace.Terrain or model == cam or model == HighlightContainer then
            return
        end
        local realOwner = model:IsA("Model") and Players:GetPlayerFromCharacter(model) or nil
        if realOwner ~= nil then
            if realOwner ~= LocalPlayer and hasInstanceParts(model) then
                if not Registry[realOwner] then
                    registerPlayerEntry(realOwner)
                end
                local pEntry = Registry[realOwner]
                if pEntry and pEntry.Character ~= model then
                    bindCharacterToEntry(pEntry, model)
                end
            end
            charLookup[model] = true
            return
        end
        if isCandidateModelForPlayer(model, LocalPlayer) then
            charLookup[model] = true
            return
        end
        for _, plr in ipairs(playerList) do
            if plr ~= LocalPlayer and isCandidateModelForPlayer(model, plr) then
                if not Registry[plr] then
                    registerPlayerEntry(plr)
                end
                local pEntry = Registry[plr]
                if pEntry and pEntry.Character ~= model then
                    bindCharacterToEntry(pEntry, model)
                end
                charLookup[model] = true
                return
            end
        end
        if botsDisabledEverywhere then
            return
        end
        if not VisualHelper.hasBotRigStructure(model, fromBotFolder) then
            VisualHelper.botNeg[model] = os.clock()
            return
        end
        if not isModelBotAlive(model) then
            VisualHelper.botNeg[model] = os.clock()
            return
        end
        candidateSeen[model] = true
        local root = model:FindFirstChild("HumanoidRootPart") or (model:IsA("Model") and model.PrimaryPart) or model:FindFirstChildWhichIsA("BasePart")
        local dist = (camPos and root and isFiniteVector3(root.Position)) and (root.Position - camPos).Magnitude or 999
        table.insert(candidates, { Model = model, Dist = dist })
    end

    local function scanBotFolder(folder, depth)
        if not folder or depth > 3 then
            return
        end
        for _, child in ipairs(folder:GetChildren()) do
            if child:IsA("Folder") and #child:GetChildren() <= 250 then
                scanBotFolder(child, depth + 1)
            else
                considerModel(child, true)
            end
        end
    end

    for _, folderName in ipairs(BOT_CONTAINER_NAMES) do
        local folder = Workspace:FindFirstChild(folderName)
        if folder then
            scanBotFolder(folder, 1)
        end
    end

    for _, child in ipairs(Workspace:GetChildren()) do
        if child:IsA("Model") then
            considerModel(child, false)
        end
    end

    -- Periodic full Workspace Humanoid/Rig scan ensures bots inside any nested map folder load without aiming at them first
    local now = os.clock()
    if not botsDisabledEverywhere then
        -- Event-fed hints + time-sliced background scan replace the old synchronous Workspace:GetDescendants() pass
        local shouldDeepBotScan = (forceDeepScan == true) or (State.ReloadCount <= 2) or ((now - (State.LastDeepBotScan or 0)) >= 15.0)
        if shouldDeepBotScan then
            State.LastDeepBotScan = now
            VisualHelper.startBotHintScan()
        end
        local hints = VisualHelper.botHints
        for hintModel in pairs(hints) do
            if hintModel.Parent == nil then
                hints[hintModel] = nil
            else
                considerModel(hintModel, false)
            end
        end
        -- Keep already-registered bots fresh
        for key, entry in pairs(Registry) do
            if entry.IsBot and typeof(key) == "Instance" and key.Parent and isModelBotAlive(key) then
                considerModel(key, true)
            end
        end
    end

    if botsDisabledEverywhere then
        return
    end

    if #candidates > MAX_TRACKED_BOTS then
        table.sort(candidates, function(a, b)
            return a.Dist < b.Dist
        end)
    end

    local activeBotSet = {}
    local limit = math.min(#candidates, MAX_TRACKED_BOTS)
    for i = 1, limit do
        local model = candidates[i].Model
        activeBotSet[model] = true
        local entry = Registry[model]
        if not entry then
            registerBotEntry(model)
        else
            if not entry.Visuals or not entry.Visuals:IsGuiAlive() then
                if entry.Visuals then
                    entry.Visuals:Destroy()
                end
                local rebuilt = createRegistryVisualBundle()
                entry.Visuals = rebuilt
                entry.BoxLines = rebuilt.BoxLines
                entry.TracerLine = rebuilt.TracerLine
                entry.HealthBg = rebuilt.HealthBg
                entry.HealthFill = rebuilt.HealthFill
                entry.AlertArrow = rebuilt.AlertArrow
            end
            if entry.Character ~= model then
                bindCharacterToEntry(entry, model)
            elseif entry.NeedsRescan then
                entry.NeedsRescan = false
                cacheCharacterParts(entry, model)
                attachRemoteHumanoidDeath(entry)
            end
        end
    end

    local staleBots = {}
    for key, entry in pairs(Registry) do
        if entry.IsBot and not activeBotSet[key] then
            table.insert(staleBots, key)
        end
    end
    for _, key in ipairs(staleBots) do
        destroyPlayerEntry(key)
    end
end

local releaseTriggerFire = function() end

local function clearLocalCharacterState()
    State.LocalCharacter = nil
    State.LocalHumanoid = nil
    State.LocalRootPart = nil
    State.LocalAlive = false
    State.LastLocalPos = nil
    State.OriginalWalkSpeed = nil
    State.WalkSpeedClamped = false
    State.WalkSpeedClampStrikes = 0
    State.LastSpeedWrite = 0
    State.LastWrittenWalkSpeed = nil
    State.OriginalJump = nil
    State.BHopMomentum = 0
    State.JumpButtonHeld = false
    State.JumpTouchInput = nil
    State.LastGroundedTime = 0
    State.HookedJumpButton = nil
    clearTable(State.SavedNoclipParts)
    clearTable(State.NoclipParts)
    State.GodHum = nil
    State.GodLastSafe = nil
    clearTable(State.GodTouchParts)
    State.BlindKey = nil
    State.BlindRotateHum = nil
    State.BlindLastLook = nil
    clearTable(State.BlindSaved)
    State.GodVoidTick = 0
    State.CurrentAimTarget = nil
    State.CurrentAimPart = nil
    State.CurrentAimPredictedPos = nil
    State.TriggerTarget = nil
    State.TriggerAcquireTime = 0
    State.TriggerToolRef = nil
    releaseTriggerFire()

    for _, c in ipairs(State.LocalConns) do
        pcall(function()
            c:Disconnect()
        end)
    end
    clearTable(State.LocalConns)
end

local function bindLocalCharacter(character)
    clearLocalCharacterState()
    if VisualHelper.invalidateAllCaches then
        VisualHelper.invalidateAllCaches()
    end
    if not character or State.Unloaded then
        return
    end

    State.LocalCharacter = character
    State.Camera = Workspace.CurrentCamera
    local purgeLocal = {}
    for key, entry in pairs(Registry) do
        if VisualHelper.isLocalTargetOrOwned(key, entry) then
            table.insert(purgeLocal, key)
        end
    end
    for _, key in ipairs(purgeLocal) do
        destroyPlayerEntry(key)
    end
    State.LocalHumanoid = character:FindFirstChildOfClass("Humanoid")
    State.LocalRootPart = character:FindFirstChild("HumanoidRootPart")
        or character.PrimaryPart
        or (character:IsA("BasePart") and character or character:FindFirstChildWhichIsA("BasePart", true))
    State.LocalAlive = true
    if State.LocalRootPart and State.LocalRootPart.Parent then
        State.LastLocalPos = State.LocalRootPart.Position
    end

    for _, desc in ipairs(character:GetDescendants()) do
        if desc:IsA("BasePart") then
            State.NoclipParts[desc] = true
        end
    end

    local function attachHumanoidDeath(hum)
        State.LocalHumanoid = hum
        State.LocalAlive = (hum.MaxHealth <= 0) or (hum.Health > 0)
        table.insert(State.LocalConns, hum.Died:Connect(function()
            State.LocalAlive = false
            State.CurrentAimTarget = nil
            releaseTriggerFire()
            ScheduleReload("LocalPlayerDied", false)
        end))
        table.insert(State.LocalConns, hum:GetPropertyChangedSignal("Jump"):Connect(function()
            if hum.Jump and not State.ApplyingJumpImpulse and type(State.OnHumanoidJumpChanged) == "function" then
                pcall(State.OnHumanoidJumpChanged, hum)
            end
        end))
        table.insert(State.LocalConns, hum.StateChanged:Connect(function(_, newState)
            if newState == Enum.HumanoidStateType.Jumping and not State.ApplyingJumpImpulse then
                local now = os.clock()
                if (now - (State.LastJumpTime or 0)) >= 0.12 then
                    State.LastJumpTime = now
                end
            end
        end))
    end

    if State.LocalHumanoid then
        attachHumanoidDeath(State.LocalHumanoid)
    end
    table.insert(State.LocalConns, character.DescendantAdded:Connect(function(desc)
        if not State.Unloaded and desc:IsA("BasePart") then
            State.NoclipParts[desc] = true
        end
    end))
    table.insert(State.LocalConns, character.DescendantRemoving:Connect(function(desc)
        State.NoclipParts[desc] = nil
        State.SavedNoclipParts[desc] = nil
    end))
    table.insert(State.LocalConns, character.ChildAdded:Connect(function(child)
        if State.Unloaded then return end
        if child:IsA("Humanoid") then
            if State.LocalHumanoid ~= child then
                attachHumanoidDeath(child)
                if type(State.OnLocalCharacterBound) == "function" then
                    pcall(State.OnLocalCharacterBound, character)
                end
                ScheduleReload("LocalHumanoidReady", false)
            end
        elseif child.Name == "HumanoidRootPart" and child:IsA("BasePart") then
            State.LocalRootPart = child
        elseif (not State.LocalRootPart or not State.LocalRootPart.Parent) and child:IsA("BasePart") then
            State.LocalRootPart = child
        end
    end))

    table.insert(State.LocalConns, character.AncestryChanged:Connect(function(_, newParent)
        if not newParent and not State.Unloaded then
            clearLocalCharacterState()
            ScheduleReload("LocalCharacterRemoved", false)
        end
    end))

    if type(State.OnLocalCharacterBound) == "function" then
        pcall(State.OnLocalCharacterBound, character)
    end
end

-- Full Reload & 1s Reconciliation: refreshes characters, parts, team detection, and healed visuals
ReloadAllSystems = function(reason, hardReset, soft)
    if State.Unloaded then
        return
    end

    State.ReloadCount = State.ReloadCount + 1
    State.LastReloadReason = reason or "Event"
    State.Camera = Workspace.CurrentCamera
    if not soft then
        State.LastTeamScan = -1
        if VisualHelper.invalidateAllCaches then
            VisualHelper.invalidateAllCaches()
        end
    end

    if not OverlayGui.Parent then
        OverlayGui.Parent = getSafeGuiParent()
    end
    OverlayGui.Enabled = true
    if not HighlightContainer.Parent then
        local okHL = pcall(function()
            HighlightContainer.Parent = getHighlightParent()
        end)
        if not okHL or not HighlightContainer.Parent then
            HighlightContainer.Parent = OverlayGui
        end
    end

    if hardReset then
        State.CurrentAimTarget = nil
        local existing = {}
        for player in pairs(Registry) do
            table.insert(existing, player)
        end
        for _, player in ipairs(existing) do
            destroyPlayerEntry(player)
        end
        clearTable(Registry)

        for _, hl in ipairs(HighlightContainer:GetChildren()) do
            pcall(function()
                hl:Destroy()
            end)
        end
    end

    -- Re-bind LocalPlayer character & humanoid
    local liveLocalChar = LocalPlayer.Character
    if liveLocalChar and liveLocalChar.Parent then
        if State.LocalCharacter ~= liveLocalChar then
            bindLocalCharacter(liveLocalChar)
        else
            State.LocalHumanoid = liveLocalChar:FindFirstChildOfClass("Humanoid") or State.LocalHumanoid
            State.LocalRootPart = liveLocalChar:FindFirstChild("HumanoidRootPart")
                or liveLocalChar.PrimaryPart
                or State.LocalRootPart
                or (liveLocalChar:IsA("BasePart") and liveLocalChar or liveLocalChar:FindFirstChildWhichIsA("BasePart", true))
            if State.LocalHumanoid then
                State.LocalAlive = (State.LocalHumanoid.MaxHealth <= 0) or (State.LocalHumanoid.Health > 0)
            else
                State.LocalAlive = (State.LocalRootPart ~= nil and State.LocalRootPart.Parent ~= nil)
            end
        end
    end

    -- Reconcile every active player in Players:GetPlayers() (pcall-guarded per player so none are skipped)
    local seen = {}
    local missingPlayers = {}
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LocalPlayer then
            seen[player] = true
            pcall(function()
                local entry = Registry[player]
                if not entry then
                    registerPlayerEntry(player)
                    entry = Registry[player]
                end
                if entry then
                    if not entry.Visuals or not entry.Visuals:IsGuiAlive() then
                        if entry.Visuals then
                            entry.Visuals:Destroy()
                        end
                        local rebuilt = createRegistryVisualBundle()
                        entry.Visuals = rebuilt
                        entry.BoxLines = rebuilt.BoxLines
                        entry.TracerLine = rebuilt.TracerLine
                        entry.HealthBg = rebuilt.HealthBg
                        entry.HealthFill = rebuilt.HealthFill
                        entry.AlertArrow = rebuilt.AlertArrow
                    end

                    local liveChar = resolveCharacterForPlayer(player, true)
                    if liveChar and liveChar.Parent then
                        if entry.Character ~= liveChar then
                            bindCharacterToEntry(entry, liveChar)
                        elseif entry.NeedsRescan
                            or (not entry.RootPart)
                            or (not entry.RootPart.Parent)
                            or (entry.LastChildCount ~= #liveChar:GetChildren())
                        then
                            entry.NeedsRescan = false
                            cacheCharacterParts(entry, liveChar)
                            attachRemoteHumanoidDeath(entry)
                        end
                    else
                        if entry.Character ~= nil then
                            clearCharacterFromEntry(entry)
                        end
                        table.insert(missingPlayers, player)
                    end
                end
            end)
        end
    end

    if #missingPlayers > 0 then
        local recovered = deepWorkspaceScanForMissingPlayers(missingPlayers)
        for player, liveChar in pairs(recovered) do
            local entry = Registry[player]
            if entry and liveChar and liveChar.Parent then
                bindCharacterToEntry(entry, liveChar)
            end
        end
    end

    -- Clean up any player who left (preserve bot entries until syncWorkspaceBots reconciles them)
    local toRemove = {}
    local playerCharSet = {}
    if State.LocalCharacter then
        playerCharSet[State.LocalCharacter] = true
    end
    if LocalPlayer.Character then
        playerCharSet[LocalPlayer.Character] = true
    end
    for key, entry in pairs(Registry) do
        if key == LocalPlayer or VisualHelper.isLocalTargetOrOwned(key, entry) then
            table.insert(toRemove, key)
        elseif entry.IsBot then
            if entry.Character then
                playerCharSet[entry.Character] = false
            end
        else
            if not seen[key] then
                table.insert(toRemove, key)
            elseif entry.Character then
                playerCharSet[entry.Character] = true
            end
        end
    end
    for _, key in ipairs(toRemove) do
        destroyPlayerEntry(key)
    end

    if not soft then
        syncWorkspaceBots(playerCharSet, hardReset == true)
        if type(State.OnSystemsReloaded) == "function" then
            pcall(State.OnSystemsReloaded)
        end
    end
end

ScheduleReload = function(reason, hardReset)
    if State.Unloaded then
        return
    end
    State.ReloadToken = State.ReloadToken + 1
    local myToken = State.ReloadToken
    State.LastReloadReason = reason or "Event"

    task.delay(0.06, function()
        if not State.Unloaded and State.ReloadToken == myToken then
            ReloadAllSystems(reason, hardReset == true)
        end
    end)
end

-- Event-fed hints (replace repeated whole-Workspace scans)
addConnection(Workspace.DescendantAdded:Connect(function(desc)
    if not State.Unloaded then
        VisualHelper.classifyHintInstance(desc, false)
    end
end))
if CoreGui then
    pcall(function()
        addConnection(CoreGui.DescendantAdded:Connect(function(desc)
            if desc.ClassName == "Highlight" then
                VisualHelper.extHighlights[desc] = true
            end
        end))
    end)
    VisualHelper.startCoreGuiHighlightScan()
end

addConnection(Players.PlayerAdded:Connect(function(player)
    if player == LocalPlayer then
        return
    end
    if not State.Unloaded then
        State.LastTeamScan = -1
        pcall(registerPlayerEntry, player)
        ScheduleReload("PlayerAdded:" .. player.Name, false)
    end
end))

addConnection(Players.PlayerRemoving:Connect(function(player)
    State.LastTeamScan = -1
    pcall(destroyPlayerEntry, player)
    if not State.Unloaded then
        ScheduleReload("PlayerRemoving:" .. player.Name, false)
    end
end))

-- Immediately register every player already connected at script injection time
for _, existingPlayer in ipairs(Players:GetPlayers()) do
    if existingPlayer ~= LocalPlayer then
        pcall(registerPlayerEntry, existingPlayer)
    end
end

addConnection(LocalPlayer:GetPropertyChangedSignal("Team"):Connect(function()
    State.LastTeamScan = -1
end))

addConnection(LocalPlayer:GetPropertyChangedSignal("TeamColor"):Connect(function()
    State.LastTeamScan = -1
end))

addConnection(LocalPlayer:GetPropertyChangedSignal("Neutral"):Connect(function()
    State.LastTeamScan = -1
end))

addConnection(LocalPlayer.AttributeChanged:Connect(function()
    State.LastTeamScan = -1
end))

addConnection(LocalPlayer.ChildAdded:Connect(function(ch)
    if ch:IsA("ValueBase") or ch:IsA("Folder") or ch:IsA("Configuration") then
        State.LastTeamScan = -1
    end
end))

addConnection(LocalPlayer.ChildRemoved:Connect(function(ch)
    if ch:IsA("ValueBase") or ch:IsA("Folder") or ch:IsA("Configuration") then
        State.LastTeamScan = -1
    end
end))

if Teams then
    addConnection(Teams.ChildAdded:Connect(function()
        State.LastTeamScan = -1
    end))
    addConnection(Teams.ChildRemoved:Connect(function()
        State.LastTeamScan = -1
    end))
end

addConnection(LocalPlayer.CharacterAdded:Connect(function(char)
    if not State.Unloaded then
        State.LastTeamScan = -1
        bindLocalCharacter(char)
        ScheduleReload("LocalPlayerRespawned", false)
    end
end))

addConnection(LocalPlayer.CharacterRemoving:Connect(function()
    clearLocalCharacterState()
    if not State.Unloaded then
        ScheduleReload("LocalCharacterRemoving", false)
    end
end))

if LocalPlayer.Character then
    bindLocalCharacter(LocalPlayer.Character)
end
ReloadAllSystems("InitialBootstrap", false)

local function runPeriodicSafetySync()
    -- SOFT reload: keeps every derived cache (visibility / team / aim-part) and skips the workspace + utilities re-sync.
    -- The old hard version dropped all caches every few seconds, so every target re-ran its raycasts + team lookups in the
    -- same frame, which was the periodic hitch.
    local prof = VisualHelper.profOn()
    local t0 = prof and os.clock() or 0
    ReloadAllSystems("PeriodicSync", false, true)
    if prof then
        VisualHelper.profAdd("Sync", (os.clock() - t0) * 1000)
    end
end

-- ============================================================================
-- [SECTION 5] FFA-SAFE TEAM RESOLVER, SHARED ELIGIBILITY & VISIBILITY PIPELINE
-- ============================================================================
VisualHelper.CollectionService = tryGetService("CollectionService")
VisualHelper.ReplicatedStorage = tryGetService("ReplicatedStorage")

local NON_COMBAT_TEAM_NAMES = {
    lobby = true,
    spectator = true,
    spectators = true,
    spectating = true,
    spectate = true,
    choosing = true,
    selecting = true,
    afk = true,
    waiting = true,
    ["waiting room"] = true,
    intermission = true,
    menu = true,
    queue = true,
    loading = true,
    dead = true,
    ffa = true,
    ["free for all"] = true,
    ["free-for-all"] = true,
    neutral = true,
    unassigned = true,
    ["no team"] = true,
    noteam = true,
    solo = true,
    none = true,
    default = true,
    safezone = true,
    peaceful = true,
    hub = true,
    ["-1"] = true,
    ["false"] = true,
    ["nil"] = true,
    ["null"] = true,
    ["n/a"] = true,
    na = true,
    undefined = true,
    unknown = true,
    [""] = true,
}

VisualHelper.SingleTeamNames = {
    player = true,
    players = true,
    participant = true,
    participants = true,
    contestant = true,
    contestants = true,
    spawned = true,
    spawn = true,
    active = true,
    match = true,
    game = true,
    everyone = true,
    all = true,
    playing = true,
    alive = true,
    ingame = true,
    ["in-game"] = true,
    ghost = true,
}

local NEUTRAL_BRICK_COLORS = {
    ["White"] = true,
    ["Medium stone grey"] = true,
    ["Institutional white"] = true,
    ["Light stone grey"] = true,
    ["Dark stone grey"] = true,
    ["Grey"] = true,
    ["Silver"] = true,
}

local TEAM_ATTR_KEYS = {
    "Team", "TeamId", "TeamID", "TeamName", "TeamColor",
    "CurrentTeam", "AssignedTeam", "MatchTeam", "TeamIndex", "TeamNumber",
    "TeamNum", "TeamTag", "Team_Id", "TeamLetter", "TeamKey", "TeamCode",
    "TeamSlot", "PlayerTeam", "GameTeam", "RoundTeam", "PvpTeam", "CharTeam",
    "AllyTeam", "team", "teamId", "team_id", "Side", "SideId", "CurrentSide", "MatchSide",
    "Faction", "Squad", "SquadId", "SquadName", "Party", "PartyId", "PartyID",
    "Allegiance", "Alliance", "Clan", "Crew", "Gang", "Guild", "Tribe",
    "Nation", "Division", "Role", "Group", "GroupId", "GroupName",
    "faction", "squad", "side", "role", "party", "clan", "crew", "gang",
}

local TEAM_VALUE_CHILD_NAMES = {
    "Team", "TeamValue", "TeamName", "TeamId", "TeamID",
    "CurrentTeam", "AssignedTeam", "TeamColor", "TeamIndex", "TeamNumber",
    "TeamNum", "TeamLetter", "TeamKey", "TeamSlot", "Side", "SideId",
    "Faction", "Squad", "SquadId", "Party", "PartyId", "Clan", "Crew", "Role", "Group", "GroupId",
}

VisualHelper.SquadOnlyKeys = {
    squad = true, squadid = true, squadname = true, squadnum = true,
    party = true, partyid = true, partyname = true,
    clan = true, crew = true, gang = true, guild = true,
}

VisualHelper.TeamKeyExclusions = {
    "teamkill", "teamdamage", "teamswitch", "teamsize", "teamcount", "teammate",
    "teamlock", "teamauto", "teamchat", "steam", "partysize", "squadsize",
    "partyinvite", "squadinvite", "canjoin", "friendlyfire", "kills", "deaths",
    "score", "xp", "cash", "money", "coin", "level", "health", "hp", "cooldown",
}

function VisualHelper.isTeamKeyName(keyName)
    if type(keyName) ~= "string" or keyName == "" then
        return false, false
    end
    local kl = string.lower(keyName)
    for _, bad in ipairs(VisualHelper.TeamKeyExclusions) do
        if string.find(kl, bad, 1, true) then
            return false, false
        end
    end
    local isSquad = (VisualHelper.SquadOnlyKeys[kl] == true)
        or (string.find(kl, "squad", 1, true) ~= nil)
        or (string.find(kl, "party", 1, true) ~= nil)
        or (string.find(kl, "clan", 1, true) ~= nil)
        or (string.find(kl, "crew", 1, true) ~= nil)
        or (string.find(kl, "gang", 1, true) ~= nil)
        or (string.find(kl, "guild", 1, true) ~= nil)
    if string.find(kl, "team", 1, true)
        or string.find(kl, "faction", 1, true)
        or string.find(kl, "alliance", 1, true)
        or string.find(kl, "allegiance", 1, true)
        or string.find(kl, "division", 1, true)
        or kl == "side" or kl == "sideid" or kl == "currentside" or kl == "matchside"
        or kl == "group" or kl == "groupid" or kl == "groupname"
        or isSquad
    then
        return true, isSquad
    end
    return false, false
end

function VisualHelper.stripTeamPrefix(tagStr)
    if type(tagStr) ~= "string" then
        return nil
    end
    local s = string.gsub(tagStr, "^[a-z0-9]+:", "")
    s = string.gsub(s, "^team[%s_%-%.:#]*", "")
    s = string.gsub(s, "^%s*(.-)%s*$", "%1")
    return (s ~= "") and s or nil
end

local function isCombatTeam(teamObj)
    if not teamObj then
        return false
    end
    local lowerName = string.lower(string.gsub(teamObj.Name, "^%s*(.-)%s*$", "%1"))
    if NON_COMBAT_TEAM_NAMES[lowerName] then
        return false
    end
    if State.SingleTeamNonCombatActive and VisualHelper.SingleTeamNames[lowerName] then
        return false
    end
    return true
end

local function isCombatBrickColor(bc)
    if typeof(bc) ~= "BrickColor" then
        return false
    end
    return not NEUTRAL_BRICK_COLORS[bc.Name]
end

local function normalizeTeamTag(val, isSquadKey)
    if val == nil or typeof(val) == "boolean" then
        return nil
    end
    if typeof(val) == "Instance" then
        if val:IsA("Team") then
            if isCombatTeam(val) then
                return "team:" .. string.lower(val.Name)
            end
            return nil
        end
        local nm = string.lower(string.gsub(val.Name, "^%s*(.-)%s*$", "%1"))
        if NON_COMBAT_TEAM_NAMES[nm] then
            return nil
        end
        return "inst:" .. nm
    end
    if typeof(val) == "BrickColor" then
        if isCombatBrickColor(val) then
            return "bc:" .. string.lower(val.Name)
        end
        return nil
    end
    if typeof(val) == "Color3" then
        local okBc, bc = pcall(BrickColor.new, val)
        if okBc and typeof(bc) == "BrickColor" and NEUTRAL_BRICK_COLORS[bc.Name] then
            return nil
        end
        return string.format("c3:%d,%d,%d", math.round(val.R * 255), math.round(val.G * 255), math.round(val.B * 255))
    end
    local trimmed = string.gsub(tostring(val), "^%s*(.-)%s*$", "%1")
    local key = string.lower(trimmed)
    if NON_COMBAT_TEAM_NAMES[key] then
        return nil
    end
    if key == "0" and (isSquadKey or State.TeamZeroIsNeutral) then
        return nil
    end
    return key
end

local function readTeamTagFromContainer(inst)
    if not inst then
        return nil, false
    end
    -- Pass 1: Explicit primary Team keys across Attributes & ValueBases
    for i = 1, 30 do
        local attrKey = TEAM_ATTR_KEYS[i]
        if attrKey then
            local norm = normalizeTeamTag(inst:GetAttribute(attrKey), false)
            if norm ~= nil then
                return norm, false
            end
        end
    end
    for i = 1, 16 do
        local childName = TEAM_VALUE_CHILD_NAMES[i]
        if childName then
            local child = inst:FindFirstChild(childName)
            if child and child:IsA("ValueBase") then
                local okVal, v = pcall(function()
                    return child.Value
                end)
                if okVal then
                    local norm = normalizeTeamTag(v, false)
                    if norm ~= nil then
                        return norm, false
                    end
                end
            end
        end
    end
    -- Pass 2: Dynamic Attribute & ValueBase scan for custom game team keys (e.g. RoundTeam, TeamLetter, PvPTeam)
    local okAttrs, attrs = pcall(function()
        return inst:GetAttributes()
    end)
    if okAttrs and type(attrs) == "table" then
        local fallbackTag = nil
        for k, v in pairs(attrs) do
            local isKey, isSquad = VisualHelper.isTeamKeyName(k)
            if isKey then
                local norm = normalizeTeamTag(v, isSquad)
                if norm ~= nil then
                    if not isSquad then
                        return norm, false
                    elseif not fallbackTag then
                        fallbackTag = norm
                    end
                end
            end
        end
        if fallbackTag then
            return fallbackTag, true
        end
    end
    for _, child in ipairs(inst:GetChildren()) do
        if child:IsA("ValueBase") then
            local isKey, isSquad = VisualHelper.isTeamKeyName(child.Name)
            if isKey then
                local okVal, v = pcall(function()
                    return child.Value
                end)
                if okVal then
                    local norm = normalizeTeamTag(v, isSquad)
                    if norm ~= nil then
                        return norm, isSquad
                    end
                end
            end
        end
    end
    -- Pass 3: Secondary priority Faction / Squad / Party / Clan / Role keys
    for i = 31, #TEAM_ATTR_KEYS do
        local k = TEAM_ATTR_KEYS[i]
        local _, isSquad = VisualHelper.isTeamKeyName(k)
        local norm = normalizeTeamTag(inst:GetAttribute(k), isSquad)
        if norm ~= nil then
            return norm, isSquad
        end
    end
    for i = 17, #TEAM_VALUE_CHILD_NAMES do
        local k = TEAM_VALUE_CHILD_NAMES[i]
        local child = inst:FindFirstChild(k)
        if child and child:IsA("ValueBase") then
            local okVal, v = pcall(function()
                return child.Value
            end)
            if okVal then
                local _, isSquad = VisualHelper.isTeamKeyName(k)
                local norm = normalizeTeamTag(v, isSquad)
                if norm ~= nil then
                    return norm, isSquad
                end
            end
        end
    end
    return nil, false
end

VisualHelper.IgnoredPlayerContainers = {
    playergui = true,
    playerscripts = true,
    backpack = true,
    startergear = true,
    starterpack = true,
}

local function readCustomTeamTag(player, character)
    if player and State.ExternalPlayerTeams and State.ExternalPlayerTeams[player] then
        return State.ExternalPlayerTeams[player], false
    end
    if character and State.ExternalCharTeams and State.ExternalCharTeams[character] then
        return State.ExternalCharTeams[character], false
    end

    local squadFallback = nil
    if player then
        local directTag, isSq = readTeamTagFromContainer(player)
        if directTag ~= nil then
            if not isSq then
                return directTag, false
            end
            squadFallback = directTag
        end
        for _, child in ipairs(player:GetChildren()) do
            if (child:IsA("Folder") or child:IsA("Configuration") or child:IsA("Model"))
                and not VisualHelper.IgnoredPlayerContainers[string.lower(child.Name)]
            then
                local subTag, subSq = readTeamTagFromContainer(child)
                if subTag ~= nil then
                    if not subSq then
                        return subTag, false
                    elseif not squadFallback then
                        squadFallback = subTag
                    end
                end
                for _, grand in ipairs(child:GetChildren()) do
                    if grand:IsA("Folder") or grand:IsA("Configuration") then
                        local gTag, gSq = readTeamTagFromContainer(grand)
                        if gTag ~= nil then
                            if not gSq then
                                return gTag, false
                            elseif not squadFallback then
                                squadFallback = gTag
                            end
                        end
                    end
                end
            end
        end
    end

    if character then
        local charTag, cSq = readTeamTagFromContainer(character)
        if charTag ~= nil then
            if not cSq then
                return charTag, false
            elseif not squadFallback then
                squadFallback = charTag
            end
        end
        local hum = character:FindFirstChildOfClass("Humanoid")
        if hum then
            local humTag, hSq = readTeamTagFromContainer(hum)
            if humTag ~= nil then
                if not hSq then
                    return humTag, false
                elseif not squadFallback then
                    squadFallback = humTag
                end
            end
        end
        for _, child in ipairs(character:GetChildren()) do
            if child:IsA("Folder") or child:IsA("Configuration") then
                local cfTag, cfSq = readTeamTagFromContainer(child)
                if cfTag ~= nil then
                    if not cfSq then
                        return cfTag, false
                    elseif not squadFallback then
                        squadFallback = cfTag
                    end
                end
            end
        end
    end

    if player and State.CollectionTeamTags and State.CollectionTeamTags[player] then
        return State.CollectionTeamTags[player], false
    end
    if character and State.CollectionTeamTags and State.CollectionTeamTags[character] then
        return State.CollectionTeamTags[character], false
    end

    return squadFallback, (squadFallback ~= nil)
end

VisualHelper.GenericWorkspaceFolders = {
    players = true, characters = true, entities = true, activeplayers = true,
    rigs = true, gameplayers = true, living = true, bots = true, npcs = true,
    npc = true, enemies = true, zombies = true, mobs = true, dummies = true,
    targets = true, units = true, monsters = true, ai = true, workspace = true,
    map = true, maps = true, arena = true, spawns = true, temp = true,
    misc = true, workspaceplayers = true, models = true, guards = true,
    soldiers = true, bosses = true, creeps = true, bandits = true,
    raiders = true, practice = true, teams = true, active = true,
    alive = true, dead = true, runners = true, fighters = true, combatants = true,
}

function VisualHelper.readWorkspaceFolderTag(character)
    if not character or not character.Parent or character.Parent == Workspace then
        return nil, nil
    end
    local cur = character.Parent
    for _ = 1, 4 do
        if not cur or cur == Workspace then
            break
        end
        if cur:IsA("Folder") or cur:IsA("Model") then
            local lname = string.lower(string.gsub(cur.Name, "^%s*(.-)%s*$", "%1"))
            if not NON_COMBAT_TEAM_NAMES[lname] and not VisualHelper.GenericWorkspaceFolders[lname] then
                return "fld:" .. lname, cur.Parent
            end
        end
        cur = cur.Parent
    end
    return nil, nil
end

function VisualHelper.scanTeamRegistryFolders(allPlrs)
    clearTable(State.ExternalPlayerTeams)
    clearTable(State.ExternalCharTeams)

    local plrByName = {}
    local plrById = {}
    for _, plr in ipairs(allPlrs) do
        plrByName[string.lower(plr.Name)] = plr
        plrById[tostring(plr.UserId)] = plr
    end

    local registryNames = {
        teams = true, teamdata = true, gameteams = true, squads = true,
        factions = true, parties = true, teamlist = true, matchteams = true,
    }
    local roots = {}
    local function collectRoots(container, depth)
        if not container or depth > 2 then
            return
        end
        for _, child in ipairs(container:GetChildren()) do
            if child:IsA("Folder") or child:IsA("Model") or child:IsA("Configuration") then
                local ln = string.lower(child.Name)
                if registryNames[ln] then
                    table.insert(roots, child)
                elseif depth < 2 and (ln == "gamedata" or ln == "match" or ln == "game" or ln == "round" or ln == "data" or ln == "serverdata") then
                    collectRoots(child, depth + 1)
                end
            end
        end
    end
    if VisualHelper.ReplicatedStorage then
        pcall(collectRoots, VisualHelper.ReplicatedStorage, 1)
    end
    if Workspace then
        pcall(collectRoots, Workspace, 1)
    end

    for _, rootFolder in ipairs(roots) do
        for _, teamEntry in ipairs(rootFolder:GetChildren()) do
            if teamEntry:IsA("Folder") or teamEntry:IsA("Model") or teamEntry:IsA("Configuration") or teamEntry:IsA("Team") then
                local tName = string.lower(string.gsub(teamEntry.Name, "^%s*(.-)%s*$", "%1"))
                if not NON_COMBAT_TEAM_NAMES[tName] then
                    local tag = "ext:" .. tName
                    for _, item in ipairs(teamEntry:GetDescendants()) do
                        if item:IsA("ObjectValue") then
                            local v = item.Value
                            if typeof(v) == "Instance" then
                                if v:IsA("Player") then
                                    State.ExternalPlayerTeams[v] = State.ExternalPlayerTeams[v] or tag
                                elseif v:IsA("Model") then
                                    local owner = Players:GetPlayerFromCharacter(v)
                                    if owner then
                                        State.ExternalPlayerTeams[owner] = State.ExternalPlayerTeams[owner] or tag
                                    else
                                        State.ExternalCharTeams[v] = State.ExternalCharTeams[v] or tag
                                    end
                                end
                            end
                        else
                            local nm = string.lower(item.Name)
                            local matchedPlr = plrByName[nm] or plrById[nm]
                            if matchedPlr then
                                State.ExternalPlayerTeams[matchedPlr] = State.ExternalPlayerTeams[matchedPlr] or tag
                            elseif item:IsA("StringValue") and item.Value ~= "" then
                                local sv = string.lower(item.Value)
                                local pVal = plrByName[sv] or plrById[sv]
                                if pVal then
                                    State.ExternalPlayerTeams[pVal] = State.ExternalPlayerTeams[pVal] or tag
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end

function VisualHelper.scanCollectionTeamTags(allPlrs)
    clearTable(State.CollectionTeamTags)
    local cs = VisualHelper.CollectionService
    if not cs then
        return
    end

    local ignoredTags = {
        player = true, character = true, humanoid = true, alive = true, dead = true,
        ragdoll = true, r6 = true, r15 = true, npc = true, bot = true, enemy = true,
        streaming = true, grounded = true, airborne = true, crouching = true,
        sprinting = true, climbing = true, swimming = true, idle = true, moving = true,
        spawned = true, invincible = true, safe = true, lobby = true, spectator = true,
    }

    local playerTagsMap = {}
    local tagFreq = {}
    local explicitTeamTags = {}

    for _, plr in ipairs(allPlrs) do
        local list = {}
        local seenTag = {}
        local function gatherTags(inst)
            if not inst then return end
            local ok, tags = pcall(function()
                return cs:GetTags(inst)
            end)
            if ok and type(tags) == "table" then
                for _, rawTag in ipairs(tags) do
                    local tl = string.lower(string.gsub(tostring(rawTag), "^%s*(.-)%s*$", "%1"))
                    if tl ~= "" and not ignoredTags[tl] and not NON_COMBAT_TEAM_NAMES[tl] and not seenTag[tl] then
                        seenTag[tl] = true
                        table.insert(list, tl)
                        tagFreq[tl] = (tagFreq[tl] or 0) + 1
                        if string.find(tl, "team", 1, true)
                            or string.find(tl, "squad", 1, true)
                            or string.find(tl, "faction", 1, true)
                            or string.find(tl, "party", 1, true)
                            or string.find(tl, "side", 1, true)
                            or tl == "red" or tl == "blue" or tl == "green" or tl == "yellow"
                            or tl == "alpha" or tl == "bravo" or tl == "charlie" or tl == "delta"
                        then
                            explicitTeamTags[tl] = true
                        end
                    end
                end
            end
        end
        gatherTags(plr)
        local entry = Registry[plr]
        local char = (entry and entry.Character) or plr.Character
        gatherTags(char)
        playerTagsMap[plr] = list
    end

    -- First prefer explicit team tags
    for plr, tags in pairs(playerTagsMap) do
        for _, tl in ipairs(tags) do
            if explicitTeamTags[tl] then
                State.CollectionTeamTags[plr] = "cs:" .. tl
                break
            end
        end
    end

    -- Fallback: detect mutually-exclusive partition tags (e.g. "A","B","C","D" or "1","2","3","4")
    local candidateExclusive = {}
    local exclusiveCount = 0
    local totalPlrs = #allPlrs
    for tag, freq in pairs(tagFreq) do
        if freq < totalPlrs then
            candidateExclusive[tag] = true
            exclusiveCount = exclusiveCount + 1
        end
    end
    if exclusiveCount >= 2 and exclusiveCount <= 16 then
        local multiTagged = 0
        for _, tags in pairs(playerTagsMap) do
            local hits = 0
            for _, tl in ipairs(tags) do
                if candidateExclusive[tl] then
                    hits = hits + 1
                end
            end
            if hits > 1 then
                multiTagged = multiTagged + 1
            end
        end
        if multiTagged == 0 then
            for plr, tags in pairs(playerTagsMap) do
                if not State.CollectionTeamTags[plr] then
                    for _, tl in ipairs(tags) do
                        if candidateExclusive[tl] then
                            State.CollectionTeamTags[plr] = "cs:" .. tl
                            break
                        end
                    end
                end
            end
        end
    end
end

function VisualHelper.isAllyMarkerName(nameStr)
    local nm = string.lower(nameStr or "")
    local isEnemy = string.find(nm, "enemy", 1, true)
        or string.find(nm, "hostile", 1, true)
        or string.find(nm, "target", 1, true)
    if isEnemy then
        return false
    end
    return string.find(nm, "ally", 1, true) ~= nil
        or string.find(nm, "teammate", 1, true) ~= nil
        or string.find(nm, "friendly", 1, true) ~= nil
        or string.find(nm, "teammarker", 1, true) ~= nil
        or string.find(nm, "teamicon", 1, true) ~= nil
        or string.find(nm, "teamtag", 1, true) ~= nil
        or string.find(nm, "squadmarker", 1, true) ~= nil
        or string.find(nm, "partymarker", 1, true) ~= nil
        or string.find(nm, "allyicon", 1, true) ~= nil
end

function VisualHelper.classifyVisualColor(c3)
    if typeof(c3) ~= "Color3" then
        return nil, nil
    end
    local r, g, b = c3.R, c3.G, c3.B
    local mx = math.max(r, g, b)
    local mn = math.min(r, g, b)
    if (mx - mn) < 0.16 then
        return nil, nil -- neutral white/grey/black UI text
    end
    local key = string.format("vc:%d,%d,%d", math.round(r * 12), math.round(g * 12), math.round(b * 12))
    local polarity = nil
    if (g > r + 0.20 and g >= b - 0.10) or (b > r + 0.22 and g >= r) then
        polarity = "ally"
    elseif r > g + 0.24 and r > b + 0.20 then
        polarity = "enemy"
    end
    return key, polarity
end

function VisualHelper.scanVisualTeamCues(allPlrs)
    clearTable(State.VisualTeamTags)
    clearTable(State.VisualAllyFlags)

    local charToPlr = {}
    for _, plr in ipairs(allPlrs) do
        local entry = Registry[plr]
        local ch = (entry and entry.Character) or plr.Character
        if ch then
            charToPlr[ch] = plr
        end
    end

    local rawColors = {}
    local rawPolarities = {}
    local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if pg then
        for _, desc in ipairs(pg:GetDescendants()) do
            if desc:IsA("BillboardGui") and desc.Enabled and desc.Adornee then
                local ad = desc.Adornee
                local targetModel = ad:IsA("Model") and ad or ad:FindFirstAncestorOfClass("Model")
                if targetModel and charToPlr[targetModel] then
                    if VisualHelper.isAllyMarkerName(desc.Name) then
                        State.VisualAllyFlags[targetModel] = true
                    end
                    for _, sub in ipairs(desc:GetDescendants()) do
                        local sn = string.lower(sub.Name)
                        if not (string.find(sn, "health", 1, true) or string.find(sn, "hp", 1, true) or string.find(sn, "shield", 1, true) or string.find(sn, "level", 1, true)) then
                            local col = nil
                            if sub:IsA("TextLabel") and sub.Visible and sub.Text ~= "" then
                                col = sub.TextColor3
                            elseif sub:IsA("ImageLabel") and sub.Visible and sub.ImageTransparency < 0.9 then
                                col = sub.ImageColor3
                            end
                            local ck, pol = VisualHelper.classifyVisualColor(col)
                            if ck and not rawColors[targetModel] then
                                rawColors[targetModel] = ck
                                rawPolarities[targetModel] = pol
                                break
                            end
                        end
                    end
                end
            elseif desc:IsA("Highlight") and desc.Enabled and desc.Adornee and not desc:IsDescendantOf(HighlightContainer) then
                local ad = desc.Adornee
                local targetModel = ad:IsA("Model") and ad or ad:FindFirstAncestorOfClass("Model")
                if targetModel and charToPlr[targetModel] then
                    local ck, pol = VisualHelper.classifyVisualColor(desc.OutlineColor or desc.FillColor)
                    if VisualHelper.isAllyMarkerName(desc.Name) or pol == "ally" then
                        State.VisualAllyFlags[targetModel] = true
                    end
                    if ck and not rawColors[targetModel] then
                        rawColors[targetModel] = ck
                        rawPolarities[targetModel] = pol
                    end
                end
            end
        end
    end

    for ch, _ in pairs(charToPlr) do
        for _, desc in ipairs(ch:GetDescendants()) do
            if desc:IsA("BillboardGui") and desc.Enabled and desc.PlayerToHideFrom ~= LocalPlayer then
                if VisualHelper.isAllyMarkerName(desc.Name) then
                    State.VisualAllyFlags[ch] = true
                end
                if not rawColors[ch] then
                    for _, sub in ipairs(desc:GetDescendants()) do
                        local sn = string.lower(sub.Name)
                        if not (string.find(sn, "health", 1, true) or string.find(sn, "hp", 1, true) or string.find(sn, "shield", 1, true) or string.find(sn, "level", 1, true)) then
                            local col = nil
                            if sub:IsA("TextLabel") and sub.Visible and sub.Text ~= "" then
                                col = sub.TextColor3
                            elseif sub:IsA("ImageLabel") and sub.Visible and sub.ImageTransparency < 0.9 then
                                col = sub.ImageColor3
                            end
                            local ck, pol = VisualHelper.classifyVisualColor(col)
                            if ck then
                                rawColors[ch] = ck
                                rawPolarities[ch] = pol
                                break
                            end
                        end
                    end
                end
            elseif desc:IsA("Highlight") and desc.Enabled and not desc:IsDescendantOf(HighlightContainer) then
                local ck, pol = VisualHelper.classifyVisualColor(desc.OutlineColor or desc.FillColor)
                if VisualHelper.isAllyMarkerName(desc.Name) or pol == "ally" then
                    State.VisualAllyFlags[ch] = true
                end
                if ck and not rawColors[ch] then
                    rawColors[ch] = ck
                    rawPolarities[ch] = pol
                end
            elseif (desc:IsA("BasePart") or desc:IsA("Light")) then
                local dn = string.lower(desc.Name)
                if dn == "teamcolor" or dn == "teamband" or dn == "armband" or dn == "teamvest" or dn == "teamindicator" or dn == "teamlight" then
                    local ck, pol = VisualHelper.classifyVisualColor(desc.Color)
                    if ck and not rawColors[ch] then
                        rawColors[ch] = ck
                        rawPolarities[ch] = pol
                    end
                end
            end
        end
    end

    local distinctCols = {}
    local colCount = 0
    local allyPolCount = 0
    local enemyPolCount = 0
    for ch, ck in pairs(rawColors) do
        if not distinctCols[ck] then
            distinctCols[ck] = true
            colCount = colCount + 1
        end
        if rawPolarities[ch] == "ally" then
            allyPolCount = allyPolCount + 1
        elseif rawPolarities[ch] == "enemy" then
            enemyPolCount = enemyPolCount + 1
        end
    end

    local localChar = State.LocalCharacter or LocalPlayer.Character
    local localCol = localChar and rawColors[localChar] or nil
    if colCount >= 2 then
        for ch, ck in pairs(rawColors) do
            State.VisualTeamTags[ch] = ck
        end
        if not localCol and allyPolCount >= 1 and enemyPolCount >= 1 then
            for ch, pol in pairs(rawPolarities) do
                if pol == "ally" then
                    State.VisualAllyFlags[ch] = true
                end
            end
        end
    end
end

function VisualHelper.hasFriendlyOverheadMarker(character)
    if not character or not character.Parent then
        return false
    end
    if State.VisualAllyFlags and State.VisualAllyFlags[character] then
        return true
    end
    for _, desc in ipairs(character:GetDescendants()) do
        if desc:IsA("BillboardGui") and desc.Enabled and desc.PlayerToHideFrom ~= LocalPlayer then
            if VisualHelper.isAllyMarkerName(desc.Name) then
                return true
            end
        elseif desc:IsA("Highlight") and desc.Enabled and not desc:IsDescendantOf(HighlightContainer) then
            local _, pol = VisualHelper.classifyVisualColor(desc.OutlineColor or desc.FillColor)
            if VisualHelper.isAllyMarkerName(desc.Name) or pol == "ally" then
                return true
            end
        end
    end
    return false
end

local function hasCombatTeamColor(plr)
    if not plr then
        return false
    end
    if plr.Team ~= nil then
        if not isCombatTeam(plr.Team) then
            return false
        end
        if plr.Neutral and not State.ColorIgnoreNeutral then
            return false
        end
    elseif plr.Neutral and not State.ColorIgnoreNeutral then
        return false
    end
    return isCombatBrickColor(plr.TeamColor)
end

local function playerHasLivingWorkspaceChar(plr)
    local ch = plr and plr.Character
    if ch and ch.Parent and ch:IsDescendantOf(Workspace) then
        local hum = ch:FindFirstChildOfClass("Humanoid")
        if hum and hum.MaxHealth > 0 and hum.Health <= 0 then
            local customAlive = (ch:GetAttribute("Alive") == true) or (type(ch:GetAttribute("Health")) == "number" and ch:GetAttribute("Health") > 0)
            if not customAlive then
                return false
            end
        elseif not hum then
            local hpVal = ch:FindFirstChild("Health") or ch:FindFirstChild("HP")
            if hpVal and (hpVal:IsA("NumberValue") or hpVal:IsA("IntValue")) and hpVal.Value <= 0 then
                return false
            end
        end
        return hasInstanceParts(ch)
    end
    local entry = Registry[plr]
    return entry ~= nil and entry.Character ~= nil and entry.Character.Parent ~= nil and entry.RootPart ~= nil
end

-- Detects all active team schemes across standard Team, Neutral-tolerant TeamColor, 0/1-indexed & letter CustomTag, CollectionService, FolderTag, and visual AllyMarkers
local function refreshDetectedTeamScheme()
    local now = os.clock()
    if State.LastTeamScan >= 0 and (now - State.LastTeamScan) < 0.35 then
        return State.DetectedTeamScheme
    end
    State.LastTeamScan = now

    local allPlrs = Players:GetPlayers()
    VisualHelper.scanTeamRegistryFolders(allPlrs)
    VisualHelper.scanCollectionTeamTags(allPlrs)
    VisualHelper.scanVisualTeamCues(allPlrs)

    -- Determine whether single-team generic names ("Players", "Active", "Alive") represent the only team vs one of multiple teams (e.g. Players vs Zombies)
    local nonLobbyTeams = 0
    if Teams then
        pcall(function()
            for _, teamObj in ipairs(Teams:GetTeams()) do
                local ln = string.lower(string.gsub(teamObj.Name, "^%s*(.-)%s*$", "%1"))
                if not NON_COMBAT_TEAM_NAMES[ln] then
                    nonLobbyTeams = nonLobbyTeams + 1
                end
            end
        end)
    end
    State.SingleTeamNonCombatActive = (nonLobbyTeams <= 1)

    local distinctTeams = {}
    local teamCount = 0
    local definedCombatTeams = 0
    local combatTeamPlayers = 0
    local nonNeutralTeamPlayers = 0
    local unteamedPlayers = 0

    if Teams then
        pcall(function()
            for _, teamObj in ipairs(Teams:GetTeams()) do
                if isCombatTeam(teamObj) and not distinctTeams[teamObj] then
                    distinctTeams[teamObj] = true
                    definedCombatTeams = definedCombatTeams + 1
                end
            end
        end)
    end

    local distinctColors = {}
    local colorCount = 0
    local colorPlayers = 0
    local colorNonNeutral = 0
    local uncoloredPlayers = 0

    local rawTags = {}
    local rawTagDistinct = {}
    local zeroLiving = false
    local posIntLiving = 0

    local distinctFolders = {}
    local folderCount = 0
    local siblingFolderCount = 0
    local allyMarkers = 0
    local distinctVisCols = {}
    local visColCount = 0

    for _, plr in ipairs(allPlrs) do
        if plr.Team ~= nil and isCombatTeam(plr.Team) then
            combatTeamPlayers = combatTeamPlayers + 1
            if not plr.Neutral then
                nonNeutralTeamPlayers = nonNeutralTeamPlayers + 1
            end
            if not distinctTeams[plr.Team] then
                distinctTeams[plr.Team] = true
            end
        else
            unteamedPlayers = unteamedPlayers + 1
        end

        if isCombatBrickColor(plr.TeamColor) and (plr.Team == nil or isCombatTeam(plr.Team)) then
            colorPlayers = colorPlayers + 1
            if not plr.Neutral then
                colorNonNeutral = colorNonNeutral + 1
            end
            local ck = plr.TeamColor.Name
            if not distinctColors[ck] then
                distinctColors[ck] = true
                colorCount = colorCount + 1
            end
        else
            uncoloredPlayers = uncoloredPlayers + 1
        end

        local entry = Registry[plr]
        local char = (entry and entry.Character) or plr.Character
        local tag, isSq = readCustomTeamTag(plr, char)
        rawTags[plr] = tag
        if tag ~= nil and not isSq and not rawTagDistinct[tag] then
            rawTagDistinct[tag] = true
            local aliveChar = playerHasLivingWorkspaceChar(plr)
            if tag == "0" and aliveChar then
                zeroLiving = true
            elseif aliveChar and (tag == "1" or tag == "2" or tag == "3" or tag == "4") then
                posIntLiving = posIntLiving + 1
            end
        end

        if char then
            local fTag, fParent = VisualHelper.readWorkspaceFolderTag(char)
            if fTag and not distinctFolders[fTag] then
                distinctFolders[fTag] = true
                folderCount = folderCount + 1
            end
            if fTag and fParent and siblingFolderCount < 2 then
                local sibs = 0
                for _, sib in ipairs(fParent:GetChildren()) do
                    if sib:IsA("Folder") or sib:IsA("Model") then
                        local sn = string.lower(sib.Name)
                        if not NON_COMBAT_TEAM_NAMES[sn] and not VisualHelper.GenericWorkspaceFolders[sn] then
                            sibs = sibs + 1
                        end
                    end
                end
                if sibs > siblingFolderCount then
                    siblingFolderCount = sibs
                end
            end
            if plr ~= LocalPlayer and VisualHelper.hasFriendlyOverheadMarker(char) then
                allyMarkers = allyMarkers + 1
            end
            local vCol = State.VisualTeamTags and State.VisualTeamTags[char] or nil
            if vCol and not distinctVisCols[vCol] then
                distinctVisCols[vCol] = true
                visColCount = visColCount + 1
            end
        end
    end

    for _ in pairs(distinctTeams) do
        teamCount = teamCount + 1
    end

    -- Keep "0" as Team 0 in 0-indexed games (0,1,2,3); only treat "0" as unassigned if 0-tagged players aren't spawned while >=2 positive teams are fighting
    State.TeamZeroIsNeutral = (rawTagDistinct["0"] == true and (not zeroLiving) and posIntLiving >= 2)
    -- Whenever real multi-team Team objects or multi-color TeamColors are used, Neutral = true never blocks team matching
    State.TeamIgnoreNeutral = (teamCount >= 2 or definedCombatTeams >= 2 or (combatTeamPlayers >= 2 and nonNeutralTeamPlayers == 0))
    State.ColorIgnoreNeutral = (colorCount >= 2 and colorPlayers >= 2) or (colorPlayers >= 2 and colorNonNeutral == 0 and colorCount >= 2)

    local distinctTags = {}
    local tagCount = 0
    local untaggedPlayers = 0
    for _, plr in ipairs(allPlrs) do
        local tag = rawTags[plr]
        if tag == "0" and State.TeamZeroIsNeutral then
            tag = nil
        end
        if tag ~= nil then
            if not distinctTags[tag] then
                distinctTags[tag] = true
                tagCount = tagCount + 1
            end
        else
            untaggedPlayers = untaggedPlayers + 1
        end
    end

    local hasBots = false
    for _, entry in pairs(Registry) do
        if entry.IsBot then
            hasBots = true
            break
        end
    end

    local localChar = State.LocalCharacter or LocalPlayer.Character
    local myTeamValid = isCombatTeam(LocalPlayer.Team) and (not LocalPlayer.Neutral or State.TeamIgnoreNeutral)
    local myColorValid = hasCombatTeamColor(LocalPlayer)
    local myTag = readCustomTeamTag(LocalPlayer, localChar)
    local myFolderTag = localChar and VisualHelper.readWorkspaceFolderTag(localChar) or nil
    local myVisCol = localChar and State.VisualTeamTags and State.VisualTeamTags[localChar] or nil

    local signals = {
        Team = myTeamValid and (teamCount >= 2 or definedCombatTeams >= 2 or (teamCount == 1 and (unteamedPlayers >= 1 or hasBots))),
        TeamColor = myColorValid and (colorCount >= 2 or (colorCount == 1 and (uncoloredPlayers >= 1 or hasBots))),
        CustomTag = (myTag ~= nil) and (tagCount >= 2 or (tagCount == 1 and (untaggedPlayers >= 1 or hasBots))),
        FolderTag = (myFolderTag ~= nil) and (folderCount >= 2 or siblingFolderCount >= 2),
        VisualTeam = (myVisCol ~= nil) and (visColCount >= 2),
        AllyMarker = (allyMarkers >= 1),
    }
    State.TeamSignals = signals

    if signals.Team then
        State.DetectedTeamScheme = "Team"
    elseif signals.TeamColor then
        State.DetectedTeamScheme = "TeamColor"
    elseif signals.CustomTag then
        State.DetectedTeamScheme = "CustomTag"
    elseif signals.FolderTag then
        State.DetectedTeamScheme = "FolderTag"
    elseif signals.VisualTeam then
        State.DetectedTeamScheme = "VisualTeam"
    elseif signals.AllyMarker then
        State.DetectedTeamScheme = "AllyMarker"
    else
        State.DetectedTeamScheme = "FFA"
    end

    return State.DetectedTeamScheme
end

local function isStandardTeamMatch(targetPlr)
    if not targetPlr or LocalPlayer.Team == nil or targetPlr.Team == nil then
        return false
    end
    if not State.TeamIgnoreNeutral and (LocalPlayer.Neutral or targetPlr.Neutral) then
        return false
    end
    if not isCombatTeam(LocalPlayer.Team) or not isCombatTeam(targetPlr.Team) then
        return false
    end
    return LocalPlayer.Team == targetPlr.Team
end

local function isTeamColorMatch(targetPlr)
    if not targetPlr or not hasCombatTeamColor(LocalPlayer) or not hasCombatTeamColor(targetPlr) then
        return false
    end
    return LocalPlayer.TeamColor == targetPlr.TeamColor
end

local function isCustomTagMatch(targetPlr, entry)
    local lTag = readCustomTeamTag(LocalPlayer, State.LocalCharacter or LocalPlayer.Character)
    local tChar = (entry and entry.Character) or (targetPlr and targetPlr.Character)
    local tTag = readCustomTeamTag(targetPlr, tChar)
    if lTag ~= nil and tTag ~= nil then
        return lTag == tTag
    end
    return false
end

function VisualHelper.IsTeammateRaw(player, entry)
    if player == nil then
        return false
    end

    local resolvedEntry = entry or Registry[player]
    local targetPlr = nil

    if VisualHelper.isLocalTargetOrOwned(player, resolvedEntry) then
        return true
    end

    if typeof(player) == "Instance" then
        if player:IsA("Player") then
            targetPlr = player
        elseif player:IsA("Model") then
            targetPlr = Players:GetPlayerFromCharacter(player)
        end
    end
    if not targetPlr and resolvedEntry and resolvedEntry.Player then
        targetPlr = resolvedEntry.Player
    end

    local mode = Config.Resolver.TeamCheckMode
    if mode == "Off" then
        return false
    end

    -- Bots / Non-player Models: match ally flags, folder tags, and custom tags against LocalPlayer
    if (resolvedEntry and resolvedEntry.IsBot) or (targetPlr == nil) then
        local botModel = (resolvedEntry and resolvedEntry.Character) or (typeof(player) == "Instance" and player or nil)
        if botModel and (botModel:GetAttribute("Ally") == true or botModel:GetAttribute("Friendly") == true or botModel:GetAttribute("Teammate") == true) then
            return true
        end
        if botModel and VisualHelper.hasFriendlyOverheadMarker(botModel) then
            return true
        end
        local botTag = readCustomTeamTag(nil, botModel)
        if botTag == nil then
            botTag = VisualHelper.readWorkspaceFolderTag(botModel)
        end
        if botTag == nil then
            return false
        end
        local botStripped = VisualHelper.stripTeamPrefix(botTag)
        local localChar = State.LocalCharacter or LocalPlayer.Character
        local myTag = readCustomTeamTag(LocalPlayer, localChar)
        if myTag ~= nil then
            if botTag == myTag then
                return true
            end
            local myStripped = VisualHelper.stripTeamPrefix(myTag)
            if botStripped and myStripped and botStripped == myStripped then
                return true
            end
        end
        local myFolderTag = VisualHelper.readWorkspaceFolderTag(localChar)
        if myFolderTag ~= nil then
            if botTag == myFolderTag then
                return true
            end
            local fldStripped = VisualHelper.stripTeamPrefix(myFolderTag)
            if botStripped and fldStripped and botStripped == fldStripped then
                return true
            end
        end
        if isCombatTeam(LocalPlayer.Team) and (not LocalPlayer.Neutral or State.TeamIgnoreNeutral) then
            local myTeamName = string.lower(LocalPlayer.Team.Name)
            local myTeamNorm = normalizeTeamTag(LocalPlayer.Team, false)
            local teamStripped = VisualHelper.stripTeamPrefix(myTeamName)
            if botTag == myTeamName or (myTeamNorm ~= nil and botTag == myTeamNorm) or (botStripped and teamStripped and botStripped == teamStripped) then
                return true
            end
        end
        if hasCombatTeamColor(LocalPlayer) then
            local myColorName = string.lower(LocalPlayer.TeamColor.Name)
            local myColorNorm = normalizeTeamTag(LocalPlayer.TeamColor, false)
            if botTag == myColorName or (myColorNorm ~= nil and botTag == myColorNorm) then
                return true
            end
        end
        return false
    end

    refreshDetectedTeamScheme()

    if mode == "Team Property" then
        return isStandardTeamMatch(targetPlr)
    elseif mode == "TeamColor" then
        return isTeamColorMatch(targetPlr)
    elseif mode == "Custom Tags" then
        if isCustomTagMatch(targetPlr, resolvedEntry) then
            return true
        end
        local lFolder = VisualHelper.readWorkspaceFolderTag(State.LocalCharacter or LocalPlayer.Character)
        local tFolder = VisualHelper.readWorkspaceFolderTag((resolvedEntry and resolvedEntry.Character) or targetPlr.Character)
        return lFolder ~= nil and tFolder ~= nil and lFolder == tFolder
    end

    -- "Auto" FFA-aware multi-signal pipeline:
    -- Authoritative conflict guard prevents secondary Clan/Role tags from overriding opposing combat teams.
    local signals = State.TeamSignals
    if not signals then
        return false
    end

    if signals.Team and LocalPlayer.Team ~= nil and targetPlr.Team ~= nil and isCombatTeam(LocalPlayer.Team) and isCombatTeam(targetPlr.Team) then
        if State.TeamIgnoreNeutral or (not LocalPlayer.Neutral and not targetPlr.Neutral) then
            return LocalPlayer.Team == targetPlr.Team
        end
    end

    if signals.TeamColor and hasCombatTeamColor(LocalPlayer) and hasCombatTeamColor(targetPlr) then
        return LocalPlayer.TeamColor == targetPlr.TeamColor
    end

    if signals.CustomTag and isCustomTagMatch(targetPlr, resolvedEntry) then
        return true
    end

    if signals.FolderTag then
        local lFolder = VisualHelper.readWorkspaceFolderTag(State.LocalCharacter or LocalPlayer.Character)
        local tFolder = VisualHelper.readWorkspaceFolderTag((resolvedEntry and resolvedEntry.Character) or targetPlr.Character)
        if lFolder ~= nil and tFolder ~= nil then
            return lFolder == tFolder
        end
    end

    if signals.VisualTeam and State.VisualTeamTags then
        local lChar = State.LocalCharacter or LocalPlayer.Character
        local tChar = (resolvedEntry and resolvedEntry.Character) or targetPlr.Character
        local lCol = lChar and State.VisualTeamTags[lChar] or nil
        local tCol = tChar and State.VisualTeamTags[tChar] or nil
        if lCol ~= nil and tCol ~= nil then
            return lCol == tCol
        end
    end

    if signals.AllyMarker then
        local tChar = (resolvedEntry and resolvedEntry.Character) or targetPlr.Character
        if VisualHelper.hasFriendlyOverheadMarker(tChar) then
            return true
        end
    end

    return false
end


-- Cached wrapper (0.3s TTL per target; invalidated on team events via State.LastTeamScan)
local function IsTeammate(player, entry)
    if player == nil then
        return false
    end
    local e = entry or Registry[player]
    if not e then
        return VisualHelper.IsTeammateRaw(player, entry)
    end
    local now = os.clock()
    local mode = Config.Resolver.TeamCheckMode
    local c = e.TeamCache
    if c and now < c.exp and c.mode == mode and c.scan == State.LastTeamScan and c.char == e.Character then
        return c.val
    end
    local val = VisualHelper.IsTeammateRaw(player, entry)
    if not c then
        c = {}
        e.TeamCache = c
    end
    c.mode = mode
    c.scan = State.LastTeamScan
    c.char = e.Character
    c.val = val
    c.exp = now + 0.3
    return val
end

function VisualHelper.getCharacterHealthRaw(entry)
    local hum = entry.Humanoid
    local humValid = hum ~= nil and hum.Parent ~= nil
    local humHp = 0
    local humMax = 0
    if humValid then
        local okH, rawHp, rawMax = pcall(function()
            return hum.Health, hum.MaxHealth
        end)
        if okH and isFiniteNumber(rawHp) and isFiniteNumber(rawMax) then
            humHp = rawHp
            humMax = rawMax
        else
            humValid = false
        end
    end

    local customHp, customMax, customShield = VisualHelper.readCustomHealth(entry)
    local safeShield = (type(customShield) == "number" and customShield > 0) and customShield or 0

    -- Standard active Humanoid takes priority if it is actively changing below MaxHealth
    if humValid and humMax > 0 and humHp > 0 and humHp < (humMax - 0.01) then
        entry.UseCustomHealth = false
        return humHp, humMax, math.clamp(humHp / humMax, 0, 1), safeShield
    end

    -- Intelligent custom health fallback (covers custom HP/Shield systems or locked 100/100 humanoids)
    if customHp ~= nil then
        local effectiveMax = (customMax and customMax > 0) and customMax or ((humValid and humMax > 0) and humMax or 100)
        local shouldUseCustom = (not humValid)
            or entry.UseCustomHealth
            or (customMax ~= nil and math.abs(customMax - humMax) > 1)
            or (humMax > 0 and humHp >= (humMax - 0.01) and customHp < effectiveMax and customHp >= 0)
        if shouldUseCustom then
            entry.UseCustomHealth = true
            local clampedHp = math.clamp(customHp, 0, effectiveMax)
            return clampedHp, effectiveMax, math.clamp(clampedHp / effectiveMax, 0, 1), safeShield
        end
    end

    if humValid then
        local maxHp = (humMax > 0) and humMax or 100
        local hp = math.clamp(humHp, 0, maxHp)
        return hp, maxHp, math.clamp(hp / maxHp, 0, 1), safeShield
    end

    return 100, 100, 1, safeShield
end


-- Cached wrapper (~20 Hz per target; shared by ESP / aimbot / triggerbot)
local function getCharacterHealth(entry)
    local now = os.clock()
    local c = entry.HPCache
    if c and now < c.exp and c.char == entry.Character then
        return c[1], c[2], c[3], c[4]
    end
    local a, b, r, s = VisualHelper.getCharacterHealthRaw(entry)
    if not c then
        c = {}
        entry.HPCache = c
    end
    c[1], c[2], c[3], c[4] = a, b, r, s
    c.char = entry.Character
    c.exp = now + 0.05
    return a, b, r, s
end

function VisualHelper.isEntryAliveRaw(entry)
    if not entry then
        return false
    end
    local char = entry.Character
    if not char or not char.Parent then
        return false
    end

    if char:GetAttribute("Alive") == false or (entry.Player and entry.Player:GetAttribute("Alive") == false) then
        return false
    end

    local customHp = VisualHelper.readCustomHealth(entry)
    local hum = entry.Humanoid
    if hum and hum.Parent then
        local okState, humState = pcall(function()
            return hum:GetState()
        end)
        if okState and humState == Enum.HumanoidStateType.Dead then
            if not (entry.UseCustomHealth and type(customHp) == "number" and customHp > 0) then
                return false
            end
        end
        if hum.MaxHealth > 0 and hum.Health <= 0 then
            local customAlive = (char:GetAttribute("Alive") == true) or (type(customHp) == "number" and customHp > 0)
            if not customAlive then
                return false
            end
        elseif entry.UseCustomHealth and type(customHp) == "number" and customHp <= 0 then
            return false
        end
    else
        if type(customHp) == "number" and customHp <= 0 then
            return false
        end
    end

    return entry.RootPart ~= nil and entry.RootPart.Parent ~= nil and isFiniteVector3(entry.RootPart.Position)
end


-- Cached wrapper (~30 ms TTL): one alive-check per target is shared by ESP / aimbot / triggerbot
local function isEntryAlive(entry)
    if not entry then
        return false
    end
    local now = os.clock()
    if entry.AliveExp and now < entry.AliveExp and entry.AliveChar == entry.Character then
        return entry.AliveVal
    end
    local v = VisualHelper.isEntryAliveRaw(entry)
    entry.AliveVal = v
    entry.AliveChar = entry.Character
    entry.AliveExp = now + 0.03
    return v
end

local function getBodyAnchorPart(entry, desired)
    local cands = entry.TargetCandidates
    if desired == "Head" then
        return (entry.Head and entry.Head.Parent and entry.Head)
            or (entry.Torso and entry.Torso.Parent and entry.Torso)
            or entry.RootPart
    elseif desired == "Chest" then
        return (entry.Torso and entry.Torso.Parent and entry.Torso)
            or (cands.HumanoidRootPart and cands.HumanoidRootPart.Parent and cands.HumanoidRootPart)
            or entry.Head
            or entry.RootPart
    elseif desired == "Feet" then
        return (cands.Foot and cands.Foot.Parent and cands.Foot) or entry.RootPart
    else
        return (cands.HumanoidRootPart and cands.HumanoidRootPart.Parent and cands.HumanoidRootPart)
            or entry.Torso
            or entry.RootPart
    end
end

local RayParams = RaycastParams.new()
RayParams.FilterType = Enum.RaycastFilterType.Exclude
RayParams.IgnoreWater = true

local function raycastPointVisible(camera, targetCharacter, targetPos)
    if not camera or not targetCharacter or not isFiniteVector3(targetPos) then
        return false
    end

    local origin = camera.CFrame.Position
    if not isFiniteVector3(origin) then
        return false
    end

    local delta = targetPos - origin
    local totalDist = delta.Magnitude
    if totalDist < 0.05 then
        return true
    end

    local filterList = VisualHelper.visFilter
    VisualHelper.tclear(filterList)
    filterList[1] = OverlayGui
    filterList[2] = HighlightContainer
    filterList[3] = camera
    filterList[4] = targetCharacter
    if State.LocalCharacter then
        table.insert(filterList, State.LocalCharacter)
    end
    if LocalPlayer.Character and LocalPlayer.Character ~= State.LocalCharacter then
        table.insert(filterList, LocalPlayer.Character)
    end

    RayParams.FilterType = Enum.RaycastFilterType.Exclude
    RayParams.IgnoreWater = Config.ESP.IgnoreGlassWater
    local currentOrigin = origin
    local dirUnit = delta.Unit

    for _ = 1, 16 do
        local toTarget = targetPos - currentOrigin
        if toTarget:Dot(dirUnit) <= 0.02 then
            return true
        end
        local remaining = toTarget.Magnitude

        RayParams.FilterDescendantsInstances = filterList
        local result = Workspace:Raycast(currentOrigin, dirUnit * remaining, RayParams)
        if not result or not result.Instance then
            return true
        end

        local hitPart = result.Instance
        local distFromCam = (result.Position - origin).Magnitude
        if VisualHelper.isRayPartNonBlocking(hitPart, distFromCam, true) then
            table.insert(filterList, hitPart)
            local stepDist = (result.Position - currentOrigin).Magnitude
            currentOrigin = currentOrigin + dirUnit * math.min(stepDist + 0.015, remaining)
        else
            return false
        end
    end

    return false
end

local function raycastPartVisible(camera, targetCharacter, targetPart)
    if not camera or not targetCharacter or not targetPart or not targetPart.Parent then
        return false
    end
    return raycastPointVisible(camera, targetCharacter, targetPart.Position)
end

-- Throttled per-part visibility (shared by aimbot / triggerbot / ESP)
function VisualHelper.cachedPartVisible(entry, camera, part, ttl)
    local now = os.clock()
    local pv = entry.PartVis
    if not pv then
        pv = setmetatable({}, { __mode = "k" })
        entry.PartVis = pv
    end
    local rec = pv[part]
    if rec and now < rec.exp and rec.char == entry.Character then
        return rec.v
    end
    local v = raycastPartVisible(camera, entry.Character, part)
    if not rec then
        rec = {}
        pv[part] = rec
    end
    rec.v = v
    rec.exp = now + ttl
    rec.char = entry.Character
    return v
end

VisualHelper.noEntryVis = { isVisible = false }

local function GetTargetVisualState(player, targetPart)
    local entry = Registry[player]
    if not entry then
        local r = VisualHelper.noEntryVis
        r.activeColor = Config.Colors.Hidden
        return r
    end

    local camera = State.Camera or Workspace.CurrentCamera

    -- Specific part requested (aimbot / trigger): short-lived per-part cache, reusable result table
    if targetPart ~= nil and targetPart.Parent then
        local isVis = false
        if camera and entry.Character then
            isVis = VisualHelper.cachedPartVisible(entry, camera, targetPart, 0.05)
        end
        local r = entry.PartVisResult
        if not r then
            r = {}
            entry.PartVisResult = r
        end
        r.isVisible = isVis
        r.activeColor = isVis and Config.Colors.Visible or Config.Colors.Hidden
        return r
    end

    local now = os.clock()
    local cache = entry.FrameVisualCache
    if cache and ((entry.FrameVisualId == State.FrameIndex) or (entry.VisExp and now < entry.VisExp and entry.VisChar == entry.Character)) then
        cache.activeColor = cache.isVisible and Config.Colors.Visible or Config.Colors.Hidden
        return cache
    end

    -- Per-frame budget of fresh raycast refreshes: extra targets reuse their last result
    if cache and (VisualHelper.visBudget or 3) <= 0 then
        cache.activeColor = cache.isVisible and Config.Colors.Visible or Config.Colors.Hidden
        return cache
    end
    VisualHelper.visBudget = (VisualHelper.visBudget or 3) - 1

    local isVis = false
    if camera and entry.Character then
        local headPart = entry.Head
        local rootPart = entry.RootPart
        local chestPart = entry.Torso
        if headPart and headPart.Parent and raycastPartVisible(camera, entry.Character, headPart) then
            isVis = true
        elseif rootPart and rootPart.Parent and rootPart ~= headPart and raycastPartVisible(camera, entry.Character, rootPart) then
            isVis = true
        elseif chestPart and chestPart.Parent and chestPart ~= headPart and chestPart ~= rootPart then
            isVis = raycastPartVisible(camera, entry.Character, chestPart)
        end
    end

    -- Off-screen / far targets are re-checked less often
    local ttl = 0.06
    local root = entry.RootPart
    if camera and root and root.Parent then
        local camCF = camera.CFrame
        local rel = root.Position - camCF.Position
        if rel:Dot(camCF.LookVector) <= 0 then
            ttl = 0.4
        else
            local dist = rel.Magnitude
            if dist > 250 then
                ttl = 0.2
            elseif dist > 100 then
                ttl = 0.1
            end
        end
    end

    local result = cache or {}
    result.isVisible = isVis
    result.activeColor = isVis and Config.Colors.Visible or Config.Colors.Hidden
    entry.FrameVisualId = State.FrameIndex
    entry.FrameVisualCache = result
    entry.VisExp = now + ttl
    entry.VisChar = entry.Character
    return result
end

local function IsValidTarget(targetKey, opts)
    if not targetKey or targetKey == LocalPlayer then
        return false, nil, nil, math.huge
    end

    local entry = Registry[targetKey]
    if VisualHelper.isLocalTargetOrOwned(targetKey, entry) then
        return false, entry, nil, math.huge
    end
    if not isEntryAlive(entry) then
        return false, entry, nil, math.huge
    end

    if opts and opts.ignoreBots == true and entry.IsBot == true and entry.Player == nil then
        return false, entry, nil, math.huge
    end

    local checkTeam = Config.ESP.TeamCheck
    if opts and opts.checkTeam ~= nil then
        checkTeam = opts.checkTeam
    end
    if checkTeam and IsTeammate(targetKey, entry) then
        return false, entry, nil, math.huge
    end

    local camera = (opts and opts.camera) or State.Camera or Workspace.CurrentCamera
    if not camera then
        return false, entry, nil, math.huge
    end

    local evalPart = (opts and opts.targetPart) or entry.RootPart
    if not evalPart or not evalPart.Parent or not isFiniteVector3(evalPart.Position) then
        return false, entry, nil, math.huge
    end

    local worldDist = (evalPart.Position - camera.CFrame.Position).Magnitude
    if not isFiniteNumber(worldDist) then
        return false, entry, nil, math.huge
    end
    local maxDist = (opts and opts.maxDistance) or Config.ESP.MaxDistance
    if worldDist > maxDist then
        return false, entry, nil, worldDist
    end

    local visState
    if (opts == nil or opts.targetPart == nil) and VisualHelper.needVis == false and not (opts and opts.checkVisible) then
        visState = entry.StaticVis
        if not visState then
            visState = { isVisible = true }
            entry.StaticVis = visState
        end
        visState.activeColor = Config.Colors.Visible
    else
        visState = GetTargetVisualState(targetKey, opts and opts.targetPart or nil)
    end
    if opts and opts.checkVisible and not visState.isVisible then
        return false, entry, visState, worldDist
    end

    return true, entry, visState, worldDist
end

-- ============================================================================
-- [SECTION 6] REBUILT ESP RENDERER (WITH PROPORTIONAL DISTANCE BOX FALLBACK)
-- ============================================================================
VisualHelper.aabbScratch = { 0, 0, 0, 0, 0, 0 }

function VisualHelper.aabbExtend(A, cf, sx, sy, sz)
    local px, py, pz, r00, r01, r02, r10, r11, r12, r20, r21, r22 = cf:GetComponents()
    local hx, hy, hz = sx * 0.5, sy * 0.5, sz * 0.5
    local abs = math.abs
    local ex = abs(r00) * hx + abs(r01) * hy + abs(r02) * hz
    local ey = abs(r10) * hx + abs(r11) * hy + abs(r12) * hz
    local ez = abs(r20) * hx + abs(r21) * hy + abs(r22) * hz
    if px - ex < A[1] then A[1] = px - ex end
    if py - ey < A[2] then A[2] = py - ey end
    if pz - ez < A[3] then A[3] = pz - ez end
    if px + ex > A[4] then A[4] = px + ex end
    if py + ey > A[5] then A[5] = py + ey end
    if pz + ez > A[6] then A[6] = pz + ez end
end

function VisualHelper.getBonePos(bone)
    return bone.TransformedWorldCFrame.Position
end

local function computeScreenBox(camera, entry, rootVP, worldDist)
    local rootPos = entry.RootPart and entry.RootPart.Position
    local maxSpread = math.max(24, (entry.Humanoid and entry.Humanoid.HipHeight or 2) * 8)
    local huge = math.huge
    local A = VisualHelper.aabbScratch
    A[1], A[2], A[3] = huge, huge, huge
    A[4], A[5], A[6] = -huge, -huge, -huge
    local extend = VisualHelper.aabbExtend
    local validParts = 0

    local parts = entry.RigParts
    for i = 1, #parts do
        local part = parts[i]
        if part and part.Parent and ((not rootPos) or (part.Position - rootPos).Magnitude <= maxSpread) then
            validParts = validParts + 1
            local sz = part.Size
            extend(A, part.CFrame, sz.X, sz.Y, sz.Z)
        end
    end

    -- Support skinned-mesh custom rigs deformed via Bone instances
    local bones = entry.Bones
    if bones and #bones > 0 then
        for i = 1, #bones do
            local bone = bones[i]
            if bone and bone.Parent then
                local okBone, bPos = pcall(VisualHelper.getBonePos, bone)
                if okBone and bPos and ((not rootPos) or (bPos - rootPos).Magnitude <= maxSpread) then
                    local bx, by, bz = bPos.X, bPos.Y, bPos.Z
                    if bx < A[1] then A[1] = bx end
                    if by < A[2] then A[2] = by end
                    if bz < A[3] then A[3] = bz end
                    if bx > A[4] then A[4] = bx end
                    if by > A[5] then A[5] = by end
                    if bz > A[6] then A[6] = bz end
                end
            end
        end
    end

    if validParts == 0 and entry.Character then
        local cf, size
        if entry.Character:IsA("BasePart") then
            cf = entry.Character.CFrame
            size = entry.Character.Size
        elseif entry.Character:IsA("Model") then
            local ok, mcf, msize = pcall(function()
                return entry.Character:GetBoundingBox()
            end)
            if ok then
                cf = mcf
                size = msize
            end
        end
        if cf and size then
            extend(A, cf, math.min(size.X, 18), math.min(size.Y, 20), math.min(size.Z, 18))
        end
    end

    local wminX, wminY, wminZ, wmaxX, wmaxY, wmaxZ = A[1], A[2], A[3], A[4], A[5], A[6]
    if wminX <= wmaxX then
        local minX, minY = huge, huge
        local maxX, maxY = -huge, -huge
        local anyInFront = false
        for xi = 1, 2 do
            local wx = (xi == 1) and wminX or wmaxX
            for yi = 1, 2 do
                local wy = (yi == 1) and wminY or wmaxY
                for zi = 1, 2 do
                    local wz = (zi == 1) and wminZ or wmaxZ
                    local vp = camera:WorldToViewportPoint(Vector3.new(wx, wy, wz))
                    if vp.Z > 0 then
                        anyInFront = true
                        if vp.X < minX then minX = vp.X end
                        if vp.Y < minY then minY = vp.Y end
                        if vp.X > maxX then maxX = vp.X end
                        if vp.Y > maxY then maxY = vp.Y end
                    end
                end
            end
        end

        if anyInFront and minX < maxX and minY < maxY then
            local pad = 3
            local vpSize = camera.ViewportSize
            local rawW = (maxX - minX) + pad * 2
            local rawH = (maxY - minY) + pad * 2
            local x1 = math.clamp(minX - pad, -40, vpSize.X + 40)
            local y1 = math.clamp(minY - pad, -40, vpSize.Y + 40)
            local x2 = math.clamp(maxX + pad, -40, vpSize.X + 40)
            local y2 = math.clamp(maxY + pad, -40, vpSize.Y + 40)
            local w = x2 - x1
            local h = y2 - y1
            if w >= 6 and h >= 10 and rawW <= vpSize.X * 1.4 and rawH <= vpSize.Y * 1.4 then
                return true, x1, y1, math.max(w, 8), math.max(h, 12)
            end
        end
    end

    -- Fallback proportional 2D box anchored around RootPart (or Head if close) projection
    if rootVP and rootVP.Z > 0 then
        local h = math.clamp(2100 / math.max(worldDist, 4), 14, 320)
        local w = h * 0.58
        return true, rootVP.X - w * 0.5, rootVP.Y - h * 0.5, w, h
    end

    return false, 0, 0, 0, 0
end

local function getHealthColor(ratio)
    if ratio >= 0.5 then
        return Color3.fromRGB(250, 204, 21):Lerp(Color3.fromRGB(56, 232, 198), (ratio - 0.5) * 2)
    else
        return Color3.fromRGB(244, 63, 94):Lerp(Color3.fromRGB(250, 204, 21), ratio * 2)
    end
end

local MAX_ACTIVE_HIGHLIGHTS = 31

function VisualHelper.resolveHighlightAdornee(entry)
    local char = entry and entry.Character
    if not char or not char.Parent then
        return nil
    end
    if char:IsA("Model") or char:IsA("BasePart") then
        return char
    end
    if entry.RootPart and entry.RootPart.Parent then
        local modelAncestor = entry.RootPart:FindFirstAncestorOfClass("Model")
        if modelAncestor and modelAncestor:IsDescendantOf(char) then
            return modelAncestor
        end
        return entry.RootPart
    end
    return char:FindFirstChildWhichIsA("Model") or char:FindFirstChildWhichIsA("BasePart", true)
end

function VisualHelper.healthColorQ(ratio)
    local q = math.floor(math.clamp(ratio, 0, 1) * 100 + 0.5)
    local cache = VisualHelper.healthColors
    local c = cache[q]
    if not c then
        c = getHealthColor(q / 100)
        cache[q] = c
    end
    return c
end

function VisualHelper.refreshExternalHighlightCount(now)
    if (now - (State.LastExternalHighlightScan or 0)) < 2.2 then
        return
    end
    State.LastExternalHighlightScan = now
    -- Event-fed set (see startBotHintScan / DescendantAdded): no Workspace/CoreGui scans here
    local count = 0
    local set = VisualHelper.extHighlights
    for hlInst in pairs(set) do
        if hlInst.Parent == nil then
            set[hlInst] = nil
        elseif hlInst.Enabled and not hlInst:IsDescendantOf(HighlightContainer) then
            count = count + 1
        end
    end
    State.ExternalHighlightCount = count
end

function VisualHelper.espHideEntry(entry)
    if entry.Visuals then
        entry.Visuals:HideAll()
    end
    local hl = entry.Highlight
    if hl and hl.Enabled then
        hl.Enabled = false
    end
end

function VisualHelper.highlightCmp(a, b)
    if a.OnScreen ~= b.OnScreen then
        return a.OnScreen
    end
    local aScore = a.Dist * (a.IsBot and 1.2 or 1.0)
    local bScore = b.Dist * (b.IsBot and 1.2 or 1.0)
    return aScore < bScore
end

-- Per-target ESP step. Called through pcall(fn, args...) so no closure is allocated per target per frame.
function VisualHelper.espProcessEntry(targetKey, entry, camera, vw, vh, cx, cy)
    local esp = Config.ESP
    local visuals = entry.Visuals

    if targetKey == LocalPlayer or VisualHelper.isLocalTargetOrOwned(targetKey, entry) then
        if visuals then visuals:HideAll() end
        destroyHighlight(entry)
        return
    end

    if entry.IsBot and esp.IgnoreBots then
        if visuals then visuals:HideAll() end
        destroyHighlight(entry)
        return
    end

    local valid, _, visState, worldDist = IsValidTarget(targetKey, VisualHelper.espOpts)
    local hl = entry.Highlight
    if not valid or not visState or not visuals then
        VisualHelper.espHideEntry(entry)
        return
    end

    local rootPart = entry.RootPart
    local rootPos = rootPart.Position
    local rootVP, rootOnScreen = camera:WorldToViewportPoint(rootPos)
    local sx, sy = rootVP.X, rootVP.Y

    local headInFront = false
    if rootVP.Z <= 0 then
        local headCheckPart = entry.Head or entry.Torso
        if headCheckPart and headCheckPart.Parent then
            headInFront = camera:WorldToViewportPoint(headCheckPart.Position).Z > 0
        end
    end
    local isBehind = (rootVP.Z <= 0) and (not headInFront)

    -- Fully behind the camera and no 360 alert requested: nothing can be drawn, skip all further work
    if isBehind and not esp.Alert360 then
        VisualHelper.espHideEntry(entry)
        return
    end

    local useVis = esp.ColorByVisibility
    local boxColor = useVis and visState.activeColor or Config.Colors.Box
    local tracerColor = useVis and visState.activeColor or Config.Colors.Tracer

    local boxValid, bx, by, bw, bh = false, 0, 0, 0, 0
    if (not isBehind) and (esp.BoxESP or esp.HealthBar or esp.ShowName or esp.TracerESP or esp.ShowDistance) then
        boxValid, bx, by, bw, bh = computeScreenBox(camera, entry, rootVP, worldDist)
        if boxValid then
            bx = math.floor(bx + 0.5)
            by = math.floor(by + 0.5)
            bw = math.floor(bw + 0.5)
            bh = math.floor(bh + 0.5)
        end
    end

    local hpRatio, shieldAmt, hpColor = 1, 0, nil
    if boxValid and (esp.HealthBar or esp.ShowHealthPercent) then
        local _, _, r, sh = getCharacterHealth(entry)
        hpRatio = math.floor(r * 100 + 0.5) / 100
        shieldAmt = sh
        hpColor = VisualHelper.healthColorQ(hpRatio)
    end

    -- Tracer (projection work only when a tracer is actually shown)
    local showTracer = esp.TracerESP and (not isBehind) and (rootOnScreen or boxValid)
    local tfx, tfy, ttx, tty = 0, 0, 0, 0
    if showTracer then
        if boxValid then
            ttx, tty = bx + bw * 0.5, by + bh
        else
            ttx, tty = sx, sy
        end
        local origin = esp.TracerOrigin
        if origin == "Top" then
            tfx, tfy = vw * 0.5, 0
            local headPart = getBodyAnchorPart(entry, "Head")
            if headPart and headPart.Parent then
                local hvp = camera:WorldToViewportPoint(headPart.Position)
                if hvp.Z > 0 then
                    ttx, tty = hvp.X, hvp.Y
                elseif boxValid then
                    ttx, tty = bx + bw * 0.5, by
                end
            elseif boxValid then
                ttx, tty = bx + bw * 0.5, by
            end
        elseif origin == "Center" then
            tfx, tfy = cx, cy
            local chestPart = getBodyAnchorPart(entry, "Chest")
            if chestPart and chestPart.Parent then
                local cvp = camera:WorldToViewportPoint(chestPart.Position)
                if cvp.Z > 0 then
                    ttx, tty = cvp.X, cvp.Y
                elseif boxValid then
                    ttx, tty = bx + bw * 0.5, by + bh * 0.45
                end
            elseif boxValid then
                ttx, tty = bx + bw * 0.5, by + bh * 0.45
            end
        else
            tfx, tfy = vw * 0.5, vh
            if boxValid then
                ttx, tty = bx + bw * 0.5, by + bh
            else
                local footPart = getBodyAnchorPart(entry, "Feet")
                if footPart and footPart.Parent then
                    local fvp = camera:WorldToViewportPoint(footPart.Position)
                    if fvp.Z > 0 then
                        ttx, tty = fvp.X, fvp.Y
                    end
                end
            end
        end
    end

    -- 360 alert arrow
    local showArrow = false
    local arrowX, arrowY, arrowAngle = 0, 0, 0
    local arrowColor = useVis and visState.activeColor or Config.Colors.Alert360
    if esp.Alert360 then
        local alertAllowed = (not esp.Alert360VisibleOnly) or visState.isVisible
        if alertAllowed then
            local ddx, ddy = sx - cx, sy - cy
            local distFromCenter = math.sqrt(ddx * ddx + ddy * ddy)
            local outOfFOV = isBehind or (not rootOnScreen) or (distFromCenter > Config.Aimbot.FOVRadius)
            if outOfFOV then
                local localSpace = camera.CFrame:PointToObjectSpace(rootPos)
                local dirX, dirY = localSpace.X, -localSpace.Y
                if (dirX * dirX + dirY * dirY) > 0.000001 then
                    showArrow = true
                    arrowAngle = math.atan2(dirY, dirX)
                    local ringR = math.min(esp.AlertRingRadius, math.min(vw, vh) * 0.42)
                    arrowX = cx + math.cos(arrowAngle) * ringR
                    arrowY = cy + math.sin(arrowAngle) * ringR
                end
            end
        end
    end

    -- Distance label anchor
    local feetX, feetY = 0, 0
    local showDist = false
    if esp.ShowDistance and (not isBehind) and (boxValid or rootOnScreen) then
        showDist = true
        feetX = boxValid and (bx + bw * 0.5) or sx
        feetY = boxValid and (by + bh + 3) or (sy + 12)
        if not boxValid then
            local footPart = getBodyAnchorPart(entry, "Feet")
            if footPart and footPart.Parent then
                local fvp = camera:WorldToViewportPoint(footPart.Position)
                if fvp.Z > 0 then
                    feetX = fvp.X
                    feetY = fvp.Y + 6
                end
            end
        end
        local di = math.floor(worldDist + 0.5)
        if entry.DistInt ~= di then
            entry.DistInt = di
            entry.DistStr = di .. "m"
        end
    end

    local S = VisualHelper.espState
    S.ShowBox = esp.BoxESP and boxValid
    S.BoxStyle = esp.BoxStyle
    S.BoxThickness = esp.BoxThickness
    S.BoxColor = boxColor
    S.BX = bx
    S.BY = by
    S.BW = bw
    S.BH = bh
    S.ShowHealth = esp.HealthBar and boxValid
    S.ShowHealthText = esp.ShowHealthPercent
    S.HealthRatio = hpRatio
    S.ShieldAmount = shieldAmt
    S.HealthColor = hpColor
    S.ShowName = esp.ShowName and boxValid
    S.NameText = (esp.ShowName and boxValid) and getEntryDisplayName(entry, targetKey) or ""
    S.ShowDist = showDist
    S.DistText = entry.DistStr or ""
    S.FeetX = feetX
    S.FeetY = feetY
    S.ShowTracer = showTracer
    S.TracerFX = tfx
    S.TracerFY = tfy
    S.TracerTX = ttx
    S.TracerTY = tty
    S.TracerColor = tracerColor
    S.LineThickness = esp.LineThickness
    S.Alert360Thickness = esp.Alert360Thickness
    S.ShowArrow = showArrow
    S.ArrowX = arrowX
    S.ArrowY = arrowY
    S.ArrowAngle = arrowAngle
    S.ArrowColor = arrowColor
    visuals:Render(S)
    VisualHelper.espDrawn = (VisualHelper.espDrawn or 0) + 1

    -- Highlight candidates (reused pooled tables, no per-frame allocation)
    if esp.HighlightESP then
        if (not esp.HighlightVisibleOnly) or visState.isVisible then
            local n = VisualHelper.espCandCount + 1
            VisualHelper.espCandCount = n
            local pool = VisualHelper.espCandPool
            local c = pool[n]
            if not c then
                c = {}
                pool[n] = c
            end
            c.Entry = entry
            c.IsBot = (entry.IsBot == true)
            c.OnScreen = (not isBehind) and (rootOnScreen or boxValid)
            c.Dist = worldDist
            c.ActiveColor = visState.activeColor
            VisualHelper.espCands[n] = c
        elseif hl and hl.Enabled then
            hl.Enabled = false
        end
    elseif hl and hl.Enabled then
        hl.Enabled = false
    end
end

local function updateAllESP(camera, viewportSize, screenCenter)
    local now = os.clock()
    local esp = Config.ESP

    -- ESP off: hide everything once, then cost nothing per frame
    if not esp.Enabled then
        VisualHelper.needVis = true
        if not State.EspAllHidden then
            State.EspAllHidden = true
            for _, entry in pairs(Registry) do
                pcall(VisualHelper.espHideEntry, entry)
            end
        end
        return
    end
    State.EspAllHidden = false
    VisualHelper.needVis = (esp.ColorByVisibility or esp.VisibleCheck or esp.HighlightESP or esp.HighlightVisibleOnly or esp.Alert360VisibleOnly) and true or false

    if esp.HighlightESP then
        if not HighlightContainer.Parent then
            local okHL = pcall(function()
                HighlightContainer.Parent = getHighlightParent()
            end)
            if not okHL or not HighlightContainer.Parent then
                HighlightContainer.Parent = OverlayGui
            end
        end
        VisualHelper.refreshExternalHighlightCount(now)
    end

    local O = VisualHelper.espOpts
    O.checkTeam = esp.TeamCheck
    O.checkVisible = esp.VisibleCheck
    O.ignoreBots = esp.IgnoreBots
    O.maxDistance = esp.MaxDistance
    O.camera = camera
    VisualHelper.espCandCount = 0
    VisualHelper.espDrawn = 0

    local vw, vh = viewportSize.X, viewportSize.Y
    local cx, cy = screenCenter.X, screenCenter.Y

    for targetKey, entry in pairs(Registry) do
        local okTarget, errTarget = pcall(VisualHelper.espProcessEntry, targetKey, entry, camera, vw, vh, cx, cy)
        if not okTarget then
            VisualHelper.diagErr("ESP", errTarget)
            pcall(VisualHelper.espHideEntry, entry)
        end
    end

    local n = VisualHelper.espCandCount
    if esp.HighlightESP and n > 0 then
        local cands = VisualHelper.espCands
        for i = #cands, n + 1, -1 do
            cands[i] = nil
        end
        local activeBudget = math.clamp(MAX_ACTIVE_HIGHLIGHTS - (State.ExternalHighlightCount or 0), 8, MAX_ACTIVE_HIGHLIGHTS)
        if n > 1 then
            table.sort(cands, VisualHelper.highlightCmp)
        end

        local dset = VisualHelper.dset
        local fillT = esp.HighlightFillTransparency
        local outT = esp.HighlightOutlineTransparency
        for idx = 1, n do
            local item = cands[idx]
            local entry = item.Entry
            local hl = entry.Highlight
            if idx <= activeBudget then
                local adornee = VisualHelper.resolveHighlightAdornee(entry)
                if adornee then
                    if not hl or not hl.Parent then
                        local ok, created = pcall(function()
                            local instance = Instance.new("Highlight")
                            instance.Name = "HlItem_" .. tostring(idx)
                            instance.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
                            instance.FillColor = item.ActiveColor
                            instance.OutlineColor = item.ActiveColor
                            instance.FillTransparency = fillT
                            instance.OutlineTransparency = outT
                            instance.Adornee = adornee
                            instance.Enabled = true
                            instance.Parent = HighlightContainer
                            return instance
                        end)
                        if ok and created then
                            entry.Highlight = created
                            hl = created
                            entry.HighlightDirty = false
                            entry.LastHighlightRefresh = now
                        else
                            hl = nil
                        end
                    end
                    if hl then
                        local needsRebind = (hl.Adornee ~= adornee) or (entry.HighlightDirty and (now - (entry.LastHighlightRefresh or 0)) >= 0.15)
                        if needsRebind then
                            hl.Adornee = nil
                            hl.Adornee = adornee
                            entry.HighlightDirty = false
                            entry.LastHighlightRefresh = now
                        end
                        dset(hl, "DepthMode", Enum.HighlightDepthMode.AlwaysOnTop)
                        dset(hl, "FillColor", item.ActiveColor)
                        dset(hl, "OutlineColor", item.ActiveColor)
                        dset(hl, "FillTransparency", fillT)
                        dset(hl, "OutlineTransparency", outT)
                        if not hl.Enabled then hl.Enabled = true end
                    end
                elseif hl and hl.Enabled then
                    hl.Enabled = false
                end
            elseif hl and hl.Enabled then
                -- over budget: keep the instance for reuse instead of destroying/recreating it
                hl.Enabled = false
            end
        end
    end
end

-- ============================================================================
-- [SECTION 7] AIMBOT WITH KINEMATIC PREDICTION (WIRED TO ISVALIDTARGET)
-- ============================================================================
addConnection(UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then
        return
    end
    if input.UserInputType == Enum.UserInputType.MouseButton2 or input.KeyCode == Enum.KeyCode.E then
        State.IsHoldingAim = true
    end
end))

addConnection(UserInputService.InputEnded:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton2 or input.KeyCode == Enum.KeyCode.E then
        State.IsHoldingAim = false
    end
end))

local function isAimbotInputActive()
    if not Config.Aimbot.Enabled then
        return false
    end
    if Config.Aimbot.ActivationMode == "Hold" then
        return State.IsHoldingAim
    end
    return true
end

local function findMatchingBonePosition(entry, mode, camera, screenCenter, maxAnchorPos)
    local bones = entry and entry.Bones
    if not bones or #bones == 0 then
        return nil
    end
    local bestPos = nil
    local bestScore = math.huge
    for _, bone in ipairs(bones) do
        if bone and bone.Parent then
            local bn = string.lower(bone.Name)
            local matches = false
            if mode == "Head" then
                matches = string.find(bn, "head", 1, true) ~= nil
                    or string.find(bn, "skull", 1, true) ~= nil
                    or string.find(bn, "neck", 1, true) ~= nil
            elseif mode == "Chest" then
                matches = string.find(bn, "chest", 1, true) ~= nil
                    or string.find(bn, "upper", 1, true) ~= nil
                    or string.find(bn, "torso", 1, true) ~= nil
                    or string.find(bn, "spine", 1, true) ~= nil
            elseif mode == "Closest" then
                matches = true
            end
            if matches then
                local okPos, bPos = pcall(function()
                    return bone.TransformedWorldCFrame.Position
                end)
                if okPos and isFiniteVector3(bPos) then
                    if (not maxAnchorPos) or (bPos - maxAnchorPos).Magnitude <= 28 then
                        if mode == "Closest" and camera and screenCenter then
                            local vp, onScreen = camera:WorldToViewportPoint(bPos)
                            if vp.Z > 0 and onScreen then
                                local sd = (Vector2.new(vp.X, vp.Y) - screenCenter).Magnitude
                                if sd < bestScore then
                                    bestScore = sd
                                    bestPos = bPos
                                end
                            end
                        else
                            return bPos
                        end
                    end
                end
            end
        end
    end
    return bestPos
end

local function getAimPartForEntry(entry, camera, screenCenter)
    local mode = Config.Aimbot.TargetPart
    if mode == "Head" then
        return getBodyAnchorPart(entry, "Head")
    elseif mode == "Chest" then
        return getBodyAnchorPart(entry, "Chest")
    elseif mode == "HumanoidRootPart" then
        return getBodyAnchorPart(entry, "Root")
    else
        -- Throttled: re-pick the closest part at most ~16x/sec per target (was: every frame, with a raycast per part)
        local now = os.clock()
        local cachedPart = entry.AimPartCache
        if cachedPart and cachedPart.Parent and entry.AimPartExp and now < entry.AimPartExp
            and entry.AimPartChar == entry.Character and entry.AimPartVis == Config.Aimbot.VisibleCheck then
            return cachedPart
        end

        local cands = entry.TargetCandidates
        local bestPart = nil
        local bestDist = math.huge
        local bestVisPart = nil
        local bestVisDist = math.huge
        local visCheck = Config.Aimbot.VisibleCheck
        local seen = VisualHelper.seenScratch
        VisualHelper.tclear(seen)
        local rig = entry.RigParts
        local total = #rig + 4
        local scx, scy = screenCenter.X, screenCenter.Y
        for i = 1, total do
            local part
            if i == 1 then
                part = entry.Head
            elseif i == 2 then
                part = entry.Torso
            elseif i == 3 then
                part = cands.HumanoidRootPart
            elseif i == 4 then
                part = entry.RootPart
            else
                part = rig[i - 4]
            end
            if part and part.Parent and not seen[part] then
                local pos = part.Position
                if isFiniteVector3(pos) then
                    seen[part] = true
                    local vp, onScreen = camera:WorldToViewportPoint(pos)
                    if vp.Z > 0 then
                        local ddx, ddy = vp.X - scx, vp.Y - scy
                        local dist = math.sqrt(ddx * ddx + ddy * ddy)
                        if not onScreen then
                            dist = dist + 2000
                        end
                        if dist < bestDist then
                            bestDist = dist
                            bestPart = part
                        end
                        if visCheck and onScreen and dist < bestVisDist then
                            if VisualHelper.cachedPartVisible(entry, camera, part, 0.05) then
                                bestVisDist = dist
                                bestVisPart = part
                            end
                        end
                    end
                end
            end
        end
        local result = bestVisPart or bestPart or entry.RootPart
        entry.AimPartCache = result
        entry.AimPartExp = now + 0.06
        entry.AimPartChar = entry.Character
        entry.AimPartVis = visCheck
        return result
    end
end

local function getAimWorldPosition(entry, aimPart, camera, screenCenter)
    if not entry or not aimPart or not aimPart.Parent then
        return nil
    end
    local basePos = aimPart.Position
    if not isFiniteVector3(basePos) then
        return nil
    end
    local mode = Config.Aimbot.TargetPart
    if entry.Bones and #entry.Bones > 0 and (mode == "Head" or mode == "Chest" or mode == "Closest") then
        if #entry.RigParts <= 3 or (mode == "Head" and not entry.TargetCandidates.Head) then
            local bonePos = findMatchingBonePosition(entry, mode, camera, screenCenter, basePos)
            if bonePos then
                return bonePos
            end
        end
    end
    if mode == "Head" and aimPart == entry.RootPart and not entry.TargetCandidates.Head and aimPart.Size.Y >= 2.2 then
        basePos = basePos + Vector3.new(0, math.min(aimPart.Size.Y * 0.28, 1.8), 0)
    end
    return basePos
end

local function getOneWayPingSeconds()
    if not StatsService then
        return 0.032
    end
    local ok, pingMs = pcall(function()
        return StatsService.Network.ServerStatsItem["Data Ping"]:GetValue()
    end)
    if ok and isFiniteNumber(pingMs) and pingMs > 0 then
        return math.clamp(pingMs / 2000, 0.005, 0.14)
    end
    return 0.032
end

local function getLocalPingSeconds()
    if not Config.Aimbot.PingCompensation or not StatsService then
        return 0
    end
    return getOneWayPingSeconds() * 0.72
end

local function resolveTargetVelocity(entry, part, targetPos, dt, readOnly)
    if readOnly then
        if isFiniteVector3(entry.EstimatedVel) and entry.EstimatedVel.Magnitude > 0.05 then
            return entry.EstimatedVel
        end
        local roPhys = Vector3.zero
        pcall(function()
            roPhys = part.AssemblyLinearVelocity
        end)
        if isFiniteVector3(roPhys) and roPhys.Magnitude <= 140 then
            local roY = (math.abs(roPhys.Y) < 1.8) and 0 or (math.clamp(roPhys.Y, -55, 55) * 0.35)
            return Vector3.new(roPhys.X, roY, roPhys.Z)
        end
        return Vector3.zero
    end

    if entry.LastVelFrame == State.FrameIndex and entry.LastTrackedPart == part and isFiniteVector3(entry.EstimatedVel) then
        return entry.EstimatedVel
    end
    entry.LastVelFrame = State.FrameIndex

    local pos = isFiniteVector3(targetPos) and targetPos or part.Position
    if not isFiniteVector3(pos) then
        return Vector3.zero
    end

    local hasFrameVel = false
    local frameVel = Vector3.zero
    if entry.LastTrackedPart == part and entry.LastTrackedPos and dt > 0.0005 then
        local deltaPos = pos - entry.LastTrackedPos
        if isFiniteVector3(deltaPos) and deltaPos.Magnitude < 18 then
            frameVel = deltaPos / dt
            hasFrameVel = true
        end
    end
    entry.LastTrackedPart = part
    entry.LastTrackedPos = pos

    local physVel = Vector3.zero
    pcall(function()
        physVel = part.AssemblyLinearVelocity
    end)
    local validPhys = isFiniteVector3(physVel) and physVel.Magnitude <= 140

    local rawVel = Vector3.zero
    if validPhys and hasFrameVel then
        if physVel.Magnitude < 0.8 and frameVel.Magnitude < 0.8 then
            rawVel = Vector3.zero
        elseif physVel.Magnitude >= 0.4 and frameVel.Magnitude >= 0.4 then
            rawVel = physVel:Lerp(frameVel, 0.35)
        elseif frameVel.Magnitude >= 1.0 then
            rawVel = frameVel
        else
            rawVel = physVel
        end
    elseif validPhys then
        rawVel = physVel
    elseif hasFrameVel then
        rawVel = frameVel
    end

    if not isFiniteVector3(rawVel) or rawVel.Magnitude > 140 then
        rawVel = Vector3.zero
    end

    local horiz = Vector3.new(rawVel.X, 0, rawVel.Z)
    if horiz.Magnitude < 0.85 then
        horiz = Vector3.zero
    elseif horiz.Magnitude > 115 then
        horiz = horiz.Unit * 115
    end
    local clampedY = (math.abs(rawVel.Y) < 1.8) and 0 or (math.clamp(rawVel.Y, -55, 55) * 0.35)
    local safeVel = Vector3.new(horiz.X, clampedY, horiz.Z)

    -- Snap immediately on ADAD strafe reversal or sudden stop so aim never overshoots past the enemy
    local prevVel = entry.EstimatedVel
    local blend = 0.56
    if safeVel.Magnitude < 1.25 then
        entry.EstimatedVel = prevVel:Lerp(Vector3.zero, 0.84)
        if entry.EstimatedVel.Magnitude < 0.35 then
            entry.EstimatedVel = Vector3.zero
        end
    elseif isFiniteVector3(prevVel) and prevVel.Magnitude > 2.5 and prevVel:Dot(safeVel) < -3.0 then
        entry.EstimatedVel = safeVel * 0.72
    else
        entry.EstimatedVel = prevVel:Lerp(safeVel, blend)
    end
    if not isFiniteVector3(entry.EstimatedVel) then
        entry.EstimatedVel = Vector3.zero
    end
    return entry.EstimatedVel
end

local function evaluateAimCandidate(targetKey, camera, screenCenter)
    if not targetKey or targetKey == LocalPlayer then
        return false, nil, nil, math.huge, math.huge
    end
    local entry = Registry[targetKey]
    if not entry or VisualHelper.isLocalTargetOrOwned(targetKey, entry) then
        return false, nil, nil, math.huge, math.huge
    end

    -- Cheap rejects BEFORE choosing an aim part (dead / teammate / out of range / far outside the FOV circle)
    if not isEntryAlive(entry) then
        return false, nil, nil, math.huge, math.huge
    end
    local aimCfg = Config.Aimbot
    if aimCfg.TeamCheck and IsTeammate(targetKey, entry) then
        return false, nil, nil, math.huge, math.huge
    end
    if aimCfg.IgnoreBots and entry.IsBot == true and entry.Player == nil then
        return false, nil, nil, math.huge, math.huge
    end
    local rootForCull = entry.RootPart
    if not rootForCull or not rootForCull.Parent then
        return false, nil, nil, math.huge, math.huge
    end
    if not (entry.Bones and #entry.Bones > 0) then
        local rp = rootForCull.Position
        if (rp - camera.CFrame.Position).Magnitude > (aimCfg.MaxDistance + 10) then
            return false, nil, nil, math.huge, math.huge
        end
        local cvp = camera:WorldToViewportPoint(rp)
        if cvp.Z < -10 then
            return false, nil, nil, math.huge, math.huge
        end
        local pxPerStud = camera.ViewportSize.Y / (2 * math.tan(math.rad(camera.FieldOfView) * 0.5) * math.max(cvp.Z, 1))
        local cdx, cdy = cvp.X - screenCenter.X, cvp.Y - screenCenter.Y
        local lim = aimCfg.FOVRadius + 8 * pxPerStud + 4
        if cdx * cdx + cdy * cdy > lim * lim then
            return false, nil, nil, math.huge, math.huge
        end
    end

    local aimPart = getAimPartForEntry(entry, camera, screenCenter)
    local aimWorldPos = getAimWorldPosition(entry, aimPart, camera, screenCenter)
    if not aimPart or not aimPart.Parent or not aimWorldPos then
        return false, nil, nil, math.huge, math.huge
    end

    local vp, onScreen = camera:WorldToViewportPoint(aimWorldPos)
    if vp.Z <= 0.1 or not onScreen or not isFiniteNumber(vp.X) or not isFiniteNumber(vp.Y) then
        return false, nil, nil, math.huge, math.huge
    end

    local screenDist = (Vector2.new(vp.X, vp.Y) - screenCenter).Magnitude
    if not isFiniteNumber(screenDist) or screenDist > Config.Aimbot.FOVRadius then
        return false, nil, nil, math.huge, math.huge
    end

    local valid, _, _, worldDist = IsValidTarget(targetKey, {
        checkTeam = Config.Aimbot.TeamCheck,
        checkVisible = Config.Aimbot.VisibleCheck,
        ignoreBots = Config.Aimbot.IgnoreBots,
        maxDistance = Config.Aimbot.MaxDistance,
        camera = camera,
        targetPart = aimPart,
    })

    if not valid then
        return false, nil, nil, math.huge, math.huge
    end

    return true, entry, aimPart, screenDist, worldDist
end

function VisualHelper.raycastSolidMovementPath(origin, offsetVec, targetCharacter)
    if not isFiniteVector3(origin) or not isFiniteVector3(offsetVec) or offsetVec.Magnitude < 0.04 then
        return nil
    end
    local filterList = VisualHelper.moveFilter
    VisualHelper.tclear(filterList)
    filterList[1] = OverlayGui
    filterList[2] = HighlightContainer
    if targetCharacter then
        table.insert(filterList, targetCharacter)
    end
    if State.LocalCharacter then
        table.insert(filterList, State.LocalCharacter)
    end
    if LocalPlayer.Character and LocalPlayer.Character ~= State.LocalCharacter then
        table.insert(filterList, LocalPlayer.Character)
    end
    local cam = State.Camera or Workspace.CurrentCamera
    if cam then
        table.insert(filterList, cam)
    end

    RayParams.FilterType = Enum.RaycastFilterType.Exclude
    RayParams.IgnoreWater = Config.ESP.IgnoreGlassWater
    local currentOrigin = origin
    local dirUnit = offsetVec.Unit
    local totalLen = offsetVec.Magnitude

    for _ = 1, 6 do
        local covered = (currentOrigin - origin).Magnitude
        local remaining = totalLen - covered
        if remaining <= 0.03 then
            return nil
        end
        RayParams.FilterDescendantsInstances = filterList
        local res = Workspace:Raycast(currentOrigin, dirUnit * remaining, RayParams)
        if not res or not res.Instance then
            return nil
        end
        if VisualHelper.isRayPartNonBlocking(res.Instance, 999, false) then
            table.insert(filterList, res.Instance)
            local stepDist = (res.Position - currentOrigin).Magnitude
            currentOrigin = currentOrigin + dirUnit * math.min(stepDist + 0.015, remaining)
        else
            return res
        end
    end
    return nil
end

function VisualHelper.clampPredictedToEnvironment(entry, basePos, predOffset, camera)
    if not isFiniteVector3(predOffset) or predOffset.Magnitude < 0.05 then
        return basePos + (isFiniteVector3(predOffset) and predOffset or Vector3.zero)
    end

    local candidateOffset = predOffset
    local char = entry and entry.Character or nil
    local wallHit = VisualHelper.raycastSolidMovementPath(basePos, candidateOffset, char)
    if wallHit then
        local hitDist = (wallHit.Position - basePos).Magnitude
        local safeStop = math.max(0, hitDist - math.min(0.65, hitDist * 0.35))
        local stopOffset = candidateOffset.Unit * safeStop
        local leftover = candidateOffset - stopOffset
        local n = wallHit.Normal
        if math.abs(n.Y) < 0.65 then
            local flatN = Vector3.new(n.X, 0, n.Z)
            if flatN.Magnitude > 0.01 then
                n = flatN.Unit
            end
        end
        local slideVec = leftover - n * leftover:Dot(n)
        if slideVec.Magnitude > 0.04 then
            local slideOrigin = basePos + stopOffset
            local slideHit = VisualHelper.raycastSolidMovementPath(slideOrigin, slideVec, char)
            if slideHit then
                local sDist = (slideHit.Position - slideOrigin).Magnitude
                local safeSlide = math.max(0, sDist - math.min(0.45, sDist * 0.35))
                slideVec = slideVec.Unit * safeSlide
            end
            candidateOffset = stopOffset + slideVec
        else
            candidateOffset = stopOffset
        end
    end

    local predictedPos = basePos + candidateOffset
    if camera and char and isFiniteVector3(predictedPos) then
        -- Peek protection: if enemy's body is visible around cover but predicted lead enters the wall beside them, pull back onto exposed edge
        if raycastPointVisible(camera, char, basePos) and not raycastPointVisible(camera, char, predictedPos) then
            local resolved = basePos
            for _, frac in ipairs({0.72, 0.45, 0.22}) do
                local probe = basePos:Lerp(predictedPos, frac)
                if raycastPointVisible(camera, char, probe) then
                    resolved = probe
                    break
                end
            end
            predictedPos = resolved
        end
    end

    return isFiniteVector3(predictedPos) and predictedPos or basePos
end

local function computePredictedTargetPoint(entry, part, basePos, worldDist, dt, readOnly, camera, skipEnvCheck)
    local velocity = resolveTargetVelocity(entry, part, basePos, dt, readOnly)
    local horizSpeed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
    local cam = camera or State.Camera or Workspace.CurrentCamera
    local camPos = cam and cam.CFrame.Position or basePos
    local projSpeed = Config.Aimbot.ProjectileSpeed

    local leadTime = 0
    if projSpeed > 0 then
        -- 2-iteration ballistic intercept solve so moving targets are met cleanly without under-leading
        local t = worldDist / projSpeed
        if isFiniteVector3(camPos) then
            for _ = 1, 2 do
                local estPos = basePos + velocity * math.min(t, 1.35)
                t = (estPos - camPos).Magnitude / projSpeed
            end
        end
        local extraLead = Config.Aimbot.AutoPredict
            and (getOneWayPingSeconds() * 0.48)
            or (Config.Aimbot.Prediction * 0.5 + getLocalPingSeconds())
        leadTime = math.clamp(t + extraLead, 0, 1.35)
    elseif Config.Aimbot.AutoPredict then
        if horizSpeed < 1.6 and math.abs(velocity.Y) < 2.5 then
            leadTime = 0
        else
            local oneWay = getOneWayPingSeconds()
            local distMicro = math.clamp(worldDist / 4500, 0, 0.025)
            local speedFactor = math.clamp(0.55 + (horizSpeed / 90), 0.55, 0.92)
            leadTime = math.clamp((oneWay * 0.78 + distMicro) * speedFactor, 0.004, 0.095)
        end
    else
        leadTime = math.clamp(Config.Aimbot.Prediction + getLocalPingSeconds(), 0, 0.35)
    end

    local predOffset = velocity * leadTime
    local maxOffset = (projSpeed > 0) and math.clamp(worldDist * 0.35, 16, 42) or 10
    if not isFiniteVector3(predOffset) then
        predOffset = Vector3.zero
    elseif predOffset.Magnitude > maxOffset then
        predOffset = predOffset.Unit * maxOffset
    end

    local predictedPos
    if skipEnvCheck then
        predictedPos = basePos + predOffset
    else
        predictedPos = VisualHelper.clampPredictedToEnvironment(entry, basePos, predOffset, cam)
    end
    if not isFiniteVector3(predictedPos) then
        return basePos, leadTime
    end
    return predictedPos, leadTime
end

local function updateAimbot(camera, screenCenter, dt)
    if not Config.Aimbot.Enabled or not isAimbotInputActive() then
        State.CurrentAimTarget = nil
        State.CurrentAimPart = nil
        State.CurrentAimPredictedPos = nil
        return
    end

    local chosenEntry = nil
    local chosenPart = nil
    local chosenDist = 0

    if Config.Aimbot.StickyTarget and State.CurrentAimTarget then
        local okCall, ok, entry, part, _, worldDist = pcall(evaluateAimCandidate, State.CurrentAimTarget, camera, screenCenter)
        if okCall and ok and entry and part then
            chosenEntry = entry
            chosenPart = part
            chosenDist = worldDist
        else
            State.CurrentAimTarget = nil
        end
    end

    if not chosenPart then
        local bestScreenDist = math.huge
        local bestKey = nil
        local bestEntry = nil
        local bestPart = nil
        local bestWorldDist = 0

        for targetKey, entry in pairs(Registry) do
            if targetKey ~= LocalPlayer and not VisualHelper.isLocalTargetOrOwned(targetKey, entry) then
                local okCall, ok, candEntry, part, screenDist, worldDist = pcall(evaluateAimCandidate, targetKey, camera, screenCenter)
                if okCall and ok and candEntry and part and screenDist < bestScreenDist then
                    bestScreenDist = screenDist
                    bestKey = targetKey
                    bestEntry = candEntry
                    bestPart = part
                    bestWorldDist = worldDist
                end
            end
        end

        State.CurrentAimTarget = bestKey
        chosenEntry = bestEntry
        chosenPart = bestPart
        chosenDist = bestWorldDist
    end

    if not chosenPart or not chosenEntry then
        State.CurrentAimPart = nil
        State.CurrentAimPredictedPos = nil
        return
    end

    local camPos = camera.CFrame.Position
    local aimBasePos = getAimWorldPosition(chosenEntry, chosenPart, camera, screenCenter)
    if not isFiniteVector3(camPos) or not aimBasePos then
        State.CurrentAimPart = nil
        State.CurrentAimPredictedPos = nil
        return
    end

    local predictedPos = computePredictedTargetPoint(chosenEntry, chosenPart, aimBasePos, chosenDist, dt, false, camera, false)
    State.CurrentAimPart = chosenPart
    State.CurrentAimPredictedPos = predictedPos
    State.CurrentAimFrame = State.FrameIndex

    local aimDelta = predictedPos - camPos
    if (not isFiniteVector3(predictedPos)) or aimDelta.Magnitude < 0.4 then
        return
    end

    local targetCFrame = CFrame.lookAt(camPos, predictedPos)
    local smoothness = math.clamp(Config.Aimbot.Smoothness, 1, 20)
    if smoothness <= 1.05 then
        camera.CFrame = targetCFrame
    else
        local stepAlpha = math.clamp(1 / smoothness, 0.04, 1)
        local alpha = 1 - math.pow(1 - stepAlpha, math.clamp(dt * 60, 0.25, 3))
        camera.CFrame = camera.CFrame:Lerp(targetCFrame, alpha)
    end
end

-- ============================================================================
-- Trigger Bot Engine (100% Touch-Safe: VirtualInputManager / firesignal / Tool:Activate)
-- ============================================================================
local TriggerEngine = {
    FireSignalCandidates = {},
    ActiveFireIdx = 1,
    FireSignalStatus = "Scanning...",
    ToolCandidates = {},
    ActiveToolIdx = 1,
    ToolCallStatus = "Scanning...",
    LastScanTime = 0,
    ConsecutiveZeroResponse = 0,
    LastConfirmedKey = "",
    UiListeners = {},
}

function TriggerEngine.notifyUi()
    for _, cb in ipairs(TriggerEngine.UiListeners) do
        pcall(cb)
    end
end

function TriggerEngine.getStablePath(inst)
    if not inst or not inst.Parent then
        return ""
    end
    local parts = {}
    local cur = inst
    local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    local bp = LocalPlayer:FindFirstChildOfClass("Backpack")
    for _ = 1, 14 do
        if not cur then break end
        if cur == pg then
            table.insert(parts, 1, "PlayerGui")
            break
        elseif cur == bp then
            table.insert(parts, 1, "Backpack")
            break
        elseif State.LocalCharacter and cur == State.LocalCharacter then
            table.insert(parts, 1, "Character")
            break
        elseif cur == LocalPlayer then
            table.insert(parts, 1, "LocalPlayer")
            break
        elseif cur == game then
            break
        end
        table.insert(parts, 1, cur.Name)
        cur = cur.Parent
    end
    return table.concat(parts, ".")
end

function TriggerEngine.isOwnOrSystemGui(obj)
    if not obj then return true end
    if State.MainGui and obj:IsDescendantOf(State.MainGui) then return true end
    if State.OverlayGui and obj:IsDescendantOf(State.OverlayGui) then return true end
    if obj:FindFirstAncestor("TouchGui") ~= nil then return true end
    local cur = obj
    while cur do
        if cur:IsA("ScreenGui") then
            local n = string.lower(cur.Name)
            if string.find(n, "team_aki", 1, true) or n == "touchgui" or n == "chat" or n == "freecam" then
                return true
            end
            if not cur.Enabled then
                return true
            end
        elseif cur:IsA("GuiObject") and cur.Visible == false then
            return true
        end
        cur = cur.Parent
    end
    return false
end

function TriggerEngine.countEnabledConnections(sig)
    if not sig or type(getconnections) ~= "function" then
        return 0
    end
    local ok, conns = pcall(getconnections, sig)
    if not ok or type(conns) ~= "table" then
        return 0
    end
    local count = 0
    for _, c in ipairs(conns) do
        if c and c.Enabled ~= false then
            count = count + 1
        end
    end
    return count
end

function TriggerEngine.invokeSignalSafe(sig, ...)
    if not sig then
        return false
    end
    local argCount = select("#", ...)
    local args = {...}
    local invoked = false

    if type(firesignal) == "function" then
        local okFire = pcall(function()
            firesignal(sig, unpackFn(args, 1, argCount))
        end)
        if okFire then
            invoked = true
        end
    end

    if (not invoked) and type(getconnections) == "function" then
        local okConns, conns = pcall(getconnections, sig)
        if okConns and type(conns) == "table" then
            for _, conn in ipairs(conns) do
                if conn and conn.Enabled ~= false then
                    local okCall = pcall(function()
                        if type(conn.Fire) == "function" then
                            task.spawn(function()
                                pcall(conn.Fire, conn, unpackFn(args, 1, argCount))
                            end)
                            invoked = true
                        elseif type(conn.Function) == "function" then
                            task.spawn(conn.Function, unpackFn(args, 1, argCount))
                            invoked = true
                        end
                    end)
                    if okCall then
                        invoked = true
                    end
                end
            end
        end
    end

    return invoked
end

function TriggerEngine.makeFakeTouchInput(x, y, isBegin)
    return {
        UserInputType = Enum.UserInputType.Touch,
        UserInputState = isBegin and Enum.UserInputState.Begin or Enum.UserInputState.End,
        KeyCode = Enum.KeyCode.Unknown,
        Position = Vector3.new(x or 0, y or 0, 0),
        Delta = Vector3.zero,
        IsModifierKeyDown = function()
            return false
        end,
        IsA = function(_, cls)
            return cls == "InputObject" or cls == "Instance"
        end,
    }
end

TriggerEngine.POSITIVE_FIRE_WORDS = {
    "fire", "shoot", "shot", "attack", "trigger", "primary", "gun", "weapon",
    "m1", "blast", "slash", "swing", "punch", "combat", "use", "action", "hit",
}

TriggerEngine.NEGATIVE_UI_WORDS = {
    "shop", "store", "menu", "setting", "chat", "emote", "inventory", "backpack",
    "jump", "crouch", "prone", "slide", "sprint", "run", "reload", "aim", "ads",
    "scope", "zoom", "drop", "leaderboard", "spectate", "close", "exit", "cancel",
    "buy", "crate", "case", "pet", "trade", "wardrobe", "customize", "switch",
}

function TriggerEngine.scoreFireButton(btn, viewportSize)
    local combined = string.lower(btn.Name .. " " .. (btn.Parent and btn.Parent.Name or ""))
    pcall(function()
        if btn:IsA("TextButton") and type(btn.Text) == "string" then
            combined = combined .. " " .. string.lower(btn.Text)
        end
        for _, ch in ipairs(btn:GetChildren()) do
            if ch:IsA("TextLabel") and type(ch.Text) == "string" then
                combined = combined .. " " .. string.lower(ch.Text)
            end
        end
    end)

    for _, neg in ipairs(TriggerEngine.NEGATIVE_UI_WORDS) do
        if string.find(combined, neg, 1, true) then
            return -100
        end
    end

    local score = 0
    for _, pos in ipairs(TriggerEngine.POSITIVE_FIRE_WORDS) do
        if string.find(combined, pos, 1, true) then
            score = score + 35
        end
    end

    local absPos = btn.AbsolutePosition
    local absSize = btn.AbsoluteSize
    if absSize.X < 18 or absSize.Y < 18 then
        return -50
    end
    if viewportSize and viewportSize.X > 0 and absPos.X >= viewportSize.X * 0.48 then
        score = score + 14
    end
    if absSize.X >= 36 and absSize.X <= 190 and absSize.Y >= 36 and absSize.Y <= 190 then
        score = score + 10
    end
    if btn.Active ~= false then
        score = score + 6
    end
    return score
end

function TriggerEngine.scanFireSignals()
    local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    local list = {}
    local savedKey = Config.TriggerBot.SavedFireSignalKey or ""
    local broken = Config.TriggerBot.BrokenFireSignals or {}
    local vp = (State.Camera and State.Camera.ViewportSize) or Vector2.new(1280, 720)

    if pg then
        for _, desc in ipairs(pg:GetDescendants()) do
            if desc:IsA("GuiButton") and (not TriggerEngine.isOwnOrSystemGui(desc)) then
                local baseScore = TriggerEngine.scoreFireButton(desc, vp)
                if baseScore > 0 then
                    local path = TriggerEngine.getStablePath(desc)
                    local sigDefs = {
                        { Name = "MouseButton1Down", Sig = desc.MouseButton1Down, Bonus = 8 },
                        { Name = "Activated", Sig = desc.Activated, Bonus = 7 },
                        { Name = "MouseButton1Click", Sig = desc.MouseButton1Click, Bonus = 6 },
                        { Name = "TouchTap", Sig = desc.TouchTap, Bonus = 5 },
                        { Name = "InputBegan", Sig = desc.InputBegan, Bonus = 3 },
                    }
                    for _, sdef in ipairs(sigDefs) do
                        local connCount = TriggerEngine.countEnabledConnections(sdef.Sig)
                        if connCount > 0 or sdef.Name == "Activated" or sdef.Name == "MouseButton1Down" then
                            local key = path .. "::" .. sdef.Name
                            local isBroken = (broken[key] == true)
                            local totalScore = baseScore + sdef.Bonus + math.min(connCount * 8, 24)
                            if key == savedKey and (not isBroken) then
                                totalScore = totalScore + 5000
                            end
                            if not isBroken then
                                table.insert(list, {
                                    Key = key,
                                    Label = desc.Name .. " -> " .. sdef.Name,
                                    Button = desc,
                                    SignalName = sdef.Name,
                                    Signal = sdef.Sig,
                                    ConnCount = connCount,
                                    Score = totalScore,
                                    Confirmed = (key == savedKey and savedKey ~= ""),
                                })
                            end
                        end
                    end
                end
            end
        end
    end

    table.sort(list, function(a, b)
        if a.Score ~= b.Score then
            return a.Score > b.Score
        end
        return a.Key < b.Key
    end)

    -- Cap candidate list to top 16 ranked calls
    while #list > 16 do
        table.remove(list)
    end

    TriggerEngine.FireSignalCandidates = list
    if #list == 0 then
        TriggerEngine.ActiveFireIdx = 1
        TriggerEngine.FireSignalStatus = "No fire button signals found"
    else
        if TriggerEngine.ActiveFireIdx > #list or TriggerEngine.ActiveFireIdx < 1 then
            TriggerEngine.ActiveFireIdx = 1
        end
        local active = list[TriggerEngine.ActiveFireIdx]
        if active.Confirmed then
            TriggerEngine.FireSignalStatus = "Saved: " .. active.Label
        else
            TriggerEngine.FireSignalStatus = string.format("#%d Auto: %s", TriggerEngine.ActiveFireIdx, active.Label)
        end
    end
    TriggerEngine.notifyUi()
end

function TriggerEngine.scanToolCalls()
    local list = {}
    local savedKey = Config.TriggerBot.SavedToolCallKey or ""
    local broken = Config.TriggerBot.BrokenToolCalls or {}

    local toolEntries = {}
    local localChar = State.LocalCharacter or LocalPlayer.Character
    if localChar then
        for _, ch in ipairs(localChar:GetChildren()) do
            if ch:IsA("Tool") then
                table.insert(toolEntries, { Tool = ch, Equipped = true })
            end
        end
    end
    local bp = LocalPlayer:FindFirstChildOfClass("Backpack")
    if bp then
        for _, ch in ipairs(bp:GetChildren()) do
            if ch:IsA("Tool") then
                table.insert(toolEntries, { Tool = ch, Equipped = false })
            end
        end
    end

    for _, tinfo in ipairs(toolEntries) do
        local tool = tinfo.Tool
        local eqBonus = tinfo.Equipped and 60 or 10

        -- Candidate 1: Native Tool:Activate()
        do
            local key = "Tool:" .. tool.Name .. "::Activate"
            if not broken[key] then
                local score = 100 + eqBonus + ((key == savedKey) and 5000 or 0)
                table.insert(list, {
                    Key = key,
                    Label = tool.Name .. ":Activate()",
                    Kind = "Activate",
                    Tool = tool,
                    Equipped = tinfo.Equipped,
                    Score = score,
                    Confirmed = (key == savedKey and savedKey ~= ""),
                })
            end
        end

        -- Candidate 2: Tool.Activated signal via firesignal/getconnections
        local actCount = TriggerEngine.countEnabledConnections(tool.Activated)
        if actCount > 0 then
            local key = "Tool:" .. tool.Name .. "::ActivatedSignal"
            if not broken[key] then
                local score = 88 + eqBonus + math.min(actCount * 6, 18) + ((key == savedKey) and 5000 or 0)
                table.insert(list, {
                    Key = key,
                    Label = tool.Name .. ".Activated",
                    Kind = "ActivatedSignal",
                    Tool = tool,
                    Signal = tool.Activated,
                    Equipped = tinfo.Equipped,
                    Score = score,
                    Confirmed = (key == savedKey and savedKey ~= ""),
                })
            end
        end

        -- Candidate 3: Tool child BindableEvent / Activation Remote or MouseButton1Click hooks
        for _, desc in ipairs(tool:GetDescendants()) do
            if desc:IsA("BindableEvent") then
                local dn = string.lower(desc.Name)
                if string.find(dn, "fire", 1, true) or string.find(dn, "shoot", 1, true) or string.find(dn, "attack", 1, true) or string.find(dn, "activate", 1, true) then
                    local key = "Tool:" .. tool.Name .. "::Bindable:" .. desc.Name
                    if not broken[key] then
                        local score = 70 + eqBonus + ((key == savedKey) and 5000 or 0)
                        table.insert(list, {
                            Key = key,
                            Label = tool.Name .. " -> " .. desc.Name .. ":Fire()",
                            Kind = "Bindable",
                            Tool = tool,
                            Bindable = desc,
                            Equipped = tinfo.Equipped,
                            Score = score,
                            Confirmed = (key == savedKey and savedKey ~= ""),
                        })
                    end
                end
            end
        end
    end

    table.sort(list, function(a, b)
        if a.Score ~= b.Score then
            return a.Score > b.Score
        end
        return a.Key < b.Key
    end)

    while #list > 14 do
        table.remove(list)
    end

    TriggerEngine.ToolCandidates = list
    if #list == 0 then
        TriggerEngine.ActiveToolIdx = 1
        TriggerEngine.ToolCallStatus = "Equip or hold a Tool to scan"
    else
        if TriggerEngine.ActiveToolIdx > #list or TriggerEngine.ActiveToolIdx < 1 then
            TriggerEngine.ActiveToolIdx = 1
        end
        local active = list[TriggerEngine.ActiveToolIdx]
        if active.Confirmed then
            TriggerEngine.ToolCallStatus = "Saved: " .. active.Label
        else
            TriggerEngine.ToolCallStatus = string.format("#%d Auto: %s", TriggerEngine.ActiveToolIdx, active.Label)
        end
    end
    TriggerEngine.notifyUi()
end

function TriggerEngine.rescanAll()
    TriggerEngine.LastScanTime = os.clock()
    TriggerEngine.scanFireSignals()
    TriggerEngine.scanToolCalls()
end

function TriggerEngine.captureCombatActivitySnapshot(targetEntry)
    local ammoSum = 0
    local localChar = State.LocalCharacter or LocalPlayer.Character
    if localChar then
        for _, ch in ipairs(localChar:GetDescendants()) do
            if ch:IsA("NumberValue") or ch:IsA("IntValue") then
                local ln = string.lower(ch.Name)
                if string.find(ln, "ammo", 1, true) or string.find(ln, "clip", 1, true) or string.find(ln, "mag", 1, true) then
                    ammoSum = ammoSum + ch.Value
                end
            end
        end
    end
    local targetHp = -1
    if targetEntry and targetEntry.Humanoid and targetEntry.Humanoid.Parent then
        targetHp = targetEntry.Humanoid.Health
    end
    return ammoSum, targetHp
end

function TriggerEngine.verifyAndSaveCandidate(modeName, cand, targetEntry, beforeAmmo, beforeHp)
    if not cand or State.Unloaded then
        return
    end
    local snapKey = cand.Key
    task.delay(0.18, function()
        if State.Unloaded then return end
        local afterAmmo, afterHp = TriggerEngine.captureCombatActivitySnapshot(targetEntry)
        local reacted = (afterAmmo < beforeAmmo) or (beforeHp > 0 and afterHp >= 0 and afterHp < beforeHp)
        if reacted then
            cand.Confirmed = true
            if modeName == "firesignal" then
                if Config.TriggerBot.SavedFireSignalKey ~= snapKey then
                    Config.TriggerBot.SavedFireSignalKey = snapKey
                    TriggerEngine.FireSignalStatus = "Confirmed: " .. cand.Label
                    ConfigStore.scheduleSave()
                    TriggerEngine.notifyUi()
                end
            elseif modeName == "Tool:Activate()" then
                if Config.TriggerBot.SavedToolCallKey ~= snapKey then
                    Config.TriggerBot.SavedToolCallKey = snapKey
                    TriggerEngine.ToolCallStatus = "Confirmed: " .. cand.Label
                    ConfigStore.scheduleSave()
                    TriggerEngine.notifyUi()
                end
            end
        end
    end)
end

function TriggerEngine.advanceCandidate(modeName, markFailed)
    if modeName == "firesignal" then
        local list = TriggerEngine.FireSignalCandidates
        if #list == 0 then
            TriggerEngine.scanFireSignals()
            return
        end
        if markFailed then
            local cur = list[TriggerEngine.ActiveFireIdx]
            if cur and Config.TriggerBot.SavedFireSignalKey == cur.Key then
                Config.TriggerBot.SavedFireSignalKey = ""
                ConfigStore.scheduleSave()
            end
        end
        TriggerEngine.ActiveFireIdx = (TriggerEngine.ActiveFireIdx % #list) + 1
        local nxt = list[TriggerEngine.ActiveFireIdx]
        TriggerEngine.FireSignalStatus = nxt and string.format("#%d Trying: %s", TriggerEngine.ActiveFireIdx, nxt.Label) or "Scanning..."
    elseif modeName == "Tool:Activate()" then
        local list = TriggerEngine.ToolCandidates
        if #list == 0 then
            TriggerEngine.scanToolCalls()
            return
        end
        if markFailed then
            local cur = list[TriggerEngine.ActiveToolIdx]
            if cur and Config.TriggerBot.SavedToolCallKey == cur.Key then
                Config.TriggerBot.SavedToolCallKey = ""
                ConfigStore.scheduleSave()
            end
        end
        TriggerEngine.ActiveToolIdx = (TriggerEngine.ActiveToolIdx % #list) + 1
        local nxt = list[TriggerEngine.ActiveToolIdx]
        TriggerEngine.ToolCallStatus = nxt and string.format("#%d Trying: %s", TriggerEngine.ActiveToolIdx, nxt.Label) or "Scanning..."
    end
    TriggerEngine.ConsecutiveZeroResponse = 0
    TriggerEngine.notifyUi()
end

function TriggerEngine.markCurrentCallBroken()
    local mode = Config.TriggerBot.Mode
    if mode == "firesignal" then
        local cur = TriggerEngine.FireSignalCandidates[TriggerEngine.ActiveFireIdx]
        if cur then
            Config.TriggerBot.BrokenFireSignals[cur.Key] = true
            if Config.TriggerBot.SavedFireSignalKey == cur.Key then
                Config.TriggerBot.SavedFireSignalKey = ""
            end
            TriggerEngine.FireSignalStatus = "Flagged broken -> switched"
            TriggerEngine.scanFireSignals()
            ConfigStore.scheduleSave()
        else
            TriggerEngine.scanFireSignals()
        end
    elseif mode == "Tool:Activate()" then
        local cur = TriggerEngine.ToolCandidates[TriggerEngine.ActiveToolIdx]
        if cur then
            Config.TriggerBot.BrokenToolCalls[cur.Key] = true
            if Config.TriggerBot.SavedToolCallKey == cur.Key then
                Config.TriggerBot.SavedToolCallKey = ""
            end
            TriggerEngine.ToolCallStatus = "Flagged broken -> switched"
            TriggerEngine.scanToolCalls()
            ConfigStore.scheduleSave()
        else
            TriggerEngine.scanToolCalls()
        end
    end
    TriggerEngine.notifyUi()
end

function TriggerEngine.selectCandidateByKey(modeName, key)
    if modeName == "firesignal" then
        Config.TriggerBot.BrokenFireSignals[key] = nil
        Config.TriggerBot.SavedFireSignalKey = key
        TriggerEngine.scanFireSignals()
        for idx, c in ipairs(TriggerEngine.FireSignalCandidates) do
            if c.Key == key then
                TriggerEngine.ActiveFireIdx = idx
                c.Confirmed = true
                TriggerEngine.FireSignalStatus = "Selected: " .. c.Label
                break
            end
        end
        ConfigStore.scheduleSave()
    elseif modeName == "Tool:Activate()" then
        Config.TriggerBot.BrokenToolCalls[key] = nil
        Config.TriggerBot.SavedToolCallKey = key
        TriggerEngine.scanToolCalls()
        for idx, c in ipairs(TriggerEngine.ToolCandidates) do
            if c.Key == key then
                TriggerEngine.ActiveToolIdx = idx
                c.Confirmed = true
                TriggerEngine.ToolCallStatus = "Selected: " .. c.Label
                break
            end
        end
        ConfigStore.scheduleSave()
    end
    TriggerEngine.notifyUi()
end

function TriggerEngine.resetBrokenCalls()
    local mode = Config.TriggerBot.Mode
    if mode == "firesignal" then
        clearTable(Config.TriggerBot.BrokenFireSignals)
        TriggerEngine.scanFireSignals()
        ConfigStore.scheduleSave()
    elseif mode == "Tool:Activate()" then
        clearTable(Config.TriggerBot.BrokenToolCalls)
        TriggerEngine.scanToolCalls()
        ConfigStore.scheduleSave()
    end
    TriggerEngine.notifyUi()
end

function TriggerEngine.getPointerViewportCoords(camera)
    local vp = (camera and camera.ViewportSize) or Vector2.new(1280, 720)
    local px = math.round(math.clamp(Config.TriggerBot.PointerScaleX, 0.04, 0.96) * vp.X)
    local py = math.round(math.clamp(Config.TriggerBot.PointerScaleY, 0.06, 0.94) * vp.Y)
    return px, py
end

function TriggerEngine.sendVimTouch(isBegin, x, y)
    if not VirtualInputManager then
        return false
    end
    local touchState = isBegin and 0 or 2
    local ok = pcall(function()
        VirtualInputManager:SendTouchEvent(7, touchState, x, y)
    end)
    return ok
end

releaseTriggerFire = function()
    if State.TriggerVimTouchDown then
        State.TriggerVimTouchDown = false
        local pos = State.TriggerVimTouchPos
        TriggerEngine.sendVimTouch(false, math.round(pos.X), math.round(pos.Y))
    end
    if State.TriggerToolRef and State.TriggerToolRef.Parent then
        pcall(function()
            State.TriggerToolRef:Deactivate()
        end)
    end
    State.TriggerToolRef = nil
    State.TriggerHolding = false
end

function TriggerEngine.fireVirtualInputManager(camera, holdMode)
    local px, py = TriggerEngine.getPointerViewportCoords(camera)
    State.TriggerVimTouchPos = Vector2.new(px, py)
    if holdMode then
        if not State.TriggerVimTouchDown then
            local ok = TriggerEngine.sendVimTouch(true, px, py)
            if ok then
                State.TriggerVimTouchDown = true
                State.TriggerHolding = true
                return true
            end
        else
            return true
        end
    else
        if State.TriggerVimTouchDown then
            TriggerEngine.sendVimTouch(false, px, py)
            State.TriggerVimTouchDown = false
        end
        local ok = TriggerEngine.sendVimTouch(true, px, py)
        if ok then
            State.TriggerVimTouchDown = true
            task.delay(0.035, function()
                if not State.TriggerHolding and State.TriggerVimTouchDown then
                    State.TriggerVimTouchDown = false
                    TriggerEngine.sendVimTouch(false, px, py)
                end
            end)
            return true
        end
    end
    return false
end

function TriggerEngine.fireViaFireSignal(targetEntry, holdMode)
    if #TriggerEngine.FireSignalCandidates == 0 then
        TriggerEngine.scanFireSignals()
    end
    local cand = TriggerEngine.FireSignalCandidates[TriggerEngine.ActiveFireIdx]
    if not cand or not cand.Button or not cand.Button.Parent then
        TriggerEngine.scanFireSignals()
        cand = TriggerEngine.FireSignalCandidates[TriggerEngine.ActiveFireIdx]
    end
    if not cand then
        TriggerEngine.FireSignalStatus = "No fire signal found"
        return false
    end

    local beforeAmmo, beforeHp = TriggerEngine.captureCombatActivitySnapshot(targetEntry)
    local btn = cand.Button
    local cx = math.round(btn.AbsolutePosition.X + btn.AbsoluteSize.X * 0.5)
    local cy = math.round(btn.AbsolutePosition.Y + btn.AbsoluteSize.Y * 0.5)

    local okFire = false
    if cand.SignalName == "MouseButton1Down" then
        okFire = TriggerEngine.invokeSignalSafe(btn.MouseButton1Down, cx, cy)
    elseif cand.SignalName == "Activated" then
        okFire = TriggerEngine.invokeSignalSafe(btn.Activated, TriggerEngine.makeFakeTouchInput(cx, cy, true), 1)
    elseif cand.SignalName == "MouseButton1Click" then
        okFire = TriggerEngine.invokeSignalSafe(btn.MouseButton1Click)
    elseif cand.SignalName == "TouchTap" then
        okFire = TriggerEngine.invokeSignalSafe(btn.TouchTap, {Vector2.new(cx, cy)}, Enum.UserInputState.End)
    elseif cand.SignalName == "InputBegan" then
        okFire = TriggerEngine.invokeSignalSafe(btn.InputBegan, TriggerEngine.makeFakeTouchInput(cx, cy, true))
    end

    if okFire then
        TriggerEngine.ConsecutiveZeroResponse = 0
        TriggerEngine.verifyAndSaveCandidate("firesignal", cand, targetEntry, beforeAmmo, beforeHp)
        if not cand.Confirmed then
            -- Auto-persist working non-erroring primary signal after clean executions if game doesn't expose ammo values
            if TriggerEngine.LastConfirmedKey == cand.Key then
                cand.Confirmed = true
                Config.TriggerBot.SavedFireSignalKey = cand.Key
                TriggerEngine.FireSignalStatus = "Saved: " .. cand.Label
                ConfigStore.scheduleSave()
                TriggerEngine.notifyUi()
            else
                TriggerEngine.LastConfirmedKey = cand.Key
            end
        end
        if holdMode then
            State.TriggerHolding = true
        else
            task.delay(0.035, function()
                if not State.TriggerHolding and btn and btn.Parent then
                    pcall(TriggerEngine.invokeSignalSafe, btn.MouseButton1Up, cx, cy)
                    pcall(TriggerEngine.invokeSignalSafe, btn.InputEnded, TriggerEngine.makeFakeTouchInput(cx, cy, false))
                end
            end)
        end
        return true
    else
        TriggerEngine.ConsecutiveZeroResponse = TriggerEngine.ConsecutiveZeroResponse + 1
        if TriggerEngine.ConsecutiveZeroResponse >= 2 then
            TriggerEngine.advanceCandidate("firesignal", true)
        end
        return false
    end
end

function TriggerEngine.fireViaToolActivate(targetEntry, holdMode)
    if #TriggerEngine.ToolCandidates == 0 then
        TriggerEngine.scanToolCalls()
    end
    local cand = TriggerEngine.ToolCandidates[TriggerEngine.ActiveToolIdx]
    if not cand or not cand.Tool or not cand.Tool.Parent then
        TriggerEngine.scanToolCalls()
        cand = TriggerEngine.ToolCandidates[TriggerEngine.ActiveToolIdx]
    end
    if not cand then
        TriggerEngine.ToolCallStatus = "No valid Tool found"
        return false
    end

    local tool = cand.Tool
    local localChar = State.LocalCharacter or LocalPlayer.Character
    if localChar and tool.Parent ~= localChar then
        local hum = State.LocalHumanoid
        if hum and hum.Parent then
            pcall(function()
                hum:EquipTool(tool)
            end)
        end
    end

    local beforeAmmo, beforeHp = TriggerEngine.captureCombatActivitySnapshot(targetEntry)
    local okFire = false

    if cand.Kind == "Activate" then
        okFire = pcall(function()
            tool:Activate()
        end)
        if okFire then
            State.TriggerToolRef = tool
        end
    elseif cand.Kind == "ActivatedSignal" then
        okFire = TriggerEngine.invokeSignalSafe(tool.Activated)
    elseif cand.Kind == "Bindable" and cand.Bindable and cand.Bindable.Parent then
        okFire = pcall(function()
            cand.Bindable:Fire()
        end)
    end

    if okFire then
        TriggerEngine.ConsecutiveZeroResponse = 0
        TriggerEngine.verifyAndSaveCandidate("Tool:Activate()", cand, targetEntry, beforeAmmo, beforeHp)
        if not cand.Confirmed and tool.Parent == localChar then
            if TriggerEngine.LastConfirmedKey == cand.Key then
                cand.Confirmed = true
                Config.TriggerBot.SavedToolCallKey = cand.Key
                TriggerEngine.ToolCallStatus = "Saved: " .. cand.Label
                ConfigStore.scheduleSave()
                TriggerEngine.notifyUi()
            else
                TriggerEngine.LastConfirmedKey = cand.Key
            end
        end
        if holdMode then
            State.TriggerHolding = true
        else
            task.delay(0.035, function()
                if not State.TriggerHolding and tool and tool.Parent then
                    pcall(function()
                        tool:Deactivate()
                    end)
                end
            end)
        end
        return true
    else
        TriggerEngine.ConsecutiveZeroResponse = TriggerEngine.ConsecutiveZeroResponse + 1
        if TriggerEngine.ConsecutiveZeroResponse >= 2 then
            TriggerEngine.advanceCandidate("Tool:Activate()", true)
        end
        return false
    end
end

function TriggerEngine.dispatchFire(camera, targetEntry, holdMode)
    local mode = Config.TriggerBot.Mode
    if mode == "VirtualInputManager" then
        return TriggerEngine.fireVirtualInputManager(camera, holdMode)
    elseif mode == "firesignal" then
        return TriggerEngine.fireViaFireSignal(targetEntry, holdMode)
    elseif mode == "Tool:Activate()" then
        return TriggerEngine.fireViaToolActivate(targetEntry, holdMode)
    end
    return false
end

local function partMatchesTriggerFilter(part, entry)
    local filter = Config.TriggerBot.TargetFilter
    if filter == "Any Part" then
        return true
    end
    local n = string.lower(part.Name)
    if filter == "Head Only" then
        return part == entry.Head or string.find(n, "head", 1, true) ~= nil or string.find(n, "skull", 1, true) ~= nil
    end
    -- "Head & Chest"
    return part == entry.Head
        or part == entry.Torso
        or part == entry.RootPart
        or string.find(n, "head", 1, true) ~= nil
        or string.find(n, "torso", 1, true) ~= nil
        or string.find(n, "chest", 1, true) ~= nil
        or string.find(n, "body", 1, true) ~= nil
        or string.find(n, "core", 1, true) ~= nil
        or string.find(n, "spine", 1, true) ~= nil
        or string.find(n, "hull", 1, true) ~= nil
        or n == "humanoidrootpart"
end

local function findEntryForHitPart(hitPart)
    if not hitPart or VisualHelper.isLocalTargetOrOwned(hitPart) then
        return nil, nil
    end
    for player, entry in pairs(Registry) do
        if player ~= LocalPlayer and not VisualHelper.isLocalTargetOrOwned(player, entry) then
            if entry.Character and hitPart:IsDescendantOf(entry.Character) then
                return player, entry
            end
        end
    end

    local cur = hitPart.Parent
    for _ = 1, 8 do
        if not cur or cur == Workspace or cur == game then
            break
        end
        if VisualHelper.isLocalTargetOrOwned(cur) then
            return nil, nil
        end
        if cur:IsA("Model") then
            local plr = Players:GetPlayerFromCharacter(cur)
            if not plr then
                for _, p in ipairs(Players:GetPlayers()) do
                    if p ~= LocalPlayer and isCandidateModelForPlayer(cur, p) then
                        plr = p
                        break
                    end
                end
            end
            if plr and plr ~= LocalPlayer then
                if not Registry[plr] then
                    registerPlayerEntry(plr)
                end
                if Registry[plr] then
                    bindCharacterToEntry(Registry[plr], cur)
                    return plr, Registry[plr]
                end
            end
            local hum = cur:FindFirstChildOfClass("Humanoid")
            if hum and hum.Health > 0 then
                if not Registry[cur] and not Config.TriggerBot.IgnoreBots and isModelBotAlive(cur) then
                    registerBotEntry(cur)
                end
                if Registry[cur] then
                    return cur, Registry[cur]
                end
            end
        end
        cur = cur.Parent
    end

    return nil, nil
end

local function findTriggerTarget(camera, screenCenter, dt)
    local maxDist = Config.TriggerBot.MaxDistance
    local centerRay = camera:ViewportPointToRay(screenCenter.X, screenCenter.Y)
    local origin = centerRay.Origin
    local dirUnit = centerRay.Direction.Unit

    local filterList = VisualHelper.trigFilter
    VisualHelper.tclear(filterList)
    filterList[1] = OverlayGui
    filterList[2] = HighlightContainer
    filterList[3] = camera
    if State.LocalCharacter then
        table.insert(filterList, State.LocalCharacter)
    end
    if LocalPlayer.Character and LocalPlayer.Character ~= State.LocalCharacter then
        table.insert(filterList, LocalPlayer.Character)
    end

    RayParams.FilterType = Enum.RaycastFilterType.Exclude
    RayParams.IgnoreWater = Config.ESP.IgnoreGlassWater
    local currentOrigin = origin
    local remaining = maxDist

    for _ = 1, 10 do
        if remaining < 0.1 then
            break
        end
        RayParams.FilterDescendantsInstances = filterList
        local result = Workspace:Raycast(currentOrigin, dirUnit * remaining, RayParams)
        if not result or not result.Instance then
            break
        end

        local hitPart = result.Instance
        local hitDistFromCam = (result.Position - origin).Magnitude
        local hitKey, hitEntry = findEntryForHitPart(hitPart)
        local shouldContinue = false
        if hitKey and hitEntry then
            if partMatchesTriggerFilter(hitPart, hitEntry) then
                local valid = IsValidTarget(hitKey, {
                    checkTeam = Config.TriggerBot.TeamCheck,
                    checkVisible = false,
                    ignoreBots = Config.TriggerBot.IgnoreBots,
                    maxDistance = maxDist,
                    camera = camera,
                    targetPart = hitPart,
                })
                if valid then
                    return hitKey, hitEntry, hitPart, result.Position
                end
            end
            if hitPart:FindFirstAncestorOfClass("Accessory") ~= nil
                or ((not hitPart.CanCollide) and hitPart.Transparency >= 0.95)
            then
                shouldContinue = true
            end
            if not shouldContinue then
                break
            end
        end

        if shouldContinue then
            table.insert(filterList, hitPart)
            remaining = remaining - (result.Position - currentOrigin).Magnitude - 0.05
            currentOrigin = result.Position + dirUnit * 0.05
        else
            if VisualHelper.isRayPartNonBlocking(hitPart, hitDistFromCam, true) then
                table.insert(filterList, hitPart)
                remaining = remaining - (result.Position - currentOrigin).Magnitude - 0.015
                currentOrigin = result.Position + dirUnit * 0.015
            else
                break
            end
        end
    end

    -- Pass 2: Aimbot Lock & Prediction Synchronization
    local syncTol = math.max(Config.TriggerBot.CrosshairTolerance, 6)
    if Config.TriggerBot.SyncWithAimbot and Config.Aimbot.Enabled and State.CurrentAimTarget and State.CurrentAimFrame == State.FrameIndex then
        local aimKey = State.CurrentAimTarget
        local aimEntry = Registry[aimKey]
        local aimPart = State.CurrentAimPart
        local predPos = State.CurrentAimPredictedPos
        if aimEntry and aimPart and aimPart.Parent and predPos then
            local filterOk = (Config.TriggerBot.TargetFilter == "Any Part") or partMatchesTriggerFilter(aimPart, aimEntry)
            if filterOk then
                local vpPred, onPred = camera:WorldToViewportPoint(predPos)
                local predDist = (vpPred.Z > 0 and onPred) and (Vector2.new(vpPred.X, vpPred.Y) - screenCenter).Magnitude or math.huge
                local vpReal, onReal = camera:WorldToViewportPoint(aimPart.Position)
                local realDist = (vpReal.Z > 0 and onReal) and (Vector2.new(vpReal.X, vpReal.Y) - screenCenter).Magnitude or math.huge
                if predDist <= math.max(syncTol, 8) or realDist <= syncTol then
                    local valid = IsValidTarget(aimKey, {
                        checkTeam = Config.TriggerBot.TeamCheck,
                        checkVisible = Config.TriggerBot.VisibleCheck,
                        ignoreBots = Config.TriggerBot.IgnoreBots,
                        maxDistance = maxDist,
                        camera = camera,
                        targetPart = aimPart,
                    })
                    if valid then
                        return aimKey, aimEntry, aimPart, predPos
                    end
                end
            end
        end
    end

    -- Pass 3: Crosshair Tolerance + Predicted Lead Sweep
    local tol = Config.TriggerBot.CrosshairTolerance
    local usePredSweep = Config.TriggerBot.SyncWithAimbot and (
        Config.Aimbot.AutoPredict
        or Config.Aimbot.Prediction > 0
        or Config.Aimbot.ProjectileSpeed > 0
        or Config.Aimbot.PingCompensation
    )
    if tol > 0 or usePredSweep then
        local sweepTol = math.max(tol, usePredSweep and 6 or 0)
        local bestKey = nil
        local bestEntry = nil
        local bestPart = nil
        local bestPos = nil
        local bestScreenDist = sweepTol + 0.001
        local trigVpH = camera.ViewportSize.Y
        local trigTanHalf = math.tan(math.rad(camera.FieldOfView) * 0.5)

        for targetKey, entry in pairs(Registry) do
            if targetKey ~= LocalPlayer and not VisualHelper.isLocalTargetOrOwned(targetKey, entry) then
                -- Cull targets that are nowhere near the crosshair before touching their parts
                local skipEntry = false
                local rootP = entry.RootPart
                if not rootP or not rootP.Parent then
                    skipEntry = true
                elseif not (entry.Bones and #entry.Bones > 0) then
                    local vpR = camera:WorldToViewportPoint(rootP.Position)
                    if vpR.Z < -10 then
                        skipEntry = true
                    else
                        local pxPerStud = trigVpH / (2 * trigTanHalf * math.max(vpR.Z, 1))
                        local cdx, cdy = vpR.X - screenCenter.X, vpR.Y - screenCenter.Y
                        local lim = sweepTol + (usePredSweep and 40 or 10) * pxPerStud + 6
                        if cdx * cdx + cdy * cdy > lim * lim then
                            skipEntry = true
                        end
                    end
                end

                local checkParts
                if skipEntry then
                    checkParts = VisualHelper.EMPTY_LIST
                elseif Config.TriggerBot.TargetFilter == "Head Only" then
                    checkParts = {entry.Head}
                elseif Config.TriggerBot.TargetFilter == "Head & Chest" then
                    checkParts = {entry.Head, entry.Torso, entry.RootPart}
                else
                    checkParts = (#entry.RigParts > 0) and entry.RigParts or {entry.Head, entry.Torso, entry.RootPart}
                end

            for _, part in ipairs(checkParts) do
                if part and part.Parent and isFiniteVector3(part.Position) then
                    local checkPos = part.Position
                    if entry.Bones and #entry.Bones > 0 and #entry.RigParts <= 2 then
                        local bMode = (Config.TriggerBot.TargetFilter == "Head Only") and "Head" or "Closest"
                        local bonePos = findMatchingBonePosition(entry, bMode, camera, screenCenter, checkPos)
                        if bonePos then
                            checkPos = bonePos
                        end
                    end

                    local sDist = math.huge
                    local matchedPos = checkPos
                    local vp, onScreen = camera:WorldToViewportPoint(checkPos)
                    if vp.Z > 0 and onScreen then
                        sDist = (Vector2.new(vp.X, vp.Y) - screenCenter).Magnitude
                    end

                    if usePredSweep then
                        local worldDist = (checkPos - origin).Magnitude
                        local predPos = computePredictedTargetPoint(entry, part, checkPos, worldDist, dt or (1 / 60), true, camera, true)
                        local vpP, onP = camera:WorldToViewportPoint(predPos)
                        if vpP.Z > 0 and onP then
                            local pDist = (Vector2.new(vpP.X, vpP.Y) - screenCenter).Magnitude
                            if pDist < sDist then
                                sDist = pDist
                                matchedPos = predPos
                            end
                        end
                    end

                    if sDist <= bestScreenDist then
                        local valid = IsValidTarget(targetKey, {
                            checkTeam = Config.TriggerBot.TeamCheck,
                            checkVisible = Config.TriggerBot.VisibleCheck,
                            ignoreBots = Config.TriggerBot.IgnoreBots,
                            maxDistance = maxDist,
                            camera = camera,
                            targetPart = part,
                        })
                        if valid then
                            if usePredSweep and matchedPos ~= checkPos then
                                local envPos = VisualHelper.clampPredictedToEnvironment(entry, checkPos, matchedPos - checkPos, Config.TriggerBot.VisibleCheck and camera or nil)
                                local vpEnv, onEnv = camera:WorldToViewportPoint(envPos)
                                if not (vpEnv.Z > 0 and onEnv and (Vector2.new(vpEnv.X, vpEnv.Y) - screenCenter).Magnitude <= bestScreenDist) then
                                    valid = false
                                else
                                    matchedPos = envPos
                                end
                            end
                        end
                        if valid then
                            bestScreenDist = sDist
                            bestKey = targetKey
                            bestEntry = entry
                            bestPart = part
                            bestPos = matchedPos
                        end
                    end
                end
            end
            end
        end

        if bestKey then
            return bestKey, bestEntry, bestPart, bestPos or bestPart.Position
        end
    end

    return nil, nil, nil, nil
end

local function updateTriggerBot(camera, screenCenter, now, dt)
    if not Config.TriggerBot.Enabled or not State.LocalAlive then
        State.TriggerTarget = nil
        State.TriggerAcquireTime = 0
        if State.TriggerHolding or State.TriggerVimTouchDown or State.TriggerToolRef ~= nil then
            releaseTriggerFire()
        end
        TriggerDot.Visible = false
        return
    end

    if (now - (TriggerEngine.LastScanTime or 0)) >= 2.0 then
        TriggerEngine.LastScanTime = now
        if Config.TriggerBot.Mode == "firesignal" and #TriggerEngine.FireSignalCandidates == 0 then
            TriggerEngine.scanFireSignals()
        elseif Config.TriggerBot.Mode == "Tool:Activate()" and #TriggerEngine.ToolCandidates == 0 then
            TriggerEngine.scanToolCalls()
        end
    end

    local targetPlayer, targetEntry = findTriggerTarget(camera, screenCenter, dt)
    local locked = (targetPlayer ~= nil)

    if Config.TriggerBot.ShowIndicator then
        TriggerDot.Visible = true
        TriggerDot.Position = UDim2.fromOffset(screenCenter.X, screenCenter.Y)
        TriggerDot.BackgroundColor3 = locked and Color3.fromRGB(56, 232, 198) or Color3.fromRGB(251, 146, 60)
        TriggerDot.Size = locked and UDim2.fromOffset(9, 9) or UDim2.fromOffset(6, 6)
    else
        TriggerDot.Visible = false
    end

    if not locked then
        State.TriggerTarget = nil
        State.TriggerAcquireTime = 0
        releaseTriggerFire()
        return
    end

    if State.TriggerTarget ~= targetPlayer then
        State.TriggerTarget = targetPlayer
        State.TriggerAcquireTime = now
    end

    if (now - State.TriggerAcquireTime) < Config.TriggerBot.ReactionDelay then
        return
    end

    if Config.TriggerBot.HoldToFire then
        if not State.TriggerHolding then
            TriggerEngine.dispatchFire(camera, targetEntry, true)
        end
    else
        if (now - State.LastTriggerFire) >= Config.TriggerBot.ShotCooldown then
            State.LastTriggerFire = now
            TriggerEngine.dispatchFire(camera, targetEntry, false)
        end
    end
end

-- ============================================================================
-- [SECTION 8] MAIN RENDER LOOP & EVERY-FRAME PLAYER COVERAGE SYNC
-- ============================================================================
local RENDER_STEP_NAME = "CamUpdate_" .. STEALTH_UID
pcall(function()
    if type(globalEnv.TEAM_AKI_RENDER_NAME) == "string" then
        RunService:UnbindFromRenderStep(globalEnv.TEAM_AKI_RENDER_NAME)
    end
end)
globalEnv.TEAM_AKI_RENDER_NAME = RENDER_STEP_NAME

local function stepAimbotModule(camera, screenCenter, dt)
    local prof = VisualHelper.profOn()
    local t0 = prof and os.clock() or 0
    local ok, err = pcall(updateAimbot, camera, screenCenter, dt)
    if not ok then
        VisualHelper.diagErr("Aim", err)
        State.CurrentAimTarget = nil
        State.CurrentAimPart = nil
        State.CurrentAimPredictedPos = nil
    end
    if prof then
        VisualHelper.profAdd("Aim", (os.clock() - t0) * 1000)
    end
end

local function stepEspModule(camera, viewportSize, screenCenter)
    local P = Config.Performance
    local hz = tonumber(P.EspUpdateRate) or 0
    local now = os.clock()
    if hz >= 120 then
        -- every frame
    elseif hz > 0 then
        -- fixed rate, phase-locked so there are no catch-up bursts after a hitch
        local nextT = State.EspNextRun or 0
        if now < nextT then
            return
        end
        local interval = 1 / hz
        State.EspNextRun = now + interval - ((now - nextT) % interval)
    else
        -- Auto: full speed above ~45 FPS, then every 2nd / 3rd frame so a weak device can recover
        local sdt = State.SmoothDt or 0.016
        local stride = (sdt < 0.022) and 1 or ((sdt < 0.034) and 2 or 3)
        local c = (State.EspSkip or 0) + 1
        if c < stride then
            State.EspSkip = c
            return
        end
        State.EspSkip = 0
    end
    State.EspRunCount = (State.EspRunCount or 0) + 1
    local prof = VisualHelper.profOn()
    local t0 = prof and os.clock() or 0
    local ok, err = pcall(updateAllESP, camera, viewportSize, screenCenter)
    if not ok then
        VisualHelper.diagErr("ESP", err)
    end
    if prof then
        VisualHelper.profAdd("ESP", (os.clock() - t0) * 1000)
    end
end

local function stepTriggerModule(camera, screenCenter, now, dt)
    local prof = VisualHelper.profOn()
    local t0 = prof and os.clock() or 0
    local ok, err = pcall(updateTriggerBot, camera, screenCenter, now, dt)
    if not ok then
        VisualHelper.diagErr("Trigger", err)
        pcall(releaseTriggerFire)
    end
    if prof then
        VisualHelper.profAdd("Trig", (os.clock() - t0) * 1000)
    end
end

-- ---------------------------------------------------------------------------
-- State synchronisation: one place that drops every derived cache so nothing can go stale
-- (called on respawn, teleport / team change via reload, manual reload, unload)
-- ---------------------------------------------------------------------------
function VisualHelper.invalidateAllCaches()
    for _, entry in pairs(Registry) do
        entry.TeamCache = nil
        entry.AliveExp = nil
        entry.CHCache = nil
        entry.HPCache = nil
        entry.FrameVisualCache = nil
        entry.VisExp = nil
        entry.PartVis = nil
        entry.AimPartCache = nil
        entry.AimPartExp = nil
        entry.DistInt = nil
    end
    if VisualHelper.resetLocalOwnedCache then
        VisualHelper.resetLocalOwnedCache()
    end
    State.EspSkip = 0
end

-- Per-module error counters (shown in the stats overlay, last error printed at most every 5s)
function VisualHelper.diagErr(tag, err)
    local D = State.Diag
    if not D then
        D = { Aim = 0, ESP = 0, Trigger = 0, Last = "", LastWarn = 0 }
        State.Diag = D
    end
    D[tag] = (D[tag] or 0) + 1
    D.Last = tag .. ": " .. tostring(err)
    local now = os.clock()
    if (now - D.LastWarn) >= 5 then
        D.LastWarn = now
        pcall(warn, "[AKI] " .. D.Last)
    end
end

-- Lightweight profiler (only active while the HUD is on): smoothed ms per module + worst spike of the last ~8 s
function VisualHelper.profAdd(tag, ms)
    local P = State.Prof
    if not P then
        P = { peak = 0, peakTag = "" }
        State.Prof = P
    end
    P[tag] = (P[tag] or ms) * 0.9 + ms * 0.1
    if ms > P.peak then
        P.peak = ms
        P.peakTag = tag
    end
end

-- Draggable HUD: only reacts to input while unlocked, uses the shared InputGuard so it never fights other drags
do
    local drag = { input = nil, start = nil, x = 0, y = 0, moved = false }

    local function stopDrag()
        local wasMoved = drag.moved
        drag.input = nil
        drag.start = nil
        drag.moved = false
        VisualHelper.statsDragging = false
        InputGuard.endDrag(VisualHelper.statsLabel)
        if wasMoved then
            ConfigStore.scheduleSave()
        end
    end

    function VisualHelper.statsAttachDrag(lbl)
        lbl.InputBegan:Connect(function(input)
            if drag.input or Config.Performance.StatsLocked ~= false then
                return
            end
            if input.UserInputState ~= Enum.UserInputState.Begin then
                return
            end
            if input.UserInputType ~= Enum.UserInputType.MouseButton1
                and input.UserInputType ~= Enum.UserInputType.Touch then
                return
            end
            if InputGuard.beginDrag(lbl, input) then
                drag.input = input
                drag.start = input.Position
                drag.x = Config.Performance.StatsPosX
                drag.y = Config.Performance.StatsPosY
                drag.moved = false
                VisualHelper.statsDragging = true
            end
        end)
    end

    addConnection(UserInputService.InputChanged:Connect(function(input)
        if not drag.input then
            return
        end
        local lbl = VisualHelper.statsLabel
        if not lbl or not lbl.Parent or Config.Performance.StatsLocked ~= false then
            stopDrag()
            return
        end
        if not InputGuard.isOwner(lbl, input) then
            if not InputGuard.isActiveState(drag.input.UserInputState) then
                stopDrag()
            end
            return
        end
        local ps = lbl.Parent.AbsoluteSize
        if ps.X <= 0 or ps.Y <= 0 then
            return
        end
        local d = input.Position - drag.start
        if not drag.moved and (math.abs(d.X) + math.abs(d.Y)) < 3 then
            return
        end
        drag.moved = true
        local half = (lbl.AbsoluteSize.X * 0.5) / ps.X
        local hgt = lbl.AbsoluteSize.Y / ps.Y
        local nx = math.clamp(drag.x + d.X / ps.X, math.min(half, 0.5), math.max(1 - half, 0.5))
        local ny = math.clamp(drag.y + d.Y / ps.Y, 0, math.max(1 - hgt, 0))
        Config.Performance.StatsPosX = nx
        Config.Performance.StatsPosY = ny
        lbl.Position = UDim2.fromScale(nx, ny)
    end))

    local function finishDrag(input)
        if drag.input and (input == drag.input or not InputGuard.isActiveState(drag.input.UserInputState)) then
            stopDrag()
        end
    end
    addConnection(UserInputService.InputEnded:Connect(finishDrag))
    addConnection(UserInputService.TouchEnded:Connect(finishDrag))
end

function VisualHelper.applyStatsLayout(lbl)
    local P = Config.Performance
    local scale = math.clamp(tonumber(P.StatsScale) or 1, 0.6, 2.5)
    local ts = math.floor(12 * scale + 0.5)
    if lbl.TextSize ~= ts then
        lbl.TextSize = ts
        lbl.Size = UDim2.fromOffset(0, math.floor(18 * scale + 0.5))
    end
    local unlocked = (P.StatsLocked == false)
    if lbl.Active ~= unlocked then
        lbl.Active = unlocked -- locked = touches pass straight through the HUD
    end
    local stroke = lbl:FindFirstChild("MoveStroke")
    if stroke and stroke.Enabled ~= unlocked then
        stroke.Enabled = unlocked
    end
    if not VisualHelper.statsDragging then
        lbl.Position = UDim2.fromScale(
            math.clamp(tonumber(P.StatsPosX) or 0.5, 0, 1),
            math.clamp(tonumber(P.StatsPosY) or 0.01, 0, 1)
        )
    end
end

-- FPS / ping / target overlay: selectable items, adjustable size + refresh rate, movable when unlocked
function VisualHelper.updateStats(now)
    local lbl = VisualHelper.statsLabel
    local P = Config.Performance
    if not P.ShowStats then
        if lbl and lbl.Visible then
            lbl.Visible = false
        end
        return
    end
    local rate = math.clamp(tonumber(P.StatsUpdateRate) or 2, 1, 10)
    if (now - (VisualHelper.statsT or 0)) < (1 / rate) then
        return
    end
    local prevT = VisualHelper.statsT or 0
    VisualHelper.statsT = now

    if not lbl or not lbl.Parent then
        lbl = Instance.new("TextLabel")
        lbl.Name = "Stats"
        lbl.AnchorPoint = Vector2.new(0.5, 0)
        lbl.Position = UDim2.fromScale(0.5, 0.01)
        lbl.Size = UDim2.fromOffset(0, 18)
        lbl.AutomaticSize = Enum.AutomaticSize.X
        lbl.BackgroundColor3 = Color3.new(0, 0, 0)
        lbl.BackgroundTransparency = 0.45
        lbl.BorderSizePixel = 0
        lbl.Font = Enum.Font.Code
        lbl.TextSize = 12
        lbl.TextColor3 = Color3.new(1, 1, 1)
        lbl.Active = false
        lbl.ZIndex = 20
        local pad = Instance.new("UIPadding")
        pad.PaddingLeft = UDim.new(0, 6)
        pad.PaddingRight = UDim.new(0, 6)
        pad.Parent = lbl
        local corner = Instance.new("UICorner")
        corner.CornerRadius = UDim.new(0, 5)
        corner.Parent = lbl
        local stroke = Instance.new("UIStroke")
        stroke.Name = "MoveStroke"
        stroke.Color = Color3.fromRGB(110, 165, 255)
        stroke.Thickness = 1.5
        stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
        stroke.Enabled = false
        stroke.Parent = lbl
        lbl.Parent = OverlayGui
        VisualHelper.statsLabel = lbl
        VisualHelper.statsAttachDrag(lbl)
    end
    lbl.Visible = true
    VisualHelper.applyStatsLayout(lbl)

    local sdt = State.SmoothDt or 0.016
    local fps = math.floor(1 / math.max(sdt, 0.001) + 0.5)
    local parts = {}

    if P.StatsShowFPS ~= false then
        parts[#parts + 1] = "FPS " .. fps
    end

    if P.StatsShowPing ~= false then
        local pingMs = 0
        if StatsService then
            local okP, p = pcall(function()
                return StatsService.Network.ServerStatsItem["Data Ping"]:GetValue()
            end)
            if okP and isFiniteNumber(p) then
                pingMs = math.floor(p + 0.5)
            end
        end
        parts[#parts + 1] = "Ping " .. pingMs .. "ms"
    end

    if P.StatsShowTargets ~= false then
        local tracked = 0
        for _ in pairs(Registry) do
            tracked = tracked + 1
        end
        parts[#parts + 1] = string.format("Targets %d/%d", VisualHelper.espDrawn or 0, tracked)
    end

    local prof = State.Prof or {}

    if P.StatsShowESP ~= false then
        if Config.ESP.Enabled then
            local runs = State.EspRunCount or 0
            local elapsed = now - prevT
            local hzText = "-"
            if prevT > 0 and elapsed > 0 then
                hzText = tostring(math.floor(((runs - (VisualHelper.statsRuns or 0)) / elapsed) + 0.5))
            end
            VisualHelper.statsRuns = runs
            parts[#parts + 1] = string.format("ESP %sHz %.1fms", hzText, prof.ESP or 0)
        else
            parts[#parts + 1] = "ESP off"
        end
    end

    if P.StatsShowCost then
        parts[#parts + 1] = string.format("Aim %.1f Trig %.1f Sync %.1f Scan %.1f ms",
            prof.Aim or 0, prof.Trig or 0, prof.Sync or 0, prof.Scan or 0)
    end

    if P.StatsShowPeak then
        if (prof.peak or 0) > (prof.hold or 0) or (now - (prof.holdT or 0)) > 8 then
            prof.hold = prof.peak or 0
            prof.holdTag = prof.peakTag or ""
            prof.holdT = now
        end
        prof.peak = 0
        prof.peakTag = ""
        parts[#parts + 1] = string.format("Peak %.1fms %s", prof.hold or 0, prof.holdTag or "")
    end

    local D = State.Diag
    local errs = D and ((D.Aim or 0) + (D.ESP or 0) + (D.Trigger or 0)) or 0
    if P.StatsShowErrors ~= false and errs > 0 then
        parts[#parts + 1] = "ERR " .. errs
    end
    if P.StatsShowLastError and D and D.Last and D.Last ~= "" then
        parts[#parts + 1] = string.sub(string.gsub(D.Last, "[\r\n]+", " "), 1, 70)
    end

    if #parts == 0 then
        parts[1] = "HUD"
    end

    lbl.Text = table.concat(parts, " | ")
    lbl.TextColor3 = (fps >= 50) and Color3.fromRGB(110, 235, 150) or ((fps >= 30) and Color3.fromRGB(250, 214, 90) or Color3.fromRGB(250, 100, 100))
end

function VisualHelper.checkLocalTeleport()
    local localRoot = State.LocalRootPart
    if localRoot and localRoot.Parent then
        local cur = localRoot.Position
        local last = State.LastLocalPos
        if last then
            local dx = cur.X - last.X
            local dz = cur.Z - last.Z
            local vertDist = math.abs(cur.Y - last.Y)
            State.LastLocalPos = cur
            if (dx * dx + dz * dz) >= 14400 or vertDist >= 180 then
                State.CurrentAimTarget = nil
                pcall(ReloadAllSystems, "LocalTeleportDetected", false)
            end
        else
            State.LastLocalPos = cur
        end
    end
end

-- Returns true when the player currently has no resolvable character
function VisualHelper.reconcileRemotePlayer(player, now)
    local entry = Registry[player]
    if not entry then
        registerPlayerEntry(player)
        entry = Registry[player]
    end
    if not entry then
        return false
    end
    local ch = entry.Character
    if ch and (not ch.Parent or not ch:IsDescendantOf(Workspace)) then
        clearCharacterFromEntry(entry)
    end
    local allowDeep = (entry.Character == nil) and ((now - entry.LastDeepScan) >= 0.4)
    if allowDeep then
        entry.LastDeepScan = now
    end
    local okRes, liveChar = pcall(resolveCharacterForPlayer, player, allowDeep)
    if okRes and liveChar and liveChar.Parent then
        if entry.Character ~= liveChar then
            bindCharacterToEntry(entry, liveChar)
        else
            local childCount = #liveChar:GetChildren()
            if entry.NeedsRescan
                or (not entry.RootPart)
                or (not entry.RootPart.Parent)
                or (entry.LastChildCount ~= childCount)
                or ((now - entry.LastScanTime) >= 1.25 and (#entry.RigParts <= 1 or not entry.Head or not entry.Humanoid))
            then
                entry.NeedsRescan = false
                cacheCharacterParts(entry, liveChar)
                attachRemoteHumanoidDeath(entry)
            elseif entry.RootPart and entry.RootPart.Parent then
                local curPos = entry.RootPart.Position
                if entry.LastKnownWorldPos and (curPos - entry.LastKnownWorldPos).Magnitude >= 35 then
                    entry.LastKnownWorldPos = curPos
                    entry.EstimatedVel = Vector3.zero
                    entry.LastTrackedPos = nil
                    entry.FrameVisualCache = nil
                    cacheCharacterParts(entry, liveChar)
                    ScheduleReload("RemoteTeleport:" .. player.Name, false)
                else
                    entry.LastKnownWorldPos = curPos
                end
            end
        end
        return false
    end
    if entry.Character ~= nil then
        clearCharacterFromEntry(entry)
    end
    return true
end

function VisualHelper.recoverMissingPlayers(missing)
    local recovered = deepWorkspaceScanForMissingPlayers(missing)
    for plr, liveChar in pairs(recovered) do
        local entry = Registry[plr]
        if entry and liveChar and liveChar.Parent then
            bindCharacterToEntry(entry, liveChar)
        end
    end
end

function VisualHelper.syncLocalAlive()
    local liveLocalChar = LocalPlayer.Character
    if liveLocalChar and liveLocalChar.Parent and State.LocalCharacter ~= liveLocalChar then
        bindLocalCharacter(liveLocalChar)
    elseif State.LocalHumanoid and State.LocalHumanoid.Parent then
        local hum = State.LocalHumanoid
        local st = hum:GetState()
        State.LocalAlive = (st ~= Enum.HumanoidStateType.Dead) and ((hum.MaxHealth <= 0) or (hum.Health > 0))
    elseif State.LocalCharacter and State.LocalCharacter.Parent then
        State.LocalAlive = (State.LocalRootPart ~= nil and State.LocalRootPart.Parent ~= nil)
    else
        State.LocalAlive = false
    end
end

-- FOV ring: skip all writes while nothing about it changed
function VisualHelper.updateFovVisual(screenCenter)
    local aim = Config.Aimbot
    local showFov = aim.ShowFOV
    local useDrawingFov = shouldUseDrawing() and DrawingFOV ~= nil
    local L = VisualHelper.fovLast
    local cx, cy = screenCenter.X, screenCenter.Y
    if L.show == showFov and L.useD == useDrawingFov and L.cx == cx and L.cy == cy
        and L.r == aim.FOVRadius and L.t == aim.FOVThickness and L.en == aim.Enabled
        and L.col == Config.Colors.FOV and L.d == DrawingFOV then
        return
    end
    L.show, L.useD, L.cx, L.cy = showFov, useDrawingFov, cx, cy
    L.r, L.t, L.en, L.col, L.d = aim.FOVRadius, aim.FOVThickness, aim.Enabled, Config.Colors.FOV, DrawingFOV

    if DrawingFOV then
        pcall(function()
            DrawingFOV.Visible = showFov and useDrawingFov
            if showFov and useDrawingFov then
                local fovT, fovOp = VisualHelper.resolveDrawingThickness(aim.FOVThickness, aim.Enabled and 0.92 or 0.65)
                DrawingFOV.Position = screenCenter
                DrawingFOV.Radius = aim.FOVRadius
                DrawingFOV.Thickness = fovT
                DrawingFOV.Color = Config.Colors.FOV
                DrawingFOV.Transparency = fovOp
            end
        end)
    end

    FOVRingFrame.Visible = showFov and (not useDrawingFov)
    if FOVRingFrame.Visible then
        local diameter = aim.FOVRadius * 2
        local strokeT, strokeTrans = VisualHelper.resolveStrokeThickness(aim.FOVThickness, aim.Enabled and 0.14 or 0.44)
        FOVRingFrame.Size = UDim2.fromOffset(diameter, diameter)
        FOVStroke.Color = Config.Colors.FOV
        FOVStroke.Thickness = strokeT
        FOVStroke.Transparency = strokeTrans
    end
end

local function onRenderStepFrame(dt)
    if State.Unloaded then
        return
    end

    State.FrameIndex = State.FrameIndex + 1
    local now = os.clock()
    State.LastRenderTick = now
    State.SmoothDt = (State.SmoothDt or dt) * 0.92 + dt * 0.08
    VisualHelper.visBudget = 3

    local camera = Workspace.CurrentCamera
    State.Camera = camera
    if not camera then
        return
    end

    -- Periodic full re-sync (slow safety net; events do the real work)
    if (now - State.LastSafetySync) >= SAFETY_SYNC_INTERVAL then
        State.LastSafetySync = now
        pcall(runPeriodicSafetySync)
    end

    pcall(VisualHelper.checkLocalTeleport)

    -- Remote players are reconciled at ~10 Hz (respawns / teleports are also event driven)
    if (now - (State.LastPlayerReconcile or 0)) >= 0.1 then
        State.LastPlayerReconcile = now
        local tScan = VisualHelper.profOn() and os.clock() or nil
        local missing = VisualHelper.missingScratch
        VisualHelper.tclear(missing)
        local nMissing = 0
        local list = Players:GetPlayers()
        for i = 1, #list do
            local player = list[i]
            if player ~= LocalPlayer then
                local okP, isMissing = pcall(VisualHelper.reconcileRemotePlayer, player, now)
                if okP and isMissing then
                    nMissing = nMissing + 1
                    missing[nMissing] = player
                end
            end
        end

        if nMissing > 0 and (now - (State.LastWorkspaceDeepScan or 0)) >= 1.5 then
            State.LastWorkspaceDeepScan = now
            pcall(VisualHelper.recoverMissingPlayers, missing)
        end

        if (now - (State.LastBotScan or 0)) >= 1.5 then
            State.LastBotScan = now
            pcall(syncWorkspaceBots, nil, false)
        end
        if tScan then
            VisualHelper.profAdd("Scan", (os.clock() - tScan) * 1000)
        end
    end

    local viewportSize = camera.ViewportSize
    local screenCenter = Vector2.new(viewportSize.X * 0.5, viewportSize.Y * 0.5)

    pcall(VisualHelper.updateFovVisual, screenCenter)
    pcall(VisualHelper.updateStats, now)
    pcall(VisualHelper.syncLocalAlive)

    -- Decoupled & pcall-isolated module updates: no module can ever block or crash another
    stepAimbotModule(camera, screenCenter, dt)
    stepEspModule(camera, viewportSize, screenCenter)
    stepTriggerModule(camera, screenCenter, now, dt)
end

-- ============================================================================
-- [SECTION 8B] FPS BOOST ENGINE  (Potato Graphics + AUTO OBBY Max-FPS / Hide Players / FPS cap, merged)
-- ============================================================================
-- One engine, one saved-state table, one token. It replaces the old PotatoGraphics code so the two
-- optimisers can never fight over the same properties. Conflict rules (so Aim / ESP keep working):
--   * Character models, NPCs and HUD parts are never re-materialled (ESP part cache stays valid).
--   * Glass / ForceField / see-through parts keep their Material (the wall-check "Ignore Glass & Water" reads it).
--   * "Light Players" NEVER touches body-part Transparency (cacheCharacterParts treats Transparency >= 1 as
--     "not a body part"); it only hides accessories / clothing / decals / particles and turns shadows off.
--   * Lighting changes go through State.SavedGraphics so Fullbright keeps its restore handshake.
local Telemetry -- assigned in [SECTION 8C]
local FpsBoost = {
    Token = 0,
    Busy = false,
    Sweeping = false,
    ModelCache = setmetatable({}, { __mode = "k" }),
    DescConns = {},
    Queue = {},
    QHead = 1,
    QTail = 0,
    Lite = { On = false, Saved = nil, Conns = {}, CharConns = {} },
    CapSaved = nil,
}

local function weakTable()
    return setmetatable({}, { __mode = "k" })
end

local FX_CLASSES = { ParticleEmitter = true, Trail = true, Beam = true, Fire = true, Smoke = true, Sparkles = true }

-- 4 ms slice per frame: a sweep over a 100k-part map can never hitch the game
function FpsBoost.newSlicer()
    local t0 = os.clock()
    return function()
        if os.clock() - t0 > 0.004 then
            RunService.Heartbeat:Wait()
            t0 = os.clock()
        end
    end
end

function FpsBoost.newSaved()
    return {
        QualityLevel = nil, MeshDetail = nil, GlobalShadows = nil, ShadowSoftness = nil,
        EnvDiffuse = nil, EnvSpecular = nil, FogEnd = nil, Terrain = nil, Technology = nil,
        Parts = weakTable(), Decals = weakTable(), Surface = weakTable(), Particles = weakTable(),
        Lights = weakTable(), Effects = weakTable(), Atmospheres = weakTable(), Sky = weakTable(),
        Explosions = weakTable(),
    }
end

-- Is this instance part of a character / NPC / HUD? (memoised per Model during a sweep)
function FpsBoost.isProtected(inst)
    local cache = FpsBoost.Sweeping and FpsBoost.ModelCache or nil
    local cur = inst
    while cur and cur ~= Workspace do
        if cur:IsA("Model") then
            local v = cache and cache[cur] or nil
            if v == nil then
                v = (cur:FindFirstChildOfClass("Humanoid") ~= nil) or (Players:GetPlayerFromCharacter(cur) ~= nil)
                if cache then
                    cache[cur] = v
                end
            end
            if v then
                return true
            end
        end
        cur = cur.Parent
    end
    return false
end

-- Instance-level reductions (flag aware). Every touched property is recorded first so it can be restored exactly.
function FpsBoost.optimize(inst, sv)
    if not inst or not inst.Parent then
        return
    end
    local P = Config.Performance
    if inst:IsA("BasePart") then
        if inst:IsA("Terrain") then
            return
        end
        local protected = FpsBoost.isProtected(inst)
        local rec = sv.Parts[inst]
        if not rec then
            rec = {
                Material = inst.Material,
                CastShadow = inst.CastShadow,
                Reflectance = inst.Reflectance,
                Fidelity = inst:IsA("MeshPart") and inst.RenderFidelity or nil,
                TextureID = nil,
            }
            sv.Parts[inst] = rec
        end
        inst.CastShadow = false
        if inst:IsA("MeshPart") then
            inst.RenderFidelity = Enum.RenderFidelity.Performance
        end
        if not protected then
            inst.Reflectance = 0
            if P.FpsSimplifyMaterials ~= false then
                local mat = inst.Material
                if mat ~= Enum.Material.Glass and mat ~= Enum.Material.ForceField and inst.Transparency < 0.3 then
                    inst.Material = Enum.Material.SmoothPlastic
                end
            end
            if P.FpsHideTextures ~= false and inst:IsA("MeshPart") then
                if rec.TextureID == nil then
                    rec.TextureID = inst.TextureID
                end
                inst.TextureID = ""
            end
        end
    elseif inst:IsA("Decal") or inst:IsA("Texture") then
        if P.FpsHideTextures ~= false and not FpsBoost.isProtected(inst) then
            if sv.Decals[inst] == nil then
                sv.Decals[inst] = inst.Transparency
            end
            inst.Transparency = 1
        end
    elseif inst:IsA("SurfaceAppearance") then
        if P.FpsHideTextures ~= false and inst.Parent and not FpsBoost.isProtected(inst) then
            sv.Surface[inst] = inst.Parent
            inst.Parent = nil
        end
    elseif FX_CLASSES[inst.ClassName] then
        if sv.Particles[inst] == nil then
            sv.Particles[inst] = inst.Enabled
        end
        inst.Enabled = false
    elseif inst:IsA("Light") then
        -- shadows off, light stays on: maps keep their brightness (aim / ESP visibility is unchanged)
        if sv.Lights[inst] == nil then
            sv.Lights[inst] = inst.Shadows
        end
        inst.Shadows = false
    elseif inst:IsA("Explosion") then
        if sv.Explosions[inst] == nil then
            sv.Explosions[inst] = inst.Visible
        end
        inst.Visible = false
    elseif inst:IsA("PostEffect") or inst:IsA("Clouds") then
        if sv.Effects[inst] == nil then
            sv.Effects[inst] = inst.Enabled
        end
        inst.Enabled = false
    elseif inst:IsA("Sky") then
        if sv.Sky[inst] == nil then
            sv.Sky[inst] = { Stars = inst.StarCount, Bodies = inst.CelestialBodiesShown }
        end
        inst.StarCount = 0
        inst.CelestialBodiesShown = false
    elseif inst:IsA("Atmosphere") then
        if sv.Atmospheres[inst] == nil then
            sv.Atmospheres[inst] = { Density = inst.Density, Glare = inst.Glare, Haze = inst.Haze }
        end
        inst.Density, inst.Glare, inst.Haze = 0, 0, 0
    end
end

function FpsBoost.optimizeSafe(inst, sv)
    pcall(FpsBoost.optimize, inst, sv)
end

-- Put every instance-level change back (budgeted, aborts if a newer apply started)
function FpsBoost.restoreInstances(sv, token)
    local slice = FpsBoost.newSlicer()
    local function alive()
        return token == nil or FpsBoost.Token == token
    end
    for inst, was in pairs(sv.Particles) do
        pcall(function() inst.Enabled = was end)
        sv.Particles[inst] = nil
        slice()
    end
    for inst, was in pairs(sv.Effects) do
        pcall(function() inst.Enabled = was end)
        sv.Effects[inst] = nil
        slice()
    end
    for inst, was in pairs(sv.Explosions) do
        pcall(function() inst.Visible = was end)
        sv.Explosions[inst] = nil
        slice()
    end
    for inst, was in pairs(sv.Lights) do
        pcall(function() inst.Shadows = was end)
        sv.Lights[inst] = nil
        slice()
    end
    for inst, props in pairs(sv.Atmospheres) do
        pcall(function()
            inst.Density, inst.Glare, inst.Haze = props.Density, props.Glare, props.Haze
        end)
        sv.Atmospheres[inst] = nil
    end
    for inst, props in pairs(sv.Sky) do
        pcall(function()
            inst.StarCount, inst.CelestialBodiesShown = props.Stars, props.Bodies
        end)
        sv.Sky[inst] = nil
    end
    for inst, parent in pairs(sv.Surface) do
        if parent and parent.Parent then
            pcall(function() inst.Parent = parent end)
        end
        sv.Surface[inst] = nil
        slice()
    end
    for inst, was in pairs(sv.Decals) do
        pcall(function() inst.Transparency = was end)
        sv.Decals[inst] = nil
        slice()
        if not alive() then
            return
        end
    end
    for inst, rec in pairs(sv.Parts) do
        pcall(function()
            inst.Material, inst.CastShadow, inst.Reflectance = rec.Material, rec.CastShadow, rec.Reflectance
            if rec.Fidelity ~= nil then
                inst.RenderFidelity = rec.Fidelity
            end
            if rec.TextureID ~= nil then
                inst.TextureID = rec.TextureID
            end
        end)
        sv.Parts[inst] = nil
        slice()
        if not alive() then
            return
        end
    end
end

function FpsBoost.captureGlobals(sv)
    pcall(function()
        if type(settings) == "function" then
            local rs = settings().Rendering
            sv.QualityLevel = rs.QualityLevel
            pcall(function() sv.MeshDetail = rs.MeshPartDetailLevel end)
        end
    end)
    if Lighting then
        pcall(function()
            sv.GlobalShadows, sv.ShadowSoftness, sv.FogEnd = Lighting.GlobalShadows, Lighting.ShadowSoftness, Lighting.FogEnd
            pcall(function()
                sv.EnvDiffuse, sv.EnvSpecular = Lighting.EnvironmentDiffuseScale, Lighting.EnvironmentSpecularScale
            end)
        end)
        if type(gethiddenproperty) == "function" and type(sethiddenproperty) == "function" then
            local okT, tech = pcall(gethiddenproperty, Lighting, "Technology")
            if okT then
                sv.Technology = tech
            end
        end
    end
    local terrain = Workspace:FindFirstChildOfClass("Terrain")
    if terrain then
        pcall(function()
            sv.Terrain = {
                Ref = terrain, WaveSize = terrain.WaterWaveSize, WaveSpeed = terrain.WaterWaveSpeed,
                Reflectance = terrain.WaterReflectance, Transparency = terrain.WaterTransparency, Decoration = terrain.Decoration,
            }
        end)
    end
end

function FpsBoost.applyGlobals(sv)
    pcall(function()
        if type(settings) == "function" then
            local rs = settings().Rendering
            rs.QualityLevel = Enum.QualityLevel.Level01
            pcall(function() rs.MeshPartDetailLevel = Enum.MeshPartDetailLevel.Level01 end)
        end
    end)
    if Lighting then
        pcall(function()
            Lighting.GlobalShadows = false
            Lighting.ShadowSoftness = 0
            Lighting.FogEnd = 999999
            pcall(function()
                Lighting.EnvironmentDiffuseScale = 0
                Lighting.EnvironmentSpecularScale = 0
            end)
            Lighting.Brightness = math.min(Lighting.Brightness, 2)
        end)
        if sv.Technology ~= nil then
            pcall(sethiddenproperty, Lighting, "Technology", Enum.Technology.Compatibility)
        end
    end
    local terrain = Workspace:FindFirstChildOfClass("Terrain")
    if terrain then
        pcall(function()
            terrain.WaterWaveSize, terrain.WaterWaveSpeed, terrain.WaterReflectance = 0, 0, 0
            terrain.WaterTransparency = 1
            terrain.Decoration = false
        end)
    end
end

function FpsBoost.restoreGlobals(sv)
    pcall(function()
        if type(settings) == "function" then
            local rs = settings().Rendering
            if sv.QualityLevel ~= nil then
                rs.QualityLevel = sv.QualityLevel
            end
            if sv.MeshDetail ~= nil then
                pcall(function() rs.MeshPartDetailLevel = sv.MeshDetail end)
            end
        end
    end)
    if Lighting then
        pcall(function()
            -- Fullbright owns shadows / fog while it is on: hand the original values to its restore point instead
            if not Config.Utilities.Fullbright then
                if sv.GlobalShadows ~= nil then Lighting.GlobalShadows = sv.GlobalShadows end
                if sv.FogEnd ~= nil then Lighting.FogEnd = sv.FogEnd end
            elseif State.SavedFullbright then
                if sv.GlobalShadows ~= nil then State.SavedFullbright.GlobalShadows = sv.GlobalShadows end
                if sv.FogEnd ~= nil then State.SavedFullbright.FogEnd = sv.FogEnd end
            end
            if sv.ShadowSoftness ~= nil then Lighting.ShadowSoftness = sv.ShadowSoftness end
            if sv.EnvDiffuse ~= nil then Lighting.EnvironmentDiffuseScale = sv.EnvDiffuse end
            if sv.EnvSpecular ~= nil then Lighting.EnvironmentSpecularScale = sv.EnvSpecular end
        end)
        if sv.Technology ~= nil and type(sethiddenproperty) == "function" then
            pcall(sethiddenproperty, Lighting, "Technology", sv.Technology)
        end
    end
    local t = sv.Terrain
    if t and t.Ref and t.Ref.Parent then
        pcall(function()
            t.Ref.WaterWaveSize, t.Ref.WaterWaveSpeed, t.Ref.WaterReflectance = t.WaveSize, t.WaveSpeed, t.Reflectance
            t.Ref.WaterTransparency = t.Transparency
            t.Ref.Decoration = t.Decoration
        end)
    end
end

-- New instances while Max FPS is on go through a 1.5 ms/frame queue (projectile / effect spam cannot lag the game)
function FpsBoost.enqueue(inst)
    if FpsBoost.QTail - FpsBoost.QHead < 4000 then
        FpsBoost.QTail = FpsBoost.QTail + 1
        FpsBoost.Queue[FpsBoost.QTail] = inst
    end
end

addConnection(RunService.Heartbeat:Connect(function()
    if FpsBoost.QHead > FpsBoost.QTail then
        return
    end
    local sv = State.SavedGraphics
    if not sv or not Config.Performance.PotatoGraphics or State.Unloaded then
        FpsBoost.Queue, FpsBoost.QHead, FpsBoost.QTail = {}, 1, 0
        return
    end
    local t0 = os.clock()
    while FpsBoost.QHead <= FpsBoost.QTail and os.clock() - t0 < 0.0015 do
        local inst = FpsBoost.Queue[FpsBoost.QHead]
        FpsBoost.Queue[FpsBoost.QHead] = nil
        FpsBoost.QHead = FpsBoost.QHead + 1
        if inst and inst.Parent then
            FpsBoost.optimizeSafe(inst, sv)
        end
    end
    if FpsBoost.QHead > FpsBoost.QTail then
        FpsBoost.QHead, FpsBoost.QTail = 1, 0
    end
end))

local function disconnectList(list)
    for i = #list, 1, -1 do
        pcall(function() list[i]:Disconnect() end)
        list[i] = nil
    end
end

-- MAX FPS MODE. Safe to call again while on: the new pass restores, then re-applies with the current flags.
function FpsBoost.set(on)
    on = (on == true)
    local wasOn = Config.Performance.PotatoGraphics == true
    Config.Performance.PotatoGraphics = on
    FpsBoost.Token = FpsBoost.Token + 1
    local token = FpsBoost.Token
    disconnectList(FpsBoost.DescConns)
    FpsBoost.Queue, FpsBoost.QHead, FpsBoost.QTail = {}, 1, 0
    if on ~= wasOn and Telemetry then
        Telemetry.noteBoost("Max FPS", on)
    end

    if on then
        local sv = State.SavedGraphics
        if not sv then
            sv = FpsBoost.newSaved()
            pcall(FpsBoost.captureGlobals, sv)
            State.SavedGraphics = sv
        end
        FpsBoost.applyGlobals(sv)
        local function hook(d)
            if Config.Performance.PotatoGraphics and not State.Unloaded then
                FpsBoost.enqueue(d)
            end
        end
        FpsBoost.DescConns[1] = Workspace.DescendantAdded:Connect(hook)
        if Lighting then
            FpsBoost.DescConns[2] = Lighting.DescendantAdded:Connect(hook)
        end
        FpsBoost.Busy = true
        task.spawn(function()
            FpsBoost.Sweeping = true
            FpsBoost.ModelCache = weakTable()
            local slice = FpsBoost.newSlicer()
            FpsBoost.restoreInstances(sv, token) -- flags may have changed since the last pass
            if FpsBoost.Token ~= token or State.Unloaded then
                return
            end
            if Lighting then
                for _, d in ipairs(Lighting:GetDescendants()) do
                    FpsBoost.optimizeSafe(d, sv)
                end
            end
            local list = Workspace:GetDescendants()
            for i = 1, #list do
                if FpsBoost.Token ~= token or State.Unloaded or not Config.Performance.PotatoGraphics then
                    return
                end
                FpsBoost.optimizeSafe(list[i], sv)
                slice()
            end
            FpsBoost.Sweeping = false
            FpsBoost.ModelCache = weakTable()
            FpsBoost.Busy = false
        end)
    else
        FpsBoost.Sweeping = false
        FpsBoost.ModelCache = weakTable()
        local sv = State.SavedGraphics
        State.SavedGraphics = nil
        if sv then
            FpsBoost.Busy = true
            FpsBoost.restoreGlobals(sv)
            task.spawn(function()
                FpsBoost.restoreInstances(sv, nil)
                if FpsBoost.Token == token then
                    FpsBoost.Busy = false
                end
            end)
        else
            FpsBoost.Busy = false
        end
    end
end

-- Flags that change what Max FPS touches: re-run the pass so the change takes effect immediately
function FpsBoost.refresh()
    if Config.Performance.PotatoGraphics then
        FpsBoost.set(true)
    end
end

-- LIGHT PLAYERS (was "Hide Other Players" in AUTO OBBY). Body Transparency is never touched, so the ESP part
-- cache, box sizing and aim part lookup keep working. Only decoration cost is removed.
local LITE_CLOTHING = { Shirt = true, Pants = true, ShirtGraphic = true, CharacterMesh = true }

function FpsBoost.isStandardRig(char)
    return char:FindFirstChildOfClass("Humanoid") ~= nil and char:FindFirstChild("Head") ~= nil
        and (char:FindFirstChild("UpperTorso") ~= nil or char:FindFirstChild("Torso") ~= nil)
end

function FpsBoost.liteInstance(d, rec, hideAccessories)
    if d:IsA("BasePart") then
        local inAccessory = d:FindFirstAncestorOfClass("Accessory") ~= nil
        if rec.Parts[d] == nil then
            rec.Parts[d] = { CastShadow = d.CastShadow, Transparency = inAccessory and d.Transparency or nil,
                Fidelity = d:IsA("MeshPart") and d.RenderFidelity or nil }
        end
        d.CastShadow = false
        if d:IsA("MeshPart") then
            d.RenderFidelity = Enum.RenderFidelity.Performance
        end
        if inAccessory and hideAccessories then
            d.Transparency = 1
        end
    elseif d:IsA("Decal") or d:IsA("Texture") then
        if rec.Decals[d] == nil then
            rec.Decals[d] = d.Transparency
        end
        d.Transparency = 1
    elseif d:IsA("SurfaceAppearance") then
        if d.Parent then
            rec.Parented[d] = d.Parent
            d.Parent = nil
        end
    elseif hideAccessories and LITE_CLOTHING[d.ClassName] then
        if d.Parent then
            rec.Parented[d] = d.Parent
            d.Parent = nil
        end
    elseif FX_CLASSES[d.ClassName] then
        if rec.Fx[d] == nil then
            rec.Fx[d] = d.Enabled
        end
        d.Enabled = false
    end
end

function FpsBoost.liteCharacter(char)
    local rec = FpsBoost.Lite.Saved
    if not rec or not char or not char.Parent then
        return
    end
    local hideAcc = FpsBoost.isStandardRig(char)
    for _, d in ipairs(char:GetDescendants()) do
        pcall(FpsBoost.liteInstance, d, rec, hideAcc)
    end
end

function FpsBoost.liteWatch(plr)
    local L = FpsBoost.Lite
    if plr == LocalPlayer or not L.On then
        return
    end
    local function bind(char)
        if not L.On or not char then
            return
        end
        task.delay(0.35, function() -- let the rig finish loading first
            if not L.On or State.Unloaded or not char.Parent then
                return
            end
            FpsBoost.liteCharacter(char)
            local old = L.CharConns[plr]
            if old then
                pcall(function() old:Disconnect() end)
            end
            L.CharConns[plr] = char.DescendantAdded:Connect(function(d)
                if L.On and L.Saved then
                    task.defer(function()
                        if L.On and d.Parent then
                            pcall(FpsBoost.liteInstance, d, L.Saved, FpsBoost.isStandardRig(char))
                        end
                    end)
                end
            end)
        end)
    end
    if plr.Character then
        bind(plr.Character)
    end
    L.Conns[#L.Conns + 1] = plr.CharacterAdded:Connect(bind)
end

function FpsBoost.setLitePlayers(on)
    on = (on == true)
    local L = FpsBoost.Lite
    local was = L.On
    Config.Performance.FpsLightPlayers = on
    L.On = on
    disconnectList(L.Conns)
    for plr, c in pairs(L.CharConns) do
        pcall(function() c:Disconnect() end)
        L.CharConns[plr] = nil
    end
    if on ~= was and Telemetry then
        Telemetry.noteBoost("Light Players", on)
    end
    if on then
        L.Saved = L.Saved or { Parts = weakTable(), Decals = weakTable(), Parented = weakTable(), Fx = weakTable() }
        for _, plr in ipairs(Players:GetPlayers()) do
            FpsBoost.liteWatch(plr)
        end
        L.Conns[#L.Conns + 1] = Players.PlayerAdded:Connect(function(plr)
            FpsBoost.liteWatch(plr)
        end)
    else
        local rec = L.Saved
        L.Saved = nil
        if rec then
            task.spawn(function()
                local slice = FpsBoost.newSlicer()
                for inst, parent in pairs(rec.Parented) do
                    if parent and parent.Parent then
                        pcall(function() inst.Parent = parent end)
                    end
                    slice()
                end
                for inst, was2 in pairs(rec.Fx) do
                    pcall(function() inst.Enabled = was2 end)
                    slice()
                end
                for inst, was2 in pairs(rec.Decals) do
                    pcall(function() inst.Transparency = was2 end)
                    slice()
                end
                for inst, p in pairs(rec.Parts) do
                    pcall(function()
                        inst.CastShadow = p.CastShadow
                        if p.Transparency ~= nil then
                            inst.Transparency = p.Transparency
                        end
                        if p.Fidelity ~= nil then
                            inst.RenderFidelity = p.Fidelity
                        end
                    end)
                    slice()
                end
            end)
        end
    end
end

-- FPS CAP (executor setfpscap). Remembers the previous cap and puts it back.
function FpsBoost.capSupported()
    return type(setfpscap) == "function"
end

function FpsBoost.setUnlockCap(on)
    on = (on == true)
    local was = Config.Performance.FpsUnlockCap == true
    Config.Performance.FpsUnlockCap = on
    if not FpsBoost.capSupported() then
        return
    end
    if on then
        if FpsBoost.CapSaved == nil then
            local cur = nil
            if type(getfpscap) == "function" then
                local okC, v = pcall(getfpscap)
                if okC and type(v) == "number" and v > 0 then
                    cur = v
                end
            end
            FpsBoost.CapSaved = cur or 60
        end
        pcall(setfpscap, 999)
    elseif FpsBoost.CapSaved ~= nil then
        pcall(setfpscap, FpsBoost.CapSaved)
        FpsBoost.CapSaved = nil
    end
    if on ~= was and Telemetry then
        Telemetry.noteBoost("FPS Unlock", on)
    end
end

-- Re-apply everything from Config (startup, profile reset)
function FpsBoost.syncAll()
    FpsBoost.set(Config.Performance.PotatoGraphics == true)
    FpsBoost.setLitePlayers(Config.Performance.FpsLightPlayers == true)
    FpsBoost.setUnlockCap(Config.Performance.FpsUnlockCap == true)
end

function FpsBoost.shutdown()
    FpsBoost.Token = FpsBoost.Token + 1
    Config.Performance.PotatoGraphics = false
    disconnectList(FpsBoost.DescConns)
    FpsBoost.Queue, FpsBoost.QHead, FpsBoost.QTail = {}, 1, 0
    pcall(FpsBoost.setLitePlayers, false)
    pcall(FpsBoost.setUnlockCap, false)
    local sv = State.SavedGraphics
    State.SavedGraphics = nil
    if sv then
        pcall(FpsBoost.restoreGlobals, sv)
        pcall(FpsBoost.restoreInstances, sv, nil)
    end
    FpsBoost.Busy = false
    FpsBoost.Sweeping = false
end

-- ============================================================================
-- [SECTION 8C] TELEMETRY (real FPS / frame time / ping / module cost history for the live graph)
-- ============================================================================
Telemetry = {
    Capacity = 120,       -- samples kept
    Interval = 0.5,       -- seconds per sample  => 60 s window
    Total = 0,            -- absolute sample counter (marks use it)
    Acc = 0, Frames = 0, Worst = 0,
    S = { fps = {}, frame = {}, ping = {}, aim = {}, esp = {}, targets = {} },
    Marks = {},
    Boost = nil,
    Listeners = {},
    Memory = 0,
    Hz = 0,
    LastRuns = 0,
}

local function telemetryPush(series, value)
    series[#series + 1] = value
    if #series > Telemetry.Capacity then
        table.remove(series, 1)
    end
end

function Telemetry.recentAvg(name, count)
    local s = Telemetry.S[name]
    local n = #s
    if n == 0 then
        return nil
    end
    local from = math.max(1, n - count + 1)
    local sum = 0
    for i = from, n do
        sum = sum + s[i]
    end
    return sum / (n - from + 1)
end

-- A boost switch is a real experiment: average FPS just before vs. average FPS after it settled
function Telemetry.noteBoost(label, on)
    local T = Telemetry
    T.Marks[#T.Marks + 1] = { at = T.Total, label = label, on = on }
    while #T.Marks > 12 do
        table.remove(T.Marks, 1)
    end
    T.Boost = { label = label, on = on, base = T.recentAvg("fps", 6), at = T.Total, after = nil }
end

function Telemetry.boostText()
    local b = Telemetry.Boost
    if not b then
        return "No boost change recorded yet. Toggle Max FPS, Light Players or FPS Unlock to measure it."
    end
    local state = b.on and "ON" or "OFF"
    if not b.base then
        return b.label .. " " .. state .. ": waiting for baseline samples..."
    end
    if not b.after then
        return string.format("%s %s: before %.0f FPS, measuring...", b.label, state, b.base)
    end
    local delta = b.after - b.base
    local pct = (b.base > 0) and (delta / b.base * 100) or 0
    return string.format("%s %s: %.0f -> %.0f FPS (%s%.0f%%)", b.label, state, b.base, b.after, delta >= 0 and "+" or "", pct)
end

function Telemetry.step(dt)
    local T = Telemetry
    if Config.Performance.TelemetryRecord == false or State.Unloaded then
        return
    end
    T.Acc = T.Acc + dt
    T.Frames = T.Frames + 1
    if dt > T.Worst then
        T.Worst = dt
    end
    if T.Acc < T.Interval then
        return
    end
    local fps = T.Frames / T.Acc
    local frameMs = T.Acc / T.Frames * 1000
    local ping = 0
    if StatsService then
        local okP, p = pcall(function()
            return StatsService.Network.ServerStatsItem["Data Ping"]:GetValue()
        end)
        if okP and isFiniteNumber(p) then
            ping = p
        end
    end
    local prof = State.Prof or {}
    local tracked = 0
    for _ in pairs(Registry) do
        tracked = tracked + 1
    end
    local runs = State.EspRunCount or 0
    T.Hz = (runs - T.LastRuns) / T.Acc
    T.LastRuns = runs
    telemetryPush(T.S.fps, fps)
    telemetryPush(T.S.frame, frameMs)
    telemetryPush(T.S.ping, ping)
    telemetryPush(T.S.aim, prof.Aim or 0)
    telemetryPush(T.S.esp, prof.ESP or 0)
    telemetryPush(T.S.targets, VisualHelper.espDrawn or 0)
    T.Total = T.Total + 1
    T.Acc, T.Frames, T.Worst = 0, 0, 0
    T.Tracked = tracked
    if T.Total % 10 == 1 and StatsService then
        pcall(function()
            T.Memory = StatsService:GetTotalMemoryUsageMb()
        end)
    end
    local b = T.Boost
    if b and not b.after and (T.Total - b.at) >= 16 then
        local sum, n = 0, 0
        local s = T.S.fps
        for i = math.max(1, #s - (T.Total - b.at - 4)), #s do
            sum, n = sum + s[i], n + 1
        end
        if n > 0 then
            b.after = sum / n
        end
    end
    for i = #T.Listeners, 1, -1 do
        local ok = pcall(T.Listeners[i])
        if not ok then
            table.remove(T.Listeners, i)
        end
    end
end

addConnection(RunService.Heartbeat:Connect(Telemetry.step))

function Telemetry.clear()
    for _, s in pairs(Telemetry.S) do
        for i = #s, 1, -1 do
            s[i] = nil
        end
    end
    Telemetry.Marks = {}
    Telemetry.Boost = nil
    Telemetry.Total = 0
end

if Config.Performance.PotatoGraphics or Config.Performance.FpsLightPlayers or Config.Performance.FpsUnlockCap then
    task.defer(function()
        if not State.Unloaded then
            FpsBoost.syncAll()
        end
    end)
end


-- Client Utilities & Movement Engine (Speed Boost, Noclip, Infinite Jump, Fullbright)
local UtilitiesEngine = {}

function UtilitiesEngine.applyFullbrightValues()
    if not Lighting or State.ApplyingFullbright then
        return
    end
    State.ApplyingFullbright = true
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
    State.ApplyingFullbright = false
end

function UtilitiesEngine.applyFullbright(enabled)
    Config.Utilities.Fullbright = (enabled == true)
    if enabled then
        if Lighting and not State.SavedFullbright then
            local saved = {}
            pcall(function()
                saved.Ambient = Lighting.Ambient
                saved.OutdoorAmbient = Lighting.OutdoorAmbient
                saved.Brightness = Lighting.Brightness
                saved.ClockTime = Lighting.ClockTime
                saved.FogStart = Lighting.FogStart
                saved.FogEnd = (State.SavedGraphics and State.SavedGraphics.FogEnd ~= nil) and State.SavedGraphics.FogEnd or Lighting.FogEnd
                saved.GlobalShadows = (State.SavedGraphics and State.SavedGraphics.GlobalShadows ~= nil) and State.SavedGraphics.GlobalShadows or Lighting.GlobalShadows
                pcall(function()
                    saved.ExposureCompensation = Lighting.ExposureCompensation
                end)
            end)
            State.SavedFullbright = saved
        end
        UtilitiesEngine.applyFullbrightValues()
        if Lighting and not State.FullbrightConn then
            State.FullbrightConn = Lighting.Changed:Connect(function(prop)
                if Config.Utilities.Fullbright and not State.Unloaded and not State.ApplyingFullbright then
                    if prop == "Ambient" or prop == "OutdoorAmbient" or prop == "Brightness" or prop == "ClockTime" or prop == "GlobalShadows" or prop == "FogEnd" or prop == "FogStart" then
                        UtilitiesEngine.applyFullbrightValues()
                    end
                end
            end)
        end
    else
        if State.FullbrightConn then
            pcall(function()
                State.FullbrightConn:Disconnect()
            end)
            State.FullbrightConn = nil
        end
        local saved = State.SavedFullbright
        if Lighting and saved then
            State.ApplyingFullbright = true
            pcall(function()
                if saved.Ambient ~= nil then Lighting.Ambient = saved.Ambient end
                if saved.OutdoorAmbient ~= nil then Lighting.OutdoorAmbient = saved.OutdoorAmbient end
                if saved.Brightness ~= nil then Lighting.Brightness = saved.Brightness end
                if saved.ClockTime ~= nil then Lighting.ClockTime = saved.ClockTime end
                if saved.FogStart ~= nil then Lighting.FogStart = saved.FogStart end
                if not Config.Performance.PotatoGraphics then
                    if saved.FogEnd ~= nil then Lighting.FogEnd = saved.FogEnd end
                    if saved.GlobalShadows ~= nil then Lighting.GlobalShadows = saved.GlobalShadows end
                elseif State.SavedGraphics then
                    if saved.FogEnd ~= nil then State.SavedGraphics.FogEnd = saved.FogEnd end
                    if saved.GlobalShadows ~= nil then State.SavedGraphics.GlobalShadows = saved.GlobalShadows end
                end
                pcall(function()
                    if saved.ExposureCompensation ~= nil then Lighting.ExposureCompensation = saved.ExposureCompensation end
                end)
            end)
            State.ApplyingFullbright = false
        end
        State.SavedFullbright = nil
    end
end

function UtilitiesEngine.restoreNoclipParts()
    if next(State.SavedNoclipParts) == nil then
        return
    end
    for part, origCollide in pairs(State.SavedNoclipParts) do
        if part and part.Parent then
            pcall(function()
                part.CanCollide = origCollide
            end)
        end
    end
    clearTable(State.SavedNoclipParts)
end

function UtilitiesEngine.applyNoclip(enabled)
    Config.Utilities.Noclip = (enabled == true)
    if enabled then
        UtilitiesEngine.stepNoclip()
    else
        UtilitiesEngine.restoreNoclipParts()
    end
end

function UtilitiesEngine.stepNoclip()
    if State.Unloaded or not Config.Utilities.Noclip then
        if next(State.SavedNoclipParts) ~= nil then
            UtilitiesEngine.restoreNoclipParts()
        end
        return
    end
    local char = State.LocalCharacter or LocalPlayer.Character
    if not char or not char.Parent then
        return
    end
    if next(State.NoclipParts) == nil then
        for _, desc in ipairs(char:GetDescendants()) do
            if desc:IsA("BasePart") then
                State.NoclipParts[desc] = true
            end
        end
    end
    for part in pairs(State.NoclipParts) do
        if part and part.Parent then
            if State.SavedNoclipParts[part] == nil then
                State.SavedNoclipParts[part] = part.CanCollide
            end
            if part.CanCollide then
                part.CanCollide = false
            end
        else
            State.NoclipParts[part] = nil
            State.SavedNoclipParts[part] = nil
        end
    end
end

function UtilitiesEngine.getLocalMovementRefs()
    local char = State.LocalCharacter or LocalPlayer.Character
    if not char or not char.Parent then
        return nil, nil, nil
    end
    local hum = (State.LocalHumanoid and State.LocalHumanoid.Parent == char) and State.LocalHumanoid or char:FindFirstChildOfClass("Humanoid")
    if hum then
        State.LocalHumanoid = hum
    end
    local root = (State.LocalRootPart and State.LocalRootPart.Parent) and State.LocalRootPart
        or char:FindFirstChild("HumanoidRootPart")
        or (char:IsA("Model") and char.PrimaryPart)
        or (char:IsA("BasePart") and char or char:FindFirstChildWhichIsA("BasePart", true))
    if root then
        State.LocalRootPart = root
    end
    if hum and hum.MaxHealth > 0 and hum.Health <= 0 then
        return nil, nil, nil
    end
    return char, hum, root
end

function UtilitiesEngine.getEffectiveJumpHeight(hum)
    if Config.Utilities.JumpEnabled then
        return math.clamp(tonumber(Config.Utilities.JumpHeight) or 16, 7, 120)
    end
    if State.OriginalJump then
        if State.OriginalJump.UseJumpPower == false and isFiniteNumber(State.OriginalJump.JumpHeight) and State.OriginalJump.JumpHeight > 1 then
            return math.clamp(State.OriginalJump.JumpHeight, 4, 120)
        elseif isFiniteNumber(State.OriginalJump.JumpPower) and State.OriginalJump.JumpPower > 1 then
            local g = math.max(Workspace.Gravity, 1)
            return math.clamp((State.OriginalJump.JumpPower * State.OriginalJump.JumpPower) / (2 * g), 4, 120)
        end
    end
    if hum and hum.Parent then
        local okH, useJP, jp, jh = pcall(function()
            return hum.UseJumpPower, hum.JumpPower, hum.JumpHeight
        end)
        if okH then
            if useJP == false and isFiniteNumber(jh) and jh > 1 then
                return math.clamp(jh, 4, 120)
            elseif isFiniteNumber(jp) and jp > 1 then
                local g = math.max(Workspace.Gravity, 1)
                return math.clamp((jp * jp) / (2 * g), 4, 120)
            end
        end
    end
    return 7.2
end

function UtilitiesEngine.applyJumpHeight(enabled)
    Config.Utilities.JumpEnabled = (enabled == true)
    local _, hum = UtilitiesEngine.getLocalMovementRefs()
    if not enabled then
        if hum and hum.Parent and State.OriginalJump then
            local orig = State.OriginalJump
            pcall(function()
                if orig.UseJumpPower ~= nil then hum.UseJumpPower = orig.UseJumpPower end
                if orig.JumpPower ~= nil then hum.JumpPower = orig.JumpPower end
                if orig.JumpHeight ~= nil then hum.JumpHeight = orig.JumpHeight end
            end)
        end
        State.OriginalJump = nil
    elseif hum and hum.Parent then
        UtilitiesEngine.syncJumpProperties(hum)
    end
end

function UtilitiesEngine.syncJumpProperties(hum)
    if not hum or not hum.Parent then
        return
    end
    if State.OriginalJump == nil then
        local saved = {}
        pcall(function()
            saved.UseJumpPower = hum.UseJumpPower
            saved.JumpPower = hum.JumpPower
            saved.JumpHeight = hum.JumpHeight
        end)
        State.OriginalJump = saved
    end
    local targetH = math.clamp(tonumber(Config.Utilities.JumpHeight) or 16, 7, 120)
    local g = math.max(Workspace.Gravity, 1)
    local targetPower = math.sqrt(2 * g * targetH)
    pcall(function()
        if hum.UseJumpPower == false then
            if math.abs(hum.JumpHeight - targetH) > 0.1 then
                hum.JumpHeight = targetH
            end
        else
            if math.abs(hum.JumpPower - targetPower) > 0.25 then
                hum.JumpPower = targetPower
            end
        end
    end)
end

function UtilitiesEngine.applyBunnyHop(enabled)
    Config.Utilities.BunnyHop = (enabled == true)
    if not enabled then
        State.BHopMomentum = 0
    end
end

function UtilitiesEngine.applySpeedBoost(enabled)
    Config.Utilities.SpeedEnabled = (enabled == true)
    State.WalkSpeedClamped = false
    State.WalkSpeedClampStrikes = 0
    State.LastWrittenWalkSpeed = nil
    local _, hum = UtilitiesEngine.getLocalMovementRefs()
    if not enabled then
        if hum and hum.Parent and State.OriginalWalkSpeed ~= nil then
            local orig = State.OriginalWalkSpeed
            pcall(function()
                hum.WalkSpeed = orig
            end)
        end
        State.OriginalWalkSpeed = nil
    end
end

function UtilitiesEngine.computeJumpVelocity(hum)
    local g = math.max(Workspace.Gravity, 1)
    if Config.Utilities.JumpEnabled then
        local targetH = math.clamp(tonumber(Config.Utilities.JumpHeight) or 16, 7, 120)
        return math.sqrt(2 * g * targetH)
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
    if State.OriginalJump then
        if State.OriginalJump.UseJumpPower == false and isFiniteNumber(State.OriginalJump.JumpHeight) and State.OriginalJump.JumpHeight > 0.5 then
            return math.sqrt(2 * g * math.clamp(State.OriginalJump.JumpHeight, 1, 200))
        elseif isFiniteNumber(State.OriginalJump.JumpPower) and State.OriginalJump.JumpPower > 1 then
            return math.clamp(State.OriginalJump.JumpPower, 10, 400)
        end
    end
    return 50
end

function UtilitiesEngine.performJump(source)
    if State.Unloaded then
        return false
    end
    local _, hum, root = UtilitiesEngine.getLocalMovementRefs()
    if not hum or not hum.Parent or not root or not root.Parent then
        return false
    end

    local humState = nil
    pcall(function()
        humState = hum:GetState()
    end)
    if humState == Enum.HumanoidStateType.Dead then
        return false
    end

    local curVel = Vector3.zero
    pcall(function()
        curVel = root.AssemblyLinearVelocity
    end)
    local launchX = isFiniteVector3(curVel) and curVel.X or 0
    local launchZ = isFiniteVector3(curVel) and curVel.Z or 0
    local curY = isFiniteVector3(curVel) and curVel.Y or 0

    local targetVelY = math.max(UtilitiesEngine.computeJumpVelocity(hum), 24)
    local isAirborne = (hum.FloorMaterial == Enum.Material.Air)
        or (humState == Enum.HumanoidStateType.Freefall)
        or (humState == Enum.HumanoidStateType.Jumping)
        or (humState == Enum.HumanoidStateType.FallingDown)

    State.ApplyingJumpImpulse = true

    if source == "BunnyHop" then
        local md = hum.MoveDirection
        local flat = Vector3.new(md.X, 0, md.Z)
        if flat.Magnitude > 0.05 then
            local dir = flat.Unit
            local baseSpd = Config.Utilities.SpeedEnabled and math.clamp(tonumber(Config.Utilities.WalkSpeed) or 24, 16, 150) or (State.OriginalWalkSpeed or 16)
            State.BHopMomentum = math.min((State.BHopMomentum or 0) + 3.6, 18)
            local hopHoriz = baseSpd + (Config.Utilities.SpeedEnabled and (State.BHopMomentum * 0.6) or State.BHopMomentum)
            launchX = dir.X * hopHoriz
            launchZ = dir.Z * hopHoriz
        end
        if curY < 0 then
            pcall(function()
                root.AssemblyLinearVelocity = Vector3.new(launchX, 0, launchZ)
            end)
        end
        pcall(function()
            hum:SetStateEnabled(Enum.HumanoidStateType.Jumping, true)
            hum:ChangeState(Enum.HumanoidStateType.Jumping)
        end)
        pcall(function()
            root.AssemblyLinearVelocity = Vector3.new(launchX, targetVelY, launchZ)
        end)
    elseif isAirborne then
        -- Mid-air Infinite Jump: reset downward fall velocity first, then apply upward impulse directly.
        -- Never force ChangeState(Jumping) while already airborne, which causes Roblox physics to slam downward.
        if curY < 0 then
            pcall(function()
                root.AssemblyLinearVelocity = Vector3.new(launchX, 0, launchZ)
            end)
        end
        if humState == Enum.HumanoidStateType.FallingDown or humState == Enum.HumanoidStateType.PlatformStanding or humState == Enum.HumanoidStateType.Ragdoll then
            pcall(function()
                hum:ChangeState(Enum.HumanoidStateType.Freefall)
            end)
        end
        pcall(function()
            root.AssemblyLinearVelocity = Vector3.new(launchX, math.max(curY, targetVelY), launchZ)
        end)
    else
        -- Grounded jump launch
        if curY < 0 then
            pcall(function()
                root.AssemblyLinearVelocity = Vector3.new(launchX, 0, launchZ)
            end)
        end
        pcall(function()
            hum:SetStateEnabled(Enum.HumanoidStateType.Jumping, true)
            hum:ChangeState(Enum.HumanoidStateType.Jumping)
        end)
        pcall(function()
            root.AssemblyLinearVelocity = Vector3.new(launchX, targetVelY, launchZ)
        end)
    end

    State.ApplyingJumpImpulse = false
    State.LastJumpTime = os.clock()
    State.LastJumpBoostTime = State.LastJumpTime
    return true
end

function UtilitiesEngine.triggerAirJump(forceTrigger)
    if State.Unloaded or not Config.Utilities.InfiniteJump or not State.LocalAlive then
        return false
    end
    local now = os.clock()
    if (now - (State.LastJumpTime or 0)) < 0.10 then
        return false
    end
    local _, hum, root = UtilitiesEngine.getLocalMovementRefs()
    if not hum or not root then
        return false
    end
    local humState = nil
    pcall(function()
        humState = hum:GetState()
    end)
    if humState == Enum.HumanoidStateType.Dead then
        return false
    end

    local isAirborne = (hum.FloorMaterial == Enum.Material.Air)
        or (humState == Enum.HumanoidStateType.Freefall)
        or (humState == Enum.HumanoidStateType.Jumping)
        or (humState == Enum.HumanoidStateType.FallingDown)

    if not isAirborne then
        -- First jump from solid ground: let Roblox handle native takeoff cleanly and debounce duplicate signals from this tap
        pcall(function()
            hum:SetStateEnabled(Enum.HumanoidStateType.Jumping, true)
        end)
        local okJumpProps, useJP, jp, jh = pcall(function()
            return hum.UseJumpPower, hum.JumpPower, hum.JumpHeight
        end)
        local jumpLocked = okJumpProps and ((useJP == false and (jh or 0) <= 0.5) or (useJP ~= false and (jp or 0) <= 1))
        if jumpLocked then
            return UtilitiesEngine.performJump("InfiniteJump")
        end
        State.LastJumpTime = now
        return false
    end

    if forceTrigger or isAirborne then
        return UtilitiesEngine.performJump("InfiniteJump")
    end
    return false
end

function UtilitiesEngine.ensureTouchJumpHook()
    if not UserInputService.TouchEnabled then
        return
    end
    local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if not pg then
        return
    end
    local touchGui = pg:FindFirstChild("TouchGui")
    local touchFrame = touchGui and touchGui:FindFirstChild("TouchControlFrame")
    local jumpBtn = touchFrame and touchFrame:FindFirstChild("JumpButton")
    if jumpBtn and jumpBtn:IsA("GuiObject") and State.HookedJumpButton ~= jumpBtn then
        State.HookedJumpButton = jumpBtn
        table.insert(State.LocalConns, jumpBtn.InputBegan:Connect(function(input)
            if State.Unloaded then
                return
            end
            if input.UserInputState == Enum.UserInputState.Begin and (input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1) then
                State.JumpButtonHeld = true
                State.JumpTouchInput = input
                if Config.Utilities.InfiniteJump then
                    UtilitiesEngine.triggerAirJump(true)
                end
            end
        end))
        table.insert(State.LocalConns, jumpBtn.InputEnded:Connect(function(input)
            if input == State.JumpTouchInput or input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
                State.JumpButtonHeld = false
                State.JumpTouchInput = nil
            end
        end))
        table.insert(State.LocalConns, UserInputService.TouchEnded:Connect(function(input)
            if State.JumpTouchInput and input == State.JumpTouchInput then
                State.JumpButtonHeld = false
                State.JumpTouchInput = nil
            end
        end))
    end
end

local function safeGetHumState(hum)
    local ok, st = pcall(hum.GetState, hum)
    return ok and st or nil
end

local function safeIsKeyDown(keyCode)
    local ok, down = pcall(UserInputService.IsKeyDown, UserInputService, keyCode)
    return ok and down == true
end

function UtilitiesEngine.stepMovement(dt)
    if State.Unloaded then
        return
    end
    local anyMoveActive = Config.Utilities.SpeedEnabled or Config.Utilities.JumpEnabled or Config.Utilities.BunnyHop or Config.Utilities.InfiniteJump
    if not anyMoveActive then
        State.BHopMomentum = 0
        return
    end

    UtilitiesEngine.ensureTouchJumpHook()

    local _, hum, root = UtilitiesEngine.getLocalMovementRefs()
    if not hum or not hum.Parent or not root or not root.Parent then
        return
    end

    local now = os.clock()
    local humState = safeGetHumState(hum)
    if humState == Enum.HumanoidStateType.Dead then
        return
    end

    local curVel = root.AssemblyLinearVelocity
    local onGroundNow = (hum.FloorMaterial ~= Enum.Material.Air) and (humState ~= Enum.HumanoidStateType.Freefall) and (humState ~= Enum.HumanoidStateType.Jumping)
    if onGroundNow then
        State.LastGroundedTime = now
    end

    -- 1. Jump Height Boost sync + takeoff-only anti-reset enforcement
    if Config.Utilities.JumpEnabled then
        UtilitiesEngine.syncJumpProperties(hum)
        local targetVelY = UtilitiesEngine.computeJumpVelocity(hum)
        local nearTakeoff = (now - (State.LastGroundedTime or 0)) <= 0.05
        if humState == Enum.HumanoidStateType.Jumping and nearTakeoff and isFiniteVector3(curVel) and curVel.Y > 2 and curVel.Y < (targetVelY * 0.65) and (now - (State.LastJumpBoostTime or 0)) >= 0.25 then
            State.LastJumpBoostTime = now
            root.AssemblyLinearVelocity = Vector3.new(curVel.X, targetVelY, curVel.Z)
            curVel = Vector3.new(curVel.X, targetVelY, curVel.Z)
        end
    end

    -- 2. Infinite Jump held-button fall rescue (lets mobile/PC players hold jump while falling to keep climbing)
    local isAirborne = (hum.FloorMaterial == Enum.Material.Air) or (humState == Enum.HumanoidStateType.Freefall) or (humState == Enum.HumanoidStateType.Jumping) or (humState == Enum.HumanoidStateType.FallingDown)
    if Config.Utilities.InfiniteJump and isAirborne then
        local spaceHeld = safeIsKeyDown(Enum.KeyCode.Space)
        if (State.JumpButtonHeld or spaceHeld or hum.Jump) and isFiniteVector3(curVel) and curVel.Y < -2.0 and (now - (State.LastJumpTime or 0)) >= 0.24 then
            UtilitiesEngine.performJump("InfiniteJump")
            curVel = root.AssemblyLinearVelocity
        end
    end

    -- 3. Speed Boost + Bunny Hop (strict X/Z horizontal separation from Y jump physics)
    if State.OriginalWalkSpeed == nil then
        local curSpd = hum.WalkSpeed
        State.OriginalWalkSpeed = (isFiniteNumber(curSpd) and curSpd > 0) and curSpd or 16
    end

    local moveDir = hum.MoveDirection
    local flatDir = isFiniteVector3(moveDir) and Vector3.new(moveDir.X, 0, moveDir.Z) or Vector3.zero
    local isMoving = flatDir.Magnitude > 0.05

    if Config.Utilities.BunnyHop then
        local isGrounded = onGroundNow and (isFiniteVector3(curVel) and curVel.Y <= 4.5 and curVel.Y >= -14.0)
        local wantsJump = isMoving or hum.Jump or State.JumpButtonHeld or safeIsKeyDown(Enum.KeyCode.Space)
        if wantsJump and isGrounded and (now - (State.LastAutoHopTime or 0)) >= 0.11 then
            State.LastAutoHopTime = now
            UtilitiesEngine.performJump("BunnyHop")
            curVel = root.AssemblyLinearVelocity
            isAirborne = true
        end
        if not isMoving then
            State.BHopMomentum = math.max((State.BHopMomentum or 0) - ((dt or 0.016) * 28), 0)
        end
    else
        State.BHopMomentum = 0
    end

    if Config.Utilities.SpeedEnabled or Config.Utilities.BunnyHop then
        local baseSpeed = State.OriginalWalkSpeed or 16
        local configuredSpeed = Config.Utilities.SpeedEnabled and math.clamp(tonumber(Config.Utilities.WalkSpeed) or 24, 16, 150) or baseSpeed
        local bhopBonus = (Config.Utilities.BunnyHop and isMoving) and (Config.Utilities.SpeedEnabled and ((State.BHopMomentum or 0) * 0.6) or (State.BHopMomentum or 0)) or 0
        local desiredSpeed = configuredSpeed + bhopBonus
        local method = Config.Utilities.SpeedMethod
        local useWalkSpeedMethod = (method == "WalkSpeed") or (method == "Hybrid" and not State.WalkSpeedClamped)

        if useWalkSpeedMethod then
            if method == "Hybrid"
                and State.LastWrittenWalkSpeed ~= nil
                and math.abs(State.LastWrittenWalkSpeed - desiredSpeed) < 0.25
                and (now - (State.LastSpeedWrite or 0)) > 0.05
                and (now - (State.LastSpeedWrite or 0)) < 0.35
                and hum.WalkSpeed < (desiredSpeed - 1.5)
            then
                State.WalkSpeedClampStrikes = (State.WalkSpeedClampStrikes or 0) + 1
                if State.WalkSpeedClampStrikes >= 5 then
                    State.WalkSpeedClamped = true
                    useWalkSpeedMethod = false
                end
            elseif math.abs(hum.WalkSpeed - desiredSpeed) > 0.15 then
                State.WalkSpeedClampStrikes = 0
                hum.WalkSpeed = desiredSpeed
                State.LastWrittenWalkSpeed = desiredSpeed
                State.LastSpeedWrite = now
            else
                State.WalkSpeedClampStrikes = 0
            end
        end

        if isMoving then
            local dirUnit = flatDir.Unit
            local activeWalk = math.max(hum.WalkSpeed, 0)
            local extraSpeed = desiredSpeed - activeWalk
            local needsFallbackMove = (not useWalkSpeedMethod) and extraSpeed > 0.25

            -- Consistent pure horizontal X/Z CFrame step when CFrame mode / anti-speed fallback is active (zero Y touch, zero jump stutter)
            if needsFallbackMove then
                local safeDt = math.clamp(dt or (1 / 60), 0.001, 0.05)
                local step = extraSpeed * safeDt
                root.CFrame = root.CFrame + Vector3.new(dirUnit.X * step, 0, dirUnit.Z * step)
            end

            -- Dedicated BHop air-strafe preserves live vertical Y velocity verbatim
            if Config.Utilities.BunnyHop and isAirborne then
                local liveVel = root.AssemblyLinearVelocity
                if isFiniteVector3(liveVel) then
                    local horizCur = Vector3.new(liveVel.X, 0, liveVel.Z)
                    local horizTarget = dirUnit * desiredSpeed
                    local blended = horizCur:Lerp(horizTarget, 0.32)
                    root.AssemblyLinearVelocity = Vector3.new(blended.X, liveVel.Y, blended.Z)
                end
            end
        end
    end
end

-- ----------------------------------------------------------------------------
-- GOD MODE  (layered CLIENT-SIDE immunity)
--   1. health lock (event + every frame)        2. touch shield (CanTouch off on body parts)
--   3. anti-void (ONLY when truly falling into the kill plane)   4. no fall-down / ragdoll state
--   5. anti-fling (spin + extreme velocity clamp)
-- It never touches your CFrame / camera / movement unless you are really falling into the void.
-- Damage that is calculated and applied by the SERVER cannot be cancelled from the client.
-- ----------------------------------------------------------------------------
function UtilitiesEngine.humState(hum)
    local ok, state = pcall(hum.GetState, hum)
    return ok and state or nil
end

function UtilitiesEngine.setGodStates(hum, on)
    if not hum then
        return
    end
    for _, st in ipairs({ Enum.HumanoidStateType.FallingDown, Enum.HumanoidStateType.Ragdoll }) do
        pcall(hum.SetStateEnabled, hum, st, not on)
    end
end

function UtilitiesEngine.releaseGodParts()
    for part in pairs(State.GodTouchParts) do
        if part and part.Parent then
            pcall(function()
                part.CanTouch = true
            end)
        end
    end
    clearTable(State.GodTouchParts)
end

-- Undo EVERYTHING God Mode touched (works even when the humanoid is dead)
function UtilitiesEngine.releaseGodAll(hum)
    UtilitiesEngine.releaseGodParts()
    UtilitiesEngine.setGodStates(hum, false)
    State.GodLastSafe = nil
end

-- A humanoid that is in the Dead state but has health again (what an old health lock left behind)
-- can never walk again. Finish the death so the game can respawn the character normally.
function UtilitiesEngine.isZombie(hum)
    return hum ~= nil and hum.Parent ~= nil and hum.Health > 0 and UtilitiesEngine.humState(hum) == Enum.HumanoidStateType.Dead
end

function UtilitiesEngine.forceRespawn(char, hum)
    if hum then
        pcall(function()
            hum.Health = 0
        end)
    end
    if char then
        pcall(function()
            char:BreakJoints()
        end)
    end
end

-- Manual rescue button: restores movement states and respawns a character stuck in the dead state
function UtilitiesEngine.unstick()
    local char = State.LocalCharacter or LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    UtilitiesEngine.releaseGodParts()
    if not hum then
        return
    end
    for _, st in ipairs({ Enum.HumanoidStateType.FallingDown, Enum.HumanoidStateType.Ragdoll, Enum.HumanoidStateType.GettingUp }) do
        pcall(hum.SetStateEnabled, hum, st, true)
    end
    if UtilitiesEngine.isZombie(hum) then
        UtilitiesEngine.forceRespawn(char, hum)
        return
    end
    pcall(function()
        hum.PlatformStand = false
        hum.Sit = false
        hum.AutoRotate = true
    end)
    if hum.Health > 0 then
        pcall(hum.ChangeState, hum, Enum.HumanoidStateType.GettingUp)
    end
end

function UtilitiesEngine.hookGodHumanoid(hum)
    if not hum or State.GodHum == hum then
        return
    end
    State.GodHum = hum
    State.GodDeadHandled = nil
    UtilitiesEngine.setGodStates(hum, true)
    -- LocalConns are disconnected automatically whenever the character changes
    table.insert(State.LocalConns, hum.HealthChanged:Connect(function(h)
        -- Only ever top up a LIVING humanoid. Writing health back after it reached 0 leaves a
        -- "dead but alive" character that cannot move and never respawns.
        if Config.Utilities.GodMode and not State.Unloaded and h > 0 and hum.MaxHealth > 0 and h < hum.MaxHealth
            and UtilitiesEngine.humState(hum) ~= Enum.HumanoidStateType.Dead then
            pcall(function()
                hum.Health = hum.MaxHealth
            end)
        end
    end))
    -- A real (server side) death cannot be cancelled: hand control back immediately
    table.insert(State.LocalConns, hum.Died:Connect(function()
        UtilitiesEngine.releaseGodAll(hum)
    end))
end

function UtilitiesEngine.fillBodyParts(char)
    if next(State.NoclipParts) == nil and char then
        for _, desc in ipairs(char:GetDescendants()) do
            if desc:IsA("BasePart") then
                State.NoclipParts[desc] = true
            end
        end
    end
end

function UtilitiesEngine.stepGod()
    -- A real death cannot be prevented from the client: release everything so respawn works normally
    local gh = State.GodHum
    if gh and gh.Parent and (gh.Health <= 0 or UtilitiesEngine.humState(gh) == Enum.HumanoidStateType.Dead) then
        if State.GodDeadHandled ~= gh then
            State.GodDeadHandled = gh
            UtilitiesEngine.releaseGodAll(gh)
            if UtilitiesEngine.isZombie(gh) then
                UtilitiesEngine.forceRespawn(gh.Parent, gh)
            end
        end
        return
    end

    local char, hum, root = UtilitiesEngine.getLocalMovementRefs()
    if not char or not hum or not root then
        return
    end
    if State.GodHum ~= hum then
        UtilitiesEngine.hookGodHumanoid(hum)
    end

    -- 1. health lock
    if hum.MaxHealth > 0 and hum.Health > 0 and hum.Health < hum.MaxHealth then
        hum.Health = hum.MaxHealth
    end

    -- 2. touch shield
    if Config.Utilities.GodTouchShield then
        UtilitiesEngine.fillBodyParts(char)
        for part in pairs(State.NoclipParts) do
            if part and part.Parent then
                if part.CanTouch then
                    part.CanTouch = false
                end
                State.GodTouchParts[part] = true
            end
        end
    elseif next(State.GodTouchParts) ~= nil then
        UtilitiesEngine.releaseGodParts()
    end

    local pos = root.Position
    if not isFiniteVector3(pos) then
        return
    end
    local now = os.clock()

    -- 3. anti-void: remember the last grounded spot; only act when REALLY falling into the kill height
    if hum.FloorMaterial ~= Enum.Material.Air and (now - State.GodSafeTick) >= 0.25 then
        State.GodSafeTick = now
        State.GodLastSafe = pos
    end
    local safe, killY = State.GodLastSafe, Workspace.FallenPartsDestroyHeight
    if safe and isFiniteNumber(killY) and not Config.Utilities.TPBlind and (now - State.GodVoidTick) > 0.75 then
        local vy = root.AssemblyLinearVelocity.Y
        if pos.Y < killY + 40 and vy < -20 and safe.Y > killY + 80 then
            State.GodVoidTick = now
            root.CFrame = CFrame.new(safe + Vector3.new(0, 4, 0)) * (root.CFrame - root.CFrame.Position)
            root.AssemblyLinearVelocity = Vector3.zero
            return
        end
    end

    -- 4. anti-fling
    if root.AssemblyAngularVelocity.Magnitude > 80 then
        root.AssemblyAngularVelocity = Vector3.zero
    end
    local lv = root.AssemblyLinearVelocity
    if lv.Magnitude > 400 then
        root.AssemblyLinearVelocity = lv.Unit * 400
    end
end

function UtilitiesEngine.applyGodMode(enabled)
    Config.Utilities.GodMode = (enabled == true)
    -- NOT filtered by health: turning God Mode off must also work on a dead / stuck humanoid
    local char = State.LocalCharacter or LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if enabled then
        State.GodActive = true
        State.GodDeadHandled = nil
        if hum and hum.Health > 0 and UtilitiesEngine.humState(hum) ~= Enum.HumanoidStateType.Dead then
            UtilitiesEngine.hookGodHumanoid(hum)
            pcall(UtilitiesEngine.stepGod)
        end
    else
        local was = State.GodActive or State.GodHum ~= nil
        local old = State.GodHum
        State.GodActive = false
        State.GodDeadHandled = nil
        State.GodHum = nil
        State.GodLastSafe = nil
        if was then
            UtilitiesEngine.releaseGodAll(old)
            if hum and hum ~= old then
                UtilitiesEngine.setGodStates(hum, false)
            end
        end
        -- already stuck in the dead state: finish the death so the game respawns the character
        if UtilitiesEngine.isZombie(hum) then
            UtilitiesEngine.forceRespawn(char, hum)
        end
    end
end

-- ----------------------------------------------------------------------------
-- TP BLIND  (stick behind the closest enemy, FACE their back, re-target on death)
--   Runs on a render step just before the camera/aimbot step, so our rotation is the last
--   thing written before rendering and game scripts (shift-lock etc.) cannot turn us away.
-- ----------------------------------------------------------------------------
local BLIND_STEP = "TeamAkiTPBlind"

function UtilitiesEngine.blindRestoreRotate()
    local hum = State.BlindRotateHum
    State.BlindRotateHum = nil
    if hum and hum.Parent then
        pcall(function()
            hum.AutoRotate = true
        end)
    end
end

function UtilitiesEngine.blindRestoreCollide()
    for part, orig in pairs(State.BlindSaved) do
        if part and part.Parent then
            pcall(function()
                part.CanCollide = orig
            end)
        end
    end
    clearTable(State.BlindSaved)
end

-- returns entry, rootPart when the target is still alive, otherwise nil
function UtilitiesEngine.blindTargetAlive(key)
    local entry = Registry[key]
    if not entry or not isEntryAlive(entry) then
        return nil
    end
    local rp = entry.RootPart
    if not rp or not rp.Parent or not isFiniteVector3(rp.Position) then
        return nil
    end
    return entry, rp
end

function UtilitiesEngine.blindPickTarget(myPos)
    local opts = { ignoreBots = Config.Utilities.TPBlindIgnoreBots, checkTeam = true, maxDistance = math.huge }
    local bestKey, bestEntry, bestRoot, bestDist = nil, nil, nil, math.huge
    for key in pairs(Registry) do
        if key ~= LocalPlayer then
            local ok, entry = IsValidTarget(key, opts)
            local rp = ok and entry and entry.RootPart
            if rp and rp.Parent then
                local d = (rp.Position - myPos).Magnitude
                if d < bestDist then
                    bestKey, bestEntry, bestRoot, bestDist = key, entry, rp, d
                end
            end
        end
    end
    return bestKey, bestEntry, bestRoot
end

function UtilitiesEngine.blindStep(dt)
    if State.Unloaded or not Config.Utilities.TPBlind then
        return
    end
    local char, hum, root = UtilitiesEngine.getLocalMovementRefs()
    if not char or not hum or not root then
        State.BlindKey = nil
        return
    end
    dt = math.clamp(tonumber(dt) or 0.016, 0.001, 0.1)
    local U = Config.Utilities
    local now = os.clock()
    local key = State.BlindKey
    local entry, trp

    -- keep / validate / re-acquire the target
    if key then
        entry, trp = UtilitiesEngine.blindTargetAlive(key)
        if entry and now >= State.BlindNextVerify then
            State.BlindNextVerify = now + 0.4
            local ok = IsValidTarget(key, { ignoreBots = U.TPBlindIgnoreBots, checkTeam = true, maxDistance = math.huge })
            if not ok then
                entry = nil
            end
        end
        if not entry then
            key = nil
            State.BlindKey = nil
            State.BlindLastLook = nil
        end
    end
    if not key then
        if now < State.BlindNextAcquire then
            return
        end
        State.BlindNextAcquire = now + 0.1
        key, entry, trp = UtilitiesEngine.blindPickTarget(root.Position)
        if not key then
            UtilitiesEngine.blindRestoreRotate() -- nobody to stick to: give the controls back
            UtilitiesEngine.blindRestoreCollide()
            return
        end
        State.BlindKey = key
        State.BlindNextVerify = now + 0.4
        State.BlindLastLook = nil -- new target: snap behind it instantly
    end

    -- we must not push the enemy or get shoved by walls, and the humanoid must not turn us away
    if hum.AutoRotate then
        State.BlindRotateHum = hum
        hum.AutoRotate = false
    end
    UtilitiesEngine.fillBodyParts(char)
    for part in pairs(State.NoclipParts) do
        if part and part.Parent and part.CanCollide then
            if State.BlindSaved[part] == nil then
                State.BlindSaved[part] = true
            end
            part.CanCollide = false
        end
    end

    -- behind the enemy (smoothed so spinning / jittery enemies do not whip us around)
    local tcf = trp.CFrame
    local look = Vector3.new(tcf.LookVector.X, 0, tcf.LookVector.Z)
    local prev = State.BlindLastLook
    if look.Magnitude < 0.05 then
        look = prev or Vector3.new(0, 0, -1)
    else
        look = look.Unit
        if prev then
            local mixed = prev:Lerp(look, 1 - math.exp(-dt * 14))
            look = (mixed.Magnitude > 0.05) and mixed.Unit or prev
        end
    end
    State.BlindLastLook = look

    local tpos = tcf.Position
    local dist = math.clamp(tonumber(U.TPBlindDistance) or 3, 1, 25)
    local pos = Vector3.new(tpos.X - look.X * dist, tpos.Y, tpos.Z - look.Z * dist)
    root.CFrame = CFrame.lookAt(pos, Vector3.new(tpos.X, pos.Y, tpos.Z)) -- we face their back
    root.AssemblyLinearVelocity = Vector3.zero
    root.AssemblyAngularVelocity = Vector3.zero

    -- camera looks at the enemy's back too (an enabled aimbot runs later and still overrides this)
    if U.TPBlindLookCam then
        local cam = Workspace.CurrentCamera
        if cam then
            local head = trp.Parent and trp.Parent:FindFirstChild("Head")
            local aim = (head and head:IsA("BasePart")) and head.Position or (tpos + Vector3.new(0, 1.5, 0))
            local camPos = cam.CFrame.Position
            if (aim - camPos).Magnitude > 0.5 then
                cam.CFrame = CFrame.lookAt(camPos, aim)
            end
        end
    end
end

function UtilitiesEngine.applyTPBlind(enabled)
    Config.Utilities.TPBlind = (enabled == true)
    State.BlindKey, State.BlindNextAcquire, State.BlindNextVerify, State.BlindLastLook = nil, 0, 0, nil
    pcall(function()
        RunService:UnbindFromRenderStep(BLIND_STEP)
    end)
    State.BlindBound = false
    if enabled then
        State.BlindBound = true
        RunService:BindToRenderStep(BLIND_STEP, Enum.RenderPriority.Camera.Value + 10, function(dt)
            pcall(UtilitiesEngine.blindStep, dt)
        end)
    else
        UtilitiesEngine.blindRestoreRotate()
        UtilitiesEngine.blindRestoreCollide()
    end
end

-- called from syncAll (respawn, reload, reset defaults)
function UtilitiesEngine.syncGodBlind()
    UtilitiesEngine.applyGodMode(Config.Utilities.GodMode)
    if not Config.Utilities.TPBlind and State.BlindBound then
        UtilitiesEngine.applyTPBlind(false)
    end
end

function UtilitiesEngine.syncLight()
    if Config.Utilities.Fullbright then
        UtilitiesEngine.applyFullbrightValues()
    end
    UtilitiesEngine.ensureTouchJumpHook()
end

function UtilitiesEngine.syncAll(preserveClamp)
    local prevClamped = State.WalkSpeedClamped
    local prevStrikes = State.WalkSpeedClampStrikes
    UtilitiesEngine.applyFullbright(Config.Utilities.Fullbright)
    UtilitiesEngine.applyNoclip(Config.Utilities.Noclip)
    UtilitiesEngine.applySpeedBoost(Config.Utilities.SpeedEnabled)
    if preserveClamp and Config.Utilities.SpeedEnabled then
        State.WalkSpeedClamped = prevClamped
        State.WalkSpeedClampStrikes = prevStrikes
    end
    UtilitiesEngine.applyJumpHeight(Config.Utilities.JumpEnabled)
    UtilitiesEngine.applyBunnyHop(Config.Utilities.BunnyHop)
    UtilitiesEngine.ensureTouchJumpHook()
    UtilitiesEngine.syncGodBlind()
end

State.OnHumanoidJumpChanged = function(hum)
    if Config.Utilities.InfiniteJump and hum and hum.FloorMaterial == Enum.Material.Air then
        UtilitiesEngine.triggerAirJump(false)
    end
end

State.OnLocalCharacterBound = function()
    UtilitiesEngine.syncAll(false)
end

State.OnSystemsReloaded = function()
    UtilitiesEngine.syncAll(true)
end

addConnection(RunService.Stepped:Connect(function()
    if not State.Unloaded and (Config.Utilities.Noclip or next(State.SavedNoclipParts) ~= nil) then
        pcall(UtilitiesEngine.stepNoclip)
    end
end))

addConnection(RunService.Heartbeat:Connect(function(dt)
    if not State.Unloaded and (Config.Utilities.SpeedEnabled or Config.Utilities.JumpEnabled or Config.Utilities.BunnyHop or Config.Utilities.InfiniteJump) then
        pcall(UtilitiesEngine.stepMovement, dt)
    end
end))

-- God Mode (separate connection: it must run even when no movement util is on)
addConnection(RunService.Heartbeat:Connect(function()
    if State.Unloaded then
        return
    end
    if Config.Utilities.GodMode then
        pcall(UtilitiesEngine.stepGod)
    end
end))

addConnection(UserInputService.JumpRequest:Connect(function()
    if not State.Unloaded and Config.Utilities.InfiniteJump then
        UtilitiesEngine.triggerAirJump(true)
    end
end))

addConnection(UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if State.Unloaded or gameProcessed or not Config.Utilities.InfiniteJump then
        return
    end
    if input.KeyCode == Enum.KeyCode.Space or input.KeyCode == Enum.KeyCode.ButtonA then
        UtilitiesEngine.triggerAirJump(false)
    end
end))

if Config.Utilities.Fullbright then
    task.defer(function()
        if not State.Unloaded and Config.Utilities.Fullbright then
            UtilitiesEngine.applyFullbright(true)
        end
    end)
end

local function applyThicknessImmediate()
    local st, strans = VisualHelper.resolveStrokeThickness(Config.Aimbot.FOVThickness, Config.Aimbot.Enabled and 0.14 or 0.44)
    FOVStroke.Thickness = st
    FOVStroke.Transparency = strans
    if DrawingFOV then
        pcall(function()
            local fovT, fovOp = VisualHelper.resolveDrawingThickness(Config.Aimbot.FOVThickness, Config.Aimbot.Enabled and 0.92 or 0.65)
            DrawingFOV.Thickness = fovT
            DrawingFOV.Transparency = fovOp
        end)
    end
    local cam = State.Camera or Workspace.CurrentCamera
    if cam then
        local vp = cam.ViewportSize
        pcall(updateAllESP, cam, vp, Vector2.new(vp.X * 0.5, vp.Y * 0.5))
    end
end

local function bindMainRenderLoop()
    pcall(function()
        RunService:UnbindFromRenderStep(RENDER_STEP_NAME)
    end)
    RunService:BindToRenderStep(RENDER_STEP_NAME, Enum.RenderPriority.Camera.Value + 50, function(dt)
        pcall(onRenderStepFrame, dt)
    end)
end

State.LastRenderTick = os.clock()
bindMainRenderLoop()

-- Heartbeat watchdog: guarantees RenderStep & 1.0s full sync NEVER stop after death/respawn/TP
addConnection(RunService.Heartbeat:Connect(function()
    if State.Unloaded then
        return
    end
    local now = os.clock()
    if (now - State.LastRenderTick) >= 0.5 then
        State.LastRenderTick = now
        bindMainRenderLoop()
    end
    if (now - State.LastSafetySync) >= SAFETY_SYNC_INTERVAL then
        State.LastSafetySync = now
        pcall(runPeriodicSafetySync)
    end
end))

-- ============================================================================
-- [SECTION 9] MATERIAL 3 UI SYSTEM (MATTE BLACK + AURA RED)  -  TEAM AKI - AIM & ESP
-- ============================================================================
-- Everything UI related lives inside one function so it has its own local-variable
-- budget (the main chunk is close to the 200-local limit). Layout:
--   header (title, live status badge, minimise / close)  |  navigation rail  |  scrolling page
-- All drag / tap tracking goes through ONE shared input hub, so an idle panel costs nothing per frame.
local function buildTeamAkiUI()
    local PANEL_TITLE = "TEAM AKI - AIM & ESP"
    local BASE_W, BASE_H = 440, 468
    local HEADER_H, RAIL_W = 52, 70

    local MainGui = Instance.new("ScreenGui")
    MainGui.Name = "Shell_" .. STEALTH_UID
    MainGui.IgnoreGuiInset = true
    MainGui.ResetOnSpawn = false
    MainGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    MainGui.DisplayOrder = 1000
    protectGui(MainGui)
    mountGuiSafely(MainGui)
    State.MainGui = MainGui

    local UI = { Title = PANEL_TITLE }
    UI.syncVimPointer = function() end
    UI.refreshTriggerControls = function() end
    UI.clampPanelToViewport = function() end
    UI.syncPills = function() end
    UI.syncAll = function() end
    UI.onTelemetryVisible = function() end

    -- Material 3 tokens: matte black surfaces + Aura Red accents
    local Palette = {
        Base = Color3.fromRGB(9, 9, 11),            -- #09090B  window canvas
        Card = Color3.fromRGB(17, 17, 21),          -- #111115  elevated card
        Card2 = Color3.fromRGB(22, 22, 28),         -- #16161C  higher elevation
        Border = Color3.fromRGB(36, 36, 45),        -- #24242D  crisp border
        Soft = Color3.fromRGB(28, 28, 36),          -- #1C1C24  control resting
        Hover = Color3.fromRGB(37, 37, 48),         -- #252530  control hovered / focused
        Accent = Color3.fromRGB(255, 46, 76),       -- #FF2E4C  Aura Red primary
        AccentDeep = Color3.fromRGB(200, 30, 55),   -- #C81E37  pressed / deep accent
        AuraTint = Color3.fromRGB(43, 17, 23),      -- #2B1117  soft aura container
        Mint = Color3.fromRGB(255, 77, 103),        -- #FF4D67  active highlight (kept key name for the tab code)
        Text = Color3.fromRGB(244, 244, 246),       -- #F4F4F6
        Muted = Color3.fromRGB(158, 158, 168),      -- #9E9EA8
        Off = Color3.fromRGB(42, 42, 53),           -- switch track (inactive matte slate)
        Danger = Color3.fromRGB(200, 30, 55),
        Amber = Color3.fromRGB(255, 183, 77),
    }
    Palette.Edge = Palette.Border

    -- ------------------------------------------------------------------------
    -- Construction helpers (properties first, Parent last = one replication)
    -- ------------------------------------------------------------------------
    local tweenInfoCache = {}
    local function tween(obj, duration, props, style)
        style = style or Enum.EasingStyle.Quint
        local key = tostring(duration) .. tostring(style)
        local info = tweenInfoCache[key]
        if not info then
            info = TweenInfo.new(duration, style, Enum.EasingDirection.Out)
            tweenInfoCache[key] = info
        end
        local tw = TweenService:Create(obj, info, props)
        tw:Play()
        return tw
    end

    local function new(className, props, parent)
        local inst = Instance.new(className)
        for key, value in pairs(props) do
            inst[key] = value
        end
        inst.Parent = parent
        return inst
    end

    local function merge(defaults, props)
        for key, value in pairs(props) do
            defaults[key] = value
        end
        return defaults
    end

    local function corner(parent, radius)
        return new("UICorner", {
            CornerRadius = (radius == -1) and UDim.new(1, 0) or UDim.new(0, radius),
        }, parent)
    end

    local function stroke(parent, color, transparency, thickness)
        return new("UIStroke", {
            Color = color or Palette.Border,
            Transparency = transparency or 0,
            Thickness = thickness or 1,
            ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
        }, parent)
    end

    local function label(parent, props)
        return new("TextLabel", merge({
            BackgroundTransparency = 1,
            BorderSizePixel = 0,
            Font = Enum.Font.GothamMedium,
            TextSize = 12.5,
            TextColor3 = Palette.Text,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
            ZIndex = 5,
        }, props), parent)
    end

    local function button(parent, props)
        return new("TextButton", merge({
            AutoButtonColor = false,
            BorderSizePixel = 0,
            Text = "",
            Font = Enum.Font.GothamBold,
            TextSize = 11.5,
            TextColor3 = Palette.Text,
            ZIndex = 5,
        }, props), parent)
    end

    -- ------------------------------------------------------------------------
    -- Shared input hub: widgets only join while they actually track a finger.
    -- ------------------------------------------------------------------------
    local Hub = { list = {} }

    function Hub.start(handler)
        handler.on = true
        if not handler.listed then
            handler.listed = true
            Hub.list[#Hub.list + 1] = handler
        end
    end

    function Hub.stop(handler)
        handler.on = false
    end

    local function hubDispatch(kind, input)
        local list = Hub.list
        local n = #list
        if n == 0 then
            return
        end
        local i = 1
        while i <= n do
            local handler = list[i]
            if handler.on then
                local fn = handler[kind]
                if fn then
                    fn(input)
                end
                i = i + 1
            else
                handler.listed = false
                list[i] = list[n]
                list[n] = nil
                n = n - 1
            end
        end
    end

    addConnection(UserInputService.InputChanged:Connect(function(input)
        hubDispatch("changed", input)
    end))
    addConnection(UserInputService.InputEnded:Connect(function(input)
        hubDispatch("ended", input)
    end))
    addConnection(UserInputService.TouchEnded:Connect(function(input)
        hubDispatch("ended", input)
    end))

    local function isPress(input)
        return input.UserInputState == Enum.UserInputState.Begin
            and (input.UserInputType == Enum.UserInputType.Touch
                or input.UserInputType == Enum.UserInputType.MouseButton1)
    end

    -- Scroll-guarded tap: vertical scrolling on mobile never triggers an accidental press
    local function bindSafeTap(btn, scrollParent, callback)
        local scrollFrame = (scrollParent and scrollParent:IsA("ScrollingFrame")) and scrollParent or nil
        local tracked, startPos = nil, nil
        local startCanvasY, maxMove, pressed = 0, 0, false
        local handler = {}

        local function measure(input)
            if startPos then
                local dx = input.Position.X - startPos.X
                local dy = input.Position.Y - startPos.Y
                local dist = math.sqrt(dx * dx + dy * dy)
                if dist > maxMove then
                    maxMove = dist
                end
            end
        end

        handler.changed = function(input)
            if not tracked then
                Hub.stop(handler)
                return
            end
            if not InputGuard.isActiveState(tracked.UserInputState) then
                tracked = nil
                Hub.stop(handler)
                return
            end
            if input == tracked
                or (tracked.UserInputType == Enum.UserInputType.MouseButton1
                    and input.UserInputType == Enum.UserInputType.MouseMovement) then
                measure(input)
            end
        end

        handler.ended = function(input)
            if input == tracked then
                measure(input)
                tracked = nil
                Hub.stop(handler)
            end
        end

        btn.InputBegan:Connect(function(input)
            if isPress(input) then
                pressed = true
                tracked = input
                startPos = input.Position
                startCanvasY = scrollFrame and scrollFrame.CanvasPosition.Y or 0
                maxMove = 0
                Hub.start(handler)
            end
        end)

        btn.Activated:Connect(function()
            local canvasDelta = scrollFrame and math.abs(scrollFrame.CanvasPosition.Y - startCanvasY) or 0
            local clean = pressed and (maxMove <= 10) and (canvasDelta <= 4)
            pressed, tracked, startPos, maxMove = false, nil, nil, 0
            Hub.stop(handler)
            if clean then
                callback()
            end
        end)
    end

    -- Press feedback: the control shrinks slightly while a finger / mouse is down
    local function pressFx(btn, depth)
        local sc = new("UIScale", {}, btn)
        local function down()
            tween(sc, 0.08, { Scale = depth or 0.95 })
        end
        local function up()
            tween(sc, 0.16, { Scale = 1 })
        end
        btn.InputBegan:Connect(function(input)
            if isPress(input) then
                down()
            end
        end)
        btn.InputEnded:Connect(function(input)
            if isPress(input) then
                up()
            end
        end)
        btn.MouseLeave:Connect(up)
    end

    -- ------------------------------------------------------------------------
    -- Main card: matte black canvas, crisp border, aura glow line under the header
    -- ------------------------------------------------------------------------
    local RootScale = new("UIScale", {}, MainGui)

    local MainCard = new("Frame", {
        Name = "MainCard",
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(0.5, 0.5),
        Size = UDim2.fromOffset(BASE_W, BASE_H),
        BackgroundColor3 = Palette.Base,
        BackgroundTransparency = 0,
        BorderSizePixel = 0,
        ClipsDescendants = true,
        Active = true,
        Visible = false,
        ZIndex = 2,
    }, MainGui)
    corner(MainCard, 20)
    stroke(MainCard, Palette.Border, 0, 1)
    State.MainCard = MainCard

    do -- soft aura glow bleeding from the top edge
        local glow = new("Frame", {
            AnchorPoint = Vector2.new(0.5, 0),
            Position = UDim2.new(0.5, 0, 0, -60),
            Size = UDim2.new(0.8, 0, 0, 90),
            BackgroundColor3 = Palette.Accent,
            BackgroundTransparency = 0.93,
            BorderSizePixel = 0,
            ZIndex = 2,
        }, MainCard)
        corner(glow, -1)
    end

    local function clampPanelToViewport()
        local cam = Workspace.CurrentCamera
        if not cam then
            return
        end
        local scale = math.max(RootScale.Scale, 0.5)
        local vp = cam.ViewportSize / scale
        local maxX = math.max((vp.X * 0.5) - (BASE_W * 0.5) + 50, 20)
        local maxY = math.max((vp.Y * 0.5) - (BASE_H * 0.5) + 50, 20)
        local pos = MainCard.Position
        MainCard.Position = UDim2.new(
            0.5, math.clamp(pos.X.Offset, -maxX, maxX),
            0.5, math.clamp(pos.Y.Offset, -maxY, maxY)
        )
    end
    UI.clampPanelToViewport = clampPanelToViewport

    local function updateResponsiveLayout()
        local cam = Workspace.CurrentCamera
        if not cam then
            return
        end
        local vp = cam.ViewportSize
        local scale = math.clamp(math.min((vp.X * 0.94) / BASE_W, (vp.Y * 0.90) / BASE_H), 0.55, 1.1)
        RootScale.Scale = scale
        if UI.LoaderScale then
            UI.LoaderScale.Scale = scale
        end
        clampPanelToViewport()
        pcall(UI.syncVimPointer)
    end
    UI.updateResponsiveLayout = updateResponsiveLayout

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
            State.Camera = cam
            if cam then
                viewportConn = addConnection(cam:GetPropertyChangedSignal("ViewportSize"):Connect(updateResponsiveLayout))
            end
            updateResponsiveLayout()
        end
        bindCameraViewport()
        addConnection(Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindCameraViewport))
    end


    -- ------------------------------------------------------------------------
    -- Startup loader: spinning Aura Red arc + progress bar. Every step waits for a REAL condition
    -- (profile loaded, render loop ticking, FPS sweep finished, interface synced).
    -- ------------------------------------------------------------------------
    function UI.runStartupLoader(onComplete)
        local loaderGui = new("ScreenGui", {
            Name = "Loader_" .. STEALTH_UID,
            IgnoreGuiInset = true,
            ResetOnSpawn = false,
            ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
            DisplayOrder = 1100,
        }, nil)
        protectGui(loaderGui)
        mountGuiSafely(loaderGui)
        UI.LoaderGui = loaderGui
        UI.LoaderScale = new("UIScale", { Scale = RootScale.Scale }, loaderGui)

        local card = new("Frame", {
            AnchorPoint = Vector2.new(0.5, 0.5),
            Position = UDim2.fromScale(0.5, 0.5),
            Size = UDim2.fromOffset(300, 172),
            BackgroundColor3 = Palette.Base,
            BorderSizePixel = 0,
            ZIndex = 2,
        }, loaderGui)
        corner(card, 20)
        stroke(card, Palette.Border, 0, 1)

        local ring = new("Frame", {
            AnchorPoint = Vector2.new(0.5, 0),
            Position = UDim2.new(0.5, 0, 0, 18),
            Size = UDim2.fromOffset(46, 46),
            BackgroundTransparency = 1,
            ZIndex = 3,
        }, card)
        corner(ring, -1)
        local ringTrack = stroke(ring, Palette.Border, 0, 4)
        local arc = new("Frame", {
            Size = UDim2.fromScale(1, 1),
            BackgroundTransparency = 1,
            ZIndex = 4,
        }, ring)
        corner(arc, -1)
        local arcStroke = stroke(arc, Palette.Accent, 0, 4)
        local arcGradient = new("UIGradient", {
            Transparency = NumberSequence.new({
                NumberSequenceKeypoint.new(0, 0),
                NumberSequenceKeypoint.new(0.45, 0.1),
                NumberSequenceKeypoint.new(0.5, 1),
                NumberSequenceKeypoint.new(1, 1),
            }),
        }, arcStroke)

        label(card, {
            Text = PANEL_TITLE,
            Font = Enum.Font.GothamBold,
            TextSize = 14,
            TextXAlignment = Enum.TextXAlignment.Center,
            Position = UDim2.fromOffset(12, 72),
            Size = UDim2.new(1, -24, 0, 20),
            ZIndex = 3,
        })
        local stepLabel = label(card, {
            Text = "Starting...",
            Font = Enum.Font.Gotham,
            TextSize = 11,
            TextColor3 = Palette.Muted,
            TextXAlignment = Enum.TextXAlignment.Center,
            Position = UDim2.fromOffset(12, 96),
            Size = UDim2.new(1, -24, 0, 16),
            ZIndex = 3,
        })
        local track = new("Frame", {
            AnchorPoint = Vector2.new(0.5, 0),
            Position = UDim2.new(0.5, 0, 0, 126),
            Size = UDim2.new(1, -44, 0, 8),
            BackgroundColor3 = Palette.Soft,
            BorderSizePixel = 0,
            ZIndex = 3,
        }, card)
        corner(track, -1)
        local fill = new("Frame", {
            Size = UDim2.fromScale(0.02, 1),
            BackgroundColor3 = Palette.Accent,
            BorderSizePixel = 0,
            ZIndex = 4,
        }, track)
        corner(fill, -1)
        new("UIGradient", { Color = ColorSequence.new(Palette.AccentDeep, Palette.Mint) }, fill)
        local pct = label(card, {
            Text = "0%",
            Font = Enum.Font.Code,
            TextSize = 10.5,
            TextColor3 = Palette.Mint,
            TextXAlignment = Enum.TextXAlignment.Center,
            Position = UDim2.fromOffset(12, 142),
            Size = UDim2.new(1, -24, 0, 16),
            ZIndex = 3,
        })

        local angle = 0
        local spin
        spin = addConnection(RunService.Heartbeat:Connect(function(dt)
            if not loaderGui.Parent then
                pcall(function() spin:Disconnect() end)
                return
            end
            angle = (angle + dt * 420) % 360
            arcGradient.Rotation = angle
        end))

        local steps = {
            { text = "Loading profile (" .. tostring(State.ConfigStatusText or "default") .. ")", ready = function() return true end, timeout = 0.2 },
            { text = "Starting Aim & ESP engine", ready = function() return (State.FrameIndex or 0) >= 3 end, timeout = 2.5 },
            { text = "Applying FPS boost", ready = function() return not FpsBoost.Busy end, timeout = 4 },
            { text = "Building interface", ready = function() return Telemetry.Total >= 1 or Config.Performance.TelemetryRecord == false end, timeout = 1.2 },
        }

        task.spawn(function()
            for i, step in ipairs(steps) do
                if State.Unloaded or not loaderGui.Parent then
                    return
                end
                stepLabel.Text = step.text
                local t0 = os.clock()
                while not State.Unloaded and loaderGui.Parent do
                    local okReady, isReady = pcall(step.ready)
                    if (okReady and isReady) or os.clock() - t0 >= step.timeout then
                        break
                    end
                    RunService.Heartbeat:Wait()
                end
                if i == #steps then
                    pcall(UI.syncAll)
                end
                local ratio = i / #steps
                tween(fill, 0.25, { Size = UDim2.fromScale(ratio, 1) })
                pct.Text = string.format("%d%%", math.floor(ratio * 100 + 0.5))
                task.wait(0.12)
            end
            if State.Unloaded or not loaderGui.Parent then
                return
            end
            tween(card, 0.22, { BackgroundTransparency = 1 })
            tween(ringTrack, 0.22, { Transparency = 1 })
            tween(arcStroke, 0.22, { Transparency = 1 })
            task.wait(0.24)
            pcall(function() spin:Disconnect() end)
            pcall(function() loaderGui:Destroy() end)
            UI.LoaderGui = nil
            UI.LoaderScale = nil
            if not State.Unloaded and onComplete then
                onComplete()
            end
        end)
    end

    -- ------------------------------------------------------------------------
    -- Header: aura indicator, title, live status badge, minimise / close
    -- ------------------------------------------------------------------------
    local header
    do
        header = new("Frame", {
            Name = "HeaderBar",
            Position = UDim2.fromOffset(8, 8),
            Size = UDim2.new(1, -16, 0, HEADER_H - 8),
            BackgroundColor3 = Palette.Card,
            BorderSizePixel = 0,
            ZIndex = 3,
        }, MainCard)
        corner(header, 14)
        stroke(header, Palette.Border, 0, 1)

        local dot = new("Frame", {
            AnchorPoint = Vector2.new(0, 0.5),
            Position = UDim2.new(0, 14, 0.5, 0),
            Size = UDim2.fromOffset(8, 8),
            BackgroundColor3 = Palette.Accent,
            BorderSizePixel = 0,
            ZIndex = 4,
        }, header)
        corner(dot, -1)
        stroke(dot, Palette.Accent, 0.55, 3)

        label(header, {
            Text = PANEL_TITLE,
            Font = Enum.Font.GothamBold,
            TextSize = 13,
            Position = UDim2.fromOffset(30, 0),
            Size = UDim2.new(1, -214, 1, 0),
            ZIndex = 4,
        })

        local badge = new("Frame", {
            AnchorPoint = Vector2.new(1, 0.5),
            Position = UDim2.new(1, -86, 0.5, 0),
            Size = UDim2.fromOffset(100, 24),
            BackgroundColor3 = Palette.AuraTint,
            BorderSizePixel = 0,
            ZIndex = 4,
        }, header)
        corner(badge, -1)
        UI.BadgeStroke = stroke(badge, Palette.Accent, 0.45, 1)
        UI.BadgeDot = new("Frame", {
            AnchorPoint = Vector2.new(0, 0.5),
            Position = UDim2.new(0, 9, 0.5, 0),
            Size = UDim2.fromOffset(6, 6),
            BackgroundColor3 = Palette.Muted,
            BorderSizePixel = 0,
            ZIndex = 5,
        }, badge)
        corner(UI.BadgeDot, -1)
        UI.BadgeText = label(badge, {
            Text = "IDLE",
            Font = Enum.Font.GothamBold,
            TextSize = 10,
            TextColor3 = Palette.Muted,
            Position = UDim2.fromOffset(21, 0),
            Size = UDim2.new(1, -25, 1, 0),
            ZIndex = 5,
        })

        local function headerButton(text, bg, textColor, xOffset, strokeColor)
            local b = button(header, {
                Text = text,
                TextSize = 15,
                TextColor3 = textColor,
                AnchorPoint = Vector2.new(1, 0.5),
                Position = UDim2.new(1, xOffset, 0.5, 0),
                Size = UDim2.fromOffset(34, 34),
                BackgroundColor3 = bg,
                ZIndex = 5,
            })
            corner(b, 11)
            if strokeColor then
                stroke(b, strokeColor, 0.5, 1)
            end
            pressFx(b)
            return b
        end
        UI.MinimizeBtn = headerButton("-", Palette.Soft, Palette.Text, -46)
        UI.UnloadHeaderBtn = headerButton("x", Palette.AuraTint, Palette.Mint, -6, Palette.Accent)

        local activeInput, dragStart, startPos = nil, nil, nil
        local dragHandler = {}

        local function clearHeaderDrag()
            activeInput, dragStart, startPos = nil, nil, nil
            Hub.stop(dragHandler)
            InputGuard.endDrag(header)
        end

        dragHandler.changed = function(input)
            if not activeInput or not dragStart or not startPos then
                Hub.stop(dragHandler)
                return
            end
            if not MainCard.Visible then
                clearHeaderDrag()
                return
            end
            if not InputGuard.isOwner(header, input) then
                if not InputGuard.isActiveState(activeInput.UserInputState) then
                    clearHeaderDrag()
                end
                return
            end
            local scale = math.max(RootScale.Scale, 0.5)
            local delta = (input.Position - dragStart) / scale
            MainCard.Position = UDim2.new(
                startPos.X.Scale, startPos.X.Offset + delta.X,
                startPos.Y.Scale, startPos.Y.Offset + delta.Y
            )
            clampPanelToViewport()
        end

        dragHandler.ended = function(input)
            if activeInput and (input == activeInput or not InputGuard.isActiveState(activeInput.UserInputState)) then
                clearHeaderDrag()
            end
        end

        header.InputBegan:Connect(function(input)
            if activeInput or not MainCard.Visible or not isPress(input) then
                return
            end
            if not InputGuard.isPointInGui(header, input.Position, 4) then
                return
            end
            if InputGuard.isPointInGui(UI.MinimizeBtn, input.Position, 2)
                or InputGuard.isPointInGui(UI.UnloadHeaderBtn, input.Position, 2) then
                return
            end
            if InputGuard.beginDrag(header, input) then
                activeInput = input
                dragStart = input.Position
                startPos = MainCard.Position
                Hub.start(dragHandler)
            end
        end)

        addConnection(MainCard:GetPropertyChangedSignal("Visible"):Connect(function()
            if not MainCard.Visible and activeInput then
                clearHeaderDrag()
            end
        end))
    end


    -- Live status badge: reads real module state (Aim / Trigger / ESP) and the telemetry FPS
    function UI.updateStatusBadge()
        if not UI.BadgeText or not UI.BadgeText.Parent then
            return
        end
        local active = Config.Aimbot.Enabled or Config.TriggerBot.Enabled or Config.ESP.Enabled
        local fps = Telemetry.recentAvg("fps", 2)
        local text = active and "ACTIVE" or "IDLE"
        if fps then
            text = text .. " " .. string.format("%d", math.floor(fps + 0.5))
        end
        UI.BadgeText.Text = text
        UI.BadgeText.TextColor3 = active and Palette.Mint or Palette.Muted
        UI.BadgeDot.BackgroundColor3 = active and Palette.Accent or Palette.Muted
        UI.BadgeStroke.Transparency = active and 0.2 or 0.7
    end

    -- ------------------------------------------------------------------------
    -- Navigation rail + scrolling pages
    -- ------------------------------------------------------------------------
    local TabPages, TabButtons = {}, {}
    local PageState = {}

    local function pageInfo(page)
        local info = PageState[page]
        if not info then
            info = { order = 0, syncs = {}, sections = {}, current = nil, dirty = false }
            PageState[page] = info
        end
        return info
    end

    local function nextOrder(page)
        local info = pageInfo(page)
        info.order = info.order + 1
        return info.order
    end

    local function register(page, fn)
        local syncs = pageInfo(page).syncs
        syncs[#syncs + 1] = fn
    end

    local function runPageSyncs(page)
        local info = pageInfo(page)
        info.dirty = false
        for i = 1, #info.syncs do
            pcall(info.syncs[i])
        end
    end

    -- Only the visible page is refreshed; hidden pages refresh when they are opened
    function UI.syncAll()
        local showing = MainCard.Visible
        for page, info in pairs(PageState) do
            if showing and page.Visible then
                runPageSyncs(page)
            else
                info.dirty = true
            end
        end
    end


    local TAB_DEFS = {
        { Key = "Aimbot", Label = "Aim" },
        { Key = "Trigger", Label = "Trigger" },
        { Key = "ESP", Label = "ESP" },
        { Key = "Utilities", Label = "Move" },
        { Key = "Colors", Label = "Colors" },
        { Key = "Performance", Label = "FPS" },
        { Key = "Telemetry", Label = "Telemetry" },
        { Key = "Settings", Label = "Config" },
    }

    do
        local rail = new("Frame", {
            Name = "NavRail",
            Position = UDim2.fromOffset(8, HEADER_H + 2),
            Size = UDim2.new(0, RAIL_W, 1, -(HEADER_H + 10)),
            BackgroundColor3 = Palette.Card,
            BorderSizePixel = 0,
            ZIndex = 3,
        }, MainCard)
        corner(rail, 16)
        stroke(rail, Palette.Border, 0, 1)
        new("UIPadding", {
            PaddingLeft = UDim.new(0, 5), PaddingRight = UDim.new(0, 5),
            PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6),
        }, rail)
        new("UIListLayout", {
            SortOrder = Enum.SortOrder.LayoutOrder,
            HorizontalAlignment = Enum.HorizontalAlignment.Center,
            Padding = UDim.new(0, 4),
        }, rail)

        local contentLeft = 8 + RAIL_W + 8
        local content = new("Frame", {
            Name = "ContentHolder",
            Position = UDim2.fromOffset(contentLeft, HEADER_H + 2),
            Size = UDim2.new(1, -(contentLeft + 8), 1, -(HEADER_H + 10)),
            BackgroundTransparency = 1,
            ZIndex = 3,
        }, MainCard)

        local function styleTab(btn, active, instant)
            local props = {
                BackgroundTransparency = active and 0 or 1,
                TextColor3 = active and Palette.Mint or Palette.Muted,
            }
            local bar = btn:FindFirstChild("Indicator")
            if instant then
                btn.BackgroundTransparency = props.BackgroundTransparency
                btn.TextColor3 = props.TextColor3
                if bar then
                    bar.BackgroundTransparency = active and 0 or 1
                end
            else
                tween(btn, 0.18, props)
                if bar then
                    tween(bar, 0.18, { BackgroundTransparency = active and 0 or 1 })
                end
            end
        end

        local function switchTab(key)
            Config.UI.ActiveTab = key
            for name, page in pairs(TabPages) do
                page.Visible = (name == key)
            end
            for name, btn in pairs(TabButtons) do
                styleTab(btn, name == key)
            end
            local page = TabPages[key]
            if page and pageInfo(page).dirty then
                runPageSyncs(page)
            end
            if key == "Telemetry" then
                pcall(UI.onTelemetryVisible)
            end
            ConfigStore.scheduleSave()
        end
        UI.switchTab = switchTab

        for idx, def in ipairs(TAB_DEFS) do
            local active = (def.Key == Config.UI.ActiveTab)
            local page = new("ScrollingFrame", {
                Name = def.Key .. "Page",
                Size = UDim2.fromScale(1, 1),
                BackgroundTransparency = 1,
                BorderSizePixel = 0,
                ScrollBarThickness = 3,
                ScrollBarImageColor3 = Palette.Accent,
                ScrollBarImageTransparency = 0.25,
                ElasticBehavior = Enum.ElasticBehavior.WhenScrollable,
                ScrollingDirection = Enum.ScrollingDirection.Y,
                CanvasSize = UDim2.fromOffset(0, 0),
                AutomaticCanvasSize = Enum.AutomaticSize.Y,
                Visible = active,
                ZIndex = 3,
            }, content)
            new("UIListLayout", {
                SortOrder = Enum.SortOrder.LayoutOrder,
                HorizontalAlignment = Enum.HorizontalAlignment.Center,
                Padding = UDim.new(0, 6),
            }, page)
            new("UIPadding", {
                PaddingTop = UDim.new(0, 2), PaddingBottom = UDim.new(0, 10),
                PaddingLeft = UDim.new(0, 1), PaddingRight = UDim.new(0, 7),
            }, page)
            TabPages[def.Key] = page

            local btn = button(rail, {
                Name = def.Key .. "Tab",
                LayoutOrder = idx,
                Text = def.Label,
                Font = Enum.Font.GothamBold,
                TextSize = def.Label == "Telemetry" and 9 or 10.5,
                Size = UDim2.new(1, 0, 0, 40),
                BackgroundColor3 = Palette.AuraTint,
                BackgroundTransparency = 1,
                TextColor3 = Palette.Muted,
                ZIndex = 4,
            })
            corner(btn, 12)
            new("Frame", {
                Name = "Indicator",
                AnchorPoint = Vector2.new(0, 0.5),
                Position = UDim2.new(0, 0, 0.5, 0),
                Size = UDim2.fromOffset(3, 18),
                BackgroundColor3 = Palette.Accent,
                BackgroundTransparency = 1,
                BorderSizePixel = 0,
                ZIndex = 5,
            }, btn)
            corner(btn.Indicator, -1)
            styleTab(btn, active, true)
            pressFx(btn, 0.96)
            btn.Activated:Connect(function()
                switchTab(def.Key)
            end)
            TabButtons[def.Key] = btn
        end
    end

    -- ========================================================================
    -- [SECTION 10] MATERIAL 3 COMPONENT BUILDERS (same API as before: tab code is unchanged)
    -- ========================================================================
    local function SyncDependentSettings(needsFullReload, reason, skipSave)
        if not Config.Aimbot.Enabled then
            State.CurrentAimTarget = nil
            State.CurrentAimPart = nil
            State.CurrentAimPredictedPos = nil
            State.CurrentAimFrame = 0
        end
        if not Config.TriggerBot.Enabled then
            State.TriggerTarget = nil
            State.TriggerAcquireTime = 0
            releaseTriggerFire()
            TriggerDot.Visible = false
        end
        if not Config.ESP.Enabled then
            for _, entry in pairs(Registry) do
                if entry.Visuals then entry.Visuals:HideAll() end
                if entry.Highlight then entry.Highlight.Enabled = false end
            end
        else
            if not Config.ESP.HighlightESP then
                for _, entry in pairs(Registry) do
                    if entry.Highlight then entry.Highlight.Enabled = false end
                end
            end
            if Config.ESP.IgnoreBots then
                for _, entry in pairs(Registry) do
                    if entry.IsBot then
                        destroyHighlight(entry)
                        if entry.Visuals then entry.Visuals:HideAll() end
                    end
                end
            end
        end
        State.LastTeamScan = -1
        if needsFullReload then
            pcall(UtilitiesEngine.syncAll)
        else
            -- plain UI taps must NOT re-apply every Move feature (that reset the speed clamp state
            -- and desynced Speed / Jump / Infinite Jump); each Move control already applies itself
            pcall(UtilitiesEngine.syncLight)
        end
        pcall(UI.syncPills)
        pcall(UI.syncVimPointer)
        pcall(UI.refreshTriggerControls)
        if not skipSave then
            ConfigStore.scheduleSave()
        end
        if needsFullReload then
            ScheduleReload(reason or "ConfigMutation", false)
        end
    end

    local function hideIgnoredBots()
        for _, entry in pairs(Registry) do
            if entry.IsBot then
                destroyHighlight(entry)
                if entry.Visuals then entry.Visuals:HideAll() end
            end
        end
    end

    -- One setter for the three "Ignore Bots" switches (honours "Sync Ignore Bots")
    local function setIgnoreBots(section, value)
        Config[section].IgnoreBots = value
        if Config.ESP.SyncIgnoreBots then
            Config.Aimbot.IgnoreBots = value
            Config.TriggerBot.IgnoreBots = value
            Config.ESP.IgnoreBots = value
            UI.syncAll()
        end
        if Config.ESP.IgnoreBots then
            hideIgnoredBots()
        end
        syncWorkspaceBots(nil, not value)
    end

    -- Collapses many rapid slider ticks into one call per frame
    local function coalesce(fn)
        local queued = false
        return function()
            if queued then
                return
            end
            queued = true
            task.defer(function()
                queued = false
                if not State.Unloaded then
                    fn()
                end
            end)
        end
    end


    local function createRow(page, height, clickable)
        local info = pageInfo(page)
        local props = {
            LayoutOrder = nextOrder(page),
            Size = UDim2.new(1, 0, 0, height),
            BackgroundColor3 = Palette.Card,
            BackgroundTransparency = 0,
            BorderSizePixel = 0,
            ZIndex = 4,
        }
        local row
        if clickable then
            props.AutoButtonColor = false
            props.Text = ""
            row = new("TextButton", props, nil)
        else
            row = new("Frame", props, nil)
        end
        corner(row, 12)
        stroke(row, Palette.Border, 0, 1)
        new("UIPadding", { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12) }, row)
        if clickable then
            row.MouseEnter:Connect(function()
                tween(row, 0.12, { BackgroundColor3 = Palette.Card2 })
            end)
            row.MouseLeave:Connect(function()
                tween(row, 0.16, { BackgroundColor3 = Palette.Card })
            end)
            row.InputBegan:Connect(function(input)
                if isPress(input) then
                    tween(row, 0.08, { BackgroundColor3 = Palette.Hover })
                end
            end)
            row.InputEnded:Connect(function(input)
                if isPress(input) then
                    tween(row, 0.16, { BackgroundColor3 = Palette.Card })
                end
            end)
        end
        local sec = info.current
        if sec then
            sec.rows[#sec.rows + 1] = row
            row.Visible = not sec.collapsed
        end
        row.Parent = page
        return row
    end

    -- Collapsible section header (state is saved per profile)
    local function addSection(page, title, startCollapsed)
        local info = pageInfo(page)
        local key = page.Name .. "/" .. title
        local saved = Config.UI.Collapsed[key]
        local sec = { rows = {}, collapsed = (saved == nil) and (startCollapsed == true) or (saved == true) }
        info.current = sec
        info.sections[#info.sections + 1] = sec

        local head = button(page, {
            LayoutOrder = nextOrder(page),
            Size = UDim2.new(1, 0, 0, 32),
            BackgroundTransparency = 1,
            ZIndex = 4,
        })
        new("Frame", {
            AnchorPoint = Vector2.new(0, 0.5),
            Position = UDim2.new(0, 2, 0.5, 0),
            Size = UDim2.fromOffset(3, 14),
            BackgroundColor3 = Palette.Accent,
            BorderSizePixel = 0,
            ZIndex = 5,
        }, head)
        corner(head:FindFirstChildOfClass("Frame"), -1)
        label(head, {
            Text = string.upper(title),
            Font = Enum.Font.GothamBold,
            TextSize = 11,
            TextColor3 = Palette.Text,
            Position = UDim2.fromOffset(14, 0),
            Size = UDim2.new(1, -78, 1, 0),
        })
        local countChip = new("Frame", {
            AnchorPoint = Vector2.new(1, 0.5),
            Position = UDim2.new(1, -26, 0.5, 0),
            Size = UDim2.fromOffset(28, 18),
            BackgroundColor3 = Palette.Soft,
            BorderSizePixel = 0,
            ZIndex = 5,
        }, head)
        corner(countChip, -1)
        sec.countLabel = label(countChip, {
            Text = "",
            Font = Enum.Font.Code,
            TextSize = 10,
            TextColor3 = Palette.Muted,
            TextXAlignment = Enum.TextXAlignment.Center,
            Size = UDim2.fromScale(1, 1),
        })
        local chev = label(head, {
            Text = ">",
            Font = Enum.Font.GothamBold,
            TextSize = 12,
            TextColor3 = Palette.Mint,
            TextXAlignment = Enum.TextXAlignment.Center,
            AnchorPoint = Vector2.new(1, 0.5),
            Position = UDim2.new(1, -4, 0.5, 0),
            Size = UDim2.fromOffset(16, 16),
        })

        local function apply()
            chev.Rotation = sec.collapsed and 0 or 90
            for i = 1, #sec.rows do
                sec.rows[i].Visible = not sec.collapsed
            end
        end
        sec.apply = apply
        apply()

        bindSafeTap(head, page, function()
            sec.collapsed = not sec.collapsed
            Config.UI.Collapsed[key] = sec.collapsed
            apply()
            ConfigStore.scheduleSave()
        end)
    end

    local function finalizeSections()
        for _, info in pairs(PageState) do
            for _, sec in ipairs(info.sections) do
                sec.countLabel.Text = tostring(#sec.rows)
                sec.apply()
            end
        end
    end

    local function addNote(page, text)
        local lines = math.max(1, math.ceil(#text / 50))
        local row = createRow(page, 16 + lines * 13, false)
        row.BackgroundTransparency = 1
        row:FindFirstChildOfClass("UIStroke").Transparency = 1
        label(row, {
            Text = text,
            Font = Enum.Font.Gotham,
            TextSize = 10.5,
            TextColor3 = Palette.Muted,
            TextWrapped = true,
            TextTruncate = Enum.TextTruncate.None,
            TextYAlignment = Enum.TextYAlignment.Center,
            Size = UDim2.fromScale(1, 1),
        })
    end

    -- Filled / tonal / outlined buttons. The colour passed by the tab code picks the style:
    --   Palette.Accent -> filled Aura Red | Palette.Soft -> outlined matte | anything else -> tonal dark red
    local function styleActionButton(b, color)
        if color == Palette.Accent then
            b.BackgroundColor3 = Palette.Accent
            b.BackgroundTransparency = 0
            b.TextColor3 = Palette.Text
        elseif color == Palette.Soft then
            b.BackgroundColor3 = Palette.Soft
            b.BackgroundTransparency = 0
            b.TextColor3 = Palette.Text
            stroke(b, Palette.Hover, 0, 1)
        else
            b.BackgroundColor3 = Palette.AuraTint
            b.BackgroundTransparency = 0
            b.TextColor3 = Palette.Mint
            stroke(b, Palette.Accent, 0.55, 1)
        end
    end

    local function actionButton(parent, text, color, props)
        local b = button(parent, merge({
            Text = text, TextSize = 11.5, TextTruncate = Enum.TextTruncate.AtEnd, ZIndex = 6,
        }, props or {}))
        corner(b, 10)
        styleActionButton(b, color)
        pressFx(b)
        return b
    end

    local function addAction(page, title, subtitle, onRun)
        local row = createRow(page, subtitle and 52 or 44, true)
        label(row, { Text = title, Position = UDim2.fromOffset(0, subtitle and 8 or 14), Size = UDim2.new(1, -78, 0, 16) })
        if subtitle then
            label(row, {
                Text = subtitle,
                Font = Enum.Font.Gotham,
                TextSize = 10.5,
                TextColor3 = Palette.Muted,
                Position = UDim2.fromOffset(0, 27),
                Size = UDim2.new(1, -78, 0, 14),
            })
        end
        local chip = new("TextLabel", {
            AnchorPoint = Vector2.new(1, 0.5),
            Position = UDim2.new(1, 0, 0.5, 0),
            Size = UDim2.fromOffset(62, 30),
            BackgroundColor3 = Palette.Accent,
            BorderSizePixel = 0,
            Font = Enum.Font.GothamBold,
            Text = "Run",
            TextSize = 11.5,
            TextColor3 = Palette.Text,
            ZIndex = 5,
        }, row)
        corner(chip, -1)
        bindSafeTap(row, page, function()
            pcall(onRun)
            chip.Text = "Done"
            task.delay(1.2, function()
                if chip.Parent then
                    chip.Text = "Run"
                end
            end)
        end)
    end

    local function addToggle(page, title, subtitle, getter, setter)
        local row = createRow(page, subtitle and 52 or 44, true)
        if subtitle then
            label(row, { Text = title, Position = UDim2.fromOffset(0, 8), Size = UDim2.new(1, -58, 0, 16) })
            label(row, {
                Text = subtitle,
                Font = Enum.Font.Gotham,
                TextSize = 10.5,
                TextColor3 = Palette.Muted,
                Position = UDim2.fromOffset(0, 27),
                Size = UDim2.new(1, -58, 0, 14),
            })
        else
            label(row, { Text = title, Position = UDim2.new(0, 0, 0.5, -8), Size = UDim2.new(1, -58, 0, 16) })
        end

        -- pill track + sliding thumb (the thumb grows when on) + soft aura glow
        local track = new("Frame", {
            AnchorPoint = Vector2.new(1, 0.5),
            Position = UDim2.new(1, 0, 0.5, 0),
            Size = UDim2.fromOffset(46, 26),
            BorderSizePixel = 0,
            ZIndex = 5,
        }, row)
        corner(track, -1)
        local glow = stroke(track, Palette.Accent, 1, 3)
        local knob = new("Frame", {
            AnchorPoint = Vector2.new(0, 0.5),
            BorderSizePixel = 0,
            ZIndex = 6,
        }, track)
        corner(knob, -1)

        local function sync(instant)
            local on = getter() == true
            local trackColor = on and Palette.Accent or Palette.Off
            local knobColor = on and Palette.Text or Palette.Muted
            local knobSize = on and UDim2.fromOffset(20, 20) or UDim2.fromOffset(16, 16)
            local knobPos = on and UDim2.new(1, -23, 0.5, 0) or UDim2.new(0, 5, 0.5, 0)
            local glowTransparency = on and 0.62 or 1
            if instant then
                track.BackgroundColor3 = trackColor
                knob.BackgroundColor3 = knobColor
                knob.Size = knobSize
                knob.Position = knobPos
                glow.Transparency = glowTransparency
            else
                tween(track, 0.18, { BackgroundColor3 = trackColor })
                tween(knob, 0.18, { BackgroundColor3 = knobColor, Size = knobSize, Position = knobPos })
                tween(glow, 0.18, { Transparency = glowTransparency })
            end
        end

        sync(true)
        register(page, function()
            sync(true)
        end)

        bindSafeTap(row, page, function()
            setter(not getter())
            sync(false)
            SyncDependentSettings(false)
        end)
    end

    local function addSlider(page, title, minVal, maxVal, step, formatFn, getter, setter)
        local row = createRow(page, 64, false)

        label(row, { Text = title, Position = UDim2.fromOffset(0, 7), Size = UDim2.new(1, -128, 0, 20) })

        local plus = button(row, {
            Text = "+", TextSize = 16, AnchorPoint = Vector2.new(1, 0),
            Position = UDim2.new(1, 0, 0, 4), Size = UDim2.fromOffset(28, 28),
            BackgroundColor3 = Palette.Soft, ZIndex = 6,
        })
        corner(plus, 10)
        pressFx(plus)
        local chip = new("Frame", {
            AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -32, 0, 4),
            Size = UDim2.fromOffset(60, 28), BackgroundColor3 = Palette.AuraTint,
            BorderSizePixel = 0, ZIndex = 5,
        }, row)
        corner(chip, 10)
        stroke(chip, Palette.Accent, 0.65, 1)
        local valueLabel = label(chip, {
            Font = Enum.Font.Code, TextSize = 11, TextColor3 = Palette.Mint,
            TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1),
        })
        local minus = button(row, {
            Text = "-", TextSize = 16, AnchorPoint = Vector2.new(1, 0),
            Position = UDim2.new(1, -96, 0, 4), Size = UDim2.fromOffset(28, 28),
            BackgroundColor3 = Palette.Soft, ZIndex = 6,
        })
        corner(minus, 10)
        pressFx(minus)

        local hitbox = button(row, {
            BackgroundTransparency = 1, AnchorPoint = Vector2.new(0.5, 1),
            Position = UDim2.new(0.5, 0, 1, -2), Size = UDim2.new(1, 0, 0, 28), ZIndex = 6,
        })
        local trackBar = new("Frame", {
            AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
            Size = UDim2.new(1, -10, 0, 6), BackgroundColor3 = Palette.Off,
            BorderSizePixel = 0, ZIndex = 5,
        }, hitbox)
        corner(trackBar, -1)
        local fill = new("Frame", {
            Size = UDim2.fromScale(0.5, 1), BackgroundColor3 = Palette.Accent,
            BorderSizePixel = 0, ZIndex = 6,
        }, trackBar)
        corner(fill, -1)
        new("UIGradient", { Color = ColorSequence.new(Palette.AccentDeep, Palette.Accent) }, fill)
        local thumb = new("Frame", {
            AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
            Size = UDim2.fromOffset(18, 18), BackgroundColor3 = Palette.Text,
            BorderSizePixel = 0, ZIndex = 7,
        }, trackBar)
        corner(thumb, -1)
        stroke(thumb, Palette.Accent, 0.4, 3)

        local function sync()
            local val = math.clamp(getter(), minVal, maxVal)
            local ratio = (val - minVal) / math.max(maxVal - minVal, 0.0001)
            fill.Size = UDim2.fromScale(ratio, 1)
            thumb.Position = UDim2.fromScale(ratio, 0.5)
            valueLabel.Text = formatFn(val)
        end
        sync()
        register(page, sync)

        local function applyValue(raw)
            local stepped = math.round((raw - minVal) / step) * step + minVal
            local clamped = math.clamp(math.round(stepped * 1000) / 1000, minVal, maxVal)
            if clamped ~= getter() then
                setter(clamped)
                ConfigStore.scheduleSave()
            end
            sync()
        end

        bindSafeTap(minus, page, function()
            applyValue(getter() - step)
        end)
        bindSafeTap(plus, page, function()
            applyValue(getter() + step)
        end)

        -- Drag: horizontal move = slide, vertical move = let the page scroll
        local scrollable = page:IsA("ScrollingFrame")
        local pending, dragStartPos = nil, nil
        local startCanvasY, dragging = 0, false
        local handler = {}

        local function clearDrag()
            pending, dragStartPos, dragging = nil, nil, false
            Hub.stop(handler)
            if scrollable then
                page.ScrollingEnabled = true
            end
        end

        local function updateFromInput(posX)
            local absPos = trackBar.AbsolutePosition.X
            local absSize = math.max(trackBar.AbsoluteSize.X, 1)
            applyValue(minVal + (maxVal - minVal) * math.clamp((posX - absPos) / absSize, 0, 1))
        end

        handler.changed = function(input)
            if not pending or not dragStartPos then
                Hub.stop(handler)
                return
            end
            if not InputGuard.isActiveState(pending.UserInputState) then
                clearDrag()
                return
            end
            if input == pending
                or (pending.UserInputType == Enum.UserInputType.MouseButton1
                    and input.UserInputType == Enum.UserInputType.MouseMovement) then
                if dragging then
                    updateFromInput(input.Position.X)
                    return
                end
                local dx = math.abs(input.Position.X - dragStartPos.X)
                local dy = math.abs(input.Position.Y - dragStartPos.Y)
                local canvasDelta = scrollable and math.abs(page.CanvasPosition.Y - startCanvasY) or 0
                if canvasDelta > 4 or (dy > 7 and dy > dx) then
                    clearDrag()
                elseif dx > 7 and dx >= dy then
                    dragging = true
                    if scrollable then
                        page.ScrollingEnabled = false
                    end
                    updateFromInput(input.Position.X)
                end
            end
        end

        handler.ended = function(input)
            if pending and (input == pending or not InputGuard.isActiveState(pending.UserInputState)) then
                local dx = dragStartPos and math.abs(input.Position.X - dragStartPos.X) or 0
                local dy = dragStartPos and math.abs(input.Position.Y - dragStartPos.Y) or 0
                local canvasDelta = scrollable and math.abs(page.CanvasPosition.Y - startCanvasY) or 0
                if (not dragging) and dx <= 7 and dy <= 7 and canvasDelta <= 4 then
                    updateFromInput(input.Position.X)
                end
                clearDrag()
            end
        end

        hitbox.InputBegan:Connect(function(input)
            if pending or not isPress(input) then
                return
            end
            pending = input
            dragStartPos = input.Position
            startCanvasY = scrollable and page.CanvasPosition.Y or 0
            dragging = false
            Hub.start(handler)
            if input.UserInputType == Enum.UserInputType.MouseButton1 then
                dragging = true
                if scrollable then
                    page.ScrollingEnabled = false
                end
                updateFromInput(input.Position.X)
            end
        end)

        return sync
    end

    -- Segmented selector. Options: "Name" or { Value = "Name", Label = "Short" }.
    -- Short option lists sit inline next to the title, long ones get their own line.
    local function addSelector(page, title, options, getter, setter, reloadOnSelect)
        local items, chars = {}, 0
        for i, opt in ipairs(options) do
            local item = (type(opt) == "table") and opt or { Value = opt, Label = opt }
            items[i] = item
            chars = chars + #item.Label
        end
        local inline = (chars * 6.2 + #items * 20) <= 200

        local row = createRow(page, inline and 48 or 78, false)
        local bar
        if inline then
            label(row, { Text = title, Position = UDim2.new(0, 0, 0.5, -8), Size = UDim2.new(1, -150, 0, 16) })
            local width = math.clamp(math.floor(chars * 6.2 + #items * 22), 110, 236)
            bar = new("Frame", {
                AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0),
                Size = UDim2.fromOffset(width, 32), BackgroundColor3 = Palette.Soft,
                BorderSizePixel = 0, ZIndex = 5,
            }, row)
        else
            label(row, { Text = title, Position = UDim2.fromOffset(0, 8), Size = UDim2.new(1, 0, 0, 16) })
            bar = new("Frame", {
                AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, -8),
                Size = UDim2.new(1, 0, 0, 34), BackgroundColor3 = Palette.Soft,
                BorderSizePixel = 0, ZIndex = 5,
            }, row)
        end
        corner(bar, 12)
        new("UIPadding", {
            PaddingLeft = UDim.new(0, 3), PaddingRight = UDim.new(0, 3),
            PaddingTop = UDim.new(0, 3), PaddingBottom = UDim.new(0, 3),
        }, bar)
        new("UIGridLayout", {
            CellSize = UDim2.new(1 / #items, -3, 1, 0),
            CellPadding = UDim2.fromOffset(3, 0),
            HorizontalAlignment = Enum.HorizontalAlignment.Center,
            VerticalAlignment = Enum.VerticalAlignment.Center,
            SortOrder = Enum.SortOrder.LayoutOrder,
        }, bar)

        local buttons, strokes = {}, {}
        local function sync()
            local active = getter()
            for _, item in ipairs(items) do
                local b = buttons[item.Value]
                local selected = (item.Value == active)
                b.BackgroundColor3 = Palette.AuraTint
                b.BackgroundTransparency = selected and 0 or 1
                b.TextColor3 = selected and Palette.Mint or Palette.Muted
                strokes[item.Value].Transparency = selected and 0.15 or 1
            end
        end

        for i, item in ipairs(items) do
            local b = button(bar, {
                LayoutOrder = i, Text = item.Label, Font = Enum.Font.GothamMedium,
                TextSize = 11, TextTruncate = Enum.TextTruncate.AtEnd, ZIndex = 6,
            })
            corner(b, 10)
            strokes[item.Value] = stroke(b, Palette.Accent, 1, 1)
            bindSafeTap(b, page, function()
                setter(item.Value)
                sync()
                SyncDependentSettings(reloadOnSelect == true, "Selector:" .. title)
            end)
            buttons[item.Value] = b
        end

        sync()
        register(page, sync)
    end

    -- ========================================================================
    -- [SECTION 11] TAB CONTENT (Aim, Trigger, ESP, Move, Colors, FPS Boost, Telemetry, Config)
    -- ========================================================================
    local ForceReloadBtn, ResetBtn, UnloadBtn = nil, nil, nil
    local SettingsPage = TabPages["Settings"]

    local function fmtInt(v)
        return string.format("%d", math.round(v))
    end
    local function fmtSeconds(v)
        return string.format("%.2fs", v)
    end
    local function fmtPx(v)
        return string.format("%d px", math.round(v))
    end
    local function fmtThickness(v)
        return string.format("%.1f px", v)
    end

    -- 1. AIM ------------------------------------------------------------------
    local function buildAimTab()
        local page = TabPages["Aimbot"]
        local A = Config.Aimbot

        addSection(page, "Aim Lock")
        addToggle(page, "Enable Aimbot", "Master switch (same as the AIM button)", function()
            return A.Enabled
        end, function(v)
            A.Enabled = v
            Config.UI.MobileAimLocked = v
        end)
        addSelector(page, "Activation", {
            { Value = "GUI Toggle", Label = "Toggle" },
            { Value = "Hold", Label = "Hold" },
        }, function()
            return A.ActivationMode
        end, function(v)
            A.ActivationMode = v
        end)
        addSelector(page, "Target Part", {
            "Head", "Chest", { Value = "HumanoidRootPart", Label = "Root" }, "Closest",
        }, function()
            return A.TargetPart
        end, function(v)
            A.TargetPart = v
        end)
        addSlider(page, "Smoothness", 1, 20, 1, function(v)
            local n = math.round(v)
            return (n <= 1) and "1 (Instant)" or string.format("%d", n)
        end, function()
            return A.Smoothness
        end, function(v)
            A.Smoothness = math.round(v)
        end)

        addSection(page, "Prediction")
        addToggle(page, "Auto Predict", "Lead scales with ping, speed & distance", function()
            return A.AutoPredict
        end, function(v)
            A.AutoPredict = v
        end)
        addSlider(page, "Manual Lead Time", 0.00, 0.30, 0.01, fmtSeconds, function()
            return A.Prediction
        end, function(v)
            A.Prediction = v
        end)
        addSlider(page, "Projectile Speed", 0, 2000, 50, function(v)
            local n = math.round(v)
            return (n == 0) and "Hitscan" or string.format("%d st/s", n)
        end, function()
            return A.ProjectileSpeed
        end, function(v)
            A.ProjectileSpeed = math.round(v)
        end)
        addToggle(page, "Ping Compensation", "Adds half-RTT when Auto Predict is off", function()
            return A.PingCompensation
        end, function(v)
            A.PingCompensation = v
        end)

        addSection(page, "FOV & Filters")
        addSlider(page, "FOV Radius", 30, 420, 5, fmtPx, function()
            return A.FOVRadius
        end, function(v)
            A.FOVRadius = v
        end)
        addToggle(page, "Show FOV Circle", nil, function()
            return A.ShowFOV
        end, function(v)
            A.ShowFOV = v
        end)
        addToggle(page, "Team Check", "Skips teammates (FFA-safe)", function()
            return A.TeamCheck
        end, function(v)
            A.TeamCheck = v
        end)
        addToggle(page, "Wall Check", "No lock through solid walls", function()
            return A.VisibleCheck
        end, function(v)
            A.VisibleCheck = v
        end)
        addToggle(page, "Sticky Target", "Keeps the lock while the target is valid", function()
            return A.StickyTarget
        end, function(v)
            A.StickyTarget = v
        end)
        addToggle(page, "Ignore Bots", "Real players only", function()
            return A.IgnoreBots
        end, function(v)
            setIgnoreBots("Aimbot", v)
        end)
    end

    -- 2. TRIGGER --------------------------------------------------------------
    local function buildTriggerModeCard(page)
        local card = createRow(page, 90, false)

        local header = label(card, {
            Font = Enum.Font.GothamBold, TextSize = 11.5,
            Position = UDim2.fromOffset(0, 6), Size = UDim2.new(1, -90, 0, 16),
        })
        local badge = label(card, {
            Font = Enum.Font.Code, TextSize = 10, TextColor3 = Palette.Mint,
            TextXAlignment = Enum.TextXAlignment.Center, BackgroundColor3 = Palette.Base,
            BackgroundTransparency = 0.3, AnchorPoint = Vector2.new(1, 0),
            Position = UDim2.new(1, 0, 0, 6), Size = UDim2.fromOffset(80, 16),
        })
        corner(badge, -1)
        local status = label(card, {
            Font = Enum.Font.Gotham, TextSize = 9.5, TextColor3 = Palette.Muted,
            Position = UDim2.fromOffset(0, 25), Size = UDim2.new(1, 0, 0, 13),
        })

        -- Pane A: VirtualInputManager pointer controls
        local vimPane = new("Frame", {
            BackgroundTransparency = 1, Position = UDim2.fromOffset(0, 50),
            Size = UDim2.new(1, 0, 0, 34), ZIndex = 5,
        }, card)
        local lockBtn = actionButton(vimPane, "", Palette.Mint, {
            Font = Enum.Font.GothamBold, Size = UDim2.new(0.62, -3, 1, 0),
        })
        local centerBtn = actionButton(vimPane, "Reset Pos", Palette.Soft, {
            AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 0),
            Size = UDim2.new(0.38, -3, 1, 0), BackgroundTransparency = 0.4,
            Font = Enum.Font.GothamMedium,
        })

        -- Pane B: firesignal / Tool:Activate() recovery + candidate list
        local callPane = new("Frame", {
            BackgroundTransparency = 1, Position = UDim2.fromOffset(0, 50),
            Size = UDim2.new(1, 0, 1, -50), Visible = false, ZIndex = 5,
        }, card)
        local actionRow = new("Frame", {
            BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 34), ZIndex = 5,
        }, callPane)
        new("UIGridLayout", {
            CellSize = UDim2.new(1 / 3, -4, 1, 0), CellPadding = UDim2.fromOffset(6, 0),
            SortOrder = Enum.SortOrder.LayoutOrder,
        }, actionRow)
        local brokenBtn = actionButton(actionRow, "Not Working", Palette.Danger, { LayoutOrder = 1 })
        local rescanBtn = actionButton(actionRow, "Rescan", Palette.Accent, { LayoutOrder = 2 })
        local resetBrokenBtn = actionButton(actionRow, "Reset Broken", Palette.Soft, { LayoutOrder = 3, BackgroundTransparency = 0.4 })

        local candList = new("Frame", {
            BackgroundTransparency = 1, Position = UDim2.fromOffset(0, 40),
            Size = UDim2.new(1, 0, 1, -40), ZIndex = 5,
        }, callPane)
        new("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }, candList)

        local candButtons, candKeys = {}, {}
        for i = 1, 4 do
            local cb = button(candList, {
                LayoutOrder = i, Size = UDim2.new(1, 0, 0, 27), Font = Enum.Font.Code,
                TextSize = 10, TextColor3 = Palette.Muted, TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd, BackgroundColor3 = Palette.Base,
                BackgroundTransparency = 0.4, Visible = false, ZIndex = 6,
            })
            corner(cb, 6)
            new("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) }, cb)
            bindSafeTap(cb, page, function()
                local key = candKeys[i]
                if key then
                    TriggerEngine.selectCandidateByKey(Config.TriggerBot.Mode, key)
                end
            end)
            candButtons[i] = cb
        end

        UI.refreshTriggerControls = function()
            local mode = Config.TriggerBot.Mode
            if mode == "VirtualInputManager" then
                vimPane.Visible = true
                callPane.Visible = false
                card.Size = UDim2.new(1, 0, 0, 90)
                header.Text = "Floating Pointer (VIM)"
                badge.Text = VirtualInputManager and "VIM READY" or "NO VIM"
                local locked = Config.TriggerBot.PointerLocked
                status.Text = locked
                    and string.format("Locked at %.0f%% / %.0f%% - touches pass through",
                        Config.TriggerBot.PointerScaleX * 100, Config.TriggerBot.PointerScaleY * 100)
                    or "Unlocked - drag the reticle onto your fire button"
                lockBtn.Text = locked and "Unlock Pointer" or "Lock Pointer"
                lockBtn.BackgroundColor3 = locked and Palette.Mint or Palette.Amber
            else
                vimPane.Visible = false
                callPane.Visible = true
                local isFire = (mode == "firesignal")
                local cands = isFire and TriggerEngine.FireSignalCandidates or TriggerEngine.ToolCandidates
                local activeIdx = isFire and TriggerEngine.ActiveFireIdx or TriggerEngine.ActiveToolIdx
                local shown = math.min(#cands, 4)
                card.Size = UDim2.new(1, 0, 0, 94 + shown * 30)
                header.Text = isFire and "firesignal Recovery" or "Tool:Activate() Recovery"
                badge.Text = string.format("%d FOUND", #cands)
                status.Text = isFire and TriggerEngine.FireSignalStatus or TriggerEngine.ToolCallStatus
                for i = 1, 4 do
                    local btn, cand = candButtons[i], cands[i]
                    if cand then
                        candKeys[i] = cand.Key
                        local isActive = (i == activeIdx)
                        btn.Text = string.format("%s#%d %s%s", isActive and "> " or "  ", i, cand.Label,
                            cand.Confirmed and " [SAVED]" or "")
                        btn.BackgroundColor3 = isActive and Color3.fromRGB(26, 52, 74) or Palette.Base
                        btn.BackgroundTransparency = isActive and 0.2 or 0.4
                        btn.TextColor3 = isActive and Palette.Mint or Palette.Muted
                        btn.Visible = true
                    else
                        candKeys[i] = nil
                        btn.Visible = false
                    end
                end
            end
        end

        bindSafeTap(lockBtn, page, function()
            Config.TriggerBot.PointerLocked = not Config.TriggerBot.PointerLocked
            UI.syncVimPointer()
            UI.refreshTriggerControls()
            ConfigStore.scheduleSave()
        end)
        bindSafeTap(centerBtn, page, function()
            Config.TriggerBot.PointerScaleX = 0.84
            Config.TriggerBot.PointerScaleY = 0.68
            UI.syncVimPointer()
            UI.refreshTriggerControls()
            ConfigStore.scheduleSave()
        end)
        bindSafeTap(brokenBtn, page, function()
            TriggerEngine.markCurrentCallBroken()
            UI.refreshTriggerControls()
        end)
        bindSafeTap(rescanBtn, page, function()
            TriggerEngine.rescanAll()
            UI.refreshTriggerControls()
        end)
        bindSafeTap(resetBrokenBtn, page, function()
            TriggerEngine.resetBrokenCalls()
            UI.refreshTriggerControls()
        end)

        table.insert(TriggerEngine.UiListeners, UI.refreshTriggerControls)
        UI.refreshTriggerControls()
    end

    local function buildTriggerTab()
        local page = TabPages["Trigger"]
        local T = Config.TriggerBot

        addSection(page, "Trigger Bot")
        addToggle(page, "Enable Trigger Bot", "Touch-safe auto fire (same as TRIGGER button)", function()
            return T.Enabled
        end, function(v)
            T.Enabled = v
            Config.UI.MobileTriggerLocked = v
            if v and (T.Mode == "firesignal" or T.Mode == "Tool:Activate()") then
                task.defer(TriggerEngine.rescanAll)
            end
        end)
        addSelector(page, "Fire Mode", {
            { Value = "VirtualInputManager", Label = "Pointer (VIM)" },
            { Value = "firesignal", Label = "FireSignal" },
            { Value = "Tool:Activate()", Label = "Tool Call" },
        }, function()
            return T.Mode
        end, function(v)
            releaseTriggerFire()
            T.Mode = v
            if v == "firesignal" then
                TriggerEngine.scanFireSignals()
            elseif v == "Tool:Activate()" then
                TriggerEngine.scanToolCalls()
            end
        end)
        buildTriggerModeCard(page)
        addToggle(page, "Hold Fire While Locked", "Hold the trigger instead of tap shots", function()
            return T.HoldToFire
        end, function(v)
            T.HoldToFire = v
        end)
        addToggle(page, "Sync With Aimbot", "Shares lead, Auto Predict & lock target", function()
            return T.SyncWithAimbot
        end, function(v)
            T.SyncWithAimbot = v
        end)

        addSection(page, "Timing & Hitbox")
        addSelector(page, "Hitbox Filter", {
            { Value = "Any Part", Label = "Any" },
            { Value = "Head & Chest", Label = "Head+Chest" },
            { Value = "Head Only", Label = "Head" },
        }, function()
            return T.TargetFilter
        end, function(v)
            T.TargetFilter = v
        end)
        addSlider(page, "Crosshair Tolerance", 0, 28, 1, function(v)
            local n = math.round(v)
            return (n == 0) and "Exact" or string.format("%d px", n)
        end, function()
            return T.CrosshairTolerance
        end, function(v)
            T.CrosshairTolerance = math.round(v)
        end)
        addSlider(page, "Reaction Delay", 0.00, 0.30, 0.01, fmtSeconds, function()
            return T.ReactionDelay
        end, function(v)
            T.ReactionDelay = v
        end)
        addSlider(page, "Shot Cooldown", 0.02, 0.60, 0.01, fmtSeconds, function()
            return T.ShotCooldown
        end, function(v)
            T.ShotCooldown = v
        end)

        addSection(page, "Checks & HUD")
        addToggle(page, "Team Check", "Never shoots teammates (FFA-safe)", function()
            return T.TeamCheck
        end, function(v)
            T.TeamCheck = v
        end)
        addToggle(page, "Wall Check", "No shots at enemies behind walls", function()
            return T.VisibleCheck
        end, function(v)
            T.VisibleCheck = v
        end)
        addToggle(page, "Ignore Bots", "Real players only", function()
            return T.IgnoreBots
        end, function(v)
            setIgnoreBots("TriggerBot", v)
        end)
        addToggle(page, "Crosshair Indicator", "Center dot lights up on a locked target", function()
            return T.ShowIndicator
        end, function(v)
            T.ShowIndicator = v
        end)
    end

    -- 3. ESP ------------------------------------------------------------------
    local function buildEspTab()
        local page = TabPages["ESP"]
        local E = Config.ESP

        addSection(page, "Master & Boxes")
        addToggle(page, "ESP Master", "Turns every ESP layer on or off", function()
            return E.Enabled
        end, function(v)
            E.Enabled = v
        end)
        addToggle(page, "Box ESP", nil, function()
            return E.BoxESP
        end, function(v)
            E.BoxESP = v
        end)
        addSelector(page, "Box Style", { "Corner", "Full" }, function()
            return E.BoxStyle
        end, function(v)
            E.BoxStyle = v
        end)
        addToggle(page, "Highlight (Silhouette)", "Always-on-top outline - heavier on FPS", function()
            return E.HighlightESP
        end, function(v)
            E.HighlightESP = v
            if v and not E.IgnoreBots then
                syncWorkspaceBots(nil, true)
            end
        end)
        addToggle(page, "Highlight Visible Only", nil, function()
            return E.HighlightVisibleOnly
        end, function(v)
            E.HighlightVisibleOnly = v
        end)

        addSection(page, "Player Info")
        addToggle(page, "Health Bar", nil, function()
            return E.HealthBar
        end, function(v)
            E.HealthBar = v
        end)
        addToggle(page, "Health %", nil, function()
            return E.ShowHealthPercent
        end, function(v)
            E.ShowHealthPercent = v
        end)
        addToggle(page, "Name", nil, function()
            return E.ShowName
        end, function(v)
            E.ShowName = v
        end)
        addToggle(page, "Distance", "Shown under the feet", function()
            return E.ShowDistance
        end, function(v)
            E.ShowDistance = v
        end)

        addSection(page, "Tracers & 360 Alert")
        addToggle(page, "Tracers", nil, function()
            return E.TracerESP
        end, function(v)
            E.TracerESP = v
        end)
        addSelector(page, "Tracer Origin", { "Bottom", "Center", "Top" }, function()
            return E.TracerOrigin
        end, function(v)
            E.TracerOrigin = v
        end)
        addToggle(page, "360 Off-Screen Alert", "Arrows for enemies outside your view", function()
            return E.Alert360
        end, function(v)
            E.Alert360 = v
        end)
        addToggle(page, "360 Alert Visible Only", nil, function()
            return E.Alert360VisibleOnly
        end, function(v)
            E.Alert360VisibleOnly = v
        end)
        addSlider(page, "360 Alert Radius", 80, 280, 5, fmtPx, function()
            return E.AlertRingRadius
        end, function(v)
            E.AlertRingRadius = v
        end)

        addSection(page, "Filters")
        addSlider(page, "Max Render Distance", 200, 3500, 50, function(v)
            return string.format("%dm", math.round(v))
        end, function()
            return E.MaxDistance
        end, function(v)
            E.MaxDistance = v
            Config.Aimbot.MaxDistance = v
        end)
        addToggle(page, "Team Check", "Hides teammates (FFA-safe)", function()
            return E.TeamCheck
        end, function(v)
            E.TeamCheck = v
        end)
        addToggle(page, "Visible Only", "Hides all ESP behind walls", function()
            return E.VisibleCheck
        end, function(v)
            E.VisibleCheck = v
        end)
        addToggle(page, "Color By Visibility", "Tints by line of sight", function()
            return E.ColorByVisibility
        end, function(v)
            E.ColorByVisibility = v
        end)
        addToggle(page, "Ignore Bots", "Hides NPCs from ESP", function()
            return E.IgnoreBots
        end, function(v)
            setIgnoreBots("ESP", v)
        end)
        addToggle(page, "Sync Ignore Bots (All)", "Links Aim, Trigger & ESP bot filters", function()
            return E.SyncIgnoreBots
        end, function(v)
            E.SyncIgnoreBots = v
            if v then
                Config.Aimbot.IgnoreBots = E.IgnoreBots
                Config.TriggerBot.IgnoreBots = E.IgnoreBots
                UI.syncAll()
                syncWorkspaceBots(nil, not E.IgnoreBots)
            end
        end)
    end

    -- 4. MOVE -----------------------------------------------------------------
    local function buildMoveTab()
        local page = TabPages["Utilities"]
        local U = Config.Utilities

        addSection(page, "Speed")
        addToggle(page, "Speed Boost", nil, function()
            return U.SpeedEnabled
        end, function(v)
            UtilitiesEngine.applySpeedBoost(v)
        end)
        addSelector(page, "Method", {
            "Hybrid", { Value = "WalkSpeed", Label = "Walk" }, "CFrame",
        }, function()
            return U.SpeedMethod
        end, function(v)
            U.SpeedMethod = v
            UtilitiesEngine.applySpeedBoost(U.SpeedEnabled)
        end)
        addSlider(page, "Speed", 16, 150, 1, function(v)
            return string.format("%d st/s", math.round(v))
        end, function()
            return U.WalkSpeed
        end, function(v)
            U.WalkSpeed = math.round(v)
        end)

        addSection(page, "Jump")
        addToggle(page, "Jump Boost", nil, function()
            return U.JumpEnabled
        end, function(v)
            UtilitiesEngine.applyJumpHeight(v)
        end)
        addSlider(page, "Jump Height", 7, 120, 1, function(v)
            return string.format("%d st", math.round(v))
        end, function()
            return U.JumpHeight
        end, function(v)
            U.JumpHeight = math.round(v)
            if U.JumpEnabled then
                UtilitiesEngine.applyJumpHeight(true)
            end
        end)
        addToggle(page, "Infinite Jump", nil, function()
            return U.InfiniteJump
        end, function(v)
            U.InfiniteJump = v
        end)
        addToggle(page, "Bunny Hop", "Auto-hop with carried momentum", function()
            return U.BunnyHop
        end, function(v)
            UtilitiesEngine.applyBunnyHop(v)
        end)

        addSection(page, "World")
        addToggle(page, "Noclip", "Pass through walls", function()
            return U.Noclip
        end, function(v)
            UtilitiesEngine.applyNoclip(v)
        end)
        addToggle(page, "Fullbright", "Clears fog & shadows locally", function()
            return U.Fullbright
        end, function(v)
            UtilitiesEngine.applyFullbright(v)
        end)

        addSection(page, "God Mode")
        addToggle(page, "God Mode", "Health lock, void rescue, anti-ragdoll, anti-fling", function()
            return U.GodMode
        end, function(v)
            UtilitiesEngine.applyGodMode(v)
        end)
        addToggle(page, "Touch Shield", "Ignore kill bricks / lava (turn off if pickups break)", function()
            return U.GodTouchShield
        end, function(v)
            U.GodTouchShield = v
            if not v then
                UtilitiesEngine.releaseGodParts()
            end
        end)

        addAction(page, "Unstick Character", "Fixes a frozen / dead-on-ground character", function()
            UtilitiesEngine.unstick()
        end)

        addSection(page, "TP Blind")
        addToggle(page, "TP Blind", "Stick to the closest enemy's back", function()
            return U.TPBlind
        end, function(v)
            UtilitiesEngine.applyTPBlind(v)
            if v and not U.TPBlindIgnoreBots then
                syncWorkspaceBots(nil, true)
            end
        end)
        addToggle(page, "Ignore Bots", "Only target real players", function()
            return U.TPBlindIgnoreBots
        end, function(v)
            U.TPBlindIgnoreBots = v
            State.BlindKey = nil
            State.BlindNextAcquire = 0
            syncWorkspaceBots(nil, not v)
        end)
        addToggle(page, "Look At Enemy", "Camera also faces the enemy's back (aimbot still wins)", function()
            return U.TPBlindLookCam
        end, function(v)
            U.TPBlindLookCam = v
        end)
        addSlider(page, "Distance", 1, 25, 0.5, function(v)
            return string.format("%.1f st", v)
        end, function()
            return U.TPBlindDistance
        end, function(v)
            U.TPBlindDistance = math.clamp(math.round(v * 2) / 2, 1, 25)
        end)
    end

    -- 5. COLORS ---------------------------------------------------------------
    local function buildColorsTab()
        local page = TabPages["Colors"]
        local defs = {
            { Key = "Visible", Label = "Visible" },
            { Key = "Hidden", Label = "Hidden" },
            { Key = "Box", Label = "Box" },
            { Key = "Tracer", Label = "Tracer" },
            { Key = "Alert360", Label = "Alert" },
            { Key = "FOV", Label = "FOV" },
        }
        local chips, chipBars = {}, {}
        local syncRed, syncGreen, syncBlue = nil, nil, nil
        local swatch, hexLabel = nil, nil

        local function refreshPreview()
            local c = Config.Colors[Config.UI.SelectedColorKey]
            swatch.BackgroundColor3 = c
            hexLabel.Text = string.format("#%02X%02X%02X   R %d  G %d  B %d",
                math.round(c.R * 255), math.round(c.G * 255), math.round(c.B * 255),
                math.round(c.R * 255), math.round(c.G * 255), math.round(c.B * 255))
        end

        UI.refreshColorControls = function()
            for key, btn in pairs(chips) do
                local active = (key == Config.UI.SelectedColorKey)
                btn.BackgroundTransparency = active and 0.2 or 1
                btn.TextColor3 = active and Palette.Text or Palette.Muted
                chipBars[key].BackgroundColor3 = Config.Colors[key]
            end
            refreshPreview()
            if syncRed then syncRed() end
            if syncGreen then syncGreen() end
            if syncBlue then syncBlue() end
            notifyColorUpdated()
        end

        addSection(page, "Channel Colors")

        local chipRow = createRow(page, 46, false)
        new("UIGridLayout", {
            CellSize = UDim2.new(1 / #defs, -4, 0, 32), CellPadding = UDim2.fromOffset(4, 0),
            HorizontalAlignment = Enum.HorizontalAlignment.Center,
            VerticalAlignment = Enum.VerticalAlignment.Center, SortOrder = Enum.SortOrder.LayoutOrder,
        }, chipRow)
        for idx, def in ipairs(defs) do
            local chip = button(chipRow, {
                LayoutOrder = idx, Text = def.Label, Font = Enum.Font.GothamMedium, TextSize = 10,
                BackgroundColor3 = Palette.Accent, TextTruncate = Enum.TextTruncate.AtEnd, ZIndex = 6,
            })
            corner(chip, 6)
            chipBars[def.Key] = new("Frame", {
                AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -1),
                Size = UDim2.new(0.6, 0, 0, 2), BackgroundColor3 = Config.Colors[def.Key],
                BorderSizePixel = 0, ZIndex = 7,
            }, chip)
            bindSafeTap(chip, page, function()
                Config.UI.SelectedColorKey = def.Key
                UI.refreshColorControls()
                ConfigStore.scheduleSave()
            end)
            chips[def.Key] = chip
        end

        local previewRow = createRow(page, 40, false)
        swatch = new("Frame", {
            AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 0, 0.5, 0),
            Size = UDim2.fromOffset(44, 18), BorderSizePixel = 0, ZIndex = 5,
        }, previewRow)
        corner(swatch, 5)
        stroke(swatch, Palette.Text, 0.5, 1)
        hexLabel = label(previewRow, {
            Font = Enum.Font.Code, TextSize = 10.5, TextColor3 = Palette.Muted,
            Position = UDim2.fromOffset(54, 0), Size = UDim2.new(1, -54, 1, 0),
        })

        local function updateChannel(r, g, b)
            local key = Config.UI.SelectedColorKey
            local cur = Config.Colors[key]
            Config.Colors[key] = Color3.fromRGB(
                r or math.round(cur.R * 255), g or math.round(cur.G * 255), b or math.round(cur.B * 255))
            chipBars[key].BackgroundColor3 = Config.Colors[key]
            refreshPreview()
            notifyColorUpdated()
            ConfigStore.scheduleSave()
        end

        syncRed = addSlider(page, "Red", 0, 255, 1, fmtInt, function()
            return math.round(Config.Colors[Config.UI.SelectedColorKey].R * 255)
        end, function(v)
            updateChannel(math.round(v), nil, nil)
        end)
        syncGreen = addSlider(page, "Green", 0, 255, 1, fmtInt, function()
            return math.round(Config.Colors[Config.UI.SelectedColorKey].G * 255)
        end, function(v)
            updateChannel(nil, math.round(v), nil)
        end)
        syncBlue = addSlider(page, "Blue", 0, 255, 1, fmtInt, function()
            return math.round(Config.Colors[Config.UI.SelectedColorKey].B * 255)
        end, function(v)
            updateChannel(nil, nil, math.round(v))
        end)

        local presetRow = createRow(page, 46, false)
        new("UIListLayout", {
            FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 9),
            HorizontalAlignment = Enum.HorizontalAlignment.Center,
            VerticalAlignment = Enum.VerticalAlignment.Center, SortOrder = Enum.SortOrder.LayoutOrder,
        }, presetRow)
        local presets = {
            Color3.fromRGB(56, 232, 198), Color3.fromRGB(88, 156, 255), Color3.fromRGB(244, 63, 94),
            Color3.fromRGB(251, 146, 60), Color3.fromRGB(168, 85, 247), Color3.fromRGB(250, 204, 21),
            Color3.fromRGB(242, 245, 252), Color3.fromRGB(52, 211, 153),
        }
        for idx, color in ipairs(presets) do
            local sb = button(presetRow, {
                LayoutOrder = idx, Size = UDim2.fromOffset(28, 28), BackgroundColor3 = color, ZIndex = 6,
            })
            corner(sb, -1)
            stroke(sb, Palette.Text, 0.55, 1)
            bindSafeTap(sb, page, function()
                Config.Colors[Config.UI.SelectedColorKey] = color
                UI.refreshColorControls()
                ConfigStore.scheduleSave()
            end)
        end

        addSection(page, "Thickness (0.1 - 10)")
        local applyThickness = coalesce(applyThicknessImmediate)
        addSlider(page, "FOV Circle", 0.1, 10.0, 0.1, fmtThickness, function()
            return Config.Aimbot.FOVThickness
        end, function(v)
            Config.Aimbot.FOVThickness = v
            applyThickness()
        end)
        addSlider(page, "ESP Lines", 0.1, 10.0, 0.1, fmtThickness, function()
            return Config.ESP.LineThickness
        end, function(v)
            Config.ESP.LineThickness = v
            applyThickness()
        end)
        addSlider(page, "ESP Boxes", 0.1, 10.0, 0.1, fmtThickness, function()
            return Config.ESP.BoxThickness
        end, function(v)
            Config.ESP.BoxThickness = v
            applyThickness()
        end)
        addSlider(page, "360 Alert", 0.1, 10.0, 0.1, fmtThickness, function()
            return Config.ESP.Alert360Thickness
        end, function(v)
            Config.ESP.Alert360Thickness = v
            applyThickness()
        end)

        UI.refreshColorControls()
    end
    -- 6. FPS BOOST ------------------------------------------------------------
    local FPS_PRESETS = {
        { Value = "Quality", Potato = false, Lite = false, Highlight = true, Hz = 0, Dist = 2200 },
        { Value = "Balanced", Potato = false, Lite = false, Highlight = true, Hz = 40, Dist = 1500 },
        { Value = "Max FPS", Potato = true, Lite = true, Highlight = false, Hz = 30, Dist = 1000 },
    }

    local function currentPreset()
        local P, E = Config.Performance, Config.ESP
        for _, p in ipairs(FPS_PRESETS) do
            if (P.PotatoGraphics == true) == p.Potato
                and (P.FpsLightPlayers == true) == p.Lite
                and (E.HighlightESP == true) == p.Highlight
                and P.EspUpdateRate == p.Hz
                and E.MaxDistance == p.Dist then
                return p.Value
            end
        end
        return nil
    end

    local function applyPreset(name)
        for _, p in ipairs(FPS_PRESETS) do
            if p.Value == name then
                FpsBoost.set(p.Potato)
                FpsBoost.setLitePlayers(p.Lite)
                Config.ESP.HighlightESP = p.Highlight
                if p.Highlight and not Config.ESP.IgnoreBots then
                    syncWorkspaceBots(nil, true)
                end
                Config.Performance.EspUpdateRate = p.Hz
                State.EspNextRun = 0
                State.EspSkip = 0
                Config.ESP.MaxDistance = p.Dist
                UI.syncAll()
                return
            end
        end
    end

    local function buildFpsTab()
        local page = TabPages["Performance"]
        local P = Config.Performance

        addSection(page, "FPS Boost")
        addSelector(page, "Preset", {
            { Value = "Quality", Label = "Quality" },
            { Value = "Balanced", Label = "Balanced" },
            { Value = "Max FPS", Label = "Max FPS" },
        }, currentPreset, applyPreset)
        addNote(page, "Max FPS = Max FPS Mode + Light Players + Highlight off + 30 Hz ESP + 1000 m range. Change any value below and the preset switches to custom.")
        addToggle(page, "Max FPS Mode", "Lowest quality, no shadows, effects or post-processing", function()
            return P.PotatoGraphics
        end, function(v)
            FpsBoost.set(v)
        end)
        addToggle(page, "Simplify Materials", "Smooth plastic. Glass stays see-through (wall-check safe)", function()
            return P.FpsSimplifyMaterials ~= false
        end, function(v)
            P.FpsSimplifyMaterials = v
            FpsBoost.refresh()
        end)
        addToggle(page, "Hide Textures & Decals", "Removes decals, textures and surface maps", function()
            return P.FpsHideTextures ~= false
        end, function(v)
            P.FpsHideTextures = v
            FpsBoost.refresh()
        end)
        addToggle(page, "Light Players", "Hides accessories, clothing and decals on other players. Aim and ESP keep working", function()
            return P.FpsLightPlayers == true
        end, function(v)
            FpsBoost.setLitePlayers(v)
        end)
        addToggle(page, "Unlock FPS Cap", FpsBoost.capSupported() and "Removes the executor frame-rate cap" or "Not supported by this executor", function()
            return P.FpsUnlockCap == true
        end, function(v)
            FpsBoost.setUnlockCap(v)
        end)

        addSection(page, "ESP Performance")
        addSlider(page, "ESP Update Rate", 0, 120, 5, function(v)
            v = math.round(v)
            if v <= 0 then
                return "Auto"
            elseif v >= 120 then
                return "Every frame"
            end
            return string.format("%d Hz", v)
        end, function()
            return P.EspUpdateRate
        end, function(v)
            P.EspUpdateRate = v
            State.EspNextRun = 0
            State.EspSkip = 0
        end)
        addSlider(page, "ESP Distance", 200, 3500, 50, function(v)
            return string.format("%dm", math.round(v))
        end, function()
            return Config.ESP.MaxDistance
        end, function(v)
            Config.ESP.MaxDistance = v
            Config.Aimbot.MaxDistance = v
        end)

        addSection(page, "Live Stats HUD")
        addToggle(page, "FPS / Ping Overlay", "FPS, ping, targets and module cost", function()
            return P.ShowStats
        end, function(v)
            P.ShowStats = v
            VisualHelper.statsT = 0
        end)
        addToggle(page, "Move HUD", "On = drag the HUD, Off = touches pass through", function()
            return P.StatsLocked == false
        end, function(v)
            P.StatsLocked = not v
            VisualHelper.statsT = 0
        end)
        addSlider(page, "HUD Size", 0.6, 2.5, 0.05, function(v)
            return string.format("%d%%", math.round(v * 100))
        end, function()
            return P.StatsScale
        end, function(v)
            P.StatsScale = v
            VisualHelper.statsT = 0
        end)
        addSlider(page, "HUD Refresh", 1, 10, 1, function(v)
            return string.format("%d Hz", math.round(v))
        end, function()
            return P.StatsUpdateRate
        end, function(v)
            P.StatsUpdateRate = v
        end)

        addSection(page, "HUD Items", true)
        local items = {
            { "FPS", "StatsShowFPS" }, { "Ping", "StatsShowPing" }, { "Targets", "StatsShowTargets" },
            { "ESP Rate", "StatsShowESP" }, { "Module Cost", "StatsShowCost" },
            { "Lag Spike", "StatsShowPeak" }, { "Error Count", "StatsShowErrors" },
            { "Last Error", "StatsShowLastError" },
        }
        for _, item in ipairs(items) do
            local key = item[2]
            addToggle(page, item[1], nil, function()
                return P[key] ~= false and P[key] ~= nil
            end, function(v)
                P[key] = v
                VisualHelper.statsT = 0
            end)
        end
    end

    -- 7. TELEMETRY (live line / area graph + module cost tiles) ------------------
    local SERIES = {
        { Key = "fps", Label = "FPS", Unit = "FPS", Decimals = 0, MinRange = 20 },
        { Key = "frame", Label = "Frame", Unit = "ms", Decimals = 1, MinRange = 4 },
        { Key = "ping", Label = "Ping", Unit = "ms", Decimals = 0, MinRange = 20 },
        { Key = "esp", Label = "ESP", Unit = "ms", Decimals = 2, MinRange = 0.4 },
        { Key = "aim", Label = "Aim", Unit = "ms", Decimals = 2, MinRange = 0.4 },
        { Key = "targets", Label = "Targets", Unit = "", Decimals = 0, MinRange = 4 },
    }

    local function seriesDef()
        local key = Config.Performance.TelemetrySeries
        for _, def in ipairs(SERIES) do
            if def.Key == key then
                return def
            end
        end
        return SERIES[1]
    end

    local function buildTelemetryTab()
        local page = TabPages["Telemetry"]
        local P = Config.Performance
        local CAP = Telemetry.Capacity

        addSection(page, "Live Graph")
        local options = {}
        for i, def in ipairs(SERIES) do
            options[i] = { Value = def.Key, Label = def.Label }
        end
        local redraw
        addSelector(page, "Series", options, function()
            return seriesDef().Key
        end, function(v)
            P.TelemetrySeries = v
            if redraw then
                redraw()
            end
        end)

        local card = createRow(page, 248, false)
        card.BackgroundColor3 = Palette.Card

        local valueLabel = label(card, {
            Text = "--", Font = Enum.Font.GothamBold, TextSize = 26,
            Position = UDim2.fromOffset(0, 8), Size = UDim2.fromOffset(110, 30),
        })
        local unitLabel = label(card, {
            Text = "FPS", Font = Enum.Font.GothamBold, TextSize = 11, TextColor3 = Palette.Mint,
            Position = UDim2.fromOffset(0, 38), Size = UDim2.fromOffset(110, 14),
        })
        local rangeLabel = label(card, {
            Text = "", Font = Enum.Font.Code, TextSize = 10.5, TextColor3 = Palette.Muted,
            TextXAlignment = Enum.TextXAlignment.Right, AnchorPoint = Vector2.new(1, 0),
            Position = UDim2.new(1, 0, 0, 14), Size = UDim2.new(1, -118, 0, 14),
        })
        local avgLabel = label(card, {
            Text = "", Font = Enum.Font.Code, TextSize = 10.5, TextColor3 = Palette.Muted,
            TextXAlignment = Enum.TextXAlignment.Right, AnchorPoint = Vector2.new(1, 0),
            Position = UDim2.new(1, 0, 0, 32), Size = UDim2.new(1, -118, 0, 14),
        })

        local plot = new("Frame", {
            Position = UDim2.fromOffset(0, 60), Size = UDim2.new(1, -40, 1, -84),
            BackgroundColor3 = Palette.Card2, BorderSizePixel = 0, ClipsDescendants = true, ZIndex = 5,
        }, card)
        corner(plot, 10)
        stroke(plot, Palette.Border, 0, 1)

        local axisLabels = {}
        for i = 1, 3 do
            new("Frame", {
                AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.fromScale(0, (i - 1) / 2),
                Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = Palette.Border,
                BackgroundTransparency = 0.25, BorderSizePixel = 0, ZIndex = 5,
            }, plot)
            axisLabels[i] = label(card, {
                Text = "", Font = Enum.Font.Code, TextSize = 9.5, TextColor3 = Palette.Muted,
                AnchorPoint = Vector2.new(0, 0.5),
                Position = UDim2.new(1, -36, 0, 60 + (i - 1) * 0.5 * 164),
                Size = UDim2.fromOffset(40, 12),
            })
        end
        local emptyLabel = label(plot, {
            Text = "Collecting samples...", Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = Palette.Muted,
            TextXAlignment = Enum.TextXAlignment.Center, Size = UDim2.fromScale(1, 1), ZIndex = 6,
        })
        label(card, {
            Text = "last 60 s", Font = Enum.Font.Gotham, TextSize = 9.5, TextColor3 = Palette.Muted,
            AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 2, 1, -4), Size = UDim2.fromOffset(60, 12),
        })
        label(card, {
            Text = "red lines = boost toggled", Font = Enum.Font.Gotham, TextSize = 9.5, TextColor3 = Palette.Muted,
            TextXAlignment = Enum.TextXAlignment.Right, AnchorPoint = Vector2.new(1, 1),
            Position = UDim2.new(1, -44, 1, -4), Size = UDim2.fromOffset(140, 12),
        })

        -- pooled graph pieces (created once, on the first draw)
        local bars, segs, markers = {}, {}, {}
        local dot
        local function ensurePool()
            if #bars > 0 then
                return
            end
            for i = 1, CAP do
                local bar = new("Frame", {
                    AnchorPoint = Vector2.new(0.5, 0), BackgroundColor3 = Palette.Accent,
                    BorderSizePixel = 0, Visible = false, ZIndex = 5,
                }, plot)
                new("UIGradient", {
                    Rotation = 90,
                    Transparency = NumberSequence.new({
                        NumberSequenceKeypoint.new(0, 0.62),
                        NumberSequenceKeypoint.new(1, 1),
                    }),
                }, bar)
                bars[i] = bar
            end
            for i = 1, CAP - 1 do
                segs[i] = new("Frame", {
                    AnchorPoint = Vector2.new(0.5, 0.5), BackgroundColor3 = Palette.Mint,
                    BorderSizePixel = 0, Visible = false, ZIndex = 6,
                }, plot)
            end
            for i = 1, 12 do
                local m = new("Frame", {
                    BackgroundColor3 = Palette.Accent, BackgroundTransparency = 0.35,
                    BorderSizePixel = 0, Visible = false, ZIndex = 6,
                }, plot)
                m.Size = UDim2.new(0, 1, 1, 0)
                markers[i] = { line = m, tag = label(m, {
                    Text = "", Font = Enum.Font.GothamBold, TextSize = 9, TextColor3 = Palette.Mint,
                    Position = UDim2.fromOffset(3, 2), Size = UDim2.fromOffset(50, 11), ZIndex = 7,
                }) }
            end
            dot = new("Frame", {
                AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(9, 9),
                BackgroundColor3 = Palette.Text, BorderSizePixel = 0, Visible = false, ZIndex = 8,
            }, plot)
            corner(dot, -1)
            stroke(dot, Palette.Accent, 0.3, 3)
        end

        local function fmtValue(def, v)
            return string.format("%." .. def.Decimals .. "f", v)
        end

        redraw = function()
            if not (MainCard.Visible and page.Visible) then
                return
            end
            local def = seriesDef()
            local data = Telemetry.S[def.Key]
            local n = #data
            unitLabel.Text = def.Unit ~= "" and def.Unit or def.Label
            local scale = math.max(RootScale.Scale, 0.01)
            local pw, ph = plot.AbsoluteSize.X / scale, plot.AbsoluteSize.Y / scale
            if n < 2 or pw < 20 or ph < 20 then
                emptyLabel.Visible = true
                for i = 1, #bars do bars[i].Visible = false end
                for i = 1, #segs do segs[i].Visible = false end
                for i = 1, #markers do markers[i].line.Visible = false end
                if dot then dot.Visible = false end
                valueLabel.Text = n > 0 and fmtValue(def, data[n]) or "--"
                return
            end
            ensurePool()
            emptyLabel.Visible = false

            local lo, hi, sum = math.huge, -math.huge, 0
            for i = 1, n do
                local v = data[i]
                if v < lo then lo = v end
                if v > hi then hi = v end
                sum = sum + v
            end
            local pad = math.max((hi - lo) * 0.18, def.MinRange * 0.15)
            local axisLo, axisHi = math.max(0, lo - pad), hi + pad
            if axisHi - axisLo < def.MinRange then
                axisHi = axisLo + def.MinRange
            end
            local span = axisHi - axisLo

            valueLabel.Text = fmtValue(def, data[n])
            rangeLabel.Text = string.format("min %s  max %s", fmtValue(def, lo), fmtValue(def, hi))
            avgLabel.Text = string.format("avg %s", fmtValue(def, sum / n))
            axisLabels[1].Text = fmtValue(def, axisHi)
            axisLabels[2].Text = fmtValue(def, (axisHi + axisLo) / 2)
            axisLabels[3].Text = fmtValue(def, axisLo)

            local stepX = pw / (CAP - 1)
            local function px(i)
                return (CAP - n + i - 1) * stepX
            end
            local function py(v)
                return ph - ((v - axisLo) / span) * ph
            end
            local prevX, prevY
            for i = 1, n do
                local x, y = px(i), py(data[i])
                local bar = bars[i]
                bar.Position = UDim2.fromOffset(x, y)
                bar.Size = UDim2.fromOffset(stepX + 1.5, math.max(ph - y + 1, 1))
                bar.Visible = true
                if prevX then
                    local dx, dy = x - prevX, y - prevY
                    local seg = segs[i - 1]
                    seg.Position = UDim2.fromOffset((x + prevX) / 2, (y + prevY) / 2)
                    seg.Size = UDim2.fromOffset(math.sqrt(dx * dx + dy * dy) + 1.5, 2)
                    seg.Rotation = math.deg(math.atan2(dy, dx))
                    seg.Visible = true
                end
                prevX, prevY = x, y
            end
            for i = n + 1, #bars do bars[i].Visible = false end
            for i = n, #segs do segs[i].Visible = false end
            dot.Position = UDim2.fromOffset(prevX, prevY)
            dot.Visible = true

            -- boost toggles: vertical markers placed by absolute sample index
            local first = Telemetry.Total - n + 1
            local used = 0
            for _, mark in ipairs(Telemetry.Marks) do
                local idx = mark.at - first + 1
                if idx >= 1 and idx <= n and used < #markers then
                    used = used + 1
                    local m = markers[used]
                    m.line.Position = UDim2.fromOffset(px(idx), 0)
                    m.tag.Text = mark.on and "ON" or "OFF"
                    m.line.Visible = true
                end
            end
            for i = used + 1, #markers do
                markers[i].line.Visible = false
            end
        end

        addSection(page, "Boost Impact")
        local boostRow = createRow(page, 62, false)
        local boostText = label(boostRow, {
            Text = "", Font = Enum.Font.GothamMedium, TextSize = 11.5, TextColor3 = Palette.Text,
            TextWrapped = true, TextTruncate = Enum.TextTruncate.None,
            TextYAlignment = Enum.TextYAlignment.Center, Size = UDim2.fromScale(1, 1),
        })

        addSection(page, "Module Telemetry")
        local tileHost = createRow(page, 4 * 58 + 6, false)
        tileHost.BackgroundTransparency = 1
        tileHost:FindFirstChildOfClass("UIStroke").Transparency = 1
        tileHost:FindFirstChildOfClass("UIPadding"):Destroy()
        new("UIGridLayout", {
            CellSize = UDim2.new(0.5, -4, 0, 52), CellPadding = UDim2.fromOffset(8, 6),
            SortOrder = Enum.SortOrder.LayoutOrder,
        }, tileHost)
        local tiles = {}
        local tileDefs = {
            { "FPS", function() return string.format("%d", math.floor((Telemetry.recentAvg("fps", 1) or 0) + 0.5)) end },
            { "Frame time", function() return string.format("%.1f ms", Telemetry.recentAvg("frame", 1) or 0) end },
            { "Ping", function() return string.format("%d ms", math.floor((Telemetry.recentAvg("ping", 1) or 0) + 0.5)) end },
            { "ESP rate", function() return string.format("%d Hz", math.floor(Telemetry.Hz + 0.5)) end },
            { "Aim cost", function() return string.format("%.2f ms", (State.Prof and State.Prof.Aim) or 0) end },
            { "ESP cost", function() return string.format("%.2f ms", (State.Prof and State.Prof.ESP) or 0) end },
            { "Tracked / drawn", function() return string.format("%d / %d", Telemetry.Tracked or 0, VisualHelper.espDrawn or 0) end },
            { "Memory", function() return string.format("%d MB", math.floor((Telemetry.Memory or 0) + 0.5)) end },
        }
        for i, def in ipairs(tileDefs) do
            local tile = new("Frame", {
                LayoutOrder = i, BackgroundColor3 = Palette.Card, BorderSizePixel = 0, ZIndex = 4,
            }, tileHost)
            corner(tile, 12)
            stroke(tile, Palette.Border, 0, 1)
            label(tile, {
                Text = def[1], Font = Enum.Font.Gotham, TextSize = 10.5, TextColor3 = Palette.Muted,
                Position = UDim2.fromOffset(12, 7), Size = UDim2.new(1, -24, 0, 14),
            })
            tiles[i] = label(tile, {
                Text = "--", Font = Enum.Font.GothamBold, TextSize = 15, TextColor3 = Palette.Text,
                Position = UDim2.fromOffset(12, 24), Size = UDim2.new(1, -24, 0, 20),
            })
        end

        addSection(page, "Recording")
        addToggle(page, "Record Telemetry", "Samples FPS, frame time, ping and module cost twice a second", function()
            return P.TelemetryRecord ~= false
        end, function(v)
            P.TelemetryRecord = v
        end)
        addAction(page, "Clear History", "Resets the graph and the boost comparison", function()
            Telemetry.clear()
            redraw()
        end)

        local function refreshTiles()
            for i, def in ipairs(tileDefs) do
                local okV, text = pcall(def[2])
                tiles[i].Text = okV and text or "--"
            end
            boostText.Text = Telemetry.boostText()
        end

        UI.onTelemetryVisible = function()
            refreshTiles()
            redraw()
        end
        register(page, function()
            refreshTiles()
            redraw()
        end)

        -- one listener: updates the status badge always, the graph only while the tab is on screen
        Telemetry.Listeners[#Telemetry.Listeners + 1] = function()
            UI.updateStatusBadge()
            if MainCard.Visible and page.Visible then
                refreshTiles()
                redraw()
            end
        end
    end

    -- 7. CONFIG ---------------------------------------------------------------
    local function buildConfigTab()
        local page = SettingsPage

        addSection(page, "Profile (Per Game)")
        addToggle(page, "Auto-Save Profile", "One profile per game, loaded automatically", function()
            return Config.UI.AutoSaveConfig
        end, function(v)
            Config.UI.AutoSaveConfig = v
            if v then
                ConfigStore.saveNow()
            end
        end)
        do
            local row = createRow(page, 46, false)
            local profileLbl = label(row, {
                Text = State.ConfigStatusText or "Defaults", Font = Enum.Font.Code, TextSize = 10.5,
                TextColor3 = Palette.Mint, Position = UDim2.new(0, 0, 0.5, -8), Size = UDim2.new(1, -90, 0, 16),
            })
            local saveBtn = actionButton(row, "Save Now", Palette.Accent, {
                AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0),
                Size = UDim2.fromOffset(92, 32),
            })
            table.insert(ConfigStore.StatusListeners, function(txt)
                if profileLbl and profileLbl.Parent then
                    profileLbl.Text = txt
                end
            end)
            bindSafeTap(saveBtn, page, function()
                ConfigStore.saveNow()
                saveBtn.Text = "Saved!"
                task.delay(0.8, function()
                    if not State.Unloaded and saveBtn and saveBtn.Parent then
                        saveBtn.Text = "Save Now"
                    end
                end)
            end)
        end

        addSection(page, "Quick Buttons")
        addToggle(page, "AIM Button", "Floating draggable Aim ON/OFF", function()
            return Config.UI.ShowMobileAimButton
        end, function(v)
            Config.UI.ShowMobileAimButton = v
        end)
        addToggle(page, "TRIGGER Button", "Floating draggable Trigger ON/OFF", function()
            return Config.UI.ShowMobileTriggerButton
        end, function(v)
            Config.UI.ShowMobileTriggerButton = v
        end)
        addToggle(page, "ESP Button", "Floating draggable ESP ON/OFF", function()
            return Config.UI.ShowMobileEspButton
        end, function(v)
            Config.UI.ShowMobileEspButton = v
        end)

        addSection(page, "Detection & Engine", true)
        addSelector(page, "Team Check Mode", {
            "Auto", { Value = "Team Property", Label = "Team" }, { Value = "TeamColor", Label = "Color" },
            { Value = "Custom Tags", Label = "Tags" }, "Off",
        }, function()
            return Config.Resolver.TeamCheckMode
        end, function(v)
            Config.Resolver.TeamCheckMode = v
        end, true)
        if DrawingSupported then
            addSelector(page, "ESP Render Engine", { "ScreenGui", "Drawing" }, function()
                return Config.ESP.RenderEngine
            end, function(v)
                Config.ESP.RenderEngine = v
            end)
        end
        addToggle(page, "Workspace Container Scan", "Finds custom player folders", function()
            return Config.Resolver.CustomContainerScan
        end, function(v)
            Config.Resolver.CustomContainerScan = v
            ScheduleReload("CustomContainerScanToggle", false)
        end)
        addToggle(page, "Ignore Glass & Water", "Wall check sees through glass and water", function()
            return Config.ESP.IgnoreGlassWater
        end, function(v)
            Config.ESP.IgnoreGlassWater = v
        end)

        addSection(page, "System")
        local row = createRow(page, 52, false)
        new("UIGridLayout", {
            CellSize = UDim2.new(1 / 3, -6, 0, 36), CellPadding = UDim2.fromOffset(8, 0),
            HorizontalAlignment = Enum.HorizontalAlignment.Center,
            VerticalAlignment = Enum.VerticalAlignment.Center, SortOrder = Enum.SortOrder.LayoutOrder,
        }, row)
        ForceReloadBtn = actionButton(row, "Reload All", Palette.Accent, { LayoutOrder = 1, TextSize = 11 })
        ResetBtn = actionButton(row, "Reset", Palette.Soft, { LayoutOrder = 2, TextSize = 11, BackgroundTransparency = 0.3 })
        UnloadBtn = actionButton(row, "Unload", Palette.Danger, { LayoutOrder = 3, TextSize = 11 })
    end
    buildAimTab()
    buildTriggerTab()
    buildEspTab()
    buildMoveTab()
    buildColorsTab()
    buildFpsTab()
    buildTelemetryTab()
    buildConfigTab()
    finalizeSections()

    -- ========================================================================
    -- [SECTION 12] FLOATING PILLS, VIM POINTER, PANEL TOGGLE & CLEAN UNLOAD
    -- ========================================================================
    local pillStack = 0
    local function makePill(name, text, width)
        local pill = button(MainGui, {
            Name = name,
            AnchorPoint = Vector2.new(0, 0.5),
            Position = UDim2.new(0, 12, 0.22, pillStack * 44),
            Size = UDim2.fromOffset(width + 22, 38),
            BackgroundColor3 = Palette.Card,
            BackgroundTransparency = 0,
            Font = Enum.Font.GothamBold,
            TextSize = 11,
            TextColor3 = Palette.Muted,
            Text = text,
            Active = true,
            Visible = false,
            ZIndex = 20,
        })
        new("UIPadding", { PaddingLeft = UDim.new(0, 22), PaddingRight = UDim.new(0, 8) }, pill)
        local dot = new("Frame", {
            AnchorPoint = Vector2.new(0, 0.5),
            Position = UDim2.new(0, -15, 0.5, 0),
            Size = UDim2.fromOffset(8, 8),
            BackgroundColor3 = Palette.Muted,
            BorderSizePixel = 0,
            ZIndex = 21,
        }, pill)
        corner(dot, -1)
        pillStack = pillStack + 1
        corner(pill, -1)
        pressFx(pill, 0.96)
        return pill, stroke(pill, Palette.Border, 0, 1)
    end

    local MenuPill, MenuStroke = makePill("TEAM_AKI_MenuButton", "TEAM AKI", 82)
    local AimPill, AimStroke = makePill("TEAM_AKI_AimButton", "AIM OFF", 82)
    local TriggerPill, TriggerStroke = makePill("TEAM_AKI_TriggerButton", "TRIGGER OFF", 96)
    local EspPill, EspStroke = makePill("TEAM_AKI_EspButton", "ESP ON", 78)
    MenuPill.TextColor3 = Palette.Text

    local function stylePill(pill, pillStroke, on, color, onText, offText)
        pill.Text = on and onText or offText
        pill.TextColor3 = on and color or Palette.Muted
        pill.BackgroundColor3 = on and Palette.AuraTint or Palette.Card
        pillStroke.Color = on and color or Palette.Border
        pillStroke.Transparency = on and 0.2 or 0
        local dot = pill:FindFirstChildOfClass("Frame")
        if dot then
            dot.BackgroundColor3 = on and color or Palette.Muted
        end
    end

    UI.syncPills = function()
        local ready = not UI.LoaderGui
        Config.UI.MobileAimLocked = Config.Aimbot.Enabled
        Config.UI.MobileTriggerLocked = Config.TriggerBot.Enabled
        MenuPill.Visible = ready
        AimPill.Visible = ready and Config.UI.ShowMobileAimButton
        TriggerPill.Visible = ready and Config.UI.ShowMobileTriggerButton
        EspPill.Visible = ready and Config.UI.ShowMobileEspButton
        MenuStroke.Color = Config.UI.Visible and Palette.Accent or Palette.Border
        MenuStroke.Transparency = Config.UI.Visible and 0.15 or 0
        MenuPill.BackgroundColor3 = Config.UI.Visible and Palette.AuraTint or Palette.Card
        local menuDot = MenuPill:FindFirstChildOfClass("Frame")
        if menuDot then
            menuDot.BackgroundColor3 = Config.UI.Visible and Palette.Accent or Palette.Muted
        end
        stylePill(AimPill, AimStroke, Config.Aimbot.Enabled, Palette.Mint, "AIM ON", "AIM OFF")
        stylePill(TriggerPill, TriggerStroke, Config.TriggerBot.Enabled, Palette.Amber, "TRIGGER ON", "TRIGGER OFF")
        stylePill(EspPill, EspStroke, Config.ESP.Enabled, Palette.Accent, "ESP ON", "ESP OFF")
    end

    -- Drag a pill anywhere; a short press without movement counts as a tap
    local function makeDraggablePill(btn, onTap)
        local activeInput, dragStart, startPos = nil, nil, nil
        local movedDist = 0
        local handler = {}

        local function resetDrag()
            activeInput, dragStart, startPos = nil, nil, nil
            Hub.stop(handler)
            InputGuard.endDrag(btn)
        end

        handler.changed = function(input)
            if not activeInput or not dragStart or not startPos then
                Hub.stop(handler)
                return
            end
            if not btn.Visible then
                resetDrag()
                return
            end
            if not InputGuard.isOwner(btn, input) then
                if not InputGuard.isActiveState(activeInput.UserInputState) then
                    resetDrag()
                end
                return
            end
            local scale = math.max(RootScale.Scale, 0.5)
            local delta = (input.Position - dragStart) / scale
            if delta.Magnitude > movedDist then
                movedDist = delta.Magnitude
            end
            if movedDist > 6 then
                local nextX = startPos.X.Offset + delta.X
                local nextY = startPos.Y.Offset + delta.Y
                local cam = Workspace.CurrentCamera
                if cam then
                    local vp = cam.ViewportSize / scale
                    local w, h = btn.Size.X.Offset, btn.Size.Y.Offset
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
                btn.Position = UDim2.new(startPos.X.Scale, nextX, startPos.Y.Scale, nextY)
            end
        end

        handler.ended = function(input)
            if not activeInput then
                return
            end
            if input == activeInput or not InputGuard.isActiveState(activeInput.UserInputState) then
                local wasTap = (input == activeInput) and (movedDist <= 7) and btn.Visible
                resetDrag()
                if wasTap then
                    onTap()
                end
            end
        end

        btn.InputBegan:Connect(function(input)
            if activeInput or not btn.Visible or not isPress(input) then
                return
            end
            if not InputGuard.isPointInGui(btn, input.Position, 6) then
                return
            end
            if InputGuard.beginDrag(btn, input) then
                activeInput = input
                movedDist = 0
                dragStart = input.Position
                startPos = btn.Position
                Hub.start(handler)
            end
        end)

        addConnection(btn:GetPropertyChangedSignal("Visible"):Connect(function()
            if not btn.Visible and activeInput then
                resetDrag()
            end
        end))
    end

    -- Floating VirtualInputManager reticle (lives in the overlay; passes touches through when locked)
    do
        local pointer = new("Frame", {
            Name = "TEAM_AKI_VimPointer",
            AnchorPoint = Vector2.new(0.5, 0.5),
            Size = UDim2.fromOffset(46, 46),
            Position = UDim2.fromScale(Config.TriggerBot.PointerScaleX, Config.TriggerBot.PointerScaleY),
            BackgroundColor3 = Palette.Base,
            BackgroundTransparency = 0.62,
            BorderSizePixel = 0,
            Active = false,
            Visible = false,
            ZIndex = 12,
        }, OverlayGui)
        corner(pointer, -1)
        local ring = stroke(pointer, Palette.Mint, 0.22, 2)
        local dot = new("Frame", {
            AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
            Size = UDim2.fromOffset(8, 8), BackgroundColor3 = Palette.Mint,
            BorderSizePixel = 0, Active = false, ZIndex = 13,
        }, pointer)
        corner(dot, -1)
        local tag = label(pointer, {
            Font = Enum.Font.GothamBold, TextSize = 9, TextColor3 = Palette.Mint,
            TextXAlignment = Enum.TextXAlignment.Center, BackgroundColor3 = Palette.Base,
            BackgroundTransparency = 0.44, AnchorPoint = Vector2.new(0.5, 0),
            Position = UDim2.new(0.5, 0, 1, 4), Size = UDim2.fromOffset(84, 15),
            TextStrokeTransparency = 0.35, Active = false, ZIndex = 13,
        })
        corner(tag, -1)

        UI.syncVimPointer = function()
            local isVim = (Config.TriggerBot.Mode == "VirtualInputManager")
            local unlocked = not Config.TriggerBot.PointerLocked
            pointer.Visible = (not UI.LoaderGui) and isVim and (Config.TriggerBot.Enabled or unlocked)
            pointer.Position = UDim2.fromScale(Config.TriggerBot.PointerScaleX, Config.TriggerBot.PointerScaleY)
            -- Active = false lets finger touches reach the real game button underneath
            pointer.Active = unlocked and isVim
            pointer.BackgroundTransparency = unlocked and 0.38 or 0.72
            ring.Color = unlocked and Palette.Amber or Palette.Mint
            ring.Transparency = unlocked and 0.12 or 0.34
            dot.BackgroundColor3 = unlocked and Palette.Amber or Palette.Mint
            tag.Text = unlocked and "DRAG TO BUTTON" or "VIM LOCKED"
            tag.TextColor3 = unlocked and Palette.Amber or Palette.Mint
        end

        local dragInput = nil
        local handler = {}

        local function clearPointerDrag(shouldSave)
            local hadDrag = (dragInput ~= nil)
            dragInput = nil
            Hub.stop(handler)
            InputGuard.endDrag(pointer)
            if shouldSave and hadDrag then
                pcall(UI.refreshTriggerControls)
                ConfigStore.scheduleSave()
            end
        end

        handler.changed = function(input)
            if not dragInput then
                Hub.stop(handler)
                return
            end
            if Config.TriggerBot.PointerLocked or not pointer.Visible then
                clearPointerDrag(false)
                return
            end
            if not InputGuard.isOwner(pointer, input) then
                if not InputGuard.isActiveState(dragInput.UserInputState) then
                    clearPointerDrag(true)
                end
                return
            end
            local cam = State.Camera or Workspace.CurrentCamera
            local vp = (cam and cam.ViewportSize) or Vector2.new(1280, 720)
            if vp.X > 0 and vp.Y > 0 then
                Config.TriggerBot.PointerScaleX = math.clamp(input.Position.X / vp.X, 0.04, 0.96)
                Config.TriggerBot.PointerScaleY = math.clamp(input.Position.Y / vp.Y, 0.06, 0.94)
                pointer.Position = UDim2.fromScale(Config.TriggerBot.PointerScaleX, Config.TriggerBot.PointerScaleY)
            end
        end

        handler.ended = function(input)
            if dragInput and (input == dragInput or not InputGuard.isActiveState(dragInput.UserInputState)) then
                clearPointerDrag(true)
            end
        end

        pointer.InputBegan:Connect(function(input)
            if Config.TriggerBot.PointerLocked or not pointer.Visible or dragInput or not isPress(input) then
                return
            end
            if not InputGuard.isPointInGui(pointer, input.Position, 8) then
                return
            end
            if InputGuard.beginDrag(pointer, input) then
                dragInput = input
                Hub.start(handler)
            end
        end)

        addConnection(pointer:GetPropertyChangedSignal("Visible"):Connect(function()
            if not pointer.Visible and dragInput then
                clearPointerDrag(false)
            end
        end))
    end

    -- ------------------------------------------------------------------------
    -- Panel show / hide
    -- ------------------------------------------------------------------------
    local function setPanelVisible(visible)
        Config.UI.Visible = visible
        if visible then
            MainCard.Visible = true
            MainCard.Size = UDim2.fromOffset(BASE_W - 20, BASE_H - 20)
            MainCard.BackgroundTransparency = 0.45
            tween(MainCard, 0.24, {
                Size = UDim2.fromOffset(BASE_W, BASE_H),
                BackgroundTransparency = 0,
            })
            if Config.UI.ActiveTab == "Telemetry" then
                pcall(UI.onTelemetryVisible)
            end
            local page = TabPages[Config.UI.ActiveTab]
            if page and pageInfo(page).dirty then
                runPageSyncs(page)
            end
        else
            local tw = tween(MainCard, 0.16, {
                Size = UDim2.fromOffset(BASE_W - 20, BASE_H - 20),
                BackgroundTransparency = 0.7,
            })
            local doneConn
            doneConn = tw.Completed:Connect(function()
                if doneConn then
                    doneConn:Disconnect()
                end
                if not Config.UI.Visible then
                    MainCard.Visible = false
                end
            end)
        end
        pcall(UI.syncPills)
    end

    makeDraggablePill(MenuPill, function()
        setPanelVisible(not Config.UI.Visible)
    end)

    makeDraggablePill(AimPill, function()
        local nextState = not Config.Aimbot.Enabled
        Config.Aimbot.Enabled = nextState
        Config.UI.MobileAimLocked = nextState
        if nextState and Config.Aimbot.ActivationMode == "Hold" then
            Config.Aimbot.ActivationMode = "GUI Toggle"
        end
        UI.syncAll()
        SyncDependentSettings(false)
    end)

    makeDraggablePill(TriggerPill, function()
        local nextState = not Config.TriggerBot.Enabled
        Config.TriggerBot.Enabled = nextState
        Config.UI.MobileTriggerLocked = nextState
        if nextState and (Config.TriggerBot.Mode == "firesignal" or Config.TriggerBot.Mode == "Tool:Activate()") then
            task.defer(TriggerEngine.rescanAll)
        end
        UI.syncAll()
        SyncDependentSettings(false)
    end)

    makeDraggablePill(EspPill, function()
        Config.ESP.Enabled = not Config.ESP.Enabled
        UI.syncAll()
        SyncDependentSettings(false)
    end)

    if UI.MinimizeBtn then
        bindSafeTap(UI.MinimizeBtn, nil, function()
            setPanelVisible(false)
        end)
    end

    addConnection(UserInputService.InputBegan:Connect(function(input, gameProcessed)
        if not gameProcessed and input.KeyCode == Enum.KeyCode.RightShift then
            setPanelVisible(not Config.UI.Visible)
        end
    end))

    local function flashButton(btn, doneText, idleText)
        btn.Text = doneText
        task.delay(0.8, function()
            if not State.Unloaded and btn and btn.Parent then
                btn.Text = idleText
            end
        end)
    end

    bindSafeTap(ForceReloadBtn, SettingsPage, function()
        ReloadAllSystems("ManualButton", true)
        flashButton(ForceReloadBtn, "Done!", "Reload All")
    end)

    bindSafeTap(ResetBtn, SettingsPage, function()
        for _, secName in ipairs({ "Aimbot", "TriggerBot", "ESP", "Utilities", "Resolver", "Performance", "Colors" }) do
            for k, v in pairs(DefaultConfig[secName]) do
                if typeof(v) == "table" then
                    Config[secName][k] = {}
                else
                    Config[secName][k] = v
                end
            end
        end
        FpsBoost.syncAll()
        UtilitiesEngine.syncAll()
        Config.UI.ShowMobileAimButton = true
        Config.UI.MobileAimLocked = false
        Config.UI.ShowMobileTriggerButton = true
        Config.UI.MobileTriggerLocked = false
        Config.UI.ShowMobileEspButton = false
        Config.UI.AutoSaveConfig = true
        UI.syncAll()
        if UI.refreshColorControls then
            UI.refreshColorControls()
        end
        applyThicknessImmediate()
        SyncDependentSettings(true, "ResetDefaults", true)
        ConfigStore.saveNow()
        flashButton(ResetBtn, "Done!", "Reset")
    end)

    local function unloadScript()
        if State.Unloaded then
            return
        end
        State.Unloaded = true
        State.ReloadToken = State.ReloadToken + 1
        pcall(function()
            if VisualHelper.statsLabel then
                VisualHelper.statsLabel:Destroy()
                VisualHelper.statsLabel = nil
            end
            VisualHelper.tclear(VisualHelper.botHints)
            VisualHelper.tclear(VisualHelper.botNeg)
            VisualHelper.tclear(VisualHelper.extHighlights)
        end)
        Config.Utilities.InfiniteJump = false
        Config.Utilities.BunnyHop = false
        releaseTriggerFire()
        pcall(InputGuard.forceReleaseAll)

        pcall(UtilitiesEngine.applyFullbright, false)
        pcall(UtilitiesEngine.applyNoclip, false)
        pcall(UtilitiesEngine.applySpeedBoost, false)
        pcall(UtilitiesEngine.applyJumpHeight, false)
        pcall(UtilitiesEngine.applyBunnyHop, false)
        pcall(UtilitiesEngine.applyTPBlind, false)
        pcall(UtilitiesEngine.applyGodMode, false)
        pcall(FpsBoost.shutdown)
        Telemetry.Listeners = {}

        pcall(function()
            RunService:UnbindFromRenderStep(RENDER_STEP_NAME)
        end)
        if globalEnv.TEAM_AKI_RENDER_NAME == RENDER_STEP_NAME then
            globalEnv.TEAM_AKI_RENDER_NAME = nil
        end

        clearLocalCharacterState()

        for _, conn in ipairs(State.Connections) do
            pcall(function()
                conn:Disconnect()
            end)
        end
        clearTable(State.Connections)
        clearTable(Hub.list)

        local trackedCopy = {}
        for targetKey in pairs(Registry) do
            table.insert(trackedCopy, targetKey)
        end
        for _, targetKey in ipairs(trackedCopy) do
            destroyPlayerEntry(targetKey)
        end
        clearTable(Registry)

        safeDestroyDrawing(DrawingFOV)
        DrawingFOV = nil

        if UI.LoaderGui then
            pcall(function()
                UI.LoaderGui:Destroy()
            end)
            UI.LoaderGui = nil
        end

        pcall(function()
            HighlightContainer:Destroy()
        end)
        pcall(function()
            OverlayGui:Destroy()
        end)
        pcall(function()
            MainGui:Destroy()
        end)

        if globalEnv.TEAM_AKI_UNLOAD == unloadScript then
            globalEnv.TEAM_AKI_UNLOAD = nil
        end
    end

    globalEnv.TEAM_AKI_UNLOAD = unloadScript

    if UI.UnloadHeaderBtn then
        bindSafeTap(UI.UnloadHeaderBtn, nil, unloadScript)
    end
    bindSafeTap(UnloadBtn, SettingsPage, unloadScript)

    UI.runStartupLoader(function()
        UI.syncPills()
        UI.syncVimPointer()
        setPanelVisible(true)
    end)
end

buildTeamAkiUI()
