-- ROCHESS LOADER
-- Uses Roblox Universe ID (game.GameId).

local ROCHESS_ID = 10773907070

if not game:IsLoaded() then
	game.Loaded:Wait()
end

if game.GameId == 0 then
	for _ = 1, 20 do
		if game.GameId ~= 0 then
			break
		end
		task.wait(0.1)
	end
end

if game.GameId ~= ROCHESS_ID and game.PlaceId ~= ROCHESS_ID then
	warn(string.format("[TEAM AKI - Rochess] Unsupported game (GameId=%s, PlaceId=%s). No script was loaded.", tostring(game.GameId), tostring(game.PlaceId)))
	return
end

local function scriptFunction(...)
--[[
================================================================================
  [1] SCRIPT ANALYSIS & REWORK NOTES — TEAM AKI ROCHESS MOVE-ASSIST
================================================================================
  Verified Core Analysis (from working Rochess reference script):
  1. Dual-Engine Architecture (Local Vortex + Remote Stockfish):
     - Supports instant switching between Local VortexBot (1200-2800 ELO) and the
       Stockfish REST API at https://host-g5u3.go.altare.global (GET /health
       diagnostic, POST /analyze). The API always runs at maximum strength, so only
       depth (1-50) and think time (50 ms - 50 s) are sent; there is no rating control.
     - Computes validated 6-field FEN strings (both kings + valid turn) from
       session.startFen + session.ucis, debounces board updates, checks every reply
       against the position that was sent, and guards async callbacks with
       activeThinkTicket and composite position keys.
  2. Synchronized 2D Arrow & Square Box Architecture:
     - Auto Move plays the move through the board's own input handling (touch only,
       never the mouse), with a measured touch-tap fallback. Move timing follows the
       Minimum/Maximum Delay sliders (0.1 s - 10.0 s, counted from the start of your turn).
     - Uses custom SleekChevronArrow (origin dot, halo-stroked shaft, and fused
       chevron tip) layered cleanly over FromBox2D/ToBox2D on verified 2D boards,
       avoiding Rochess native setArrow overlap/mismatch; falls back cleanly to
       App.board:setArrow + 3D SelectionBox on 3D boards.
  3. Dual Color System, Tabbed Settings & Responsive Scaling:
     - Dynamic Island separates Controls (visuals & overlays) from Settings
       (Engine Switcher, Vortex Bot Rating, Stockfish Depth/Think Time)
       with responsive viewport sizing, auto-height tabs, and slot-keyed
       non-snapping Matte Veil crossfade transitions.
  4. Zero-Waste Runtime Optimization & Compiler Safety:
     - Dirty-checked RenderStepped loops skip idle board/drag frames completely,
       lazy tap listeners unhook on release, active tweens cancel cleanly per slot,
       and modular builders stay under 100 live locals (<200 Luau limit).
================================================================================
]]

--// ============================================================================
--// [2] SERVICES, CLEANUP & CONFIGURATION / AUTO-SAVE
--// ============================================================================

local _cloneref = (typeof(cloneref) == "function" and cloneref) or function(obj)
	return obj
end

local Services = setmetatable({}, {
	__index = function(self, serviceName)
		local ok, service = pcall(function()
			return _cloneref(game:GetService(serviceName))
		end)
		if ok and service then
			rawset(self, serviceName, service)
			return service
		end
		return nil
	end,
})

local Players = Services.Players
local ReplicatedStorage = Services.ReplicatedStorage
local TweenService = Services.TweenService
local UserInputService = Services.UserInputService
local RunService = Services.RunService
local HttpService = Services.HttpService
local GuiService = Services.GuiService
local CoreGui = Services.CoreGui

local LocalPlayer = Players.LocalPlayer
while not LocalPlayer do
	Players.PlayerAdded:Wait()
	LocalPlayer = Players.LocalPlayer
end

-- Re-execution cleanup registry
local GlobalEnv = (typeof(getgenv) == "function" and getgenv()) or _G
local CLEANUP_KEY = "__TEAM_AKI_ROCHESS_CLEANUP"
if typeof(GlobalEnv[CLEANUP_KEY]) == "function" then
	pcall(GlobalEnv[CLEANUP_KEY])
end

-- Safely resolve Rochess modules (loaded asynchronously after UI mounts so UI always appears immediately)
local App = nil
local VortexBot = nil
local BoardHelper = nil

local function requireModule(parent, ...)
	local current = parent
	local pathParts = { ... }
	for _, childName in ipairs(pathParts) do
		if not current then
			return nil, "Missing parent before " .. tostring(childName)
		end
		current = current:WaitForChild(childName, 3)
	end
	if not current then
		return nil, "Timed out waiting for " .. table.concat(pathParts, ".")
	end
	local ok, modOrErr = pcall(require, current)
	if not ok then
		return nil, "require(" .. table.concat(pathParts, ".") .. ") error: " .. tostring(modOrErr)
	end
	return modOrErr, nil
end

local function ensureRochessModules()
	if App and VortexBot and BoardHelper then
		return true, nil
	end
	local appMod, appErr = requireModule(ReplicatedStorage, "ChessClient", "App")
	local botMod, botErr = requireModule(ReplicatedStorage, "Chess", "VortexBot")
	local engMod, engErr = requireModule(ReplicatedStorage, "Chess", "Engine")
	if appMod and botMod and engMod then
		App = appMod
		VortexBot = botMod
		BoardHelper = engMod
		return true, nil
	end
	return false, string.format("%s | %s | %s", tostring(appErr or "ok"), tostring(botErr or "ok"), tostring(engErr or "ok"))
end

-- Shared runtime state & callbacks
local Runtime = {
	Connections = {},
	IsDestroyed = false,
	activeDragInput = nil,
	activeScrollBody = nil,
	lastDragEndedAt = 0,
	lastScrollAt = 0,
	onSettingsVisualChanged = function(_instant) end,
	onEngineRatingChanged = function() end,
	onEngineConfigChanged = function() end,
	onMoveHelperToggled = function() end,
	onMoveHelperGuiToggled = function() end,
	onAutoMoveToggled = function() end,
	invalidateAutoMove = function() end,
	setFloatingStatus = function() end,
	checkStockfishHealth = function(_cb) end,
	cleanupVisuals = function() end,
}

local function trackConnection(conn)
	if conn then
		Runtime.Connections[conn] = true
	end
	return conn
end

local function untrackConnection(conn)
	if conn then
		Runtime.Connections[conn] = nil
		pcall(function()
			conn:Disconnect()
		end)
	end
	return nil
end

-- Executor File API detection for Auto-Save
local HasFileSystem = (typeof(writefile) == "function")
	and (typeof(readfile) == "function")
	and (typeof(isfile) == "function")

local CONFIG_FOLDER = "TeamAki_Rochess"
local CONFIG_PATH = CONFIG_FOLDER .. "/settings.json"
local LEGACY_FLAT_PATH = "TeamAki_Rochess_Settings.json"

local function resolveConfigPath()
	if not HasFileSystem then
		return nil
	end
	if typeof(isfolder) == "function" and typeof(makefolder) == "function" then
		local okFolder, exists = pcall(isfolder, CONFIG_FOLDER)
		if okFolder and not exists then
			pcall(makefolder, CONFIG_FOLDER)
		end
		local okCheck, folderExists = pcall(isfolder, CONFIG_FOLDER)
		if okCheck and folderExists then
			return CONFIG_PATH
		end
	end
	return LEGACY_FLAT_PATH
end

local ActiveConfigPath = resolveConfigPath()

local Config = {
	moveHelper = true,
	moveHelperGui = true,
	autoMove = false,
	autoMoveMinDelayMs = 200,
	autoMoveMaxDelayMs = 600,
	arrowGradient = true,
	arrowHue = 0.975,
	arrowSat = 0.88,
	arrowVal = 0.86,
	arrowTransparency = 0.14,
	arrowEndHue = 0.065,
	arrowEndSat = 0.72,
	arrowEndVal = 0.96,
	arrowEndTransparency = 0.06,
	arrowWeight = "Sleek", -- "Slim" | "Sleek" | "Bold"
	boxGradient = true,
	boxRotateGradient = false,
	boxHue = 0.06,
	boxSat = 0.62,
	boxVal = 0.84,
	boxTransparency = 0.20,
	boxEndHue = 0.965,
	boxEndSat = 0.86,
	boxEndVal = 0.88,
	boxEndTransparency = 0.20,
	boxStyle = "Tinted",   -- "Outline" | "Tinted" | "Solid"
	indicatorStyle = "Both", -- "Arrow" | "Boxes" | "Both"
	engineMode = "Vortex",   -- "Vortex" | "Stockfish"
	botRating = 1200,        -- Local Vortex: 2800, 2400, 2100, 1800, 1500, 1200
	stockfishDepth = 50,       -- Stockfish: 1..50
	stockfishMovetime = 1000,  -- Stockfish: 50..50000 ms
	autoSave = true,
	floatingPos = nil,       -- Defaults to bottom-center until dragged
}

local STOCKFISH_HOST = "host-g5u3.go.altare.global"
local STOCKFISH_HTTPS_BASE = "https://" .. STOCKFISH_HOST
local STOCKFISH_HTTP_BASE = "http://" .. STOCKFISH_HOST
local STOCKFISH_MIN_DEPTH = 1
local STOCKFISH_MAX_DEPTH = 50
local STOCKFISH_MIN_MOVETIME = 50
local STOCKFISH_MAX_MOVETIME = 50000
local STOCKFISH_DEBOUNCE_SEC = 0.15
-- Saved depth/think-time values from before the maximum-strength API (1-20 / <=1000 ms)
-- are ignored once, so an old low cap does not silently limit the engine.
local STOCKFISH_SETTINGS_VERSION = 2
local STOCKFISH_DEFAULT_START_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

local VALID_BOT_RATINGS = { 2800, 2400, 2100, 1800, 1500, 1200 }

local function normalizeEngineMode(raw)
	if raw == "Stockfish" then
		return "Stockfish"
	end
	return "Vortex"
end

local function normalizeBotRating(raw)
	if typeof(raw) ~= "number" then
		return 1200
	end
	local clamped = math.clamp(math.round(raw), 1200, 2800)
	local bestRating = 1200
	local bestDiff = math.huge
	for _, r in ipairs(VALID_BOT_RATINGS) do
		local d = math.abs(clamped - r)
		if d < bestDiff then
			bestDiff = d
			bestRating = r
		end
	end
	return bestRating
end

local function normalizeStockfishDepth(raw)
	if typeof(raw) ~= "number" or raw ~= raw then
		return 50
	end
	return math.clamp(math.round(raw), STOCKFISH_MIN_DEPTH, STOCKFISH_MAX_DEPTH)
end

local function normalizeStockfishMovetime(raw)
	if typeof(raw) ~= "number" or raw ~= raw then
		return 1000
	end
	return math.clamp(math.round(raw), STOCKFISH_MIN_MOVETIME, STOCKFISH_MAX_MOVETIME)
end

-- Think-time slider steps (ms), 50 ms up to the API maximum of 50 s.
local THINK_TIME_PRESETS = { 50, 100, 200, 300, 500, 750, 1000, 1500, 2000, 3000, 5000, 7500, 10000, 15000, 20000, 30000, 40000, 50000 }

local function formatThinkTime(ms)
	if ms < 1000 then
		return string.format("%d ms", math.floor(ms + 0.5))
	end
	local seconds = ms / 1000
	if math.abs(seconds - math.floor(seconds + 0.5)) < 0.001 then
		return string.format("%d s", math.floor(seconds + 0.5))
	end
	return string.format("%.1f s", seconds)
end

local function nearestThinkTimeIndex(ms)
	local bestIdx, bestDiff = 1, math.huge
	for i, preset in ipairs(THINK_TIME_PRESETS) do
		local d = math.abs(preset - ms)
		if d < bestDiff then
			bestIdx, bestDiff = i, d
		end
	end
	return bestIdx
end

-- The depth/think time the engine is actually using. Slider drags change Config
-- immediately, but this only follows once the slider has settled, so dragging never
-- fires a burst of long searches at the server.
local function sfSettings()
	local applied = Runtime.sfApplied
	if not applied then
		applied = { depth = Config.stockfishDepth, movetime = Config.stockfishMovetime }
		Runtime.sfApplied = applied
	end
	return applied
end

-- Auto Move delay range: 0.1 s to 10.0 s, stored in milliseconds in 0.1 s steps.
local function normalizeAutoMoveDelay(raw, fallback)
	if typeof(raw) ~= "number" or raw ~= raw then
		return fallback
	end
	return math.clamp(math.floor(raw / 100 + 0.5) * 100, 100, 10000)
end

local function getArrowColor()
	return Color3.fromHSV(
		math.clamp(Config.arrowHue, 0, 1),
		math.clamp(Config.arrowSat, 0, 1),
		math.clamp(Config.arrowVal, 0, 1)
	)
end

local function getArrowEndColor()
	return Color3.fromHSV(
		math.clamp(Config.arrowEndHue, 0, 1),
		math.clamp(Config.arrowEndSat, 0, 1),
		math.clamp(Config.arrowEndVal, 0, 1)
	)
end

local function getBoxColor()
	return Color3.fromHSV(
		math.clamp(Config.boxHue, 0, 1),
		math.clamp(Config.boxSat, 0, 1),
		math.clamp(Config.boxVal, 0, 1)
	)
end

local function getBoxEndColor()
	return Color3.fromHSV(
		math.clamp(Config.boxEndHue, 0, 1),
		math.clamp(Config.boxEndSat, 0, 1),
		math.clamp(Config.boxEndVal, 0, 1)
	)
end

local function saveSettingsImmediate()
	if not HasFileSystem or not ActiveConfigPath then
		return false
	end
	local ok, encoded = pcall(function()
		return HttpService:JSONEncode({
			moveHelper = Config.moveHelper,
			moveHelperGui = Config.moveHelperGui,
			autoMove = Config.autoMove,
			autoMoveMinDelayMs = Config.autoMoveMinDelayMs,
			autoMoveMaxDelayMs = Config.autoMoveMaxDelayMs,
			arrowGradient = Config.arrowGradient,
			arrowHue = Config.arrowHue,
			arrowSat = Config.arrowSat,
			arrowVal = Config.arrowVal,
			arrowTransparency = Config.arrowTransparency,
			arrowEndHue = Config.arrowEndHue,
			arrowEndSat = Config.arrowEndSat,
			arrowEndVal = Config.arrowEndVal,
			arrowEndTransparency = Config.arrowEndTransparency,
			arrowWeight = Config.arrowWeight,
			boxGradient = Config.boxGradient,
			boxRotateGradient = Config.boxRotateGradient,
			boxHue = Config.boxHue,
			boxSat = Config.boxSat,
			boxVal = Config.boxVal,
			boxTransparency = Config.boxTransparency,
			boxEndHue = Config.boxEndHue,
			boxEndSat = Config.boxEndSat,
			boxEndVal = Config.boxEndVal,
			boxEndTransparency = Config.boxEndTransparency,
			boxStyle = Config.boxStyle,
			indicatorStyle = Config.indicatorStyle,
			engineMode = Config.engineMode,
			botRating = Config.botRating,
			stockfishDepth = Config.stockfishDepth,
			stockfishMovetime = Config.stockfishMovetime,
			settingsVersion = STOCKFISH_SETTINGS_VERSION,
			autoSave = Config.autoSave,
			floatingPos = Config.floatingPos,
		})
	end)
	if not ok or not encoded then
		return false
	end
	local writeOk = pcall(writefile, ActiveConfigPath, encoded)
	return writeOk
end

local saveDebounceToken = 0
local function scheduleAutoSave(force)
	if not Config.autoSave and not force then
		return
	end
	if not HasFileSystem or not ActiveConfigPath then
		return
	end
	saveDebounceToken += 1
	local myToken = saveDebounceToken
	task.delay(0.18, function()
		if Runtime.IsDestroyed or myToken ~= saveDebounceToken then
			return
		end
		if Config.autoSave or force then
			saveSettingsImmediate()
		end
	end)
end

local function loadSettings()
	if not HasFileSystem or not ActiveConfigPath then
		return
	end
	local okExists, exists = pcall(isfile, ActiveConfigPath)
	if not okExists or not exists then
		return
	end
	local okRead, raw = pcall(readfile, ActiveConfigPath)
	if not okRead or typeof(raw) ~= "string" or raw == "" then
		return
	end
	local okDecode, data = pcall(function()
		return HttpService:JSONDecode(raw)
	end)
	if not okDecode or typeof(data) ~= "table" then
		return
	end

	if typeof(data.autoSave) == "boolean" then
		Config.autoSave = data.autoSave
	end
	if not Config.autoSave then
		return
	end

	if typeof(data.moveHelper) == "boolean" then
		Config.moveHelper = data.moveHelper
	end
	if typeof(data.moveHelperGui) == "boolean" then
		Config.moveHelperGui = data.moveHelperGui
	end
	if typeof(data.autoMove) == "boolean" then
		Config.autoMove = data.autoMove
	end
	if typeof(data.autoMoveMinDelayMs) == "number" then
		Config.autoMoveMinDelayMs = normalizeAutoMoveDelay(data.autoMoveMinDelayMs, Config.autoMoveMinDelayMs)
	end
	if typeof(data.autoMoveMaxDelayMs) == "number" then
		Config.autoMoveMaxDelayMs = normalizeAutoMoveDelay(data.autoMoveMaxDelayMs, Config.autoMoveMaxDelayMs)
	end
	if Config.autoMoveMinDelayMs > Config.autoMoveMaxDelayMs then
		Config.autoMoveMaxDelayMs = Config.autoMoveMinDelayMs
	end
	if typeof(data.arrowGradient) == "boolean" then
		Config.arrowGradient = data.arrowGradient
	end
	if typeof(data.boxGradient) == "boolean" then
		Config.boxGradient = data.boxGradient
	end
	if typeof(data.boxRotateGradient) == "boolean" then
		Config.boxRotateGradient = data.boxRotateGradient
	end

	-- Arrow start/end gradient color (with backward compatibility for legacy single saves)
	if typeof(data.arrowHue) == "number" then
		Config.arrowHue = math.clamp(data.arrowHue, 0, 1)
	elseif typeof(data.hue) == "number" then
		Config.arrowHue = math.clamp(data.hue, 0, 1)
	end
	if typeof(data.arrowSat) == "number" then
		Config.arrowSat = math.clamp(data.arrowSat, 0, 1)
	elseif typeof(data.sat) == "number" then
		Config.arrowSat = math.clamp(data.sat, 0, 1)
	end
	if typeof(data.arrowVal) == "number" then
		Config.arrowVal = math.clamp(data.arrowVal, 0, 1)
	elseif typeof(data.val) == "number" then
		Config.arrowVal = math.clamp(data.val, 0, 1)
	end
	if typeof(data.arrowTransparency) == "number" then
		Config.arrowTransparency = math.clamp(data.arrowTransparency, 0, 1)
	elseif typeof(data.transparency) == "number" then
		Config.arrowTransparency = math.clamp(data.transparency, 0, 1)
	end
	if typeof(data.arrowEndHue) == "number" then
		Config.arrowEndHue = math.clamp(data.arrowEndHue, 0, 1)
	end
	if typeof(data.arrowEndSat) == "number" then
		Config.arrowEndSat = math.clamp(data.arrowEndSat, 0, 1)
	end
	if typeof(data.arrowEndVal) == "number" then
		Config.arrowEndVal = math.clamp(data.arrowEndVal, 0, 1)
	end
	if typeof(data.arrowEndTransparency) == "number" then
		Config.arrowEndTransparency = math.clamp(data.arrowEndTransparency, 0, 1)
	end
	if data.arrowWeight == "Slim" or data.arrowWeight == "Sleek" or data.arrowWeight == "Bold" then
		Config.arrowWeight = data.arrowWeight
	end

	-- Box start/end gradient color & fill style
	if typeof(data.boxHue) == "number" then
		Config.boxHue = math.clamp(data.boxHue, 0, 1)
	end
	if typeof(data.boxSat) == "number" then
		Config.boxSat = math.clamp(data.boxSat, 0, 1)
	end
	if typeof(data.boxVal) == "number" then
		Config.boxVal = math.clamp(data.boxVal, 0, 1)
	end
	if typeof(data.boxTransparency) == "number" then
		Config.boxTransparency = math.clamp(data.boxTransparency, 0, 1)
	end
	if typeof(data.boxEndHue) == "number" then
		Config.boxEndHue = math.clamp(data.boxEndHue, 0, 1)
	end
	if typeof(data.boxEndSat) == "number" then
		Config.boxEndSat = math.clamp(data.boxEndSat, 0, 1)
	end
	if typeof(data.boxEndVal) == "number" then
		Config.boxEndVal = math.clamp(data.boxEndVal, 0, 1)
	end
	if typeof(data.boxEndTransparency) == "number" then
		Config.boxEndTransparency = math.clamp(data.boxEndTransparency, 0, 1)
	end
	if data.boxStyle == "Outline" or data.boxStyle == "Tinted" or data.boxStyle == "Solid" then
		Config.boxStyle = data.boxStyle
	end

	if typeof(data.botRating) == "number" then
		Config.botRating = normalizeBotRating(data.botRating)
	end
	if data.engineMode == "Vortex" or data.engineMode == "Stockfish" then
		Config.engineMode = normalizeEngineMode(data.engineMode)
	end
	if data.settingsVersion == STOCKFISH_SETTINGS_VERSION then
		if typeof(data.stockfishDepth) == "number" then
			Config.stockfishDepth = normalizeStockfishDepth(data.stockfishDepth)
		end
		if typeof(data.stockfishMovetime) == "number" then
			Config.stockfishMovetime = normalizeStockfishMovetime(data.stockfishMovetime)
		end
	end
	if data.indicatorStyle == "Arrow" or data.indicatorStyle == "Boxes" or data.indicatorStyle == "Both" then
		Config.indicatorStyle = data.indicatorStyle
	end
	if typeof(data.floatingPos) == "table" then
		local fp = data.floatingPos
		if typeof(fp.xOffset) == "number" and typeof(fp.yOffset) == "number" then
			Config.floatingPos = {
				xScale = typeof(fp.xScale) == "number" and fp.xScale or 0,
				xOffset = fp.xOffset,
				yScale = typeof(fp.yScale) == "number" and fp.yScale or 0,
				yOffset = fp.yOffset,
			}
		end
	end
end

loadSettings()

--// ============================================================================
--// [3] UI THEME, HELPERS & DYNAMIC ISLAND CONFIGURATION PANEL
--// ============================================================================

local Theme = {
	AmoledBlack    = Color3.fromRGB(5, 5, 5),     -- #050505
	MatteBlack     = Color3.fromRGB(9, 9, 11),    -- #09090B
	CardBg         = Color3.fromRGB(11, 11, 14),  -- #0B0B0E
	CardBorder     = Color3.fromRGB(34, 34, 40),  -- #222228
	CardHover      = Color3.fromRGB(74, 23, 33),  -- #4A1721
	IslandBorder   = Color3.fromRGB(68, 21, 30),  -- #44151E
	HeaderDivider  = Color3.fromRGB(37, 18, 23),  -- #251217
	CloseBg        = Color3.fromRGB(18, 18, 22),  -- #121216
	CloseBorder    = Color3.fromRGB(56, 24, 31),  -- #38181F
	FloatHeaderBg  = Color3.fromRGB(17, 17, 21),  -- #111115
	FloatBorder    = Color3.fromRGB(62, 23, 32),  -- #3E1720
	BadgeOffBg     = Color3.fromRGB(22, 20, 24),  -- #161418
	BadgeOffBorder = Color3.fromRGB(46, 46, 54),  -- #2E2E36
	BorderMuted    = Color3.fromRGB(50, 50, 58),  -- #32323A
	SvBorder       = Color3.fromRGB(44, 44, 52),  -- #2C2C34
	MaroonDark     = Color3.fromRGB(68, 9, 20),   -- #440914
	BloodRed       = Color3.fromRGB(168, 18, 40), -- #A81228
	BloodMid       = Color3.fromRGB(200, 27, 52), -- #C81B34
	BloodBright    = Color3.fromRGB(214, 34, 60), -- #D6223C
	SubtitleCoral  = Color3.fromRGB(224, 74, 94), -- #E04A5E
	Champagne      = Color3.fromRGB(212, 163, 115), -- #D4A373
	TextPrimary    = Color3.fromRGB(244, 244, 246), -- #F4F4F6
	TextMuted      = Color3.fromRGB(158, 158, 168), -- #9E9EA8
}

local Tweens = {
	QUINT_OUT  = TweenInfo.new(0.34, Enum.EasingStyle.Quint, Enum.EasingDirection.Out),
	QUINT_FAST = TweenInfo.new(0.24, Enum.EasingStyle.Quint, Enum.EasingDirection.Out),
	QUART_OUT  = TweenInfo.new(0.20, Enum.EasingStyle.Quart, Enum.EasingDirection.Out),
	QUART_FAST = TweenInfo.new(0.14, Enum.EasingStyle.Quart, Enum.EasingDirection.Out),
}

local UIHelpers = {}
local activeTweenSlots = setmetatable({}, { __mode = "k" })

function UIHelpers.cancelTween(instance, slotKey)
	if not instance or not slotKey then
		return
	end
	local slots = activeTweenSlots[instance]
	if slots and slots[slotKey] then
		local tw = slots[slotKey]
		slots[slotKey] = nil
		pcall(function()
			tw:Cancel()
		end)
	end
end

function UIHelpers.tween(instance, info, props, slotKey)
	if not instance or not instance.Parent then
		return nil
	end
	if slotKey then
		UIHelpers.cancelTween(instance, slotKey)
	end
	local tw = TweenService:Create(instance, info, props)
	if slotKey then
		local slots = activeTweenSlots[instance]
		if not slots then
			slots = {}
			activeTweenSlots[instance] = slots
		end
		slots[slotKey] = tw
		tw.Completed:Connect(function()
			if slots[slotKey] == tw then
				slots[slotKey] = nil
			end
		end)
	end
	tw:Play()
	return tw
end

function UIHelpers.addCorner(parent, radius)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = radius or UDim.new(0, 12)
	corner.Parent = parent
	return corner
end

function UIHelpers.addStroke(parent, color, thickness, transparency)
	local stroke = Instance.new("UIStroke")
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Color = color or Theme.CardBorder
	stroke.Thickness = thickness or 1
	stroke.Transparency = transparency == nil and 0 or transparency
	stroke.Parent = parent
	return stroke
end

function UIHelpers.addGradientStroke(parent, thickness, transparency, rotation, c0, c1, c2)
	local stroke = UIHelpers.addStroke(parent, Color3.new(1, 1, 1), thickness or 1.2, transparency == nil and 0.1 or transparency)
	local grad = Instance.new("UIGradient")
	grad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, c0 or Theme.BloodBright),
		ColorSequenceKeypoint.new(0.55, c1 or Theme.IslandBorder),
		ColorSequenceKeypoint.new(1, c2 or Theme.Champagne),
	})
	grad.Rotation = rotation or 35
	grad.Parent = stroke
	return stroke, grad
end

function UIHelpers.addRadiantOverlay(parent, zIndex, topTrans, midColor, cornerRadius)
	local sheen = Instance.new("Frame")
	sheen.Name = "RadiantGlow"
	sheen.Size = UDim2.fromScale(1, 1)
	sheen.BackgroundColor3 = Color3.new(1, 1, 1)
	sheen.BackgroundTransparency = 0
	sheen.BorderSizePixel = 0
	sheen.Active = false
	sheen.ZIndex = zIndex or 31
	sheen.Parent = parent
	if cornerRadius then
		UIHelpers.addCorner(sheen, cornerRadius)
	end
	local grad = Instance.new("UIGradient")
	grad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, midColor or Theme.BloodRed),
		ColorSequenceKeypoint.new(0.5, Theme.MaroonDark),
		ColorSequenceKeypoint.new(1, Theme.AmoledBlack),
	})
	grad.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, topTrans or 0.80),
		NumberSequenceKeypoint.new(0.45, 0.93),
		NumberSequenceKeypoint.new(1, 1),
	})
	grad.Rotation = 90
	grad.Parent = sheen
	return sheen
end

function UIHelpers.addMaroonGradient(parent, rotation, endColor)
	local grad = Instance.new("UIGradient")
	grad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Theme.MaroonDark),
		ColorSequenceKeypoint.new(1, endColor or Theme.BloodRed),
	})
	grad.Rotation = rotation or 0
	grad.Parent = parent
	return grad
end

function UIHelpers.getViewportSize()
	local cam = workspace.CurrentCamera
	if cam and cam.ViewportSize.X > 100 and cam.ViewportSize.Y > 100 then
		return cam.ViewportSize
	end
	return Vector2.new(1280, 720)
end

function UIHelpers.getSafeTopOffset()
	local topInset = 0
	if GuiService then
		local ok, insetVec = pcall(function()
			return GuiService:GetGuiInset()
		end)
		if ok and typeof(insetVec) == "Vector2" then
			topInset = math.max(0, insetVec.Y)
		end
	end
	return math.clamp(math.round(math.max(12, topInset + 6)), 12, 64)
end

function UIHelpers.getIslandTopOffset()
	-- The main ScreenGui requests ScreenInsets.None below, so its coordinate
	-- origin is the physical top edge of the screen. Keep this at exactly 40 px.
	-- On older clients where ScreenInsets.None is unavailable, the GUI falls
	-- back to the legacy inset-aware coordinate space; compensate for that inset.
	local targetScreenOffset = 40
	local supportsScreenInsetsNone = pcall(function()
		local _ = Enum.ScreenInsets.None
	end)
	if supportsScreenInsetsNone then
		return targetScreenOffset
	end

	local topInset = 0
	if GuiService then
		local ok, inset = pcall(function()
			return GuiService:GetGuiInset()
		end)
		if ok and typeof(inset) == "Vector2" then
			topInset = math.max(0, inset.Y)
		end
	end
	return targetScreenOffset - topInset
end

function UIHelpers.fitText(lbl, minSize, maxSize)
	if not lbl then
		return nil
	end
	lbl.TextScaled = true
	lbl.TextTruncate = Enum.TextTruncate.AtEnd
	lbl.ClipsDescendants = true
	local c = Instance.new("UITextSizeConstraint")
	c.MinTextSize = minSize or 8
	c.MaxTextSize = maxSize or (lbl.TextSize > 0 and lbl.TextSize or 11)
	c.Parent = lbl
	return c
end

function UIHelpers.bindCameraViewport(onChanged)
	local vpConn = nil
	local function hookCamera()
		if vpConn then
			untrackConnection(vpConn)
			vpConn = nil
		end
		local cam = workspace.CurrentCamera
		if not cam then
			return
		end
		vpConn = trackConnection(cam:GetPropertyChangedSignal("ViewportSize"):Connect(function()
			if not Runtime.IsDestroyed then
				onChanged(UIHelpers.getViewportSize())
			end
		end))
	end
	hookCamera()
	trackConnection(workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
		if Runtime.IsDestroyed then
			return
		end
		hookCamera()
		onChanged(UIHelpers.getViewportSize())
	end))
end

-- Finger-safe tap: cancels cleanly if user scrolls, drags (>6px), or target is clipped outside ScrollBody
function UIHelpers.bindSafeTap(target, onTap)
	local activeInput = nil
	local startPos = nil
	local startCanvasY = nil
	local cancelledByMove = false
	local moveConn = nil
	local endConn = nil

	local function disconnectActive()
		moveConn = untrackConnection(moveConn)
		endConn = untrackConnection(endConn)
	end

	trackConnection(target.InputBegan:Connect(function(input)
		if Runtime.IsDestroyed or Runtime.activeDragInput or activeInput then
			return
		end
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		local scrollBody = Runtime.activeScrollBody
		local inScroll = scrollBody and target:IsDescendantOf(scrollBody)
		if inScroll and (os.clock() - (Runtime.lastScrollAt or 0)) < 0.14 then
			return
		end

		activeInput = input
		startPos = Vector2.new(input.Position.X, input.Position.Y)
		startCanvasY = inScroll and scrollBody.CanvasPosition.Y or nil
		cancelledByMove = false

		moveConn = UserInputService.InputChanged:Connect(function(changedInput)
			if not activeInput or cancelledByMove or Runtime.IsDestroyed then
				return
			end
			if startCanvasY and scrollBody and math.abs(scrollBody.CanvasPosition.Y - startCanvasY) > 2 then
				cancelledByMove = true
				return
			end
			local matchesTouch = (changedInput == activeInput and changedInput.UserInputType == Enum.UserInputType.Touch)
			local matchesMouse = (activeInput.UserInputType == Enum.UserInputType.MouseButton1 and changedInput.UserInputType == Enum.UserInputType.MouseMovement)
			if matchesTouch or matchesMouse then
				local delta = Vector2.new(changedInput.Position.X, changedInput.Position.Y) - startPos
				if delta.Magnitude > 6 then
					cancelledByMove = true
				end
			end
		end)

		endConn = UserInputService.InputEnded:Connect(function(endedInput)
			if not activeInput then
				disconnectActive()
				return
			end
			local isSame = (endedInput == activeInput)
				or (activeInput.UserInputType == Enum.UserInputType.MouseButton1 and endedInput.UserInputType == Enum.UserInputType.MouseButton1)
			if not isSame then
				return
			end
			local wasCancelled = cancelledByMove
			local origin = startPos
			local originCanvasY = startCanvasY
			activeInput = nil
			startPos = nil
			startCanvasY = nil
			cancelledByMove = false
			disconnectActive()

			if wasCancelled or Runtime.IsDestroyed or Runtime.activeDragInput then
				return
			end
			if (os.clock() - (Runtime.lastDragEndedAt or 0)) < 0.10 then
				return
			end
			if originCanvasY and scrollBody then
				if math.abs(scrollBody.CanvasPosition.Y - originCanvasY) > 2 or (os.clock() - (Runtime.lastScrollAt or 0)) < 0.16 then
					return
				end
			end
			local endPos = Vector2.new(endedInput.Position.X, endedInput.Position.Y)
			if origin and (endPos - origin).Magnitude > 6 then
				return
			end
			local absPos, absSize = target.AbsolutePosition, target.AbsoluteSize
			if endPos.X < absPos.X - 4 or endPos.X > absPos.X + absSize.X + 4 or endPos.Y < absPos.Y - 4 or endPos.Y > absPos.Y + absSize.Y + 4 then
				return
			end
			if originCanvasY and scrollBody then
				local sbPos, sbSize = scrollBody.AbsolutePosition, scrollBody.AbsoluteSize
				if endPos.Y < sbPos.Y or endPos.Y > sbPos.Y + sbSize.Y then
					return
				end
			end
			if onTap then
				onTap()
			end
		end)

		trackConnection(moveConn)
		trackConnection(endConn)
	end))
end

