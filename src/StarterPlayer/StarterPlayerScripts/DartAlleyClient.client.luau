--!strict
--[[
	DartAlleyClient (LocalScript)
	Путь в Roblox Studio: StarterPlayer/StarterPlayerScripts/DartAlleyClient

	Клиентская логика 2.5D-игры "Dart Alley":
	- Плавное прицеливание (ЛКМ / Touch) со сглаживанием, deadzone, индикатором силы и дугой.
	- Красивый тёмно-золотой магазин (кнопка "Магазин" открывает/закрывает окно; при открытом
	  магазине клики по UI не запускают бросок!).
	- Обычный дротик (1 HP) и Сильный дротик (100 монет, 2 HP) + особые дротики.
	- Всплывающий урон (-2 HP! / CRIT!), глубокий звук StrongHit, настройки чувствительности и звука.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local Config = require(ReplicatedStorage:WaitForChild("DartAlleyConfig"))
local SoundManager = require(ReplicatedStorage:WaitForChild("SoundManager"))

local remotesFolder = ReplicatedStorage:WaitForChild("DartAlleyRemotes")
local throwDartRemote = remotesFolder:WaitForChild("ThrowDart") :: RemoteEvent
local selectOrBuyDartRemote = remotesFolder:WaitForChild("SelectOrBuyDart") :: RemoteEvent
local startTrialRemote = remotesFolder:WaitForChild("StartTrial") :: RemoteEvent
local resetRoundRemote = remotesFolder:WaitForChild("ResetRound") :: RemoteEvent
local saveSettingsRemote = remotesFolder:WaitForChild("SaveSettings") :: RemoteEvent
local gameEventRemote = remotesFolder:WaitForChild("GameEvent") :: RemoteEvent

-- Состояние клиента
local throwSensitivity = Config.DEFAULT_SENSITIVITY
local unlockedDarts: { [string]: boolean } = { Basic = true }
local equippedDart: Config.DartTypeId = "Basic"
local currentMode: Config.GameMode = "Normal"
local currentLevel = 1
local currentCoins = 0
local currentCombo = 0
local isShopOpen = false

-- Состояние прицеливания
local isPointerDown = false
local isAimActive = false
local pointerStartPos = Vector2.zero
local activeTouchInput: InputObject? = nil
local targetAimVelocity = Vector3.new(Config.MIN_LAUNCH_SPEED, 16, 0)
local smoothedAimVelocity = Vector3.new(Config.MIN_LAUNCH_SPEED, 16, 0)
local lastPowerTickBucket = -1
local hasThrownOnce = false

-- Тряска камеры
local shakeAmplitude = 0
local shakeElapsed = 0

local function triggerCameraShake(amount: number)
	shakeAmplitude = math.max(shakeAmplitude, amount)
end

local function getThrowOrigin(): Vector3
	local character = player.Character
	if character then
		local hrp = character:FindFirstChild("HumanoidRootPart")
		if hrp and hrp:IsA("BasePart") then
			return Vector3.new(hrp.Position.X, hrp.Position.Y, Config.PLAY_PLANE_Z) + Config.THROW_ORIGIN_OFFSET
		end
	end
	return Config.PLAYER_STAND_POS + Config.THROW_ORIGIN_OFFSET
end

local function screenPosToPlayPlane(screenX: number, screenY: number, isViewportCoords: boolean): Vector3?
	local camera = workspace.CurrentCamera
	if not camera then
		return nil
	end
	local ray = if isViewportCoords
		then camera:ViewportPointToRay(screenX, screenY)
		else camera:ScreenPointToRay(screenX, screenY)
	if math.abs(ray.Direction.Z) < 0.0001 then
		return nil
	end
	local t = (Config.PLAY_PLANE_Z - ray.Origin.Z) / ray.Direction.Z
	if t <= 0 then
		return nil
	end
	return ray.Origin + ray.Direction * t
end

local function computeVelocityFromScreen(screenX: number, screenY: number, isViewportCoords: boolean): Vector3
	local worldPoint = screenPosToPlayPlane(screenX, screenY, isViewportCoords)
	if not worldPoint then
		return targetAimVelocity
	end
	local origin = getThrowOrigin()
	local delta = Vector3.new(worldPoint.X - origin.X, worldPoint.Y - origin.Y, 0)
	if delta.X < 2 then
		delta = Vector3.new(2, delta.Y, 0)
	end
	return Config.ClampLaunchVelocity(delta * (Config.POWER_DISTANCE_SCALE * throwSensitivity))
end

local function spawnFloatingPopup(worldPos: Vector3, text: string, color: Color3, isLarge: boolean)
	local anchor = Instance.new("Part")
	anchor.Name = "FloatingPopup"
	anchor.Size = Vector3.new(0.2, 0.2, 0.2)
	anchor.Position = worldPos + Vector3.new(0, 0.6, 1.5)
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.Transparency = 1
	anchor.Parent = workspace

	local bb = Instance.new("BillboardGui")
	bb.Size = if isLarge then UDim2.fromOffset(180, 54) else UDim2.fromOffset(130, 38)
	bb.AlwaysOnTop = true
	bb.Parent = anchor

	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.GothamBlack
	label.TextScaled = true
	label.Text = text
	label.TextColor3 = color
	label.TextStrokeColor3 = Color3.fromRGB(12, 12, 18)
	label.TextStrokeTransparency = 0.08
	label.Parent = bb

	TweenService:Create(
		anchor,
		TweenInfo.new(0.85, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Position = anchor.Position + Vector3.new(0, 3.6, 0) }
	):Play()

	task.delay(0.45, function()
		if label.Parent then
			TweenService:Create(
				label,
				TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{ TextTransparency = 1, TextStrokeTransparency = 1 }
			):Play()
		end
	end)

	Debris:AddItem(anchor, 0.95)
end

-- === ПРЕВЬЮ ТРАЕКТОРИИ (маленькие неоновые точки + индикатор силы) ===
local previewFolder = Instance.new("Folder")
previewFolder.Name = "DartTrajectoryPreview"
previewFolder.Parent = workspace

local previewDots: { Part } = {}
for i = 1, Config.PREVIEW_DOT_COUNT do
	local alpha = (i - 1) / math.max(1, Config.PREVIEW_DOT_COUNT - 1)
	local sizeVal = 0.48 * (1 - alpha * 0.52)

	local dot = Instance.new("Part")
	dot.Name = "Dot_" .. tostring(i)
	dot.Shape = Enum.PartType.Ball
	dot.Size = Vector3.new(sizeVal, sizeVal, sizeVal)
	dot.Color = Config.PREVIEW_COLOR
	dot.Material = Enum.Material.Neon
	dot.Anchored = true
	dot.CanCollide = false
	dot.CastShadow = false
	dot.Transparency = 1
	dot.Parent = previewFolder

	table.insert(previewDots, dot)
end

local powerAnchor = Instance.new("Part")
powerAnchor.Name = "AimPowerIndicator"
powerAnchor.Size = Vector3.new(0.2, 0.2, 0.2)
powerAnchor.Anchored = true
powerAnchor.CanCollide = false
powerAnchor.Transparency = 1
powerAnchor.Parent = previewFolder

local powerGui = Instance.new("BillboardGui")
powerGui.Size = UDim2.fromOffset(96, 36)
powerGui.AlwaysOnTop = true
powerGui.Enabled = false
powerGui.Parent = powerAnchor

local powerCard = Instance.new("Frame")
powerCard.Size = UDim2.fromScale(1, 1)
powerCard.BackgroundColor3 = Color3.fromRGB(18, 18, 28)
powerCard.BackgroundTransparency = 0.16
powerCard.Parent = powerGui
local pCorner = Instance.new("UICorner")
pCorner.CornerRadius = UDim.new(0, 8)
pCorner.Parent = powerCard
local pStroke = Instance.new("UIStroke")
pStroke.Color = Color3.fromRGB(176, 86, 238)
pStroke.Thickness = 1.6
pStroke.Parent = powerCard

local powerText = Instance.new("TextLabel")
powerText.Size = UDim2.new(1, 0, 0.62, 0)
powerText.BackgroundTransparency = 1
powerText.Font = Enum.Font.GothamBlack
powerText.TextSize = 14
powerText.TextColor3 = Color3.fromRGB(238, 232, 248)
powerText.Text = "50%"
powerText.Parent = powerCard

local powerBarBg = Instance.new("Frame")
powerBarBg.Size = UDim2.new(1, -12, 0, 6)
powerBarBg.Position = UDim2.new(0, 6, 1, -10)
powerBarBg.BackgroundColor3 = Color3.fromRGB(36, 36, 52)
powerBarBg.BorderSizePixel = 0
powerBarBg.Parent = powerCard
local pbCorner = Instance.new("UICorner")
pbCorner.CornerRadius = UDim.new(1, 0)
pbCorner.Parent = powerBarBg

local powerBarFill = Instance.new("Frame")
powerBarFill.Size = UDim2.fromScale(0.5, 1)
powerBarFill.BackgroundColor3 = Color3.fromRGB(176, 86, 238)
powerBarFill.BorderSizePixel = 0
powerBarFill.Parent = powerBarBg
local pbfCorner = Instance.new("UICorner")
pbfCorner.CornerRadius = UDim.new(1, 0)
pbfCorner.Parent = powerBarFill

local function setPreviewVisible(visible: boolean)
	powerGui.Enabled = visible
	for i, dot in ipairs(previewDots) do
		if visible then
			local alpha = (i - 1) / math.max(1, #previewDots - 1)
			dot.Transparency = 0.08 + alpha * 0.56
		else
			dot.Transparency = 1
		end
	end
end

local function updateTrajectoryPreview()
	local origin = getThrowOrigin()
	for i, dot in ipairs(previewDots) do
		local t = i * Config.PREVIEW_TIME_STEP
		dot.Position = Config.SampleTrajectory(origin, smoothedAimVelocity, t)
	end

	local speed = smoothedAimVelocity.Magnitude
	local ratio = math.clamp(
		(speed - Config.MIN_LAUNCH_SPEED) / math.max(1, Config.MAX_LAUNCH_SPEED - Config.MIN_LAUNCH_SPEED),
		0,
		1
	)
	local pct = math.floor(ratio * 100 + 0.5)
	powerAnchor.Position = origin + Vector3.new(-0.5, 3.0, 0.8)
	powerText.Text = string.format("%d%%", pct)
	powerBarFill.Size = UDim2.fromScale(math.max(0.05, ratio), 1)

	local barColor = if ratio > 0.8
		then Color3.fromRGB(235, 82, 72)
		elseif ratio > 0.45 then Color3.fromRGB(236, 188, 56)
		else Color3.fromRGB(176, 86, 238)
	powerBarFill.BackgroundColor3 = barColor
	pStroke.Color = barColor

	local bucket = math.floor(ratio * 10)
	if bucket ~= lastPowerTickBucket then
		lastPowerTickBucket = bucket
		SoundManager.Play("AimTick", ratio * 0.35)
	end
end

-- === ИНТЕРФЕЙС (HUD + МАГАЗИН + НАСТРОЙКИ + TRIALS) ===
local oldGui = playerGui:FindFirstChild("DartAlleyHUD")
if oldGui then
	oldGui:Destroy()
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "DartAlleyHUD"
screenGui.ResetOnSpawn = false
screenGui.IgnoreGuiInset = false
screenGui.Parent = playerGui

local function addCorner(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
end

local function addStroke(parent: Instance, color: Color3, thickness: number, transparency: number?): UIStroke
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness
	s.Transparency = transparency or 0
	s.Parent = parent
	return s
end

-- === ЛЕВЫЙ ВЕРХ: КНОПКА "МАГАЗИН" + КАРТОЧКИ TRIALS ===
local leftTop = Instance.new("Frame")
leftTop.Name = "LeftTop"
leftTop.Size = UDim2.fromOffset(220, 200)
leftTop.Position = UDim2.fromOffset(16, 12)
leftTop.BackgroundTransparency = 1
leftTop.Parent = screenGui

-- Кнопка "Магазин" в тёмно-золотом стиле
local shopOpenBtn = Instance.new("TextButton")
shopOpenBtn.Name = "ShopButton"
shopOpenBtn.Size = UDim2.fromOffset(186, 48)
shopOpenBtn.Position = UDim2.fromOffset(0, 4)
shopOpenBtn.BackgroundColor3 = Color3.fromRGB(32, 26, 20)
shopOpenBtn.BackgroundTransparency = 0.08
shopOpenBtn.Font = Enum.Font.GothamBlack
shopOpenBtn.TextSize = 16
shopOpenBtn.TextColor3 = Color3.fromRGB(246, 208, 92)
shopOpenBtn.Text = "МАГАЗИН ДРОТИКОВ"
shopOpenBtn.Parent = leftTop
addCorner(shopOpenBtn, 12)
addStroke(shopOpenBtn, Color3.fromRGB(224, 178, 56), 2)

-- Индикатор активного дротика прямо под кнопкой Магазина
local equippedBadge = Instance.new("TextLabel")
equippedBadge.Size = UDim2.fromOffset(186, 20)
equippedBadge.Position = UDim2.fromOffset(2, 54)
equippedBadge.BackgroundTransparency = 1
equippedBadge.Font = Enum.Font.GothamBold
equippedBadge.TextSize = 11
equippedBadge.TextXAlignment = Enum.TextXAlignment.Left
equippedBadge.TextColor3 = Color3.fromRGB(196, 204, 224)
equippedBadge.Text = "Надето: Обычный дротик (1 HP)"
equippedBadge.Parent = leftTop

-- Карточки Trials под магазином
local trialsPanel = Instance.new("Frame")
trialsPanel.Name = "TrialsPanel"
trialsPanel.Size = UDim2.fromOffset(186, 118)
trialsPanel.Position = UDim2.fromOffset(0, 80)
trialsPanel.BackgroundTransparency = 1
trialsPanel.Parent = leftTop

local trialsLayout = Instance.new("UIListLayout")
trialsLayout.Padding = UDim.new(0, 8)
trialsLayout.Parent = trialsPanel

local function createTrialCard(modeId: Config.GameMode, title: string, subtitle: string, rewardText: string, accentColor: Color3)
	local card = Instance.new("TextButton")
	card.Name = "Card_" .. modeId
	card.Size = UDim2.fromOffset(186, 52)
	card.BackgroundColor3 = Color3.fromRGB(20, 20, 32)
	card.BackgroundTransparency = 0.14
	card.AutoButtonColor = false
	card.Text = ""
	card.Parent = trialsPanel
	addCorner(card, 11)
	addStroke(card, accentColor, 1.5, 0.25)

	local strip = Instance.new("Frame")
	strip.Size = UDim2.new(0, 4, 1, -12)
	strip.Position = UDim2.fromOffset(6, 6)
	strip.BackgroundColor3 = accentColor
	strip.BorderSizePixel = 0
	strip.Parent = card
	addCorner(strip, 4)

	local titleLbl = Instance.new("TextLabel")
	titleLbl.Size = UDim2.new(1, -22, 0, 18)
	titleLbl.Position = UDim2.fromOffset(16, 4)
	titleLbl.BackgroundTransparency = 1
	titleLbl.Font = Enum.Font.GothamBlack
	titleLbl.TextSize = 12
	titleLbl.TextXAlignment = Enum.TextXAlignment.Left
	titleLbl.TextColor3 = accentColor
	titleLbl.Text = title
	titleLbl.Parent = card

	local subLbl = Instance.new("TextLabel")
	subLbl.Size = UDim2.new(1, -22, 0, 13)
	subLbl.Position = UDim2.fromOffset(16, 22)
	subLbl.BackgroundTransparency = 1
	subLbl.Font = Enum.Font.GothamMedium
	subLbl.TextSize = 10
	subLbl.TextXAlignment = Enum.TextXAlignment.Left
	subLbl.TextColor3 = Color3.fromRGB(204, 210, 226)
	subLbl.Text = subtitle
	subLbl.Parent = card

	local rewLbl = Instance.new("TextLabel")
	rewLbl.Size = UDim2.new(1, -22, 0, 13)
	rewLbl.Position = UDim2.fromOffset(16, 36)
	rewLbl.BackgroundTransparency = 1
	rewLbl.Font = Enum.Font.GothamBold
	rewLbl.TextSize = 10
	rewLbl.TextXAlignment = Enum.TextXAlignment.Left
	rewLbl.TextColor3 = Color3.fromRGB(238, 198, 72)
	rewLbl.Text = rewardText
	rewLbl.Parent = card

	card.Activated:Connect(function()
		SoundManager.Play("UiClick")
		startTrialRemote:FireServer(modeId)
	end)
end

createTrialCard("ScoreTrial", "SCORE TRIAL", "5 дротиков • Цель 250", "Награда: +200 монет", Color3.fromRGB(78, 198, 232))
createTrialCard("BossTrial", "BOSS TRIAL", "8 дротиков • Босс 18 HP", "Награда: +350 монет", Color3.fromRGB(224, 78, 128))

-- === ОКНО МАГАЗИНА (тёмный неоново-золотой стиль) ===
local shopOverlay = Instance.new("TextButton")
shopOverlay.Name = "ShopOverlay"
shopOverlay.Size = UDim2.fromScale(1, 1)
shopOverlay.BackgroundColor3 = Color3.fromRGB(8, 8, 14)
shopOverlay.BackgroundTransparency = 0.42
shopOverlay.AutoButtonColor = false
shopOverlay.Text = ""
shopOverlay.Visible = false
shopOverlay.ZIndex = 20
shopOverlay.Parent = screenGui

local shopModal = Instance.new("Frame")
shopModal.Name = "ShopModal"
shopModal.AnchorPoint = Vector2.new(0.5, 0.5)
shopModal.Size = UDim2.fromOffset(580, 410)
shopModal.Position = UDim2.fromScale(0.5, 0.5)
shopModal.BackgroundColor3 = Color3.fromRGB(18, 18, 28)
shopModal.BackgroundTransparency = 0.04
shopModal.ZIndex = 21
shopModal.Parent = shopOverlay
addCorner(shopModal, 18)
addStroke(shopModal, Color3.fromRGB(226, 178, 56), 2.2)

local shopHeader = Instance.new("TextLabel")
shopHeader.Size = UDim2.new(1, -120, 0, 36)
shopHeader.Position = UDim2.fromOffset(20, 14)
shopHeader.BackgroundTransparency = 1
shopHeader.Font = Enum.Font.GothamBlack
shopHeader.TextSize = 22
shopHeader.TextXAlignment = Enum.TextXAlignment.Left
shopHeader.TextColor3 = Color3.fromRGB(246, 208, 92)
shopHeader.Text = "МАГАЗИН ДРОТИКОВ"
shopHeader.ZIndex = 22
shopHeader.Parent = shopModal

local shopCloseBtn = Instance.new("TextButton")
shopCloseBtn.Size = UDim2.fromOffset(92, 34)
shopCloseBtn.Position = UDim2.new(1, -108, 0, 14)
shopCloseBtn.BackgroundColor3 = Color3.fromRGB(48, 34, 42)
shopCloseBtn.Font = Enum.Font.GothamBlack
shopCloseBtn.TextSize = 13
shopCloseBtn.TextColor3 = Color3.fromRGB(245, 225, 230)
shopCloseBtn.Text = "Закрыть"
shopCloseBtn.ZIndex = 22
shopCloseBtn.Parent = shopModal
addCorner(shopCloseBtn, 10)
addStroke(shopCloseBtn, Color3.fromRGB(190, 96, 112), 1.4)

local shopToast = Instance.new("TextLabel")
shopToast.Size = UDim2.new(1, -40, 0, 20)
shopToast.Position = UDim2.fromOffset(20, 52)
shopToast.BackgroundTransparency = 1
shopToast.Font = Enum.Font.GothamBold
shopToast.TextSize = 13
shopToast.TextXAlignment = Enum.TextXAlignment.Left
shopToast.TextColor3 = Color3.fromRGB(124, 236, 162)
shopToast.Text = "Выбери или купи более мощный дротик!"
shopToast.ZIndex = 22
shopToast.Parent = shopModal

local shopGridHolder = Instance.new("ScrollingFrame")
shopGridHolder.Size = UDim2.new(1, -32, 1, -90)
shopGridHolder.Position = UDim2.fromOffset(16, 78)
shopGridHolder.BackgroundTransparency = 1
shopGridHolder.BorderSizePixel = 0
shopGridHolder.ScrollBarThickness = 5
shopGridHolder.CanvasSize = UDim2.fromOffset(0, 340)
shopGridHolder.ZIndex = 22
shopGridHolder.Parent = shopModal

local shopGrid = Instance.new("UIGridLayout")
shopGrid.CellSize = UDim2.fromOffset(264, 102)
shopGrid.CellPadding = UDim2.fromOffset(12, 12)
shopGrid.SortOrder = Enum.SortOrder.LayoutOrder
shopGrid.Parent = shopGridHolder

type ShopCardUI = {
	Frame: Frame,
	Stroke: UIStroke,
	ActionBtn: TextButton,
	ActionStroke: UIStroke,
}
local shopCards: { [Config.DartTypeId]: ShopCardUI } = {}

for orderIdx, dartId in ipairs(Config.DART_ORDER) do
	local spec = Config.DART_TYPES[dartId]
	local card = Instance.new("Frame")
	card.Name = "ShopCard_" .. dartId
	card.LayoutOrder = orderIdx
	card.BackgroundColor3 = Color3.fromRGB(24, 24, 38)
	card.ZIndex = 23
	card.Parent = shopGridHolder
	addCorner(card, 12)
	local cardStroke = addStroke(card, if dartId == "Strong" then Color3.fromRGB(232, 182, 52) else Color3.fromRGB(64, 68, 96), 1.6)

	local badge = Instance.new("Frame")
	badge.Size = UDim2.fromOffset(44, 44)
	badge.Position = UDim2.fromOffset(10, 12)
	badge.BackgroundColor3 = spec.BodyColor
	badge.ZIndex = 24
	badge.Parent = card
	addCorner(badge, 10)
	addStroke(badge, spec.Color, 2)

	local badgeTag = Instance.new("TextLabel")
	badgeTag.Size = UDim2.fromScale(1, 1)
	badgeTag.BackgroundTransparency = 1
	badgeTag.Font = Enum.Font.GothamBlack
	badgeTag.TextSize = 13
	badgeTag.TextColor3 = spec.Color
	badgeTag.Text = spec.ShortTag
	badgeTag.ZIndex = 25
	badgeTag.Parent = badge

	local titleLbl = Instance.new("TextLabel")
	titleLbl.Size = UDim2.new(1, -68, 0, 20)
	titleLbl.Position = UDim2.fromOffset(62, 10)
	titleLbl.BackgroundTransparency = 1
	titleLbl.Font = Enum.Font.GothamBlack
	titleLbl.TextSize = 14
	titleLbl.TextXAlignment = Enum.TextXAlignment.Left
	titleLbl.TextColor3 = if dartId == "Strong" then Color3.fromRGB(248, 212, 92) else Color3.fromRGB(238, 242, 252)
	titleLbl.Text = spec.Name
	titleLbl.ZIndex = 24
	titleLbl.Parent = card

	local descLbl = Instance.new("TextLabel")
	descLbl.Size = UDim2.new(1, -68, 0, 28)
	descLbl.Position = UDim2.fromOffset(62, 30)
	descLbl.BackgroundTransparency = 1
	descLbl.Font = Enum.Font.GothamMedium
	descLbl.TextSize = 11
	descLbl.TextWrapped = true
	descLbl.TextXAlignment = Enum.TextXAlignment.Left
	descLbl.TextYAlignment = Enum.TextYAlignment.Top
	descLbl.TextColor3 = Color3.fromRGB(184, 192, 214)
	descLbl.Text = spec.Description
	descLbl.ZIndex = 24
	descLbl.Parent = card

	local actionBtn = Instance.new("TextButton")
	actionBtn.Name = "ActionBtn"
	actionBtn.Size = UDim2.new(1, -20, 0, 28)
	actionBtn.Position = UDim2.new(0, 10, 1, -36)
	actionBtn.BackgroundColor3 = Color3.fromRGB(48, 42, 24)
	actionBtn.Font = Enum.Font.GothamBlack
	actionBtn.TextSize = 13
	actionBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	actionBtn.Text = if spec.Price > 0 then string.format("Купить (%d)", spec.Price) else "Надето"
	actionBtn.ZIndex = 24
	actionBtn.Parent = card
	addCorner(actionBtn, 8)
	local actionStroke = addStroke(actionBtn, Color3.fromRGB(224, 178, 56), 1.4)

	actionBtn.Activated:Connect(function()
		SoundManager.Play("UiClick")
		selectOrBuyDartRemote:FireServer(dartId)
	end)

	shopCards[dartId] = {
		Frame = card,
		Stroke = cardStroke,
		ActionBtn = actionBtn,
		ActionStroke = actionStroke,
	}
end

local function setShopOpen(open: boolean)
	isShopOpen = open
	shopOverlay.Visible = open
	if open then
		isPointerDown = false
		isAimActive = false
		setPreviewVisible(false)
	end
end

shopOpenBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	setShopOpen(not isShopOpen)
end)
shopCloseBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	setShopOpen(false)
end)
shopOverlay.Activated:Connect(function()
	SoundManager.Play("UiClick")
	setShopOpen(false)
end)

local function refreshShopUI()
	local eqSpec = Config.DART_TYPES[equippedDart]
	if eqSpec then
		equippedBadge.Text = string.format("Надето: %s (%d HP)", eqSpec.Name, eqSpec.Damage)
	end

	for _, dartId in ipairs(Config.DART_ORDER) do
		local spec = Config.DART_TYPES[dartId]
		local ui = shopCards[dartId]
		if not ui then
			continue
		end
		local isUnlocked = unlockedDarts[dartId] == true
		local isEquipped = equippedDart == dartId

		if isEquipped then
			ui.ActionBtn.Text = "Надето"
			ui.ActionBtn.BackgroundColor3 = Color3.fromRGB(34, 96, 62)
			ui.ActionStroke.Color = Color3.fromRGB(98, 224, 148)
			ui.Stroke.Color = Color3.fromRGB(98, 224, 148)
		elseif isUnlocked then
			ui.ActionBtn.Text = "Надеть"
			ui.ActionBtn.BackgroundColor3 = Color3.fromRGB(52, 46, 86)
			ui.ActionStroke.Color = Color3.fromRGB(168, 134, 242)
			ui.Stroke.Color = Color3.fromRGB(94, 98, 136)
		else
			ui.ActionBtn.Text = string.format("Купить (%d)", spec.Price)
			local canAfford = currentCoins >= spec.Price
			ui.ActionBtn.BackgroundColor3 = if canAfford then Color3.fromRGB(132, 92, 24) else Color3.fromRGB(36, 32, 44)
			ui.ActionStroke.Color = if canAfford then Color3.fromRGB(242, 198, 68) else Color3.fromRGB(94, 78, 86)
			ui.Stroke.Color = if dartId == "Strong" then Color3.fromRGB(224, 174, 52) else Color3.fromRGB(64, 68, 96)
		end
	end
end

-- === ВЕРХНИЙ ЦЕНТР: УРОВЕНЬ, КОМБО, ПОЛОСКА TRIAL / BOSS ===
local centerTop = Instance.new("Frame")
centerTop.Name = "CenterTop"
centerTop.Size = UDim2.fromOffset(300, 110)
centerTop.Position = UDim2.new(0.5, -150, 0, 10)
centerTop.BackgroundTransparency = 1
centerTop.Parent = screenGui

local levelPill = Instance.new("Frame")
levelPill.Size = UDim2.fromOffset(170, 32)
levelPill.Position = UDim2.new(0.5, -85, 0, 2)
levelPill.BackgroundColor3 = Color3.fromRGB(20, 20, 32)
levelPill.BackgroundTransparency = 0.14
levelPill.Parent = centerTop
addCorner(levelPill, 10)
addStroke(levelPill, Color3.fromRGB(142, 108, 224), 1.6)

local levelLabel = Instance.new("TextLabel")
levelLabel.Size = UDim2.fromScale(1, 1)
levelLabel.BackgroundTransparency = 1
levelLabel.Font = Enum.Font.GothamBlack
levelLabel.TextSize = 15
levelLabel.TextColor3 = Color3.fromRGB(235, 240, 252)
levelLabel.Text = "УРОВЕНЬ 1"
levelLabel.Parent = levelPill

local comboLabel = Instance.new("TextLabel")
comboLabel.Name = "ComboLabel"
comboLabel.Size = UDim2.fromOffset(220, 34)
comboLabel.Position = UDim2.new(0.5, -110, 0, 38)
comboLabel.BackgroundTransparency = 1
comboLabel.Font = Enum.Font.GothamBlack
comboLabel.TextSize = 24
comboLabel.TextColor3 = Color3.fromRGB(246, 204, 66)
comboLabel.TextStrokeColor3 = Color3.fromRGB(24, 16, 36)
comboLabel.TextStrokeTransparency = 0.12
comboLabel.Text = ""
comboLabel.Visible = false
comboLabel.Parent = centerTop
local comboScale = Instance.new("UIScale")
comboScale.Scale = 1
comboScale.Parent = comboLabel

local trialHud = Instance.new("Frame")
trialHud.Name = "TrialHUD"
trialHud.Size = UDim2.fromOffset(286, 56)
trialHud.Position = UDim2.new(0.5, -143, 0, 38)
trialHud.BackgroundColor3 = Color3.fromRGB(20, 18, 34)
trialHud.BackgroundTransparency = 0.12
trialHud.Visible = false
trialHud.Parent = centerTop
addCorner(trialHud, 12)
local trialHudStroke = addStroke(trialHud, Color3.fromRGB(224, 78, 128), 1.8)

local trialInfoLabel = Instance.new("TextLabel")
trialInfoLabel.Size = UDim2.new(1, -68, 0, 22)
trialInfoLabel.Position = UDim2.fromOffset(10, 5)
trialInfoLabel.BackgroundTransparency = 1
trialInfoLabel.Font = Enum.Font.GothamBlack
trialInfoLabel.TextSize = 13
trialInfoLabel.TextXAlignment = Enum.TextXAlignment.Left
trialInfoLabel.TextColor3 = Color3.fromRGB(245, 236, 245)
trialInfoLabel.Text = "БОСС HP: 18/18 • Дротики: 8"
trialInfoLabel.Parent = trialHud

local exitTrialBtn = Instance.new("TextButton")
exitTrialBtn.Size = UDim2.fromOffset(54, 22)
exitTrialBtn.Position = UDim2.new(1, -60, 0, 5)
exitTrialBtn.BackgroundColor3 = Color3.fromRGB(62, 38, 66)
exitTrialBtn.Font = Enum.Font.GothamBold
exitTrialBtn.TextSize = 11
exitTrialBtn.TextColor3 = Color3.fromRGB(245, 220, 230)
exitTrialBtn.Text = "Выйти"
exitTrialBtn.Parent = trialHud
addCorner(exitTrialBtn, 6)
exitTrialBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	startTrialRemote:FireServer("Normal")
end)

local trialBarBg = Instance.new("Frame")
trialBarBg.Size = UDim2.new(1, -20, 0, 12)
trialBarBg.Position = UDim2.new(0, 10, 1, -20)
trialBarBg.BackgroundColor3 = Color3.fromRGB(36, 32, 52)
trialBarBg.BorderSizePixel = 0
trialBarBg.Parent = trialHud
addCorner(trialBarBg, 6)

local trialBarFill = Instance.new("Frame")
trialBarFill.Size = UDim2.fromScale(1, 1)
trialBarFill.BackgroundColor3 = Color3.fromRGB(224, 78, 128)
trialBarFill.BorderSizePixel = 0
trialBarFill.Parent = trialBarBg
addCorner(trialBarFill, 6)

local bannerFrame = Instance.new("Frame")
bannerFrame.Name = "CenterBanner"
bannerFrame.Size = UDim2.fromOffset(420, 86)
bannerFrame.Position = UDim2.new(0.5, -210, 0.32, 0)
bannerFrame.BackgroundColor3 = Color3.fromRGB(18, 18, 32)
bannerFrame.BackgroundTransparency = 0.08
bannerFrame.Visible = false
bannerFrame.Parent = screenGui
addCorner(bannerFrame, 18)
local bannerStroke = addStroke(bannerFrame, Color3.fromRGB(115, 235, 162), 2.5)

local bannerTitle = Instance.new("TextLabel")
bannerTitle.Size = UDim2.new(1, -16, 0, 44)
bannerTitle.Position = UDim2.fromOffset(8, 8)
bannerTitle.BackgroundTransparency = 1
bannerTitle.Font = Enum.Font.GothamBlack
bannerTitle.TextSize = 28
bannerTitle.TextColor3 = Color3.fromRGB(120, 238, 168)
bannerTitle.Text = "LEVEL COMPLETE!"
bannerTitle.Parent = bannerFrame

local bannerSub = Instance.new("TextLabel")
bannerSub.Size = UDim2.new(1, -16, 0, 24)
bannerSub.Position = UDim2.fromOffset(8, 52)
bannerSub.BackgroundTransparency = 1
bannerSub.Font = Enum.Font.GothamBold
bannerSub.TextSize = 15
bannerSub.TextColor3 = Color3.fromRGB(246, 212, 92)
bannerSub.Text = "+65 монет • Следующая волна..."
bannerSub.Parent = bannerFrame

local bannerNonce = 0
local function showCenterBanner(title: string, subtitle: string, color: Color3, duration: number)
	bannerNonce += 1
	local myNonce = bannerNonce
	bannerTitle.Text = title
	bannerTitle.TextColor3 = color
	bannerSub.Text = subtitle
	bannerStroke.Color = color
	bannerFrame.Visible = true
	task.delay(duration, function()
		if bannerNonce == myNonce then
			bannerFrame.Visible = false
		end
	end)
end

-- === ПРАВЫЙ ВЕРХНИЙ УГОЛ: МОНЕТЫ, СБРОС, НАСТРОЙКИ ===
local rightTop = Instance.new("Frame")
rightTop.Name = "RightTop"
rightTop.Size = UDim2.fromOffset(330, 56)
rightTop.Position = UDim2.new(1, -346, 0, 12)
rightTop.BackgroundTransparency = 1
rightTop.Parent = screenGui

local coinPill = Instance.new("Frame")
coinPill.Size = UDim2.fromOffset(162, 48)
coinPill.Position = UDim2.fromOffset(0, 4)
coinPill.BackgroundColor3 = Color3.fromRGB(22, 20, 32)
coinPill.Parent = rightTop
addCorner(coinPill, 14)
addStroke(coinPill, Color3.fromRGB(226, 178, 56), 2)
local coinScale = Instance.new("UIScale")
coinScale.Scale = 1
coinScale.Parent = coinPill

local coinDot = Instance.new("Frame")
coinDot.Size = UDim2.fromOffset(30, 30)
coinDot.Position = UDim2.new(0, 9, 0.5, -15)
coinDot.BackgroundColor3 = Color3.fromRGB(238, 192, 52)
coinDot.Parent = coinPill
addCorner(coinDot, 99)
local coinStar = Instance.new("TextLabel")
coinStar.Size = UDim2.fromScale(1, 1)
coinStar.BackgroundTransparency = 1
coinStar.Font = Enum.Font.GothamBlack
coinStar.TextSize = 18
coinStar.TextColor3 = Color3.fromRGB(92, 52, 8)
coinStar.Text = "$"
coinStar.Parent = coinDot

local coinValueLabel = Instance.new("TextLabel")
coinValueLabel.Size = UDim2.new(1, -48, 1, 0)
coinValueLabel.Position = UDim2.fromOffset(44, 0)
coinValueLabel.BackgroundTransparency = 1
coinValueLabel.Font = Enum.Font.GothamBlack
coinValueLabel.TextSize = 22
coinValueLabel.TextXAlignment = Enum.TextXAlignment.Left
coinValueLabel.TextColor3 = Color3.fromRGB(246, 212, 92)
coinValueLabel.Text = "0"
coinValueLabel.Parent = coinPill

local resetBtn = Instance.new("TextButton")
resetBtn.Size = UDim2.fromOffset(100, 48)
resetBtn.Position = UDim2.fromOffset(170, 4)
resetBtn.BackgroundColor3 = Color3.fromRGB(96, 52, 182)
resetBtn.Font = Enum.Font.GothamBlack
resetBtn.TextSize = 14
resetBtn.TextColor3 = Color3.fromRGB(248, 248, 255)
resetBtn.Text = "Сброс"
resetBtn.Parent = rightTop
addCorner(resetBtn, 14)
addStroke(resetBtn, Color3.fromRGB(186, 148, 240), 1.6)
resetBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	resetRoundRemote:FireServer()
end)

