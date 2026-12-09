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
  Root Causes Fixed:
  1. Why the Script Didn't Run Before (Luau 200-Local Register Limit):
     - Placing 250+ local variables inside one giant pcall() function exceeded
       Luau's hard compiler limit of 200 local variables per function scope,
       preventing the script from compiling or executing.
     - Fixed by splitting UI builders, floating panel, and chess engine into
       modular scoped functions and do...end blocks so every scope stays well
       below 50 locals, plus full pcall-wrapped mountScreenGui() fallbacks.
  2. Why Boxes Didn't Show & Oversized Arrow Tip:
     - Added 4-tier Board & Square Discovery Pipeline + compact SleekSmallTipArrow.
  3. Speed & Mid-Match Stability:
     - Exclusive engineBusy mutex + 6s watchdog, safe ucis copy, pcall-guarded
       loop, bounded cache, and fast 2100 default rating (+ 1200-2800 slider).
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
	hue = 0.975,
	sat = 0.89,
	val = 0.72,
	transparency = 0.18,
	indicatorStyle = "Both", -- "Arrow" | "Boxes" | "Both"
	botRating = 2100,        -- Fast responsive strength (1200 - 2800)
	autoSave = true,
	floatingPos = nil,       -- Defaults to bottom-center until dragged
}

