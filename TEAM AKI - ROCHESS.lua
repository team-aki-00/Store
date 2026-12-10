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
  1. Synchronized 2D Arrow & Square Box Architecture:
     - Uses custom SleekChevronArrow (origin dot, halo-stroked shaft, and fused
       chevron tip) layered cleanly over FromBox2D/ToBox2D on verified 2D boards,
       avoiding Rochess native setArrow overlap/mismatch; falls back cleanly to
       App.board:setArrow + 3D SelectionBox on 3D boards.
  2. Dual Color System & Smooth Morph Transitions:
     - Arrow and Square Boxes maintain independent HSV colors, transparencies,
       and matching settings (Arrow Weight & Box Fill Style) with Auto-Save.
     - Dynamic Island uses a Matte Veil crossfade + UIScale morph so collapsing
       back into TEAM AKI glides smoothly without abrupt snapping.
  3. Compiler Safety, Fast Default Rating & Clean Turn Lifecycle:
     - Modular scoped builders keep every function well under 100 locals (<200
       Luau limit); table.clone(ucis) parity + exclusive engineBusy mutex &
       10s watchdog prevent stale move renders or polling leaks.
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
		current = current:WaitForChild(childName, 10)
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
	onSettingsVisualChanged = function() end,
	onMoveHelperToggled = function() end,
	onMoveHelperGuiToggled = function() end,
	setFloatingStatus = function() end,
	cleanupVisuals = function() end,
}

local function trackConnection(conn)
	if conn then
		table.insert(Runtime.Connections, conn)
	end
	return conn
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
	arrowHue = 0.975,
	arrowSat = 0.88,
	arrowVal = 0.86,
	arrowTransparency = 0.14,
	arrowWeight = "Sleek", -- "Slim" | "Sleek" | "Bold"
	boxHue = 0.06,
	boxSat = 0.62,
	boxVal = 0.84,
	boxTransparency = 0.20,
	boxStyle = "Tinted",   -- "Outline" | "Tinted" | "Solid"
	indicatorStyle = "Both", -- "Arrow" | "Boxes" | "Both"
	botRating = 1200,        -- Fast responsive strength matching reference (1200 - 2800)
	autoSave = true,
	floatingPos = nil,       -- Defaults to bottom-center until dragged
}

local function getArrowColor()
	return Color3.fromHSV(
		math.clamp(Config.arrowHue, 0, 1),
		math.clamp(Config.arrowSat, 0, 1),
		math.clamp(Config.arrowVal, 0, 1)
	)
end

local function getBoxColor()
	return Color3.fromHSV(
		math.clamp(Config.boxHue, 0, 1),
		math.clamp(Config.boxSat, 0, 1),
		math.clamp(Config.boxVal, 0, 1)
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
			arrowHue = Config.arrowHue,
			arrowSat = Config.arrowSat,
			arrowVal = Config.arrowVal,
			arrowTransparency = Config.arrowTransparency,
			arrowWeight = Config.arrowWeight,
			boxHue = Config.boxHue,
			boxSat = Config.boxSat,
			boxVal = Config.boxVal,
			boxTransparency = Config.boxTransparency,
			boxStyle = Config.boxStyle,
			indicatorStyle = Config.indicatorStyle,
			botRating = Config.botRating,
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

	-- Arrow color (with backward compatibility for legacy single hue/sat/val/transparency saves)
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
	if data.arrowWeight == "Slim" or data.arrowWeight == "Sleek" or data.arrowWeight == "Bold" then
		Config.arrowWeight = data.arrowWeight
	end

	-- Box color & fill style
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
	if data.boxStyle == "Outline" or data.boxStyle == "Tinted" or data.boxStyle == "Solid" then
		Config.boxStyle = data.boxStyle
	end

	if typeof(data.botRating) == "number" then
		Config.botRating = math.clamp(math.round(data.botRating), 1200, 2800)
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
	AmoledBlack = Color3.fromRGB(5, 5, 5),
	MatteBlack  = Color3.fromRGB(9, 9, 11),
	Surface     = Color3.fromRGB(16, 16, 20),
	SurfaceAlt  = Color3.fromRGB(22, 20, 24),
	Border      = Color3.fromRGB(48, 22, 28),
	BorderMuted = Color3.fromRGB(34, 34, 40),
	MaroonDark  = Color3.fromRGB(68, 9, 20),
	BloodRed    = Color3.fromRGB(168, 18, 40),
	BloodBright = Color3.fromRGB(214, 34, 60),
	Champagne   = Color3.fromRGB(212, 163, 115), -- Subtle secondary warm accent for micro-details
	TextPrimary = Color3.fromRGB(245, 245, 248),
	TextMuted   = Color3.fromRGB(150, 148, 158),
	TextDim     = Color3.fromRGB(102, 100, 110),
}

local Tweens = {
	QUINT_OUT  = TweenInfo.new(0.38, Enum.EasingStyle.Quint, Enum.EasingDirection.Out),
	QUINT_FAST = TweenInfo.new(0.24, Enum.EasingStyle.Quint, Enum.EasingDirection.Out),
	QUART_OUT  = TweenInfo.new(0.22, Enum.EasingStyle.Quart, Enum.EasingDirection.Out),
	QUART_FAST = TweenInfo.new(0.14, Enum.EasingStyle.Quart, Enum.EasingDirection.Out),
}

local UIHelpers = {}

function UIHelpers.tween(instance, info, props)
	if not instance or not instance.Parent then
		return nil
	end
	local tw = TweenService:Create(instance, info, props)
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
	stroke.Color = color or Theme.Border
	stroke.Thickness = thickness or 1
	stroke.Transparency = transparency or 0.25
	stroke.Parent = parent
	return stroke
end

function UIHelpers.addMaroonGradient(parent, rotation)
	local grad = Instance.new("UIGradient")
	grad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Theme.MaroonDark),
		ColorSequenceKeypoint.new(0.55, Theme.BloodRed),
		ColorSequenceKeypoint.new(1, Theme.BloodBright),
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