local settingsBtn = Instance.new("TextButton")
settingsBtn.Size = UDim2.fromOffset(48, 48)
settingsBtn.Position = UDim2.fromOffset(278, 4)
settingsBtn.BackgroundColor3 = Color3.fromRGB(28, 30, 46)
settingsBtn.Font = Enum.Font.GothamBlack
settingsBtn.TextSize = 15
settingsBtn.TextColor3 = Color3.fromRGB(215, 224, 245)
settingsBtn.Text = "SET"
settingsBtn.Parent = rightTop
addCorner(settingsBtn, 14)
addStroke(settingsBtn, Color3.fromRGB(108, 120, 162), 1.6)

-- === ПАНЕЛЬ НАСТРОЕК ===
local settingsPanel = Instance.new("Frame")
settingsPanel.Name = "SettingsPanel"
settingsPanel.Size = UDim2.fromOffset(276, 198)
settingsPanel.Position = UDim2.new(1, -292, 0, 70)
settingsPanel.BackgroundColor3 = Color3.fromRGB(18, 20, 32)
settingsPanel.BackgroundTransparency = 0.04
settingsPanel.Visible = false
settingsPanel.ZIndex = 10
settingsPanel.Parent = screenGui
addCorner(settingsPanel, 16)
addStroke(settingsPanel, Color3.fromRGB(145, 92, 232), 1.8)

