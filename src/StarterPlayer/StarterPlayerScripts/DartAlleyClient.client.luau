--!strict
--[[
	DartAlleyClient (LocalScript)
	Путь в Roblox Studio: StarterPlayer/StarterPlayerScripts/DartAlleyClient

	Клиентская логика 2.5D-игры "Dart Alley":
	- Фиксированная 2.5D-камера с micro camera shake при попаданиях/взрывах.
	- Плавное прицеливание (ЛКМ / Touch) со сглаживанием, мёртвой зоной (deadzone),
	  индикатором силы броска и дугой из 26 неоновых фиолетовых точек.
	- Панель настроек: слайдер чувствительности (0.3x - 2.0x), Mute и громкость звука.
	- Звуки через ReplicatedStorage/SoundManager (включая рост тона от комбо).
	- Верхний HUD: 5 слотов магазина дротиков, 2 карточки Trials (Score & Boss),
	  индикатор уровня, комбо x2..x5, счётчик монет, всплывающие цифры урона/крита.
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

-- Состояние прицеливания
local isPointerDown = false
local isAimActive = false -- становится true только после выхода из мёртвой зоны (deadzone)
local pointerStartPos = Vector2.zero
local activeTouchInput: InputObject? = nil
local targetAimVelocity = Vector3.new(Config.MIN_LAUNCH_SPEED, 16, 0)
local smoothedAimVelocity = Vector3.new(Config.MIN_LAUNCH_SPEED, 16, 0)
local lastPowerTickBucket = -1
local hasThrownOnce = false

-- Тряска камеры (micro camera shake)
local shakeAmplitude = 0
local shakeElapsed = 0

local function triggerCameraShake(amount: number)
	shakeAmplitude = math.max(shakeAmplitude, amount)
end

-- Точка вылета дротика в плоскости Z = 0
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

-- Проекция экранных координат на плоскость Z = 0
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

-- Всплывающие цифры очков/крита в 3D через BillboardGui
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
	bb.Size = if isLarge then UDim2.fromOffset(170, 52) else UDim2.fromOffset(120, 38)
	bb.AlwaysOnTop = true
	bb.Parent = anchor

	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.GothamBlack
	label.TextScaled = true
	label.Text = text
	label.TextColor3 = color
	label.TextStrokeColor3 = Color3.fromRGB(16, 14, 24)
	label.TextStrokeTransparency = 0.1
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

-- === ПРЕВЬЮ ТРАЕКТОРИИ (26 неоновых фиолетовых точек + индикатор силы) ===
local previewFolder = Instance.new("Folder")
previewFolder.Name = "DartTrajectoryPreview"
previewFolder.Parent = workspace

local previewDots: { Part } = {}
for i = 1, Config.PREVIEW_DOT_COUNT do
	local alpha = (i - 1) / math.max(1, Config.PREVIEW_DOT_COUNT - 1)
	local sizeVal = 0.62 * (1 - alpha * 0.54)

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

-- 3D-индикатор силы броска рядом с прицелом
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
powerCard.BackgroundColor3 = Color3.fromRGB(20, 18, 34)
powerCard.BackgroundTransparency = 0.18
powerCard.Parent = powerGui
local pCorner = Instance.new("UICorner")
pCorner.CornerRadius = UDim.new(0, 8)
pCorner.Parent = powerCard
local pStroke = Instance.new("UIStroke")
pStroke.Color = Color3.fromRGB(192, 72, 255)
pStroke.Thickness = 1.8
pStroke.Parent = powerCard

local powerText = Instance.new("TextLabel")
powerText.Size = UDim2.new(1, 0, 0.62, 0)
powerText.BackgroundTransparency = 1
powerText.Font = Enum.Font.GothamBlack
powerText.TextSize = 14
powerText.TextColor3 = Color3.fromRGB(240, 225, 255)
powerText.Text = "50%"
powerText.Parent = powerCard

local powerBarBg = Instance.new("Frame")
powerBarBg.Size = UDim2.new(1, -12, 0, 6)
powerBarBg.Position = UDim2.new(0, 6, 1, -10)
powerBarBg.BackgroundColor3 = Color3.fromRGB(42, 38, 62)
powerBarBg.BorderSizePixel = 0
powerBarBg.Parent = powerCard
local pbCorner = Instance.new("UICorner")
pbCorner.CornerRadius = UDim.new(1, 0)
pbCorner.Parent = powerBarBg

local powerBarFill = Instance.new("Frame")
powerBarFill.Size = UDim2.fromScale(0.5, 1)
powerBarFill.BackgroundColor3 = Color3.fromRGB(192, 72, 255)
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
			dot.Transparency = 0.06 + alpha * 0.56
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

	-- Обновление индикатора силы рядом с точкой вылета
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
		then Color3.fromRGB(255, 86, 86)
		elseif ratio > 0.45 then Color3.fromRGB(255, 206, 62)
		else Color3.fromRGB(188, 78, 255)
	powerBarFill.BackgroundColor3 = barColor
	pStroke.Color = barColor

	-- Тихий щелчок при заметном изменении силы натяжения
	local bucket = math.floor(ratio * 10)
	if bucket ~= lastPowerTickBucket then
		lastPowerTickBucket = bucket
		SoundManager.Play("AimTick", ratio * 0.35)
	end
end

-- === СОЗДАНИЕ ИНТЕРФЕЙСА (HUD, МАГАЗИН ДРОТИКОВ, TRIALS, НАСТРОЙКИ) ===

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

-- === 1. ВЕРХНЯЯ ПАНЕЛЬ СЛОТОВ ДРОТИКОВ (слева вверху, 5 слотов) ===
local dartBar = Instance.new("Frame")
dartBar.Name = "DartSlotsBar"
dartBar.Size = UDim2.fromOffset(420, 62)
dartBar.Position = UDim2.fromOffset(16, 12)
dartBar.BackgroundTransparency = 1
dartBar.Parent = screenGui

local dartLayout = Instance.new("UIListLayout")
dartLayout.FillDirection = Enum.FillDirection.Horizontal
dartLayout.Padding = UDim.new(0, 8)
dartLayout.VerticalAlignment = Enum.VerticalAlignment.Center
dartLayout.Parent = dartBar

type DartSlotUI = {
	Button: TextButton,
	Stroke: UIStroke,
	PriceLabel: TextLabel,
	TagLabel: TextLabel,
}
local dartSlotUIs: { [Config.DartTypeId]: DartSlotUI } = {}

for _, dartId in ipairs(Config.DART_ORDER) do
	local spec = Config.DART_TYPES[dartId]
	local btn = Instance.new("TextButton")
	btn.Name = "Slot_" .. dartId
	btn.Size = UDim2.fromOffset(76, 58)
	btn.BackgroundColor3 = Color3.fromRGB(22, 24, 38)
	btn.AutoButtonColor = false
	btn.Text = ""
	btn.Parent = dartBar
	addCorner(btn, 12)
	local stroke = addStroke(btn, Color3.fromRGB(70, 76, 108), 2)

	-- Цветная полоска-индикатор сверху слота
	local accent = Instance.new("Frame")
	accent.Size = UDim2.new(1, -14, 0, 4)
	accent.Position = UDim2.fromOffset(7, 5)
	accent.BackgroundColor3 = spec.Color
	accent.BorderSizePixel = 0
	accent.Parent = btn
	addCorner(accent, 4)

	local tagLabel = Instance.new("TextLabel")
	tagLabel.Size = UDim2.new(1, -6, 0, 20)
	tagLabel.Position = UDim2.fromOffset(3, 12)
	tagLabel.BackgroundTransparency = 1
	tagLabel.Font = Enum.Font.GothamBlack
	tagLabel.TextSize = 14
	tagLabel.TextColor3 = spec.Color
	tagLabel.Text = spec.ShortTag
	tagLabel.Parent = btn

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Size = UDim2.new(1, -6, 0, 13)
	nameLabel.Position = UDim2.fromOffset(3, 30)
	nameLabel.BackgroundTransparency = 1
	nameLabel.Font = Enum.Font.GothamBold
	nameLabel.TextSize = 10
	nameLabel.TextColor3 = Color3.fromRGB(225, 232, 248)
	nameLabel.Text = spec.Name
	nameLabel.Parent = btn

	local priceLabel = Instance.new("TextLabel")
	priceLabel.Size = UDim2.new(1, -6, 0, 13)
	priceLabel.Position = UDim2.fromOffset(3, 43)
	priceLabel.BackgroundTransparency = 1
	priceLabel.Font = Enum.Font.GothamBold
	priceLabel.TextSize = 10
	priceLabel.TextColor3 = Color3.fromRGB(255, 214, 72)
	priceLabel.Text = if spec.Price > 0 then ("LOCK " .. tostring(spec.Price)) else "ГОТОВ"
	priceLabel.Parent = btn

	btn.Activated:Connect(function()
		SoundManager.Play("UiClick")
		selectOrBuyDartRemote:FireServer(dartId)
	end)

	dartSlotUIs[dartId] = {
		Button = btn,
		Stroke = stroke,
		PriceLabel = priceLabel,
		TagLabel = tagLabel,
	}
end

local function refreshDartShopUI()
	for _, dartId in ipairs(Config.DART_ORDER) do
		local spec = Config.DART_TYPES[dartId]
		local ui = dartSlotUIs[dartId]
		if not ui then
			continue
		end
		local isUnlocked = unlockedDarts[dartId] == true
		local isEquipped = equippedDart == dartId

		if isEquipped then
			ui.Button.BackgroundColor3 = Color3.fromRGB(44, 34, 72)
			ui.Stroke.Color = spec.Color
			ui.Stroke.Thickness = 2.8
			ui.PriceLabel.TextColor3 = Color3.fromRGB(120, 255, 165)
			ui.PriceLabel.Text = "АКТИВЕН"
		elseif isUnlocked then
			ui.Button.BackgroundColor3 = Color3.fromRGB(24, 26, 42)
			ui.Stroke.Color = Color3.fromRGB(85, 92, 128)
			ui.Stroke.Thickness = 1.8
			ui.PriceLabel.TextColor3 = Color3.fromRGB(175, 185, 210)
			ui.PriceLabel.Text = "ВЫБРАТЬ"
		else
			ui.Button.BackgroundColor3 = Color3.fromRGB(18, 19, 30)
			ui.Stroke.Color = Color3.fromRGB(56, 60, 84)
			ui.Stroke.Thickness = 1.5
			ui.PriceLabel.TextColor3 = if currentCoins >= spec.Price
				then Color3.fromRGB(255, 218, 72)
				else Color3.fromRGB(180, 125, 95)
			ui.PriceLabel.Text = "LOCK " .. tostring(spec.Price)
		end
	end
end

-- === 2. ДВЕ КОМПАКТНЫЕ КАРТОЧКИ ИСПЫТАНИЙ (слева под слотами дротиков) ===
local trialsPanel = Instance.new("Frame")
trialsPanel.Name = "TrialsPanel"
trialsPanel.Size = UDim2.fromOffset(186, 118)
trialsPanel.Position = UDim2.fromOffset(16, 82)
trialsPanel.BackgroundTransparency = 1
trialsPanel.Parent = screenGui

local trialsLayout = Instance.new("UIListLayout")
trialsLayout.Padding = UDim.new(0, 8)
trialsLayout.Parent = trialsPanel

local function createTrialCard(modeId: Config.GameMode, title: string, subtitle: string, rewardText: string, accentColor: Color3): TextButton
	local card = Instance.new("TextButton")
	card.Name = "Card_" .. modeId
	card.Size = UDim2.fromOffset(184, 54)
	card.BackgroundColor3 = Color3.fromRGB(22, 24, 40)
	card.BackgroundTransparency = 0.12
	card.AutoButtonColor = false
	card.Text = ""
	card.Parent = trialsPanel
	addCorner(card, 12)
	addStroke(card, accentColor, 1.8, 0.2)

	local strip = Instance.new("Frame")
	strip.Size = UDim2.new(0, 5, 1, -12)
	strip.Position = UDim2.fromOffset(6, 6)
	strip.BackgroundColor3 = accentColor
	strip.BorderSizePixel = 0
	strip.Parent = card
	addCorner(strip, 4)

	local titleLbl = Instance.new("TextLabel")
	titleLbl.Size = UDim2.new(1, -24, 0, 20)
	titleLbl.Position = UDim2.fromOffset(18, 5)
	titleLbl.BackgroundTransparency = 1
	titleLbl.Font = Enum.Font.GothamBlack
	titleLbl.TextSize = 13
	titleLbl.TextXAlignment = Enum.TextXAlignment.Left
	titleLbl.TextColor3 = accentColor
	titleLbl.Text = title
	titleLbl.Parent = card

	local subLbl = Instance.new("TextLabel")
	subLbl.Size = UDim2.new(1, -24, 0, 14)
	subLbl.Position = UDim2.fromOffset(18, 24)
	subLbl.BackgroundTransparency = 1
	subLbl.Font = Enum.Font.GothamMedium
	subLbl.TextSize = 10
	subLbl.TextXAlignment = Enum.TextXAlignment.Left
	subLbl.TextColor3 = Color3.fromRGB(210, 218, 236)
	subLbl.Text = subtitle
	subLbl.Parent = card

	local rewLbl = Instance.new("TextLabel")
	rewLbl.Size = UDim2.new(1, -24, 0, 13)
	rewLbl.Position = UDim2.fromOffset(18, 38)
	rewLbl.BackgroundTransparency = 1
	rewLbl.Font = Enum.Font.GothamBold
	rewLbl.TextSize = 10
	rewLbl.TextXAlignment = Enum.TextXAlignment.Left
	rewLbl.TextColor3 = Color3.fromRGB(255, 222, 82)
	rewLbl.Text = rewardText
	rewLbl.Parent = card

	card.Activated:Connect(function()
		SoundManager.Play("UiClick")
		startTrialRemote:FireServer(modeId)
	end)

	return card
end

createTrialCard("ScoreTrial", "SCORE TRIAL", "5 дротиков • Цель 250", "Награда: +200 монет", Color3.fromRGB(64, 216, 255))
createTrialCard("BossTrial", "BOSS TRIAL", "8 дротиков • Босс 18 HP", "Награда: +350 монет", Color3.fromRGB(255, 76, 138))

-- === 3. ВЕРХНИЙ ЦЕНТР: УРОВЕНЬ, КОМБО, ПОЛОСКА TRIAL / BOSS ===
local centerTop = Instance.new("Frame")
centerTop.Name = "CenterTop"
centerTop.Size = UDim2.fromOffset(300, 110)
centerTop.Position = UDim2.new(0.5, -150, 0, 10)
centerTop.BackgroundTransparency = 1
centerTop.Parent = screenGui

local levelPill = Instance.new("Frame")
levelPill.Size = UDim2.fromOffset(170, 32)
levelPill.Position = UDim2.new(0.5, -85, 0, 2)
levelPill.BackgroundColor3 = Color3.fromRGB(22, 24, 40)
levelPill.BackgroundTransparency = 0.15
levelPill.Parent = centerTop
addCorner(levelPill, 10)
addStroke(levelPill, Color3.fromRGB(115, 92, 240), 1.8)

local levelLabel = Instance.new("TextLabel")
levelLabel.Size = UDim2.fromScale(1, 1)
levelLabel.BackgroundTransparency = 1
levelLabel.Font = Enum.Font.GothamBlack
levelLabel.TextSize = 15
levelLabel.TextColor3 = Color3.fromRGB(235, 240, 255)
levelLabel.Text = "УРОВЕНЬ 1"
levelLabel.Parent = levelPill

-- Анимированная надпись COMBO x2..x5
local comboLabel = Instance.new("TextLabel")
comboLabel.Name = "ComboLabel"
comboLabel.Size = UDim2.fromOffset(220, 34)
comboLabel.Position = UDim2.new(0.5, -110, 0, 38)
comboLabel.BackgroundTransparency = 1
comboLabel.Font = Enum.Font.GothamBlack
comboLabel.TextSize = 24
comboLabel.TextColor3 = Color3.fromRGB(255, 214, 58)
comboLabel.TextStrokeColor3 = Color3.fromRGB(48, 18, 86)
comboLabel.TextStrokeTransparency = 0.15
comboLabel.Text = ""
comboLabel.Visible = false
comboLabel.Parent = centerTop
local comboScale = Instance.new("UIScale")
comboScale.Scale = 1
comboScale.Parent = comboLabel

-- Панель активного испытания (Score Trial / Boss Trial)
local trialHud = Instance.new("Frame")
trialHud.Name = "TrialHUD"
trialHud.Size = UDim2.fromOffset(286, 56)
trialHud.Position = UDim2.new(0.5, -143, 0, 38)
trialHud.BackgroundColor3 = Color3.fromRGB(24, 20, 42)
trialHud.BackgroundTransparency = 0.12
trialHud.Visible = false
trialHud.Parent = centerTop
addCorner(trialHud, 12)
local trialHudStroke = addStroke(trialHud, Color3.fromRGB(255, 76, 138), 2)

local trialInfoLabel = Instance.new("TextLabel")
trialInfoLabel.Size = UDim2.new(1, -68, 0, 22)
trialInfoLabel.Position = UDim2.fromOffset(10, 5)
trialInfoLabel.BackgroundTransparency = 1
trialInfoLabel.Font = Enum.Font.GothamBlack
trialInfoLabel.TextSize = 13
trialInfoLabel.TextXAlignment = Enum.TextXAlignment.Left
trialInfoLabel.TextColor3 = Color3.fromRGB(255, 240, 250)
trialInfoLabel.Text = "BOSS HP: 18/18 • Дротики: 8"
trialInfoLabel.Parent = trialHud

local exitTrialBtn = Instance.new("TextButton")
exitTrialBtn.Size = UDim2.fromOffset(54, 22)
exitTrialBtn.Position = UDim2.new(1, -60, 0, 5)
exitTrialBtn.BackgroundColor3 = Color3.fromRGB(68, 42, 74)
exitTrialBtn.Font = Enum.Font.GothamBold
exitTrialBtn.TextSize = 11
exitTrialBtn.TextColor3 = Color3.fromRGB(255, 220, 230)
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
trialBarBg.BackgroundColor3 = Color3.fromRGB(42, 34, 60)
trialBarBg.BorderSizePixel = 0
trialBarBg.Parent = trialHud
addCorner(trialBarBg, 6)

local trialBarFill = Instance.new("Frame")
trialBarFill.Size = UDim2.fromScale(1, 1)
trialBarFill.BackgroundColor3 = Color3.fromRGB(255, 76, 138)
trialBarFill.BorderSizePixel = 0
trialBarFill.Parent = trialBarBg
addCorner(trialBarFill, 6)

-- Большой баннер "LEVEL COMPLETE!" / "TRIAL COMPLETE!"
local bannerFrame = Instance.new("Frame")
bannerFrame.Name = "CenterBanner"
bannerFrame.Size = UDim2.fromOffset(420, 86)
bannerFrame.Position = UDim2.new(0.5, -210, 0.32, 0)
bannerFrame.BackgroundColor3 = Color3.fromRGB(22, 18, 42)
bannerFrame.BackgroundTransparency = 0.1
bannerFrame.Visible = false
bannerFrame.Parent = screenGui
addCorner(bannerFrame, 18)
local bannerStroke = addStroke(bannerFrame, Color3.fromRGB(115, 255, 168), 3)

local bannerTitle = Instance.new("TextLabel")
bannerTitle.Size = UDim2.new(1, -16, 0, 44)
bannerTitle.Position = UDim2.fromOffset(8, 8)
bannerTitle.BackgroundTransparency = 1
bannerTitle.Font = Enum.Font.GothamBlack
bannerTitle.TextSize = 30
bannerTitle.TextColor3 = Color3.fromRGB(120, 255, 172)
bannerTitle.Text = "LEVEL COMPLETE!"
bannerTitle.Parent = bannerFrame

local bannerSub = Instance.new("TextLabel")
bannerSub.Size = UDim2.new(1, -16, 0, 24)
bannerSub.Position = UDim2.fromOffset(8, 52)
bannerSub.BackgroundTransparency = 1
bannerSub.Font = Enum.Font.GothamBold
bannerSub.TextSize = 16
bannerSub.TextColor3 = Color3.fromRGB(255, 224, 96)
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

-- === 4. ПРАВЫЙ ВЕРХНИЙ УГОЛ: МОНЕТЫ, СБРОС, НАСТРОЙКИ ===
local rightTop = Instance.new("Frame")
rightTop.Name = "RightTop"
rightTop.Size = UDim2.fromOffset(330, 56)
rightTop.Position = UDim2.new(1, -346, 0, 12)
rightTop.BackgroundTransparency = 1
rightTop.Parent = screenGui

-- Карточка монет
local coinPill = Instance.new("Frame")
coinPill.Size = UDim2.fromOffset(162, 48)
coinPill.Position = UDim2.fromOffset(0, 4)
coinPill.BackgroundColor3 = Color3.fromRGB(26, 22, 42)
coinPill.Parent = rightTop
addCorner(coinPill, 14)
addStroke(coinPill, Color3.fromRGB(255, 210, 58), 2.2)
local coinScale = Instance.new("UIScale")
coinScale.Scale = 1
coinScale.Parent = coinPill

local coinDot = Instance.new("Frame")
coinDot.Size = UDim2.fromOffset(30, 30)
coinDot.Position = UDim2.new(0, 9, 0.5, -15)
coinDot.BackgroundColor3 = Color3.fromRGB(255, 212, 48)
coinDot.Parent = coinPill
addCorner(coinDot, 99)
local coinStar = Instance.new("TextLabel")
coinStar.Size = UDim2.fromScale(1, 1)
coinStar.BackgroundTransparency = 1
coinStar.Font = Enum.Font.GothamBlack
coinStar.TextSize = 18
coinStar.TextColor3 = Color3.fromRGB(110, 62, 6)
coinStar.Text = "$"
coinStar.Parent = coinDot

local coinValueLabel = Instance.new("TextLabel")
coinValueLabel.Size = UDim2.new(1, -48, 1, 0)
coinValueLabel.Position = UDim2.fromOffset(44, 0)
coinValueLabel.BackgroundTransparency = 1
coinValueLabel.Font = Enum.Font.GothamBlack
coinValueLabel.TextSize = 22
coinValueLabel.TextXAlignment = Enum.TextXAlignment.Left
coinValueLabel.TextColor3 = Color3.fromRGB(255, 228, 92)
coinValueLabel.Text = "0"
coinValueLabel.Parent = coinPill

-- Кнопка сброса раунда
local resetBtn = Instance.new("TextButton")
resetBtn.Size = UDim2.fromOffset(100, 48)
resetBtn.Position = UDim2.fromOffset(170, 4)
resetBtn.BackgroundColor3 = Color3.fromRGB(122, 54, 228)
resetBtn.Font = Enum.Font.GothamBlack
resetBtn.TextSize = 14
resetBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
resetBtn.Text = "Сброс"
resetBtn.Parent = rightTop
addCorner(resetBtn, 14)
addStroke(resetBtn, Color3.fromRGB(215, 175, 255), 1.8)
resetBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	resetRoundRemote:FireServer()
end)

-- Кнопка Настройки (Settings)
local settingsBtn = Instance.new("TextButton")
settingsBtn.Size = UDim2.fromOffset(48, 48)
settingsBtn.Position = UDim2.fromOffset(278, 4)
settingsBtn.BackgroundColor3 = Color3.fromRGB(34, 38, 60)
settingsBtn.Font = Enum.Font.GothamBlack
settingsBtn.TextSize = 16
settingsBtn.TextColor3 = Color3.fromRGB(215, 228, 255)
settingsBtn.Text = "SET"
settingsBtn.Parent = rightTop
addCorner(settingsBtn, 14)
addStroke(settingsBtn, Color3.fromRGB(115, 130, 178), 1.8)

-- === 5. ПАНЕЛЬ НАСТРОЕК (Чувствительность 0.3x - 2.0x, Mute, Громкость) ===
local settingsPanel = Instance.new("Frame")
settingsPanel.Name = "SettingsPanel"
settingsPanel.Size = UDim2.fromOffset(276, 198)
settingsPanel.Position = UDim2.new(1, -292, 0, 70)
settingsPanel.BackgroundColor3 = Color3.fromRGB(20, 22, 36)
settingsPanel.BackgroundTransparency = 0.05
settingsPanel.Visible = false
settingsPanel.ZIndex = 10
settingsPanel.Parent = screenGui
addCorner(settingsPanel, 16)
addStroke(settingsPanel, Color3.fromRGB(145, 92, 245), 2)

local settingsTitle = Instance.new("TextLabel")
settingsTitle.Size = UDim2.new(1, -24, 0, 26)
settingsTitle.Position = UDim2.fromOffset(14, 10)
settingsTitle.BackgroundTransparency = 1
settingsTitle.Font = Enum.Font.GothamBlack
settingsTitle.TextSize = 16
settingsTitle.TextXAlignment = Enum.TextXAlignment.Left
settingsTitle.TextColor3 = Color3.fromRGB(240, 244, 255)
settingsTitle.Text = "НАСТРОЙКИ"
settingsTitle.ZIndex = 11
settingsTitle.Parent = settingsPanel

-- Вспомогательный создатель слайдера (работает на ПК мышкой и на телефоне пальцем)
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
	track.BackgroundColor3 = Color3.fromRGB(40, 44, 68)
	track.AutoButtonColor = false
	track.Text = ""
	track.ZIndex = 11
	track.Parent = parent
	addCorner(track, 9)

	local fill = Instance.new("Frame")
	fill.Size = UDim2.fromScale(math.clamp(initialAlpha, 0, 1), 1)
	fill.BackgroundColor3 = Color3.fromRGB(162, 78, 255)
	fill.BorderSizePixel = 0
	fill.ZIndex = 12
	fill.Parent = track
	addCorner(fill, 9)

	local knob = Instance.new("Frame")
	knob.AnchorPoint = Vector2.new(0.5, 0.5)
	knob.Size = UDim2.fromOffset(22, 22)
	knob.Position = UDim2.fromScale(math.clamp(initialAlpha, 0, 1), 0.5)
	knob.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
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
muteBtn.BackgroundColor3 = Color3.fromRGB(42, 134, 88)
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
		muteBtn.BackgroundColor3 = Color3.fromRGB(152, 52, 62)
	else
		muteBtn.Text = "Звук: ВКЛ"
		muteBtn.BackgroundColor3 = Color3.fromRGB(42, 134, 88)
		SoundManager.Play("UiClick")
	end
end)

settingsBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	settingsPanel.Visible = not settingsPanel.Visible
end)

-- Подсказка снизу
local hintPill = Instance.new("Frame")
hintPill.Size = UDim2.fromOffset(480, 32)
hintPill.Position = UDim2.new(0.5, -240, 1, -44)
hintPill.BackgroundColor3 = Color3.fromRGB(18, 20, 34)
hintPill.BackgroundTransparency = 0.25
hintPill.Parent = screenGui
addCorner(hintPill, 16)
addStroke(hintPill, Color3.fromRGB(142, 82, 245), 1.4, 0.35)

local hintLabel = Instance.new("TextLabel")
hintLabel.Size = UDim2.fromScale(1, 1)
hintLabel.BackgroundTransparency = 1
hintLabel.Font = Enum.Font.GothamBold
hintLabel.TextSize = 13
hintLabel.TextColor3 = Color3.fromRGB(224, 232, 250)
hintLabel.Text = "Зажми ЛКМ / экран, потяни для прицеливания и отпусти • Целься в центр для КРИТА x2!"
hintLabel.Parent = hintPill

-- === ОБНОВЛЕНИЕ UI ПО СОБЫТИЯМ СЕРВЕРА ===

local function setCoinsDisplay(newCoins: number, animate: boolean)
	currentCoins = newCoins
	coinValueLabel.Text = tostring(newCoins)
	refreshDartShopUI()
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
		comboScale.Scale = 1.32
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
		trialHudStroke.Color = Color3.fromRGB(64, 216, 255)
		trialBarFill.BackgroundColor3 = Color3.fromRGB(64, 216, 255)
		trialInfoLabel.Text = string.format("Очки: %d/%d • Дротики: %d", score, target, left)
		trialBarFill.Size = UDim2.fromScale(math.clamp(score / target, 0, 1), 1)
	elseif currentMode == "BossTrial" then
		local hp = (data.BossHp :: number?) or 0
		local maxHp = math.max(1, (data.BossMaxHp :: number?) or 18)
		local left = (data.TrialDartsLeft :: number?) or 0
		levelLabel.Text = "BOSS TRIAL"
		trialHud.Visible = true
		trialHudStroke.Color = Color3.fromRGB(255, 76, 138)
		trialBarFill.BackgroundColor3 = Color3.fromRGB(255, 76, 138)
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
		refreshDartShopUI()
	elseif eventType == "ModeState" then
		applyModeState(data)
	elseif eventType == "ComboChanged" then
		updateComboUI((data.Combo :: number?) or 0)
	elseif eventType == "HitFeedback" then
		local kind = data.Kind :: string
		local pos = data.Position :: Vector3?
		local pts = (data.Points :: number?) or 0
		local combo = (data.Combo :: number?) or 1

		if typeof(data.Coins) == "number" and data.Coins ~= currentCoins then
			setCoinsDisplay(data.Coins, true)
		end

		if kind == "Gear" then
			SoundManager.Play("GearClang")
			triggerCameraShake(0.28)
			if pos then
				spawnFloatingPopup(pos, "РИКОШЕТ!", Color3.fromRGB(255, 190, 62), false)
			end
		elseif kind == "Coin" then
			SoundManager.Play("CoinPickup")
			if pos then
				spawnFloatingPopup(pos, "+" .. tostring(pts), Color3.fromRGB(255, 224, 68), false)
			end
		elseif kind == "Explosion" then
			SoundManager.Play("Explosion")
			triggerCameraShake(0.55)
			if pos then
				spawnFloatingPopup(pos, "BOOM! +" .. tostring(pts), Color3.fromRGB(255, 92, 68), true)
			end
		elseif kind == "Jackpot" then
			SoundManager.Play("BullseyeCrit", 0.15)
			SoundManager.Play("CoinPickup")
			triggerCameraShake(0.45)
			if pos then
				spawnFloatingPopup(pos, "JACKPOT +" .. tostring(pts) .. "!", Color3.fromRGB(255, 224, 58), true)
			end
		elseif kind == "Bullseye" then
			SoundManager.Play("BullseyeCrit")
			SoundManager.PlayTargetHit(combo)
			triggerCameraShake(0.38)
			if pos then
				spawnFloatingPopup(pos, "CRIT +" .. tostring(pts) .. "!", Color3.fromRGB(255, 228, 72), true)
			end
		else
			SoundManager.PlayTargetHit(combo)
			triggerCameraShake(0.18)
			if pos and pts > 0 then
				spawnFloatingPopup(pos, "+" .. tostring(pts), Color3.fromRGB(128, 255, 178), false)
			end
		end
	elseif eventType == "LevelComplete" then
		SoundManager.Play("LevelComplete")
		local lvl = (data.Level :: number?) or currentLevel
		local bonus = (data.Bonus :: number?) or 50
		showCenterBanner("LEVEL COMPLETE!", string.format("Волна %d пройдена • +%d монет", lvl, bonus), Color3.fromRGB(115, 255, 168), 1.45)
	elseif eventType == "TrialResult" then
		local ok = data.Success == true
		if ok then
			SoundManager.Play("LevelComplete")
			local rew = (data.Reward :: number?) or 200
			showCenterBanner("TRIAL COMPLETE!", string.format("Победа! Награда +%d монет", rew), Color3.fromRGB(255, 224, 72), 1.75)
		else
			SoundManager.Play("GearClang", -0.3)
			showCenterBanner("TRIAL FAILED", "Дротики закончились! Попробуй ещё раз", Color3.fromRGB(255, 92, 92), 1.55)
		end
	elseif eventType == "ShopResult" then
		if data.Success == true then
			SoundManager.Play("CoinPickup")
		else
			SoundManager.Play("GearClang", -0.25, 0.6)
		end
	end