function UIHelpers.bindPointerDrag(target, onStart, onMove, onEnd)
	trackConnection(target.InputBegan:Connect(function(input)
		if Runtime.IsDestroyed then
			return
		end
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end

		local activeInput = input
		local isDragging = true

		if onStart then
			onStart(input.Position)
		end

		local moveConn
		local endConn
		local uisEndConn

		local function finishDrag()
			if not isDragging then
				return
			end
			isDragging = false
			if moveConn then
				moveConn:Disconnect()
				moveConn = nil
			end
			if endConn then
				endConn:Disconnect()
				endConn = nil
			end
			if uisEndConn then
				uisEndConn:Disconnect()
				uisEndConn = nil
			end
			if onEnd then
				onEnd()
			end
		end

		moveConn = UserInputService.InputChanged:Connect(function(changedInput)
			if not isDragging or Runtime.IsDestroyed then
				finishDrag()
				return
			end
			local matchesTouch = (changedInput == activeInput and changedInput.UserInputType == Enum.UserInputType.Touch)
			local matchesMouse = (activeInput.UserInputType == Enum.UserInputType.MouseButton1 and changedInput.UserInputType == Enum.UserInputType.MouseMovement)
			if matchesTouch or matchesMouse then
				if onMove then
					onMove(changedInput.Position)
				end
			end
		end)

		endConn = activeInput.Changed:Connect(function()
			if activeInput.UserInputState == Enum.UserInputState.End or activeInput.UserInputState == Enum.UserInputState.Cancel then
				finishDrag()
			end
		end)

		uisEndConn = UserInputService.InputEnded:Connect(function(endedInput)
			if not isDragging or Runtime.IsDestroyed then
				finishDrag()
				return
			end
			if endedInput == activeInput or (activeInput.UserInputType == Enum.UserInputType.MouseButton1 and endedInput.UserInputType == Enum.UserInputType.MouseButton1) then
				finishDrag()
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
ScreenGui.IgnoreGuiInset = true
ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
ScreenGui.DisplayOrder = 999

local BoardOverlayGui = Instance.new("ScreenGui")
BoardOverlayGui.Name = "TeamAkiBoardOverlay"
BoardOverlayGui.ResetOnSpawn = false
BoardOverlayGui.IgnoreGuiInset = true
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

local function buildDynamicIsland()
	local COLLAPSED_SIZE = UDim2.fromOffset(124, 34)
	local COLLAPSED_RADIUS = UDim.new(0, 17)
	local EXPANDED_RADIUS = UDim.new(0, 24)

	local function getExpandedSize()
		local vp = UIHelpers.getViewportSize()
		local w = math.clamp(vp.X - 24, 276, 352)
		local h = math.clamp(vp.Y - 32, 340, 540)
		return UDim2.fromOffset(w, h)
	end

	local Island = Instance.new("Frame")
	Island.Name = "DynamicIsland"
	Island.AnchorPoint = Vector2.new(0.5, 0)
	Island.Position = UDim2.new(0.5, 0, 0, 12)
	Island.Size = COLLAPSED_SIZE
	Island.BackgroundColor3 = Theme.AmoledBlack
	Island.BackgroundTransparency = 0.04
	Island.ClipsDescendants = true
	Island.Active = true
	Island.ZIndex = 30
	Island.Parent = ScreenGui

	local IslandCorner = UIHelpers.addCorner(Island, COLLAPSED_RADIUS)
	local IslandStroke = UIHelpers.addStroke(Island, Theme.Border, 1, 0.15)
	UIHelpers.addMaroonGradient(IslandStroke, 35)

	local CollapsedHitbox = Instance.new("TextButton")
	CollapsedHitbox.Name = "CollapsedPill"
	CollapsedHitbox.Size = UDim2.fromScale(1, 1)
	CollapsedHitbox.BackgroundTransparency = 1
	CollapsedHitbox.Text = ""
	CollapsedHitbox.AutoButtonColor = false
	CollapsedHitbox.ZIndex = 32
	CollapsedHitbox.Parent = Island

	local CollapsedLabel = Instance.new("TextLabel")
	CollapsedLabel.Name = "TeamAkiLabel"
	CollapsedLabel.Size = UDim2.fromScale(1, 1)
	CollapsedLabel.BackgroundTransparency = 1
	CollapsedLabel.Font = Enum.Font.GothamBold
	CollapsedLabel.Text = "TEAM AKI"
	CollapsedLabel.TextSize = 13
	CollapsedLabel.TextColor3 = Theme.TextPrimary
	CollapsedLabel.TextTransparency = 0
	CollapsedLabel.ZIndex = 33
	CollapsedLabel.Parent = CollapsedHitbox

	local CollapsedHoverFill = Instance.new("Frame")
	CollapsedHoverFill.Size = UDim2.fromScale(1, 1)
	CollapsedHoverFill.BackgroundColor3 = Theme.MaroonDark
	CollapsedHoverFill.BackgroundTransparency = 1
	CollapsedHoverFill.ZIndex = 31
	CollapsedHoverFill.Parent = CollapsedHitbox
	UIHelpers.addCorner(CollapsedHoverFill, COLLAPSED_RADIUS)

	local ExpandedPanel = Instance.new("Frame")
	ExpandedPanel.Name = "ExpandedConfigPanel"
	ExpandedPanel.Size = UDim2.fromScale(1, 1)
	ExpandedPanel.BackgroundTransparency = 1
	ExpandedPanel.Visible = false
	ExpandedPanel.ZIndex = 34
	ExpandedPanel.Parent = Island

	local ExpandedScale = Instance.new("UIScale")
	ExpandedScale.Scale = 0.88
	ExpandedScale.Parent = ExpandedPanel

	local MorphVeil = Instance.new("Frame")
	MorphVeil.Name = "MorphVeil"
	MorphVeil.Size = UDim2.fromScale(1, 1)
	MorphVeil.BackgroundColor3 = Theme.AmoledBlack
	MorphVeil.BackgroundTransparency = 1
	MorphVeil.BorderSizePixel = 0
	MorphVeil.Visible = false
	MorphVeil.ZIndex = 48
	MorphVeil.Parent = ExpandedPanel
	UIHelpers.addCorner(MorphVeil, EXPANDED_RADIUS)

	local ScrollBody
	local CollapseBtn

	do
		local HeaderGlow = Instance.new("Frame")
		HeaderGlow.Name = "HeaderGlow"
		HeaderGlow.Size = UDim2.new(1, 0, 0, 68)
		HeaderGlow.BackgroundColor3 = Color3.new(1, 1, 1)
		HeaderGlow.BackgroundTransparency = 0.86
		HeaderGlow.BorderSizePixel = 0
		HeaderGlow.ZIndex = 34
		HeaderGlow.Parent = ExpandedPanel
		local glowGrad = Instance.new("UIGradient")
		glowGrad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Theme.BloodRed),
			ColorSequenceKeypoint.new(1, Theme.AmoledBlack),
		})
		glowGrad.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.72),
			NumberSequenceKeypoint.new(1, 1),
		})
		glowGrad.Rotation = 90
		glowGrad.Parent = HeaderGlow

		local HeaderBar = Instance.new("Frame")
		HeaderBar.Name = "HeaderBar"
		HeaderBar.Size = UDim2.new(1, 0, 0, 52)
		HeaderBar.BackgroundTransparency = 1
		HeaderBar.ZIndex = 36
		HeaderBar.Parent = ExpandedPanel

		local HeaderAccentBar = Instance.new("Frame")
		HeaderAccentBar.Size = UDim2.fromOffset(3, 20)
		HeaderAccentBar.Position = UDim2.fromOffset(16, 16)
		HeaderAccentBar.BackgroundColor3 = Color3.new(1, 1, 1)
		HeaderAccentBar.BorderSizePixel = 0
		HeaderAccentBar.ZIndex = 37
		HeaderAccentBar.Parent = HeaderBar
		UIHelpers.addCorner(HeaderAccentBar, UDim.new(1, 0))
		UIHelpers.addMaroonGradient(HeaderAccentBar, 90)

		local HeaderTitle = Instance.new("TextLabel")
		HeaderTitle.Size = UDim2.new(1, -110, 0, 18)
		HeaderTitle.Position = UDim2.fromOffset(27, 10)
		HeaderTitle.BackgroundTransparency = 1
		HeaderTitle.Font = Enum.Font.GothamBold
		HeaderTitle.Text = "TEAM AKI"
		HeaderTitle.TextSize = 15
		HeaderTitle.TextColor3 = Theme.TextPrimary
		HeaderTitle.TextXAlignment = Enum.TextXAlignment.Left
		HeaderTitle.ZIndex = 37
		HeaderTitle.Parent = HeaderBar

		local HeaderDot = Instance.new("Frame")
		HeaderDot.Size = UDim2.fromOffset(4, 4)
		HeaderDot.Position = UDim2.fromOffset(27, 34)
		HeaderDot.BackgroundColor3 = Theme.Champagne
		HeaderDot.BorderSizePixel = 0
		HeaderDot.ZIndex = 37
		HeaderDot.Parent = HeaderBar
		UIHelpers.addCorner(HeaderDot, UDim.new(1, 0))

		local HeaderSubtitle = Instance.new("TextLabel")
		HeaderSubtitle.Size = UDim2.new(1, -118, 0, 14)
		HeaderSubtitle.Position = UDim2.fromOffset(35, 29)
		HeaderSubtitle.BackgroundTransparency = 1
		HeaderSubtitle.Font = Enum.Font.GothamMedium
		HeaderSubtitle.Text = "ROCHESS CONFIGURATION"
		HeaderSubtitle.TextSize = 10
		HeaderSubtitle.TextColor3 = Theme.BloodBright
		HeaderSubtitle.TextXAlignment = Enum.TextXAlignment.Left
		HeaderSubtitle.ZIndex = 37
		HeaderSubtitle.Parent = HeaderBar

		CollapseBtn = Instance.new("TextButton")
		CollapseBtn.Name = "CollapseButton"
		CollapseBtn.AnchorPoint = Vector2.new(1, 0.5)
		CollapseBtn.Position = UDim2.new(1, -14, 0.5, 0)
		CollapseBtn.Size = UDim2.fromOffset(64, 26)
		CollapseBtn.BackgroundColor3 = Theme.Surface
		CollapseBtn.Font = Enum.Font.GothamMedium
		CollapseBtn.Text = "CLOSE"
		CollapseBtn.TextSize = 10
		CollapseBtn.TextColor3 = Theme.TextPrimary
		CollapseBtn.AutoButtonColor = false
		CollapseBtn.ZIndex = 37
		CollapseBtn.Parent = HeaderBar
		UIHelpers.addCorner(CollapseBtn, UDim.new(1, 0))
		UIHelpers.addStroke(CollapseBtn, Theme.Border, 1, 0.25)

		local HeaderDivider = Instance.new("Frame")
		HeaderDivider.Size = UDim2.new(1, -28, 0, 1)
		HeaderDivider.Position = UDim2.fromOffset(14, 52)
		HeaderDivider.BackgroundColor3 = Theme.Border
		HeaderDivider.BackgroundTransparency = 0.35
		HeaderDivider.BorderSizePixel = 0
		HeaderDivider.ZIndex = 36
		HeaderDivider.Parent = ExpandedPanel

		ScrollBody = Instance.new("ScrollingFrame")
		ScrollBody.Name = "ControlsScroll"
		ScrollBody.Position = UDim2.fromOffset(0, 56)
		ScrollBody.Size = UDim2.new(1, 0, 1, -60)
		ScrollBody.BackgroundTransparency = 1
		ScrollBody.BorderSizePixel = 0
		ScrollBody.ScrollBarThickness = 3
		ScrollBody.ScrollBarImageColor3 = Theme.BloodRed
		ScrollBody.ScrollBarImageTransparency = 0.25
		ScrollBody.CanvasSize = UDim2.fromOffset(0, 0)
		ScrollBody.AutomaticCanvasSize = Enum.AutomaticSize.Y
		ScrollBody.ScrollingDirection = Enum.ScrollingDirection.Y
		ScrollBody.ZIndex = 35
		ScrollBody.Parent = ExpandedPanel

		local BodyPadding = Instance.new("UIPadding")
		BodyPadding.PaddingLeft = UDim.new(0, 14)
		BodyPadding.PaddingRight = UDim.new(0, 14)
		BodyPadding.PaddingTop = UDim.new(0, 8)
		BodyPadding.PaddingBottom = UDim.new(0, 14)
		BodyPadding.Parent = ScrollBody

		local BodyLayout = Instance.new("UIListLayout")
		BodyLayout.SortOrder = Enum.SortOrder.LayoutOrder
		BodyLayout.Padding = UDim.new(0, 10)
		BodyLayout.Parent = ScrollBody
	end

	local nextLayoutOrder = 0
	local function createCard(titleText)
		nextLayoutOrder += 1
		local card = Instance.new("Frame")
		card.Name = titleText .. "_Card"
		card.Size = UDim2.new(1, 0, 0, 0)
		card.AutomaticSize = Enum.AutomaticSize.Y
		card.BackgroundColor3 = Theme.MatteBlack
		card.BackgroundTransparency = 0.1
		card.LayoutOrder = nextLayoutOrder
		card.ZIndex = 36
		card.Parent = ScrollBody
		UIHelpers.addCorner(card, UDim.new(0, 14))
		UIHelpers.addStroke(card, Theme.BorderMuted, 1, 0.2)

		local pad = Instance.new("UIPadding")
		pad.PaddingLeft = UDim.new(0, 12)
		pad.PaddingRight = UDim.new(0, 12)
		pad.PaddingTop = UDim.new(0, 10)
		pad.PaddingBottom = UDim.new(0, 12)
		pad.Parent = card

		local list = Instance.new("UIListLayout")
		list.SortOrder = Enum.SortOrder.LayoutOrder
		list.Padding = UDim.new(0, 10)
		list.Parent = card

		local titleRow = Instance.new("Frame")
		titleRow.Size = UDim2.new(1, 0, 0, 14)
		titleRow.BackgroundTransparency = 1
		titleRow.LayoutOrder = 1
		titleRow.ZIndex = 37
		titleRow.Parent = card

		local titlePip = Instance.new("Frame")
		titlePip.AnchorPoint = Vector2.new(0, 0.5)
		titlePip.Position = UDim2.new(0, 0, 0.5, 0)
		titlePip.Size = UDim2.fromOffset(4, 4)
		titlePip.BackgroundColor3 = Theme.Champagne
		titlePip.BorderSizePixel = 0
		titlePip.ZIndex = 37
		titlePip.Parent = titleRow
		UIHelpers.addCorner(titlePip, UDim.new(1, 0))

		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, -10, 1, 0)
		lbl.Position = UDim2.fromOffset(9, 0)
		lbl.BackgroundTransparency = 1
		lbl.Font = Enum.Font.GothamBold
		lbl.Text = titleText
		lbl.TextSize = 10
		lbl.TextColor3 = Theme.TextMuted
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.ZIndex = 37
		lbl.Parent = titleRow

		return card
	end

	local function createCheckboxRow(parentCard, layoutOrder, labelText, subText, initialValue, onChanged)
		local row = Instance.new("TextButton")
		row.Name = labelText .. "_Row"
		row.Size = UDim2.new(1, 0, 0, subText and 36 or 28)
		row.BackgroundColor3 = Theme.Surface
		row.BackgroundTransparency = 0.35
		row.Text = ""
		row.AutoButtonColor = false
		row.LayoutOrder = layoutOrder
		row.ZIndex = 37
		row.Parent = parentCard
		UIHelpers.addCorner(row, UDim.new(0, 10))

		local titleLbl = Instance.new("TextLabel")
		titleLbl.Size = UDim2.new(1, -48, 0, 16)
		titleLbl.Position = UDim2.fromOffset(10, subText and 4 or 6)
		titleLbl.BackgroundTransparency = 1
		titleLbl.Font = Enum.Font.GothamBold
		titleLbl.Text = labelText
		titleLbl.TextSize = 12
		titleLbl.TextColor3 = Theme.TextPrimary
		titleLbl.TextXAlignment = Enum.TextXAlignment.Left
		titleLbl.ZIndex = 38
		titleLbl.Parent = row

		if subText then
			local subLbl = Instance.new("TextLabel")
			subLbl.Size = UDim2.new(1, -48, 0, 13)
			subLbl.Position = UDim2.fromOffset(10, 20)
			subLbl.BackgroundTransparency = 1
			subLbl.Font = Enum.Font.Gotham
			subLbl.Text = subText
			subLbl.TextSize = 10
			subLbl.TextColor3 = Theme.TextMuted
			subLbl.TextXAlignment = Enum.TextXAlignment.Left
			subLbl.ZIndex = 38
			subLbl.Parent = row
		end

		local box = Instance.new("Frame")
		box.AnchorPoint = Vector2.new(1, 0.5)
		box.Position = UDim2.new(1, -10, 0.5, 0)
		box.Size = UDim2.fromOffset(22, 22)
		box.BackgroundColor3 = Theme.AmoledBlack
		box.ZIndex = 38
		box.Parent = row
		UIHelpers.addCorner(box, UDim.new(0, 7))
		local boxStroke = UIHelpers.addStroke(box, Theme.BorderMuted, 1, 0.1)

		local fill = Instance.new("Frame")
		fill.AnchorPoint = Vector2.new(0.5, 0.5)
		fill.Position = UDim2.fromScale(0.5, 0.5)
		fill.Size = initialValue and UDim2.fromScale(1, 1) or UDim2.fromScale(0, 0)
		fill.BackgroundColor3 = Color3.new(1, 1, 1)
		fill.BackgroundTransparency = initialValue and 0 or 1
		fill.BorderSizePixel = 0
		fill.ZIndex = 39
		fill.Parent = box
		UIHelpers.addCorner(fill, UDim.new(0, 7))
		UIHelpers.addMaroonGradient(fill, 45)

		local checkMark = Instance.new("TextLabel")
		checkMark.Size = UDim2.fromScale(1, 1)
		checkMark.BackgroundTransparency = 1
		checkMark.Font = Enum.Font.GothamBold
		checkMark.Text = "✓"
		checkMark.TextSize = 13
		checkMark.TextColor3 = Theme.TextPrimary
		checkMark.TextTransparency = initialValue and 0 or 1
		checkMark.ZIndex = 40
		checkMark.Parent = box

		local state = initialValue

		local function applyVisual(val, instant)
			if instant then
				fill.Size = val and UDim2.fromScale(1, 1) or UDim2.fromScale(0, 0)
				fill.BackgroundTransparency = val and 0 or 1
				checkMark.TextTransparency = val and 0 or 1
				boxStroke.Color = val and Theme.BloodRed or Theme.BorderMuted
				return
			end
			UIHelpers.tween(fill, Tweens.QUART_OUT, {
				Size = val and UDim2.fromScale(1, 1) or UDim2.fromScale(0, 0),
				BackgroundTransparency = val and 0 or 1,
			})
			UIHelpers.tween(checkMark, Tweens.QUART_FAST, {
				TextTransparency = val and 0 or 1,
			})
			UIHelpers.tween(boxStroke, Tweens.QUART_OUT, {
				Color = val and Theme.BloodRed or Theme.BorderMuted,
			})
		end

		applyVisual(state, true)

		trackConnection(row.MouseButton1Click:Connect(function()
			state = not state
			applyVisual(state, false)
			if onChanged then
				onChanged(state)
			end
		end))

		trackConnection(row.MouseEnter:Connect(function()
			UIHelpers.tween(row, Tweens.QUART_FAST, { BackgroundTransparency = 0.15 })
		end))
		trackConnection(row.MouseLeave:Connect(function()
			UIHelpers.tween(row, Tweens.QUART_FAST, { BackgroundTransparency = 0.35 })
		end))
	end

	-- Card 1: Engine & Display + Speed/ELO Slider
	do
		local CoreCard = createCard("ENGINE & DISPLAY")

		createCheckboxRow(CoreCard, 2, "MOVE HELPER", "Compute & display best moves", Config.moveHelper, function(enabled)
			Config.moveHelper = enabled
			Runtime.onMoveHelperToggled(enabled)
			scheduleAutoSave()
		end)

		createCheckboxRow(CoreCard, 3, "MOVE HELPER GUI", "Show movable status panel", Config.moveHelperGui, function(enabled)
			Config.moveHelperGui = enabled
			Runtime.onMoveHelperGuiToggled(enabled)
			scheduleAutoSave()
		end)

		local StrengthRow = Instance.new("Frame")
		StrengthRow.Size = UDim2.new(1, 0, 0, 32)
		StrengthRow.BackgroundTransparency = 1
		StrengthRow.LayoutOrder = 4
		StrengthRow.ZIndex = 37
		StrengthRow.Parent = CoreCard

		local StrengthLabel = Instance.new("TextLabel")
		StrengthLabel.Size = UDim2.new(0.65, 0, 0, 14)
		StrengthLabel.BackgroundTransparency = 1
		StrengthLabel.Font = Enum.Font.GothamBold
		StrengthLabel.Text = "ENGINE SPEED / ELO"
		StrengthLabel.TextSize = 11
		StrengthLabel.TextColor3 = Theme.TextPrimary
		StrengthLabel.TextXAlignment = Enum.TextXAlignment.Left
		StrengthLabel.ZIndex = 38
		StrengthLabel.Parent = StrengthRow

		local StrengthValueLbl = Instance.new("TextLabel")
		StrengthValueLbl.AnchorPoint = Vector2.new(1, 0)
		StrengthValueLbl.Position = UDim2.fromScale(1, 0)
		StrengthValueLbl.Size = UDim2.new(0.35, 0, 0, 14)
		StrengthValueLbl.BackgroundTransparency = 1
		StrengthValueLbl.Font = Enum.Font.Code
		StrengthValueLbl.Text = tostring(Config.botRating)
		StrengthValueLbl.TextSize = 11
		StrengthValueLbl.TextColor3 = Theme.Champagne
		StrengthValueLbl.TextXAlignment = Enum.TextXAlignment.Right
		StrengthValueLbl.ZIndex = 38
		StrengthValueLbl.Parent = StrengthRow

		local StrengthTrack = Instance.new("Frame")
		StrengthTrack.Position = UDim2.fromOffset(0, 19)
		StrengthTrack.Size = UDim2.new(1, 0, 0, 10)
		StrengthTrack.BackgroundColor3 = Theme.AmoledBlack
		StrengthTrack.Active = true
		StrengthTrack.ZIndex = 38
		StrengthTrack.Parent = StrengthRow
		UIHelpers.addCorner(StrengthTrack, UDim.new(1, 0))
		UIHelpers.addStroke(StrengthTrack, Theme.BorderMuted, 1, 0.25)

		local StrengthFill = Instance.new("Frame")
		StrengthFill.Size = UDim2.new((Config.botRating - 1200) / 1600, 0, 1, 0)
		StrengthFill.BackgroundColor3 = Color3.new(1, 1, 1)
		StrengthFill.BorderSizePixel = 0
		StrengthFill.ZIndex = 39
		StrengthFill.Parent = StrengthTrack
		UIHelpers.addCorner(StrengthFill, UDim.new(1, 0))
		UIHelpers.addMaroonGradient(StrengthFill, 0)

		local StrengthThumb = Instance.new("Frame")
		StrengthThumb.AnchorPoint = Vector2.new(0.5, 0.5)
		StrengthThumb.Position = UDim2.new((Config.botRating - 1200) / 1600, 0, 0.5, 0)
		StrengthThumb.Size = UDim2.fromOffset(16, 16)
		StrengthThumb.BackgroundColor3 = Theme.TextPrimary
		StrengthThumb.ZIndex = 40
		StrengthThumb.Parent = StrengthTrack
		UIHelpers.addCorner(StrengthThumb, UDim.new(1, 0))
		UIHelpers.addStroke(StrengthThumb, Theme.BloodRed, 2, 0)

		local function refreshStrengthUI(instant)
			local ratio = math.clamp((Config.botRating - 1200) / 1600, 0, 1)
			StrengthValueLbl.Text = tostring(Config.botRating)
			local fillSize = UDim2.new(ratio, 0, 1, 0)
			local thumbPos = UDim2.new(ratio, 0, 0.5, 0)
			if instant then
				StrengthFill.Size = fillSize
				StrengthThumb.Position = thumbPos
			else
				UIHelpers.tween(StrengthFill, Tweens.QUART_FAST, { Size = fillSize })
				UIHelpers.tween(StrengthThumb, Tweens.QUART_FAST, { Position = thumbPos })
			end
		end

		refreshStrengthUI(true)

		local function updateStrengthFromPointer(pos)
			local absPos = StrengthTrack.AbsolutePosition
			local absSize = StrengthTrack.AbsoluteSize
			if absSize.X <= 0 then
				return
			end
			local ratio = math.clamp((pos.X - absPos.X) / absSize.X, 0, 1)
			Config.botRating = math.round((1200 + ratio * 1600) / 50) * 50
			refreshStrengthUI(false)
			scheduleAutoSave()
		end

		UIHelpers.bindPointerDrag(StrengthTrack, function(pos)
			ScrollBody.ScrollingEnabled = false
			UIHelpers.tween(StrengthThumb, Tweens.QUART_FAST, { Size = UDim2.fromOffset(19, 19) })
			updateStrengthFromPointer(pos)
		end, updateStrengthFromPointer, function()
			ScrollBody.ScrollingEnabled = true
			UIHelpers.tween(StrengthThumb, Tweens.QUART_FAST, { Size = UDim2.fromOffset(16, 16) })
			scheduleAutoSave()
		end)
	end

	-- Card 2: Indicator Style
	do
		local StyleCard = createCard("INDICATOR STYLE")

		local StyleHint = Instance.new("TextLabel")
		StyleHint.Size = UDim2.new(1, 0, 0, 14)
		StyleHint.BackgroundTransparency = 1
		StyleHint.Font = Enum.Font.Gotham
		StyleHint.Text = "Synchronized chevron arrow or square box highlights"
		StyleHint.TextSize = 10
		StyleHint.TextColor3 = Theme.TextMuted
		StyleHint.TextXAlignment = Enum.TextXAlignment.Left
		StyleHint.LayoutOrder = 2
		StyleHint.ZIndex = 37
		StyleHint.Parent = StyleCard

		local StyleSegmentTrack = Instance.new("Frame")
		StyleSegmentTrack.Size = UDim2.new(1, 0, 0, 32)
		StyleSegmentTrack.BackgroundColor3 = Theme.AmoledBlack
		StyleSegmentTrack.LayoutOrder = 3
		StyleSegmentTrack.ZIndex = 37
		StyleSegmentTrack.Parent = StyleCard
		UIHelpers.addCorner(StyleSegmentTrack, UDim.new(0, 10))
		UIHelpers.addStroke(StyleSegmentTrack, Theme.BorderMuted, 1, 0.2)

		local STYLE_OPTIONS = {
			{ key = "Arrow", label = "ARROW" },
			{ key = "Boxes", label = "BOXES ONLY" },
			{ key = "Both",  label = "BOTH" },
		}

		local StylePillHighlight = Instance.new("Frame")
		StylePillHighlight.Size = UDim2.new(1 / 3, -4, 1, -4)
		StylePillHighlight.Position = UDim2.new(0, 2, 0, 2)
		StylePillHighlight.BackgroundColor3 = Color3.new(1, 1, 1)
		StylePillHighlight.BorderSizePixel = 0
		StylePillHighlight.ZIndex = 38
		StylePillHighlight.Parent = StyleSegmentTrack
		UIHelpers.addCorner(StylePillHighlight, UDim.new(0, 8))
		UIHelpers.addMaroonGradient(StylePillHighlight, 15)

		local StyleButtons = {}

		local function updateStyleSelector(styleKey, instant)
			for idx, opt in ipairs(STYLE_OPTIONS) do
				local isSelected = (opt.key == styleKey)
				local btn = StyleButtons[opt.key]
				if btn then
					if instant then
						btn.TextColor3 = isSelected and Theme.TextPrimary or Theme.TextMuted
					else
						UIHelpers.tween(btn, Tweens.QUART_FAST, {
							TextColor3 = isSelected and Theme.TextPrimary or Theme.TextMuted,
						})
					end
				end
				if isSelected then
					local targetPos = UDim2.new((idx - 1) / 3, 2, 0, 2)
					if instant then
						StylePillHighlight.Position = targetPos
					else
						UIHelpers.tween(StylePillHighlight, Tweens.QUINT_FAST, { Position = targetPos })
					end
				end
			end
		end

		for idx, opt in ipairs(STYLE_OPTIONS) do
			local btn = Instance.new("TextButton")
			btn.Name = "Style_" .. opt.key
			btn.Size = UDim2.new(1 / 3, 0, 1, 0)
			btn.Position = UDim2.new((idx - 1) / 3, 0, 0, 0)
			btn.BackgroundTransparency = 1
			btn.Font = Enum.Font.GothamBold
			btn.Text = opt.label
			btn.TextSize = 10
			btn.TextColor3 = Theme.TextMuted
			btn.AutoButtonColor = false
			btn.ZIndex = 39
			btn.Parent = StyleSegmentTrack
			StyleButtons[opt.key] = btn

			trackConnection(btn.MouseButton1Click:Connect(function()
				if Config.indicatorStyle ~= opt.key then
					Config.indicatorStyle = opt.key
					updateStyleSelector(opt.key, false)
					Runtime.onSettingsVisualChanged()
					scheduleAutoSave()
				end
			end))
		end

		updateStyleSelector(Config.indicatorStyle, true)
	end

	-- Card 3: Dual Target Colour & Matching Settings (Scoped helper keeps locals low)
	local function buildAppearanceCard()
		local AppearanceCard = createCard("COLOUR & APPEARANCE")
		local activeTarget = "arrow" -- "arrow" | "boxes"

		local TargetTrack = Instance.new("Frame")
		TargetTrack.Size = UDim2.new(1, 0, 0, 30)
		TargetTrack.BackgroundColor3 = Theme.AmoledBlack
		TargetTrack.LayoutOrder = 2
		TargetTrack.ZIndex = 37
		TargetTrack.Parent = AppearanceCard
		UIHelpers.addCorner(TargetTrack, UDim.new(0, 10))
		UIHelpers.addStroke(TargetTrack, Theme.BorderMuted, 1, 0.2)

		local TargetHighlight = Instance.new("Frame")
		TargetHighlight.Size = UDim2.new(0.5, -4, 1, -4)
		TargetHighlight.Position = UDim2.new(0, 2, 0, 2)
		TargetHighlight.BackgroundColor3 = Color3.new(1, 1, 1)
		TargetHighlight.BorderSizePixel = 0
		TargetHighlight.ZIndex = 38
		TargetHighlight.Parent = TargetTrack
		UIHelpers.addCorner(TargetHighlight, UDim.new(0, 8))
		UIHelpers.addMaroonGradient(TargetHighlight, 15)

		local ArrowTargetBtn = Instance.new("TextButton")
		ArrowTargetBtn.Size = UDim2.new(0.5, 0, 1, 0)
		ArrowTargetBtn.BackgroundTransparency = 1
		ArrowTargetBtn.Text = ""
		ArrowTargetBtn.AutoButtonColor = false
		ArrowTargetBtn.ZIndex = 39
		ArrowTargetBtn.Parent = TargetTrack

		local ArrowTabSwatch = Instance.new("Frame")
		ArrowTabSwatch.AnchorPoint = Vector2.new(0, 0.5)
		ArrowTabSwatch.Position = UDim2.new(0, 12, 0.5, 0)
		ArrowTabSwatch.Size = UDim2.fromOffset(10, 10)
		ArrowTabSwatch.BackgroundColor3 = getArrowColor()
		ArrowTabSwatch.ZIndex = 40
		ArrowTabSwatch.Parent = ArrowTargetBtn
		UIHelpers.addCorner(ArrowTabSwatch, UDim.new(1, 0))
		UIHelpers.addStroke(ArrowTabSwatch, Color3.new(1, 1, 1), 1, 0.45)

		local ArrowTabLbl = Instance.new("TextLabel")
		ArrowTabLbl.Size = UDim2.new(1, -24, 1, 0)
		ArrowTabLbl.Position = UDim2.fromOffset(22, 0)
		ArrowTabLbl.BackgroundTransparency = 1
		ArrowTabLbl.Font = Enum.Font.GothamBold
		ArrowTabLbl.Text = "ARROW"
		ArrowTabLbl.TextSize = 10
		ArrowTabLbl.TextColor3 = Theme.TextPrimary
		ArrowTabLbl.ZIndex = 40
		ArrowTabLbl.Parent = ArrowTargetBtn

		local BoxTargetBtn = Instance.new("TextButton")
		BoxTargetBtn.Size = UDim2.new(0.5, 0, 1, 0)
		BoxTargetBtn.Position = UDim2.new(0.5, 0, 0, 0)
		BoxTargetBtn.BackgroundTransparency = 1
		BoxTargetBtn.Text = ""
		BoxTargetBtn.AutoButtonColor = false
		BoxTargetBtn.ZIndex = 39
		BoxTargetBtn.Parent = TargetTrack

		local BoxTabSwatch = Instance.new("Frame")
		BoxTabSwatch.AnchorPoint = Vector2.new(0, 0.5)
		BoxTabSwatch.Position = UDim2.new(0, 12, 0.5, 0)
		BoxTabSwatch.Size = UDim2.fromOffset(10, 10)
		BoxTabSwatch.BackgroundColor3 = getBoxColor()
		BoxTabSwatch.ZIndex = 40
		BoxTabSwatch.Parent = BoxTargetBtn
		UIHelpers.addCorner(BoxTabSwatch, UDim.new(0, 3))
		UIHelpers.addStroke(BoxTabSwatch, Color3.new(1, 1, 1), 1, 0.45)

		local BoxTabLbl = Instance.new("TextLabel")
		BoxTabLbl.Size = UDim2.new(1, -24, 1, 0)
		BoxTabLbl.Position = UDim2.fromOffset(22, 0)
		BoxTabLbl.BackgroundTransparency = 1
		BoxTabLbl.Font = Enum.Font.GothamBold
		BoxTabLbl.Text = "BOXES"
		BoxTabLbl.TextSize = 10
		BoxTabLbl.TextColor3 = Theme.TextMuted
		BoxTabLbl.ZIndex = 40
		BoxTabLbl.Parent = BoxTargetBtn

		local ColorHeaderRow = Instance.new("Frame")
		ColorHeaderRow.Size = UDim2.new(1, 0, 0, 22)
		ColorHeaderRow.BackgroundTransparency = 1
		ColorHeaderRow.LayoutOrder = 3
		ColorHeaderRow.ZIndex = 37
		ColorHeaderRow.Parent = AppearanceCard

		local ColorTitleLbl = Instance.new("TextLabel")
		ColorTitleLbl.Size = UDim2.new(0.55, 0, 1, 0)
		ColorTitleLbl.BackgroundTransparency = 1
		ColorTitleLbl.Font = Enum.Font.GothamBold
		ColorTitleLbl.Text = "ARROW COLOUR"
		ColorTitleLbl.TextSize = 11
		ColorTitleLbl.TextColor3 = Theme.TextPrimary
		ColorTitleLbl.TextXAlignment = Enum.TextXAlignment.Left
		ColorTitleLbl.ZIndex = 38
		ColorTitleLbl.Parent = ColorHeaderRow

		local ColorHexLbl = Instance.new("TextLabel")
		ColorHexLbl.AnchorPoint = Vector2.new(1, 0.5)
		ColorHexLbl.Position = UDim2.new(1, -34, 0.5, 0)
		ColorHexLbl.Size = UDim2.fromOffset(72, 18)
		ColorHexLbl.BackgroundTransparency = 1
		ColorHexLbl.Font = Enum.Font.Code
		ColorHexLbl.Text = "#A81228"
		ColorHexLbl.TextSize = 11
		ColorHexLbl.TextColor3 = Theme.Champagne
		ColorHexLbl.TextXAlignment = Enum.TextXAlignment.Right
		ColorHexLbl.ZIndex = 38
		ColorHexLbl.Parent = ColorHeaderRow

		local ColorPreviewSwatch = Instance.new("Frame")
		ColorPreviewSwatch.AnchorPoint = Vector2.new(1, 0.5)
		ColorPreviewSwatch.Position = UDim2.new(1, 0, 0.5, 0)
		ColorPreviewSwatch.Size = UDim2.fromOffset(26, 18)
		ColorPreviewSwatch.BackgroundColor3 = getArrowColor()
		ColorPreviewSwatch.ZIndex = 38
		ColorPreviewSwatch.Parent = ColorHeaderRow
		UIHelpers.addCorner(ColorPreviewSwatch, UDim.new(0, 6))
		UIHelpers.addStroke(ColorPreviewSwatch, Theme.TextPrimary, 1, 0.65)

		local SVBox = Instance.new("Frame")
		SVBox.Name = "SaturationBrightnessBox"
		SVBox.Size = UDim2.new(1, 0, 0, 114)
		SVBox.BackgroundColor3 = Color3.fromHSV(Config.arrowHue, 1, 1)
		SVBox.ClipsDescendants = true
		SVBox.Active = true
		SVBox.LayoutOrder = 4
		SVBox.ZIndex = 37
		SVBox.Parent = AppearanceCard
		UIHelpers.addCorner(SVBox, UDim.new(0, 10))
		UIHelpers.addStroke(SVBox, Theme.BorderMuted, 1, 0.2)

		do
			local SatOverlay = Instance.new("Frame")
			SatOverlay.Size = UDim2.fromScale(1, 1)
			SatOverlay.BackgroundColor3 = Color3.new(1, 1, 1)
			SatOverlay.BorderSizePixel = 0
			SatOverlay.ZIndex = 38
			SatOverlay.Parent = SVBox
			local satGrad = Instance.new("UIGradient")
			satGrad.Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 0),
				NumberSequenceKeypoint.new(1, 1),
			})
			satGrad.Rotation = 0
			satGrad.Parent = SatOverlay

			local ValOverlay = Instance.new("Frame")
			ValOverlay.Size = UDim2.fromScale(1, 1)
			ValOverlay.BackgroundColor3 = Color3.new(0, 0, 0)
			ValOverlay.BorderSizePixel = 0
			ValOverlay.ZIndex = 39
			ValOverlay.Parent = SVBox
			local valGrad = Instance.new("UIGradient")
			valGrad.Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 1),
				NumberSequenceKeypoint.new(1, 0),
			})
			valGrad.Rotation = 90
			valGrad.Parent = ValOverlay
		end

		local SVCursor = Instance.new("Frame")
		SVCursor.Name = "SVCursor"
		SVCursor.AnchorPoint = Vector2.new(0.5, 0.5)
		SVCursor.Position = UDim2.fromScale(Config.arrowSat, 1 - Config.arrowVal)
		SVCursor.Size = UDim2.fromOffset(14, 14)
		SVCursor.BackgroundColor3 = getArrowColor()
		SVCursor.ZIndex = 41
		SVCursor.Parent = SVBox
		UIHelpers.addCorner(SVCursor, UDim.new(1, 0))
		UIHelpers.addStroke(SVCursor, Color3.new(1, 1, 1), 2, 0)

		local HueRow = Instance.new("Frame")
		HueRow.Size = UDim2.new(1, 0, 0, 28)
		HueRow.BackgroundTransparency = 1
		HueRow.LayoutOrder = 5
		HueRow.ZIndex = 37
		HueRow.Parent = AppearanceCard

		do
			local HueLabel = Instance.new("TextLabel")
			HueLabel.Size = UDim2.new(0.5, 0, 0, 12)
			HueLabel.BackgroundTransparency = 1
			HueLabel.Font = Enum.Font.GothamMedium
			HueLabel.Text = "HUE"
			HueLabel.TextSize = 10
			HueLabel.TextColor3 = Theme.TextMuted
			HueLabel.TextXAlignment = Enum.TextXAlignment.Left
			HueLabel.ZIndex = 38
			HueLabel.Parent = HueRow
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

		local HueTrack = Instance.new("Frame")
		HueTrack.Name = "HueTrack"
		HueTrack.Position = UDim2.fromOffset(0, 16)
		HueTrack.Size = UDim2.new(1, 0, 0, 12)
		HueTrack.BackgroundColor3 = Color3.new(1, 1, 1)
		HueTrack.Active = true
		HueTrack.ZIndex = 38
		HueTrack.Parent = HueRow
		UIHelpers.addCorner(HueTrack, UDim.new(1, 0))
		UIHelpers.addStroke(HueTrack, Theme.BorderMuted, 1, 0.35)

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
		HueThumb.Size = UDim2.fromOffset(16, 16)
		HueThumb.BackgroundColor3 = Color3.fromHSV(Config.arrowHue, 1, 1)
		HueThumb.ZIndex = 40
		HueThumb.Parent = HueTrack
		UIHelpers.addCorner(HueThumb, UDim.new(1, 0))
		UIHelpers.addStroke(HueThumb, Color3.new(1, 1, 1), 2, 0)

		local TransRow = Instance.new("Frame")
		TransRow.Size = UDim2.new(1, 0, 0, 32)
		TransRow.BackgroundTransparency = 1
		TransRow.LayoutOrder = 6
		TransRow.ZIndex = 37
		TransRow.Parent = AppearanceCard

		local TransLabel = Instance.new("TextLabel")
		TransLabel.Size = UDim2.new(0.65, 0, 0, 14)
		TransLabel.BackgroundTransparency = 1
		TransLabel.Font = Enum.Font.GothamBold
		TransLabel.Text = "ARROW TRANSPARENCY"
		TransLabel.TextSize = 11
		TransLabel.TextColor3 = Theme.TextPrimary
		TransLabel.TextXAlignment = Enum.TextXAlignment.Left
		TransLabel.ZIndex = 38
		TransLabel.Parent = TransRow

		local TransValueLbl = Instance.new("TextLabel")
		TransValueLbl.AnchorPoint = Vector2.new(1, 0)
		TransValueLbl.Position = UDim2.fromScale(1, 0)
		TransValueLbl.Size = UDim2.new(0.35, 0, 0, 14)
		TransValueLbl.BackgroundTransparency = 1
		TransValueLbl.Font = Enum.Font.Code
		TransValueLbl.Text = string.format("%d%%", math.round(Config.arrowTransparency * 100))
		TransValueLbl.TextSize = 11
		TransValueLbl.TextColor3 = Theme.Champagne
		TransValueLbl.TextXAlignment = Enum.TextXAlignment.Right
		TransValueLbl.ZIndex = 38
		TransValueLbl.Parent = TransRow

		local TransTrack = Instance.new("Frame")
		TransTrack.Position = UDim2.fromOffset(0, 19)
		TransTrack.Size = UDim2.new(1, 0, 0, 10)
		TransTrack.BackgroundColor3 = Theme.AmoledBlack
		TransTrack.Active = true
		TransTrack.ZIndex = 38
		TransTrack.Parent = TransRow
		UIHelpers.addCorner(TransTrack, UDim.new(1, 0))
		UIHelpers.addStroke(TransTrack, Theme.BorderMuted, 1, 0.25)

		local TransFill = Instance.new("Frame")
		TransFill.Size = UDim2.new(Config.arrowTransparency, 0, 1, 0)
		TransFill.BackgroundColor3 = Color3.new(1, 1, 1)
		TransFill.BorderSizePixel = 0
		TransFill.ZIndex = 39
		TransFill.Parent = TransTrack
		UIHelpers.addCorner(TransFill, UDim.new(1, 0))
		UIHelpers.addMaroonGradient(TransFill, 0)

		local TransThumb = Instance.new("Frame")
		TransThumb.AnchorPoint = Vector2.new(0.5, 0.5)
		TransThumb.Position = UDim2.new(Config.arrowTransparency, 0, 0.5, 0)
		TransThumb.Size = UDim2.fromOffset(16, 16)
		TransThumb.BackgroundColor3 = Theme.TextPrimary
		TransThumb.ZIndex = 40
		TransThumb.Parent = TransTrack
		UIHelpers.addCorner(TransThumb, UDim.new(1, 0))
		UIHelpers.addStroke(TransThumb, Theme.BloodRed, 2, 0)

		-- Matching Target Sub-Setting (Arrow Weight OR Box Fill Style)
		local ModeSection = Instance.new("Frame")
		ModeSection.Size = UDim2.new(1, 0, 0, 46)
		ModeSection.BackgroundTransparency = 1
		ModeSection.LayoutOrder = 7
		ModeSection.ZIndex = 37
		ModeSection.Parent = AppearanceCard

		local ModeTitleLbl = Instance.new("TextLabel")
		ModeTitleLbl.Size = UDim2.new(1, 0, 0, 14)
		ModeTitleLbl.BackgroundTransparency = 1
		ModeTitleLbl.Font = Enum.Font.GothamBold
		ModeTitleLbl.Text = "ARROW WEIGHT"
		ModeTitleLbl.TextSize = 10
		ModeTitleLbl.TextColor3 = Theme.TextMuted
		ModeTitleLbl.TextXAlignment = Enum.TextXAlignment.Left
		ModeTitleLbl.ZIndex = 38
		ModeTitleLbl.Parent = ModeSection

		local ModeTrack = Instance.new("Frame")
		ModeTrack.Position = UDim2.fromOffset(0, 18)
		ModeTrack.Size = UDim2.new(1, 0, 0, 28)
		ModeTrack.BackgroundColor3 = Theme.AmoledBlack
		ModeTrack.ZIndex = 37
		ModeTrack.Parent = ModeSection
		UIHelpers.addCorner(ModeTrack, UDim.new(0, 9))
		UIHelpers.addStroke(ModeTrack, Theme.BorderMuted, 1, 0.25)

		local ModePill = Instance.new("Frame")
		ModePill.Size = UDim2.new(1 / 3, -4, 1, -4)
		ModePill.Position = UDim2.new(0, 2, 0, 2)
		ModePill.BackgroundColor3 = Color3.new(1, 1, 1)
		ModePill.BorderSizePixel = 0
		ModePill.ZIndex = 38
		ModePill.Parent = ModeTrack
		UIHelpers.addCorner(ModePill, UDim.new(0, 7))
		UIHelpers.addMaroonGradient(ModePill, 15)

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
			ModeBtns[i] = b
		end

		local function getTargetValues()
			if activeTarget == "boxes" then
				return Config.boxHue, Config.boxSat, Config.boxVal, Config.boxTransparency, getBoxColor()
			end
			return Config.arrowHue, Config.arrowSat, Config.arrowVal, Config.arrowTransparency, getArrowColor()
		end

		local function refreshAppearanceUI(instant)
			local h, s, v, t, activeCol = getTargetValues()
			local pureHue = Color3.fromHSV(h, 1, 1)

			ArrowTabSwatch.BackgroundColor3 = getArrowColor()
			BoxTabSwatch.BackgroundColor3 = getBoxColor()

			ColorTitleLbl.Text = activeTarget == "boxes" and "BOXES COLOUR" or "ARROW COLOUR"
			TransLabel.Text = activeTarget == "boxes" and "BOXES TRANSPARENCY" or "ARROW TRANSPARENCY"
			ModeTitleLbl.Text = activeTarget == "boxes" and "BOX FILL STYLE" or "ARROW WEIGHT"

			SVBox.BackgroundColor3 = pureHue
			HueThumb.BackgroundColor3 = pureHue
			SVCursor.BackgroundColor3 = activeCol
			ColorPreviewSwatch.BackgroundColor3 = activeCol

			ColorHexLbl.Text = string.format("#%02X%02X%02X", math.round(activeCol.R * 255), math.round(activeCol.G * 255), math.round(activeCol.B * 255))
			HueAngleLbl.Text = string.format("%d°", math.round(h * 360))
			TransValueLbl.Text = string.format("%d%%", math.round(t * 100))

			local modes = activeTarget == "boxes" and BOX_MODES or ARROW_MODES
			local curMode = activeTarget == "boxes" and Config.boxStyle or Config.arrowWeight
			local modeIdx = 2
			for idx, mName in ipairs(modes) do
				ModeBtns[idx].Text = mName:upper()
				local sel = (mName == curMode)
				if sel then
					modeIdx = idx
				end
				if instant then
					ModeBtns[idx].TextColor3 = sel and Theme.TextPrimary or Theme.TextMuted
				else
					UIHelpers.tween(ModeBtns[idx], Tweens.QUART_FAST, {
						TextColor3 = sel and Theme.TextPrimary or Theme.TextMuted,
					})
				end
			end

			local targetPos = activeTarget == "boxes" and UDim2.new(0.5, 2, 0, 2) or UDim2.new(0, 2, 0, 2)
			local modePos = UDim2.new((modeIdx - 1) / 3, 2, 0, 2)
			local svPos = UDim2.fromScale(s, 1 - v)
			local huePos = UDim2.new(h, 0, 0.5, 0)
			local fillSize = UDim2.new(t, 0, 1, 0)
			local thumbPos = UDim2.new(t, 0, 0.5, 0)

			if instant then
				TargetHighlight.Position = targetPos
				ArrowTabLbl.TextColor3 = activeTarget == "arrow" and Theme.TextPrimary or Theme.TextMuted
				BoxTabLbl.TextColor3 = activeTarget == "boxes" and Theme.TextPrimary or Theme.TextMuted
				ModePill.Position = modePos
				SVCursor.Position = svPos
				HueThumb.Position = huePos
				TransFill.Size = fillSize
				TransThumb.Position = thumbPos
			else
				UIHelpers.tween(TargetHighlight, Tweens.QUINT_FAST, { Position = targetPos })
				UIHelpers.tween(ArrowTabLbl, Tweens.QUART_FAST, { TextColor3 = activeTarget == "arrow" and Theme.TextPrimary or Theme.TextMuted })
				UIHelpers.tween(BoxTabLbl, Tweens.QUART_FAST, { TextColor3 = activeTarget == "boxes" and Theme.TextPrimary or Theme.TextMuted })
				UIHelpers.tween(ModePill, Tweens.QUINT_FAST, { Position = modePos })
				UIHelpers.tween(SVCursor, Tweens.QUART_FAST, { Position = svPos })
				UIHelpers.tween(HueThumb, Tweens.QUART_FAST, { Position = huePos })
				UIHelpers.tween(TransFill, Tweens.QUART_FAST, { Size = fillSize })
				UIHelpers.tween(TransThumb, Tweens.QUART_FAST, { Position = thumbPos })
			end
		end

		refreshAppearanceUI(true)

		trackConnection(ArrowTargetBtn.MouseButton1Click:Connect(function()
			if activeTarget ~= "arrow" then
				activeTarget = "arrow"
				refreshAppearanceUI(false)
			end
		end))

		trackConnection(BoxTargetBtn.MouseButton1Click:Connect(function()
			if activeTarget ~= "boxes" then
				activeTarget = "boxes"
				refreshAppearanceUI(false)
			end
		end))

		for idx, btn in ipairs(ModeBtns) do
			trackConnection(btn.MouseButton1Click:Connect(function()
				if activeTarget == "boxes" then
					Config.boxStyle = BOX_MODES[idx]
				else
					Config.arrowWeight = ARROW_MODES[idx]
				end
				refreshAppearanceUI(false)
				Runtime.onSettingsVisualChanged()
				scheduleAutoSave()
			end))
		end

		local function updateSVFromPointer(pos)
			local absPos = SVBox.AbsolutePosition
			local absSize = SVBox.AbsoluteSize
			if absSize.X <= 0 or absSize.Y <= 0 then
				return
			end
			local ns = math.clamp((pos.X - absPos.X) / absSize.X, 0, 1)
			local nv = 1 - math.clamp((pos.Y - absPos.Y) / absSize.Y, 0, 1)
			if activeTarget == "boxes" then
				Config.boxSat = ns
				Config.boxVal = nv
			else
				Config.arrowSat = ns
				Config.arrowVal = nv
			end
			refreshAppearanceUI(false)
			Runtime.onSettingsVisualChanged()
			scheduleAutoSave()
		end

		UIHelpers.bindPointerDrag(SVBox, function(pos)
			ScrollBody.ScrollingEnabled = false
			UIHelpers.tween(SVCursor, Tweens.QUART_FAST, { Size = UDim2.fromOffset(18, 18) })
			updateSVFromPointer(pos)
		end, updateSVFromPointer, function()
			ScrollBody.ScrollingEnabled = true
			UIHelpers.tween(SVCursor, Tweens.QUART_FAST, { Size = UDim2.fromOffset(14, 14) })
			scheduleAutoSave()
		end)

		local function updateHueFromPointer(pos)
			local absPos = HueTrack.AbsolutePosition
			local absSize = HueTrack.AbsoluteSize
			if absSize.X <= 0 then
				return
			end
			local nh = math.clamp((pos.X - absPos.X) / absSize.X, 0, 1)
			if activeTarget == "boxes" then
				Config.boxHue = nh
			else
				Config.arrowHue = nh
			end
			refreshAppearanceUI(false)
			Runtime.onSettingsVisualChanged()
			scheduleAutoSave()
		end

		UIHelpers.bindPointerDrag(HueTrack, function(pos)
			ScrollBody.ScrollingEnabled = false
			UIHelpers.tween(HueThumb, Tweens.QUART_FAST, { Size = UDim2.fromOffset(19, 19) })
			updateHueFromPointer(pos)
		end, updateHueFromPointer, function()
			ScrollBody.ScrollingEnabled = true
			UIHelpers.tween(HueThumb, Tweens.QUART_FAST, { Size = UDim2.fromOffset(16, 16) })
			scheduleAutoSave()
		end)

		local function updateTransFromPointer(pos)
			local absPos = TransTrack.AbsolutePosition
			local absSize = TransTrack.AbsoluteSize
			if absSize.X <= 0 then
				return
			end
			local nt = math.clamp((pos.X - absPos.X) / absSize.X, 0, 1)
			if activeTarget == "boxes" then
				Config.boxTransparency = nt
			else
				Config.arrowTransparency = nt
			end
			refreshAppearanceUI(false)
			Runtime.onSettingsVisualChanged()
			scheduleAutoSave()
		end

		UIHelpers.bindPointerDrag(TransTrack, function(pos)
			ScrollBody.ScrollingEnabled = false
			UIHelpers.tween(TransThumb, Tweens.QUART_FAST, { Size = UDim2.fromOffset(19, 19) })
			updateTransFromPointer(pos)
		end, updateTransFromPointer, function()
			ScrollBody.ScrollingEnabled = true
			UIHelpers.tween(TransThumb, Tweens.QUART_FAST, { Size = UDim2.fromOffset(16, 16) })
			scheduleAutoSave()
		end)
	end

	buildAppearanceCard()

	-- Card 4: Auto-Save Settings
	do
		local PersistenceCard = createCard("STORAGE")
		local saveSub = HasFileSystem
			and "Automatically saves & restores preferences"
			or "File API unavailable — session-only memory"

		createCheckboxRow(PersistenceCard, 2, "AUTO SAVE SETTINGS", saveSub, Config.autoSave, function(enabled)
			Config.autoSave = enabled
			saveSettingsImmediate()
		end)
	end

	-- Dynamic Island Expand / Collapse Morph Logic (smooth Matte Veil crossfade eliminates snap)
	local isIslandExpanded = false
	local morphGeneration = 0

	local function setIslandExpanded(expand)
		if isIslandExpanded == expand then
			return
		end
		isIslandExpanded = expand
		morphGeneration += 1
		local myGen = morphGeneration

		if expand then
			CollapsedHitbox.Active = false
			UIHelpers.tween(CollapsedLabel, Tweens.QUART_FAST, { TextTransparency = 1 })
			UIHelpers.tween(CollapsedHoverFill, Tweens.QUART_FAST, { BackgroundTransparency = 1 })

			ExpandedPanel.Visible = true
			ExpandedScale.Scale = 0.88
			MorphVeil.Visible = true
			MorphVeil.BackgroundTransparency = 0.08

			local targetSize = getExpandedSize()
			UIHelpers.tween(Island, Tweens.QUINT_OUT, { Size = targetSize })
			UIHelpers.tween(IslandCorner, Tweens.QUINT_OUT, { CornerRadius = EXPANDED_RADIUS })
			UIHelpers.tween(IslandStroke, Tweens.QUART_OUT, { Transparency = 0.1 })
			UIHelpers.tween(ExpandedScale, Tweens.QUINT_OUT, { Scale = 1 })
			UIHelpers.tween(MorphVeil, Tweens.QUART_OUT, { BackgroundTransparency = 1 })

			task.delay(0.24, function()
				if not Runtime.IsDestroyed and morphGeneration == myGen and isIslandExpanded then
					CollapsedHitbox.Visible = false
					MorphVeil.Visible = false
				end
			end)
		else
			CollapsedHitbox.Visible = true
			CollapsedHitbox.Active = true
			CollapsedLabel.TextTransparency = 1

			MorphVeil.Visible = true
			MorphVeil.BackgroundTransparency = 0.92
			UIHelpers.tween(MorphVeil, TweenInfo.new(0.15, Enum.EasingStyle.Quart, Enum.EasingDirection.Out), {
				BackgroundTransparency = 0,
			})
			UIHelpers.tween(ExpandedScale, Tweens.QUART_OUT, { Scale = 0.86 })
			UIHelpers.tween(Island, Tweens.QUINT_OUT, { Size = COLLAPSED_SIZE })
			UIHelpers.tween(IslandCorner, Tweens.QUINT_OUT, { CornerRadius = COLLAPSED_RADIUS })
			UIHelpers.tween(IslandStroke, Tweens.QUART_OUT, { Transparency = 0.18 })

			task.delay(0.15, function()
				if not Runtime.IsDestroyed and morphGeneration == myGen and not isIslandExpanded then
					ExpandedPanel.Visible = false
					MorphVeil.Visible = false
					UIHelpers.tween(CollapsedLabel, Tweens.QUART_OUT, { TextTransparency = 0 })
				end
			end)
		end
	end

	trackConnection(CollapsedHitbox.MouseButton1Click:Connect(function()
		setIslandExpanded(true)
	end))
	trackConnection(CollapsedHitbox.MouseEnter:Connect(function()
		if not isIslandExpanded then
			UIHelpers.tween(CollapsedHoverFill, Tweens.QUART_FAST, { BackgroundTransparency = 0.72 })
			UIHelpers.tween(Island, Tweens.QUART_FAST, { Size = UDim2.fromOffset(132, 36) })
		end
	end))
	trackConnection(CollapsedHitbox.MouseLeave:Connect(function()
		if not isIslandExpanded then
			UIHelpers.tween(CollapsedHoverFill, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
			UIHelpers.tween(Island, Tweens.QUART_FAST, { Size = COLLAPSED_SIZE })
		end
	end))

	trackConnection(CollapseBtn.MouseButton1Click:Connect(function()
		setIslandExpanded(false)
	end))
	trackConnection(CollapseBtn.MouseEnter:Connect(function()
		UIHelpers.tween(CollapseBtn, Tweens.QUART_FAST, { BackgroundColor3 = Theme.MaroonDark })
	end))
	trackConnection(CollapseBtn.MouseLeave:Connect(function()
		UIHelpers.tween(CollapseBtn, Tweens.QUART_FAST, { BackgroundColor3 = Theme.Surface })
	end))

	if workspace.CurrentCamera then
		trackConnection(workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
			if isIslandExpanded then
				UIHelpers.tween(Island, Tweens.QUART_OUT, { Size = getExpandedSize() })
			end
		end))
	end