local settingsTitle = Instance.new("TextLabel")
settingsTitle.Size = UDim2.new(1, -24, 0, 26)
settingsTitle.Position = UDim2.fromOffset(14, 10)
settingsTitle.BackgroundTransparency = 1
settingsTitle.Font = Enum.Font.GothamBlack
settingsTitle.TextSize = 16
settingsTitle.TextXAlignment = Enum.TextXAlignment.Left
settingsTitle.TextColor3 = Color3.fromRGB(238, 242, 252)
settingsTitle.Text = "НАСТРОЙКИ"
settingsTitle.ZIndex = 11
settingsTitle.Parent = settingsPanel

local function createSlider(
	parent: Instance,
	yPos: number,
	title: string,
	initialAlpha: number,
	formatValue: (number) -> string,
	onChange: (number) -> (),
	onCommit: ((number) -> ())?
): ( (number) -> () )
	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(1, -28, 0, 18)
	lbl.Position = UDim2.fromOffset(14, yPos)
	lbl.BackgroundTransparency = 1
	lbl.Font = Enum.Font.GothamBold
	lbl.TextSize = 12
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.TextColor3 = Color3.fromRGB(205, 214, 236)
	lbl.Text = title .. ": " .. formatValue(initialAlpha)
	lbl.ZIndex = 11
	lbl.Parent = parent

	local track = Instance.new("TextButton")
	track.Size = UDim2.new(1, -28, 0, 18)
	track.Position = UDim2.fromOffset(14, yPos + 20)
	track.BackgroundColor3 = Color3.fromRGB(36, 40, 60)
	track.AutoButtonColor = false
	track.Text = ""
	track.ZIndex = 11
	track.Parent = parent
	addCorner(track, 9)

	local fill = Instance.new("Frame")
	fill.Size = UDim2.fromScale(math.clamp(initialAlpha, 0, 1), 1)
	fill.BackgroundColor3 = Color3.fromRGB(156, 82, 235)
	fill.BorderSizePixel = 0
	fill.ZIndex = 12
	fill.Parent = track
	addCorner(fill, 9)

	local knob = Instance.new("Frame")
	knob.AnchorPoint = Vector2.new(0.5, 0.5)
	knob.Size = UDim2.fromOffset(22, 22)
	knob.Position = UDim2.fromScale(math.clamp(initialAlpha, 0, 1), 0.5)
	knob.BackgroundColor3 = Color3.fromRGB(245, 245, 252)
	knob.ZIndex = 13
	knob.Parent = track
	addCorner(knob, 99)

	local dragging = false
	local currentAlpha = math.clamp(initialAlpha, 0, 1)

	local function setVisualAlpha(a: number)
		currentAlpha = math.clamp(a, 0, 1)
		fill.Size = UDim2.fromScale(currentAlpha, 1)
		knob.Position = UDim2.fromScale(currentAlpha, 0.5)
		lbl.Text = title .. ": " .. formatValue(currentAlpha)
	end

	local function updateFromScreenX(screenX: number)
		local rel = (screenX - track.AbsolutePosition.X) / math.max(1, track.AbsoluteSize.X)
		setVisualAlpha(rel)
		onChange(currentAlpha)
	end

	track.InputBegan:Connect(function(input: InputObject)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			updateFromScreenX(input.Position.X)
		end
	end)

	UserInputService.InputChanged:Connect(function(input: InputObject)
		if not dragging then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
			updateFromScreenX(input.Position.X)
		end
	end)

	UserInputService.InputEnded:Connect(function(input: InputObject)
		if not dragging then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = false
			if onCommit then
				onCommit(currentAlpha)
			end
		end
	end)

	return setVisualAlpha