end)

-- === ОБРАБОТКА ВВОДА (ПК ЛКМ + МОБИЛЬНЫЙ ТАЧ + DEADZONE) ===
UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
	if gameProcessed then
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
	if not isPointerDown then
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

	local shouldFire = isAimActive
	isPointerDown = false
	isAimActive = false
	activeTouchInput = nil
	setPreviewVisible(false)

	-- Бросаем дротик только если игрок вышел за пределы мёртвой зоны (не случайный клик)
	if shouldFire then
		SoundManager.Play("ThrowWhoosh")
		throwDartRemote:FireServer(smoothedAimVelocity)
		if not hasThrownOnce then
			hasThrownOnce = true
			TweenService:Create(hintPill, TweenInfo.new(0.6), { BackgroundTransparency = 0.72 }):Play()
			TweenService:Create(hintLabel, TweenInfo.new(0.6), { TextTransparency = 0.45 }):Play()
		end
	end
end)

-- === ГЛАВНЫЙ КАДРОВЫЙ ЦИКЛ: КАМЕРА + MICRO SHAKE + ПЛАВНОЕ ПРИЦЕЛИВАНИЕ ===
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

	if isAimActive then
		if activeTouchInput == nil then
			local pos = UserInputService:GetMouseLocation()
			targetAimVelocity = computeVelocityFromScreen(pos.X, pos.Y, true)
		end
		local alpha = 1 - math.exp(-Config.AIM_SMOOTHING * dt)
		smoothedAimVelocity = smoothedAimVelocity:Lerp(targetAimVelocity, alpha)
		updateTrajectoryPreview()
	end
end)

refreshDartShopUI()