end

buildDynamicIsland()

--// ============================================================================
--// [4] FLOATING MOVE HELPER STATUS PANEL (MOVABLE, TOUCH & MOUSE)
--// ============================================================================

local function buildFloatingPanel()
	local FLOAT_WIDTH = 164
	local FLOAT_HEIGHT = 66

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
	FloatingPanel.BackgroundTransparency = 0.06
	FloatingPanel.Active = true
	FloatingPanel.Visible = Config.moveHelperGui
	FloatingPanel.ZIndex = 20
	FloatingPanel.Parent = ScreenGui
	UIHelpers.addCorner(FloatingPanel, UDim.new(0, 14))
	local FloatingStroke = UIHelpers.addStroke(FloatingPanel, Theme.Border, 1, 0.15)
	UIHelpers.addMaroonGradient(FloatingStroke, 25)

	local FloatingScale = Instance.new("UIScale")
	FloatingScale.Scale = Config.moveHelperGui and 1 or 0.9
	FloatingScale.Parent = FloatingPanel

	local FloatHeader = Instance.new("Frame")
	FloatHeader.Size = UDim2.new(1, 0, 0, 22)
	FloatHeader.BackgroundColor3 = Theme.Surface
	FloatHeader.BackgroundTransparency = 0.35
	FloatHeader.BorderSizePixel = 0
	FloatHeader.ZIndex = 21
	FloatHeader.Parent = FloatingPanel
	UIHelpers.addCorner(FloatHeader, UDim.new(0, 14))

	local FloatHeaderMask = Instance.new("Frame")
	FloatHeaderMask.Size = UDim2.new(1, 0, 0, 8)
	FloatHeaderMask.Position = UDim2.new(0, 0, 1, -8)
	FloatHeaderMask.BackgroundColor3 = Theme.Surface
	FloatHeaderMask.BackgroundTransparency = 0.35
	FloatHeaderMask.BorderSizePixel = 0
	FloatHeaderMask.ZIndex = 21
	FloatHeaderMask.Parent = FloatHeader

	local FloatHeaderRow = Instance.new("Frame")
	FloatHeaderRow.Size = UDim2.fromScale(1, 1)
	FloatHeaderRow.BackgroundTransparency = 1
	FloatHeaderRow.ZIndex = 22
	FloatHeaderRow.Parent = FloatHeader

	local FloatHeaderLayout = Instance.new("UIListLayout")
	FloatHeaderLayout.FillDirection = Enum.FillDirection.Horizontal
	FloatHeaderLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	FloatHeaderLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	FloatHeaderLayout.Padding = UDim.new(0, 5)
	FloatHeaderLayout.SortOrder = Enum.SortOrder.LayoutOrder
	FloatHeaderLayout.Parent = FloatHeaderRow

	local FloatAccentDot = Instance.new("Frame")
	FloatAccentDot.LayoutOrder = 0
	FloatAccentDot.Size = UDim2.fromOffset(4, 4)
	FloatAccentDot.BackgroundColor3 = Theme.Champagne
	FloatAccentDot.BorderSizePixel = 0
	FloatAccentDot.ZIndex = 22
	FloatAccentDot.Parent = FloatHeaderRow
	UIHelpers.addCorner(FloatAccentDot, UDim.new(1, 0))

	local FloatBrand = Instance.new("TextLabel")
	FloatBrand.LayoutOrder = 1
	FloatBrand.AutomaticSize = Enum.AutomaticSize.X
	FloatBrand.Size = UDim2.fromOffset(0, 22)
	FloatBrand.BackgroundTransparency = 1
	FloatBrand.Font = Enum.Font.GothamBold
	FloatBrand.Text = "MOVE HELPER"
	FloatBrand.TextSize = 8
	FloatBrand.TextColor3 = Theme.TextMuted
	FloatBrand.TextXAlignment = Enum.TextXAlignment.Center
	FloatBrand.TextYAlignment = Enum.TextYAlignment.Center
	FloatBrand.ZIndex = 22
	FloatBrand.Parent = FloatHeaderRow

	local StateBadge = Instance.new("Frame")
	StateBadge.LayoutOrder = 2
	StateBadge.Size = UDim2.fromOffset(62, 15)
	StateBadge.BackgroundColor3 = Theme.SurfaceAlt
	StateBadge.ZIndex = 22
	StateBadge.Parent = FloatHeaderRow
	UIHelpers.addCorner(StateBadge, UDim.new(1, 0))
	local StateBadgeStroke = UIHelpers.addStroke(StateBadge, Theme.BorderMuted, 1, 0.3)

	local StateBadgeLabel = Instance.new("TextLabel")
	StateBadgeLabel.Size = UDim2.fromScale(1, 1)
	StateBadgeLabel.BackgroundTransparency = 1
	StateBadgeLabel.Font = Enum.Font.GothamBold
	StateBadgeLabel.Text = "START"
	StateBadgeLabel.TextSize = 8
	StateBadgeLabel.TextColor3 = Theme.TextPrimary
	StateBadgeLabel.TextXAlignment = Enum.TextXAlignment.Center
	StateBadgeLabel.TextYAlignment = Enum.TextYAlignment.Center
	StateBadgeLabel.ZIndex = 23
	StateBadgeLabel.Parent = StateBadge

	local FloatMainText = Instance.new("TextLabel")
	FloatMainText.Size = UDim2.new(1, -16, 0, 22)
	FloatMainText.Position = UDim2.fromOffset(8, 25)
	FloatMainText.BackgroundTransparency = 1
	FloatMainText.Font = Enum.Font.GothamBold
	FloatMainText.Text = "START"
	FloatMainText.TextSize = 16
	FloatMainText.TextColor3 = Theme.TextPrimary
	FloatMainText.TextXAlignment = Enum.TextXAlignment.Center
	FloatMainText.TextYAlignment = Enum.TextYAlignment.Center
	FloatMainText.ZIndex = 22
	FloatMainText.Parent = FloatingPanel

	local FloatSubText = Instance.new("TextLabel")
	FloatSubText.Size = UDim2.new(1, -16, 0, 14)
	FloatSubText.Position = UDim2.fromOffset(8, 47)
	FloatSubText.BackgroundTransparency = 1
	FloatSubText.Font = Enum.Font.GothamMedium
	FloatSubText.Text = "Join an online match"
	FloatSubText.TextSize = 10
	FloatSubText.TextColor3 = Theme.TextMuted
	FloatSubText.TextXAlignment = Enum.TextXAlignment.Center
	FloatSubText.TextYAlignment = Enum.TextYAlignment.Center
	FloatSubText.TextTruncate = Enum.TextTruncate.AtEnd
	FloatSubText.ZIndex = 22
	FloatSubText.Parent = FloatingPanel

	local dragStartPointer = nil
	local dragStartPanelPos = nil
	local isDraggingFloat = false

	UIHelpers.bindPointerDrag(FloatingPanel, function(pos)
		isDraggingFloat = true
		dragStartPointer = pos
		dragStartPanelPos = Vector2.new(floatTargetX, floatTargetY)
		UIHelpers.tween(FloatingStroke, Tweens.QUART_FAST, { Thickness = 1.6, Transparency = 0 })
	end, function(pos)
		if not isDraggingFloat or not dragStartPointer then
			return
		end
		local delta = pos - dragStartPointer
		floatTargetX, floatTargetY = clampFloatingOffsets(dragStartPanelPos.X + delta.X, dragStartPanelPos.Y + delta.Y)
	end, function()
		isDraggingFloat = false
		UIHelpers.tween(FloatingStroke, Tweens.QUART_OUT, { Thickness = 1, Transparency = 0.15 })
		Config.floatingPos = {
			xScale = 0,
			xOffset = math.round(floatTargetX),
			yScale = 0,
			yOffset = math.round(floatTargetY),
		}
		scheduleAutoSave()
	end)

	local viewportConn = nil
	local function bindCameraViewportListener()
		if viewportConn then
			viewportConn:Disconnect()
			viewportConn = nil
		end
		local cam = workspace.CurrentCamera
		if not cam then
			return
		end
		viewportConn = trackConnection(cam:GetPropertyChangedSignal("ViewportSize"):Connect(function()
			if Runtime.IsDestroyed then
				return
			end
			if not Config.floatingPos then
				local vp = UIHelpers.getViewportSize()
				floatTargetX, floatTargetY = clampFloatingOffsets(
					math.round((vp.X - FLOAT_WIDTH) * 0.5),
					math.round(vp.Y - FLOAT_HEIGHT - 18)
				)
			else
				floatTargetX, floatTargetY = clampFloatingOffsets(floatTargetX, floatTargetY)
			end
		end))
	end
	bindCameraViewportListener()
	trackConnection(workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindCameraViewportListener))

	trackConnection(RunService.RenderStepped:Connect(function(dt)
		if Runtime.IsDestroyed or not FloatingPanel.Visible then
			return
		end
		local dx = floatTargetX - floatCurrentX
		local dy = floatTargetY - floatCurrentY
		if math.abs(dx) > 0.15 or math.abs(dy) > 0.15 then
			local alpha = 1 - math.exp(-24 * math.clamp(dt, 0, 0.05))
			floatCurrentX += dx * alpha
			floatCurrentY += dy * alpha
			FloatingPanel.Position = UDim2.fromOffset(math.round(floatCurrentX), math.round(floatCurrentY))
		elseif floatCurrentX ~= floatTargetX or floatCurrentY ~= floatTargetY then
			floatCurrentX = floatTargetX
			floatCurrentY = floatTargetY
			FloatingPanel.Position = UDim2.fromOffset(math.round(floatCurrentX), math.round(floatCurrentY))
		end
	end))

	local floatVisGen = 0
	local function setFloatingPanelVisible(visible)
		floatVisGen += 1
		local myGen = floatVisGen
		if visible then
			FloatingPanel.Visible = true
			FloatingPanel.BackgroundTransparency = 0.45
			FloatingScale.Scale = 0.90
			UIHelpers.tween(FloatingPanel, Tweens.QUINT_FAST, { BackgroundTransparency = 0.06 })
			UIHelpers.tween(FloatingScale, Tweens.QUINT_OUT, { Scale = 1 })
			UIHelpers.tween(FloatingStroke, Tweens.QUINT_FAST, { Transparency = 0.15 })
			UIHelpers.tween(FloatHeader, Tweens.QUINT_FAST, { BackgroundTransparency = 0.35 })
			UIHelpers.tween(FloatHeaderMask, Tweens.QUINT_FAST, { BackgroundTransparency = 0.35 })
			UIHelpers.tween(FloatBrand, Tweens.QUINT_FAST, { TextTransparency = 0 })
			UIHelpers.tween(StateBadge, Tweens.QUINT_FAST, { BackgroundTransparency = 0 })
			UIHelpers.tween(StateBadgeStroke, Tweens.QUINT_FAST, { Transparency = 0.3 })
			UIHelpers.tween(StateBadgeLabel, Tweens.QUINT_FAST, { TextTransparency = 0 })
			UIHelpers.tween(FloatMainText, Tweens.QUINT_FAST, { TextTransparency = 0 })
			UIHelpers.tween(FloatSubText, Tweens.QUINT_FAST, { TextTransparency = 0 })
		else
			UIHelpers.tween(FloatingPanel, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
			UIHelpers.tween(FloatingScale, Tweens.QUART_FAST, { Scale = 0.90 })
			UIHelpers.tween(FloatingStroke, Tweens.QUART_FAST, { Transparency = 1 })
			UIHelpers.tween(FloatHeader, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
			UIHelpers.tween(FloatHeaderMask, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
			UIHelpers.tween(FloatBrand, Tweens.QUART_FAST, { TextTransparency = 1 })
			UIHelpers.tween(StateBadge, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
			UIHelpers.tween(StateBadgeStroke, Tweens.QUART_FAST, { Transparency = 1 })
			UIHelpers.tween(StateBadgeLabel, Tweens.QUART_FAST, { TextTransparency = 1 })
			UIHelpers.tween(FloatMainText, Tweens.QUART_FAST, { TextTransparency = 1 })
			UIHelpers.tween(FloatSubText, Tweens.QUART_FAST, { TextTransparency = 1 })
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
			UIHelpers.tween(StateBadge, Tweens.QUART_OUT, { BackgroundColor3 = Theme.MaroonDark })
			UIHelpers.tween(StateBadgeStroke, Tweens.QUART_OUT, { Color = Theme.BloodBright })
			UIHelpers.tween(FloatMainText, Tweens.QUART_OUT, { TextColor3 = Theme.TextPrimary })
		else
			UIHelpers.tween(StateBadge, Tweens.QUART_OUT, { BackgroundColor3 = Theme.SurfaceAlt })
			UIHelpers.tween(StateBadgeStroke, Tweens.QUART_OUT, { Color = Theme.BorderMuted })
			UIHelpers.tween(FloatMainText, Tweens.QUART_OUT, { TextColor3 = Theme.TextMuted })
		end
	end
end

buildFloatingPanel()

--// ============================================================================
--// [5] REWORKED CHESS ENGINE, SYNCHRONIZED CHEVRON ARROW & BOARD BOXES
--// ============================================================================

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
		cachedGridMatrix = nil,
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
		frame.BackgroundTransparency = 1
		frame.BorderSizePixel = 0
		frame.Visible = false
		frame.Active = false
		frame.Selectable = false
		frame.ZIndex = 10
		frame.Parent = BoardOverlayGui

		local corner = UIHelpers.addCorner(frame, UDim.new(0, 6))
		local stroke = UIHelpers.addStroke(frame, getBoxColor(), strokeThickness, 1)
		return {
			frame = frame,
			corner = corner,
			stroke = stroke,
		}
	end

	local FromBox2D = createSquareOverlay("FromSquareBox", 2.0)
	local ToBox2D   = createSquareOverlay("ToSquareBox", 2.6)

	-- Synchronized Sleek Chevron Arrow with origin anchor dot, halo-stroked shaft & fused apex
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

	local ArrowOriginDot = Instance.new("Frame")
	ArrowOriginDot.Name = "OriginDot"
	ArrowOriginDot.AnchorPoint = Vector2.new(0.5, 0.5)
	ArrowOriginDot.BackgroundColor3 = getArrowColor()
	ArrowOriginDot.BackgroundTransparency = 1
	ArrowOriginDot.BorderSizePixel = 0
	ArrowOriginDot.Active = false
	ArrowOriginDot.ZIndex = 16
	ArrowOriginDot.Parent = CustomArrowRoot
	UIHelpers.addCorner(ArrowOriginDot, UDim.new(1, 0))
	local ArrowOriginHalo = UIHelpers.addStroke(ArrowOriginDot, Theme.AmoledBlack, 1, 1)

	local ArrowShaft = Instance.new("Frame")
	ArrowShaft.Name = "Shaft"
	ArrowShaft.AnchorPoint = Vector2.new(0.5, 0.5)
	ArrowShaft.BackgroundColor3 = getArrowColor()
	ArrowShaft.BackgroundTransparency = 1
	ArrowShaft.BorderSizePixel = 0
	ArrowShaft.Active = false
	ArrowShaft.ZIndex = 15
	ArrowShaft.Parent = CustomArrowRoot
	UIHelpers.addCorner(ArrowShaft, UDim.new(1, 0))
	local ArrowShaftHalo = UIHelpers.addStroke(ArrowShaft, Theme.AmoledBlack, 1, 1)

	local ArrowTipLeft = Instance.new("Frame")
	ArrowTipLeft.Name = "TipWingLeft"
	ArrowTipLeft.AnchorPoint = Vector2.new(0.5, 0.5)
	ArrowTipLeft.BackgroundColor3 = getArrowColor()
	ArrowTipLeft.BackgroundTransparency = 1
	ArrowTipLeft.BorderSizePixel = 0
	ArrowTipLeft.Active = false
	ArrowTipLeft.ZIndex = 16
	ArrowTipLeft.Parent = CustomArrowRoot
	UIHelpers.addCorner(ArrowTipLeft, UDim.new(1, 0))
	local ArrowTipLeftHalo = UIHelpers.addStroke(ArrowTipLeft, Theme.AmoledBlack, 0.9, 1)

	local ArrowTipRight = Instance.new("Frame")
	ArrowTipRight.Name = "TipWingRight"
	ArrowTipRight.AnchorPoint = Vector2.new(0.5, 0.5)
	ArrowTipRight.BackgroundColor3 = getArrowColor()
	ArrowTipRight.BackgroundTransparency = 1
	ArrowTipRight.BorderSizePixel = 0
	ArrowTipRight.Active = false
	ArrowTipRight.ZIndex = 16
	ArrowTipRight.Parent = CustomArrowRoot
	UIHelpers.addCorner(ArrowTipRight, UDim.new(1, 0))
	local ArrowTipRightHalo = UIHelpers.addStroke(ArrowTipRight, Theme.AmoledBlack, 0.9, 1)

	local ArrowTipApex = Instance.new("Frame")
	ArrowTipApex.Name = "TipApex"
	ArrowTipApex.AnchorPoint = Vector2.new(0.5, 0.5)
	ArrowTipApex.BackgroundColor3 = getArrowColor()
	ArrowTipApex.BackgroundTransparency = 1
	ArrowTipApex.BorderSizePixel = 0
	ArrowTipApex.Active = false
	ArrowTipApex.ZIndex = 17
	ArrowTipApex.Parent = CustomArrowRoot
	UIHelpers.addCorner(ArrowTipApex, UDim.new(1, 0))

	local function getOverlayOrigin()
		if CalibrationOrigin and CalibrationOrigin.Parent then
			return CalibrationOrigin.AbsolutePosition
		end
		return Vector2.new(0, 0)
	end

	local function getGuiScreenPos(obj)
		local pos = obj.AbsolutePosition
		local ownerGui = obj:FindFirstAncestorWhichIsA("ScreenGui")
		if ownerGui and not ownerGui.IgnoreGuiInset then
			local guiAbs = ownerGui.AbsolutePosition
			if guiAbs.X == 0 and guiAbs.Y == 0 then
				local okInset, tl = pcall(function()
					return GuiService:GetGuiInset()
				end)
				if okInset and typeof(tl) == "Vector2" then
					return pos + tl
				end
			end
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
			local okA1, a1Idx = pcall(BoardHelper.algToIndex64, "a1")
			local okH8, h8Idx = pcall(BoardHelper.algToIndex64, "h8")
			if okA1 and okH8 and a1Idx ~= nil and h8Idx ~= nil and tbl[a1Idx] ~= nil and tbl[h8Idx] ~= nil and tbl[a1Idx] ~= tbl[h8Idx] then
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
		if Vis.cachedGridBoard == boardFrame and Vis.cachedGridSize == boardFrame.AbsoluteSize and Vis.cachedGridMatrix then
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
		local insetPx = math.clamp(math.floor(math.min(size.X, size.Y) * 0.04), 1, 3)
		boxData.frame.Position = UDim2.fromOffset(pos.X + insetPx, pos.Y + insetPx)
		boxData.frame.Size = UDim2.fromOffset(math.max(6, size.X - insetPx * 2), math.max(6, size.Y - insetPx * 2))
		boxData.corner.CornerRadius = UDim.new(0, math.clamp(math.floor(math.min(size.X, size.Y) * 0.14), 4, 10))
	end

	local function updateSleekArrowGeometry(fromPos, fromSize, toPos, toSize, withBoxes)
		local p1 = fromPos + fromSize * 0.5
		local p2 = toPos + toSize * 0.5
		local delta = p2 - p1
		local dist = delta.Magnitude
		if dist < 6 then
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
		local wingLength = math.clamp(math.floor(sqMin * 0.25 * (0.9 + 0.15 * weightScale)), 9, 17)
		local wingThickness = math.clamp(shaftThickness, 3, 9)

		local dir = delta.Unit
		local fromTrim = withBoxes and math.min(dist * 0.14, sqMin * 0.16) or 0
		local toTrim = (withBoxes and dist > sqMin * 0.9) and math.min(dist * 0.10, sqMin * 0.08) or 0
		local startPt = p1 + dir * fromTrim
		local tipPt = p2 - dir * toTrim

		local baseRad = math.atan2(delta.Y, delta.X)
		local baseDeg = math.deg(baseRad)

		local dotSize = math.clamp(math.round(shaftThickness * 1.45), 5, 13)
		ArrowOriginDot.Position = UDim2.fromOffset(startPt.X, startPt.Y)
		ArrowOriginDot.Size = UDim2.fromOffset(dotSize, dotSize)

		local shaftTip = tipPt - dir * (wingThickness * 0.65)
		local shaftVec = shaftTip - startPt
		local shaftLen = math.max(3, shaftVec:Dot(dir))
		local shaftCenter = startPt + dir * (shaftLen * 0.5)

		ArrowShaft.Position = UDim2.fromOffset(shaftCenter.X, shaftCenter.Y)
		ArrowShaft.Size = UDim2.fromOffset(shaftLen, shaftThickness)
		ArrowShaft.Rotation = baseDeg

		local wingOffset = wingLength * 0.5 - wingThickness * 0.28
		local leftBackRad = baseRad + math.pi - math.rad(34)
		local rightBackRad = baseRad + math.pi + math.rad(34)

		local leftCenter = tipPt + Vector2.new(math.cos(leftBackRad), math.sin(leftBackRad)) * wingOffset
		local rightCenter = tipPt + Vector2.new(math.cos(rightBackRad), math.sin(rightBackRad)) * wingOffset

		ArrowTipLeft.Position = UDim2.fromOffset(leftCenter.X, leftCenter.Y)
		ArrowTipLeft.Size = UDim2.fromOffset(wingLength, wingThickness)
		ArrowTipLeft.Rotation = math.deg(leftBackRad)

		ArrowTipRight.Position = UDim2.fromOffset(rightCenter.X, rightCenter.Y)
		ArrowTipRight.Size = UDim2.fromOffset(wingLength, wingThickness)
		ArrowTipRight.Rotation = math.deg(rightBackRad)

		ArrowTipApex.Position = UDim2.fromOffset(tipPt.X, tipPt.Y)
		ArrowTipApex.Size = UDim2.fromOffset(wingThickness, wingThickness)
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
			UIHelpers.tween(FromBox2D.frame, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
			UIHelpers.tween(FromBox2D.stroke, Tweens.QUART_FAST, { Transparency = 1 })
		end
		if ToBox2D.frame.Visible then
			UIHelpers.tween(ToBox2D.frame, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
			UIHelpers.tween(ToBox2D.stroke, Tweens.QUART_FAST, { Transparency = 1 })
		end
		if CustomArrowRoot.Visible then
			UIHelpers.tween(ArrowOriginDot, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
			UIHelpers.tween(ArrowOriginHalo, Tweens.QUART_FAST, { Transparency = 1 })
			UIHelpers.tween(ArrowShaft, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
			UIHelpers.tween(ArrowShaftHalo, Tweens.QUART_FAST, { Transparency = 1 })
			UIHelpers.tween(ArrowTipLeft, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
			UIHelpers.tween(ArrowTipLeftHalo, Tweens.QUART_FAST, { Transparency = 1 })
			UIHelpers.tween(ArrowTipRight, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
			UIHelpers.tween(ArrowTipRightHalo, Tweens.QUART_FAST, { Transparency = 1 })
			UIHelpers.tween(ArrowTipApex, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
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
		clearNativeArrow()
		clearCustomVisuals()
		Vis.activeFromAlg = nil
		Vis.activeToAlg = nil
		Vis.activeFromIdx = nil
		Vis.activeToIdx = nil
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

	local function renderMoveIndicator(fromAlg, toAlg, fromIdx, toIdx, flipped)
		if not Config.moveHelper or not fromAlg or not toAlg or not fromIdx or not toIdx then
			clearAllIndicators()
			return
		end

		Vis.activeFromAlg = fromAlg
		Vis.activeToAlg = toAlg
		Vis.activeFromIdx = fromIdx
		Vis.activeToIdx = toIdx
		Vis.activeBoardFlipped = flipped

		local arrowColor = getArrowColor()
		local arrowAlpha = math.clamp(Config.arrowTransparency, 0, 1)
		local boxColor   = getBoxColor()
		local boxAlpha   = math.clamp(Config.boxTransparency, 0, 1)
		local style      = Config.indicatorStyle

		local wantArrow = (style == "Arrow" or style == "Both")
		local wantBoxes = (style == "Boxes" or style == "Both")

		local fromPos, fromSize = getSquareScreenRect(fromAlg, flipped)
		local toPos, toSize = getSquareScreenRect(toAlg, flipped)
		local has2DRects = (fromPos ~= nil and fromSize ~= nil and toPos ~= nil and toSize ~= nil)

		Vis.visualFadeToken += 1

		if wantArrow then
			if has2DRects then
				-- Synchronized 2D SleekChevronArrow guarantees exact alignment & layering with FromBox2D/ToBox2D
				clearNativeArrow()
				Vis.customArrowActive = true
				updateSleekArrowGeometry(fromPos, fromSize, toPos, toSize, wantBoxes)

				ArrowOriginDot.BackgroundColor3 = arrowColor
				ArrowShaft.BackgroundColor3 = arrowColor
				ArrowTipLeft.BackgroundColor3 = arrowColor
				ArrowTipRight.BackgroundColor3 = arrowColor
				ArrowTipApex.BackgroundColor3 = arrowColor
				CustomArrowRoot.Visible = true

				local haloAlpha = math.clamp(0.45 + arrowAlpha * 0.5, 0.45, 0.96)
				UIHelpers.tween(ArrowOriginDot, Tweens.QUART_FAST, { BackgroundTransparency = arrowAlpha })
				UIHelpers.tween(ArrowOriginHalo, Tweens.QUART_FAST, { Transparency = haloAlpha })
				UIHelpers.tween(ArrowShaft, Tweens.QUART_FAST, { BackgroundTransparency = arrowAlpha })
				UIHelpers.tween(ArrowShaftHalo, Tweens.QUART_FAST, { Transparency = haloAlpha })
				UIHelpers.tween(ArrowTipLeft, Tweens.QUART_FAST, { BackgroundTransparency = arrowAlpha })
				UIHelpers.tween(ArrowTipLeftHalo, Tweens.QUART_FAST, { Transparency = haloAlpha })
				UIHelpers.tween(ArrowTipRight, Tweens.QUART_FAST, { BackgroundTransparency = arrowAlpha })
				UIHelpers.tween(ArrowTipRightHalo, Tweens.QUART_FAST, { Transparency = haloAlpha })
				UIHelpers.tween(ArrowTipApex, Tweens.QUART_FAST, { BackgroundTransparency = arrowAlpha })
			else
				Vis.customArrowActive = false
				CustomArrowRoot.Visible = false
				local nativeOk = false
				if App and App.board and typeof(App.board.setArrow) == "function" then
					nativeOk = pcall(function()
						App.board:setArrow("best", fromIdx, toIdx, arrowColor, arrowAlpha)
					end)
				end
				Vis.nativeArrowActive = nativeOk
			end
		else
			clearNativeArrow()
			Vis.customArrowActive = false
			CustomArrowRoot.Visible = false
		end

		if wantBoxes then
			local fromFillAlpha = math.clamp(0.70 + boxAlpha * 0.26, 0.70, 0.98)
			local toFillAlpha   = math.clamp(0.48 + boxAlpha * 0.46, 0.48, 0.96)
			local strokeAlpha   = math.clamp(boxAlpha * 0.80, 0, 0.95)
			if Config.boxStyle == "Outline" then
				fromFillAlpha = math.clamp(0.92 + boxAlpha * 0.06, 0.92, 1)
				toFillAlpha = math.clamp(0.86 + boxAlpha * 0.12, 0.86, 1)
			elseif Config.boxStyle == "Solid" then
				fromFillAlpha = math.clamp(0.50 + boxAlpha * 0.44, 0.50, 0.96)
				toFillAlpha = math.clamp(0.28 + boxAlpha * 0.64, 0.28, 0.94)
			end

			if has2DRects then
				Vis.boxIndicatorActive = true
				applyRectToBox(FromBox2D, fromPos, fromSize)
				applyRectToBox(ToBox2D, toPos, toSize)

				FromBox2D.frame.BackgroundColor3 = boxColor
				FromBox2D.stroke.Color = boxColor
				FromBox2D.frame.Visible = true
				UIHelpers.tween(FromBox2D.frame, Tweens.QUART_FAST, { BackgroundTransparency = fromFillAlpha })
				UIHelpers.tween(FromBox2D.stroke, Tweens.QUART_FAST, { Transparency = strokeAlpha })

				ToBox2D.frame.BackgroundColor3 = boxColor
				ToBox2D.stroke.Color = boxColor
				ToBox2D.frame.Visible = true
				UIHelpers.tween(ToBox2D.frame, Tweens.QUART_FAST, { BackgroundTransparency = toFillAlpha })
				UIHelpers.tween(ToBox2D.stroke, Tweens.QUART_FAST, { Transparency = strokeAlpha })
			else
				local fObj = findSquareObject(fromAlg)
				local tObj = findSquareObject(toAlg)
				if fObj and tObj and fObj:IsA("BasePart") and tObj:IsA("BasePart") then
					Vis.boxIndicatorActive = true
					FromBox2D.frame.Visible = false
					ToBox2D.frame.Visible = false

					Vis.FromBox3D = ensure3DBox(Vis.FromBox3D, "FromSquare3D", 0.04)
					Vis.ToBox3D   = ensure3DBox(Vis.ToBox3D, "ToSquare3D", 0.06)

					Vis.FromBox3D.Adornee = fObj
					Vis.FromBox3D.Color3 = boxColor
					Vis.FromBox3D.SurfaceColor3 = boxColor
					Vis.FromBox3D.Transparency = strokeAlpha
					Vis.FromBox3D.SurfaceTransparency = fromFillAlpha
					Vis.FromBox3D.Visible = true

					Vis.ToBox3D.Adornee = tObj
					Vis.ToBox3D.Color3 = boxColor
					Vis.ToBox3D.SurfaceColor3 = boxColor
					Vis.ToBox3D.Transparency = strokeAlpha
					Vis.ToBox3D.SurfaceTransparency = toFillAlpha
					Vis.ToBox3D.Visible = true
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

	trackConnection(RunService.RenderStepped:Connect(function()
		if Runtime.IsDestroyed or (not Vis.boxIndicatorActive and not Vis.customArrowActive) then
			return
		end
		if not Vis.activeFromAlg or not Vis.activeToAlg then
			return
		end
		local fromPos, fromSize = getSquareScreenRect(Vis.activeFromAlg, Vis.activeBoardFlipped)
		local toPos, toSize = getSquareScreenRect(Vis.activeToAlg, Vis.activeBoardFlipped)
		if fromPos and fromSize and toPos and toSize then
			if Vis.boxIndicatorActive then
				applyRectToBox(FromBox2D, fromPos, fromSize)
				applyRectToBox(ToBox2D, toPos, toSize)
			end
			if Vis.customArrowActive then
				updateSleekArrowGeometry(fromPos, fromSize, toPos, toSize, Vis.boxIndicatorActive)
			end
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
		failedKeyRetries = {},
	}

	local function formatMoveDisplay(sol)
		local base = sol.fromAlg:upper() .. " → " .. sol.toAlg:upper()
		if sol.promo then
			return base .. " (=" .. sol.promo:upper() .. ")"
		end
		return base
	end

	local function applyCurrentSolutionVisuals()
		if not Config.moveHelper then
			clearAllIndicators()
			return
		end
		if Worker.cachedSolution then
			renderMoveIndicator(
				Worker.cachedSolution.fromAlg,
				Worker.cachedSolution.toAlg,
				Worker.cachedSolution.fromIdx,
				Worker.cachedSolution.toIdx,
				Vis.activeBoardFlipped
			)
		end
	end

	Runtime.onSettingsVisualChanged = function()
		applyCurrentSolutionVisuals()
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
		Vis.cachedBoardContainer = nil
		Vis.cachedGridBoard = nil
		Vis.cachedGridSize = nil
		Vis.cachedGridMatrix = nil
	end

	Runtime.cleanupVisuals = function()
		Worker.activeThinkTicket += 1
		Worker.engineBusy = false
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
		local startFen = tostring(session.startFen or "")
		return tostring(session) .. "|" .. startFen .. "|" .. tostring(count) .. "|" .. lastUci .. "|" .. tostring(Config.botRating)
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
					Worker.lastSessionRef = session
					resetBoardLookupCaches()
				end

				if not isActiveMatchSession(session) then
					Worker.activeThinkTicket += 1
					Worker.lastSolvedPosKey = nil
					Worker.cachedSolution = nil
					clearAllIndicators()
					Runtime.setFloatingStatus("START", "START", "START", "Join an online match", false)
					waitInterval = 0.25
					return
				end

				local okTurn, myTurn = pcall(function()
					return session:isMyTurn()
				end)

				if not okTurn or not myTurn then
					Worker.activeThinkTicket += 1
					Worker.lastSolvedPosKey = nil
					Worker.cachedSolution = nil
					clearAllIndicators()
					Runtime.setFloatingStatus("WAITING", "WAITING", "WAITING", "Opponent thinking...", false)
					waitInterval = 0.12
					return
				end

				Vis.activeBoardFlipped = detectBoardFlipped(session, true)
				local posKey = buildPositionKey(session)

				local cached = (posKey == Worker.lastSolvedPosKey and Worker.cachedSolution) or Worker.solutionCache[posKey]
				if cached then
					Worker.lastSolvedPosKey = posKey
					Worker.cachedSolution = cached
					if Config.moveHelper then
						local style = Config.indicatorStyle
						local needArrow = (style == "Arrow" or style == "Both") and (not Vis.nativeArrowActive and not Vis.customArrowActive)
						local needBoxes = (style == "Boxes" or style == "Both") and (not Vis.boxIndicatorActive)
						if needArrow or needBoxes then
							applyCurrentSolutionVisuals()
						end
					end
					local moveStr = formatMoveDisplay(cached)
					local detailStr = cached.promo
						and (cached.fromAlg:upper() .. " to " .. cached.toAlg:upper() .. " · Promote " .. cached.promo:upper())
						or ("Move " .. cached.fromAlg:upper() .. " to " .. cached.toAlg:upper())
					Runtime.setFloatingStatus("MOVE:" .. posKey .. ":" .. tostring(Config.moveHelper), "YOUR TURN", moveStr, detailStr, Config.moveHelper)
					waitInterval = 0.10
					return
				end

				if Worker.engineBusy and (os.clock() - Worker.thinkStartedAt) > 10 then
					Worker.engineBusy = false
				end

				local retries = Worker.failedKeyRetries[posKey] or 0
				if not Worker.engineBusy and retries < 3 then
					Worker.engineBusy = true
					Worker.thinkStartedAt = os.clock()
					Worker.activeThinkTicket += 1
					local myTicket = Worker.activeThinkTicket

					local startFen = session.startFen
					local ucisCopy = copyUcisSafe(session.ucis)
					local ratingToUse = Config.botRating

					Runtime.setFloatingStatus("THINKING:" .. posKey, "ANALYZING", "THINKING...", "Calculating best move", true)

					task.spawn(function()
						local okThink, rawMove = pcall(function()
							return VortexBot.think(startFen, ucisCopy, { rating = ratingToUse }, {})
						end)

						Worker.engineBusy = false

						if Runtime.IsDestroyed or myTicket ~= Worker.activeThinkTicket then
							return
						end

						local bestMove = okThink and extractMoveString(rawMove) or nil
						if typeof(bestMove) == "string" and #bestMove >= 4 then
							local fromAlg = bestMove:sub(1, 2):lower()
							local toAlg   = bestMove:sub(3, 4):lower()
							local promo   = (#bestMove >= 5) and bestMove:sub(5, 5):lower() or nil

							local okIdx1, fromIdx = pcall(BoardHelper.algToIndex64, fromAlg)
							local okIdx2, toIdx   = pcall(BoardHelper.algToIndex64, toAlg)

							if okIdx1 and okIdx2 and fromIdx and toIdx then
								local sol = {
									fromAlg = fromAlg,
									toAlg   = toAlg,
									fromIdx = fromIdx,
									toIdx   = toIdx,
									promo   = promo,
								}

								if Worker.solutionCacheCount > 64 then
									table.clear(Worker.solutionCache)
									Worker.solutionCacheCount = 0
								end
								Worker.solutionCache[posKey] = sol
								Worker.solutionCacheCount += 1

								Worker.lastSolvedPosKey = posKey
								Worker.cachedSolution = sol
								Worker.failedKeyRetries[posKey] = nil

								applyCurrentSolutionVisuals()

								local moveStr = formatMoveDisplay(sol)
								local detailStr = promo
									and (fromAlg:upper() .. " to " .. toAlg:upper() .. " · Promote " .. promo:upper())
									or ("Move " .. fromAlg:upper() .. " to " .. toAlg:upper())

								Runtime.setFloatingStatus("MOVE:" .. posKey .. ":" .. tostring(Config.moveHelper), "YOUR TURN", moveStr, detailStr, Config.moveHelper)
								return
							end
						end

						Worker.failedKeyRetries[posKey] = (Worker.failedKeyRetries[posKey] or 0) + 1
					end)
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

	for _, conn in ipairs(Runtime.Connections) do
		pcall(function()
			conn:Disconnect()
		end)
	end
	table.clear(Runtime.Connections)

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

print("[TEAM AKI - Rochess] Loading Rochess...")

local ran, runtimeError = pcall(scriptFunction)

if not ran then
	warn("[TEAM AKI - Rochess] Rochess stopped with an error:")
	warn(tostring(runtimeError))
end