end

local function sensToAlpha(sens: number): number
	return (sens - Config.MIN_SENSITIVITY) / (Config.MAX_SENSITIVITY - Config.MIN_SENSITIVITY)
end
local function alphaToSens(alpha: number): number
	return math.round((Config.MIN_SENSITIVITY + alpha * (Config.MAX_SENSITIVITY - Config.MIN_SENSITIVITY)) * 10) / 10
end

local setSensSliderVisual = createSlider(
	settingsPanel,
	44,
	"Чувствительность",
	sensToAlpha(throwSensitivity),
	function(a)
		return string.format("%.1fx", alphaToSens(a))
	end,
	function(a)
		throwSensitivity = alphaToSens(a)
	end,
	function(a)
		throwSensitivity = alphaToSens(a)
		saveSettingsRemote:FireServer(throwSensitivity)
	end
)

createSlider(
	settingsPanel,
	96,
	"Громкость звука",
	SoundManager.GetMasterVolume(),
	function(a)
		return string.format("%d%%", math.floor(a * 100 + 0.5))
	end,
	function(a)
		SoundManager.SetMasterVolume(a)
	end,
	nil
)

local muteBtn = Instance.new("TextButton")
muteBtn.Size = UDim2.new(1, -28, 0, 34)
muteBtn.Position = UDim2.fromOffset(14, 150)
muteBtn.BackgroundColor3 = Color3.fromRGB(38, 122, 78)
muteBtn.Font = Enum.Font.GothamBlack
muteBtn.TextSize = 14
muteBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
muteBtn.Text = "Звук: ВКЛ"
muteBtn.ZIndex = 11
muteBtn.Parent = settingsPanel
addCorner(muteBtn, 10)