-- Scroll-safe pointer drag: on Touch inside ScrollBody, waits past slop and checks axisLock before capturing scroll
function UIHelpers.bindPointerDrag(target, onStart, onMove, onEnd, options)
	local dragSlop = (options and options.dragSlop) or 0
	local blockScroll = not options or options.blockScroll ~= false
	local insideScroll = options and options.insideScroll == true
	local axisLock = options and options.axisLock or nil

	trackConnection(target.InputBegan:Connect(function(input)
		if Runtime.IsDestroyed or Runtime.activeDragInput then
			return
		end
		local isMouse = (input.UserInputType == Enum.UserInputType.MouseButton1)
		local isTouch = (input.UserInputType == Enum.UserInputType.Touch)
		if not isMouse and not isTouch then
			return
		end
		local scrollBody = Runtime.activeScrollBody
		if insideScroll and isTouch and (os.clock() - (Runtime.lastScrollAt or 0)) < 0.14 then
			return
		end

		local activeInput = input
		local isDragging = true
		local startPos = Vector2.new(input.Position.X, input.Position.Y)
		local startTime = os.clock()
		local startCanvasY = (insideScroll and scrollBody) and scrollBody.CanvasPosition.Y or nil
		local originalScrollingEnabled = scrollBody and scrollBody.ScrollingEnabled
		local deferTouchSlop = isTouch and (insideScroll or dragSlop > 0)
		local effectiveSlop = deferTouchSlop and math.max(dragSlop, 6) or dragSlop
		local passedSlop = (effectiveSlop <= 0)
		local startedCalled = false
		local scrollChanged = false
		local cancelledAsScroll = false

		if passedSlop then
			Runtime.activeDragInput = activeInput
			if blockScroll and scrollBody then
				scrollBody.ScrollingEnabled = false
				scrollChanged = true
			end
			startedCalled = true
			if onStart then
				onStart(input.Position)
			end
		end

		local moveConn
		local endConn
		local uisEndConn

		local function finishDrag(endedPos, wasCleanLift)
			if not isDragging then
				return
			end
			isDragging = false
			moveConn = untrackConnection(moveConn)
			endConn = untrackConnection(endConn)
			uisEndConn = untrackConnection(uisEndConn)
			if scrollChanged and scrollBody then
				-- Restore the original state; the Dynamic Island intentionally keeps
				-- scrolling disabled because its panel now grows to its full content.
				scrollBody.ScrollingEnabled = (originalScrollingEnabled == true)
			end
			if not startedCalled and wasCleanLift and not cancelledAsScroll and isTouch and axisLock == "horizontal" and endedPos and not Runtime.IsDestroyed then
				local scrolled = startCanvasY and scrollBody and math.abs(scrollBody.CanvasPosition.Y - startCanvasY) > 1.5
				local recentScroll = (os.clock() - (Runtime.lastScrollAt or 0)) < 0.16
				local tapDist = (Vector2.new(endedPos.X, endedPos.Y) - startPos).Magnitude
				if not scrolled and not recentScroll and tapDist <= effectiveSlop and (os.clock() - startTime) < 0.35 then
					if onStart then
						onStart(endedPos)
					end
					if onEnd then
						onEnd()
					end
					Runtime.lastDragEndedAt = os.clock()
					return
				end
			end
			if startedCalled then
				Runtime.lastDragEndedAt = os.clock()
			end
			task.defer(function()
				if Runtime.activeDragInput == activeInput then
					Runtime.activeDragInput = nil
				end
			end)
			if startedCalled and onEnd then
				onEnd()
			end
		end

		moveConn = UserInputService.InputChanged:Connect(function(changedInput)
			if not isDragging or Runtime.IsDestroyed then
				finishDrag(nil, false)
				return
			end
			if not passedSlop and startCanvasY and scrollBody and math.abs(scrollBody.CanvasPosition.Y - startCanvasY) > 1.5 then
				cancelledAsScroll = true
				finishDrag(nil, false)
				return
			end
			local matchesTouch = (changedInput == activeInput and changedInput.UserInputType == Enum.UserInputType.Touch)
			local matchesMouse = (isMouse and changedInput.UserInputType == Enum.UserInputType.MouseMovement)
			if matchesTouch or matchesMouse then
				if not passedSlop then
					local cur = Vector2.new(changedInput.Position.X, changedInput.Position.Y)
					local delta = cur - startPos
					if delta.Magnitude < effectiveSlop then
						return
					end
					if isTouch and insideScroll then
						local absX, absY = math.abs(delta.X), math.abs(delta.Y)
						if axisLock == "horizontal" and absY > absX * 0.9 then
							cancelledAsScroll = true
							finishDrag(nil, false)
							return
						elseif axisLock == "xy" and absY > math.max(9, absX * 1.4) and (os.clock() - (Runtime.lastScrollAt or 0)) < 0.25 then
							cancelledAsScroll = true
							finishDrag(nil, false)
							return
						end
					end
					passedSlop = true
					Runtime.activeDragInput = activeInput
					if blockScroll and scrollBody then
						scrollBody.ScrollingEnabled = false
						scrollChanged = true
					end
					startedCalled = true
					if onStart then
						onStart(changedInput.Position)
					end
				end
				if onMove then
					onMove(changedInput.Position)
				end
			end
		end)

		endConn = activeInput.Changed:Connect(function()
			if activeInput.UserInputState == Enum.UserInputState.End or activeInput.UserInputState == Enum.UserInputState.Cancel then
				finishDrag(activeInput.Position, activeInput.UserInputState == Enum.UserInputState.End)
			end
		end)

		uisEndConn = UserInputService.InputEnded:Connect(function(endedInput)
			if not isDragging or Runtime.IsDestroyed then
				finishDrag(nil, false)
				return
			end
			if endedInput == activeInput or (isMouse and endedInput.UserInputType == Enum.UserInputType.MouseButton1) then
				finishDrag(endedInput.Position, true)
			end
		end)

		trackConnection(moveConn)
		trackConnection(endConn)
		trackConnection(uisEndConn)
	end))
end

local ScreenGui = Instance.new("ScreenGui")
ScreenGui.Name = "TeamAkiMoveAssist"
ScreenGui.ResetOnSpawn = false
ScreenGui.IgnoreGuiInset = false
pcall(function()
	ScreenGui.ScreenInsets = Enum.ScreenInsets.None
end)
ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
ScreenGui.DisplayOrder = 999

local BoardOverlayGui = Instance.new("ScreenGui")
BoardOverlayGui.Name = "TeamAkiBoardOverlay"
BoardOverlayGui.ResetOnSpawn = false
BoardOverlayGui.IgnoreGuiInset = false
pcall(function()
	BoardOverlayGui.ScreenInsets = Enum.ScreenInsets.None
end)
BoardOverlayGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
BoardOverlayGui.DisplayOrder = 950

local function mountScreenGui(gui)
	if typeof(gethui) == "function" then
		local ok, hui = pcall(gethui)
		if ok and typeof(hui) == "Instance" then
			local mounted = pcall(function()
				gui.Parent = hui
			end)
			if mounted and gui.Parent then
				return
			end
		end
	end
	if CoreGui then
		local mounted = pcall(function()
			gui.Parent = CoreGui
		end)
		if mounted and gui.Parent then
			return
		end
	end
	gui.Parent = LocalPlayer:WaitForChild("PlayerGui")
end

mountScreenGui(BoardOverlayGui)
mountScreenGui(ScreenGui)

local function buildCheckboxButton(parent, size, pos, layoutOrder, labelText, initialValue, onChanged)
	local btn = Instance.new("TextButton")
	btn.Name = labelText:gsub("%s+", "") .. "_Toggle"
	btn.Size = size
	if pos then
		btn.Position = pos
	end
	if layoutOrder then
		btn.LayoutOrder = layoutOrder
	end
	btn.BackgroundColor3 = Theme.CardBg
	btn.BackgroundTransparency = 0.14
	btn.ClipsDescendants = true
	btn.Text = ""
	btn.AutoButtonColor = false
	btn.ZIndex = 37
	btn.Parent = parent
	UIHelpers.addCorner(btn, UDim.new(0, 14))
	local cardStroke = UIHelpers.addGradientStroke(btn, 1, 0.25, 25, Theme.CardBorder, Theme.IslandBorder, Theme.CardBorder)

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(1, -38, 1, 0)
	lbl.Position = UDim2.fromOffset(10, 0)
	lbl.BackgroundTransparency = 1
	lbl.Font = Enum.Font.GothamBold
	lbl.Text = labelText
	lbl.TextSize = 11
	lbl.TextScaled = true
	lbl.TextTruncate = Enum.TextTruncate.AtEnd
	lbl.TextColor3 = Theme.TextPrimary
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.TextYAlignment = Enum.TextYAlignment.Center
	lbl.ZIndex = 38
	lbl.Parent = btn
	local lblConstraint = Instance.new("UITextSizeConstraint")
	lblConstraint.MinTextSize = 9
	lblConstraint.MaxTextSize = 11
	lblConstraint.Parent = lbl

	local box = Instance.new("Frame")
	box.AnchorPoint = Vector2.new(1, 0.5)
	box.Position = UDim2.new(1, -10, 0.5, 0)
	box.Size = UDim2.fromOffset(16, 16)
	box.BackgroundColor3 = Theme.AmoledBlack
	box.ZIndex = 38
	box.Parent = btn
	UIHelpers.addCorner(box, UDim.new(0, 6))
	local boxStroke = UIHelpers.addStroke(box, Theme.BorderMuted, 1, 0)

	local fill = Instance.new("Frame")
	fill.Size = UDim2.fromScale(1, 1)
	fill.BackgroundColor3 = Color3.new(1, 1, 1)
	fill.BackgroundTransparency = initialValue and 0 or 1
	fill.BorderSizePixel = 0
	fill.ZIndex = 39
	fill.Parent = box
	UIHelpers.addCorner(fill, UDim.new(0, 6))
	UIHelpers.addMaroonGradient(fill, 45, Theme.BloodMid)

	local checkMark = Instance.new("TextLabel")
	checkMark.Size = UDim2.fromScale(1, 1)
	checkMark.BackgroundTransparency = 1
	checkMark.Font = Enum.Font.GothamBold
	checkMark.Text = "✓"
	checkMark.TextSize = 11
	checkMark.TextColor3 = Color3.new(1, 1, 1)
	checkMark.TextTransparency = initialValue and 0 or 1
	checkMark.ZIndex = 40
	checkMark.Parent = box

	local state = initialValue
	local function applyVisual(val, instant)
		if instant then
			UIHelpers.cancelTween(fill, "bg")
			UIHelpers.cancelTween(checkMark, "alpha")
			UIHelpers.cancelTween(boxStroke, "stroke")
			fill.BackgroundTransparency = val and 0 or 1
			checkMark.TextTransparency = val and 0 or 1
			boxStroke.Color = val and Theme.BloodBright or Theme.BorderMuted
			return
		end
		UIHelpers.tween(fill, Tweens.QUART_OUT, { BackgroundTransparency = val and 0 or 1 }, "bg")
		UIHelpers.tween(checkMark, Tweens.QUART_FAST, { TextTransparency = val and 0 or 1 }, "alpha")
		UIHelpers.tween(boxStroke, Tweens.QUART_OUT, { Color = val and Theme.BloodBright or Theme.BorderMuted }, "stroke")
	end
	applyVisual(state, true)

	UIHelpers.bindSafeTap(btn, function()
		state = not state
		applyVisual(state, false)
		if onChanged then
			onChanged(state)
		end
	end)
	trackConnection(btn.MouseEnter:Connect(function()
		UIHelpers.tween(cardStroke, Tweens.QUART_FAST, { Transparency = 0 }, "stroke")
	end))
	trackConnection(btn.MouseLeave:Connect(function()
		UIHelpers.tween(cardStroke, Tweens.QUART_FAST, { Transparency = 0.25 }, "stroke")
	end))
end

local function buildIndicatorStyleCard(scrollBody, layoutOrder)
	local card = Instance.new("Frame")
	card.Name = "IndicatorStyleCard"
	card.Size = UDim2.new(1, 0, 0, 72)
	card.BackgroundColor3 = Theme.CardBg
	card.BackgroundTransparency = 0.14
	card.ClipsDescendants = true
	card.LayoutOrder = layoutOrder
	card.ZIndex = 36
	card.Parent = scrollBody
	UIHelpers.addCorner(card, UDim.new(0, 14))
	UIHelpers.addGradientStroke(card, 1, 0.25, 25, Theme.CardBorder, Theme.IslandBorder, Theme.CardBorder)

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.PaddingTop = UDim.new(0, 10)
	pad.PaddingBottom = UDim.new(0, 10)
	pad.Parent = card

	local titleRow = Instance.new("Frame")
	titleRow.Size = UDim2.new(1, 0, 0, 12)
	titleRow.BackgroundTransparency = 1
	titleRow.ZIndex = 37
	titleRow.Parent = card

	local pip = Instance.new("Frame")
	pip.AnchorPoint = Vector2.new(0, 0.5)
	pip.Position = UDim2.new(0, 0, 0.5, 0)
	pip.Size = UDim2.fromOffset(4, 4)
	pip.BackgroundColor3 = Theme.Champagne
	pip.BorderSizePixel = 0
	pip.ZIndex = 37
	pip.Parent = titleRow
	UIHelpers.addCorner(pip, UDim.new(1, 0))

	local titleLbl = Instance.new("TextLabel")
	titleLbl.Size = UDim2.new(1, -10, 1, 0)
	titleLbl.Position = UDim2.fromOffset(10, 0)
	titleLbl.BackgroundTransparency = 1
	titleLbl.Font = Enum.Font.GothamBold
	titleLbl.Text = "Indicator Style"
	titleLbl.TextSize = 10
	titleLbl.TextColor3 = Theme.TextMuted
	titleLbl.TextXAlignment = Enum.TextXAlignment.Left
	titleLbl.ZIndex = 37
	titleLbl.Parent = titleRow
	UIHelpers.fitText(titleLbl, 8, 10)

	local segTrack = Instance.new("Frame")
	segTrack.Position = UDim2.fromOffset(0, 20)
	segTrack.Size = UDim2.new(1, 0, 0, 32)
	segTrack.BackgroundColor3 = Theme.AmoledBlack
	segTrack.BackgroundTransparency = 0.20
	segTrack.ClipsDescendants = true
	segTrack.BorderSizePixel = 0
	segTrack.ZIndex = 37
	segTrack.Parent = card
	UIHelpers.addCorner(segTrack, UDim.new(0, 10))

	local pillHighlight = Instance.new("Frame")
	pillHighlight.Size = UDim2.new(1 / 3, -6, 1, -6)
	pillHighlight.Position = UDim2.new(0, 3, 0, 3)
	pillHighlight.BackgroundColor3 = Color3.new(1, 1, 1)
	pillHighlight.BorderSizePixel = 0
	pillHighlight.ZIndex = 38
	pillHighlight.Parent = segTrack
	UIHelpers.addCorner(pillHighlight, UDim.new(0, 8))
	UIHelpers.addMaroonGradient(pillHighlight, 0, Theme.BloodRed)

	local options = {
		{ key = "Arrow", label = "Arrow" },
		{ key = "Boxes", label = "Boxes Only" },
		{ key = "Both",  label = "Both" },
	}
	local buttons = {}

	local function refresh(styleKey, instant)
		for idx, opt in ipairs(options) do
			local selected = (opt.key == styleKey)
			local btn = buttons[opt.key]
			if btn then
				local targetCol = selected and Color3.new(1, 1, 1) or Theme.TextMuted
				if instant then
					btn.TextColor3 = targetCol
				else
					UIHelpers.tween(btn, Tweens.QUART_FAST, { TextColor3 = targetCol }, "col")
				end
			end
			if selected then
				local targetPos = UDim2.new((idx - 1) / 3, 3, 0, 3)
				if instant then
					pillHighlight.Position = targetPos
				else
					UIHelpers.tween(pillHighlight, Tweens.QUINT_FAST, { Position = targetPos }, "pos")
				end
			end
		end
	end

	for idx, opt in ipairs(options) do
		local btn = Instance.new("TextButton")
		btn.Name = "Style_" .. opt.key
		btn.Size = UDim2.new(1 / 3, 0, 1, 0)
		btn.Position = UDim2.new((idx - 1) / 3, 0, 0, 0)
		btn.BackgroundTransparency = 1
		btn.Font = Enum.Font.GothamBold
		btn.Text = opt.label
		btn.TextSize = 11
		btn.TextTruncate = Enum.TextTruncate.AtEnd
		btn.TextColor3 = Theme.TextMuted
		btn.AutoButtonColor = false
		btn.ZIndex = 39
		btn.Parent = segTrack
		local btnPad = Instance.new("UIPadding")
		btnPad.PaddingLeft = UDim.new(0, 4)
		btnPad.PaddingRight = UDim.new(0, 4)
		btnPad.Parent = btn
		UIHelpers.fitText(btn, 7, 11)
		buttons[opt.key] = btn

		UIHelpers.bindSafeTap(btn, function()
			if Config.indicatorStyle ~= opt.key then
				Config.indicatorStyle = opt.key
				refresh(opt.key, false)
				Runtime.onSettingsVisualChanged()
				scheduleAutoSave()
			end
		end)
	end

	refresh(Config.indicatorStyle, true)
end

local function buildCompactChipToggle(parent, size, pos, labelText, onTap)
	local btn = Instance.new("TextButton")
	btn.Size = size
	btn.Position = pos
	btn.BackgroundColor3 = Theme.AmoledBlack
	btn.BackgroundTransparency = 0.22
	btn.ClipsDescendants = true
	btn.Text = ""
	btn.AutoButtonColor = false
	btn.ZIndex = 38
	btn.Parent = parent
	UIHelpers.addCorner(btn, UDim.new(0, 9))
	local stroke = UIHelpers.addStroke(btn, Theme.BorderMuted, 1, 0.25)

	local fill = Instance.new("Frame")
	fill.Size = UDim2.fromScale(1, 1)
	fill.BackgroundColor3 = Color3.new(1, 1, 1)
	fill.BackgroundTransparency = 1
	fill.BorderSizePixel = 0
	fill.ZIndex = 38
	fill.Parent = btn
	UIHelpers.addCorner(fill, UDim.new(0, 9))
	UIHelpers.addMaroonGradient(fill, 0, Theme.BloodRed)

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(1, -24, 1, 0)
	lbl.Position = UDim2.fromOffset(8, 0)
	lbl.BackgroundTransparency = 1
	lbl.Font = Enum.Font.GothamBold
	lbl.Text = labelText
	lbl.TextSize = 10
	lbl.TextTruncate = Enum.TextTruncate.AtEnd
	lbl.TextColor3 = Theme.TextMuted
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.ZIndex = 39
	lbl.Parent = btn
	UIHelpers.fitText(lbl, 8, 10)

	local dot = Instance.new("Frame")
	dot.AnchorPoint = Vector2.new(1, 0.5)
	dot.Position = UDim2.new(1, -8, 0.5, 0)
	dot.Size = UDim2.fromOffset(8, 8)
	dot.BackgroundColor3 = Theme.BorderMuted
	dot.BorderSizePixel = 0
	dot.ZIndex = 39
	dot.Parent = btn
	UIHelpers.addCorner(dot, UDim.new(1, 0))

	UIHelpers.bindSafeTap(btn, onTap)

	return {
		btn = btn,
		lbl = lbl,
		setVisual = function(active, labelOverride, instant)
			if labelOverride then
				lbl.Text = labelOverride
			end
			local bgT = active and 0.08 or 1
			local stCol = active and Theme.BloodBright or Theme.BorderMuted
			local dotCol = active and Theme.Champagne or Theme.BorderMuted
			local txtCol = active and Color3.new(1, 1, 1) or Theme.TextMuted
			if instant then
				fill.BackgroundTransparency = bgT
				stroke.Color = stCol
				dot.BackgroundColor3 = dotCol
				lbl.TextColor3 = txtCol
			else
				UIHelpers.tween(fill, Tweens.QUART_FAST, { BackgroundTransparency = bgT }, "bg")
				UIHelpers.tween(stroke, Tweens.QUART_FAST, { Color = stCol }, "stroke")
				UIHelpers.tween(dot, Tweens.QUART_FAST, { BackgroundColor3 = dotCol }, "dot")
				UIHelpers.tween(lbl, Tweens.QUART_FAST, { TextColor3 = txtCol }, "col")
			end
		end,
	}
end

local function buildStopSelectorRow(parent, layoutOrder, onSelectStop)
	local track = Instance.new("Frame")
	track.Name = "GradientStopTrack"
	track.Size = UDim2.new(1, 0, 0, 28)
	track.BackgroundColor3 = Theme.AmoledBlack
	track.BackgroundTransparency = 0.22
	track.ClipsDescendants = true
	track.BorderSizePixel = 0
	track.LayoutOrder = layoutOrder
	track.ZIndex = 37
	track.Parent = parent
	UIHelpers.addCorner(track, UDim.new(0, 10))

	local highlight = Instance.new("Frame")
	highlight.Size = UDim2.new(0.5, -4, 1, -6)
	highlight.Position = UDim2.new(0, 3, 0, 3)
	highlight.BackgroundColor3 = Color3.new(1, 1, 1)
	highlight.BorderSizePixel = 0
	highlight.ZIndex = 38
	highlight.Parent = track
	UIHelpers.addCorner(highlight, UDim.new(0, 8))
	UIHelpers.addMaroonGradient(highlight, 0, Theme.BloodRed)

	local function makeStopBtn(name, xScale, text)
		local btn = Instance.new("TextButton")
		btn.Name = name
		btn.Size = UDim2.new(0.5, 0, 1, 0)
		btn.Position = UDim2.new(xScale, 0, 0, 0)
		btn.BackgroundTransparency = 1
		btn.Text = ""
		btn.AutoButtonColor = false
		btn.ZIndex = 39
		btn.Parent = track

		local row = Instance.new("Frame")
		row.Size = UDim2.fromScale(1, 1)
		row.BackgroundTransparency = 1
		row.ZIndex = 40
		row.Parent = btn

		local lay = Instance.new("UIListLayout")
		lay.FillDirection = Enum.FillDirection.Horizontal
		lay.HorizontalAlignment = Enum.HorizontalAlignment.Center
		lay.VerticalAlignment = Enum.VerticalAlignment.Center
		lay.Padding = UDim.new(0, 6)
		lay.Parent = row

		local swatch = Instance.new("Frame")
		swatch.Size = UDim2.fromOffset(9, 9)
		swatch.BackgroundColor3 = Color3.new(1, 1, 1)
		swatch.ZIndex = 40
		swatch.Parent = row
		local swCorner = UIHelpers.addCorner(swatch, UDim.new(1, 0))
		UIHelpers.addStroke(swatch, Color3.new(1, 1, 1), 1, 0.5)

		local lbl = Instance.new("TextLabel")
		lbl.AutomaticSize = Enum.AutomaticSize.X
		lbl.Size = UDim2.fromOffset(0, 14)
		lbl.BackgroundTransparency = 1
		lbl.Font = Enum.Font.GothamBold
		lbl.Text = text
		lbl.TextSize = 10
		lbl.TextScaled = false
		lbl.TextTruncate = Enum.TextTruncate.AtEnd
		lbl.ClipsDescendants = true
		lbl.TextColor3 = Theme.TextMuted
		lbl.ZIndex = 40
		lbl.Parent = row
		local szC = Instance.new("UISizeConstraint")
		szC.MaxSize = Vector2.new(84, 14)
		szC.Parent = lbl

		return btn, swatch, swCorner, lbl
	end

	local startBtn, startSwatch, startCorner, startLbl = makeStopBtn("StopStart", 0, "Origin")
	local endBtn, endSwatch, endCorner, endLbl = makeStopBtn("StopEnd", 0.5, "Tip")

	UIHelpers.bindSafeTap(startBtn, function()
		onSelectStop("start")
	end)
	UIHelpers.bindSafeTap(endBtn, function()
		onSelectStop("end")
	end)

	return {
		track = track,
		highlight = highlight,
		startSwatch = startSwatch,
		endSwatch = endSwatch,
		startCorner = startCorner,
		endCorner = endCorner,
		startLbl = startLbl,
		endLbl = endLbl,
	}
end

local function applyTabSwatchColor(swatch, grad, isGrad, c1, c2)
	swatch.BackgroundColor3 = Color3.new(1, 1, 1)
	local col2 = isGrad and c2 or c1
	grad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, c1),
		ColorSequenceKeypoint.new(1, col2),
	})
end