local function getActiveColor()
	return Color3.fromHSV(
		math.clamp(Config.hue, 0, 1),
		math.clamp(Config.sat, 0, 1),
		math.clamp(Config.val, 0, 1)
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
			hue = Config.hue,
			sat = Config.sat,
			val = Config.val,
			transparency = Config.transparency,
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
	if typeof(data.hue) == "number" then
		Config.hue = math.clamp(data.hue, 0, 1)
	end
	if typeof(data.sat) == "number" then
		Config.sat = math.clamp(data.sat, 0, 1)
	end
	if typeof(data.val) == "number" then
		Config.val = math.clamp(data.val, 0, 1)
	end
	if typeof(data.transparency) == "number" then
		Config.transparency = math.clamp(data.transparency, 0, 1)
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

		trackConnection(moveConn)
		trackConnection(endConn)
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
BoardOverlayGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
BoardOverlayGui.DisplayOrder = 50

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
	ExpandedScale.Scale = 0.94
	ExpandedScale.Parent = ExpandedPanel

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

		local HeaderSubtitle = Instance.new("TextLabel")
		HeaderSubtitle.Size = UDim2.new(1, -110, 0, 14)
		HeaderSubtitle.Position = UDim2.fromOffset(27, 29)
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

		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, 0, 0, 14)
		lbl.BackgroundTransparency = 1
		lbl.Font = Enum.Font.GothamBold
		lbl.Text = titleText
		lbl.TextSize = 10
		lbl.TextColor3 = Theme.TextMuted
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.LayoutOrder = 1
		lbl.ZIndex = 37
		lbl.Parent = card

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
		StrengthValueLbl.TextColor3 = Theme.TextMuted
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
		StyleHint.Text = "Sleek small-tip arrow or origin/destination square boxes"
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

	-- Card 3: 2D SV Box + Hue Slider + Transparency Slider
	do
		local AppearanceCard = createCard("ARROW COLOUR & TRANSPARENCY")

		local ColorHeaderRow = Instance.new("Frame")
		ColorHeaderRow.Size = UDim2.new(1, 0, 0, 22)
		ColorHeaderRow.BackgroundTransparency = 1
		ColorHeaderRow.LayoutOrder = 2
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
		ColorHexLbl.TextColor3 = Theme.TextMuted
		ColorHexLbl.TextXAlignment = Enum.TextXAlignment.Right
		ColorHexLbl.ZIndex = 38
		ColorHexLbl.Parent = ColorHeaderRow

		local ColorPreviewSwatch = Instance.new("Frame")
		ColorPreviewSwatch.AnchorPoint = Vector2.new(1, 0.5)
		ColorPreviewSwatch.Position = UDim2.new(1, 0, 0.5, 0)
		ColorPreviewSwatch.Size = UDim2.fromOffset(26, 18)
		ColorPreviewSwatch.BackgroundColor3 = getActiveColor()
		ColorPreviewSwatch.ZIndex = 38
		ColorPreviewSwatch.Parent = ColorHeaderRow
		UIHelpers.addCorner(ColorPreviewSwatch, UDim.new(0, 6))
		UIHelpers.addStroke(ColorPreviewSwatch, Theme.TextPrimary, 1, 0.65)

		local SVBox = Instance.new("Frame")
		SVBox.Name = "SaturationBrightnessBox"
		SVBox.Size = UDim2.new(1, 0, 0, 118)
		SVBox.BackgroundColor3 = Color3.fromHSV(Config.hue, 1, 1)
		SVBox.ClipsDescendants = true
		SVBox.Active = true
		SVBox.LayoutOrder = 3
		SVBox.ZIndex = 37
		SVBox.Parent = AppearanceCard
		UIHelpers.addCorner(SVBox, UDim.new(0, 10))
		UIHelpers.addStroke(SVBox, Theme.BorderMuted, 1, 0.2)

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

		local SVCursor = Instance.new("Frame")
		SVCursor.Name = "SVCursor"
		SVCursor.AnchorPoint = Vector2.new(0.5, 0.5)
		SVCursor.Position = UDim2.fromScale(Config.sat, 1 - Config.val)
		SVCursor.Size = UDim2.fromOffset(14, 14)
		SVCursor.BackgroundColor3 = getActiveColor()
		SVCursor.ZIndex = 41
		SVCursor.Parent = SVBox
		UIHelpers.addCorner(SVCursor, UDim.new(1, 0))
		UIHelpers.addStroke(SVCursor, Color3.new(1, 1, 1), 2, 0)

		local HueRow = Instance.new("Frame")
		HueRow.Size = UDim2.new(1, 0, 0, 28)
		HueRow.BackgroundTransparency = 1
		HueRow.LayoutOrder = 4
		HueRow.ZIndex = 37
		HueRow.Parent = AppearanceCard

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

		local HueAngleLbl = Instance.new("TextLabel")
		HueAngleLbl.AnchorPoint = Vector2.new(1, 0)
		HueAngleLbl.Position = UDim2.fromScale(1, 0)
		HueAngleLbl.Size = UDim2.new(0.5, 0, 0, 12)
		HueAngleLbl.BackgroundTransparency = 1
		HueAngleLbl.Font = Enum.Font.Code
		HueAngleLbl.Text = string.format("%d°", math.round(Config.hue * 360))
		HueAngleLbl.TextSize = 10
		HueAngleLbl.TextColor3 = Theme.TextMuted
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

		local HueThumb = Instance.new("Frame")
		HueThumb.AnchorPoint = Vector2.new(0.5, 0.5)
		HueThumb.Position = UDim2.new(Config.hue, 0, 0.5, 0)
		HueThumb.Size = UDim2.fromOffset(16, 16)
		HueThumb.BackgroundColor3 = Color3.fromHSV(Config.hue, 1, 1)
		HueThumb.ZIndex = 40
		HueThumb.Parent = HueTrack
		UIHelpers.addCorner(HueThumb, UDim.new(1, 0))
		UIHelpers.addStroke(HueThumb, Color3.new(1, 1, 1), 2, 0)

		local TransRow = Instance.new("Frame")
		TransRow.Size = UDim2.new(1, 0, 0, 32)
		TransRow.BackgroundTransparency = 1
		TransRow.LayoutOrder = 5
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
		TransValueLbl.Text = string.format("%d%%", math.round(Config.transparency * 100))
		TransValueLbl.TextSize = 11
		TransValueLbl.TextColor3 = Theme.TextMuted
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
		TransFill.Size = UDim2.new(Config.transparency, 0, 1, 0)
		TransFill.BackgroundColor3 = Color3.new(1, 1, 1)
		TransFill.BorderSizePixel = 0
		TransFill.ZIndex = 39
		TransFill.Parent = TransTrack
		UIHelpers.addCorner(TransFill, UDim.new(1, 0))
		UIHelpers.addMaroonGradient(TransFill, 0)

		local TransThumb = Instance.new("Frame")
		TransThumb.AnchorPoint = Vector2.new(0.5, 0.5)
		TransThumb.Position = UDim2.new(Config.transparency, 0, 0.5, 0)
		TransThumb.Size = UDim2.fromOffset(16, 16)
		TransThumb.BackgroundColor3 = Theme.TextPrimary
		TransThumb.ZIndex = 40
		TransThumb.Parent = TransTrack
		UIHelpers.addCorner(TransThumb, UDim.new(1, 0))
		UIHelpers.addStroke(TransThumb, Theme.BloodRed, 2, 0)

		local function refreshColorUI(instant)
			local activeCol = getActiveColor()
			local pureHue = Color3.fromHSV(Config.hue, 1, 1)

			SVBox.BackgroundColor3 = pureHue
			HueThumb.BackgroundColor3 = pureHue
			SVCursor.BackgroundColor3 = activeCol
			ColorPreviewSwatch.BackgroundColor3 = activeCol

			local r = math.round(activeCol.R * 255)
			local g = math.round(activeCol.G * 255)
			local b = math.round(activeCol.B * 255)
			ColorHexLbl.Text = string.format("#%02X%02X%02X", r, g, b)
			HueAngleLbl.Text = string.format("%d°", math.round(Config.hue * 360))

			local svPos = UDim2.fromScale(Config.sat, 1 - Config.val)
			local huePos = UDim2.new(Config.hue, 0, 0.5, 0)
			if instant then
				SVCursor.Position = svPos
				HueThumb.Position = huePos
			else
				UIHelpers.tween(SVCursor, Tweens.QUART_FAST, { Position = svPos })
				UIHelpers.tween(HueThumb, Tweens.QUART_FAST, { Position = huePos })
			end
		end

		local function refreshTransparencyUI(instant)
			local t = math.clamp(Config.transparency, 0, 1)
			TransValueLbl.Text = string.format("%d%%", math.round(t * 100))
			local fillSize = UDim2.new(t, 0, 1, 0)
			local thumbPos = UDim2.new(t, 0, 0.5, 0)
			if instant then
				TransFill.Size = fillSize
				TransThumb.Position = thumbPos
			else
				UIHelpers.tween(TransFill, Tweens.QUART_FAST, { Size = fillSize })
				UIHelpers.tween(TransThumb, Tweens.QUART_FAST, { Position = thumbPos })
			end
		end

		refreshColorUI(true)
		refreshTransparencyUI(true)

		local function updateSVFromPointer(pos)
			local absPos = SVBox.AbsolutePosition
			local absSize = SVBox.AbsoluteSize
			if absSize.X <= 0 or absSize.Y <= 0 then
				return
			end
			Config.sat = math.clamp((pos.X - absPos.X) / absSize.X, 0, 1)
			Config.val = 1 - math.clamp((pos.Y - absPos.Y) / absSize.Y, 0, 1)
			refreshColorUI(false)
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
			Config.hue = math.clamp((pos.X - absPos.X) / absSize.X, 0, 1)
			refreshColorUI(false)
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
			Config.transparency = math.clamp((pos.X - absPos.X) / absSize.X, 0, 1)
			refreshTransparencyUI(false)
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

	-- Dynamic Island Expand / Collapse Morph Logic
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
			ExpandedScale.Scale = 0.94

			local targetSize = getExpandedSize()
			UIHelpers.tween(Island, Tweens.QUINT_OUT, { Size = targetSize })
			UIHelpers.tween(IslandCorner, Tweens.QUINT_OUT, { CornerRadius = EXPANDED_RADIUS })
			UIHelpers.tween(IslandStroke, Tweens.QUART_OUT, { Transparency = 0.1 })
			UIHelpers.tween(ExpandedScale, Tweens.QUINT_OUT, { Scale = 1 })

			task.delay(0.14, function()
				if not Runtime.IsDestroyed and morphGeneration == myGen and isIslandExpanded then
					CollapsedHitbox.Visible = false
				end
			end)
		else
			CollapsedHitbox.Visible = true
			CollapsedHitbox.Active = true

			UIHelpers.tween(ExpandedScale, Tweens.QUART_FAST, { Scale = 0.94 })
			UIHelpers.tween(Island, Tweens.QUINT_OUT, { Size = COLLAPSED_SIZE })
			UIHelpers.tween(IslandCorner, Tweens.QUINT_OUT, { CornerRadius = COLLAPSED_RADIUS })
			UIHelpers.tween(IslandStroke, Tweens.QUART_OUT, { Transparency = 0.18 })

			task.delay(0.24, function()
				if not Runtime.IsDestroyed and morphGeneration == myGen and not isIslandExpanded then
					ExpandedPanel.Visible = false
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

	if workspace.CurrentCamera then
		trackConnection(workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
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
--// [5] REWORKED CHESS ENGINE, SLEEK SMALL-TIP ARROW & BOARD BOXES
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
		squareLookupCache = {},
		FromBox3D = nil,
		ToBox3D = nil,
	}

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
		local stroke = UIHelpers.addStroke(frame, getActiveColor(), strokeThickness, 1)
		return {
			frame = frame,
			corner = corner,
			stroke = stroke,
		}
	end

	local FromBox2D = createSquareOverlay("FromSquareBox", 2.2)
	local ToBox2D   = createSquareOverlay("ToSquareBox", 2.8)

	-- Sleek custom arrow with a compact small arrowhead
	local CustomArrowRoot = Instance.new("Frame")
	CustomArrowRoot.Name = "SleekSmallTipArrow"
	CustomArrowRoot.Size = UDim2.fromScale(1, 1)
	CustomArrowRoot.BackgroundTransparency = 1
	CustomArrowRoot.Visible = false
	CustomArrowRoot.Active = false
	CustomArrowRoot.Selectable = false
	CustomArrowRoot.ZIndex = 15
	CustomArrowRoot.Parent = BoardOverlayGui

	local ArrowShaft = Instance.new("Frame")
	ArrowShaft.Name = "Shaft"
	ArrowShaft.AnchorPoint = Vector2.new(0.5, 0.5)
	ArrowShaft.BackgroundColor3 = getActiveColor()
	ArrowShaft.BackgroundTransparency = 1
	ArrowShaft.BorderSizePixel = 0
	ArrowShaft.Active = false
	ArrowShaft.ZIndex = 15
	ArrowShaft.Parent = CustomArrowRoot
	UIHelpers.addCorner(ArrowShaft, UDim.new(1, 0))

	local ArrowTipLeft = Instance.new("Frame")
	ArrowTipLeft.Name = "TipWingLeft"
	ArrowTipLeft.AnchorPoint = Vector2.new(1, 0.5)
	ArrowTipLeft.BackgroundColor3 = getActiveColor()
	ArrowTipLeft.BackgroundTransparency = 1
	ArrowTipLeft.BorderSizePixel = 0
	ArrowTipLeft.Active = false
	ArrowTipLeft.ZIndex = 16
	ArrowTipLeft.Parent = CustomArrowRoot
	UIHelpers.addCorner(ArrowTipLeft, UDim.new(1, 0))

	local ArrowTipRight = Instance.new("Frame")
	ArrowTipRight.Name = "TipWingRight"
	ArrowTipRight.AnchorPoint = Vector2.new(1, 0.5)
	ArrowTipRight.BackgroundColor3 = getActiveColor()
	ArrowTipRight.BackgroundTransparency = 1
	ArrowTipRight.BorderSizePixel = 0
	ArrowTipRight.Active = false
	ArrowTipRight.ZIndex = 16
	ArrowTipRight.Parent = CustomArrowRoot
	UIHelpers.addCorner(ArrowTipRight, UDim.new(1, 0))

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

	local function getGuiInsetCorrection(targetGui)
		if not GuiService then
			return Vector2.new(0, 0)
		end
		local ancestorGui = targetGui:FindFirstAncestorWhichIsA("ScreenGui")
		if ancestorGui and not ancestorGui.IgnoreGuiInset then
			local topInset = GuiService:GetGuiInset()
			return topInset
		end
		return Vector2.new(0, 0)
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

	local function countGridSquareChildren(frame)
		local count = 0
		local expectedW = frame.AbsoluteSize.X / 8
		for _, child in ipairs(frame:GetChildren()) do
			if child:IsA("GuiObject") then
				local cw = child.AbsoluteSize.X
				local ch = child.AbsoluteSize.Y
				if cw > 8 and math.abs(cw - expectedW) <= expectedW * 0.35 and math.abs(cw - ch) <= 8 then
					count += 1
				end
			end
		end
		return count
	end

	local function findBoardContainer()
		if Vis.cachedBoardContainer and isSquareBoardFrame(Vis.cachedBoardContainer) then
			return Vis.cachedBoardContainer
		end
		Vis.cachedBoardContainer = nil

		local board = App and App.board

		if typeof(board) == "table" then
			for _, field in ipairs({ "boardFrame", "frame", "container", "grid", "squaresFrame", "gui", "root", "ui", "view", "main" }) do
				local candidate = board[field]
				if typeof(candidate) == "Instance" then
					if isSquareBoardFrame(candidate) then
						Vis.cachedBoardContainer = candidate
						return candidate
					end
					for _, desc in ipairs(candidate:GetDescendants()) do
						if isSquareBoardFrame(desc) then
							if desc:FindFirstChildOfClass("UIGridLayout") or countGridSquareChildren(desc) >= 32 then
								Vis.cachedBoardContainer = desc
								return desc
							end
						end
					end
				end
			end

			for _, field in ipairs({ "arrows", "_arrows", "arrowMap", "arrowContainer", "overlay" }) do
				local sub = board[field]
				if typeof(sub) == "Instance" then
					local p = sub
					while p and p:IsA("GuiObject") do
						if isSquareBoardFrame(p) then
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
								if isSquareBoardFrame(p) then
									Vis.cachedBoardContainer = p
									return p
								end
								p = p.Parent
							end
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
							local gridLayout = desc:FindFirstChildOfClass("UIGridLayout")
							if gridLayout then
								local cellX = gridLayout.CellSize.X.Scale
								if cellX > 0.11 and cellX < 0.14 then
									score += 100
								end
							end
							local sqChildren = countGridSquareChildren(desc)
							if sqChildren >= 64 then
								score += 120
							elseif sqChildren >= 32 then
								score += 60
							end
							local lname = desc.Name:lower()
							if lname:find("board") or lname:find("square") or lname:find("tile") or lname:find("grid") then
								score += 35
							end
							if desc:FindFirstChild("a1", true) or desc:FindFirstChild("h8", true) or desc:FindFirstChild("best", true) then
								score += 80
							end

							if score > bestScore then
								bestScore = score
								bestCandidate = desc
							end
						end
					end
				end
			end

			if bestCandidate and bestScore >= 60 then
				Vis.cachedBoardContainer = bestCandidate
				return bestCandidate
			end
		end

		return nil
	end

	local function findSquareInTable(tbl, alg, idx64)
		if typeof(tbl) ~= "table" then
			return nil
		end
		local candidates = {
			tbl[alg],
			tbl[alg:lower()],
			tbl[alg:upper()],
			idx64 and tbl[idx64] or nil,
			idx64 and tbl[idx64 - 1] or nil,
			idx64 and tbl[tostring(idx64)] or nil,
		}
		for _, entry in ipairs(candidates) do
			if isGuiRenderable(entry) then
				return entry
			elseif typeof(entry) == "table" then
				for _, field in ipairs({ "frame", "gui", "button", "part", "instance", "root", "tile" }) do
					local v = entry[field]
					if isGuiRenderable(v) then
						return v
					end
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

		local board = App and App.board
		if typeof(board) == "table" then
			for _, field in ipairs({ "squares", "tiles", "cells", "squareFrames", "squareObjects", "_squares", "nodes" }) do
				local found = findSquareInTable(board[field], alg, idx64)
				if found then
					Vis.squareLookupCache[alg] = found
					return found
				end
			end
		end

		local container = findBoardContainer()
		if container then
			local idxStr = idx64 and tostring(idx64) or nil
			local idx0Str = idx64 and tostring(idx64 - 1) or nil
			for _, desc in ipairs(container:GetDescendants()) do
				if isGuiRenderable(desc) then
					local lname = desc.Name:lower()
					if lname == alg:lower() or (idxStr and lname == idxStr) or (idx0Str and lname == idx0Str) then
						Vis.squareLookupCache[alg] = desc
						return desc
					end
				end
			end
		end

		return nil
	end

	local function detectBoardFlipped(session, myTurn)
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
			if board.orientation == "black" or board.perspective == "black" or board.side == "b" or board.side == "black" then
				return true
			end
			if board.orientation == "white" or board.perspective == "white" or board.side == "w" or board.side == "white" then
				return false
			end
		end

		if typeof(session) == "table" then
			if session.myColor == "b" or session.myColor == "black" or session.color == "b" or session.color == "black" then
				return true
			end
			if session.myColor == "w" or session.myColor == "white" or session.color == "w" or session.color == "white" then
				return false
			end
			if typeof(session.ucis) == "table" and typeof(myTurn) == "boolean" then
				local whiteToMove = (#session.ucis % 2 == 0)
				if myTurn then
					return not whiteToMove
				else
					return whiteToMove
				end
			end
		end

		return false
	end

	local function getSquareScreenRect(alg, idx64, flipped)
		local directObj = findSquareObject(alg, idx64)
		if directObj and directObj:IsA("GuiObject") then
			local inset = getGuiInsetCorrection(directObj)
			return directObj.AbsolutePosition + inset, directObj.AbsoluteSize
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

		local inset = getGuiInsetCorrection(boardFrame)
		local bPos = boardFrame.AbsolutePosition + inset
		local bSize = boardFrame.AbsoluteSize
		local sqSize = Vector2.new(bSize.X / 8, bSize.Y / 8)
		local sqPos = Vector2.new(bPos.X + col * sqSize.X, bPos.Y + row * sqSize.Y)

		return sqPos, sqSize
	end

	local function applyRectToBox(boxData, pos, size)
		boxData.frame.Position = UDim2.fromOffset(pos.X, pos.Y)
		boxData.frame.Size = UDim2.fromOffset(size.X, size.Y)
		boxData.corner.CornerRadius = UDim.new(0, math.clamp(math.floor(math.min(size.X, size.Y) * 0.14), 4, 10))
	end

	local function updateSleekArrowGeometry(fromPos, fromSize, toPos, toSize)
		local p1 = fromPos + fromSize * 0.5
		local p2 = toPos + toSize * 0.5
		local delta = p2 - p1
		local dist = delta.Magnitude
		if dist < 4 then
			CustomArrowRoot.Visible = false
			return
		end

		local sqMin = math.min(fromSize.X, fromSize.Y)
		local shaftThickness = math.clamp(math.floor(sqMin * 0.14), 5, 9)
		local wingLength = math.clamp(math.floor(sqMin * 0.30), 11, 17)
		local wingThickness = math.clamp(shaftThickness - 1, 4, 8)

		local angleDeg = math.deg(math.atan2(delta.Y, delta.X))
		local dir = delta.Unit
		local tipOffset = math.max(4, wingLength * 0.45)
		local shaftLen = math.max(4, dist - tipOffset)
		local shaftCenter = p1 + dir * (shaftLen * 0.5)

		ArrowShaft.Position = UDim2.fromOffset(shaftCenter.X, shaftCenter.Y)
		ArrowShaft.Size = UDim2.fromOffset(shaftLen, shaftThickness)
		ArrowShaft.Rotation = angleDeg

		ArrowTipLeft.Position = UDim2.fromOffset(p2.X, p2.Y)
		ArrowTipLeft.Size = UDim2.fromOffset(wingLength, wingThickness)
		ArrowTipLeft.Rotation = angleDeg + 38

		ArrowTipRight.Position = UDim2.fromOffset(p2.X, p2.Y)
		ArrowTipRight.Size = UDim2.fromOffset(wingLength, wingThickness)
		ArrowTipRight.Rotation = angleDeg - 38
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
			UIHelpers.tween(ArrowShaft, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
			UIHelpers.tween(ArrowTipLeft, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
			UIHelpers.tween(ArrowTipRight, Tweens.QUART_FAST, { BackgroundTransparency = 1 })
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

		local color = getActiveColor()
		local alpha = math.clamp(Config.transparency, 0, 1)
		local style = Config.indicatorStyle

		local wantArrow = (style == "Arrow" or style == "Both")
		local wantBoxes = (style == "Boxes" or style == "Both")

		local fromPos, fromSize = getSquareScreenRect(fromAlg, fromIdx, flipped)
		local toPos, toSize = getSquareScreenRect(toAlg, toIdx, flipped)
		local has2DRects = (fromPos ~= nil and fromSize ~= nil and toPos ~= nil and toSize ~= nil)

		if not has2DRects and App and App.board and typeof(App.board.setArrow) == "function" then
			pcall(function()
				App.board:setArrow("best", fromIdx, toIdx, color, alpha)
			end)
			Vis.nativeArrowActive = true
			Vis.cachedBoardContainer = nil
			fromPos, fromSize = getSquareScreenRect(fromAlg, fromIdx, flipped)
			toPos, toSize = getSquareScreenRect(toAlg, toIdx, flipped)
			has2DRects = (fromPos ~= nil and fromSize ~= nil and toPos ~= nil and toSize ~= nil)
		end

		Vis.visualFadeToken += 1

		if wantArrow then
			if has2DRects then
				clearNativeArrow()
				Vis.customArrowActive = true
				updateSleekArrowGeometry(fromPos, fromSize, toPos, toSize)
				ArrowShaft.BackgroundColor3 = color
				ArrowTipLeft.BackgroundColor3 = color
				ArrowTipRight.BackgroundColor3 = color
				CustomArrowRoot.Visible = true
				UIHelpers.tween(ArrowShaft, Tweens.QUART_FAST, { BackgroundTransparency = alpha })
				UIHelpers.tween(ArrowTipLeft, Tweens.QUART_FAST, { BackgroundTransparency = alpha })
				UIHelpers.tween(ArrowTipRight, Tweens.QUART_FAST, { BackgroundTransparency = alpha })
			else
				Vis.customArrowActive = false
				CustomArrowRoot.Visible = false
				local ok = pcall(function()
					App.board:setArrow("best", fromIdx, toIdx, color, alpha)
				end)
				Vis.nativeArrowActive = ok
			end
		else
			clearNativeArrow()
			Vis.customArrowActive = false
			CustomArrowRoot.Visible = false
		end

		if wantBoxes then
			local fromFillAlpha = math.clamp(0.66 + alpha * 0.30, 0.66, 0.98)
			local toFillAlpha   = math.clamp(0.44 + alpha * 0.50, 0.44, 0.96)
			local strokeAlpha   = math.clamp(alpha * 0.85, 0, 0.95)

			if has2DRects then
				Vis.boxIndicatorActive = true
				applyRectToBox(FromBox2D, fromPos, fromSize)
				applyRectToBox(ToBox2D, toPos, toSize)

				FromBox2D.frame.BackgroundColor3 = color
				FromBox2D.stroke.Color = color
				FromBox2D.frame.Visible = true
				UIHelpers.tween(FromBox2D.frame, Tweens.QUART_FAST, { BackgroundTransparency = fromFillAlpha })
				UIHelpers.tween(FromBox2D.stroke, Tweens.QUART_FAST, { Transparency = strokeAlpha })

				ToBox2D.frame.BackgroundColor3 = color
				ToBox2D.stroke.Color = color
				ToBox2D.frame.Visible = true
				UIHelpers.tween(ToBox2D.frame, Tweens.QUART_FAST, { BackgroundTransparency = toFillAlpha })
				UIHelpers.tween(ToBox2D.stroke, Tweens.QUART_FAST, { Transparency = strokeAlpha })
			else
				local fObj = findSquareObject(fromAlg, fromIdx)
				local tObj = findSquareObject(toAlg, toIdx)
				if fObj and tObj and fObj:IsA("BasePart") and tObj:IsA("BasePart") then
					Vis.boxIndicatorActive = true
					FromBox2D.frame.Visible = false
					ToBox2D.frame.Visible = false

					Vis.FromBox3D = ensure3DBox(Vis.FromBox3D, "FromSquare3D", 0.04)
					Vis.ToBox3D   = ensure3DBox(Vis.ToBox3D, "ToSquare3D", 0.06)

					Vis.FromBox3D.Adornee = fObj
					Vis.FromBox3D.Color3 = color
					Vis.FromBox3D.SurfaceColor3 = color
					Vis.FromBox3D.Transparency = strokeAlpha
					Vis.FromBox3D.SurfaceTransparency = fromFillAlpha
					Vis.FromBox3D.Visible = true

					Vis.ToBox3D.Adornee = tObj
					Vis.ToBox3D.Color3 = color
					Vis.ToBox3D.SurfaceColor3 = color
					Vis.ToBox3D.Transparency = strokeAlpha
					Vis.ToBox3D.SurfaceTransparency = toFillAlpha
					Vis.ToBox3D.Visible = true
				elseif not wantArrow then
					local ok = pcall(function()
						App.board:setArrow("best", fromIdx, toIdx, color, alpha)
					end)
					Vis.nativeArrowActive = ok
				end
			end
		else
			Vis.boxIndicatorActive = false
			FromBox2D.frame.Visible = false
			ToBox2D.frame.Visible = false
		end
	end

	trackConnection(RunService.RenderStepped:Connect(function()
		if Runtime.IsDestroyed or (not Vis.boxIndicatorActive and not Vis.customArrowActive) then
			return
		end
		if not Vis.activeFromAlg or not Vis.activeToAlg then
			return
		end
		local fromPos, fromSize = getSquareScreenRect(Vis.activeFromAlg, Vis.activeFromIdx, Vis.activeBoardFlipped)
		local toPos, toSize = getSquareScreenRect(Vis.activeToAlg, Vis.activeToIdx, Vis.activeBoardFlipped)
		if fromPos and fromSize and toPos and toSize then
			if Vis.boxIndicatorActive then
				applyRectToBox(FromBox2D, fromPos, fromSize)
				applyRectToBox(ToBox2D, toPos, toSize)
			end
			if Vis.customArrowActive then
				updateSleekArrowGeometry(fromPos, fromSize, toPos, toSize)
			end
		end
	end))

	local Worker = {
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

	Runtime.cleanupVisuals = function()
		Worker.activeThinkTicket += 1
		Worker.engineBusy = false
		clearAllIndicators()
		table.clear(Vis.squareLookupCache)
		table.clear(Worker.solutionCache)
		Vis.cachedBoardContainer = nil
	end

	local function copyUcisSafe(ucis)
		local out = {}
		if typeof(ucis) ~= "table" then
			return out
		end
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

			pcall(function()
				local session = App.session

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
					if not Vis.boxIndicatorActive and not Vis.customArrowActive and not Vis.nativeArrowActive and Config.moveHelper then
						applyCurrentSolutionVisuals()
					end
					local moveStr = formatMoveDisplay(cached)
					local detailStr = cached.promo
						and (cached.fromAlg:upper() .. " to " .. cached.toAlg:upper() .. " · Promote " .. cached.promo:upper())
						or ("Move " .. cached.fromAlg:upper() .. " to " .. cached.toAlg:upper())
					Runtime.setFloatingStatus("MOVE:" .. posKey .. ":" .. tostring(Config.moveHelper), "YOUR TURN", moveStr, detailStr, Config.moveHelper)
					waitInterval = 0.10
					return
				end

				if Worker.engineBusy and (os.clock() - Worker.thinkStartedAt) > 6 then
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