muteBtn.Activated:Connect(function()
	local newMuted = not SoundManager.IsMuted()
	SoundManager.SetMuted(newMuted)
	if newMuted then
		muteBtn.Text = "Звук: ВЫКЛ"
		muteBtn.BackgroundColor3 = Color3.fromRGB(142, 48, 56)
	else
		muteBtn.Text = "Звук: ВКЛ"
		muteBtn.BackgroundColor3 = Color3.fromRGB(38, 122, 78)
		SoundManager.Play("UiClick")
	end
end)

settingsBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	settingsPanel.Visible = not settingsPanel.Visible
end)

local hintPill = Instance.new("Frame")
hintPill.Size = UDim2.fromOffset(480, 32)
hintPill.Position = UDim2.new(0.5, -240, 1, -44)
hintPill.BackgroundColor3 = Color3.fromRGB(18, 18, 28)
hintPill.BackgroundTransparency = 0.25
hintPill.Parent = screenGui
addCorner(hintPill, 16)
addStroke(hintPill, Color3.fromRGB(196, 154, 62), 1.2, 0.4)

local hintLabel = Instance.new("TextLabel")
hintLabel.Size = UDim2.fromScale(1, 1)
hintLabel.BackgroundTransparency = 1
hintLabel.Font = Enum.Font.GothamBold
hintLabel.TextSize = 13
hintLabel.TextColor3 = Color3.fromRGB(224, 228, 240)
hintLabel.Text = "Зажми ЛКМ / экран, потяни для прицеливания и отпусти • Накопи 100 монет на Сильный дротик!"
hintLabel.Parent = hintPill