local function buildAppearanceCard(scrollBody, layoutOrder, onLayoutStateChanged)
	local card = Instance.new("Frame")
	card.Name = "AppearanceCard"
	card.Size = UDim2.new(1, 0, 0, 0)
	card.AutomaticSize = Enum.AutomaticSize.Y
	card.BackgroundColor3 = Theme.CardBg
	card.BackgroundTransparency = 0.14
	card.ClipsDescendants = true
	card.LayoutOrder = layoutOrder
	card.ZIndex = 36
	card.Parent = scrollBody
	UIHelpers.addCorner(card, UDim.new(0, 14))
	UIHelpers.addGradientStroke(card, 1, 0.25, 25, Theme.CardBorder, Theme.IslandBorder, Theme.CardBorder)

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.PaddingTop = UDim.new(0, 10)
	pad.PaddingBottom = UDim.new(0, 10)
	pad.Parent = card

	local list = Instance.new("UIListLayout")
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Padding = UDim.new(0, 8)
	list.Parent = card

	local activeTarget = "arrow" -- "arrow" | "boxes"
	local arrowStop = "start"    -- "start" | "end"
	local boxStop = "start"      -- "start" | "end"

	local TargetTrack = Instance.new("Frame")
	TargetTrack.Size = UDim2.new(1, 0, 0, 30)
	TargetTrack.BackgroundColor3 = Theme.AmoledBlack
	TargetTrack.BackgroundTransparency = 0.20
	TargetTrack.ClipsDescendants = true
	TargetTrack.BorderSizePixel = 0
	TargetTrack.LayoutOrder = 1
	TargetTrack.ZIndex = 37
	TargetTrack.Parent = card
	UIHelpers.addCorner(TargetTrack, UDim.new(0, 10))

	local TargetHighlight = Instance.new("Frame")
	TargetHighlight.Size = UDim2.new(0.5, -4, 1, -6)
	TargetHighlight.Position = UDim2.new(0, 3, 0, 3)
	TargetHighlight.BackgroundColor3 = Color3.new(1, 1, 1)
	TargetHighlight.BorderSizePixel = 0
	TargetHighlight.ZIndex = 38
	TargetHighlight.Parent = TargetTrack
	UIHelpers.addCorner(TargetHighlight, UDim.new(0, 8))
	UIHelpers.addMaroonGradient(TargetHighlight, 0, Theme.BloodRed)

	local function createTargetTab(name, posXScale, swatchRadius, labelText)
		local btn = Instance.new("TextButton")
		btn.Name = name
		btn.Size = UDim2.new(0.5, 0, 1, 0)
		btn.Position = UDim2.new(posXScale, 0, 0, 0)
		btn.BackgroundTransparency = 1
		btn.Text = ""
		btn.AutoButtonColor = false
		btn.ZIndex = 39
		btn.Parent = TargetTrack

		local row = Instance.new("Frame")
		row.Size = UDim2.fromScale(1, 1)
		row.BackgroundTransparency = 1
		row.ZIndex = 40
		row.Parent = btn

		local lay = Instance.new("UIListLayout")
		lay.FillDirection = Enum.FillDirection.Horizontal
		lay.HorizontalAlignment = Enum.HorizontalAlignment.Center
		lay.VerticalAlignment = Enum.VerticalAlignment.Center
		lay.Padding = UDim.new(0, 6)
		lay.Parent = row

		local swatch = Instance.new("Frame")
		swatch.Size = UDim2.fromOffset(10, 10)
		swatch.BackgroundColor3 = Color3.new(1, 1, 1)
		swatch.ZIndex = 40
		swatch.Parent = row
		UIHelpers.addCorner(swatch, swatchRadius)
		UIHelpers.addStroke(swatch, Color3.new(1, 1, 1), 1, 0.5)
		local swGrad = Instance.new("UIGradient")
		swGrad.Parent = swatch

		local lbl = Instance.new("TextLabel")
		lbl.AutomaticSize = Enum.AutomaticSize.X
		lbl.Size = UDim2.fromOffset(0, 14)
		lbl.BackgroundTransparency = 1
		lbl.Font = Enum.Font.GothamBold
		lbl.Text = labelText
		lbl.TextSize = 11
		lbl.TextScaled = false
		lbl.TextTruncate = Enum.TextTruncate.AtEnd
		lbl.ClipsDescendants = true
		lbl.TextColor3 = Theme.TextPrimary
		lbl.ZIndex = 40
		lbl.Parent = row
		local szC = Instance.new("UISizeConstraint")
		szC.MaxSize = Vector2.new(88, 14)
		szC.Parent = lbl

		return btn, swatch, swGrad, lbl
	end

	local ArrowTargetBtn, ArrowTabSwatch, ArrowTabGrad, ArrowTabLbl = createTargetTab("ArrowTab", 0, UDim.new(1, 0), "Arrow")
	local BoxTargetBtn, BoxTabSwatch, BoxTabGrad, BoxTabLbl = createTargetTab("BoxesTab", 0.5, UDim.new(0, 5), "Boxes")

	-- Gradient Feature Toggles Row (Arrow Gradient OR Box Gradient + Rotate Edge)
	local GradTogglesRow = Instance.new("Frame")
	GradTogglesRow.Name = "GradientTogglesRow"
	GradTogglesRow.Size = UDim2.new(1, 0, 0, 26)
	GradTogglesRow.BackgroundTransparency = 1
	GradTogglesRow.ClipsDescendants = true
	GradTogglesRow.LayoutOrder = 2
	GradTogglesRow.ZIndex = 37
	GradTogglesRow.Parent = card

	local refreshAppearanceUI

	local MainGradChip = buildCompactChipToggle(GradTogglesRow, UDim2.new(1, 0, 1, 0), UDim2.fromOffset(0, 0), "Arrows Gradient", function()
		if activeTarget == "boxes" then
			Config.boxGradient = not Config.boxGradient
		else
			Config.arrowGradient = not Config.arrowGradient
		end
		refreshAppearanceUI(false)
		Runtime.onSettingsVisualChanged(false)
		if onLayoutStateChanged then
			onLayoutStateChanged()
		end
		scheduleAutoSave()
	end)

	local RotateEdgeChip = buildCompactChipToggle(GradTogglesRow, UDim2.new(0.5, -3, 1, 0), UDim2.new(0.5, 3, 0, 0), "Rotate Edge", function()
		Config.boxRotateGradient = not Config.boxRotateGradient
		if Config.boxRotateGradient then
			Config.boxGradient = true
		end
		refreshAppearanceUI(false)
		Runtime.onSettingsVisualChanged(false)
		if onLayoutStateChanged then
			onLayoutStateChanged()
		end
		scheduleAutoSave()
	end)

	-- Two-Stop Side Selector (Origin / Tip for Arrow; Side 1 / Side 2 for Boxes)
	local StopSelector = buildStopSelectorRow(card, 3, function(stopKey)
		if activeTarget == "boxes" then
			boxStop = stopKey
		else
			arrowStop = stopKey
		end
		refreshAppearanceUI(false)
	end)

	local ColorHeaderRow = Instance.new("Frame")
	ColorHeaderRow.Size = UDim2.new(1, 0, 0, 18)
	ColorHeaderRow.BackgroundTransparency = 1
	ColorHeaderRow.ClipsDescendants = true
	ColorHeaderRow.LayoutOrder = 4
	ColorHeaderRow.ZIndex = 37
	ColorHeaderRow.Parent = card

	local ColorTitleLbl = Instance.new("TextLabel")
	ColorTitleLbl.Size = UDim2.new(1, -98, 1, 0)
	ColorTitleLbl.BackgroundTransparency = 1
	ColorTitleLbl.Font = Enum.Font.GothamBold
	ColorTitleLbl.Text = "Origin Colour"
	ColorTitleLbl.TextSize = 11
	ColorTitleLbl.TextColor3 = Theme.TextPrimary
	ColorTitleLbl.TextXAlignment = Enum.TextXAlignment.Left
	ColorTitleLbl.ZIndex = 38
	ColorTitleLbl.Parent = ColorHeaderRow
	UIHelpers.fitText(ColorTitleLbl, 8, 11)

	local ColorHexLbl = Instance.new("TextLabel")
	ColorHexLbl.AnchorPoint = Vector2.new(1, 0.5)
	ColorHexLbl.Position = UDim2.new(1, -28, 0.5, 0)
	ColorHexLbl.Size = UDim2.fromOffset(64, 16)
	ColorHexLbl.BackgroundColor3 = Theme.AmoledBlack
	ColorHexLbl.BackgroundTransparency = 0.25
	ColorHexLbl.Font = Enum.Font.Code
	ColorHexLbl.Text = "#DB1A37"
	ColorHexLbl.TextSize = 10
	ColorHexLbl.TextColor3 = Theme.Champagne
	ColorHexLbl.TextXAlignment = Enum.TextXAlignment.Center
	ColorHexLbl.ZIndex = 38
	ColorHexLbl.Parent = ColorHeaderRow
	UIHelpers.addCorner(ColorHexLbl, UDim.new(0, 5))
	UIHelpers.addStroke(ColorHexLbl, Theme.BorderMuted, 1, 0.45)
	local hexPad = Instance.new("UIPadding")
	hexPad.PaddingLeft = UDim.new(0, 4)
	hexPad.PaddingRight = UDim.new(0, 4)
	hexPad.Parent = ColorHexLbl
	UIHelpers.fitText(ColorHexLbl, 7, 10)

	local ColorPreviewSwatch = Instance.new("Frame")
	ColorPreviewSwatch.AnchorPoint = Vector2.new(1, 0.5)
	ColorPreviewSwatch.Position = UDim2.new(1, -1, 0.5, 0)
	ColorPreviewSwatch.Size = UDim2.fromOffset(22, 14)
	ColorPreviewSwatch.BackgroundColor3 = getArrowColor()
	ColorPreviewSwatch.ZIndex = 38
	ColorPreviewSwatch.Parent = ColorHeaderRow
	UIHelpers.addCorner(ColorPreviewSwatch, UDim.new(0, 5))
	UIHelpers.addStroke(ColorPreviewSwatch, Color3.new(1, 1, 1), 1, 0.75)

	local SVBox = Instance.new("Frame")
	SVBox.Name = "SaturationBrightnessBox"
	SVBox.Size = UDim2.new(1, 0, 0, 76)
	SVBox.BackgroundColor3 = Color3.fromHSV(Config.arrowHue, 1, 1)
	SVBox.ClipsDescendants = true
	SVBox.Active = true
	SVBox.LayoutOrder = 5
	SVBox.ZIndex = 37
	SVBox.Parent = card
	UIHelpers.addCorner(SVBox, UDim.new(0, 10))
	UIHelpers.addStroke(SVBox, Theme.SvBorder, 1, 0)

	do
		local SatOverlay = Instance.new("Frame")
		SatOverlay.Size = UDim2.fromScale(1, 1)
		SatOverlay.BackgroundColor3 = Color3.new(1, 1, 1)
		SatOverlay.BorderSizePixel = 0
		SatOverlay.ZIndex = 38
		SatOverlay.Parent = SVBox
		UIHelpers.addCorner(SatOverlay, UDim.new(0, 10))
		local satGrad = Instance.new("UIGradient")
		satGrad.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0), NumberSequenceKeypoint.new(1, 1) })
		satGrad.Rotation = 0
		satGrad.Parent = SatOverlay

		local ValOverlay = Instance.new("Frame")
		ValOverlay.Size = UDim2.fromScale(1, 1)
		ValOverlay.BackgroundColor3 = Color3.new(0, 0, 0)
		ValOverlay.BorderSizePixel = 0
		ValOverlay.ZIndex = 39
		ValOverlay.Parent = SVBox
		UIHelpers.addCorner(ValOverlay, UDim.new(0, 10))
		local valGrad = Instance.new("UIGradient")
		valGrad.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 0) })
		valGrad.Rotation = 90
		valGrad.Parent = ValOverlay
	end

	local function svCursorPos(s, v)
		return UDim2.new(s, math.round((0.5 - s) * 18), 1 - v, math.round((v - 0.5) * 18))
	end

	local SVCursor = Instance.new("Frame")
	SVCursor.Name = "SVCursor"
	SVCursor.AnchorPoint = Vector2.new(0.5, 0.5)
	SVCursor.Position = svCursorPos(Config.arrowSat, Config.arrowVal)
	SVCursor.Size = UDim2.fromOffset(12, 12)
	SVCursor.BackgroundColor3 = getArrowColor()
	SVCursor.ZIndex = 41
	SVCursor.Parent = SVBox
	UIHelpers.addCorner(SVCursor, UDim.new(1, 0))
	UIHelpers.addStroke(SVCursor, Color3.new(1, 1, 1), 2, 0)

	local HueRow = Instance.new("Frame")
	HueRow.Size = UDim2.new(1, 0, 0, 38)
	HueRow.BackgroundTransparency = 1
	HueRow.LayoutOrder = 6
	HueRow.ZIndex = 37
	HueRow.Parent = card

	do
		local HueLabel = Instance.new("TextLabel")
		HueLabel.Size = UDim2.new(0.5, 0, 0, 12)
		HueLabel.BackgroundTransparency = 1
		HueLabel.Font = Enum.Font.GothamMedium
		HueLabel.Text = "Hue"
		HueLabel.TextSize = 10
		HueLabel.TextColor3 = Theme.TextMuted
		HueLabel.TextXAlignment = Enum.TextXAlignment.Left
		HueLabel.ZIndex = 38
		HueLabel.Parent = HueRow
		UIHelpers.fitText(HueLabel, 8, 10)
	end

	local HueAngleLbl = Instance.new("TextLabel")
	HueAngleLbl.AnchorPoint = Vector2.new(1, 0)
	HueAngleLbl.Position = UDim2.fromScale(1, 0)
	HueAngleLbl.Size = UDim2.new(0.5, 0, 0, 12)
	HueAngleLbl.BackgroundTransparency = 1
	HueAngleLbl.Font = Enum.Font.Code
	HueAngleLbl.Text = string.format("%d°", math.round(Config.arrowHue * 360))
	HueAngleLbl.TextSize = 10
	HueAngleLbl.TextColor3 = Theme.Champagne
	HueAngleLbl.TextXAlignment = Enum.TextXAlignment.Right
	HueAngleLbl.ZIndex = 38
	HueAngleLbl.Parent = HueRow
	UIHelpers.fitText(HueAngleLbl, 8, 10)

	local HueHitbox = Instance.new("Frame")
	HueHitbox.Name = "HueHitbox"
	HueHitbox.Position = UDim2.fromOffset(0, 12)
	HueHitbox.Size = UDim2.new(1, 0, 0, 26)
	HueHitbox.BackgroundTransparency = 1
	HueHitbox.Active = true
	HueHitbox.ZIndex = 38
	HueHitbox.Parent = HueRow

	local HueTrack = Instance.new("Frame")
	HueTrack.Name = "HueTrack"
	HueTrack.AnchorPoint = Vector2.new(0.5, 0.5)
	HueTrack.Position = UDim2.fromScale(0.5, 0.5)
	HueTrack.Size = UDim2.new(1, -22, 0, 8)
	HueTrack.BackgroundColor3 = Color3.new(1, 1, 1)
	HueTrack.BorderSizePixel = 0
	HueTrack.ZIndex = 38
	HueTrack.Parent = HueHitbox
	UIHelpers.addCorner(HueTrack, UDim.new(1, 0))
	UIHelpers.addStroke(HueTrack, Color3.new(1, 1, 1), 1, 0.85)

	do
		local hueGrad = Instance.new("UIGradient")
		hueGrad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0 / 6, Color3.fromRGB(255, 0, 0)),
			ColorSequenceKeypoint.new(1 / 6, Color3.fromRGB(255, 255, 0)),
			ColorSequenceKeypoint.new(2 / 6, Color3.fromRGB(0, 255, 0)),
			ColorSequenceKeypoint.new(3 / 6, Color3.fromRGB(0, 255, 255)),
			ColorSequenceKeypoint.new(4 / 6, Color3.fromRGB(0, 0, 255)),
			ColorSequenceKeypoint.new(5 / 6, Color3.fromRGB(255, 0, 255)),
			ColorSequenceKeypoint.new(1,     Color3.fromRGB(255, 0, 0)),
		})
		hueGrad.Parent = HueTrack
	end

	local HueThumb = Instance.new("Frame")
	HueThumb.AnchorPoint = Vector2.new(0.5, 0.5)
	HueThumb.Position = UDim2.new(Config.arrowHue, 0, 0.5, 0)
	HueThumb.Size = UDim2.fromOffset(14, 14)
	HueThumb.BackgroundColor3 = Color3.fromHSV(Config.arrowHue, 1, 1)
	HueThumb.ZIndex = 40
	HueThumb.Parent = HueTrack
	UIHelpers.addCorner(HueThumb, UDim.new(1, 0))
	UIHelpers.addStroke(HueThumb, Color3.new(1, 1, 1), 1.5, 0.12)

	local TransRow = Instance.new("Frame")
	TransRow.Size = UDim2.new(1, 0, 0, 38)
	TransRow.BackgroundTransparency = 1
	TransRow.LayoutOrder = 7
	TransRow.ZIndex = 37
	TransRow.Parent = card

	local TransLabel = Instance.new("TextLabel")
	TransLabel.Size = UDim2.new(0.68, 0, 0, 12)
	TransLabel.BackgroundTransparency = 1
	TransLabel.Font = Enum.Font.GothamMedium
	TransLabel.Text = "Origin Transparency"
	TransLabel.TextSize = 10
	TransLabel.TextTruncate = Enum.TextTruncate.AtEnd
	TransLabel.TextColor3 = Theme.TextMuted
	TransLabel.TextXAlignment = Enum.TextXAlignment.Left
	TransLabel.ZIndex = 38
	TransLabel.Parent = TransRow
	UIHelpers.fitText(TransLabel, 8, 10)

	local TransValueLbl = Instance.new("TextLabel")
	TransValueLbl.AnchorPoint = Vector2.new(1, 0)
	TransValueLbl.Position = UDim2.fromScale(1, 0)
	TransValueLbl.Size = UDim2.new(0.32, 0, 0, 12)
	TransValueLbl.BackgroundTransparency = 1
	TransValueLbl.Font = Enum.Font.Code
	TransValueLbl.Text = string.format("%d%%", math.round(Config.arrowTransparency * 100))
	TransValueLbl.TextSize = 10
	TransValueLbl.TextColor3 = Theme.Champagne
	TransValueLbl.TextXAlignment = Enum.TextXAlignment.Right
	TransValueLbl.ZIndex = 38
	TransValueLbl.Parent = TransRow
	UIHelpers.fitText(TransValueLbl, 8, 10)

	local TransHitbox = Instance.new("Frame")
	TransHitbox.Name = "TransHitbox"
	TransHitbox.Position = UDim2.fromOffset(0, 12)
	TransHitbox.Size = UDim2.new(1, 0, 0, 26)
	TransHitbox.BackgroundTransparency = 1
	TransHitbox.Active = true
	TransHitbox.ZIndex = 38
	TransHitbox.Parent = TransRow

	local TransTrack = Instance.new("Frame")
	TransTrack.AnchorPoint = Vector2.new(0.5, 0.5)
	TransTrack.Position = UDim2.fromScale(0.5, 0.5)
	TransTrack.Size = UDim2.new(1, -22, 0, 8)
	TransTrack.BackgroundColor3 = Theme.AmoledBlack
	TransTrack.BackgroundTransparency = 0.15
	TransTrack.ZIndex = 38
	TransTrack.Parent = TransHitbox
	UIHelpers.addCorner(TransTrack, UDim.new(1, 0))
	UIHelpers.addStroke(TransTrack, Theme.BorderMuted, 1, 0.25)

	local TransFill = Instance.new("Frame")
	TransFill.Size = UDim2.new(Config.arrowTransparency, 0, 1, 0)
	TransFill.BackgroundColor3 = Color3.new(1, 1, 1)
	TransFill.BorderSizePixel = 0
	TransFill.ZIndex = 39
	TransFill.Parent = TransTrack
	UIHelpers.addCorner(TransFill, UDim.new(1, 0))
	UIHelpers.addMaroonGradient(TransFill, 0, Theme.BloodBright)

	local TransThumb = Instance.new("Frame")
	TransThumb.AnchorPoint = Vector2.new(0.5, 0.5)
	TransThumb.Position = UDim2.new(Config.arrowTransparency, 0, 0.5, 0)
	TransThumb.Size = UDim2.fromOffset(14, 14)
	TransThumb.BackgroundColor3 = Theme.BloodBright
	TransThumb.ZIndex = 40
	TransThumb.Parent = TransTrack
	UIHelpers.addCorner(TransThumb, UDim.new(1, 0))
	UIHelpers.addStroke(TransThumb, Color3.new(1, 1, 1), 1.5, 0.12)

	local ModeSection = Instance.new("Frame")
	ModeSection.Size = UDim2.new(1, 0, 0, 46)
	ModeSection.BackgroundTransparency = 1
	ModeSection.LayoutOrder = 8
	ModeSection.ZIndex = 37
	ModeSection.Parent = card

	local ModeTitleLbl = Instance.new("TextLabel")
	ModeTitleLbl.Size = UDim2.new(1, 0, 0, 12)
	ModeTitleLbl.BackgroundTransparency = 1
	ModeTitleLbl.Font = Enum.Font.GothamBold
	ModeTitleLbl.Text = "Arrow Weight"
	ModeTitleLbl.TextSize = 10
	ModeTitleLbl.TextColor3 = Theme.TextMuted
	ModeTitleLbl.TextXAlignment = Enum.TextXAlignment.Left
	ModeTitleLbl.ZIndex = 38
	ModeTitleLbl.Parent = ModeSection
	UIHelpers.fitText(ModeTitleLbl, 8, 10)

	local ModeTrack = Instance.new("Frame")
	ModeTrack.Position = UDim2.fromOffset(0, 18)
	ModeTrack.Size = UDim2.new(1, 0, 0, 28)
	ModeTrack.BackgroundColor3 = Theme.AmoledBlack
	ModeTrack.BackgroundTransparency = 0.20
	ModeTrack.ClipsDescendants = true
	ModeTrack.BorderSizePixel = 0
	ModeTrack.ZIndex = 37
	ModeTrack.Parent = ModeSection
	UIHelpers.addCorner(ModeTrack, UDim.new(0, 10))

	local ModePill = Instance.new("Frame")
	ModePill.Size = UDim2.new(1 / 3, -6, 1, -6)
	ModePill.Position = UDim2.new(0, 3, 0, 3)
	ModePill.BackgroundColor3 = Color3.new(1, 1, 1)
	ModePill.BorderSizePixel = 0
	ModePill.ZIndex = 38
	ModePill.Parent = ModeTrack
	UIHelpers.addCorner(ModePill, UDim.new(0, 8))
	UIHelpers.addMaroonGradient(ModePill, 0, Theme.BloodRed)

	local ModeBtns = {}
	local ARROW_MODES = { "Slim", "Sleek", "Bold" }
	local BOX_MODES   = { "Outline", "Tinted", "Solid" }
	for i = 1, 3 do
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(1 / 3, 0, 1, 0)
		b.Position = UDim2.new((i - 1) / 3, 0, 0, 0)
		b.BackgroundTransparency = 1
		b.Font = Enum.Font.GothamBold
		b.Text = ""
		b.TextSize = 10
		b.TextColor3 = Theme.TextMuted
		b.AutoButtonColor = false
		b.ZIndex = 39
		b.Parent = ModeTrack
		local bPad = Instance.new("UIPadding")
		bPad.PaddingLeft = UDim.new(0, 4)
		bPad.PaddingRight = UDim.new(0, 4)
		bPad.Parent = b
		UIHelpers.fitText(b, 8, 10)
		ModeBtns[i] = b
	end

	local function getActiveStopConfig()
		if activeTarget == "boxes" then
			if Config.boxGradient and boxStop == "end" then
				return Config.boxEndHue, Config.boxEndSat, Config.boxEndVal, Config.boxEndTransparency, getBoxEndColor()
			end
			return Config.boxHue, Config.boxSat, Config.boxVal, Config.boxTransparency, getBoxColor()
		else
			if Config.arrowGradient and arrowStop == "end" then
				return Config.arrowEndHue, Config.arrowEndSat, Config.arrowEndVal, Config.arrowEndTransparency, getArrowEndColor()
			end
			return Config.arrowHue, Config.arrowSat, Config.arrowVal, Config.arrowTransparency, getArrowColor()
		end
	end

	refreshAppearanceUI = function(instant)
		local isBoxes = (activeTarget == "boxes")
		local isGrad = isBoxes and Config.boxGradient or Config.arrowGradient
		local curStop = isBoxes and boxStop or arrowStop
		local isEnd = isGrad and (curStop == "end")
		local h, s, v, t, activeCol = getActiveStopConfig()

		applyTabSwatchColor(ArrowTabSwatch, ArrowTabGrad, Config.arrowGradient, getArrowColor(), getArrowEndColor())
		applyTabSwatchColor(BoxTabSwatch, BoxTabGrad, Config.boxGradient, getBoxColor(), getBoxEndColor())

		if isBoxes then
			MainGradChip.btn.Size = UDim2.new(0.5, -3, 1, 0)
			MainGradChip.setVisual(Config.boxGradient, "Box Gradient", instant)
			RotateEdgeChip.btn.Visible = true
			RotateEdgeChip.setVisual(Config.boxRotateGradient, "Rotate Edge", instant)
			StopSelector.startLbl.Text = "Side 1"
			StopSelector.endLbl.Text = "Side 2"
			StopSelector.startCorner.CornerRadius = UDim.new(0, 4)
			StopSelector.endCorner.CornerRadius = UDim.new(0, 4)
			StopSelector.startSwatch.BackgroundColor3 = getBoxColor()
			StopSelector.endSwatch.BackgroundColor3 = getBoxEndColor()
		else
			MainGradChip.btn.Size = UDim2.new(1, 0, 1, 0)
			MainGradChip.setVisual(Config.arrowGradient, "Arrows Gradient", instant)
			RotateEdgeChip.btn.Visible = false
			StopSelector.startLbl.Text = "Origin"
			StopSelector.endLbl.Text = "Tip"
			StopSelector.startCorner.CornerRadius = UDim.new(1, 0)
			StopSelector.endCorner.CornerRadius = UDim.new(1, 0)
			StopSelector.startSwatch.BackgroundColor3 = getArrowColor()
			StopSelector.endSwatch.BackgroundColor3 = getArrowEndColor()
		end

		StopSelector.track.Visible = isGrad
		if isGrad then
			local stopPos = isEnd and UDim2.new(0.5, 1, 0, 3) or UDim2.new(0, 3, 0, 3)
			if instant then
				StopSelector.highlight.Position = stopPos
				StopSelector.startLbl.TextColor3 = isEnd and Theme.TextMuted or Color3.new(1, 1, 1)
				StopSelector.endLbl.TextColor3 = isEnd and Color3.new(1, 1, 1) or Theme.TextMuted
			else
				UIHelpers.tween(StopSelector.highlight, Tweens.QUINT_FAST, { Position = stopPos }, "pos")
				UIHelpers.tween(StopSelector.startLbl, Tweens.QUART_FAST, { TextColor3 = isEnd and Theme.TextMuted or Color3.new(1, 1, 1) }, "col")
				UIHelpers.tween(StopSelector.endLbl, Tweens.QUART_FAST, { TextColor3 = isEnd and Color3.new(1, 1, 1) or Theme.TextMuted }, "col")
			end
		end

		if isBoxes then
			ColorTitleLbl.Text = isGrad and (isEnd and "Boxes Side 2" or "Boxes Side 1") or "Boxes Colour"
			TransLabel.Text = isGrad and (isEnd and "Side 2 Transparency" or "Side 1 Transparency") or "Boxes Transparency"
			ModeTitleLbl.Text = "Box Fill Style"
		else
			ColorTitleLbl.Text = isGrad and (isEnd and "Arrow Tip Colour" or "Arrow Origin Colour") or "Arrow Colour"
			TransLabel.Text = isGrad and (isEnd and "Tip Transparency" or "Origin Transparency") or "Arrow Transparency"
			ModeTitleLbl.Text = "Arrow Weight"
		end

		SVBox.BackgroundColor3 = Color3.fromHSV(h, 1, 1)
		SVCursor.BackgroundColor3 = activeCol
		HueThumb.BackgroundColor3 = Color3.fromHSV(h, 1, 1)
		ColorPreviewSwatch.BackgroundColor3 = activeCol
		ColorHexLbl.Text = string.format("#%02X%02X%02X", math.round(activeCol.R * 255), math.round(activeCol.G * 255), math.round(activeCol.B * 255))
		HueAngleLbl.Text = string.format("%d°", math.round(h * 360))
		TransValueLbl.Text = string.format("%d%%", math.round(t * 100))

		local modes = isBoxes and BOX_MODES or ARROW_MODES
		local curMode = isBoxes and Config.boxStyle or Config.arrowWeight
		local modeIdx = 2
		for idx, mName in ipairs(modes) do
			ModeBtns[idx].Text = mName
			local sel = (mName == curMode)
			if sel then
				modeIdx = idx
			end
			local col = sel and Color3.new(1, 1, 1) or Theme.TextMuted
			if instant then
				ModeBtns[idx].TextColor3 = col
			else
				UIHelpers.tween(ModeBtns[idx], Tweens.QUART_FAST, { TextColor3 = col }, "col")
			end
		end

		local targetPos = isBoxes and UDim2.new(0.5, 1, 0, 3) or UDim2.new(0, 3, 0, 3)
		local modePos = UDim2.new((modeIdx - 1) / 3, 3, 0, 3)
		local svPos = svCursorPos(s, v)
		if instant then
			TargetHighlight.Position = targetPos
			ArrowTabLbl.TextColor3 = isBoxes and Theme.TextMuted or Color3.new(1, 1, 1)
			BoxTabLbl.TextColor3 = isBoxes and Color3.new(1, 1, 1) or Theme.TextMuted
			ModePill.Position = modePos
			SVCursor.Position = svPos
			HueThumb.Position = UDim2.new(h, 0, 0.5, 0)
			TransFill.Size = UDim2.new(t, 0, 1, 0)
			TransThumb.Position = UDim2.new(t, 0, 0.5, 0)
		else
			UIHelpers.tween(TargetHighlight, Tweens.QUINT_FAST, { Position = targetPos }, "pos")
			UIHelpers.tween(ArrowTabLbl, Tweens.QUART_FAST, { TextColor3 = isBoxes and Theme.TextMuted or Color3.new(1, 1, 1) }, "col")
			UIHelpers.tween(BoxTabLbl, Tweens.QUART_FAST, { TextColor3 = isBoxes and Color3.new(1, 1, 1) or Theme.TextMuted }, "col")
			UIHelpers.tween(ModePill, Tweens.QUINT_FAST, { Position = modePos }, "pos")
			UIHelpers.tween(SVCursor, Tweens.QUART_FAST, { Position = svPos }, "pos")
			UIHelpers.tween(HueThumb, Tweens.QUART_FAST, { Position = UDim2.new(h, 0, 0.5, 0) }, "pos")
			UIHelpers.tween(TransFill, Tweens.QUART_FAST, { Size = UDim2.new(t, 0, 1, 0) }, "size")
			UIHelpers.tween(TransThumb, Tweens.QUART_FAST, { Position = UDim2.new(t, 0, 0.5, 0) }, "pos")
		end
	end

	refreshAppearanceUI(true)

	UIHelpers.bindSafeTap(ArrowTargetBtn, function()
		if activeTarget ~= "arrow" then
			activeTarget = "arrow"
			refreshAppearanceUI(false)
			if onLayoutStateChanged then
				onLayoutStateChanged()
			end
		end
	end)
	UIHelpers.bindSafeTap(BoxTargetBtn, function()
		if activeTarget ~= "boxes" then
			activeTarget = "boxes"
			refreshAppearanceUI(false)
			if onLayoutStateChanged then
				onLayoutStateChanged()
			end
		end
	end)
	for idx, btn in ipairs(ModeBtns) do
		UIHelpers.bindSafeTap(btn, function()
			if activeTarget == "boxes" then
				Config.boxStyle = BOX_MODES[idx]
			else
				Config.arrowWeight = ARROW_MODES[idx]
			end
			refreshAppearanceUI(false)
			Runtime.onSettingsVisualChanged(false)
			scheduleAutoSave()
		end)
	end

	local function bindPickerTrack(hitbox, thumb, restSize, hoverSize, applyFn, axisLock)
		UIHelpers.bindPointerDrag(hitbox, function(pos)
			UIHelpers.tween(thumb, Tweens.QUART_FAST, { Size = hoverSize }, "size")
			applyFn(pos)
		end, applyFn, function()
			UIHelpers.tween(thumb, Tweens.QUART_FAST, { Size = restSize }, "size")
			scheduleAutoSave()
		end, { blockScroll = true, insideScroll = true, axisLock = axisLock, dragSlop = 6 })
	end

	bindPickerTrack(SVBox, SVCursor, UDim2.fromOffset(12, 12), UDim2.fromOffset(15, 15), function(pos)
		local absPos, absSize = SVBox.AbsolutePosition, SVBox.AbsoluteSize
		if absSize.X <= 0 or absSize.Y <= 0 then
			return
		end
		local ns = math.clamp((pos.X - absPos.X) / absSize.X, 0, 1)
		local nv = 1 - math.clamp((pos.Y - absPos.Y) / absSize.Y, 0, 1)
		if activeTarget == "boxes" then
			if Config.boxGradient and boxStop == "end" then
				Config.boxEndSat, Config.boxEndVal = ns, nv
			else
				Config.boxSat, Config.boxVal = ns, nv
			end
		else
			if Config.arrowGradient and arrowStop == "end" then
				Config.arrowEndSat, Config.arrowEndVal = ns, nv
			else
				Config.arrowSat, Config.arrowVal = ns, nv
			end
		end
		refreshAppearanceUI(true)
		Runtime.onSettingsVisualChanged(true)
		scheduleAutoSave()
	end, "xy")

	bindPickerTrack(HueHitbox, HueThumb, UDim2.fromOffset(14, 14), UDim2.fromOffset(17, 17), function(pos)
		local absPos, absSize = HueTrack.AbsolutePosition, HueTrack.AbsoluteSize
		if absSize.X <= 0 then
			return
		end
		local nh = math.clamp((pos.X - absPos.X) / absSize.X, 0, 1)
		if activeTarget == "boxes" then
			if Config.boxGradient and boxStop == "end" then
				Config.boxEndHue = nh
			else
				Config.boxHue = nh
			end
		else
			if Config.arrowGradient and arrowStop == "end" then
				Config.arrowEndHue = nh
			else
				Config.arrowHue = nh
			end
		end
		refreshAppearanceUI(true)
		Runtime.onSettingsVisualChanged(true)
		scheduleAutoSave()
	end, "horizontal")

	bindPickerTrack(TransHitbox, TransThumb, UDim2.fromOffset(14, 14), UDim2.fromOffset(17, 17), function(pos)
		local absPos, absSize = TransTrack.AbsolutePosition, TransTrack.AbsoluteSize
		if absSize.X <= 0 then
			return
		end
		local nt = math.clamp((pos.X - absPos.X) / absSize.X, 0, 1)
		if activeTarget == "boxes" then
			if Config.boxGradient and boxStop == "end" then
				Config.boxEndTransparency = nt
			else
				Config.boxTransparency = nt
			end
		else
			if Config.arrowGradient and arrowStop == "end" then
				Config.arrowEndTransparency = nt
			else
				Config.arrowTransparency = nt
			end
		end
		refreshAppearanceUI(true)
		Runtime.onSettingsVisualChanged(true)
		scheduleAutoSave()
	end, "horizontal")

	return function()
		return (activeTarget == "boxes" and Config.boxGradient) or (activeTarget ~= "boxes" and Config.arrowGradient)
	end
end

local function buildEngineRatingCard(scrollBody, layoutOrder)
	local card = Instance.new("Frame")
	card.Name = "EngineRatingCard"
	card.Size = UDim2.new(1, 0, 0, 0)
	card.AutomaticSize = Enum.AutomaticSize.Y
	card.BackgroundColor3 = Theme.CardBg
	card.BackgroundTransparency = 0.14
	card.ClipsDescendants = true
	card.LayoutOrder = layoutOrder
	card.ZIndex = 36
	card.Parent = scrollBody
	UIHelpers.addCorner(card, UDim.new(0, 14))
	UIHelpers.addGradientStroke(card, 1, 0.25, 25, Theme.CardBorder, Theme.IslandBorder, Theme.CardBorder)

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.PaddingTop = UDim.new(0, 9)
	pad.PaddingBottom = UDim.new(0, 9)
	pad.Parent = card

	local list = Instance.new("UIListLayout")
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Padding = UDim.new(0, 7)
	list.Parent = card

	local titleRow = Instance.new("Frame")
	titleRow.Size = UDim2.new(1, 0, 0, 14)
	titleRow.BackgroundTransparency = 1
	titleRow.LayoutOrder = 1
	titleRow.ZIndex = 37
	titleRow.Parent = card

	local pip = Instance.new("Frame")
	pip.AnchorPoint = Vector2.new(0, 0.5)
	pip.Position = UDim2.new(0, 0, 0.5, 0)
	pip.Size = UDim2.fromOffset(4, 4)
	pip.BackgroundColor3 = Theme.Champagne
	pip.BorderSizePixel = 0
	pip.ZIndex = 37
	pip.Parent = titleRow
	UIHelpers.addCorner(pip, UDim.new(1, 0))

	local titleLbl = Instance.new("TextLabel")
	titleLbl.Size = UDim2.new(0.6, -10, 1, 0)
	titleLbl.Position = UDim2.fromOffset(10, 0)
	titleLbl.BackgroundTransparency = 1
	titleLbl.Font = Enum.Font.GothamBold
	titleLbl.Text = "Bot Rating"
	titleLbl.TextSize = 10
	titleLbl.TextTruncate = Enum.TextTruncate.AtEnd
	titleLbl.TextColor3 = Theme.TextMuted
	titleLbl.TextXAlignment = Enum.TextXAlignment.Left
	titleLbl.ZIndex = 37
	titleLbl.Parent = titleRow
	UIHelpers.fitText(titleLbl, 8, 10)

	local tierLbl = Instance.new("TextLabel")
	tierLbl.AnchorPoint = Vector2.new(1, 0.5)
	tierLbl.Position = UDim2.new(1, 0, 0.5, 0)
	tierLbl.Size = UDim2.new(0.4, 0, 1, 0)
	tierLbl.BackgroundTransparency = 1
	tierLbl.Font = Enum.Font.Code
	tierLbl.Text = "1200 ELO"
	tierLbl.TextSize = 10
	tierLbl.TextColor3 = Theme.Champagne
	tierLbl.TextXAlignment = Enum.TextXAlignment.Right
	tierLbl.ZIndex = 37
	tierLbl.Parent = titleRow
	UIHelpers.fitText(tierLbl, 8, 10)

	local tray = Instance.new("Frame")
	tray.Size = UDim2.new(1, 0, 0, 61)
	tray.AutomaticSize = Enum.AutomaticSize.Y
	tray.BackgroundColor3 = Theme.AmoledBlack
	tray.BackgroundTransparency = 0.20
	tray.ClipsDescendants = true
	tray.BorderSizePixel = 0
	tray.LayoutOrder = 2
	tray.ZIndex = 37
	tray.Parent = card
	UIHelpers.addCorner(tray, UDim.new(0, 10))

	local trayPad = Instance.new("UIPadding")
	trayPad.PaddingLeft = UDim.new(0, 4)
	trayPad.PaddingRight = UDim.new(0, 4)
	trayPad.PaddingTop = UDim.new(0, 4)
	trayPad.PaddingBottom = UDim.new(0, 4)
	trayPad.Parent = tray

	local grid = Instance.new("UIGridLayout")
	grid.CellSize = UDim2.new(1 / 3, -3, 0, 25)
	grid.CellPadding = UDim2.fromOffset(4, 3)
	grid.FillDirection = Enum.FillDirection.Horizontal
	grid.SortOrder = Enum.SortOrder.LayoutOrder
	grid.Parent = tray

	local btns = {}
	Config.botRating = normalizeBotRating(Config.botRating)

	local function refresh(instant)
		tierLbl.Text = string.format("%d ELO", Config.botRating)
		for idx, ratingVal in ipairs(VALID_BOT_RATINGS) do
			local item = btns[idx]
			local active = (Config.botRating == ratingVal)
			local targetTextCol = active and Color3.new(1, 1, 1) or Theme.TextMuted
			local targetBgTrans = active and 0 or 1
			local targetStrokeTrans = active and 0.15 or 1
			if instant then
				item.btn.TextColor3 = targetTextCol
				item.fill.BackgroundTransparency = targetBgTrans
				item.stroke.Transparency = targetStrokeTrans
			else
				UIHelpers.tween(item.btn, Tweens.QUART_FAST, { TextColor3 = targetTextCol }, "col")
				UIHelpers.tween(item.fill, Tweens.QUART_FAST, { BackgroundTransparency = targetBgTrans }, "bg")
				UIHelpers.tween(item.stroke, Tweens.QUART_FAST, { Transparency = targetStrokeTrans }, "stroke")
			end
		end
	end

	for idx, ratingVal in ipairs(VALID_BOT_RATINGS) do
		local cell = Instance.new("Frame")
		cell.Name = "RatingCell_" .. tostring(ratingVal)
		cell.LayoutOrder = idx
		cell.BackgroundTransparency = 1
		cell.ZIndex = 38
		cell.Parent = tray

		local fill = Instance.new("Frame")
		fill.Position = UDim2.fromOffset(1, 1)
		fill.Size = UDim2.new(1, -2, 1, -2)
		fill.BackgroundColor3 = Color3.new(1, 1, 1)
		fill.BackgroundTransparency = 1
		fill.BorderSizePixel = 0
		fill.ZIndex = 38
		fill.Parent = cell
		UIHelpers.addCorner(fill, UDim.new(0, 8))
		UIHelpers.addMaroonGradient(fill, 0, Theme.BloodRed)
		local stroke = UIHelpers.addStroke(fill, Theme.BloodBright, 1, 1)

		local b = Instance.new("TextButton")
		b.Name = "Rating_" .. tostring(ratingVal)
		b.Size = UDim2.fromScale(1, 1)
		b.BackgroundTransparency = 1
		b.Font = Enum.Font.GothamBold
		b.Text = tostring(ratingVal)
		b.TextSize = 10
		b.TextColor3 = Theme.TextMuted
		b.AutoButtonColor = false
		b.ZIndex = 39
		b.Parent = cell
		local bPad = Instance.new("UIPadding")
		bPad.PaddingLeft = UDim.new(0, 3)
		bPad.PaddingRight = UDim.new(0, 3)
		bPad.Parent = b
		UIHelpers.fitText(b, 8, 10)
		btns[idx] = { btn = b, fill = fill, stroke = stroke }

		UIHelpers.bindSafeTap(b, function()
			if Config.botRating ~= ratingVal then
				Config.botRating = ratingVal
				refresh(false)
				Runtime.onEngineRatingChanged()
				scheduleAutoSave()
			end
		end)
	end

	refresh(true)
	return card
end

local function buildNumericSliderRow(parent, layoutOrder, labelText, minVal, maxVal, stepVal, formatFn, getVal, setVal, onAfterChange, snapToStep)
	local row = Instance.new("Frame")
	row.Size = UDim2.new(1, 0, 0, 44)
	row.BackgroundTransparency = 1
	row.ClipsDescendants = true
	row.LayoutOrder = layoutOrder
	row.ZIndex = 37
	row.Parent = parent

	local topRow = Instance.new("Frame")
	topRow.Size = UDim2.new(1, 0, 0, 14)
	topRow.BackgroundTransparency = 1
	topRow.ClipsDescendants = true
	topRow.ZIndex = 38
	topRow.Parent = row

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(0.66, -4, 1, 0)
	lbl.BackgroundTransparency = 1
	lbl.Font = Enum.Font.GothamMedium
	lbl.Text = labelText
	lbl.TextSize = 10
	lbl.TextColor3 = Theme.TextMuted
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.ZIndex = 38
	lbl.Parent = topRow
	UIHelpers.fitText(lbl, 7, 10)

	local valLbl = Instance.new("TextLabel")
	valLbl.AnchorPoint = Vector2.new(1, 0)
	valLbl.Position = UDim2.fromScale(1, 0)
	valLbl.Size = UDim2.new(0.34, 0, 1, 0)
	valLbl.BackgroundTransparency = 1
	valLbl.Font = Enum.Font.Code
	valLbl.Text = formatFn(getVal())
	valLbl.TextSize = 10
	valLbl.TextColor3 = Theme.Champagne
	valLbl.TextXAlignment = Enum.TextXAlignment.Right
	valLbl.ZIndex = 38
	valLbl.Parent = topRow
	UIHelpers.fitText(valLbl, 7, 10)

	local controlsRow = Instance.new("Frame")
	controlsRow.Position = UDim2.fromOffset(0, 16)
	controlsRow.Size = UDim2.new(1, 0, 0, 26)
	controlsRow.BackgroundTransparency = 1
	controlsRow.ZIndex = 38
	controlsRow.Parent = row

	local function makeStepBtn(name, xScale, xOff, text)
		local b = Instance.new("TextButton")
		b.Name = name
		b.AnchorPoint = Vector2.new(xScale, 0.5)
		b.Position = UDim2.new(xScale, xOff, 0.5, 0)
		b.Size = UDim2.fromOffset(22, 20)
		b.BackgroundColor3 = Theme.AmoledBlack
		b.BackgroundTransparency = 0.15
		b.Font = Enum.Font.GothamBold
		b.Text = text
		b.TextSize = 11
		b.TextColor3 = Theme.TextPrimary
		b.AutoButtonColor = false
		b.ZIndex = 39
		b.Parent = controlsRow
		UIHelpers.fitText(b, 8, 11)
		UIHelpers.addCorner(b, UDim.new(0, 6))
		UIHelpers.addStroke(b, Theme.BorderMuted, 1, 0.25)
		return b
	end

	local minusBtn = makeStepBtn("MinusBtn", 0, 1, "-")
	local plusBtn = makeStepBtn("PlusBtn", 1, -1, "+")

	local hitbox = Instance.new("Frame")
	hitbox.Position = UDim2.fromOffset(27, 0)
	hitbox.Size = UDim2.new(1, -54, 1, 0)
	hitbox.BackgroundTransparency = 1
	hitbox.Active = true
	hitbox.ZIndex = 38
	hitbox.Parent = controlsRow

	local track = Instance.new("Frame")
	track.AnchorPoint = Vector2.new(0.5, 0.5)
	track.Position = UDim2.fromScale(0.5, 0.5)
	track.Size = UDim2.new(1, -22, 0, 8)
	track.BackgroundColor3 = Theme.AmoledBlack
	track.BackgroundTransparency = 0.15
	track.ZIndex = 38
	track.Parent = hitbox
	UIHelpers.addCorner(track, UDim.new(1, 0))
	UIHelpers.addStroke(track, Theme.BorderMuted, 1, 0.25)

	local fill = Instance.new("Frame")
	fill.Size = UDim2.fromScale(0, 1)
	fill.BackgroundColor3 = Color3.new(1, 1, 1)
	fill.BorderSizePixel = 0
	fill.ZIndex = 39
	fill.Parent = track
	UIHelpers.addCorner(fill, UDim.new(1, 0))
	UIHelpers.addMaroonGradient(fill, 0, Theme.BloodBright)

	local thumb = Instance.new("Frame")
	thumb.AnchorPoint = Vector2.new(0.5, 0.5)
	thumb.Position = UDim2.fromScale(0, 0.5)
	thumb.Size = UDim2.fromOffset(14, 14)
	thumb.BackgroundColor3 = Theme.BloodBright
	thumb.ZIndex = 40
	thumb.Parent = track
	UIHelpers.addCorner(thumb, UDim.new(1, 0))
	UIHelpers.addStroke(thumb, Color3.new(1, 1, 1), 1.5, 0.12)

	local function refresh(instant)
		local cur = math.clamp(getVal(), minVal, maxVal)
		local ratio = (maxVal > minVal) and ((cur - minVal) / (maxVal - minVal)) or 0
		valLbl.Text = formatFn(cur)
		if instant then
			fill.Size = UDim2.new(ratio, 0, 1, 0)
			thumb.Position = UDim2.new(ratio, 0, 0.5, 0)
		else
			UIHelpers.tween(fill, Tweens.QUART_FAST, { Size = UDim2.new(ratio, 0, 1, 0) }, "size")
			UIHelpers.tween(thumb, Tweens.QUART_FAST, { Position = UDim2.new(ratio, 0, 0.5, 0) }, "pos")
		end
	end

	local function commit(nextVal, instant)
		if snapToStep and stepVal and stepVal > 0 then
			nextVal = minVal + math.floor((nextVal - minVal) / stepVal + 0.5) * stepVal
		end
		local clamped = math.clamp(math.round(nextVal), minVal, maxVal)
		local prev = getVal()
		setVal(clamped)
		refresh(instant)
		if clamped ~= prev and onAfterChange then
			onAfterChange(clamped)
		end
	end

	local function applyFromPos(pos)
		local absPos, absSize = track.AbsolutePosition, track.AbsoluteSize
		if absSize.X <= 0 then
			return
		end
		local r = math.clamp((pos.X - absPos.X) / absSize.X, 0, 1)
		commit(minVal + r * (maxVal - minVal), true)
	end

	UIHelpers.bindPointerDrag(hitbox, function(pos)
		UIHelpers.tween(thumb, Tweens.QUART_FAST, { Size = UDim2.fromOffset(17, 17) }, "size")
		applyFromPos(pos)
	end, applyFromPos, function()
		UIHelpers.tween(thumb, Tweens.QUART_FAST, { Size = UDim2.fromOffset(14, 14) }, "size")
		scheduleAutoSave()
	end, { blockScroll = true, insideScroll = true, axisLock = "horizontal", dragSlop = 6 })

	UIHelpers.bindSafeTap(minusBtn, function()
		commit(getVal() - stepVal, false)
		scheduleAutoSave()
	end)
	UIHelpers.bindSafeTap(plusBtn, function()
		commit(getVal() + stepVal, false)
		scheduleAutoSave()
	end)

	refresh(true)
	return { refresh = refresh }
end

local function buildEngineSwitcherCard(parent, layoutOrder, onModeChanged)
	local card = Instance.new("Frame")
	card.Name = "EngineSwitcherCard"
	card.Size = UDim2.new(1, 0, 0, 0)
	card.AutomaticSize = Enum.AutomaticSize.Y
	card.BackgroundColor3 = Theme.CardBg
	card.BackgroundTransparency = 0.14
	card.ClipsDescendants = true
	card.LayoutOrder = layoutOrder
	card.ZIndex = 36
	card.Parent = parent
	UIHelpers.addCorner(card, UDim.new(0, 14))
	UIHelpers.addGradientStroke(card, 1, 0.25, 25, Theme.CardBorder, Theme.IslandBorder, Theme.CardBorder)

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.PaddingTop = UDim.new(0, 10)
	pad.PaddingBottom = UDim.new(0, 10)
	pad.Parent = card

	local list = Instance.new("UIListLayout")
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Padding = UDim.new(0, 8)
	list.Parent = card

	local titleRow = Instance.new("Frame")
	titleRow.Size = UDim2.new(1, 0, 0, 14)
	titleRow.BackgroundTransparency = 1
	titleRow.LayoutOrder = 1
	titleRow.ZIndex = 37
	titleRow.Parent = card

	local pip = Instance.new("Frame")
	pip.AnchorPoint = Vector2.new(0, 0.5)
	pip.Position = UDim2.new(0, 0, 0.5, 0)
	pip.Size = UDim2.fromOffset(4, 4)
	pip.BackgroundColor3 = Theme.Champagne
	pip.BorderSizePixel = 0
	pip.ZIndex = 37
	pip.Parent = titleRow
	UIHelpers.addCorner(pip, UDim.new(1, 0))

	local titleLbl = Instance.new("TextLabel")
	titleLbl.Size = UDim2.new(0.55, -10, 1, 0)
	titleLbl.Position = UDim2.fromOffset(10, 0)
	titleLbl.BackgroundTransparency = 1
	titleLbl.Font = Enum.Font.GothamBold
	titleLbl.Text = "Active Engine"
	titleLbl.TextSize = 10
	titleLbl.TextColor3 = Theme.TextMuted
	titleLbl.TextXAlignment = Enum.TextXAlignment.Left
	titleLbl.ZIndex = 37
	titleLbl.Parent = titleRow
	UIHelpers.fitText(titleLbl, 8, 10)

	local modeLbl = Instance.new("TextLabel")
	modeLbl.AnchorPoint = Vector2.new(1, 0.5)
	modeLbl.Position = UDim2.new(1, 0, 0.5, 0)
	modeLbl.Size = UDim2.new(0.45, 0, 1, 0)
	modeLbl.BackgroundTransparency = 1
	modeLbl.Font = Enum.Font.Code
	modeLbl.Text = "LOCAL VORTEX"
	modeLbl.TextSize = 10
	modeLbl.TextColor3 = Theme.Champagne
	modeLbl.TextXAlignment = Enum.TextXAlignment.Right
	modeLbl.ZIndex = 37
	modeLbl.Parent = titleRow
	UIHelpers.fitText(modeLbl, 8, 10)

	local track = Instance.new("Frame")
	track.Size = UDim2.new(1, 0, 0, 32)
	track.BackgroundColor3 = Theme.AmoledBlack
	track.BackgroundTransparency = 0.20
	track.ClipsDescendants = true
	track.BorderSizePixel = 0
	track.LayoutOrder = 2
	track.ZIndex = 37
	track.Parent = card
	UIHelpers.addCorner(track, UDim.new(0, 10))

	local pill = Instance.new("Frame")
	pill.Size = UDim2.new(0.5, -4, 1, -6)
	pill.Position = UDim2.new(0, 3, 0, 3)
	pill.BackgroundColor3 = Color3.new(1, 1, 1)
	pill.BorderSizePixel = 0
	pill.ZIndex = 38
	pill.Parent = track
	UIHelpers.addCorner(pill, UDim.new(0, 8))
	UIHelpers.addMaroonGradient(pill, 0, Theme.BloodRed)

	local function makeEngineBtn(name, xScale, text)
		local b = Instance.new("TextButton")
		b.Name = name
		b.Size = UDim2.new(0.5, 0, 1, 0)
		b.Position = UDim2.new(xScale, 0, 0, 0)
		b.BackgroundTransparency = 1
		b.Font = Enum.Font.GothamBold
		b.Text = text
		b.TextSize = 10
		b.TextColor3 = Theme.TextMuted
		b.AutoButtonColor = false
		b.ZIndex = 39
		b.Parent = track
		local bPad = Instance.new("UIPadding")
		bPad.PaddingLeft = UDim.new(0, 6)
		bPad.PaddingRight = UDim.new(0, 6)
		bPad.Parent = b
		UIHelpers.fitText(b, 8, 10)
		return b
	end

	local vortexBtn = makeEngineBtn("Engine_Vortex", 0, "Local (Vortex)")
	local sfBtn = makeEngineBtn("Engine_Stockfish", 0.5, "Stockfish")

	local function refresh(instant)
		local isSf = (Config.engineMode == "Stockfish")
		modeLbl.Text = isSf and "REMOTE STOCKFISH" or "LOCAL VORTEX"
		local targetPos = isSf and UDim2.new(0.5, 1, 0, 3) or UDim2.new(0, 3, 0, 3)
		local vCol = isSf and Theme.TextMuted or Color3.new(1, 1, 1)
		local sCol = isSf and Color3.new(1, 1, 1) or Theme.TextMuted
		if instant then
			pill.Position = targetPos
			vortexBtn.TextColor3 = vCol
			sfBtn.TextColor3 = sCol
		else
			UIHelpers.tween(pill, Tweens.QUINT_FAST, { Position = targetPos }, "pos")
			UIHelpers.tween(vortexBtn, Tweens.QUART_FAST, { TextColor3 = vCol }, "col")
			UIHelpers.tween(sfBtn, Tweens.QUART_FAST, { TextColor3 = sCol }, "col")
		end
	end

	local function selectMode(nextMode)
		local normalized = normalizeEngineMode(nextMode)
		if Config.engineMode ~= normalized then
			Config.engineMode = normalized
			refresh(false)
			Runtime.onEngineConfigChanged()
			if onModeChanged then
				onModeChanged(normalized)
			end
			scheduleAutoSave()
		end
	end

	UIHelpers.bindSafeTap(vortexBtn, function()
		selectMode("Vortex")
	end)
	UIHelpers.bindSafeTap(sfBtn, function()
		selectMode("Stockfish")
	end)

	refresh(true)
	return card
end