-- === ОБНОВЛЕНИЕ UI ПО СОБЫТИЯМ СЕРВЕРА ===
local function setCoinsDisplay(newCoins: number, animate: boolean)
	currentCoins = newCoins
	coinValueLabel.Text = tostring(newCoins)
	refreshShopUI()
	if animate then
		coinScale.Scale = 1.15
		TweenService:Create(coinScale, TweenInfo.new(0.25, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
	end
end

local function updateComboUI(combo: number)
	currentCombo = combo
	if combo >= 2 then
		comboLabel.Visible = true
		comboLabel.Text = string.format("COMBO x%d!", combo)
		comboScale.Scale = 1.3
		TweenService:Create(comboScale, TweenInfo.new(0.28, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
	else
		comboLabel.Visible = false
	end
end

local function applyModeState(data: { [string]: any })
	if typeof(data.Mode) == "string" then
		currentMode = data.Mode :: Config.GameMode
	end
	if typeof(data.Level) == "number" then
		currentLevel = data.Level
	end

	if currentMode == "Normal" then
		levelLabel.Text = "УРОВЕНЬ " .. tostring(currentLevel)
		trialHud.Visible = false
	elseif currentMode == "ScoreTrial" then
		local score = (data.TrialScore :: number?) or 0
		local target = math.max(1, (data.TrialTargetScore :: number?) or 250)
		local left = (data.TrialDartsLeft :: number?) or 0
		levelLabel.Text = "SCORE TRIAL"
		trialHud.Visible = true
		trialHudStroke.Color = Color3.fromRGB(78, 198, 232)
		trialBarFill.BackgroundColor3 = Color3.fromRGB(78, 198, 232)
		trialInfoLabel.Text = string.format("Очки: %d/%d • Дротики: %d", score, target, left)
		trialBarFill.Size = UDim2.fromScale(math.clamp(score / target, 0, 1), 1)
	elseif currentMode == "BossTrial" then
		local hp = (data.BossHp :: number?) or 0
		local maxHp = math.max(1, (data.BossMaxHp :: number?) or 18)
		local left = (data.TrialDartsLeft :: number?) or 0
		levelLabel.Text = "BOSS TRIAL"
		trialHud.Visible = true
		trialHudStroke.Color = Color3.fromRGB(224, 78, 128)
		trialBarFill.BackgroundColor3 = Color3.fromRGB(224, 78, 128)
		trialInfoLabel.Text = string.format("БОСС HP: %d/%d • Дротики: %d", hp, maxHp, left)
		trialBarFill.Size = UDim2.fromScale(math.clamp(hp / maxHp, 0, 1), 1)
	end
end

gameEventRemote.OnClientEvent:Connect(function(eventType: string, payload: any)
	if typeof(payload) ~= "table" then
		return
	end
	local data = payload :: { [string]: any }

	if eventType == "ProfileSync" then
		if typeof(data.UnlockedDarts) == "table" then
			unlockedDarts = data.UnlockedDarts
		end
		if typeof(data.EquippedDart) == "string" then
			equippedDart = data.EquippedDart :: Config.DartTypeId
		end
		if typeof(data.ThrowSensitivity) == "number" then
			throwSensitivity = math.clamp(data.ThrowSensitivity, Config.MIN_SENSITIVITY, Config.MAX_SENSITIVITY)
			setSensSliderVisual(sensToAlpha(throwSensitivity))
		end
		if typeof(data.Coins) == "number" then
			setCoinsDisplay(data.Coins, false)
		end
		if typeof(data.Combo) == "number" then
			updateComboUI(data.Combo)
		end
		applyModeState(data)
		refreshShopUI()
	elseif eventType == "ModeState" then
		applyModeState(data)
	elseif eventType == "ComboChanged" then
		updateComboUI((data.Combo :: number?) or 0)
	elseif eventType == "HitFeedback" then
		local kind = data.Kind :: string
		local pos = data.Position :: Vector3?
		local pts = (data.Points :: number?) or 0
		local dmg = (data.DamageDealt :: number?) or 1
		local isStrong = data.IsStrong == true
		local combo = (data.Combo :: number?) or 1

		if typeof(data.Coins) == "number" and data.Coins ~= currentCoins then
			setCoinsDisplay(data.Coins, true)
		end

		if kind == "Gear" then
			SoundManager.Play("GearClang")
			triggerCameraShake(0.24)
			if pos then
				spawnFloatingPopup(pos, "РИКОШЕТ!", Color3.fromRGB(242, 186, 62), false)
			end
		elseif kind == "Coin" then
			SoundManager.Play("CoinPickup")
			if pos then
				spawnFloatingPopup(pos, "+" .. tostring(pts), Color3.fromRGB(245, 210, 68), false)
			end
		elseif kind == "Explosion" then
			SoundManager.Play("Explosion")
			triggerCameraShake(0.5)
			if pos then
				spawnFloatingPopup(pos, "BOOM! +" .. tostring(pts), Color3.fromRGB(238, 86, 68), true)
			end
		elseif kind == "Jackpot" then
			SoundManager.Play("BullseyeCrit", 0.15)
			SoundManager.Play("CoinPickup")
			triggerCameraShake(0.4)
			if pos then
				spawnFloatingPopup(pos, "JACKPOT +" .. tostring(pts) .. "!", Color3.fromRGB(248, 212, 68), true)
			end
		elseif kind == "Bullseye" then
			SoundManager.Play("BullseyeCrit")
			SoundManager.PlayTargetHit(combo, isStrong)
			triggerCameraShake(if isStrong then 0.45 else 0.34)
			if pos then
				local txt = if dmg >= 2 then string.format("CRIT -%d HP!", dmg) else string.format("CRIT +%d!", pts)
				spawnFloatingPopup(pos, txt, Color3.fromRGB(248, 216, 76), true)
			end
		else
			SoundManager.PlayTargetHit(combo, isStrong)
			triggerCameraShake(if isStrong then 0.32 else 0.16)
			if pos then
				if dmg >= 2 then
					spawnFloatingPopup(pos, string.format("-%d HP!", dmg), Color3.fromRGB(248, 178, 56), true)
				elseif pts > 0 then
					spawnFloatingPopup(pos, "+" .. tostring(pts), Color3.fromRGB(122, 232, 162), false)
				end
			end
		end
	elseif eventType == "LevelComplete" then
		SoundManager.Play("LevelComplete")
		local lvl = (data.Level :: number?) or currentLevel
		local bonus = (data.Bonus :: number?) or 50
		showCenterBanner("LEVEL COMPLETE!", string.format("Волна %d пройдена • +%d монет", lvl, bonus), Color3.fromRGB(115, 236, 162), 1.45)
	elseif eventType == "TrialResult" then
		local ok = data.Success == true
		if ok then
			SoundManager.Play("LevelComplete")
			local rew = (data.Reward :: number?) or 200
			showCenterBanner("TRIAL COMPLETE!", string.format("Победа! Награда +%d монет", rew), Color3.fromRGB(246, 212, 78), 1.75)
		else
			SoundManager.Play("GearClang", -0.3)
			showCenterBanner("TRIAL FAILED", "Дротики закончились! Попробуй ещё раз", Color3.fromRGB(235, 88, 88), 1.55)
		end
	elseif eventType == "ShopResult" then
		local msg = (data.Message :: string?) or ""
		if data.Success == true then
			SoundManager.Play("CoinPickup")
			shopToast.TextColor3 = Color3.fromRGB(118, 236, 162)
			shopToast.Text = msg
		else
			SoundManager.Play("GearClang", -0.25, 0.6)
			shopToast.TextColor3 = Color3.fromRGB(238, 102, 102)
			shopToast.Text = msg
		end
	end
end)

-- === ОБРАБОТКА ВВОДА (блокируется, когда открыт Магазин или клик по UI) ===
UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
	if gameProcessed or isShopOpen then
		return
	end

	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		isPointerDown = true
		isAimActive = false
		activeTouchInput = nil
		pointerStartPos = UserInputService:GetMouseLocation()
		lastPowerTickBucket = -1
		targetAimVelocity = computeVelocityFromScreen(pointerStartPos.X, pointerStartPos.Y, true)
		smoothedAimVelocity = targetAimVelocity
	elseif input.UserInputType == Enum.UserInputType.Touch then
		isPointerDown = true
		isAimActive = false
		activeTouchInput = input
		pointerStartPos = Vector2.new(input.Position.X, input.Position.Y)
		lastPowerTickBucket = -1
		targetAimVelocity = computeVelocityFromScreen(input.Position.X, input.Position.Y, false)
		smoothedAimVelocity = targetAimVelocity
	end
end)

UserInputService.InputChanged:Connect(function(input: InputObject)
	if not isPointerDown or isShopOpen then
		return
	end

	local curPos: Vector2? = nil
	local isViewport = false
	if input.UserInputType == Enum.UserInputType.MouseMovement and activeTouchInput == nil then
		curPos = UserInputService:GetMouseLocation()
		isViewport = true
	elseif input == activeTouchInput then
		curPos = Vector2.new(input.Position.X, input.Position.Y)
		isViewport = false
	end

	if curPos then
		if not isAimActive and (curPos - pointerStartPos).Magnitude >= Config.AIM_DEADZONE_PX then
			isAimActive = true
			setPreviewVisible(true)
		end
		if isAimActive then
			targetAimVelocity = computeVelocityFromScreen(curPos.X, curPos.Y, isViewport)
		end
	end
end)

UserInputService.InputEnded:Connect(function(input: InputObject)
	if not isPointerDown then
		return
	end

	local isMouseRelease = input.UserInputType == Enum.UserInputType.MouseButton1 and activeTouchInput == nil
	local isTouchRelease = input == activeTouchInput
	if not (isMouseRelease or isTouchRelease) then
		return
	end

	local shouldFire = isAimActive and not isShopOpen
	isPointerDown = false
	isAimActive = false
	activeTouchInput = nil
	setPreviewVisible(false)

	if shouldFire then
		if equippedDart == "Strong" then
			SoundManager.Play("StrongThrow")
		else
			SoundManager.Play("ThrowWhoosh")
		end
		throwDartRemote:FireServer(smoothedAimVelocity)
		if not hasThrownOnce then
			hasThrownOnce = true
			TweenService:Create(hintPill, TweenInfo.new(0.6), { BackgroundTransparency = 0.72 }):Play()
			TweenService:Create(hintLabel, TweenInfo.new(0.6), { TextTransparency = 0.45 }):Play()
		end
	end
end)

RunService.RenderStepped:Connect(function(dt: number)
	local camera = workspace.CurrentCamera
	if camera then
		if camera.CameraType ~= Enum.CameraType.Scriptable then
			camera.CameraType = Enum.CameraType.Scriptable
		end
		camera.FieldOfView = Config.CAMERA_FOV

		local shakeOffset = Vector3.zero
		if shakeAmplitude > 0.005 then
			shakeElapsed += dt * 45
			shakeOffset = Vector3.new(
				math.sin(shakeElapsed * 1.7) * shakeAmplitude,
				math.cos(shakeElapsed * 2.3) * shakeAmplitude,
				0
			)
			shakeAmplitude = math.max(0, shakeAmplitude - dt * 2.4)
		end

		camera.CFrame = CFrame.lookAt(Config.CAMERA_POSITION + shakeOffset, Config.CAMERA_LOOK_AT + shakeOffset * 0.5)
	end

	if isAimActive and not isShopOpen then
		if activeTouchInput == nil then
			local pos = UserInputService:GetMouseLocation()
			targetAimVelocity = computeVelocityFromScreen(pos.X, pos.Y, true)
		end
		local alpha = 1 - math.exp(-Config.AIM_SMOOTHING * dt)
		smoothedAimVelocity = smoothedAimVelocity:Lerp(targetAimVelocity, alpha)
		updateTrajectoryPreview()
	end
end)

refreshShopUI()