local function buildStockfishSettingsCard(parent, layoutOrder)
	local card = Instance.new("Frame")
	card.Name = "StockfishSettingsCard"
	card.Size = UDim2.new(1, 0, 0, 0)
	card.AutomaticSize = Enum.AutomaticSize.Y
	card.BackgroundColor3 = Theme.CardBg
	card.BackgroundTransparency = 0.14
	card.ClipsDescendants = true
	card.LayoutOrder = layoutOrder
	card.ZIndex = 36
	card.Parent = parent
	UIHelpers.addCorner(card, UDim.new(0, 14))
	UIHelpers.addGradientStroke(card, 1, 0.25, 25, Theme.CardBorder, Theme.IslandBorder, Theme.CardBorder)

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.PaddingTop = UDim.new(0, 10)
	pad.PaddingBottom = UDim.new(0, 10)
	pad.Parent = card

	local list = Instance.new("UIListLayout")
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Padding = UDim.new(0, 8)
	list.Parent = card

	local headerRow = Instance.new("Frame")
	headerRow.Size = UDim2.new(1, 0, 0, 16)
	headerRow.BackgroundTransparency = 1
	headerRow.LayoutOrder = 1
	headerRow.ZIndex = 37
	headerRow.Parent = card

	local pip = Instance.new("Frame")
	pip.AnchorPoint = Vector2.new(0, 0.5)
	pip.Position = UDim2.new(0, 0, 0.5, 0)
	pip.Size = UDim2.fromOffset(4, 4)
	pip.BackgroundColor3 = Theme.Champagne
	pip.BorderSizePixel = 0
	pip.ZIndex = 37
	pip.Parent = headerRow
	UIHelpers.addCorner(pip, UDim.new(1, 0))

	local titleLbl = Instance.new("TextLabel")
	titleLbl.Size = UDim2.new(0.52, -10, 1, 0)
	titleLbl.Position = UDim2.fromOffset(10, 0)
	titleLbl.BackgroundTransparency = 1
	titleLbl.Font = Enum.Font.GothamBold
	titleLbl.Text = "Stockfish"
	titleLbl.TextSize = 10
	titleLbl.TextColor3 = Theme.TextMuted
	titleLbl.TextXAlignment = Enum.TextXAlignment.Left
	titleLbl.ZIndex = 37
	titleLbl.Parent = headerRow
	UIHelpers.fitText(titleLbl, 8, 10)

	local ceilingLbl = Instance.new("TextLabel")
	ceilingLbl.AnchorPoint = Vector2.new(1, 0.5)
	ceilingLbl.Position = UDim2.new(1, 0, 0.5, 0)
	ceilingLbl.Size = UDim2.new(0.48, 0, 1, 0)
	ceilingLbl.BackgroundTransparency = 1
	ceilingLbl.Font = Enum.Font.Code
	ceilingLbl.TextSize = 9
	ceilingLbl.TextColor3 = Theme.Champagne
	ceilingLbl.TextXAlignment = Enum.TextXAlignment.Right
	ceilingLbl.ZIndex = 37
	ceilingLbl.Parent = headerRow
	UIHelpers.fitText(ceilingLbl, 8, 9)

	local function refreshSummary()
		ceilingLbl.Text = string.format("D%d · %s", Config.stockfishDepth, formatThinkTime(Config.stockfishMovetime))
	end

	-- Apply depth/think-time changes to the engine only after the slider settles.
	local applyToken = 0
	local function scheduleEngineApply()
		applyToken += 1
		local token = applyToken
		task.delay(0.7, function()
			if token ~= applyToken or Runtime.IsDestroyed then
				return
			end
			local applied = sfSettings()
			if applied.depth ~= Config.stockfishDepth or applied.movetime ~= Config.stockfishMovetime then
				applied.depth = Config.stockfishDepth
				applied.movetime = Config.stockfishMovetime
				Runtime.onEngineConfigChanged()
			end
		end)
	end

	buildNumericSliderRow(card, 2, "Search Depth (1-50)", STOCKFISH_MIN_DEPTH, STOCKFISH_MAX_DEPTH, 1, function(v)
		return string.format("Depth %d", v)
	end, function()
		return Config.stockfishDepth
	end, function(v)
		sfSettings()
		Config.stockfishDepth = normalizeStockfishDepth(v)
	end, function()
		refreshSummary()
		scheduleEngineApply()
	end)

	buildNumericSliderRow(card, 3, "Think Time (0.05-50 s)", 1, #THINK_TIME_PRESETS, 1, function(i)
		return formatThinkTime(THINK_TIME_PRESETS[math.clamp(math.round(i), 1, #THINK_TIME_PRESETS)])
	end, function()
		return nearestThinkTimeIndex(Config.stockfishMovetime)
	end, function(i)
		sfSettings()
		Config.stockfishMovetime = THINK_TIME_PRESETS[math.clamp(math.round(i), 1, #THINK_TIME_PRESETS)]
	end, function()
		refreshSummary()
		scheduleEngineApply()
	end)

	local healthRow = Instance.new("Frame")
	healthRow.Size = UDim2.new(1, 0, 0, 24)
	healthRow.BackgroundColor3 = Theme.AmoledBlack
	healthRow.BackgroundTransparency = 0.22
	healthRow.ClipsDescendants = true
	healthRow.LayoutOrder = 5
	healthRow.ZIndex = 37
	healthRow.Parent = card
	UIHelpers.addCorner(healthRow, UDim.new(0, 8))
	UIHelpers.addStroke(healthRow, Theme.BorderMuted, 1, 0.35)

	local hostLbl = Instance.new("TextLabel")
	hostLbl.Position = UDim2.fromOffset(8, 0)
	hostLbl.Size = UDim2.new(1, -68, 1, 0)
	hostLbl.BackgroundTransparency = 1
	hostLbl.Font = Enum.Font.Code
	hostLbl.Text = STOCKFISH_HOST
	hostLbl.TextSize = 9
	hostLbl.TextTruncate = Enum.TextTruncate.AtEnd
	hostLbl.TextColor3 = Theme.TextMuted
	hostLbl.TextXAlignment = Enum.TextXAlignment.Left
	hostLbl.ZIndex = 38
	hostLbl.Parent = healthRow
	UIHelpers.fitText(hostLbl, 7, 9)

	local pingBtn = Instance.new("TextButton")
	pingBtn.Name = "StockfishHealthButton"
	pingBtn.AnchorPoint = Vector2.new(1, 0.5)
	pingBtn.Position = UDim2.new(1, -4, 0.5, 0)
	pingBtn.Size = UDim2.fromOffset(56, 18)
	pingBtn.BackgroundColor3 = Theme.CloseBg
	pingBtn.Font = Enum.Font.GothamBold
	pingBtn.Text = "Check"
	pingBtn.TextSize = 9
	pingBtn.TextColor3 = Theme.Champagne
	pingBtn.AutoButtonColor = false
	pingBtn.ZIndex = 39
	pingBtn.Parent = healthRow
	local pingPad = Instance.new("UIPadding")
	pingPad.PaddingLeft = UDim.new(0, 3)
	pingPad.PaddingRight = UDim.new(0, 3)
	pingPad.Parent = pingBtn
	UIHelpers.fitText(pingBtn, 7, 9)
	UIHelpers.addCorner(pingBtn, UDim.new(0, 6))
	UIHelpers.addStroke(pingBtn, Theme.CloseBorder, 1, 0.1)

	local pingBusy = false
	UIHelpers.bindSafeTap(pingBtn, function()
		if pingBusy then
			return
		end
		pingBusy = true
		pingBtn.Text = "..."
		hostLbl.Text = "Checking /health..."
		Runtime.checkStockfishHealth(function(okHealth, labelText)
			pingBusy = false
			if Runtime.IsDestroyed then
				return
			end
			pingBtn.Text = okHealth and "OK" or "Retry"
			hostLbl.Text = labelText or (okHealth and "Stockfish Online" or "Unreachable")
			hostLbl.TextColor3 = okHealth and Theme.Champagne or Theme.SubtitleCoral
		end)
	end)

	refreshSummary()
	return card
end

local function buildSettingsTabContent(settingsPage, onEngineSwitched)
	local vortexCard
	local stockfishCard

	local function syncEngineCards()
		local isSf = (Config.engineMode == "Stockfish")
		if vortexCard then
			vortexCard.Visible = not isSf
		end
		if stockfishCard then
			stockfishCard.Visible = isSf
		end
		if onEngineSwitched then
			onEngineSwitched()
		end
	end

	buildEngineSwitcherCard(settingsPage, 1, function()
		syncEngineCards()
	end)
	vortexCard = buildEngineRatingCard(settingsPage, 2)
	stockfishCard = buildStockfishSettingsCard(settingsPage, 3)
	buildCheckboxButton(settingsPage, UDim2.new(1, 0, 0, 34), nil, 4, "Auto Save Settings", Config.autoSave, function(enabled)
		Config.autoSave = enabled
		saveSettingsImmediate()
	end)
	syncEngineCards()
end

local function buildDynamicIsland()
	-- The collapsed pill is 15% smaller than the original 132x36 layout.
	local COLLAPSED_SIZE = UDim2.fromOffset(112.2, 30.6)
	local COLLAPSED_RADIUS = UDim.new(0, 15.3)
	local EXPANDED_RADIUS = UDim.new(0, 22)
	-- Expanded width is intentionally fixed; only the height follows content.
	local EXPANDED_WIDTH = 344

	local Island = Instance.new("Frame")
	Island.Name = "DynamicIsland"
	Island.AnchorPoint = Vector2.new(0.5, 0)
	Island.Position = UDim2.new(0.5, 0, 0, UIHelpers.getIslandTopOffset())
	Island.Size = COLLAPSED_SIZE
	Island.BackgroundColor3 = Theme.AmoledBlack
	Island.BackgroundTransparency = 0.14
	Island.ClipsDescendants = true
	Island.Active = true
	Island.ZIndex = 30
	Island.Parent = ScreenGui

	local IslandCorner = UIHelpers.addCorner(Island, COLLAPSED_RADIUS)
	local IslandStroke = UIHelpers.addGradientStroke(Island, 1.3, 0.10, 35, Theme.BloodBright, Theme.IslandBorder, Theme.Champagne)
	local IslandGlow = UIHelpers.addRadiantOverlay(Island, 31, 0.84, Theme.BloodRed, COLLAPSED_RADIUS)
	local IslandGlowCorner = IslandGlow:FindFirstChildOfClass("UICorner")

	local CollapsedHitbox = Instance.new("TextButton")
	CollapsedHitbox.Name = "DynamicIslandButton"
	CollapsedHitbox.Size = UDim2.fromScale(1, 1)
	CollapsedHitbox.BackgroundTransparency = 1
	CollapsedHitbox.Text = ""
	CollapsedHitbox.AutoButtonColor = false
	CollapsedHitbox.ZIndex = 32
	CollapsedHitbox.Parent = Island

	local CollapsedHoverFill = Instance.new("Frame")
	CollapsedHoverFill.Size = UDim2.fromScale(1, 1)
	CollapsedHoverFill.BackgroundColor3 = Theme.MaroonDark
	CollapsedHoverFill.BackgroundTransparency = 1
	CollapsedHoverFill.ZIndex = 31
	CollapsedHoverFill.Parent = CollapsedHitbox
	UIHelpers.addCorner(CollapsedHoverFill, COLLAPSED_RADIUS)

	-- One shared title instance morphs from the collapsed pill into the
	-- expanded header. Its font is 1.4x the previous collapsed/header sizes.
	-- Both title states are 10% smaller than the previous 17/20 px sizes.
	local COLLAPSED_TITLE_SIZE = 15.3
	local EXPANDED_TITLE_FONT_SIZE = 18
	local titleWidth = 96
	if Services.TextService then
		local ok, bounds = pcall(function()
			return Services.TextService:GetTextSize(
				"TEAM AKI",
				Enum.Font.GothamBold,
				EXPANDED_TITLE_FONT_SIZE,
				Vector2.new(240, 32)
			)
		end)
		if ok and typeof(bounds) == "Vector2" then
			titleWidth = math.ceil(bounds.X + 8)
		end
	end
	-- Anchor the compact title by its true center so it remains optically
	-- centered even when the measured text width changes slightly by device.
	-- Keep the title's X/Y coordinates in pixel offsets in both states.
	-- Scale-based coordinates drift while the island's width and height animate.
	local collapsedTitlePosition = UDim2.fromOffset(COLLAPSED_SIZE.X.Offset / 2, COLLAPSED_SIZE.Y.Offset / 2)
	local collapsedTitleSize = UDim2.fromOffset(titleWidth, COLLAPSED_SIZE.Y.Offset)

	local MorphTitle = Instance.new("TextLabel")
	MorphTitle.Name = "TeamAkiMorphTitle"
	MorphTitle.AnchorPoint = Vector2.new(0.5, 0.5)
	MorphTitle.Position = collapsedTitlePosition
	MorphTitle.Size = collapsedTitleSize
	MorphTitle.BackgroundTransparency = 1
	MorphTitle.Font = Enum.Font.GothamBold
	MorphTitle.Text = "TEAM AKI"
	MorphTitle.TextSize = COLLAPSED_TITLE_SIZE
	MorphTitle.TextColor3 = Theme.TextPrimary
	MorphTitle.TextTransparency = 0
	MorphTitle.TextStrokeTransparency = 1
	MorphTitle.TextScaled = false
	MorphTitle.TextWrapped = false
	MorphTitle.Visible = true
	MorphTitle.TextXAlignment = Enum.TextXAlignment.Center
	MorphTitle.TextYAlignment = Enum.TextYAlignment.Center
	MorphTitle.TextTruncate = Enum.TextTruncate.AtEnd
	MorphTitle.ZIndex = 60
	MorphTitle.Parent = Island

	local ExpandedPanel = Instance.new("Frame")
	ExpandedPanel.Name = "ExpandedConfigPanel"
	ExpandedPanel.Size = UDim2.fromScale(1, 1)
	ExpandedPanel.BackgroundTransparency = 1
	ExpandedPanel.ClipsDescendants = true
	ExpandedPanel.Visible = false
	ExpandedPanel.Active = true
	ExpandedPanel.ZIndex = 34
	ExpandedPanel.Parent = Island
	UIHelpers.addCorner(ExpandedPanel, EXPANDED_RADIUS)

	-- CanvasGroup fades every expanded child together, preventing the title,
	-- close button, and tab/body controls from popping in or out independently.
	local PanelContent = Instance.new("CanvasGroup")
	PanelContent.Name = "ExpandedContentGroup"
	PanelContent.Size = UDim2.fromScale(1, 1)
	PanelContent.BackgroundTransparency = 1
	PanelContent.ClipsDescendants = true
	PanelContent.GroupTransparency = 1
	PanelContent.ZIndex = 34
	PanelContent.Parent = ExpandedPanel

	local ExpandedScale = Instance.new("UIScale")
	ExpandedScale.Scale = 1
	ExpandedScale.Parent = PanelContent

	local ScrollBody
	local ScrollContent
	local PagesHost
	local CollapseBtn
	local ControlsPage
	local SettingsPage
	local AutoPage
	local hasStopSelectorVisible = nil
	local activeTab = "controls"
	local isIslandExpanded = false
	local morphGeneration = 0
	local expandedSizeSyncToken = 0
	local tabTransitionToken = 0

	local function getAvailableExpandedHeight()
		-- The ScreenGui uses ScreenInsets.None and the island starts at 40 px,
		-- so calculate the real remaining viewport height from that same origin.
		-- Keep a small bottom safety gap so the island never touches the screen edge.
		local viewport = UIHelpers.getViewportSize()
		local top = math.max(0, UIHelpers.getIslandTopOffset())
		local bottomGap = 14
		return math.max(96, math.floor(viewport.Y - top - bottomGap))
	end

	local function getExpandedSize()
		-- Pages overlap inside PagesHost. A page fading out can never contribute
		-- extra height to the active page or alter its scroll canvas.
		local targetW = EXPANDED_WIDTH
		local activePage = (activeTab == "auto" and AutoPage)
			or (activeTab == "settings" and SettingsPage)
			or ControlsPage
		local pageLayout = activePage and activePage:FindFirstChildOfClass("UIListLayout")
		local contentH = pageLayout and pageLayout.AbsoluteContentSize.Y or 0

		-- First-frame fallback only; real layout changes are observed below.
		if contentH <= 0 then
			if activeTab == "settings" then
				contentH = (Config.engineMode == "Stockfish" and 470 or 346) - 114
			elseif activeTab == "auto" then
				contentH = 34 + 44 + 44 + 18
			else
				contentH = ((hasStopSelectorVisible and hasStopSelectorVisible()) and 659 or 623) - 114
			end
		end
		contentH = math.max(0, math.ceil(contentH))

		-- Use one measured content height for the page host, panel content, and
		-- ScrollingFrame canvas; do not depend on AutomaticCanvasSize timing.
		local canvasContentH = contentH + 24 -- UIPadding top 10 + bottom 14
		if PagesHost then
			PagesHost.Size = UDim2.new(1, 0, 0, contentH)
		end
		for _, page in ipairs({ ControlsPage, AutoPage, SettingsPage }) do
			if page then
				page.Size = UDim2.new(1, 0, 0, contentH)
			end
		end
		if ScrollContent then
			ScrollContent.Size = UDim2.new(1, 0, 0, canvasContentH)
		end
		if ScrollBody then
			ScrollBody.CanvasSize = UDim2.fromOffset(0, canvasContentH)
		end

		local desiredH = math.max(180, math.ceil(94 + canvasContentH))
		local availableH = getAvailableExpandedHeight()
		local needsScrolling = desiredH > availableH
		local targetH = math.min(desiredH, availableH)

		if ScrollBody then
			ScrollBody.ScrollingDirection = Enum.ScrollingDirection.Y
			ScrollBody.ScrollingEnabled = needsScrolling
			ScrollBody.ClipsDescendants = needsScrolling
			ScrollBody.ScrollBarThickness = needsScrolling and 3 or 0
			ScrollBody.ScrollBarImageTransparency = needsScrolling and 0.28 or 1
			pcall(function()
				ScrollBody.ScrollBarInset = needsScrolling and Enum.ScrollBarInset.ScrollBar or Enum.ScrollBarInset.None
			end)
			local maxCanvasY = math.max(0, canvasContentH - ScrollBody.AbsoluteSize.Y)
			ScrollBody.CanvasPosition = Vector2.new(0, math.clamp(ScrollBody.CanvasPosition.Y, 0, maxCanvasY))
		end

		return UDim2.fromOffset(targetW, targetH)
	end

	local function syncExpandedIslandSize(instant)
		if not isIslandExpanded then
			expandedSizeSyncToken += 1
			return
		end

		expandedSizeSyncToken += 1
		local syncToken = expandedSizeSyncToken
		local function applySize()
			if Runtime.IsDestroyed or not isIslandExpanded or syncToken ~= expandedSizeSyncToken then
				return
			end
			local targetSize = getExpandedSize()
			if instant then
				UIHelpers.cancelTween(Island, "size")
				Island.Size = targetSize
			else
				UIHelpers.tween(Island, TweenInfo.new(0.42, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Size = targetSize }, "size")
			end
		end

		if instant then
			applySize()
		else
			-- Allow visibility, AutomaticSize, and UIListLayout to settle across
			-- multiple frames before measuring the newly selected page.
			task.defer(function()
				RunService.Heartbeat:Wait()
				RunService.Heartbeat:Wait()
				RunService.Heartbeat:Wait()
				applySize()
			end)
		end
	end

	UIHelpers.bindCameraViewport(function()
		syncExpandedIslandSize(false)
	end)

	do
		local HeaderGlow = Instance.new("Frame")
		HeaderGlow.Name = "HeaderGlow"
		HeaderGlow.Size = UDim2.new(1, 0, 0, 54)
		HeaderGlow.BackgroundColor3 = Theme.MaroonDark
		HeaderGlow.BackgroundTransparency = 0
		HeaderGlow.BorderSizePixel = 0
		HeaderGlow.ZIndex = 34
		HeaderGlow.Parent = PanelContent
		UIHelpers.addCorner(HeaderGlow, UDim.new(0, 18))
		local glowGrad = Instance.new("UIGradient")
		glowGrad.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.70),
			NumberSequenceKeypoint.new(1, 1),
		})
		glowGrad.Rotation = 90
		glowGrad.Parent = HeaderGlow

		local HeaderBar = Instance.new("Frame")
		HeaderBar.Name = "HeaderBar"
		HeaderBar.Size = UDim2.new(1, 0, 0, 54)
		HeaderBar.BackgroundTransparency = 1
		HeaderBar.ZIndex = 36
		HeaderBar.Parent = PanelContent

		-- TEAM AKI is rendered by MorphTitle, a single shared element above
		-- the panel. It moves/scales into this header position during the tween.

		local HeaderDot = Instance.new("Frame")
		HeaderDot.Size = UDim2.fromOffset(4, 4)
		HeaderDot.Position = UDim2.fromOffset(20, 35)
		HeaderDot.BackgroundColor3 = Theme.Champagne
		HeaderDot.BorderSizePixel = 0
		HeaderDot.ZIndex = 37
		HeaderDot.Parent = HeaderBar
		UIHelpers.addCorner(HeaderDot, UDim.new(1, 0))

		local HeaderSubtitle = Instance.new("TextLabel")
		HeaderSubtitle.Size = UDim2.new(1, -116, 0, 14)
		HeaderSubtitle.Position = UDim2.fromOffset(29, 30)
		HeaderSubtitle.BackgroundTransparency = 1
		HeaderSubtitle.Font = Enum.Font.GothamMedium
		HeaderSubtitle.Text = "Rochess Configuration"
		HeaderSubtitle.TextSize = 10
		HeaderSubtitle.TextColor3 = Theme.SubtitleCoral
		HeaderSubtitle.TextXAlignment = Enum.TextXAlignment.Left
		HeaderSubtitle.ZIndex = 37
		HeaderSubtitle.Parent = HeaderBar
		UIHelpers.fitText(HeaderSubtitle, 8, 10)

		CollapseBtn = Instance.new("TextButton")
		CollapseBtn.Name = "CollapseButton"
		CollapseBtn.AnchorPoint = Vector2.new(1, 0.5)
		-- 10% larger than the previous 54x24 close control. Keep a matching
		-- 20 px outer inset and align its center with the title centerline.
		CollapseBtn.Position = UDim2.new(1, -20, 0, 17)
		CollapseBtn.Size = UDim2.fromOffset(59.4, 26.4)
		CollapseBtn.BackgroundColor3 = Theme.CloseBg
		CollapseBtn.Font = Enum.Font.GothamBold
		CollapseBtn.Text = "Close"
		CollapseBtn.TextSize = 12.1
		CollapseBtn.TextColor3 = Theme.TextPrimary
		CollapseBtn.AutoButtonColor = false
		CollapseBtn.ZIndex = 37
		CollapseBtn.Parent = HeaderBar
		UIHelpers.fitText(CollapseBtn, 9.9, 12.1)
		UIHelpers.addCorner(CollapseBtn, UDim.new(1, 0))
		UIHelpers.addStroke(CollapseBtn, Theme.CloseBorder, 1, 0)

		local HeaderDivider = Instance.new("Frame")
		HeaderDivider.Size = UDim2.new(1, 0, 0, 1)
		HeaderDivider.Position = UDim2.fromOffset(0, 54)
		HeaderDivider.BackgroundColor3 = Theme.HeaderDivider
		HeaderDivider.BorderSizePixel = 0
		HeaderDivider.ZIndex = 36
		HeaderDivider.Parent = PanelContent

		local NavBar = Instance.new("Frame")
		NavBar.Name = "PanelTabBar"
		NavBar.Position = UDim2.fromOffset(16, 60)
		NavBar.Size = UDim2.new(1, -32, 0, 28)
		NavBar.BackgroundColor3 = Theme.AmoledBlack
		NavBar.BackgroundTransparency = 0.22
		NavBar.ClipsDescendants = true
		NavBar.BorderSizePixel = 0
		NavBar.ZIndex = 36
		NavBar.Parent = PanelContent
		UIHelpers.addCorner(NavBar, UDim.new(0, 10))
		UIHelpers.addStroke(NavBar, Theme.CardBorder, 1, 0.25)

		local NavPill = Instance.new("Frame")
		NavPill.Size = UDim2.new(1 / 3, -4, 1, -6)
		NavPill.Position = UDim2.new(0, 3, 0, 3)
		NavPill.BackgroundColor3 = Color3.new(1, 1, 1)
		NavPill.BorderSizePixel = 0
		NavPill.ZIndex = 37
		NavPill.Parent = NavBar
		UIHelpers.addCorner(NavPill, UDim.new(0, 8))
		UIHelpers.addMaroonGradient(NavPill, 0, Theme.BloodRed)

		local ControlsTabBtn = Instance.new("TextButton")
		ControlsTabBtn.Name = "Tab_Controls"
		ControlsTabBtn.Size = UDim2.new(1 / 3, 0, 1, 0)
		ControlsTabBtn.BackgroundTransparency = 1
		ControlsTabBtn.Font = Enum.Font.GothamBold
		ControlsTabBtn.Text = "Controls"
		ControlsTabBtn.TextSize = 11
		ControlsTabBtn.TextColor3 = Color3.new(1, 1, 1)
		ControlsTabBtn.AutoButtonColor = false
		ControlsTabBtn.ZIndex = 38
		ControlsTabBtn.Parent = NavBar
		UIHelpers.fitText(ControlsTabBtn, 9, 11)

		local AutoTabBtn = Instance.new("TextButton")
		AutoTabBtn.Name = "Tab_Auto"
		AutoTabBtn.Size = UDim2.new(1 / 3, 0, 1, 0)
		AutoTabBtn.Position = UDim2.new(1 / 3, 0, 0, 0)
		AutoTabBtn.BackgroundTransparency = 1
		AutoTabBtn.Font = Enum.Font.GothamBold
		AutoTabBtn.Text = "Auto"
		AutoTabBtn.TextSize = 11
		AutoTabBtn.TextColor3 = Theme.TextMuted
		AutoTabBtn.AutoButtonColor = false
		AutoTabBtn.ZIndex = 38
		AutoTabBtn.Parent = NavBar
		UIHelpers.fitText(AutoTabBtn, 9, 11)

		local SettingsTabBtn = Instance.new("TextButton")
		SettingsTabBtn.Name = "Tab_Settings"
		SettingsTabBtn.Size = UDim2.new(1 / 3, 0, 1, 0)
		SettingsTabBtn.Position = UDim2.new(2 / 3, 0, 0, 0)
		SettingsTabBtn.BackgroundTransparency = 1
		SettingsTabBtn.Font = Enum.Font.GothamBold
		SettingsTabBtn.Text = "Settings"
		SettingsTabBtn.TextSize = 11
		SettingsTabBtn.TextColor3 = Theme.TextMuted
		SettingsTabBtn.AutoButtonColor = false
		SettingsTabBtn.ZIndex = 38
		SettingsTabBtn.Parent = NavBar
		UIHelpers.fitText(SettingsTabBtn, 9, 11)

		ScrollBody = Instance.new("ScrollingFrame")
		ScrollBody.Name = "ControlsScroll"
		ScrollBody.Position = UDim2.fromOffset(0, 94)
		ScrollBody.Size = UDim2.new(1, 0, 1, -94)
		ScrollBody.BackgroundTransparency = 1
		ScrollBody.BorderSizePixel = 0
		-- Prefer a full-height, non-scrolling body. getExpandedSize() enables
		-- scrolling only when the full natural page height exceeds the viewport.
		ScrollBody.ClipsDescendants = false
		ScrollBody.ScrollingEnabled = false
		ScrollBody.ScrollBarThickness = 0
		pcall(function()
			ScrollBody.ScrollBarInset = Enum.ScrollBarInset.ScrollBar
		end)
		ScrollBody.ScrollBarImageColor3 = Theme.BloodRed
		ScrollBody.ScrollBarImageTransparency = 1
		ScrollBody.CanvasSize = UDim2.fromOffset(0, 0)
		ScrollBody.AutomaticCanvasSize = Enum.AutomaticSize.None
		ScrollBody.ScrollingDirection = Enum.ScrollingDirection.Y
		ScrollBody.ZIndex = 35
		ScrollBody.Parent = PanelContent
		Runtime.activeScrollBody = ScrollBody

		local lastTrackedCanvasY = 0
		trackConnection(ScrollBody:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
			local curY = ScrollBody.CanvasPosition.Y
			if math.abs(curY - lastTrackedCanvasY) > 1 then
				lastTrackedCanvasY = curY
				Runtime.lastScrollAt = os.clock()
			end
		end))

		-- Regular Frame wrapper so UIPadding subtracts Left+Right reliably (ScrollingFrame UIPadding does not shrink Scale=1 children in Roblox)
		ScrollContent = Instance.new("Frame")
		ScrollContent.Name = "ScrollContent"
		ScrollContent.Position = UDim2.fromOffset(0, 0)
		ScrollContent.Size = UDim2.new(1, 0, 0, 24)
		ScrollContent.AutomaticSize = Enum.AutomaticSize.None
		ScrollContent.BackgroundTransparency = 1
		ScrollContent.ClipsDescendants = false
		ScrollContent.ZIndex = 35
		ScrollContent.Parent = ScrollBody

		local BodyPadding = Instance.new("UIPadding")
		BodyPadding.PaddingLeft = UDim.new(0, 18)
		BodyPadding.PaddingRight = UDim.new(0, 18)
		BodyPadding.PaddingTop = UDim.new(0, 10)
		BodyPadding.PaddingBottom = UDim.new(0, 14)
		BodyPadding.Parent = ScrollContent

		-- One explicit-height host contains all pages at the same origin. This
		-- lets the fade animate while only the selected page controls vertical size.
		PagesHost = Instance.new("Frame")
		PagesHost.Name = "TabPagesHost"
		PagesHost.Position = UDim2.fromOffset(0, 0)
		PagesHost.Size = UDim2.new(1, 0, 0, 0)
		PagesHost.BackgroundTransparency = 1
		PagesHost.ClipsDescendants = false
		PagesHost.ZIndex = 35
		PagesHost.Parent = ScrollContent

		local function makeTabPage(name, visible)
			local page = Instance.new("CanvasGroup")
			page.Name = name
			page.Position = UDim2.fromOffset(0, 0)
			page.Size = UDim2.new(1, 0, 0, 0)
			page.AutomaticSize = Enum.AutomaticSize.None
			page.BackgroundTransparency = 1
			page.GroupTransparency = visible and 0 or 1
			page.Visible = visible
			page.ZIndex = 35
			page.Parent = PagesHost
			local lay = Instance.new("UIListLayout")
			lay.SortOrder = Enum.SortOrder.LayoutOrder
			lay.Padding = UDim.new(0, 9)
			lay.Parent = page
			trackConnection(lay:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
				local pageKey = name == "AutoTabPage" and "auto"
					or (name == "SettingsTabPage" and "settings" or "controls")
				if isIslandExpanded and activeTab == pageKey then
					syncExpandedIslandSize(false)
				end
			end))
			return page
		end

		ControlsPage = makeTabPage("ControlsTabPage", true)
		AutoPage = makeTabPage("AutoTabPage", false)
		SettingsPage = makeTabPage("SettingsTabPage", false)

		local function setActiveTab(tabKey)
			if tabKey ~= "controls" and tabKey ~= "settings" and tabKey ~= "auto" then
				return
			end
			if activeTab == tabKey then
				return
			end
			local previousPage = (activeTab == "auto" and AutoPage)
				or (activeTab == "settings" and SettingsPage)
				or ControlsPage
			activeTab = tabKey
			tabTransitionToken += 1
			local transitionToken = tabTransitionToken
			local isControls = (tabKey == "controls")
			local isAuto = (tabKey == "auto")
			local isSettings = (tabKey == "settings")
			local selectedPage = isControls and ControlsPage or (isAuto and AutoPage or SettingsPage)
			-- A fast second tab switch must not leave an old fading page visible.
			for _, page in ipairs({ ControlsPage, AutoPage, SettingsPage }) do
				if page ~= previousPage and page ~= selectedPage then
					page.Visible = false
					page.GroupTransparency = 1
				end
			end
			selectedPage.Visible = true
			if previousPage and previousPage ~= selectedPage then
				UIHelpers.tween(previousPage, Tweens.QUART_OUT, { GroupTransparency = 1 }, "tabFade")
				task.delay(Tweens.QUART_OUT.Time, function()
					if not Runtime.IsDestroyed and transitionToken == tabTransitionToken and previousPage ~= selectedPage then
						previousPage.Visible = false
					end
				end)
			end
			UIHelpers.tween(selectedPage, Tweens.QUART_OUT, { GroupTransparency = 0 }, "tabFade")
			ScrollBody.CanvasPosition = Vector2.new(0, 0)

			local tabIndex = isControls and 0 or (isAuto and 1 or 2)
			UIHelpers.tween(NavPill, Tweens.QUINT_FAST, {
				Position = UDim2.new(tabIndex / 3, 3 - tabIndex, 0, 3),
			}, "pos")
			UIHelpers.tween(ControlsTabBtn, Tweens.QUART_FAST, {
				TextColor3 = isControls and Color3.new(1, 1, 1) or Theme.TextMuted,
			}, "col")
			UIHelpers.tween(SettingsTabBtn, Tweens.QUART_FAST, {
				TextColor3 = isSettings and Color3.new(1, 1, 1) or Theme.TextMuted,
			}, "col")
			UIHelpers.tween(AutoTabBtn, Tweens.QUART_FAST, {
				TextColor3 = (tabKey == "auto") and Color3.new(1, 1, 1) or Theme.TextMuted,
			}, "col")
			if transitionToken == tabTransitionToken then
				syncExpandedIslandSize(false)
			end
		end

		UIHelpers.bindSafeTap(ControlsTabBtn, function()
			setActiveTab("controls")
		end)
		UIHelpers.bindSafeTap(AutoTabBtn, function()
			setActiveTab("auto")
		end)
		UIHelpers.bindSafeTap(SettingsTabBtn, function()
			setActiveTab("settings")
		end)

		-- Controls Tab: Main Toggles, Indicator Style, and Dual Color Picker
		local TogglesGrid = Instance.new("Frame")
		TogglesGrid.Name = "TogglesGrid"
		TogglesGrid.Size = UDim2.new(1, 0, 0, 34)
		TogglesGrid.BackgroundTransparency = 1
		TogglesGrid.LayoutOrder = 1
		TogglesGrid.ZIndex = 36
		TogglesGrid.Parent = ControlsPage

		buildCheckboxButton(TogglesGrid, UDim2.new(0.5, -4, 1, 0), UDim2.new(0, 0, 0, 0), nil, "Move Helper", Config.moveHelper, function(enabled)
			Config.moveHelper = enabled
			Runtime.onMoveHelperToggled(enabled)
			scheduleAutoSave()
		end)

		buildCheckboxButton(TogglesGrid, UDim2.new(0.5, -4, 1, 0), UDim2.new(0.5, 4, 0, 0), nil, "Helper GUI", Config.moveHelperGui, function(enabled)
			Config.moveHelperGui = enabled
			Runtime.onMoveHelperGuiToggled(enabled)
			scheduleAutoSave()
		end)

		buildIndicatorStyleCard(ControlsPage, 2)
		hasStopSelectorVisible = buildAppearanceCard(ControlsPage, 3, function()
			syncExpandedIslandSize(false)
		end)

		-- Settings Tab: Engine Switcher, Engine-Specific Controls, and Auto Save
		buildSettingsTabContent(SettingsPage, function()
			syncExpandedIslandSize(false)
		end)

		-- Auto Tab: click-to-click execution with the same checkbox and slider
		-- builders used throughout the existing settings UI.
		buildCheckboxButton(AutoPage, UDim2.new(1, 0, 0, 34), nil, 1, "Auto Move", Config.autoMove, function(enabled)
			Config.autoMove = enabled
			Runtime.onAutoMoveToggled(enabled)
			scheduleAutoSave()
		end)

		local minDelaySlider
		local maxDelaySlider
		minDelaySlider = buildNumericSliderRow(AutoPage, 2, "Minimum Delay", 100, 10000, 100, function(v)
			return string.format("%.1f s", v / 1000)
		end, function()
			return Config.autoMoveMinDelayMs
		end, function(v)
			Config.autoMoveMinDelayMs = normalizeAutoMoveDelay(v, Config.autoMoveMinDelayMs)
			if Config.autoMoveMinDelayMs > Config.autoMoveMaxDelayMs then
				Config.autoMoveMaxDelayMs = Config.autoMoveMinDelayMs
				if maxDelaySlider then
					maxDelaySlider.refresh(true)
				end
			end
		end, function()
			scheduleAutoSave()
		end, true)
		maxDelaySlider = buildNumericSliderRow(AutoPage, 3, "Maximum Delay", 100, 10000, 100, function(v)
			return string.format("%.1f s", v / 1000)
		end, function()
			return Config.autoMoveMaxDelayMs
		end, function(v)
			Config.autoMoveMaxDelayMs = normalizeAutoMoveDelay(v, Config.autoMoveMaxDelayMs)
			if Config.autoMoveMaxDelayMs < Config.autoMoveMinDelayMs then
				Config.autoMoveMinDelayMs = Config.autoMoveMaxDelayMs
				if minDelaySlider then
					minDelaySlider.refresh(true)
				end
			end
		end, function()
			scheduleAutoSave()
		end, true)
	end

	-- Synchronized shared-element transition. The same TEAM AKI label morphs
	-- between the pill and header; CanvasGroup fades every panel child together.
	local EXPAND_TWEEN = TweenInfo.new(0.72, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
	local COLLAPSE_TWEEN = TweenInfo.new(0.70, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
	-- The title keeps the same measured text frame and centered text alignment
	-- in both states. Only its center point moves, avoiding the end-of-collapse
	-- alignment snap that previously made the header appear to jump.
	local EXPANDED_HEADER_LEFT_INSET = 20
	local EXPANDED_TITLE_POSITION = UDim2.fromOffset(
		EXPANDED_HEADER_LEFT_INSET + (titleWidth / 2),
		17
	)
	local EXPANDED_TITLE_LAYOUT_SIZE = UDim2.fromOffset(titleWidth, 30)

	local function setIslandExpanded(expand)
		if isIslandExpanded == expand then
			return
		end

		isIslandExpanded = expand
		morphGeneration += 1
		local myGen = morphGeneration
		local tweenInfo = expand and EXPAND_TWEEN or COLLAPSE_TWEEN
		local targetSize = expand and getExpandedSize() or COLLAPSED_SIZE
		local targetTitlePosition = expand and EXPANDED_TITLE_POSITION or collapsedTitlePosition
		local targetTitleSize = expand and EXPANDED_TITLE_LAYOUT_SIZE or collapsedTitleSize
		local targetTitleTextSize = expand and EXPANDED_TITLE_FONT_SIZE or COLLAPSED_TITLE_SIZE

		-- Cancel only the matching property tracks. New tweens begin at the
		-- current interpolated values, so a reversal never snaps to an endpoint.
		UIHelpers.cancelTween(Island, "size")
		UIHelpers.cancelTween(IslandCorner, "corner")
		UIHelpers.cancelTween(IslandGlowCorner, "corner")
		UIHelpers.cancelTween(PanelContent, "group")
		UIHelpers.cancelTween(ExpandedScale, "scale")
		UIHelpers.cancelTween(MorphTitle, "morph")

		ExpandedPanel.Visible = true
		CollapsedHitbox.Visible = true
		CollapsedHitbox.Active = false
		UIHelpers.cancelTween(CollapsedHoverFill, "bg")
		UIHelpers.tween(CollapsedHoverFill, tweenInfo, { BackgroundTransparency = 1 }, "bg")

		local sizeTween = UIHelpers.tween(Island, tweenInfo, {
			Size = targetSize,
			BackgroundTransparency = expand and 0.08 or 0.14,
		}, "size")
		UIHelpers.tween(IslandCorner, tweenInfo, {
			CornerRadius = expand and EXPANDED_RADIUS or COLLAPSED_RADIUS,
		}, "corner")
		if IslandGlowCorner then
			UIHelpers.tween(IslandGlowCorner, tweenInfo, {
				CornerRadius = expand and EXPANDED_RADIUS or COLLAPSED_RADIUS,
			}, "corner")
		end
		UIHelpers.tween(PanelContent, tweenInfo, {
			GroupTransparency = expand and 0 or 1,
		}, "group")
		UIHelpers.tween(ExpandedScale, tweenInfo, {
			Scale = 1,
		}, "scale")
		UIHelpers.tween(MorphTitle, tweenInfo, {
			Position = targetTitlePosition,
			Size = targetTitleSize,
			TextSize = targetTitleTextSize,
		}, "morph")

		if sizeTween then
			sizeTween.Completed:Connect(function(playbackState)
				if playbackState ~= Enum.PlaybackState.Completed then
					return
				end
				if Runtime.IsDestroyed or morphGeneration ~= myGen or isIslandExpanded ~= expand then
					return
				end
				if expand then
					PanelContent.GroupTransparency = 0
					ExpandedScale.Scale = 1
					task.defer(function()
						RunService.Heartbeat:Wait()
						if not Runtime.IsDestroyed and morphGeneration == myGen and isIslandExpanded then
							syncExpandedIslandSize(false)
						end
					end)
				else
					ExpandedPanel.Visible = false
					PanelContent.GroupTransparency = 1
					ExpandedScale.Scale = 1
					CollapsedHitbox.Active = true
				end
			end)
		end
	end

	UIHelpers.bindSafeTap(CollapsedHitbox, function()
		setIslandExpanded(true)
	end)
	trackConnection(CollapsedHitbox.InputBegan:Connect(function(input)
		local isPress = input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch
		if isPress and not isIslandExpanded then
			UIHelpers.tween(CollapsedHoverFill, Tweens.QUART_FAST, { BackgroundTransparency = 0.36 }, "bg")
		end
	end))
	trackConnection(CollapsedHitbox.InputEnded:Connect(function(input)
		local isPress = input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch
		if isPress and not isIslandExpanded then
			UIHelpers.tween(CollapsedHoverFill, Tweens.QUART_FAST, { BackgroundTransparency = 1 }, "bg")
		end
	end))
	trackConnection(CollapsedHitbox.MouseEnter:Connect(function()
		if not isIslandExpanded then
			UIHelpers.tween(CollapsedHoverFill, Tweens.QUART_FAST, { BackgroundTransparency = 0.60 }, "bg")
		end
	end))
	trackConnection(CollapsedHitbox.MouseLeave:Connect(function()
		if not isIslandExpanded then
			UIHelpers.tween(CollapsedHoverFill, Tweens.QUART_FAST, { BackgroundTransparency = 1 }, "bg")
		end
	end))

	UIHelpers.bindSafeTap(CollapseBtn, function()
		setIslandExpanded(false)
	end)
	trackConnection(CollapseBtn.MouseEnter:Connect(function()
		UIHelpers.tween(CollapseBtn, Tweens.QUART_FAST, { BackgroundColor3 = Theme.MaroonDark }, "bg")
	end))
	trackConnection(CollapseBtn.MouseLeave:Connect(function()
		UIHelpers.tween(CollapseBtn, Tweens.QUART_FAST, { BackgroundColor3 = Theme.CloseBg }, "bg")
	end))

	UIHelpers.bindCameraViewport(function()
		UIHelpers.tween(Island, Tweens.QUART_OUT, {
			Position = UDim2.new(0.5, 0, 0, UIHelpers.getIslandTopOffset()),
		}, "pos")
		if isIslandExpanded then
			syncExpandedIslandSize(false)
		end
	end)
end

buildDynamicIsland()

--// ============================================================================
--// [4] FLOATING MOVE HELPER STATUS PANEL (MOVABLE, TOUCH & MOUSE)
--// ============================================================================

local function buildGripIcon(parent, layoutOrder)
	local grip = Instance.new("Frame")
	grip.Name = "GripIcon"
	grip.LayoutOrder = layoutOrder
	grip.Size = UDim2.fromOffset(10, 6)
	grip.BackgroundTransparency = 1
	grip.ZIndex = 22
	grip.Parent = parent

	for r = 0, 1 do
		for c = 0, 2 do
			local d = Instance.new("Frame")
			d.Size = UDim2.fromOffset(2, 2)
			d.Position = UDim2.fromOffset(c * 4, r * 4)
			d.BackgroundColor3 = Theme.TextMuted
			d.BorderSizePixel = 0
			d.ZIndex = 22
			d.Parent = grip
			UIHelpers.addCorner(d, UDim.new(1, 0))
		end
	end
end

local function buildFloatingPanel()
	local function getFloatingSize()
		local vp = UIHelpers.getViewportSize()
		local w = math.clamp(math.round(vp.X * 0.22), 204, 248)
		local h = math.clamp(math.round(vp.Y * 0.11), 74, 84)
		return math.min(w, math.max(180, vp.X - 16)), math.min(h, math.max(68, vp.Y - 16))
	end

	local FLOAT_WIDTH, FLOAT_HEIGHT = getFloatingSize()

	local function clampFloatingOffsets(xOff, yOff)
		local vp = UIHelpers.getViewportSize()
		local maxX = math.max(8, vp.X - FLOAT_WIDTH - 8)
		local maxY = math.max(8, vp.Y - FLOAT_HEIGHT - 8)
		return math.clamp(xOff, 8, maxX), math.clamp(yOff, 8, maxY)
	end

	local initViewport = UIHelpers.getViewportSize()
	local defaultFloatX = math.round((initViewport.X - FLOAT_WIDTH) * 0.5)
	local defaultFloatY = math.round(initViewport.Y - FLOAT_HEIGHT - 18)
	local rawInitX = (Config.floatingPos and Config.floatingPos.xOffset) or defaultFloatX
	local rawInitY = (Config.floatingPos and Config.floatingPos.yOffset) or defaultFloatY
	local initX, initY = clampFloatingOffsets(rawInitX, rawInitY)
	local floatTargetX, floatTargetY = initX, initY
	local floatCurrentX, floatCurrentY = initX, initY

	local FloatingPanel = Instance.new("Frame")
	FloatingPanel.Name = "FloatingMoveHelper"
	FloatingPanel.Position = UDim2.fromOffset(initX, initY)
	FloatingPanel.Size = UDim2.fromOffset(FLOAT_WIDTH, FLOAT_HEIGHT)
	FloatingPanel.BackgroundColor3 = Theme.MatteBlack
	FloatingPanel.BackgroundTransparency = 0.14
	FloatingPanel.ClipsDescendants = true
	FloatingPanel.Active = true
	FloatingPanel.Visible = Config.moveHelperGui
	FloatingPanel.ZIndex = 20
	FloatingPanel.Parent = ScreenGui
	UIHelpers.addCorner(FloatingPanel, UDim.new(0, 16))
	local FloatingStroke = UIHelpers.addGradientStroke(FloatingPanel, 1.25, 0.12, 25, Theme.BloodBright, Theme.FloatBorder, Theme.Champagne)
	local FloatingGlow = UIHelpers.addRadiantOverlay(FloatingPanel, 20, 0.86, Theme.BloodRed, UDim.new(0, 16))

	local FloatingScale = Instance.new("UIScale")
	FloatingScale.Scale = Config.moveHelperGui and 1 or 0.92
	FloatingScale.Parent = FloatingPanel

	local FloatHeader = Instance.new("Frame")
	FloatHeader.Size = UDim2.new(1, 0, 0, 24)
	FloatHeader.BackgroundColor3 = Theme.FloatHeaderBg
	FloatHeader.BackgroundTransparency = 0.25
	FloatHeader.ClipsDescendants = true
	FloatHeader.BorderSizePixel = 0
	FloatHeader.ZIndex = 21
	FloatHeader.Parent = FloatingPanel
	UIHelpers.addCorner(FloatHeader, UDim.new(0, 14))

	local FloatHeaderDivider = Instance.new("Frame")
	FloatHeaderDivider.Size = UDim2.new(1, -12, 0, 1)
	FloatHeaderDivider.Position = UDim2.new(0, 6, 1, -1)
	FloatHeaderDivider.BackgroundColor3 = Theme.HeaderDivider
	FloatHeaderDivider.BackgroundTransparency = 0.2
	FloatHeaderDivider.BorderSizePixel = 0
	FloatHeaderDivider.ZIndex = 22
	FloatHeaderDivider.Parent = FloatHeader
	UIHelpers.addCorner(FloatHeaderDivider, UDim.new(1, 0))

	local FloatHeaderRow = Instance.new("Frame")
	FloatHeaderRow.Size = UDim2.fromScale(1, 1)
	FloatHeaderRow.BackgroundTransparency = 1
	FloatHeaderRow.ClipsDescendants = true
	FloatHeaderRow.ZIndex = 22
	FloatHeaderRow.Parent = FloatHeader

	local FloatHeaderPad = Instance.new("UIPadding")
	FloatHeaderPad.PaddingLeft = UDim.new(0, 10)
	FloatHeaderPad.PaddingRight = UDim.new(0, 10)
	FloatHeaderPad.Parent = FloatHeaderRow

	local FloatLeftGroup = Instance.new("Frame")
	FloatLeftGroup.AnchorPoint = Vector2.new(0, 0.5)
	FloatLeftGroup.Position = UDim2.new(0, 0, 0.5, 0)
	FloatLeftGroup.Size = UDim2.new(1, -92, 1, 0)
	FloatLeftGroup.BackgroundTransparency = 1
	FloatLeftGroup.ClipsDescendants = true
	FloatLeftGroup.ZIndex = 22
	FloatLeftGroup.Parent = FloatHeaderRow

	local FloatHeaderLayout = Instance.new("UIListLayout")
	FloatHeaderLayout.FillDirection = Enum.FillDirection.Horizontal
	FloatHeaderLayout.HorizontalAlignment = Enum.HorizontalAlignment.Left
	FloatHeaderLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	FloatHeaderLayout.Padding = UDim.new(0, 5)
	FloatHeaderLayout.SortOrder = Enum.SortOrder.LayoutOrder
	FloatHeaderLayout.Parent = FloatLeftGroup

	local FloatAccentDot = Instance.new("Frame")
	FloatAccentDot.LayoutOrder = 0
	FloatAccentDot.Size = UDim2.fromOffset(4, 4)
	FloatAccentDot.BackgroundColor3 = Theme.Champagne
	FloatAccentDot.BorderSizePixel = 0
	FloatAccentDot.ZIndex = 22
	FloatAccentDot.Parent = FloatLeftGroup
	UIHelpers.addCorner(FloatAccentDot, UDim.new(1, 0))

	buildGripIcon(FloatLeftGroup, 1)

	local FloatBrand = Instance.new("TextLabel")
	FloatBrand.LayoutOrder = 2
	FloatBrand.AutomaticSize = Enum.AutomaticSize.X
	FloatBrand.Size = UDim2.fromOffset(0, 24)
	FloatBrand.BackgroundTransparency = 1
	FloatBrand.Font = Enum.Font.GothamBold
	FloatBrand.Text = "MOVE HELPER"
	FloatBrand.TextSize = 9
	FloatBrand.TextTruncate = Enum.TextTruncate.AtEnd
	FloatBrand.TextColor3 = Theme.TextMuted
	FloatBrand.TextXAlignment = Enum.TextXAlignment.Left
	FloatBrand.TextYAlignment = Enum.TextYAlignment.Center
	FloatBrand.ZIndex = 22
	FloatBrand.Parent = FloatLeftGroup

	local StateBadge = Instance.new("Frame")
	StateBadge.AnchorPoint = Vector2.new(1, 0.5)
	StateBadge.Position = UDim2.new(1, 0, 0.5, 0)
	StateBadge.AutomaticSize = Enum.AutomaticSize.X
	StateBadge.Size = UDim2.fromOffset(0, 16)
	StateBadge.BackgroundColor3 = Theme.BadgeOffBg
	StateBadge.ClipsDescendants = true
	StateBadge.ZIndex = 22
	StateBadge.Parent = FloatHeaderRow
	UIHelpers.addCorner(StateBadge, UDim.new(1, 0))
	local StateBadgeStroke = UIHelpers.addStroke(StateBadge, Theme.BadgeOffBorder, 1, 0)

	local StateBadgeConstraint = Instance.new("UISizeConstraint")
	StateBadgeConstraint.MaxSize = Vector2.new(86, 16)
	StateBadgeConstraint.Parent = StateBadge

	local StateBadgePad = Instance.new("UIPadding")
	StateBadgePad.PaddingLeft = UDim.new(0, 7)
	StateBadgePad.PaddingRight = UDim.new(0, 7)
	StateBadgePad.Parent = StateBadge

	local StateBadgeLabel = Instance.new("TextLabel")
	StateBadgeLabel.AutomaticSize = Enum.AutomaticSize.X
	StateBadgeLabel.Size = UDim2.fromOffset(0, 16)
	StateBadgeLabel.BackgroundTransparency = 1
	StateBadgeLabel.Font = Enum.Font.GothamBold
	StateBadgeLabel.Text = "START"
	StateBadgeLabel.TextSize = 8
	StateBadgeLabel.TextTruncate = Enum.TextTruncate.AtEnd
	StateBadgeLabel.TextColor3 = Theme.TextMuted
	StateBadgeLabel.TextXAlignment = Enum.TextXAlignment.Center
	StateBadgeLabel.TextYAlignment = Enum.TextYAlignment.Center
	StateBadgeLabel.ZIndex = 23
	StateBadgeLabel.Parent = StateBadge

	local FloatMainText = Instance.new("TextLabel")
	FloatMainText.Size = UDim2.new(1, -20, 0, 24)
	FloatMainText.Position = UDim2.fromOffset(10, 29)
	FloatMainText.BackgroundTransparency = 1
	FloatMainText.Font = Enum.Font.GothamBold
	FloatMainText.Text = "START"
	FloatMainText.TextSize = 16
	FloatMainText.TextScaled = true
	FloatMainText.TextTruncate = Enum.TextTruncate.AtEnd
	FloatMainText.TextColor3 = Theme.TextMuted
	FloatMainText.TextXAlignment = Enum.TextXAlignment.Center
	FloatMainText.TextYAlignment = Enum.TextYAlignment.Center
	FloatMainText.ZIndex = 22
	FloatMainText.Parent = FloatingPanel
	local mainTextConstraint = Instance.new("UITextSizeConstraint")
	mainTextConstraint.MinTextSize = 11
	mainTextConstraint.MaxTextSize = 16
	mainTextConstraint.Parent = FloatMainText

	local FloatSubText = Instance.new("TextLabel")
	FloatSubText.Size = UDim2.new(1, -20, 0, 16)
	FloatSubText.Position = UDim2.fromOffset(10, 54)
	FloatSubText.BackgroundTransparency = 1
	FloatSubText.Font = Enum.Font.GothamMedium
	FloatSubText.Text = "Join an online match"
	FloatSubText.TextSize = 10
	FloatSubText.TextScaled = true
	FloatSubText.TextColor3 = Theme.TextMuted
	FloatSubText.TextXAlignment = Enum.TextXAlignment.Center
	FloatSubText.TextYAlignment = Enum.TextYAlignment.Center
	FloatSubText.TextTruncate = Enum.TextTruncate.AtEnd
	FloatSubText.ZIndex = 22
	FloatSubText.Parent = FloatingPanel
	local subTextConstraint = Instance.new("UITextSizeConstraint")
	subTextConstraint.MinTextSize = 8
	subTextConstraint.MaxTextSize = 10
	subTextConstraint.Parent = FloatSubText

	local dragStartPointer = nil
	local dragStartPanelPos = nil
	local isDraggingFloat = false
	local floatNeedsStep = false

	UIHelpers.bindPointerDrag(FloatingPanel, function(pos)
		isDraggingFloat = true
		dragStartPointer = pos
		dragStartPanelPos = Vector2.new(floatTargetX, floatTargetY)
		UIHelpers.tween(FloatingStroke, Tweens.QUART_FAST, { Thickness = 1.6, Transparency = 0 }, "stroke")
	end, function(pos)
		if not isDraggingFloat or not dragStartPointer then
			return
		end
		local delta = pos - dragStartPointer
		floatTargetX, floatTargetY = clampFloatingOffsets(dragStartPanelPos.X + delta.X, dragStartPanelPos.Y + delta.Y)
		floatNeedsStep = true
	end, function()
		isDraggingFloat = false
		UIHelpers.tween(FloatingStroke, Tweens.QUART_OUT, { Thickness = 1.25, Transparency = 0.12 }, "stroke")
		Config.floatingPos = {
			xScale = 0,
			xOffset = math.round(floatTargetX),
			yScale = 0,
			yOffset = math.round(floatTargetY),
		}
		floatNeedsStep = true
		scheduleAutoSave()
	end, { dragSlop = 5, blockScroll = false })

	UIHelpers.bindCameraViewport(function(vp)
		FLOAT_WIDTH, FLOAT_HEIGHT = getFloatingSize()
		UIHelpers.tween(FloatingPanel, Tweens.QUART_OUT, { Size = UDim2.fromOffset(FLOAT_WIDTH, FLOAT_HEIGHT) }, "size")
		if not Config.floatingPos then
			floatTargetX, floatTargetY = clampFloatingOffsets(
				math.round((vp.X - FLOAT_WIDTH) * 0.5),
				math.round(vp.Y - FLOAT_HEIGHT - 18)
			)
		else
			floatTargetX, floatTargetY = clampFloatingOffsets(floatTargetX, floatTargetY)
		end
		floatNeedsStep = true
	end)

	trackConnection(RunService.RenderStepped:Connect(function(dt)
		if Runtime.IsDestroyed or not floatNeedsStep or not FloatingPanel.Visible then
			return
		end
		local dx = floatTargetX - floatCurrentX
		local dy = floatTargetY - floatCurrentY
		if math.abs(dx) > 0.15 or math.abs(dy) > 0.15 then
			local alpha = 1 - math.exp(-24 * math.clamp(dt, 0, 0.05))
			floatCurrentX += dx * alpha
			floatCurrentY += dy * alpha
			FloatingPanel.Position = UDim2.fromOffset(math.round(floatCurrentX), math.round(floatCurrentY))
		else
			floatCurrentX = floatTargetX
			floatCurrentY = floatTargetY
			FloatingPanel.Position = UDim2.fromOffset(math.round(floatCurrentX), math.round(floatCurrentY))
			floatNeedsStep = false
		end
	end))

	local floatVisGen = 0
	local function setFloatingPanelVisible(visible)
		floatVisGen += 1
		local myGen = floatVisGen
		if visible then
			FloatingPanel.Visible = true
			FloatingPanel.BackgroundTransparency = 0.55
			FloatingScale.Scale = 0.92
			FloatingGlow.Visible = true
			UIHelpers.tween(FloatingPanel, Tweens.QUINT_FAST, { BackgroundTransparency = 0.14 }, "alpha")
			UIHelpers.tween(FloatingScale, Tweens.QUINT_OUT, { Scale = 1 }, "scale")
			UIHelpers.tween(FloatingStroke, Tweens.QUINT_FAST, { Transparency = 0.12 }, "stroke")
			UIHelpers.tween(FloatHeader, Tweens.QUINT_FAST, { BackgroundTransparency = 0.25 }, "alpha")
			UIHelpers.tween(FloatHeaderDivider, Tweens.QUINT_FAST, { BackgroundTransparency = 0.2 }, "alpha")
			UIHelpers.tween(FloatBrand, Tweens.QUINT_FAST, { TextTransparency = 0 }, "alpha")
			UIHelpers.tween(StateBadge, Tweens.QUINT_FAST, { BackgroundTransparency = 0 }, "alpha")
			UIHelpers.tween(StateBadgeStroke, Tweens.QUINT_FAST, { Transparency = 0 }, "stroke")
			UIHelpers.tween(StateBadgeLabel, Tweens.QUINT_FAST, { TextTransparency = 0 }, "alpha")
			UIHelpers.tween(FloatMainText, Tweens.QUINT_FAST, { TextTransparency = 0 }, "alpha")
			UIHelpers.tween(FloatSubText, Tweens.QUINT_FAST, { TextTransparency = 0 }, "alpha")
		else
			FloatingGlow.Visible = false
			UIHelpers.tween(FloatingPanel, Tweens.QUART_FAST, { BackgroundTransparency = 1 }, "alpha")
			UIHelpers.tween(FloatingScale, Tweens.QUART_FAST, { Scale = 0.92 }, "scale")
			UIHelpers.tween(FloatingStroke, Tweens.QUART_FAST, { Transparency = 1 }, "stroke")
			UIHelpers.tween(FloatHeader, Tweens.QUART_FAST, { BackgroundTransparency = 1 }, "alpha")
			UIHelpers.tween(FloatHeaderDivider, Tweens.QUART_FAST, { BackgroundTransparency = 1 }, "alpha")
			UIHelpers.tween(FloatBrand, Tweens.QUART_FAST, { TextTransparency = 1 }, "alpha")
			UIHelpers.tween(StateBadge, Tweens.QUART_FAST, { BackgroundTransparency = 1 }, "alpha")
			UIHelpers.tween(StateBadgeStroke, Tweens.QUART_FAST, { Transparency = 1 }, "stroke")
			UIHelpers.tween(StateBadgeLabel, Tweens.QUART_FAST, { TextTransparency = 1 }, "alpha")
			UIHelpers.tween(FloatMainText, Tweens.QUART_FAST, { TextTransparency = 1 }, "alpha")
			UIHelpers.tween(FloatSubText, Tweens.QUART_FAST, { TextTransparency = 1 }, "alpha")
			task.delay(0.16, function()
				if not Runtime.IsDestroyed and floatVisGen == myGen and not Config.moveHelperGui then
					FloatingPanel.Visible = false
				end
			end)
		end
	end

	Runtime.onMoveHelperGuiToggled = function(enabled)
		setFloatingPanelVisible(enabled)
	end

	local lastPanelRenderKey = ""
	Runtime.setFloatingStatus = function(key, badgeText, mainText, subText, accentActive)
		if key == lastPanelRenderKey then
			return
		end
		lastPanelRenderKey = key

		StateBadgeLabel.Text = badgeText
		FloatMainText.Text = mainText
		FloatSubText.Text = subText

		if accentActive then
			UIHelpers.tween(StateBadge, Tweens.QUART_OUT, { BackgroundColor3 = Theme.MaroonDark }, "bg")
			UIHelpers.tween(StateBadgeStroke, Tweens.QUART_OUT, { Color = Theme.BloodBright }, "stroke")
			UIHelpers.tween(StateBadgeLabel, Tweens.QUART_OUT, { TextColor3 = Color3.new(1, 1, 1) }, "col")
			UIHelpers.tween(FloatMainText, Tweens.QUART_OUT, { TextColor3 = Theme.TextPrimary }, "col")
		else
			UIHelpers.tween(StateBadge, Tweens.QUART_OUT, { BackgroundColor3 = Theme.BadgeOffBg }, "bg")
			UIHelpers.tween(StateBadgeStroke, Tweens.QUART_OUT, { Color = Theme.BadgeOffBorder }, "stroke")
			UIHelpers.tween(StateBadgeLabel, Tweens.QUART_OUT, { TextColor3 = Theme.TextMuted }, "col")
			UIHelpers.tween(FloatMainText, Tweens.QUART_OUT, { TextColor3 = Theme.TextMuted }, "col")
		end
	end
end

buildFloatingPanel()

--// ============================================================================
--// [5] CHESS ENGINE DISPATCHER, FEN BUILDER, STOCKFISH CLIENT & OVERLAYS
--// ============================================================================

local function parseAlgCoords(alg)
	if typeof(alg) ~= "string" or #alg < 2 then
		return nil, nil
	end
	local fileByte = string.byte(alg:lower(), 1)
	local rankNum = tonumber(alg:sub(2, 2))
	if not fileByte or not rankNum then
		return nil, nil
	end
	local col = fileByte - 96 -- 'a' -> 1 .. 'h' -> 8
	local row = 9 - rankNum   -- '8' -> 1 .. '1' -> 8
	if col < 1 or col > 8 or row < 1 or row > 8 then
		return nil, nil
	end
	return col, row
end

local function coordsToAlg(col, row)
	return string.char(96 + col) .. tostring(9 - row)
end

local function validateFenState(st)
	if typeof(st) ~= "table" or typeof(st.board) ~= "table" then
		return false, "Missing board state"
	end
	if st.turn ~= "w" and st.turn ~= "b" then
		return false, "Invalid side to move"
	end
	local whiteKings = 0
	local blackKings = 0
	for idx = 1, 64 do
		local p = st.board[idx]
		if p == "K" then
			whiteKings += 1
		elseif p == "k" then
			blackKings += 1
		end
	end
	if whiteKings ~= 1 or blackKings ~= 1 then
		return false, "FEN must contain both kings"
	end
	return true, nil
end

local function parseFenState(fenStr)
	if typeof(fenStr) ~= "string" or fenStr == "" then
		return nil, "Empty FEN"
	end
	local parts = {}
	for token in fenStr:gmatch("%S+") do
		table.insert(parts, token)
	end
	if #parts < 4 or #parts > 6 then
		return nil, "FEN must have 4-6 fields"
	end
	if parts[2] ~= "w" and parts[2] ~= "b" then
		return nil, "Invalid turn field"
	end
	if parts[3] ~= "-" and not parts[3]:match("^[KQkq]+$") then
		return nil, "Invalid castling field"
	end
	if parts[4] ~= "-" and not parts[4]:match("^[a-h][36]$") then
		return nil, "Invalid en passant field"
	end
	local board = {}
	local rowIdx = 1
	local colIdx = 1
	for i = 1, #parts[1] do
		local ch = parts[1]:sub(i, i)
		if ch == "/" then
			if colIdx ~= 9 or rowIdx >= 8 then
				return nil, "Invalid rank length"
			end
			rowIdx += 1
			colIdx = 1
		elseif ch >= "1" and ch <= "8" then
			colIdx += (tonumber(ch) or 0)
		elseif ch:match("[pnbrqkPNBRQK]") then
			if colIdx > 8 then
				return nil, "Rank overflow"
			end
			board[(rowIdx - 1) * 8 + colIdx] = ch
			colIdx += 1
		else
			return nil, "Invalid piece char"
		end
	end
	if rowIdx ~= 8 or colIdx ~= 9 then
		return nil, "Incomplete board ranks"
	end
	local halfmove = math.max(0, math.floor(tonumber(parts[5]) or 0))
	local fullmove = math.max(1, math.floor(tonumber(parts[6]) or 1))
	local state = {
		board = board,
		turn = parts[2],
		castling = parts[3],
		ep = parts[4],
		halfmove = halfmove,
		fullmove = fullmove,
	}
	local valid, validErr = validateFenState(state)
	if not valid then
		return nil, validErr
	end
	return state, nil
end

local function validateFenString(fenStr)
	local state, errReason = parseFenState(fenStr)
	return state ~= nil, errReason
end

local function serializeFenState(st)
	local rows = {}
	for r = 1, 8 do
		local emptyCount = 0
		local rowChars = {}
		for c = 1, 8 do
			local p = st.board[(r - 1) * 8 + c]
			if p then
				if emptyCount > 0 then
					table.insert(rowChars, tostring(emptyCount))
					emptyCount = 0
				end
				table.insert(rowChars, p)
			else
				emptyCount += 1
			end
		end
		if emptyCount > 0 then
			table.insert(rowChars, tostring(emptyCount))
		end
		rows[r] = table.concat(rowChars)
	end
	local castling = (st.castling ~= "" and st.castling) or "-"
	return table.concat({
		table.concat(rows, "/"),
		st.turn,
		castling,
		st.ep,
		tostring(st.halfmove),
		tostring(st.fullmove),
	}, " ")
end

local function stripCastlingRight(castlingStr, charToRemove)
	if castlingStr == "-" or castlingStr == "" then
		return "-"
	end
	local out = castlingStr:gsub(charToRemove, "")
	return (out == "" and "-") or out
end

local function applyUciToFenState(st, uci)
	if typeof(uci) ~= "string" or #uci < 4 then
		return false
	end
	local fCol, fRow = parseAlgCoords(uci:sub(1, 2))
	local tCol, tRow = parseAlgCoords(uci:sub(3, 4))
	if not fCol or not tCol then
		return false
	end
	local fromIdx = (fRow - 1) * 8 + fCol
	local toIdx = (tRow - 1) * 8 + tCol
	local piece = st.board[fromIdx]
	if not piece then
		return false
	end

	local target = st.board[toIdx]
	local isPawn = (piece == "P" or piece == "p")
	local isKing = (piece == "K" or piece == "k")
	local isCapture = (target ~= nil)

	-- En passant capture
	if isPawn and fCol ~= tCol and not target then
		local epTarget = coordsToAlg(tCol, tRow)
		if st.ep == epTarget then
			st.board[(fRow - 1) * 8 + tCol] = nil
			isCapture = true
		end
	end

	-- Castling rook move
	if isKing and math.abs(tCol - fCol) == 2 then
		if tCol == 7 then
			local rFrom = (fRow - 1) * 8 + 8
			local rTo = (fRow - 1) * 8 + 6
			st.board[rTo] = st.board[rFrom]
			st.board[rFrom] = nil
		elseif tCol == 3 then
			local rFrom = (fRow - 1) * 8 + 1
			local rTo = (fRow - 1) * 8 + 4
			st.board[rTo] = st.board[rFrom]
			st.board[rFrom] = nil
		end
	end

	-- Update castling rights for king/rook move or rook capture
	if piece == "K" then
		st.castling = stripCastlingRight(stripCastlingRight(st.castling, "K"), "Q")
	elseif piece == "k" then
		st.castling = stripCastlingRight(stripCastlingRight(st.castling, "k"), "q")
	end
	if fromIdx == 64 or toIdx == 64 then
		st.castling = stripCastlingRight(st.castling, "K")
	end
	if fromIdx == 57 or toIdx == 57 then
		st.castling = stripCastlingRight(st.castling, "Q")
	end
	if fromIdx == 8 or toIdx == 8 then
		st.castling = stripCastlingRight(st.castling, "k")
	end
	if fromIdx == 1 or toIdx == 1 then
		st.castling = stripCastlingRight(st.castling, "q")
	end

	-- Move piece & handle promotion
	local placed = piece
	if isPawn and #uci >= 5 then
		local pChar = uci:sub(5, 5):lower()
		if pChar == "q" or pChar == "r" or pChar == "b" or pChar == "n" then
			placed = (st.turn == "w") and pChar:upper() or pChar
		end
	end
	st.board[toIdx] = placed
	st.board[fromIdx] = nil

	-- Update en passant square
	if isPawn and math.abs(tRow - fRow) == 2 then
		st.ep = coordsToAlg(fCol, (fRow + tRow) * 0.5)
	else
		st.ep = "-"
	end

	if isPawn or isCapture then
		st.halfmove = 0
	else
		st.halfmove += 1
	end
	if st.turn == "b" then
		st.fullmove += 1
		st.turn = "w"
	else
		st.turn = "b"
	end
	return true
end

local function buildFenFromSession(startFen, ucis)
	local state = parseFenState(startFen)
	if not state then
		state = parseFenState(STOCKFISH_DEFAULT_START_FEN)
	end
	if not state then
		return STOCKFISH_DEFAULT_START_FEN, true, nil
	end
	if typeof(ucis) == "table" then
		for i = 1, #ucis do
			if not applyUciToFenState(state, ucis[i]) then
				break
			end
		end
	end
	local outFen = serializeFenState(state)
	local valid, reason = validateFenString(outFen)
	if not valid then
		return outFen, false, reason
	end
	return outFen, true, nil
end

-- Chess helpers used to check what the API sends back ---------------------------
local function isUciMove(value)
	return typeof(value) == "string" and value:match("^[a-h][1-8][a-h][1-8][qrbn]?$") ~= nil
end

-- First four FEN fields (placement, side, castling, en passant). The clocks may differ.
local function fenPositionKey(fen)
	local parts = {}
	for token in tostring(fen):gmatch("%S+") do
		table.insert(parts, token)
		if #parts == 4 then
			break
		end
	end
	return table.concat(parts, " ")
end

-- The move must start on a piece that belongs to the side to move in the position we sent.
local function moveStartsFromSideToMove(fen, uci)
	local state = parseFenState(fen)
	if not state or not isUciMove(uci) then
		return false
	end
	local col, row = parseAlgCoords(uci:sub(1, 2))
	if not col then
		return false
	end
	local piece = state.board[(row - 1) * 8 + col]
	if not piece then
		return false
	end
	return (piece:match("%u") ~= nil) == (state.turn == "w")
end

-- HTTP transport -------------------------------------------------------------------
local NO_HTTP_FN_MESSAGE = "This executor has no HTTP request function"

local function resolveHttpRequestFn()
	if typeof(request) == "function" then
		return request
	end
	if typeof(syn) == "table" and typeof(syn.request) == "function" then
		return syn.request
	end
	if typeof(http) == "table" and typeof(http.request) == "function" then
		return http.request
	end
	if typeof(http_request) == "function" then
		return http_request
	end
	return nil
end

local function performSingleHttpRequest(url, method, headers, bodyStr, timeoutSec)
	local execFn = resolveHttpRequestFn()
	if not execFn then
		return false, 0, nil, NO_HTTP_FN_MESSAGE, nil
	end
	local reqArgs = {
		Url = url,
		Method = method,
		Headers = headers,
		Timeout = timeoutSec,
	}
	if bodyStr ~= nil then
		reqArgs.Body = bodyStr
	end
	local okCall, res = pcall(execFn, reqArgs)
	if not okCall then
		return false, 0, nil, tostring(res), nil
	end
	if typeof(res) ~= "table" then
		return false, 0, nil, "Invalid HTTP response", nil
	end
	local code = tonumber(res.StatusCode or res.Status) or 0
	local rawBody = typeof(res.Body) == "string" and res.Body or ""
	if code == 0 then
		return false, 0, rawBody, "Connection failed", nil
	end
	return true, code, rawBody, nil, res.Headers
end

local function isTimeoutMessage(message)
	local low = tostring(message or ""):lower()
	return low:find("timeout", 1, true) ~= nil or low:find("timed out", 1, true) ~= nil
end

-- HTTPS first. Plain HTTP is only tried when HTTPS fails at the transport layer
-- (never after a timeout, which would double the wait on long analyses).
local function performHttpRequest(method, path, headers, bodyStr, timeoutSec)
	if not resolveHttpRequestFn() then
		return false, 0, nil, NO_HTTP_FN_MESSAGE, "NONE", nil
	end
	local okHttps, codeHttps, bodyHttps, errHttps, hdrHttps =
		performSingleHttpRequest(STOCKFISH_HTTPS_BASE .. path, method, headers, bodyStr, timeoutSec)
	if okHttps and codeHttps > 0 then
		return true, codeHttps, bodyHttps, nil, "HTTPS", hdrHttps
	end
	if isTimeoutMessage(errHttps) then
		return false, 0, nil, errHttps, "NONE", nil
	end
	local okHttp, codeHttp, bodyHttp, errHttp, hdrHttp =
		performSingleHttpRequest(STOCKFISH_HTTP_BASE .. path, method, headers, bodyStr, timeoutSec)
	if okHttp and codeHttp > 0 then
		return true, codeHttp, bodyHttp, nil, "HTTP", hdrHttp
	end
	return false, 0, nil, errHttp or errHttps or "Network request failed", "NONE", nil
end

local function readHeader(headers, name)
	if typeof(headers) ~= "table" then
		return nil
	end
	local wanted = name:lower()
	for key, value in pairs(headers) do
		if typeof(key) == "string" and key:lower() == wanted then
			return value
		end
	end
	return nil
end

Runtime.checkStockfishHealth = function(callback)
	task.spawn(function()
		local okNet, code, rawBody, netErr, proto = performHttpRequest("GET", "/health", {
			["Accept"] = "application/json",
		}, nil, 8)
		if not okNet then
			if callback then
				callback(false, netErr or "Health check failed")
			end
			return
		end
		if code ~= 200 then
			if callback then
				callback(false, "Health HTTP " .. tostring(code))
			end
			return
		end
		local okDec, data = pcall(function()
			return HttpService:JSONDecode(rawBody)
		end)
		if okDec and typeof(data) == "table" and data.status == "ok" then
			local engName = typeof(data.engine) == "string" and data.engine or "Stockfish"
			if callback then
				callback(true, engName .. " · " .. tostring(proto))
			end
		else
			if callback then
				callback(false, "Invalid /health payload")
			end
		end
	end)
end

local function formatStockfishHttpError(code, data, netErr)
	if netErr and netErr ~= "" then
		if netErr == NO_HTTP_FN_MESSAGE then
			return netErr, "NO_HTTP"
		end
		if isTimeoutMessage(netErr) then
			return "Request timed out", "TIMEOUT"
		end
		return "Network error", "NETWORK"
	end
	local serverMsg = (typeof(data) == "table" and typeof(data.error) == "string" and data.error) or nil
	if code == 400 then
		return serverMsg or "Invalid FEN or parameter (400)", "HTTP_400"
	elseif code == 401 or code == 403 then
		return "Access denied by the Stockfish server (" .. tostring(code) .. ")", "HTTP_" .. tostring(code)
	elseif code == 413 then
		return "Request too large (413)", "HTTP_413"
	elseif code == 429 then
		return "Too many requests, slow down (429)", "HTTP_429"
	elseif code == 500 then
		return serverMsg or "Stockfish engine error (500)", "HTTP_500"
	elseif code == 502 or code == 503 or code == 504 then
		return "Stockfish server busy (" .. tostring(code) .. ")", "HTTP_" .. tostring(code)
	elseif code == 0 then
		return "Connection failed", "HTTP_0"
	end
	return serverMsg or ("Server error (" .. tostring(code) .. ")"), "HTTP_" .. tostring(code)
end

local function waitWhileTicketActive(seconds, isTicketActive)
	local deadline = os.clock() + seconds
	while os.clock() < deadline do
		if Runtime.IsDestroyed or (isTicketActive and not isTicketActive()) then
			return false
		end
		task.wait(math.min(0.1, math.max(0.02, deadline - os.clock())))
	end
	return not Runtime.IsDestroyed and (not isTicketActive or isTicketActive())
end

-- /analyze response ------------------------------------------------------------------
-- evaluation is reported by the API from White's point of view: positive = White is better.
local function parseEvaluation(raw)
	if typeof(raw) ~= "table" then
		return nil
	end
	if (raw.type == "cp" or raw.type == "mate") and typeof(raw.value) == "number" then
		return { type = raw.type, value = raw.value }
	end
	return nil
end

local function parseStockfishResponse(decoded, requestedFen)
	-- A real answer always carries the position it analysed; an error body or an
	-- unrelated JSON document must never be mistaken for "game over".
	if typeof(decoded.fen) ~= "string" then
		return { ok = false, errCode = "BAD_RESPONSE", errMsg = "Unexpected reply from Stockfish server" }
	end
	if fenPositionKey(decoded.fen) ~= fenPositionKey(requestedFen) then
		return { ok = false, errCode = "FEN_MISMATCH", errMsg = "Server analysed a different position" }
	end
	local bestmove = nil
	if decoded.bestmove ~= nil then
		if not isUciMove(decoded.bestmove) then
			return { ok = false, errCode = "BAD_MOVE", errMsg = "Server returned an invalid move" }
		end
		bestmove = decoded.bestmove
	end
	local pv = nil
	local lines = decoded.lines
	if typeof(lines) == "table" and typeof(lines[1]) == "table" and typeof(lines[1].pv) == "table" then
		pv = {}
		for _, mv in ipairs(lines[1].pv) do
			if not isUciMove(mv) then
				break
			end
			table.insert(pv, mv)
		end
	end
	return {
		ok = true,
		gameOver = (bestmove == nil),
		bestmove = bestmove,
		ponder = isUciMove(decoded.ponder) and decoded.ponder or nil,
		depth = (typeof(decoded.depth) == "number") and decoded.depth or nil,
		evaluation = parseEvaluation(decoded.evaluation),
		pv = pv,
		engine = (typeof(decoded.engine) == "string") and decoded.engine or "Stockfish",
		timeMs = (typeof(decoded.timeMs) == "number") and decoded.timeMs or nil,
	}
end

local function analyzeWithStockfish(fen, depthVal, movetimeVal, isTicketActive)
	local fenValid, fenErr = validateFenString(fen)
	if not fenValid then
		return { ok = false, noRetry = true, errCode = "BAD_FEN", errMsg = fenErr or "Invalid FEN" }
	end

	local depth = normalizeStockfishDepth(depthVal)
	local movetime = normalizeStockfishMovetime(movetimeVal)
	local okEncode, bodyStr = pcall(function()
		return HttpService:JSONEncode({ fen = fen, depth = depth, movetime = movetime })
	end)
	if not okEncode or typeof(bodyStr) ~= "string" then
		return { ok = false, noRetry = true, errCode = "ENCODE", errMsg = "Failed to encode JSON payload" }
	end

	local headers = {
		["Content-Type"] = "application/json",
		["Accept"] = "application/json",
	}
	-- The server may queue the request and then searches for up to `movetime`.
	local timeoutSec = math.clamp(movetime / 1000 + 25, 25, 90)
	local cancelled = { ok = false, cancelled = true, errCode = "CANCELLED", errMsg = "Request cancelled" }

	local netRetries, rateRetries, gatewayRetries, serverRetries = 0, 0, 0, 0
	while true do
		if Runtime.IsDestroyed or (isTicketActive and not isTicketActive()) then
			return cancelled
		end

		local okNet, statusCode, rawBody, netErr, _, respHeaders =
			performHttpRequest("POST", "/analyze", headers, bodyStr, timeoutSec)
		if Runtime.IsDestroyed or (isTicketActive and not isTicketActive()) then
			return cancelled
		end

		local retryWait = nil
		if not okNet then
			local msg, codeKey = formatStockfishHttpError(statusCode, nil, netErr)
			if codeKey == "NETWORK" and netRetries < 1 then
				netRetries += 1
				retryWait = 0.45
			else
				return { ok = false, errCode = codeKey, errMsg = msg }
			end
		else
			local decoded = nil
			if typeof(rawBody) == "string" and rawBody ~= "" then
				local okDec, resObj = pcall(function()
					return HttpService:JSONDecode(rawBody)
				end)
				if okDec and typeof(resObj) == "table" then
					decoded = resObj
				end
			end

			if statusCode == 200 then
				if not decoded then
					return { ok = false, errCode = "BAD_JSON", errMsg = "Malformed JSON from Stockfish" }
				end
				return parseStockfishResponse(decoded, fen)
			elseif statusCode == 429 then
				if rateRetries < 2 then
					rateRetries += 1
					retryWait = math.clamp(tonumber(readHeader(respHeaders, "Retry-After")) or 2, 1, 10)
				end
			elseif statusCode == 502 or statusCode == 503 or statusCode == 504 then
				if gatewayRetries < 2 then
					gatewayRetries += 1
					retryWait = gatewayRetries == 1 and 1.0 or 2.0
				end
			elseif statusCode == 500 or statusCode == 408 then
				if serverRetries < 1 then
					serverRetries += 1
					retryWait = 0.35
				end
			end

			if not retryWait then
				local msg, codeKey = formatStockfishHttpError(statusCode, decoded, nil)
				return { ok = false, noRetry = (statusCode == 400 or statusCode == 413), errCode = codeKey, errMsg = msg }
			end
		end

		if not waitWhileTicketActive(retryWait, isTicketActive) then
			return cancelled
		end
	end
end

local function mapUciToInstruction(uciStr, meta)
	if typeof(uciStr) ~= "string" or #uciStr < 4 then
		return nil
	end
	local fromAlg = uciStr:sub(1, 2):lower()
	local toAlg = uciStr:sub(3, 4):lower()
	local promo = (#uciStr >= 5) and uciStr:sub(5, 5):lower() or nil
	if not BoardHelper or typeof(BoardHelper.algToIndex64) ~= "function" then
		return nil
	end
	local ok1, fromIdx = pcall(BoardHelper.algToIndex64, fromAlg)
	local ok2, toIdx = pcall(BoardHelper.algToIndex64, toAlg)
	if not ok1 or not ok2 or not fromIdx or not toIdx then
		return nil
	end
	return {
		fromAlg = fromAlg,
		toAlg = toAlg,
		fromIdx = fromIdx,
		toIdx = toIdx,
		promo = promo,
		ponder = meta and meta.ponder or nil,
		depth = meta and meta.depth or nil,
		evaluation = meta and meta.evaluation or nil, -- White's point of view (cp or mate)
		pv = meta and meta.pv or nil,
		engine = meta and meta.engine or nil,
		timeMs = meta and meta.timeMs or nil,
	}
end

local function initChessEngine()
	local Vis = {
		nativeArrowActive = false,
		boxIndicatorActive = false,
		customArrowActive = false,
		visualFadeToken = 0,
		activeFromAlg = nil,
		activeToAlg = nil,
		activeFromIdx = nil,
		activeToIdx = nil,
		activeBoardFlipped = false,
		cachedBoardContainer = nil,
		cachedGridBoard = nil,
		cachedGridSize = nil,
		cachedGridRotation = nil,
		cachedGridMatrix = nil,
		cachedA1Idx = nil,
		cachedH8Idx = nil,
		cachedBoardFlipped = false,
		lastFlipCheckAt = 0,
		cachedGuiInset = nil,
		lastGeomSig = "",
		-- Exact rectangle snapshots supplied to the arrow and box renderers.
		renderedFromPos = nil,
		renderedFromSize = nil,
		renderedToPos = nil,
		renderedToSize = nil,
		-- Exact overlay-local coordinates of the rendered arrow's origin dot and
		-- arrowhead tip. Auto Move clicks these points, not a separately inferred
		-- square center, so the taps follow the visible arrow pixel-for-pixel.
		renderedArrowStartPos = nil,
		renderedArrowEndPos = nil,
		renderedArrowFromAlg = nil,
		renderedArrowToAlg = nil,
		renderedArrowFlipped = nil,
		boxGradAngle = 35,
		squareLookupCache = {},
		FromBox3D = nil,
		ToBox3D = nil,
	}

	local CalibrationOrigin = Instance.new("Frame")
	CalibrationOrigin.Name = "CalibrationOrigin"
	CalibrationOrigin.Position = UDim2.fromOffset(0, 0)
	CalibrationOrigin.Size = UDim2.fromOffset(1, 1)
	CalibrationOrigin.BackgroundTransparency = 1
	CalibrationOrigin.BorderSizePixel = 0
	CalibrationOrigin.Active = false
	CalibrationOrigin.ZIndex = 1
	CalibrationOrigin.Parent = BoardOverlayGui

	local function createSquareOverlay(name, strokeThickness)
		local frame = Instance.new("Frame")
		frame.Name = name
		frame.BackgroundColor3 = Color3.new(1, 1, 1)
		frame.BackgroundTransparency = 1
		frame.BorderSizePixel = 0
		frame.Visible = false
		frame.Active = false
		frame.Selectable = false
		frame.ZIndex = 10
		frame.Parent = BoardOverlayGui

		local corner = UIHelpers.addCorner(frame, UDim.new(0, 8))
		local fillGrad = Instance.new("UIGradient")
		fillGrad.Rotation = 35
		fillGrad.Parent = frame
		local stroke = UIHelpers.addStroke(frame, Color3.new(1, 1, 1), strokeThickness, 1)
		local strokeGrad = Instance.new("UIGradient")
		strokeGrad.Rotation = 35
		strokeGrad.Parent = stroke
		return {
			frame = frame,
			corner = corner,
			fillGrad = fillGrad,
			stroke = stroke,
			strokeGrad = strokeGrad,
		}
	end

	local FromBox2D = createSquareOverlay("FromSquareBox", 1.9)
	local ToBox2D   = createSquareOverlay("ToSquareBox", 2.4)

	-- Synchronized SleekChevronArrow composited inside axis-aligned CanvasGroups (supports 2-stop gradient & rounded edges)
	local CustomArrowRoot = Instance.new("Frame")
	CustomArrowRoot.Name = "SleekChevronArrow"
	CustomArrowRoot.Position = UDim2.fromOffset(0, 0)
	CustomArrowRoot.Size = UDim2.fromScale(1, 1)
	CustomArrowRoot.BackgroundTransparency = 1
	CustomArrowRoot.Visible = false
	CustomArrowRoot.Active = false
	CustomArrowRoot.Selectable = false
	CustomArrowRoot.ZIndex = 15
	CustomArrowRoot.Parent = BoardOverlayGui

	local function createArrowLayer(name, zIndex, col)
		local okCg, container = pcall(Instance.new, "CanvasGroup")
		local isCg = okCg and container ~= nil
		if not isCg then
			container = Instance.new("Frame")
		end
		container.Name = name
		container.AnchorPoint = Vector2.new(0.5, 0.5)
		container.Position = UDim2.fromOffset(0, 0)
		container.Size = UDim2.fromOffset(10, 10)
		container.BackgroundTransparency = 1
		container.BorderSizePixel = 0
		container.Active = false
		container.ZIndex = zIndex
		if isCg then
			container.GroupColor3 = Color3.new(1, 1, 1)
			container.GroupTransparency = 1
		end
		container.Parent = CustomArrowRoot

		local layerGrad = nil
		if isCg then
			layerGrad = Instance.new("UIGradient")
			layerGrad.Rotation = 0
			layerGrad.Parent = container
		end

		local function makePart(partName, cornerRadius, partZ)
			local f = Instance.new("Frame")
			f.Name = partName
			f.AnchorPoint = Vector2.new(0.5, 0.5)
			f.BackgroundColor3 = isCg and col or Color3.new(1, 1, 1)
			f.BackgroundTransparency = isCg and 0 or 1
			f.BorderSizePixel = 0
			f.Active = false
			f.ZIndex = partZ
			f.Parent = container
			if cornerRadius then
				UIHelpers.addCorner(f, cornerRadius)
			end
			return f
		end

		local shaftPart = makePart("Shaft", UDim.new(1, 0), zIndex)
		local shaftGrad = nil
		if not isCg then
			shaftGrad = Instance.new("UIGradient")
			shaftGrad.Rotation = 0
			shaftGrad.Parent = shaftPart
		end

		return {
			root = container,
			isCanvasGroup = isCg,
			grad = layerGrad,
			shaftGrad = shaftGrad,
			dot = makePart("OriginDot", UDim.new(1, 0), zIndex + 1),
			shaft = shaftPart,
			tipL = makePart("TipWingLeft", UDim.new(0, 3), zIndex + 1),
			tipR = makePart("TipWingRight", UDim.new(0, 3), zIndex + 1),
			apex = makePart("TipApex", UDim.new(0, 2), zIndex + 1),
			t0 = 0.15,
			t1 = 0.85,
		}
	end

	local HaloLayer  = createArrowLayer("HaloGroup", 14, Theme.AmoledBlack)
	local ArrowLayer = createArrowLayer("ArrowGroup", 16, Color3.new(1, 1, 1))

	local function getOverlayOrigin()
		if CalibrationOrigin and CalibrationOrigin.Parent then
			return CalibrationOrigin.AbsolutePosition
		end
		return Vector2.new(0, 0)
	end

	local SCREEN_INSETS_SUPPORTED = pcall(function()
		local probe = Instance.new("ScreenGui")
		local _ = probe.ScreenInsets
		probe:Destroy()
	end)

	local function getGuiScreenPos(obj)
		local pos = obj.AbsolutePosition
		local ownerGui = obj:FindFirstAncestorWhichIsA("ScreenGui")
		-- GUIs that ignore the top-bar inset (or use ScreenInsets.None) already
		-- report full-screen coordinates.
		if not ownerGui or ownerGui.IgnoreGuiInset then
			return pos
		end
		if SCREEN_INSETS_SUPPORTED and ownerGui.ScreenInsets == Enum.ScreenInsets.None then
			return pos
		end
		local guiAbs = ownerGui.AbsolutePosition
		if guiAbs.X == 0 and guiAbs.Y == 0 then
			if not Vis.cachedGuiInset then
				local okInset, topLeftInset = pcall(function()
					return GuiService:GetGuiInset()
				end)
				Vis.cachedGuiInset = (okInset and typeof(topLeftInset) == "Vector2") and topLeftInset or Vector2.new(0, 0)
			end
			return pos + Vis.cachedGuiInset
		end
		return pos
	end

	local function isGuiRenderable(obj)
		if typeof(obj) ~= "Instance" or not obj:IsDescendantOf(game) then
			return false
		end
		if obj:IsA("GuiObject") then
			if not obj.Visible or obj.AbsoluteSize.X <= 4 or obj.AbsoluteSize.Y <= 4 then
				return false
			end
			local ancestorGui = obj:FindFirstAncestorWhichIsA("ScreenGui")
			if ancestorGui and not ancestorGui.Enabled then
				return false
			end
			local cur = obj.Parent
			while cur and cur:IsA("GuiObject") do
				if not cur.Visible then
					return false
				end
				cur = cur.Parent
			end
			return true
		elseif obj:IsA("BasePart") then
			return true
		end
		return false
	end

	local function isSquareBoardFrame(obj)
		if not isGuiRenderable(obj) or not obj:IsA("GuiObject") then
			return false
		end
		local s = obj.AbsoluteSize
		if s.X < 140 or s.Y < 140 then
			return false
		end
		if math.abs(s.X - s.Y) > math.max(24, s.X * 0.08) then
			return false
		end
		return true
	end

	local function getGridSquareChildren(frame)
		local tiles = {}
		local nonImgTiles = {}
		local expectedW = frame.AbsoluteSize.X / 8
		for _, child in ipairs(frame:GetChildren()) do
			if child:IsA("GuiObject") and child.Visible then
				local cw = child.AbsoluteSize.X
				local ch = child.AbsoluteSize.Y
				if cw > 8 and math.abs(cw - expectedW) <= expectedW * 0.35 and math.abs(cw - ch) <= 8 then
					table.insert(tiles, child)
					if not child:IsA("ImageLabel") then
						table.insert(nonImgTiles, child)
					end
				end
			end
		end
		if #tiles > 64 and #nonImgTiles == 64 then
			return nonImgTiles
		end
		return tiles
	end

	local function countGridSquareChildren(frame)
		return #getGridSquareChildren(frame)
	end

	local function isVerifiedBoardContainer(desc)
		if not isSquareBoardFrame(desc) then
			return false
		end
		if desc:FindFirstChildOfClass("UIGridLayout") then
			return true
		end
		if countGridSquareChildren(desc) == 64 then
			return true
		end
		if desc:FindFirstChild("a1", true) and desc:FindFirstChild("h8", true) then
			return true
		end
		return false
	end

	local function findBoardContainer()
		if Vis.cachedBoardContainer and isVerifiedBoardContainer(Vis.cachedBoardContainer) then
			return Vis.cachedBoardContainer
		end
		Vis.cachedBoardContainer = nil

		local board = App and App.board

		if typeof(board) == "table" then
			for _, field in ipairs({ "boardFrame", "frame", "container", "grid", "squaresFrame", "gui", "root", "ui", "view", "main", "_frame", "_gui", "board" }) do
				local candidate = board[field]
				if typeof(candidate) == "Instance" then
					if isVerifiedBoardContainer(candidate) then
						Vis.cachedBoardContainer = candidate
						return candidate
					end
					for _, desc in ipairs(candidate:GetDescendants()) do
						if isVerifiedBoardContainer(desc) then
							Vis.cachedBoardContainer = desc
							return desc
						end
					end
				end
			end

			for _, field in ipairs({ "squares", "tiles", "cells", "squareFrames", "arrows", "_arrows", "arrowMap", "arrowContainer", "overlay", "pieces", "_pieces" }) do
				local sub = board[field]
				if typeof(sub) == "Instance" then
					local p = sub
					while p and p:IsA("GuiObject") do
						if isVerifiedBoardContainer(p) then
							Vis.cachedBoardContainer = p
							return p
						end
						p = p.Parent
					end
				elseif typeof(sub) == "table" then
					for _, v in pairs(sub) do
						if typeof(v) == "Instance" then
							local p = v
							while p and p:IsA("GuiObject") do
								if isVerifiedBoardContainer(p) then
									Vis.cachedBoardContainer = p
									return p
								end
								p = p.Parent
							end
						end
					end
				end
			end

			for _, v in pairs(board) do
				if typeof(v) == "Instance" then
					if isVerifiedBoardContainer(v) then
						Vis.cachedBoardContainer = v
						return v
					end
					for _, desc in ipairs(v:GetDescendants()) do
						if isVerifiedBoardContainer(desc) then
							Vis.cachedBoardContainer = desc
							return desc
						end
					end
				end
			end
		end

		local pgui = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
		if pgui then
			local bestCandidate = nil
			local bestScore = 0

			for _, childGui in ipairs(pgui:GetChildren()) do
				if childGui ~= ScreenGui and childGui ~= BoardOverlayGui and childGui:IsA("ScreenGui") and childGui.Enabled then
					for _, desc in ipairs(childGui:GetDescendants()) do
						if isSquareBoardFrame(desc) then
							local score = 0
							local hasA1H8 = (desc:FindFirstChild("a1", true) ~= nil and desc:FindFirstChild("h8", true) ~= nil)
							local sqChildren = countGridSquareChildren(desc)
							local gridLayout = desc:FindFirstChildOfClass("UIGridLayout")
							if hasA1H8 then
								score += 180
							end
							if sqChildren == 64 then
								score += 140
							elseif sqChildren > 64 then
								score += 90
							end
							if gridLayout then
								local cellX = gridLayout.CellSize.X.Scale
								if cellX > 0.11 and cellX < 0.14 then
									score += 80
								end
							end
							local lname = desc.Name:lower()
							if lname:find("board") or lname:find("square") or lname:find("tile") or lname:find("grid") or lname:find("chess") then
								score += 25
							end

							if score > bestScore then
								bestScore = score
								bestCandidate = desc
							end
						end
					end
				end
			end

			if bestCandidate and bestScore >= 140 then
				Vis.cachedBoardContainer = bestCandidate
				return bestCandidate
			end
		end

		return nil
	end

	local function resolveRenderableEntry(entry)
		if isGuiRenderable(entry) then
			return entry
		elseif typeof(entry) == "table" then
			for _, field in ipairs({ "frame", "gui", "button", "part", "instance", "root", "tile", "ui", "square", "cell", "box", "node", "model", "base", "obj" }) do
				local v = entry[field]
				if isGuiRenderable(v) then
					return v
				end
			end
			for _, v in pairs(entry) do
				if isGuiRenderable(v) then
					return v
				end
			end
		end
		return nil
	end

	local function findSquareInTable(tbl, alg, idx64)
		if typeof(tbl) ~= "table" then
			return nil
		end
		local direct = tbl[alg] or tbl[alg:lower()] or tbl[alg:upper()]
		if direct ~= nil then
			local resolved = resolveRenderableEntry(direct)
			if resolved then
				return resolved
			end
		end
		if idx64 ~= nil and BoardHelper and typeof(BoardHelper.algToIndex64) == "function" then
			if Vis.cachedA1Idx == nil or Vis.cachedH8Idx == nil then
				local okA1, a1Idx = pcall(BoardHelper.algToIndex64, "a1")
				local okH8, h8Idx = pcall(BoardHelper.algToIndex64, "h8")
				if okA1 and okH8 then
					Vis.cachedA1Idx = a1Idx
					Vis.cachedH8Idx = h8Idx
				end
			end
			local a1Idx, h8Idx = Vis.cachedA1Idx, Vis.cachedH8Idx
			if a1Idx ~= nil and h8Idx ~= nil and tbl[a1Idx] ~= nil and tbl[h8Idx] ~= nil and tbl[a1Idx] ~= tbl[h8Idx] then
				local resolved = resolveRenderableEntry(tbl[idx64])
				if resolved then
					return resolved
				end
			end
		end
		return nil
	end

	local function findSquareObject(alg, idx64)
		if not alg then
			return nil
		end
		local cached = Vis.squareLookupCache[alg]
		if isGuiRenderable(cached) then
			return cached
		end
		Vis.squareLookupCache[alg] = nil

		if idx64 == nil and BoardHelper and typeof(BoardHelper.algToIndex64) == "function" then
			local okIdx, resolvedIdx = pcall(BoardHelper.algToIndex64, alg)
			if okIdx then
				idx64 = resolvedIdx
			end
		end

		local board = App and App.board
		if typeof(board) == "table" then
			local directSelf = findSquareInTable(board, alg, idx64)
			if directSelf then
				Vis.squareLookupCache[alg] = directSelf
				return directSelf
			end
			for _, field in ipairs({ "squares", "tiles", "cells", "squareFrames", "squareObjects", "_squares", "_tiles", "_cells", "nodes", "grid", "boardSquares" }) do
				local found = findSquareInTable(board[field], alg, idx64)
				if found then
					Vis.squareLookupCache[alg] = found
					return found
				end
			end
			for _, v in pairs(board) do
				if typeof(v) == "table" and v ~= board then
					local found = findSquareInTable(v, alg, idx64)
					if found then
						Vis.squareLookupCache[alg] = found
						return found
					end
				elseif typeof(v) == "Instance" and (v:IsA("Model") or v:IsA("Folder")) then
					local found3d = v:FindFirstChild(alg, true) or v:FindFirstChild(alg:lower(), true) or v:FindFirstChild(alg:upper(), true)
					if found3d and found3d:IsA("BasePart") then
						Vis.squareLookupCache[alg] = found3d
						return found3d
					end
				end
			end
		end

		local container = findBoardContainer()
		if container then
			local targetAlg = alg:lower()
			for _, desc in ipairs(container:GetDescendants()) do
				if isGuiRenderable(desc) and desc.Name:lower() == targetAlg then
					Vis.squareLookupCache[alg] = desc
					return desc
				end
			end
		end

		return nil
	end

	local function detectBoardFlipped(session, myTurn)
		local a1Obj = findSquareObject("a1")
		local h8Obj = findSquareObject("h8")
		if a1Obj and h8Obj and a1Obj:IsA("GuiObject") and h8Obj:IsA("GuiObject") then
			local a1Pos = getGuiScreenPos(a1Obj)
			local h8Pos = getGuiScreenPos(h8Obj)
			if math.abs(a1Pos.Y - h8Pos.Y) > 10 then
				return h8Pos.Y > a1Pos.Y
			end
			if math.abs(a1Pos.X - h8Pos.X) > 10 then
				return a1Pos.X > h8Pos.X
			end
		end

		local container = findBoardContainer()
		if container then
			local searchScope = (container.Parent and container.Parent:IsA("GuiObject")) and container.Parent or container
			local lbl1, lbl8, lblA, lblH
			for _, desc in ipairs(searchScope:GetDescendants()) do
				if desc:IsA("TextLabel") and desc.Visible then
					local txt = desc.Text:lower()
					if txt == "1" then
						lbl1 = desc
					elseif txt == "8" then
						lbl8 = desc
					elseif txt == "a" then
						lblA = desc
					elseif txt == "h" then
						lblH = desc
					end
				end
			end
			if lbl1 and lbl8 then
				local p1 = getGuiScreenPos(lbl1)
				local p8 = getGuiScreenPos(lbl8)
				if math.abs(p1.Y - p8.Y) > 10 then
					return p8.Y > p1.Y
				end
			end
			if lblA and lblH then
				local pA = getGuiScreenPos(lblA)
				local pH = getGuiScreenPos(lblH)
				if math.abs(pA.X - pH.X) > 10 then
					return pA.X > pH.X
				end
			end
		end

		local board = App and App.board
		if typeof(board) == "table" then
			if typeof(board.flipped) == "boolean" then
				return board.flipped
			end
			if typeof(board.isFlipped) == "boolean" then
				return board.isFlipped
			end
			if typeof(board.blackAtBottom) == "boolean" then
				return board.blackAtBottom
			end
			if typeof(board.whiteAtBottom) == "boolean" then
				return not board.whiteAtBottom
			end
			for _, key in ipairs({ "orientation", "perspective", "side", "color", "myColor", "bottomColor" }) do
				local v = board[key]
				if v == "b" or v == "black" or v == "Black" then
					return true
				elseif v == "w" or v == "white" or v == "White" then
					return false
				end
			end
		end

		local baseFlipped = false
		local resolvedFromSession = false
		if typeof(session) == "table" then
			for _, key in ipairs({ "myColor", "color", "playerColor", "side" }) do
				local v = session[key]
				if v == "b" or v == "black" or v == "Black" then
					baseFlipped = true
					resolvedFromSession = true
					break
				elseif v == "w" or v == "white" or v == "White" then
					baseFlipped = false
					resolvedFromSession = true
					break
				end
			end
			if not resolvedFromSession and LocalPlayer then
				local uid = LocalPlayer.UserId
				if session.black == LocalPlayer or session.blackUserId == uid or session.blackId == uid then
					baseFlipped = true
					resolvedFromSession = true
				elseif session.white == LocalPlayer or session.whiteUserId == uid or session.whiteId == uid then
					baseFlipped = false
					resolvedFromSession = true
				end
			end
			if not resolvedFromSession and typeof(session.ucis) == "table" and typeof(myTurn) == "boolean" then
				local fenTurn = (typeof(session.startFen) == "string" and session.startFen:match("%s([wb])%s")) or "w"
				local startWhite = (fenTurn ~= "b")
				local whiteToMove
				if startWhite then
					whiteToMove = (#session.ucis % 2 == 0)
				else
					whiteToMove = (#session.ucis % 2 == 1)
				end
				if myTurn then
					baseFlipped = not whiteToMove
				else
					baseFlipped = whiteToMove
				end
			end
		end

		if container and math.abs((container.AbsoluteRotation % 360) - 180) < 15 then
			return not baseFlipped
		end
		return baseFlipped
	end

	local function getPaddedBoardRect(boardFrame)
		local bPos = getGuiScreenPos(boardFrame)
		local bSize = boardFrame.AbsoluteSize
		local pad = boardFrame:FindFirstChildOfClass("UIPadding")
		if pad then
			local left = pad.PaddingLeft.Offset + pad.PaddingLeft.Scale * bSize.X
			local right = pad.PaddingRight.Offset + pad.PaddingRight.Scale * bSize.X
			local top = pad.PaddingTop.Offset + pad.PaddingTop.Scale * bSize.Y
			local bottom = pad.PaddingBottom.Offset + pad.PaddingBottom.Scale * bSize.Y
			bPos = Vector2.new(bPos.X + left, bPos.Y + top)
			bSize = Vector2.new(math.max(16, bSize.X - left - right), math.max(16, bSize.Y - top - bottom))
		end
		return bPos, bSize
	end

	local function getSquareScreenRect(alg, flipped)
		local origin = getOverlayOrigin()
		local directObj = findSquareObject(alg)
		if directObj and directObj:IsA("GuiObject") then
			return getGuiScreenPos(directObj) - origin, directObj.AbsoluteSize
		end

		local boardFrame = findBoardContainer()
		if not boardFrame then
			return nil, nil
		end

		local file = string.byte(alg:lower(), 1) - string.byte("a")
		local rank = tonumber(alg:sub(2, 2))
		if not file or not rank or file < 0 or file > 7 or rank < 1 or rank > 8 then
			return nil, nil
		end

		local col = flipped and (7 - file) or file
		local row = flipped and (rank - 1) or (8 - rank)
		local bPos, bSize = getPaddedBoardRect(boardFrame)

		local chosen = nil
		if Vis.cachedGridBoard == boardFrame and Vis.cachedGridSize == boardFrame.AbsoluteSize
			and Vis.cachedGridRotation == boardFrame.AbsoluteRotation and Vis.cachedGridMatrix then
			chosen = Vis.cachedGridMatrix[row * 8 + col + 1]
		else
			local tiles = getGridSquareChildren(boardFrame)
			if #tiles == 64 then
				local cellH = bSize.Y / 8
				table.sort(tiles, function(a, b)
					local ra = math.round((getGuiScreenPos(a).Y - bPos.Y) / cellH)
					local rb = math.round((getGuiScreenPos(b).Y - bPos.Y) / cellH)
					if ra ~= rb then
						return ra < rb
					end
					return getGuiScreenPos(a).X < getGuiScreenPos(b).X
				end)
				Vis.cachedGridBoard = boardFrame
				Vis.cachedGridSize = boardFrame.AbsoluteSize
				Vis.cachedGridRotation = boardFrame.AbsoluteRotation
				Vis.cachedGridMatrix = tiles
				chosen = tiles[row * 8 + col + 1]
			end
		end
		if chosen and isGuiRenderable(chosen) then
			return getGuiScreenPos(chosen) - origin, chosen.AbsoluteSize
		end

		local sqSize = Vector2.new(bSize.X / 8, bSize.Y / 8)
		local sqPos = Vector2.new(bPos.X + col * sqSize.X, bPos.Y + row * sqSize.Y) - origin

		return sqPos, sqSize
	end

	local function applyRectToBox(boxData, pos, size)
		local sqMin = math.min(size.X, size.Y)
		local insetPx = math.clamp(math.round(sqMin * 0.045), 2, 3)
		boxData.frame.Position = UDim2.fromOffset(pos.X + insetPx, pos.Y + insetPx)
		boxData.frame.Size = UDim2.fromOffset(math.max(6, size.X - insetPx * 2), math.max(6, size.Y - insetPx * 2))
		boxData.corner.CornerRadius = UDim.new(0, math.clamp(math.round(sqMin * 0.16), 6, 11))
	end

	local function applyArrowLayerStyle(layer, col1, col2, a1, a2, instant)
		if layer.isCanvasGroup then
			local t0 = math.clamp(layer.t0 or 0.15, 0.01, 0.48)
			local t1 = math.clamp(layer.t1 or 0.85, 0.52, 0.99)
			if layer.grad then
				layer.grad.Color = ColorSequence.new({
					ColorSequenceKeypoint.new(0, col1),
					ColorSequenceKeypoint.new(t0, col1),
					ColorSequenceKeypoint.new(t1, col2),
					ColorSequenceKeypoint.new(1, col2),
				})
				layer.grad.Transparency = NumberSequence.new({
					NumberSequenceKeypoint.new(0, a1),
					NumberSequenceKeypoint.new(t0, a1),
					NumberSequenceKeypoint.new(t1, a2),
					NumberSequenceKeypoint.new(1, a2),
				})
			end
			if instant then
				UIHelpers.cancelTween(layer.root, "vis")
				layer.root.GroupTransparency = 0
			else
				UIHelpers.tween(layer.root, Tweens.QUART_FAST, { GroupTransparency = 0 }, "vis")
			end
			return
		end

		-- Fallback for environments without CanvasGroup
		layer.dot.BackgroundColor3 = col1
		layer.tipL.BackgroundColor3 = col2
		layer.tipR.BackgroundColor3 = col2
		layer.apex.BackgroundColor3 = col2
		if layer.shaftGrad then
			layer.shaft.BackgroundColor3 = Color3.new(1, 1, 1)
			layer.shaftGrad.Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, col1),
				ColorSequenceKeypoint.new(1, col2),
			})
		end
		local partTargets = {
			{ layer.dot, a1 },
			{ layer.shaft, (a1 + a2) * 0.5 },
			{ layer.tipL, a2 },
			{ layer.tipR, a2 },
			{ layer.apex, a2 },
		}
		for _, item in ipairs(partTargets) do
			local p, targetAlpha = item[1], item[2]
			if instant then
				UIHelpers.cancelTween(p, "vis")
				p.BackgroundTransparency = targetAlpha
			else
				UIHelpers.tween(p, Tweens.QUART_FAST, { BackgroundTransparency = targetAlpha }, "vis")
			end
		end
	end

	local function applyLayerTransparency(layer, alphaVal, instant)
		if layer.isCanvasGroup then
			if instant then
				UIHelpers.cancelTween(layer.root, "vis")
				layer.root.GroupTransparency = alphaVal
			else
				UIHelpers.tween(layer.root, Tweens.QUART_FAST, { GroupTransparency = alphaVal }, "vis")
			end
		else
			for _, part in ipairs({ layer.dot, layer.shaft, layer.tipL, layer.tipR, layer.apex }) do
				if instant then
					UIHelpers.cancelTween(part, "vis")
					part.BackgroundTransparency = alphaVal
				else
					UIHelpers.tween(part, Tweens.QUART_FAST, { BackgroundTransparency = alphaVal }, "vis")
				end
			end
		end
	end

	local function layoutLayerGeometry(layer, dist, boxW, boxH, shaftThickness, dotSize, wingLength, wingThickness, haloPad)
		local T = wingThickness + haloPad * 2
		local wLen = wingLength + haloPad * 2
		local sThick = shaftThickness + haloPad * 2
		local dSize = dotSize + haloPad * 2
		local cy = boxH * 0.5
		local startX = boxW * 0.5 - dist * 0.5
		local tipX = boxW * 0.5 + dist * 0.5
		local invSqrt2 = 0.70710678

		local tipAdjX = tipX + haloPad * invSqrt2
		local apexX = tipAdjX - T * invSqrt2

		layer.dot.Position = UDim2.fromOffset(startX, cy)
		layer.dot.Size = UDim2.fromOffset(dSize, dSize)
		layer.dot.Rotation = 0

		local shaftStopDist = math.max(T * 0.75, shaftThickness * 0.72)
		local shaftLen = math.max(2, dist - shaftStopDist)
		layer.shaft.Position = UDim2.fromOffset(startX + shaftLen * 0.5, cy)
		layer.shaft.Size = UDim2.fromOffset(shaftLen, sThick)
		layer.shaft.Rotation = 0

		local wingOffset = (wLen - T) * 0.5
		local wingDiag = wingOffset * invSqrt2
		layer.tipL.Position = UDim2.fromOffset(apexX - wingDiag, cy - wingDiag)
		layer.tipL.Size = UDim2.fromOffset(wLen, T)
		layer.tipL.Rotation = -135

		layer.tipR.Position = UDim2.fromOffset(apexX - wingDiag, cy + wingDiag)
		layer.tipR.Size = UDim2.fromOffset(wLen, T)
		layer.tipR.Rotation = 135

		layer.apex.Position = UDim2.fromOffset(apexX, cy)
		layer.apex.Size = UDim2.fromOffset(T, T)
		layer.apex.Rotation = 45

		layer.t0 = math.clamp((startX - dSize * 0.35) / boxW, 0.01, 0.48)
		layer.t1 = math.clamp(tipAdjX / boxW, 0.52, 0.99)
	end

	local function updateSleekArrowGeometry(fromPos, fromSize, toPos, toSize, withBoxes)
		-- Clear first so an invalid/hidden arrow can never leave an old click point
		-- that Auto Move might accidentally reuse for a newer engine suggestion.
		Vis.renderedArrowStartPos = nil
		Vis.renderedArrowEndPos = nil
		Vis.renderedArrowFromAlg = nil
		Vis.renderedArrowToAlg = nil
		Vis.renderedArrowFlipped = nil

		local p1 = fromPos + fromSize * 0.5
		local p2 = toPos + toSize * 0.5
		local delta = p2 - p1
		local rawDist = delta.Magnitude
		if rawDist < 6 then
			CustomArrowRoot.Visible = false
			return
		end

		local weightScale = 1.0
		if Config.arrowWeight == "Slim" then
			weightScale = 0.78
		elseif Config.arrowWeight == "Bold" then
			weightScale = 1.28
		end

		local sqMin = math.min(fromSize.X, fromSize.Y)
		local shaftThickness = math.clamp(math.floor(sqMin * 0.115 * weightScale), 3, 10)
		local wingThickness = math.clamp(math.round(shaftThickness * 0.74), 4, 8)
		local wingLength = math.clamp(math.round(sqMin * 0.31 * (0.9 + 0.12 * weightScale)), 11, 22)
		local dotSize = math.clamp(math.round(shaftThickness * 1.42), 5, 13)
		local haloPad = 1.5

		local dir = delta.Unit
		local fromTrim = withBoxes and math.min(rawDist * 0.14, sqMin * 0.16) or 0
		local toTrim = (withBoxes and rawDist > sqMin * 0.9) and math.min(rawDist * 0.10, sqMin * 0.08) or 0
		local startPt = p1 + dir * fromTrim
		local tipPt = p2 - dir * toTrim
		local spanDist = math.max(4, (tipPt - startPt).Magnitude)
		local midPt = (startPt + tipPt) * 0.5
		local baseDeg = math.deg(math.atan2(delta.Y, delta.X))

		-- These are the exact two endpoints used to lay out the visible arrow:
		-- startPt is the center of OriginDot; tipPt is the outer point of the
		-- chevron head. Keep them in BoardOverlayGui-local pixels. They are later
		-- translated to screen space exactly once using CalibrationOrigin.
		Vis.renderedArrowStartPos = startPt
		Vis.renderedArrowEndPos = tipPt
		Vis.renderedArrowFromAlg = Vis.activeFromAlg
		Vis.renderedArrowToAlg = Vis.activeToAlg
		Vis.renderedArrowFlipped = Vis.activeBoardFlipped

		local pad = wingLength + haloPad + 14
		local boxW = math.max(24, math.ceil(spanDist + pad * 2))
		local boxH = math.max(24, math.ceil((wingLength + dotSize) * 1.6 + haloPad * 2 + 16))
		local rootPos = UDim2.fromOffset(midPt.X, midPt.Y)
		local rootSize = UDim2.fromOffset(boxW, boxH)

		ArrowLayer.root.Position = rootPos
		ArrowLayer.root.Size = rootSize
		ArrowLayer.root.Rotation = baseDeg
		HaloLayer.root.Position = rootPos
		HaloLayer.root.Size = rootSize
		HaloLayer.root.Rotation = baseDeg

		layoutLayerGeometry(HaloLayer, spanDist, boxW, boxH, shaftThickness, dotSize, wingLength, wingThickness, haloPad)
		layoutLayerGeometry(ArrowLayer, spanDist, boxW, boxH, shaftThickness, dotSize, wingLength, wingThickness, 0)
	end

	local function clearNativeArrow()
		if Vis.nativeArrowActive then
			pcall(function()
				if App and App.board and typeof(App.board.setArrow) == "function" then
					App.board:setArrow("best", nil)
				end
			end)
			Vis.nativeArrowActive = false
		end
	end

	local function clearCustomVisuals()
		Vis.boxIndicatorActive = false
		Vis.customArrowActive = false
		Vis.visualFadeToken += 1
		local myToken = Vis.visualFadeToken

		if FromBox2D.frame.Visible then
			UIHelpers.tween(FromBox2D.frame, Tweens.QUART_FAST, { BackgroundTransparency = 1 }, "vis")
			UIHelpers.tween(FromBox2D.stroke, Tweens.QUART_FAST, { Transparency = 1 }, "vis")
		end
		if ToBox2D.frame.Visible then
			UIHelpers.tween(ToBox2D.frame, Tweens.QUART_FAST, { BackgroundTransparency = 1 }, "vis")
			UIHelpers.tween(ToBox2D.stroke, Tweens.QUART_FAST, { Transparency = 1 }, "vis")
		end
		if CustomArrowRoot.Visible then
			applyLayerTransparency(ArrowLayer, 1, false)
			applyLayerTransparency(HaloLayer, 1, false)
		end

		task.delay(0.15, function()
			if not Runtime.IsDestroyed and Vis.visualFadeToken == myToken then
				if not Vis.boxIndicatorActive then
					FromBox2D.frame.Visible = false
					ToBox2D.frame.Visible = false
				end
				if not Vis.customArrowActive then
					CustomArrowRoot.Visible = false
				end
			end
		end)

		if Vis.FromBox3D then
			Vis.FromBox3D.Adornee = nil
			Vis.FromBox3D.Visible = false
		end
		if Vis.ToBox3D then
			Vis.ToBox3D.Adornee = nil
			Vis.ToBox3D.Visible = false
		end
	end

	local function clearAllIndicators()
		-- Called every poll tick while waiting; skip all work when nothing is shown.
		if not (Vis.activeFromAlg or Vis.activeToAlg or Vis.nativeArrowActive or Vis.boxIndicatorActive
			or Vis.customArrowActive or FromBox2D.frame.Visible or ToBox2D.frame.Visible
			or CustomArrowRoot.Visible or (Vis.FromBox3D and Vis.FromBox3D.Visible)
			or (Vis.ToBox3D and Vis.ToBox3D.Visible)) then
			return
		end
		clearNativeArrow()
		clearCustomVisuals()
		Vis.activeFromAlg = nil
		Vis.activeToAlg = nil
		Vis.activeFromIdx = nil
		Vis.activeToIdx = nil
		Vis.renderedFromPos = nil
		Vis.renderedFromSize = nil
		Vis.renderedToPos = nil
		Vis.renderedToSize = nil
		Vis.renderedArrowStartPos = nil
		Vis.renderedArrowEndPos = nil
		Vis.renderedArrowFromAlg = nil
		Vis.renderedArrowToAlg = nil
		Vis.renderedArrowFlipped = nil
	end

	local function ensure3DBox(existing, name, thickness)
		if existing then
			return existing
		end
		local sb = Instance.new("SelectionBox")
		sb.Name = name
		sb.LineThickness = thickness
		sb.Parent = BoardOverlayGui
		return sb
	end

	local function applyBoxGradientVisual(boxData, c1, c2, op1, op2, maxOp, fillMult, instant)
		local isLoop = Config.boxGradient and Config.boxRotateGradient
		local angle = Config.boxRotateGradient and Vis.boxGradAngle or 35
		local relA1 = maxOp > 0.005 and math.clamp(1 - (op1 / maxOp), 0, 1) or 1
		local relA2 = maxOp > 0.005 and math.clamp(1 - (op2 / maxOp), 0, 1) or 1

		local colSeq = isLoop
			and ColorSequence.new({
				ColorSequenceKeypoint.new(0, c1),
				ColorSequenceKeypoint.new(0.5, c2),
				ColorSequenceKeypoint.new(1, c1),
			})
			or ColorSequence.new({
				ColorSequenceKeypoint.new(0, c1),
				ColorSequenceKeypoint.new(1, c2),
			})
		local alphaSeq = isLoop
			and NumberSequence.new({
				NumberSequenceKeypoint.new(0, relA1),
				NumberSequenceKeypoint.new(0.5, relA2),
				NumberSequenceKeypoint.new(1, relA1),
			})
			or NumberSequence.new({
				NumberSequenceKeypoint.new(0, relA1),
				NumberSequenceKeypoint.new(1, relA2),
			})

		boxData.frame.BackgroundColor3 = Color3.new(1, 1, 1)
		boxData.stroke.Color = Color3.new(1, 1, 1)
		boxData.fillGrad.Color = colSeq
		boxData.fillGrad.Transparency = alphaSeq
		boxData.fillGrad.Rotation = angle
		boxData.strokeGrad.Color = colSeq
		boxData.strokeGrad.Transparency = alphaSeq
		boxData.strokeGrad.Rotation = angle

		local strokeAlpha = 1 - maxOp
		local fillAlpha = 1 - (maxOp * fillMult)
		if instant then
			UIHelpers.cancelTween(boxData.frame, "vis")
			UIHelpers.cancelTween(boxData.stroke, "vis")
			boxData.frame.BackgroundTransparency = fillAlpha
			boxData.stroke.Transparency = strokeAlpha
		else
			UIHelpers.tween(boxData.frame, Tweens.QUART_FAST, { BackgroundTransparency = fillAlpha }, "vis")
			UIHelpers.tween(boxData.stroke, Tweens.QUART_FAST, { Transparency = strokeAlpha }, "vis")
		end
	end

	local function renderMoveIndicator(fromAlg, toAlg, fromIdx, toIdx, flipped, instant)
		if not Config.moveHelper or not fromAlg or not toAlg or not fromIdx or not toIdx then
			clearAllIndicators()
			return
		end

		Vis.activeFromAlg = fromAlg
		Vis.activeToAlg = toAlg
		Vis.activeFromIdx = fromIdx
		Vis.activeToIdx = toIdx
		Vis.activeBoardFlipped = flipped

		local arrowCol1 = getArrowColor()
		local arrowCol2 = Config.arrowGradient and getArrowEndColor() or arrowCol1
		local arrowA1   = math.clamp(Config.arrowTransparency, 0, 1)
		local arrowA2   = Config.arrowGradient and math.clamp(Config.arrowEndTransparency, 0, 1) or arrowA1
		local arrowOp1  = 1 - arrowA1
		local arrowOp2  = 1 - arrowA2

		local boxCol1   = getBoxColor()
		local boxCol2   = Config.boxGradient and getBoxEndColor() or boxCol1
		local boxOp1    = math.clamp(1 - Config.boxTransparency, 0, 1)
		local boxOp2    = Config.boxGradient and math.clamp(1 - Config.boxEndTransparency, 0, 1) or boxOp1
		local boxMaxOp  = math.max(boxOp1, boxOp2)
		local style     = Config.indicatorStyle

		local wantArrow = (style == "Arrow" or style == "Both")
		local wantBoxes = (style == "Boxes" or style == "Both")

		local fromPos, fromSize = getSquareScreenRect(fromAlg, flipped)
		local toPos, toSize = getSquareScreenRect(toAlg, flipped)
		local has2DRects = (fromPos ~= nil and fromSize ~= nil and toPos ~= nil and toSize ~= nil)
		if has2DRects then
			Vis.renderedFromPos, Vis.renderedFromSize = fromPos, fromSize
			Vis.renderedToPos, Vis.renderedToSize = toPos, toSize
		else
			Vis.renderedFromPos, Vis.renderedFromSize = nil, nil
			Vis.renderedToPos, Vis.renderedToSize = nil, nil
		end

		Vis.visualFadeToken += 1

		if wantArrow then
			if has2DRects then
				clearNativeArrow()
				Vis.customArrowActive = true
				updateSleekArrowGeometry(fromPos, fromSize, toPos, toSize, wantBoxes)

				local anyVisible = (arrowOp1 > 0.005 or arrowOp2 > 0.005)
				local haloA1 = 1 - (arrowOp1 * 0.65)
				local haloA2 = 1 - (arrowOp2 * 0.65)
				CustomArrowRoot.Visible = anyVisible
				applyArrowLayerStyle(ArrowLayer, arrowCol1, arrowCol2, arrowA1, arrowA2, instant)
				applyArrowLayerStyle(HaloLayer, Theme.AmoledBlack, Theme.AmoledBlack, haloA1, haloA2, instant)
			else
				Vis.customArrowActive = false
				CustomArrowRoot.Visible = false
				local nativeOk = false
				if App and App.board and typeof(App.board.setArrow) == "function" then
					pcall(function()
						App.board:setArrow("best", nil)
					end)
					if math.min(arrowA1, arrowA2) < 0.995 then
						nativeOk = pcall(function()
							App.board:setArrow("best", fromIdx, toIdx, arrowCol1, (arrowA1 + arrowA2) * 0.5)
						end)
					end
				end
				Vis.nativeArrowActive = nativeOk
			end
		else
			clearNativeArrow()
			Vis.customArrowActive = false
			CustomArrowRoot.Visible = false
		end

		if wantBoxes then
			local fromMult = Config.boxStyle == "Outline" and 0.04 or (Config.boxStyle == "Solid" and 0.40 or 0.20)
			local toMult   = Config.boxStyle == "Outline" and 0.09 or (Config.boxStyle == "Solid" and 0.58 or 0.34)

			if has2DRects then
				Vis.boxIndicatorActive = true
				applyRectToBox(FromBox2D, fromPos, fromSize)
				applyRectToBox(ToBox2D, toPos, toSize)

				FromBox2D.frame.Visible = (boxMaxOp > 0.005)
				applyBoxGradientVisual(FromBox2D, boxCol1, boxCol2, boxOp1, boxOp2, boxMaxOp, fromMult, instant)

				ToBox2D.frame.Visible = (boxMaxOp > 0.005)
				applyBoxGradientVisual(ToBox2D, boxCol1, boxCol2, boxOp1, boxOp2, boxMaxOp, toMult, instant)
			else
				local fObj = findSquareObject(fromAlg)
				local tObj = findSquareObject(toAlg)
				if fObj and tObj and fObj:IsA("BasePart") and tObj:IsA("BasePart") then
					Vis.boxIndicatorActive = true
					FromBox2D.frame.Visible = false
					ToBox2D.frame.Visible = false

					Vis.FromBox3D = ensure3DBox(Vis.FromBox3D, "FromSquare3D", 0.04)
					Vis.ToBox3D   = ensure3DBox(Vis.ToBox3D, "ToSquare3D", 0.06)

					local strokeAlpha = 1 - boxMaxOp
					Vis.FromBox3D.Adornee = fObj
					Vis.FromBox3D.Color3 = boxCol1
					Vis.FromBox3D.SurfaceColor3 = boxCol1
					Vis.FromBox3D.Transparency = strokeAlpha
					Vis.FromBox3D.SurfaceTransparency = 1 - (boxMaxOp * fromMult)
					Vis.FromBox3D.Visible = (boxMaxOp > 0.005)

					Vis.ToBox3D.Adornee = tObj
					Vis.ToBox3D.Color3 = boxCol2
					Vis.ToBox3D.SurfaceColor3 = boxCol2
					Vis.ToBox3D.Transparency = strokeAlpha
					Vis.ToBox3D.SurfaceTransparency = 1 - (boxMaxOp * toMult)
					Vis.ToBox3D.Visible = (boxMaxOp > 0.005)
				else
					Vis.boxIndicatorActive = false
					FromBox2D.frame.Visible = false
					ToBox2D.frame.Visible = false
				end
			end
		else
			Vis.boxIndicatorActive = false
			FromBox2D.frame.Visible = false
			ToBox2D.frame.Visible = false
			if Vis.FromBox3D then
				Vis.FromBox3D.Adornee = nil
				Vis.FromBox3D.Visible = false
			end
			if Vis.ToBox3D then
				Vis.ToBox3D.Adornee = nil
				Vis.ToBox3D.Visible = false
			end
		end
	end

	local function apply2DGeometryIfChanged(fromPos, fromSize, toPos, toSize)
		local sig = string.format(
			"%.0f,%.0f,%.0f,%.0f|%.0f,%.0f,%.0f,%.0f|%s|%s",
			fromPos.X, fromPos.Y, fromSize.X, fromSize.Y,
			toPos.X, toPos.Y, toSize.X, toSize.Y,
			tostring(Config.arrowWeight), tostring(Vis.boxIndicatorActive)
		)
		if sig == Vis.lastGeomSig then
			return
		end
		Vis.lastGeomSig = sig
		Vis.renderedFromPos, Vis.renderedFromSize = fromPos, fromSize
		Vis.renderedToPos, Vis.renderedToSize = toPos, toSize
		if Vis.boxIndicatorActive then
			applyRectToBox(FromBox2D, fromPos, fromSize)
			applyRectToBox(ToBox2D, toPos, toSize)
		end
		if Vis.customArrowActive then
			updateSleekArrowGeometry(fromPos, fromSize, toPos, toSize, Vis.boxIndicatorActive)
		end
	end

	-- Overlay follow loop. Gradient spin runs at ~30 Hz and board geometry is
	-- re-read at ~20 Hz instead of every frame, which keeps the game smooth.
	local gradAccum, geomAccum = 0, 0
	trackConnection(RunService.RenderStepped:Connect(function(dt)
		if Runtime.IsDestroyed or (not Vis.boxIndicatorActive and not Vis.customArrowActive) then
			return
		end
		if Vis.boxIndicatorActive and Config.boxRotateGradient and (FromBox2D.frame.Visible or ToBox2D.frame.Visible) then
			gradAccum += dt
			if gradAccum >= 1 / 30 then
				Vis.boxGradAngle = (Vis.boxGradAngle + math.min(gradAccum, 0.1) * 95) % 360
				gradAccum = 0
				FromBox2D.fillGrad.Rotation = Vis.boxGradAngle
				FromBox2D.strokeGrad.Rotation = Vis.boxGradAngle
				ToBox2D.fillGrad.Rotation = Vis.boxGradAngle
				ToBox2D.strokeGrad.Rotation = Vis.boxGradAngle
			end
		end
		if not Vis.activeFromAlg or not Vis.activeToAlg then
			return
		end
		geomAccum += dt
		if geomAccum < 0.05 then
			return
		end
		geomAccum = 0
		local fromPos, fromSize = getSquareScreenRect(Vis.activeFromAlg, Vis.activeBoardFlipped)
		local toPos, toSize = getSquareScreenRect(Vis.activeToAlg, Vis.activeBoardFlipped)
		if fromPos and fromSize and toPos and toSize then
			apply2DGeometryIfChanged(fromPos, fromSize, toPos, toSize)
		end
	end))

	local Worker = {
		lastSessionRef = nil,
		lastSolvedPosKey = nil,
		cachedSolution = nil,
		solutionCache = {},
		solutionCacheCount = 0,
		activeThinkTicket = 0,
		engineBusy = false,
		thinkStartedAt = 0,
		pendingPosKey = nil,
		pendingChangedAt = 0,
		failedKeyRetries = {},
	}

	local AutoMoveState = {
		generation = 0,
		pendingPosKey = nil,
		observedPosKey = nil,
		lastAttemptedBoardKey = nil,
		executing = false,
		turnStartedAt = nil,
		touchSeq = 9000,
	}
	local invalidateAutoMove

	local function formatMoveDisplay(sol)
		if sol.gameOver then
			return "GAME OVER"
		end
		local base = sol.fromAlg:upper() .. " → " .. sol.toAlg:upper()
		if sol.promo then
			return base .. " (=" .. sol.promo:upper() .. ")"
		end
		return base
	end

	local function applyCurrentSolutionVisuals(instant)
		if not Config.moveHelper or (Worker.cachedSolution and Worker.cachedSolution.gameOver) then
			clearAllIndicators()
			return
		end
		if Worker.cachedSolution then
			Vis.lastGeomSig = ""
			renderMoveIndicator(
				Worker.cachedSolution.fromAlg,
				Worker.cachedSolution.toAlg,
				Worker.cachedSolution.fromIdx,
				Worker.cachedSolution.toIdx,
				Vis.activeBoardFlipped,
				instant
			)
		end
	end

	Runtime.onSettingsVisualChanged = function(instant)
		Vis.lastGeomSig = ""
		applyCurrentSolutionVisuals(instant)
	end

	Runtime.onEngineRatingChanged = function()
		if invalidateAutoMove then invalidateAutoMove() end
		Worker.activeThinkTicket += 1
		Worker.engineBusy = false
		Worker.lastSolvedPosKey = nil
		Worker.cachedSolution = nil
		Worker.pendingPosKey = nil
		table.clear(Worker.failedKeyRetries)
	end

	Runtime.onEngineConfigChanged = function()
		if invalidateAutoMove then invalidateAutoMove() end
		Worker.activeThinkTicket += 1
		Worker.engineBusy = false
		Worker.lastSolvedPosKey = nil
		Worker.cachedSolution = nil
		Worker.pendingPosKey = nil
		table.clear(Worker.failedKeyRetries)
		clearAllIndicators()
	end

	Runtime.onMoveHelperToggled = function(enabled)
		if not enabled then
			clearAllIndicators()
		else
			applyCurrentSolutionVisuals()
		end
	end

	local function resetBoardLookupCaches()
		table.clear(Vis.squareLookupCache)
		table.clear(Worker.failedKeyRetries)
		Vis.cachedBoardContainer = nil
		Vis.cachedGridBoard = nil
		Vis.cachedGridSize = nil
		Vis.cachedGridRotation = nil
		Vis.cachedGridMatrix = nil
		Vis.cachedGuiInset = nil
		Vis.lastFlipCheckAt = 0
		Vis.lastGeomSig = ""
		Vis.renderedFromPos = nil
		Vis.renderedFromSize = nil
		Vis.renderedToPos = nil
		Vis.renderedToSize = nil
	end

	Runtime.cleanupVisuals = function()
		if invalidateAutoMove then invalidateAutoMove() end
		Worker.activeThinkTicket += 1
		Worker.engineBusy = false
		Worker.pendingPosKey = nil
		clearAllIndicators()
		resetBoardLookupCaches()
		table.clear(Worker.solutionCache)
	end

	local function copyUcisSafe(ucis)
		if typeof(ucis) ~= "table" then
			return {}
		end
		if typeof(table.clone) == "function" then
			return table.clone(ucis)
		end
		local out = {}
		for i = 1, #ucis do
			out[i] = ucis[i]
		end
		return out
	end

	local function buildPositionKey(session)
		local ucis = session.ucis
		local count = typeof(ucis) == "table" and #ucis or 0
		local lastUci = (count > 0 and tostring(ucis[count])) or "-"
		local prevUci = (count > 1 and tostring(ucis[count - 1])) or "-"
		local startFen = tostring(session.startFen or "")
		local sf = sfSettings()
		local engineKey = (Config.engineMode == "Stockfish")
			and string.format("SF:%d:%d", sf.depth, sf.movetime)
			or ("VX:" .. tostring(Config.botRating))
		return tostring(session) .. "|" .. startFen .. "|" .. tostring(count) .. "|" .. prevUci .. "|" .. lastUci .. "|" .. engineKey
	end

	local function extractMoveString(result)
		if typeof(result) == "string" then
			return result
		elseif typeof(result) == "table" then
			if typeof(result.uci) == "string" then
				return result.uci
			elseif typeof(result.move) == "string" then
				return result.move
			elseif typeof(result.from) == "string" and typeof(result.to) == "string" then
				return result.from .. result.to .. (typeof(result.promotion) == "string" and result.promotion or "")
			end
		end
		return nil
	end

	local function requestMove(snap, myTicket, onDone)
		task.spawn(function()
			local function isTicketActive()
				return not Runtime.IsDestroyed and myTicket == Worker.activeThinkTicket
			end
			if snap.engineMode == "Stockfish" then
				local fen, fenOk, fenErr = buildFenFromSession(snap.startFen, snap.ucis)
				if not fenOk then
					onDone(nil, "BAD_FEN", fenErr or "Invalid position FEN", true)
					return
				end
				local sfRes = analyzeWithStockfish(fen, snap.stockfishDepth, snap.stockfishMovetime, isTicketActive)
				if sfRes.cancelled or not isTicketActive() then
					return
				end
				if not sfRes.ok then
					onDone(nil, sfRes.errCode, sfRes.errMsg, sfRes.noRetry == true)
					return
				end
				if sfRes.gameOver then
					onDone({
						gameOver = true,
						engine = sfRes.engine or "Stockfish",
						evaluation = sfRes.evaluation,
					}, nil, nil, false)
					return
				end
				if not moveStartsFromSideToMove(fen, sfRes.bestmove) then
					onDone(nil, "BAD_MOVE", "Server move does not fit the position", false)
					return
				end
				local sol = mapUciToInstruction(sfRes.bestmove, sfRes)
				if not sol then
					onDone(nil, "MAP_ERR", "Invalid bestmove coordinates", false)
					return
				end
				onDone(sol, nil, nil, false)
			else
				local ratingToUse = snap.botRating
				local okThink, rawMove = pcall(function()
					return VortexBot.think(snap.startFen, snap.ucis, { rating = ratingToUse }, {})
				end)
				if not isTicketActive() then
					return
				end
				local bestMove = okThink and extractMoveString(rawMove) or nil
				local sol = mapUciToInstruction(bestMove, { engine = "vortex" })
				if not sol then
					onDone(nil, "VORTEX_ERR", "Vortex failed to find a move", false)
					return
				end
				onDone(sol, nil, nil, false)
			end
		end)
	end

	local function isActiveMatchSession(session)
		if typeof(session) ~= "table" then
			return false
		end
		if session.over then
			return false
		end
		if typeof(session.isMyTurn) ~= "function" then
			return false
		end
		local k = session.kind
		return (k == "online" or k == "ranked" or k == "casual" or k == "friend" or k == "custom")
	end

	local function buildAutoBoardPositionKey(session)
		local ucis = session and session.ucis
		local count = (typeof(ucis) == "table") and #ucis or 0
		local lastUci = (count > 0 and tostring(ucis[count])) or "-"
		local prevUci = (count > 1 and tostring(ucis[count - 1])) or "-"
		return tostring(session) .. "|" .. tostring(session and session.startFen or "")
			.. "|" .. tostring(count) .. "|" .. prevUci .. "|" .. lastUci
	end

	invalidateAutoMove = function()
		AutoMoveState.generation += 1
		AutoMoveState.pendingPosKey = nil
	end

	Runtime.invalidateAutoMove = invalidateAutoMove
	Runtime.onAutoMoveToggled = function(enabled)
		if not enabled then
			invalidateAutoMove()
		end
	end

	local function getGuiInsetNow()
		local ok, inset = pcall(function()
			return GuiService:GetGuiInset()
		end)
		if ok and typeof(inset) == "Vector2" then
			return inset
		end
		return Vector2.new(0, 0)
	end

	-- Center of a GuiObject in "input space" (the space InputObject.Position and
	-- PlayerGui:GetGuiObjectsAtPosition use). The click that is really sent is
	-- derived from this by ClickCal.toSend using values measured on this device.
	local function guiObjectInputTarget(obj)
		local inset = getGuiInsetNow()
		local raw = obj.AbsolutePosition + obj.AbsoluteSize * 0.5
		local ownerGui = obj:FindFirstAncestorWhichIsA("ScreenGui")
		local ignoresInset = false
		if ownerGui then
			ignoresInset = ownerGui.IgnoreGuiInset
			local okInsets, screenInsets = pcall(function()
				return ownerGui.ScreenInsets
			end)
			if okInsets and screenInsets == Enum.ScreenInsets.None then
				ignoresInset = true
			end
		end
		-- A GUI that ignores the top-bar inset reports full-screen coordinates;
		-- input space is measured below the top bar, so shift it back.
		local candidates = ignoresInset and { raw - inset, raw } or { raw, raw - inset }

		local playerGui = LocalPlayer and LocalPlayer:FindFirstChildOfClass("PlayerGui")
		if playerGui then
			for _, cand in ipairs(candidates) do
				local okHit, hits = pcall(function()
					return playerGui:GetGuiObjectsAtPosition(cand.X, cand.Y)
				end)
				if okHit and typeof(hits) == "table" then
					for _, h in ipairs(hits) do
						if h == obj or h:IsDescendantOf(obj) then
							return Vector2.new(math.round(cand.X), math.round(cand.Y))
						end
					end
				end
			end
		end
		return Vector2.new(math.round(candidates[1].X), math.round(candidates[1].Y))
	end

	-- Returns the target in input space. Second return value true = 3D point
	-- already in full-screen space.
	local function resolveAutoMoveClickPoint(which, alg, flipped)
		local inset = getGuiInsetNow()

		-- 2D boards: aim at the center of the game's own board square.
		local tile = alg and findSquareObject(alg) or nil
		if typeof(tile) == "Instance" and tile:IsA("GuiObject")
			and tile.AbsoluteSize.X > 2 and tile.AbsoluteSize.Y > 2 then
			return guiObjectInputTarget(tile)
		end

		-- No square object found: use the rectangle the overlay itself is drawn
		-- from (full-screen space) and convert it to input space.
		if alg then
			local sqPos, sqSize = getSquareScreenRect(alg, flipped)
			if sqPos and sqSize and sqSize.X > 2 and sqSize.Y > 2 then
				local center = sqPos + sqSize * 0.5 + getOverlayOrigin() - inset
				return Vector2.new(math.round(center.X), math.round(center.Y))
			end
		end

		-- 3D board: project the square's center (full-screen coordinates).
		local squareObject = alg and findSquareObject(alg) or nil
		local camera = workspace.CurrentCamera
		if squareObject and squareObject:IsA("BasePart") and camera then
			local centerWorld = squareObject.Position + squareObject.CFrame.UpVector * (squareObject.Size.Y * 0.5)
			local projected, onScreen = camera:WorldToViewportPoint(centerWorld)
			if onScreen and projected.Z > 0 then
				return Vector2.new(math.round(projected.X), math.round(projected.Y)), true
			end
		end
		return nil
	end

	-- Roblox's own input injector. Takes full-screen coordinates.
	local function getVIM()
		if AutoMoveState.vim == nil then
			local ok, vim = pcall(function()
				return game:GetService("VirtualInputManager")
			end)
			AutoMoveState.vim = (ok and vim) or false
		end
		return AutoMoveState.vim or nil
	end

	-- Touch-only tap through Roblox's VirtualInputManager. No mouse movement or
	-- mouse clicks are ever sent.
	local function sendAutoMoveClick(point)
		if typeof(point) ~= "Vector2" then
			return false, "Invalid square click position"
		end
		local vim = getVIM()
		if not vim then
			return false, "VirtualInputManager is unavailable; cannot send a touch"
		end
		AutoMoveState.touchSeq = (AutoMoveState.touchSeq or 9000) + 1
		local touchId = AutoMoveState.touchSeq
		local x, y = point.X, point.Y
		local ok, err = pcall(function()
			vim:SendTouchEvent(touchId, 0, x, y)
			task.wait(0.03)
			vim:SendTouchEvent(touchId, 1, x, y)
			task.wait(0.03)
			vim:SendTouchEvent(touchId, 2, x, y)
		end)
		if not ok then
			pcall(function()
				vim:SendTouchEvent(touchId, 2, x, y)
			end)
			return false, "Touch event failed: " .. tostring(err)
		end
		return true, nil
	end

	-- Click calibration -------------------------------------------------------
	-- The point we hand to the click system lands somewhere slightly different
	-- (top bar / safe area / scaling depending on device and orientation). Rather
	-- than guess, send two harmless test clicks onto an invisible shield, read
	-- where Roblox says they landed (InputObject.Position), and fit
	--     landed = scale * sent + shift
	-- per axis. Real taps then use sent = (target - shift) / scale.
	local ClickCal = {}

	function ClickCal.measureLanding(point)
		local sink = Instance.new("ScreenGui")
		sink.Name = "ClickCalibrationSink"
		sink.ResetOnSpawn = false
		sink.IgnoreGuiInset = true
		sink.DisplayOrder = 1000000
		pcall(function()
			sink.ScreenInsets = Enum.ScreenInsets.None
		end)
		local blocker = Instance.new("TextButton")
		blocker.Text = ""
		blocker.AutoButtonColor = false
		blocker.BackgroundTransparency = 1
		blocker.BorderSizePixel = 0
		blocker.Size = UDim2.fromScale(1, 1)
		blocker.Active = true
		blocker.ZIndex = 100
		blocker.Parent = sink
		local parent = BoardOverlayGui.Parent
		if not parent and LocalPlayer then
			parent = LocalPlayer:FindFirstChildOfClass("PlayerGui")
		end
		sink.Parent = parent

		local landed = nil
		local conn = UserInputService.InputBegan:Connect(function(input)
			if landed == nil and (input.UserInputType == Enum.UserInputType.MouseButton1
				or input.UserInputType == Enum.UserInputType.Touch) then
				landed = Vector2.new(input.Position.X, input.Position.Y)
			end
		end)

		RunService.RenderStepped:Wait()
		sendAutoMoveClick(point)
		local untilAt = os.clock() + 0.5
		while landed == nil and os.clock() < untilAt do
			task.wait(0.03)
		end
		conn:Disconnect()
		sink:Destroy()
		return landed
	end

	function ClickCal.getKey()
		local vp = UIHelpers.getViewportSize()
		local gs = BoardOverlayGui.AbsoluteSize
		return string.format("%d:%d:%d:%d", math.round(vp.X), math.round(vp.Y), math.round(gs.X), math.round(gs.Y))
	end

	local function fitAxis(pa, pb, la, lb)
		local scale = 1
		if math.abs(pb - pa) > 20 then
			local s2 = (lb - la) / (pb - pa)
			if s2 > 0.5 and s2 < 2 then
				scale = s2
			end
		end
		return scale, la - scale * pa
	end

	function ClickCal.ensureMap()
		local key = ClickCal.getKey()
		if AutoMoveState.clickMapKey == key and AutoMoveState.clickMap then
			return AutoMoveState.clickMap
		end
		local tries = AutoMoveState.clickMapTries or {}
		AutoMoveState.clickMapTries = tries
		if (tries[key] or 0) >= 3 then
			return nil
		end
		tries[key] = (tries[key] or 0) + 1

		local vp = UIHelpers.getViewportSize()
		local p0 = Vector2.new(math.round(vp.X * 0.38), math.round(vp.Y * 0.30))
		local p1 = Vector2.new(math.round(vp.X * 0.62), math.round(vp.Y * 0.50))
		local ok, l0, l1 = pcall(function()
			local a1 = ClickCal.measureLanding(p0)
			local b1 = a1 and ClickCal.measureLanding(p1)
			return a1, b1
		end)
		if not ok or not l0 or not l1 then
			return nil
		end
		local ax, bx = fitAxis(p0.X, p1.X, l0.X, l1.X)
		local ay, by = fitAxis(p0.Y, p1.Y, l0.Y, l1.Y)
		local map = { ax = ax, bx = bx, ay = ay, by = by }
		AutoMoveState.clickMap = map
		AutoMoveState.clickMapKey = key
		return map
	end

	-- Convert a target in input space into the point to hand to the click system.
	function ClickCal.toSend(target, map)
		if typeof(target) ~= "Vector2" then
			return target
		end
		if map then
			return Vector2.new(
				math.round((target.X - map.bx) / map.ax),
				math.round((target.Y - map.by) / map.ay)
			)
		end
		-- Calibration unavailable: standard behavior is that a click sent at P
		-- lands at P - topBarInset in input space.
		local inset = getGuiInsetNow()
		return Vector2.new(math.round(target.X + inset.X), math.round(target.Y + inset.Y))
	end

	-- Coordinate-free activation ----------------------------------------------
	-- Triggers the board square's own click handlers directly (same handlers a
	-- real click would run), so no screen coordinates are involved at all.
	local function liveConnections(signal)
		if typeof(getconnections) ~= "function" then
			return nil
		end
		local ok, conns = pcall(getconnections, signal)
		if not ok or typeof(conns) ~= "table" then
			return nil
		end
		local live = {}
		for _, c in ipairs(conns) do
			local enabled = true
			pcall(function()
				if c.Enabled == false then
					enabled = false
				end
			end)
			if enabled then
				table.insert(live, c)
			end
		end
		return live
	end

	local function fireConn(conn, ...)
		local args = table.pack(...)
		local ok = pcall(function()
			conn:Fire(table.unpack(args, 1, args.n))
		end)
		if ok then
			return true
		end
		return pcall(function()
			local f = conn.Function
			if typeof(f) ~= "function" then
				error("no function")
			end
			f(table.unpack(args, 1, args.n))
		end)
	end

	local function makeFakeInput(state, pos)
		return {
			UserInputType = Enum.UserInputType.MouseButton1,
			UserInputState = state,
			Position = Vector3.new(pos.X, pos.Y, 0),
			Delta = Vector3.new(0, 0, 0),
			KeyCode = Enum.KeyCode.Unknown,
		}
	end

	-- Fires every live connection of a signal; returns how many ran.
	local function fireSignalOnce(signal, ...)
		local live = liveConnections(signal)
		if live ~= nil then
			local fired = 0
			for _, c in ipairs(live) do
				if fireConn(c, ...) then
					fired += 1
				end
			end
			return fired
		end
		if typeof(firesignal) == "function" then
			local ok = pcall(firesignal, signal, ...)
			return ok and 1 or 0
		end
		return 0
	end

	local function getSignal(inst, name)
		local ok, sig = pcall(function()
			return inst[name]
		end)
		if ok and typeof(sig) == "RBXScriptSignal" then
			return sig
		end
		return nil
	end

	-- The GUI objects a real click at `pos` would reach, topmost first, limited
	-- to the square itself, its children and its ancestors.
	local function objectsAtTarget(obj, pos)
		local stack = {}
		local playerGui = LocalPlayer and LocalPlayer:FindFirstChildOfClass("PlayerGui")
		if playerGui then
			local ok, hits = pcall(function()
				return playerGui:GetGuiObjectsAtPosition(pos.X, pos.Y)
			end)
			if ok and typeof(hits) == "table" then
				local ownerGui = obj:FindFirstAncestorWhichIsA("ScreenGui")
				for _, h in ipairs(hits) do
					-- Anything of the game's own UI at that spot (including a transparent
					-- hit-area button laid over the board), not only the square itself.
					if h == obj or h:IsDescendantOf(obj) or obj:IsDescendantOf(h)
						or (ownerGui and h:IsDescendantOf(ownerGui)) then
						table.insert(stack, h)
					end
				end
			end
		end
		if #stack == 0 then
			local node = obj
			for _ = 1, 6 do
				if not node or not node:IsA("GuiObject") then
					break
				end
				table.insert(stack, node)
				node = node.Parent
			end
		end
		return stack
	end

	local function activateBySignal(obj, pos)
		local hasGC = typeof(getconnections) == "function"
		local hasFS = typeof(firesignal) == "function"
		if not hasGC and not hasFS then
			return false, "no signal API"
		end
		local stack = objectsAtTarget(obj, pos)

		-- 1) button events
		for _, h in ipairs(stack) do
			if h:IsA("GuiButton") then
				if hasGC then
					for _, name in ipairs({ "Activated", "MouseButton1Click", "MouseButton1Down" }) do
						local sig = getSignal(h, name)
						local live = sig and liveConnections(sig)
						if live and #live > 0 then
							local n = 0
							if name == "Activated" then
								n = fireSignalOnce(sig, makeFakeInput(Enum.UserInputState.End, pos), 1)
							elseif name == "MouseButton1Click" then
								n = fireSignalOnce(sig)
							else
								n = fireSignalOnce(sig, pos.X, pos.Y)
								local up = getSignal(h, "MouseButton1Up")
								if up then
									fireSignalOnce(up, pos.X, pos.Y)
								end
							end
							if n > 0 then
								return true, name
							end
						end
					end
				elseif hasFS then
					local sig = getSignal(h, "Activated")
					if sig and pcall(firesignal, sig, makeFakeInput(Enum.UserInputState.End, pos), 1) then
						return true, "Activated"
					end
				end
			end
		end

		-- 2) raw input events
		if hasGC then
			local firedAny = false
			for _, h in ipairs(stack) do
				local sig = getSignal(h, "InputBegan")
				if sig and fireSignalOnce(sig, makeFakeInput(Enum.UserInputState.Begin, pos), false) > 0 then
					firedAny = true
				end
			end
			if firedAny then
				task.wait(0.03)
				for _, h in ipairs(stack) do
					local sig = getSignal(h, "InputEnded")
					if sig then
						fireSignalOnce(sig, makeFakeInput(Enum.UserInputState.End, pos), false)
					end
				end
				return true, "InputBegan"
			end
		end
		return false, "no live handler"
	end

	-- Touch through the game's own input listeners ------------------------------
	-- Fires the game's UserInputService listeners with a synthetic touch at the
	-- square's position. No cursor, no real input event, no coordinates sent to
	-- the engine. Only listeners belonging to the game are fired.
	local NON_GAME_SCRIPT_HINTS = {
		"playermodule", "controlmodule", "cameramodule", "basecamera", "vehiclecamera",
		"touchthumbstick", "touchjump", "chat", "corescript", "robloxgui", "corepackages",
	}

	local function connectionOwnerName(conn)
		local fn = nil
		pcall(function()
			fn = conn.Function
		end)
		if typeof(fn) ~= "function" then
			return "?"
		end
		if typeof(isexecutorclosure) == "function" then
			local okx, isExec = pcall(isexecutorclosure, fn)
			if okx and isExec then
				return "<executor>"
			end
		end
		local name = nil
		pcall(function()
			local env = getfenv(fn)
			local scr = env and env.script
			if typeof(scr) == "Instance" then
				name = scr:GetFullName()
			end
		end)
		if not name and typeof(debug) == "table" and typeof(debug.info) == "function" then
			pcall(function()
				local src = debug.info(fn, "s")
				if typeof(src) == "string" then
					name = src
				end
			end)
		end
		return name or "?"
	end

	local function gameConnections(signal)
		local live = liveConnections(signal)
		if not live then
			return {}, {}
		end
		local named, others = {}, {}
		for _, c in ipairs(live) do
			local owner = connectionOwnerName(c)
			local lowered = owner:lower()
			if owner ~= "<executor>" then
				if lowered:find("chess", 1, true) then
					table.insert(named, c)
				else
					local excluded = false
					for _, hint in ipairs(NON_GAME_SCRIPT_HINTS) do
						if lowered:find(hint, 1, true) then
							excluded = true
							break
						end
					end
					if not excluded then
						table.insert(others, c)
					end
				end
			end
		end
		return named, others
	end

	local function pickGameConnections(signal)
		local named, others = gameConnections(signal)
		if #named > 0 then
			return named
		end
		return others
	end

	local function fireConnList(list, ...)
		local fired = 0
		for _, c in ipairs(list) do
			if fireConn(c, ...) then
				fired += 1
			end
		end
		return fired
	end

	-- One synthetic touch tap at `pos` (input space). Returns true if at least one
	-- game listener ran.
	local function fireGameTap(pos)
		if typeof(getconnections) ~= "function" then
			return false, "getconnections unavailable"
		end
		local began = pickGameConnections(UserInputService.InputBegan)
		local ended = pickGameConnections(UserInputService.InputEnded)
		local changed = pickGameConnections(UserInputService.InputChanged)
		local function touchInput(state)
			local obj = makeFakeInput(state, pos)
			obj.UserInputType = Enum.UserInputType.Touch
			return obj
		end
		if #began > 0 then
			local n = fireConnList(began, touchInput(Enum.UserInputState.Begin), false)
			task.wait(0.03)
			if #changed > 0 then
				fireConnList(changed, touchInput(Enum.UserInputState.Change), false)
				task.wait(0.02)
			end
			fireConnList(ended, touchInput(Enum.UserInputState.End), false)
			return n > 0, "InputBegan"
		end
		-- Touch-specific listeners
		local started = pickGameConnections(UserInputService.TouchStarted)
		if #started > 0 then
			local n = fireConnList(started, touchInput(Enum.UserInputState.Begin), false)
			task.wait(0.03)
			fireConnList(pickGameConnections(UserInputService.TouchEnded), touchInput(Enum.UserInputState.End), false)
			return n > 0, "TouchStarted"
		end
		local tap = pickGameConnections(UserInputService.TouchTap)
		if #tap > 0 then
			local n = fireConnList(tap, { Vector2.new(pos.X, pos.Y) }, false)
			return n > 0, "TouchTap"
		end
		return false, "no game input listener"
	end

	-- Click a GUI object: its own handlers first, real clicks as the fallback.
	local function activateGuiObject(obj)
		local pos = guiObjectInputTarget(obj)
		if not AutoMoveState.signalFailed then
			local ok = activateBySignal(obj, pos)
			if ok then
				return true, nil
			end
		end
		if not AutoMoveState.inputSignalFailed then
			local okTap = fireGameTap(pos)
			if okTap then
				return true, nil
			end
		end
		local map = ClickCal.ensureMap()
		return sendAutoMoveClick(ClickCal.toSend(pos, map))
	end

	local function isAutoMoveTicketValid(session, posKey, solution, ticket)
		if Runtime.IsDestroyed or not Config.autoMove or ticket ~= AutoMoveState.generation then
			return false
		end
		if App == nil or App.session ~= session or not isActiveMatchSession(session) then
			return false
		end
		local okTurn, myTurn = pcall(function()
			return session:isMyTurn()
		end)
		if not okTurn or not myTurn then
			return false
		end
		if buildPositionKey(session) ~= posKey then
			return false
		end
		return Worker.lastSolvedPosKey == posKey and Worker.cachedSolution == solution
			and solution ~= nil and not solution.gameOver
	end

	local function promotionButtonMatches(button, promoLetter)
		if not button or not button:IsA("GuiButton") or not isGuiRenderable(button)
			or button.AbsoluteSize.X < 10 or button.AbsoluteSize.Y < 10 then
			return false, false
		end
		local promoNames = { q = "queen", r = "rook", b = "bishop", n = "knight" }
		local wantedName = promoNames[promoLetter]
		if not wantedName then
			return false, false
		end
		local labels = { button.Name:lower() }
		if button:IsA("TextButton") then
			table.insert(labels, button.Text:lower())
		end
		for _, desc in ipairs(button:GetDescendants()) do
			if desc:IsA("TextLabel") or desc:IsA("TextButton") then
				table.insert(labels, desc.Text:lower())
			end
		end
		local match = false
		for _, label in ipairs(labels) do
			local compact = label:gsub("[^%w]", "")
			if label:find(wantedName, 1, true) or compact == promoLetter then
				match = true
				break
			end
		end
		if not match then
			return false, false
		end

		local hasPromotionContext = false
		local ancestor = button
		for _ = 1, 5 do
			if not ancestor or not ancestor.Parent then break end
			local ancestorName = tostring(ancestor.Name):lower()
			if ancestorName:find("promot", 1, true) then
				hasPromotionContext = true
				break
			end
			ancestor = ancestor.Parent
		end
		if not hasPromotionContext and button.Parent then
			local foundOptions = 0
			for _, sibling in ipairs(button.Parent:GetDescendants()) do
				if sibling:IsA("GuiButton") and sibling.Visible then
					local siblingText = tostring(sibling.Name):lower()
					if sibling:IsA("TextButton") then siblingText ..= " " .. sibling.Text:lower() end
					for _, d in ipairs(sibling:GetDescendants()) do
						if d:IsA("TextLabel") then siblingText ..= " " .. d.Text:lower() end
					end
					if siblingText:find("queen", 1, true) or siblingText:find("rook", 1, true)
						or siblingText:find("bishop", 1, true) or siblingText:find("knight", 1, true) then
						foundOptions += 1
					end
				end
			end
			hasPromotionContext = foundOptions >= 3
		end
		return hasPromotionContext, match
	end

	local function selectPromotionPiece(promoLetter, session, posKey, solution, ticket)
		local roots = {}
		local playerGui = LocalPlayer and LocalPlayer:FindFirstChildOfClass("PlayerGui")
		if playerGui then table.insert(roots, playerGui) end
		if CoreGui then table.insert(roots, CoreGui) end
		if typeof(gethui) == "function" then
			local okHui, hui = pcall(gethui)
			if okHui and typeof(hui) == "Instance" then table.insert(roots, hui) end
		end

		local untilAt = os.clock() + 1.0
		while os.clock() < untilAt do
			if not isAutoMoveTicketValid(session, posKey, solution, ticket) then
				return false, "Move became stale during promotion"
			end
			for _, root in ipairs(roots) do
				for _, desc in ipairs(root:GetDescendants()) do
					if desc:IsA("GuiButton") and not desc:IsDescendantOf(BoardOverlayGui) and not desc:IsDescendantOf(ScreenGui) then
						local inBoard = false
						local boardContainer = findBoardContainer()
						if boardContainer and desc:IsDescendantOf(boardContainer) then inBoard = true end
						if not inBoard then
							local context, matches = promotionButtonMatches(desc, promoLetter)
							if context and matches then
								local okClick, clickErr = activateGuiObject(desc)
								return okClick, clickErr
							end
						end
					end
				end
			end
			task.wait(0.05)
		end
		-- Many Rochess boards auto-queen when no chooser is presented. Leave that
		-- native default intact; never guess a screen coordinate for a promotion UI.
		if promoLetter == "q" then
			return true, nil
		end
		return false, "Promotion chooser was not found for " .. tostring(promoLetter)
	end

	local function waitForMoveApplied(session, timeout)
		local untilAt = os.clock() + timeout
		while os.clock() < untilAt do
			if Runtime.IsDestroyed then
				return false
			end
			if buildAutoBoardPositionKey(session) ~= AutoMoveState.lastAttemptedBoardKey then
				return true
			end
			-- Turn handed to the opponent also means the move was accepted.
			local okTurn, myTurn = pcall(function()
				return session:isMyTurn()
			end)
			if okTurn and myTurn == false then
				return true
			end
			task.wait(0.05)
		end
		return false
	end

	local function finishPromotion(session, posKey, solution, ticket)
		task.wait(0.10)
		if not isAutoMoveTicketValid(session, posKey, solution, ticket) then
			-- Some boards auto-promote immediately (usually to a queen) and
			-- update the UCI position before showing any chooser. A changed
			-- board key means the destination click was accepted, not stale.
			if buildAutoBoardPositionKey(session) ~= AutoMoveState.lastAttemptedBoardKey then
				return true, nil
			end
			return false, "Move became stale before promotion selection"
		end
		local promoOk, promoErr = selectPromotionPiece(solution.promo:lower(), session, posKey, solution, ticket)
		if not promoOk then
			return false, promoErr
		end
		return true, nil
	end

	local function executeAutoMove(session, posKey, solution, ticket)
		if not isAutoMoveTicketValid(session, posKey, solution, ticket) then
			return false, "Move is no longer current"
		end
		-- Refresh the same orientation detector used by the indicator renderer
		-- immediately before resolving coordinates, so a fast board flip cannot
		-- leave a queued move targeting the previous orientation.
		local freshFlipped = detectBoardFlipped(session, true)
		if freshFlipped ~= Vis.activeBoardFlipped then
			Vis.cachedBoardFlipped = freshFlipped
			Vis.activeBoardFlipped = freshFlipped
			Vis.lastFlipCheckAt = os.clock()
			Vis.lastGeomSig = ""
			applyCurrentSolutionVisuals(true)
		end
		if Config.moveHelper then
			applyCurrentSolutionVisuals(true)
		end
		RunService.RenderStepped:Wait()
		if not isAutoMoveTicketValid(session, posKey, solution, ticket) then
			return false, "Move became stale before source click"
		end

		-- Mark the board position as attempted immediately before the first
		-- action so an interrupted two-step sequence can never be replayed blindly.
		AutoMoveState.lastAttemptedBoardKey = buildAutoBoardPositionKey(session)

		-- Method 1: trigger the squares' own click handlers (no coordinates).
		if not AutoMoveState.signalFailed then
			local fromObj = findSquareObject(solution.fromAlg)
			local toObj = findSquareObject(solution.toAlg)
			if typeof(fromObj) == "Instance" and fromObj:IsA("GuiObject")
				and typeof(toObj) == "Instance" and toObj:IsA("GuiObject") then
				local okFrom = activateBySignal(fromObj, guiObjectInputTarget(fromObj))
				if okFrom then
					task.wait(0.12)
					if not isAutoMoveTicketValid(session, posKey, solution, ticket) then
						return false, "Move became stale after source activation"
					end
					local okTo = activateBySignal(toObj, guiObjectInputTarget(toObj))
					if okTo then
						if solution.promo then
							return finishPromotion(session, posKey, solution, ticket)
						end
						if waitForMoveApplied(session, 1.5) then
							return true, nil
						end
					end
				end
				-- Handlers were missing or the move was not accepted: use real
				-- clicks from now on.
				AutoMoveState.signalFailed = true
				if not isAutoMoveTicketValid(session, posKey, solution, ticket) then
					return false, "Move became stale after signal attempt"
				end
			end
		end

		-- Method 2: synthetic touch through the game's own input listeners.
		if not AutoMoveState.inputSignalFailed and typeof(getconnections) == "function" then
			local fromObj = findSquareObject(solution.fromAlg)
			local toObj = findSquareObject(solution.toAlg)
			if typeof(fromObj) == "Instance" and fromObj:IsA("GuiObject")
				and typeof(toObj) == "Instance" and toObj:IsA("GuiObject") then
				local okFrom = fireGameTap(guiObjectInputTarget(fromObj))
				if okFrom then
					task.wait(0.12)
					if not isAutoMoveTicketValid(session, posKey, solution, ticket) then
						return false, "Move became stale after source touch"
					end
					local okTo = fireGameTap(guiObjectInputTarget(toObj))
					if okTo then
						if solution.promo then
							return finishPromotion(session, posKey, solution, ticket)
						end
						if waitForMoveApplied(session, 1.5) then
							return true, nil
						end
					end
				end
				AutoMoveState.inputSignalFailed = true
				if not isAutoMoveTicketValid(session, posKey, solution, ticket) then
					return false, "Move became stale after input attempt"
				end
			end
		end

		-- Method 3: real touch taps. Where a click really lands is measured on this
		-- device first (cached per screen size) and each tap is corrected by it.
		local clickMap = ClickCal.ensureMap()
		if not isAutoMoveTicketValid(session, posKey, solution, ticket) then
			return false, "Move became stale during click calibration"
		end
		RunService.RenderStepped:Wait()
		local fromPoint, fromPhysical = resolveAutoMoveClickPoint("from", solution.fromAlg, Vis.activeBoardFlipped)
		local toPoint, toPhysical = resolveAutoMoveClickPoint("to", solution.toAlg, Vis.activeBoardFlipped)
		if not fromPoint or not toPoint then
			return false, "Unable to resolve source/destination square coordinates"
		end
		if not fromPhysical then
			fromPoint = ClickCal.toSend(fromPoint, clickMap)
		end

		local fromOk, fromErr = sendAutoMoveClick(fromPoint)
		if not fromOk then
			return false, "Source click failed: " .. tostring(fromErr)
		end
		task.wait(0.075)
		if not isAutoMoveTicketValid(session, posKey, solution, ticket) then
			return false, "Move became stale after source click"
		end

		-- Selection can trigger a board relayout or a flip animation. Refresh the
		-- orientation and renderer geometry before the destination tap.
		local destinationFlipped = detectBoardFlipped(session, true)
		if destinationFlipped ~= Vis.activeBoardFlipped then
			Vis.cachedBoardFlipped = destinationFlipped
			Vis.activeBoardFlipped = destinationFlipped
			Vis.lastFlipCheckAt = os.clock()
			Vis.lastGeomSig = ""
		end
		if Config.moveHelper then
			applyCurrentSolutionVisuals(true)
		end
		RunService.RenderStepped:Wait()
		if not isAutoMoveTicketValid(session, posKey, solution, ticket) then
			return false, "Move became stale before destination click"
		end
		toPoint, toPhysical = resolveAutoMoveClickPoint("to", solution.toAlg, Vis.activeBoardFlipped)
		if not toPoint then
			return false, "Destination square is no longer available"
		end
		if not toPhysical then
			toPoint = ClickCal.toSend(toPoint, clickMap)
		end
		local toOk, toErr = sendAutoMoveClick(toPoint)
		if not toOk then
			return false, "Destination click failed: " .. tostring(toErr)
		end

		if solution.promo then
			return finishPromotion(session, posKey, solution, ticket)
		end
		if not waitForMoveApplied(session, 2.5) then
			return false, "The game did not accept the move"
		end
		return true, nil
	end

	local function queueAutoMove(session, posKey, solution)
		if not Config.autoMove or not solution or solution.gameOver then
			return
		end
		if not isActiveMatchSession(session) or not isAutoMoveTicketValid(session, posKey, solution, AutoMoveState.generation) then
			return
		end
		local boardKey = buildAutoBoardPositionKey(session)
		if AutoMoveState.lastAttemptedBoardKey == boardKey then
			return
		end
		if AutoMoveState.executing or AutoMoveState.pendingPosKey == posKey then
			return
		end
		if AutoMoveState.pendingPosKey and AutoMoveState.pendingPosKey ~= posKey then
			invalidateAutoMove()
		end

		AutoMoveState.generation += 1
		local ticket = AutoMoveState.generation
		AutoMoveState.pendingPosKey = posKey
		local minDelay = normalizeAutoMoveDelay(Config.autoMoveMinDelayMs, 200)
		local maxDelay = normalizeAutoMoveDelay(Config.autoMoveMaxDelayMs, 600)
		if minDelay > maxDelay then
			maxDelay = minDelay
		end
		-- The delay is counted from the moment it became our turn, so the move
		-- always lands between Minimum and Maximum Delay after that (engine
		-- thinking time included). If the engine is slower than the chosen delay
		-- the move is played as soon as it is ready.
		local targetSeconds = math.random(minDelay, maxDelay) / 1000
		local elapsedSeconds = os.clock() - (AutoMoveState.turnStartedAt or os.clock())
		local delaySeconds = math.max(0.05, targetSeconds - elapsedSeconds)

		task.delay(delaySeconds, function()
			if ticket ~= AutoMoveState.generation or AutoMoveState.pendingPosKey ~= posKey then
				return
			end
			AutoMoveState.pendingPosKey = nil
			if not isAutoMoveTicketValid(session, posKey, solution, ticket) then
				return
			end
			AutoMoveState.executing = true
			local callOk, okMove, moveErr = pcall(executeAutoMove, session, posKey, solution, ticket)
			AutoMoveState.executing = false
			if not callOk then
				moveErr = okMove
				okMove = false
			end
			if not okMove and not Runtime.IsDestroyed and ticket == AutoMoveState.generation then
				warn("[TEAM AKI - Rochess] Auto Move stopped: " .. tostring(moveErr))
			end
		end)
	end

	task.spawn(function()
		local warnedModules = false
		local lastLoopError = nil
		while not Runtime.IsDestroyed and ScreenGui.Parent do
			if not (App and VortexBot and BoardHelper) then
				Runtime.setFloatingStatus("LOADING", "LOADING", "ROCHESS", "Waiting for match modules...", false)
				local modsReady, modErr = ensureRochessModules()
				if not modsReady then
					if not warnedModules then
						warnedModules = true
						warn("[TEAM AKI - Rochess] Waiting for Rochess modules: " .. tostring(modErr))
					end
					task.wait(1)
					continue
				end
			end

			local waitInterval = 0.14

			local okLoop, loopErr = pcall(function()
				local session = App.session

				if session ~= Worker.lastSessionRef then
					invalidateAutoMove()
					AutoMoveState.observedPosKey = nil
					Worker.lastSessionRef = session
					Worker.pendingPosKey = nil
					resetBoardLookupCaches()
				end

				if not isActiveMatchSession(session) then
					invalidateAutoMove()
					AutoMoveState.observedPosKey = nil
					Worker.activeThinkTicket += 1
					Worker.engineBusy = false
					Worker.lastSolvedPosKey = nil
					Worker.cachedSolution = nil
					Worker.pendingPosKey = nil
					clearAllIndicators()
					Runtime.setFloatingStatus("START", "START", "START", "Join an online match", false)
					waitInterval = 0.25
					return
				end

				local okTurn, myTurn = pcall(function()
					return session:isMyTurn()
				end)

				if not okTurn or not myTurn then
					invalidateAutoMove()
					Worker.activeThinkTicket += 1
					Worker.engineBusy = false
					Worker.lastSolvedPosKey = nil
					Worker.cachedSolution = nil
					Worker.pendingPosKey = nil
					clearAllIndicators()
					Runtime.setFloatingStatus("WAITING", "WAITING", "WAITING", "Opponent thinking...", false)
					waitInterval = 0.12
					return
				end

				local nowClock = os.clock()
				if Vis.lastFlipCheckAt == 0 or (nowClock - Vis.lastFlipCheckAt) >= 1.25 then
					Vis.cachedBoardFlipped = detectBoardFlipped(session, true)
					Vis.lastFlipCheckAt = nowClock
				end
				Vis.activeBoardFlipped = Vis.cachedBoardFlipped
				local posKey = buildPositionKey(session)
				if AutoMoveState.observedPosKey ~= posKey then
					AutoMoveState.observedPosKey = posKey
					AutoMoveState.turnStartedAt = os.clock()
					invalidateAutoMove()
				end

				local wasDisplayedKey = (posKey == Worker.lastSolvedPosKey and Worker.cachedSolution ~= nil)
				local cached = wasDisplayedKey and Worker.cachedSolution or Worker.solutionCache[posKey]
				if cached then
					Worker.lastSolvedPosKey = posKey
					Worker.cachedSolution = cached
					if cached.gameOver then
						clearAllIndicators()
						Runtime.setFloatingStatus("GAMEOVER:" .. posKey, "ENDED", "GAME OVER", "No legal moves remaining", false)
						waitInterval = 0.20
						return
					end
					if Config.moveHelper then
						local style = Config.indicatorStyle
						local needArrow = (style == "Arrow" or style == "Both") and (not Vis.nativeArrowActive and not Vis.customArrowActive)
						local needBoxes = (style == "Boxes" or style == "Both") and (not Vis.boxIndicatorActive)
						if (not wasDisplayedKey) or needArrow or needBoxes then
							applyCurrentSolutionVisuals()
						end
					end
					local moveStr = formatMoveDisplay(cached)
					local detailStr = cached.promo
						and (cached.fromAlg:upper() .. " to " .. cached.toAlg:upper() .. " · Promote " .. cached.promo:upper())
						or ("Move " .. cached.fromAlg:upper() .. " to " .. cached.toAlg:upper())
					Runtime.setFloatingStatus("MOVE:" .. posKey .. ":" .. tostring(Config.moveHelper), "YOUR TURN", moveStr, detailStr, Config.moveHelper)
					queueAutoMove(session, posKey, cached)
					waitInterval = 0.10
					return
				end

				-- A Stockfish request may queue on the server and then search for up to its think time.
				local busyTimeout = (Config.engineMode == "Stockfish") and (sfSettings().movetime / 1000 + 45) or 10
				if Worker.engineBusy and (nowClock - Worker.thinkStartedAt) > busyTimeout then
					Worker.activeThinkTicket += 1
					Worker.engineBusy = false
				end

				if posKey ~= Worker.pendingPosKey then
					Worker.pendingPosKey = posKey
					Worker.pendingChangedAt = nowClock
				end

				local retries = Worker.failedKeyRetries[posKey] or 0
				if not Worker.engineBusy and retries < 3 then
					if Config.engineMode == "Stockfish" then
						local settleElapsed = nowClock - Worker.pendingChangedAt
						if settleElapsed < STOCKFISH_DEBOUNCE_SEC then
							waitInterval = math.max(0.03, STOCKFISH_DEBOUNCE_SEC - settleElapsed)
							return
						end
					end

					Worker.engineBusy = true
					Worker.thinkStartedAt = nowClock
					Worker.activeThinkTicket += 1
					local myTicket = Worker.activeThinkTicket

					local sf = sfSettings()
					local snap = {
						engineMode = Config.engineMode,
						startFen = session.startFen,
						ucis = copyUcisSafe(session.ucis),
						botRating = Config.botRating,
						stockfishDepth = sf.depth,
						stockfishMovetime = sf.movetime,
					}

					local thinkSub = (snap.engineMode == "Stockfish")
						and string.format("Stockfish · D%d · %s", snap.stockfishDepth, formatThinkTime(snap.stockfishMovetime))
						or "Calculating best move"
					Runtime.setFloatingStatus("THINKING:" .. posKey, "ANALYZING", "THINKING...", thinkSub, true)

					requestMove(snap, myTicket, function(sol, errCode, errMsg, noRetry)
						if myTicket ~= Worker.activeThinkTicket then
							return
						end
						Worker.engineBusy = false

						if Runtime.IsDestroyed then
							return
						end
						local curSession = App and App.session
						if not isActiveMatchSession(curSession) or buildPositionKey(curSession) ~= posKey then
							return
						end

						if sol then
							if Worker.solutionCacheCount > 64 then
								table.clear(Worker.solutionCache)
								Worker.solutionCacheCount = 0
							end
							Worker.solutionCache[posKey] = sol
							Worker.solutionCacheCount += 1

							Worker.lastSolvedPosKey = posKey
							Worker.cachedSolution = sol
							Worker.failedKeyRetries[posKey] = nil

							if sol.gameOver then
								clearAllIndicators()
								Runtime.setFloatingStatus("GAMEOVER:" .. posKey, "ENDED", "GAME OVER", "No legal moves remaining", false)
								return
							end

							applyCurrentSolutionVisuals()

							local moveStr = formatMoveDisplay(sol)
							local detailStr = sol.promo
								and (sol.fromAlg:upper() .. " to " .. sol.toAlg:upper() .. " · Promote " .. sol.promo:upper())
								or ("Move " .. sol.fromAlg:upper() .. " to " .. sol.toAlg:upper())

								Runtime.setFloatingStatus("MOVE:" .. posKey .. ":" .. tostring(Config.moveHelper), "YOUR TURN", moveStr, detailStr, Config.moveHelper)
								queueAutoMove(session, posKey, sol)
								return
						end

						if noRetry then
							Worker.failedKeyRetries[posKey] = 99
							Runtime.setFloatingStatus("FAILED:" .. posKey .. ":" .. tostring(errCode), "ERROR", "INVALID INPUT", errMsg or "Request rejected (400)", false)
							return
						end

						Worker.failedKeyRetries[posKey] = (Worker.failedKeyRetries[posKey] or 0) + 1
						if errMsg then
							Runtime.setFloatingStatus("ERR:" .. posKey .. ":" .. tostring(errCode), "ENGINE ERR", "RETRYING", errMsg, false)
						end
					end)
				elseif retries >= 3 and Worker.lastSolvedPosKey ~= posKey then
					Runtime.setFloatingStatus("FAILED:" .. posKey, "ERROR", "ENGINE ERROR", "Check network or switch engine", false)
				end
			end)

			if not okLoop then
				local errMsg = tostring(loopErr)
				if errMsg ~= lastLoopError then
					lastLoopError = errMsg
					warn("[TEAM AKI - Rochess] Match loop warning: " .. errMsg)
				end
			end

			task.wait(waitInterval)
		end
	end)
end

initChessEngine()

local function cleanupAll()
	if Runtime.IsDestroyed then
		return
	end
	Runtime.IsDestroyed = true
	Runtime.cleanupVisuals()

	for conn in pairs(Runtime.Connections) do
		pcall(function()
			conn:Disconnect()
		end)
	end
	table.clear(Runtime.Connections)
	table.clear(activeTweenSlots)

	if BoardOverlayGui and BoardOverlayGui.Parent then
		BoardOverlayGui:Destroy()
	end
	if ScreenGui and ScreenGui.Parent then
		ScreenGui:Destroy()
	end
end

GlobalEnv[CLEANUP_KEY] = cleanupAll
trackConnection(ScreenGui.Destroying:Connect(cleanupAll))
end

local ran, runtimeError = pcall(scriptFunction)

if not ran then
	warn("[TEAM AKI - Rochess] Rochess stopped with an error:")
	warn(tostring(runtimeError))
end