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
local questActionRemote = remotesFolder:WaitForChild("QuestAction") :: RemoteEvent
local gameEventRemote = remotesFolder:WaitForChild("GameEvent") :: RemoteEvent

-- Состояние клиента
local throwSensitivity = Config.DEFAULT_SENSITIVITY
local unlockedDarts: { [string]: boolean } = { Basic = true }
local equippedDart: Config.DartTypeId = "Basic"
local currentMode: Config.GameMode = "Normal"
local currentLevel = 1
local currentCoins = 0
local currentCombo = 0
local questIndex = 1
local questActive = false
local questProgress = 0
local isShopOpen = false
local isQuestOpen = false
local isInvOpen = false

local function isAnyModalOpen(): boolean
	return isShopOpen or isQuestOpen or isInvOpen
end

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

-- Создаёт 2D-портрет Босса Енота в фиолетовой куртке (использует ImageId из Config или встроенный 2D-арт)
local function createRaccoonPortrait(parent: Instance, size: UDim2, pos: UDim2, zIndex: number): Frame
	local frame = Instance.new("Frame")
	frame.Name = "RaccoonPortrait2D"
	frame.Size = size
	frame.Position = pos
	frame.BackgroundColor3 = Color3.fromRGB(26, 20, 42)
	frame.ClipsDescendants = true
	frame.ZIndex = zIndex
	frame.Parent = parent
	addCorner(frame, 12)
	addStroke(frame, Color3.fromRGB(236, 186, 56), 2)

	if Config.BOSS_RACCOON_IMAGE_ID ~= "" then
		local img = Instance.new("ImageLabel")
		img.Size = UDim2.fromScale(1, 1)
		img.BackgroundTransparency = 1
		img.Image = Config.BOSS_RACCOON_IMAGE_ID
		img.ScaleType = Enum.ScaleType.Crop
		img.ZIndex = zIndex + 1
		img.Parent = frame
		return frame
	end

	-- Встроенный аккуратный 2D-персонаж: Енот в фиолетовой куртке с золотой короной
	local function part2d(name: string, sz: UDim2, ps: UDim2, col: Color3, rad: number, zi: number, rot: number?)
		local p = Instance.new("Frame")
		p.Name = name
		p.AnchorPoint = Vector2.new(0.5, 0.5)
		p.Size = sz
		p.Position = ps
		p.BackgroundColor3 = col
		p.BorderSizePixel = 0
		p.Rotation = rot or 0
		p.ZIndex = zi
		p.Parent = frame
		if rad > 0 then
			addCorner(p, rad)
		end
		return p
	end

	-- Фиолетовая куртка-бомбер (плечи + торс)
	part2d("PurpleJacket", UDim2.fromScale(0.86, 0.44), UDim2.fromScale(0.5, 0.88), Color3.fromRGB(118, 46, 186), 14, zIndex + 1)
	-- Золотая молния и воротник куртки
	part2d("JacketZipper", UDim2.fromScale(0.08, 0.36), UDim2.fromScale(0.5, 0.88), Color3.fromRGB(242, 196, 58), 4, zIndex + 2)
	part2d("JacketCollar", UDim2.fromScale(0.46, 0.14), UDim2.fromScale(0.5, 0.69), Color3.fromRGB(152, 70, 224), 6, zIndex + 2)

	-- Ушки енота
	part2d("EarL", UDim2.fromScale(0.2, 0.22), UDim2.fromScale(0.26, 0.24), Color3.fromRGB(72, 76, 88), 6, zIndex + 1, -18)
	part2d("EarR", UDim2.fromScale(0.2, 0.22), UDim2.fromScale(0.74, 0.24), Color3.fromRGB(72, 76, 88), 6, zIndex + 1, 18)

	-- Голова енота
	part2d("Head", UDim2.fromScale(0.56, 0.46), UDim2.fromScale(0.5, 0.44), Color3.fromRGB(122, 126, 138), 99, zIndex + 2)

	-- Чёрная маска енота вокруг глаз
	part2d("MaskL", UDim2.fromScale(0.23, 0.17), UDim2.fromScale(0.36, 0.43), Color3.fromRGB(24, 24, 32), 8, zIndex + 3, -8)
	part2d("MaskR", UDim2.fromScale(0.23, 0.17), UDim2.fromScale(0.64, 0.43), Color3.fromRGB(24, 24, 32), 8, zIndex + 3, 8)

	-- Яркие золотые глаза
	part2d("EyeL", UDim2.fromScale(0.08, 0.08), UDim2.fromScale(0.38, 0.43), Color3.fromRGB(248, 212, 72), 99, zIndex + 4)
	part2d("EyeR", UDim2.fromScale(0.08, 0.08), UDim2.fromScale(0.62, 0.43), Color3.fromRGB(248, 212, 72), 99, zIndex + 4)

	-- Светлая мордочка и носик
	part2d("Snout", UDim2.fromScale(0.3, 0.18), UDim2.fromScale(0.5, 0.56), Color3.fromRGB(205, 208, 216), 99, zIndex + 3)
	part2d("Nose", UDim2.fromScale(0.11, 0.08), UDim2.fromScale(0.5, 0.53), Color3.fromRGB(20, 20, 26), 99, zIndex + 4)

	-- Золотая корона Босса на макушке
	part2d("CrownBase", UDim2.fromScale(0.32, 0.13), UDim2.fromScale(0.5, 0.17), Color3.fromRGB(238, 188, 48), 4, zIndex + 4, -6)

	return frame
end

-- === ЛЕВЫЙ ВЕРХ: КНОПКИ «МАГАЗИН», «ИНВЕНТАРЬ», «КВЕСТЫ БОССА ЕНОТОВ» + TRIALS ===
local leftTop = Instance.new("Frame")
leftTop.Name = "LeftTop"
leftTop.Size = UDim2.fromOffset(224, 340)
leftTop.Position = UDim2.fromOffset(16, 12)
leftTop.BackgroundTransparency = 1
leftTop.Parent = screenGui

-- Кнопка "Магазин"
local shopOpenBtn = Instance.new("TextButton")
shopOpenBtn.Name = "ShopButton"
shopOpenBtn.Size = UDim2.fromOffset(196, 40)
shopOpenBtn.Position = UDim2.fromOffset(0, 2)
shopOpenBtn.BackgroundColor3 = Color3.fromRGB(32, 26, 20)
shopOpenBtn.BackgroundTransparency = 0.08
shopOpenBtn.Font = Enum.Font.GothamBlack
shopOpenBtn.TextSize = 14
shopOpenBtn.TextColor3 = Color3.fromRGB(246, 208, 92)
shopOpenBtn.Text = "МАГАЗИН ДРОТИКОВ"
shopOpenBtn.Parent = leftTop
addCorner(shopOpenBtn, 10)
addStroke(shopOpenBtn, Color3.fromRGB(224, 178, 56), 1.8)

-- Кнопка "Инвентарь"
local invOpenBtn = Instance.new("TextButton")
invOpenBtn.Name = "InventoryButton"
invOpenBtn.Size = UDim2.fromOffset(196, 38)
invOpenBtn.Position = UDim2.fromOffset(0, 48)
invOpenBtn.BackgroundColor3 = Color3.fromRGB(24, 24, 40)
invOpenBtn.BackgroundTransparency = 0.08
invOpenBtn.Font = Enum.Font.GothamBlack
invOpenBtn.TextSize = 14
invOpenBtn.TextColor3 = Color3.fromRGB(168, 212, 255)
invOpenBtn.Text = "ИНВЕНТАРЬ"
invOpenBtn.Parent = leftTop
addCorner(invOpenBtn, 10)
addStroke(invOpenBtn, Color3.fromRGB(112, 168, 232), 1.6)

-- Кнопка "Квесты Босса Енотов"
local questOpenBtn = Instance.new("TextButton")
questOpenBtn.Name = "RaccoonQuestButton"
questOpenBtn.Size = UDim2.fromOffset(196, 40)
questOpenBtn.Position = UDim2.fromOffset(0, 92)
questOpenBtn.BackgroundColor3 = Color3.fromRGB(34, 28, 38)
questOpenBtn.BackgroundTransparency = 0.08
questOpenBtn.Font = Enum.Font.GothamBlack
questOpenBtn.TextSize = 13
questOpenBtn.TextColor3 = Color3.fromRGB(250, 212, 102)
questOpenBtn.Text = "КВЕСТЫ БОССА ЕНОТОВ"
questOpenBtn.Parent = leftTop
addCorner(questOpenBtn, 10)
local questBtnStroke = addStroke(questOpenBtn, Color3.fromRGB(224, 178, 56), 1.8)

-- Мини-индикатор активного оружия и квеста
local equippedBadge = Instance.new("TextLabel")
equippedBadge.Size = UDim2.fromOffset(210, 18)
equippedBadge.Position = UDim2.fromOffset(2, 136)
equippedBadge.BackgroundTransparency = 1
equippedBadge.Font = Enum.Font.GothamBold
equippedBadge.TextSize = 11
equippedBadge.TextXAlignment = Enum.TextXAlignment.Left
equippedBadge.TextColor3 = Color3.fromRGB(196, 204, 224)
equippedBadge.Text = "Надето: Обычный дротик (1 HP)"
equippedBadge.Parent = leftTop

local questMiniTracker = Instance.new("TextLabel")
questMiniTracker.Size = UDim2.fromOffset(220, 18)
questMiniTracker.Position = UDim2.fromOffset(2, 154)
questMiniTracker.BackgroundTransparency = 1
questMiniTracker.Font = Enum.Font.GothamBold
questMiniTracker.TextSize = 11
questMiniTracker.TextXAlignment = Enum.TextXAlignment.Left
questMiniTracker.TextColor3 = Color3.fromRGB(242, 204, 92)
questMiniTracker.Text = "Енот: нажми чтобы взять квест"
questMiniTracker.Parent = leftTop

-- Карточки Trials ниже
local trialsPanel = Instance.new("Frame")
trialsPanel.Name = "TrialsPanel"
trialsPanel.Size = UDim2.fromOffset(196, 118)
trialsPanel.Position = UDim2.fromOffset(0, 178)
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

local function closeAllModals()
	isShopOpen = false
	isQuestOpen = false
	isInvOpen = false
	shopOverlay.Visible = false
end

local function setShopOpen(open: boolean)
	closeAllModals()
	isShopOpen = open
	shopOverlay.Visible = open
	if open then
		isPointerDown = false
		isAimActive = false
		setPreviewVisible(false)
	end
end

-- === ОКНО КВЕСТОВ БОССА ЕНОТОВ (10 квестов -> ЛУК) ===
local questOverlay = Instance.new("TextButton")
questOverlay.Name = "QuestOverlay"
questOverlay.Size = UDim2.fromScale(1, 1)
questOverlay.BackgroundColor3 = Color3.fromRGB(8, 8, 14)
questOverlay.BackgroundTransparency = 0.42
questOverlay.AutoButtonColor = false
questOverlay.Text = ""
questOverlay.Visible = false
questOverlay.ZIndex = 20
questOverlay.Parent = screenGui

local questModal = Instance.new("Frame")
questModal.Name = "QuestModal"
questModal.AnchorPoint = Vector2.new(0.5, 0.5)
questModal.Size = UDim2.fromOffset(500, 320)
questModal.Position = UDim2.fromScale(0.5, 0.5)
questModal.BackgroundColor3 = Color3.fromRGB(18, 18, 28)
questModal.BackgroundTransparency = 0.04
questModal.ZIndex = 21
questModal.Parent = questOverlay
addCorner(questModal, 18)
addStroke(questModal, Color3.fromRGB(226, 178, 56), 2.2)

local questHeader = Instance.new("TextLabel")
questHeader.Size = UDim2.new(1, -120, 0, 34)
questHeader.Position = UDim2.fromOffset(20, 14)
questHeader.BackgroundTransparency = 1
questHeader.Font = Enum.Font.GothamBlack
questHeader.TextSize = 20
questHeader.TextXAlignment = Enum.TextXAlignment.Left
questHeader.TextColor3 = Color3.fromRGB(246, 208, 92)
questHeader.Text = "БОСС ЕНОТ • КВЕСТЫ (1/10)"
questHeader.ZIndex = 22
questHeader.Parent = questModal

local questCloseBtn = Instance.new("TextButton")
questCloseBtn.Size = UDim2.fromOffset(90, 32)
questCloseBtn.Position = UDim2.new(1, -106, 0, 14)
questCloseBtn.BackgroundColor3 = Color3.fromRGB(48, 34, 42)
questCloseBtn.Font = Enum.Font.GothamBlack
questCloseBtn.TextSize = 13
questCloseBtn.TextColor3 = Color3.fromRGB(245, 225, 230)
questCloseBtn.Text = "Закрыть"
questCloseBtn.ZIndex = 22
questCloseBtn.Parent = questModal
addCorner(questCloseBtn, 10)
addStroke(questCloseBtn, Color3.fromRGB(190, 96, 112), 1.4)

local questQuoteBox = Instance.new("Frame")
questQuoteBox.Size = UDim2.new(1, -112, 0, 66)
questQuoteBox.Position = UDim2.fromOffset(92, 54)
questQuoteBox.BackgroundColor3 = Color3.fromRGB(26, 24, 38)
questQuoteBox.ZIndex = 22
questQuoteBox.Parent = questModal
addCorner(questQuoteBox, 10)
addStroke(questQuoteBox, Color3.fromRGB(122, 108, 162), 1.4)

-- 2D-портрет Босса Енота в фиолетовой куртке внутри окна квестов
createRaccoonPortrait(questModal, UDim2.fromOffset(64, 64), UDim2.fromOffset(20, 55), 22)

local questDialogueLbl = Instance.new("TextLabel")
questDialogueLbl.Size = UDim2.new(1, -20, 1, -10)
questDialogueLbl.Position = UDim2.fromOffset(10, 5)
questDialogueLbl.BackgroundTransparency = 1
questDialogueLbl.Font = Enum.Font.GothamBold
questDialogueLbl.TextSize = 13
questDialogueLbl.TextWrapped = true
questDialogueLbl.TextXAlignment = Enum.TextXAlignment.Left
questDialogueLbl.TextColor3 = Color3.fromRGB(232, 236, 248)
questDialogueLbl.Text = "«Покажи мне свою меткость!»"
questDialogueLbl.ZIndex = 23
questDialogueLbl.Parent = questQuoteBox

local questTitleLbl = Instance.new("TextLabel")
questTitleLbl.Size = UDim2.new(1, -40, 0, 24)
questTitleLbl.Position = UDim2.fromOffset(20, 122)
questTitleLbl.BackgroundTransparency = 1
questTitleLbl.Font = Enum.Font.GothamBlack
questTitleLbl.TextSize = 16
questTitleLbl.TextXAlignment = Enum.TextXAlignment.Left
questTitleLbl.TextColor3 = Color3.fromRGB(248, 224, 118)
questTitleLbl.Text = "Квест 1: Идеальный глаз"
questTitleLbl.ZIndex = 22
questTitleLbl.Parent = questModal

local questDescLbl = Instance.new("TextLabel")
questDescLbl.Size = UDim2.new(1, -40, 0, 22)
questDescLbl.Position = UDim2.fromOffset(20, 146)
questDescLbl.BackgroundTransparency = 1
questDescLbl.Font = Enum.Font.GothamMedium
questDescLbl.TextSize = 13
questDescLbl.TextXAlignment = Enum.TextXAlignment.Left
questDescLbl.TextColor3 = Color3.fromRGB(204, 212, 232)
questDescLbl.Text = "Сделай 5 идеальных попаданий в центр (Bullseye)"
questDescLbl.ZIndex = 22
questDescLbl.Parent = questModal

local questBarBg = Instance.new("Frame")
questBarBg.Size = UDim2.new(1, -40, 0, 20)
questBarBg.Position = UDim2.fromOffset(20, 176)
questBarBg.BackgroundColor3 = Color3.fromRGB(32, 34, 48)
questBarBg.BorderSizePixel = 0
questBarBg.ZIndex = 22
questBarBg.Parent = questModal
addCorner(questBarBg, 10)

local questBarFill = Instance.new("Frame")
questBarFill.Size = UDim2.fromScale(0, 1)
questBarFill.BackgroundColor3 = Color3.fromRGB(236, 186, 52)
questBarFill.BorderSizePixel = 0
questBarFill.ZIndex = 23
questBarFill.Parent = questBarBg
addCorner(questBarFill, 10)

local questProgressText = Instance.new("TextLabel")
questProgressText.Size = UDim2.fromScale(1, 1)
questProgressText.BackgroundTransparency = 1
questProgressText.Font = Enum.Font.GothamBlack
questProgressText.TextSize = 12
questProgressText.TextColor3 = Color3.fromRGB(255, 255, 255)
questProgressText.TextStrokeTransparency = 0.2
questProgressText.Text = "0 / 5"
questProgressText.ZIndex = 24
questProgressText.Parent = questBarBg

local questRewardLbl = Instance.new("TextLabel")
questRewardLbl.Size = UDim2.new(1, -40, 0, 20)
questRewardLbl.Position = UDim2.fromOffset(20, 204)
questRewardLbl.BackgroundTransparency = 1
questRewardLbl.Font = Enum.Font.GothamBold
questRewardLbl.TextSize = 12
questRewardLbl.TextXAlignment = Enum.TextXAlignment.Left
questRewardLbl.TextColor3 = Color3.fromRGB(132, 234, 168)
questRewardLbl.Text = "Награда: +60 монет • За все 10 квестов: ЛУК БОССА ЕНОТА (3 HP!)"
questRewardLbl.ZIndex = 22
questRewardLbl.Parent = questModal

local questActionBtn = Instance.new("TextButton")
questActionBtn.Name = "QuestActionBtn"
questActionBtn.Size = UDim2.new(1, -40, 0, 44)
questActionBtn.Position = UDim2.new(0, 20, 1, -60)
questActionBtn.BackgroundColor3 = Color3.fromRGB(142, 98, 24)
questActionBtn.Font = Enum.Font.GothamBlack
questActionBtn.TextSize = 16
questActionBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
questActionBtn.Text = "Взять квест"
questActionBtn.ZIndex = 22
questActionBtn.Parent = questModal
addCorner(questActionBtn, 12)
local questActionStroke = addStroke(questActionBtn, Color3.fromRGB(246, 206, 78), 1.8)

-- === ОКНО ИНВЕНТАРЯ (Обычный дротик, Прокачанный дротик, Лук Енота и др.) ===
local invOverlay = Instance.new("TextButton")
invOverlay.Name = "InventoryOverlay"
invOverlay.Size = UDim2.fromScale(1, 1)
invOverlay.BackgroundColor3 = Color3.fromRGB(8, 8, 14)
invOverlay.BackgroundTransparency = 0.42
invOverlay.AutoButtonColor = false
invOverlay.Text = ""
invOverlay.Visible = false
invOverlay.ZIndex = 20
invOverlay.Parent = screenGui

local invModal = Instance.new("Frame")
invModal.Name = "InventoryModal"
invModal.AnchorPoint = Vector2.new(0.5, 0.5)
invModal.Size = UDim2.fromOffset(580, 420)
invModal.Position = UDim2.fromScale(0.5, 0.5)
invModal.BackgroundColor3 = Color3.fromRGB(18, 18, 28)
invModal.BackgroundTransparency = 0.04
invModal.ZIndex = 21
invModal.Parent = invOverlay
addCorner(invModal, 18)
addStroke(invModal, Color3.fromRGB(112, 168, 232), 2.2)

local invHeader = Instance.new("TextLabel")
invHeader.Size = UDim2.new(1, -120, 0, 36)
invHeader.Position = UDim2.fromOffset(20, 14)
invHeader.BackgroundTransparency = 1
invHeader.Font = Enum.Font.GothamBlack
invHeader.TextSize = 22
invHeader.TextXAlignment = Enum.TextXAlignment.Left
invHeader.TextColor3 = Color3.fromRGB(168, 212, 255)
invHeader.Text = "ИНВЕНТАРЬ ОРУЖИЯ"
invHeader.ZIndex = 22
invHeader.Parent = invModal

local invCloseBtn = Instance.new("TextButton")
invCloseBtn.Size = UDim2.fromOffset(92, 34)
invCloseBtn.Position = UDim2.new(1, -108, 0, 14)
invCloseBtn.BackgroundColor3 = Color3.fromRGB(48, 34, 42)
invCloseBtn.Font = Enum.Font.GothamBlack
invCloseBtn.TextSize = 13
invCloseBtn.TextColor3 = Color3.fromRGB(245, 225, 230)
invCloseBtn.Text = "Закрыть"
invCloseBtn.ZIndex = 22
invCloseBtn.Parent = invModal
addCorner(invCloseBtn, 10)
addStroke(invCloseBtn, Color3.fromRGB(190, 96, 112), 1.4)

local invGridHolder = Instance.new("ScrollingFrame")
invGridHolder.Size = UDim2.new(1, -32, 1, -72)
invGridHolder.Position = UDim2.fromOffset(16, 58)
invGridHolder.BackgroundTransparency = 1
invGridHolder.BorderSizePixel = 0
invGridHolder.ScrollBarThickness = 5
invGridHolder.CanvasSize = UDim2.fromOffset(0, 440)
invGridHolder.ZIndex = 22
invGridHolder.Parent = invModal

local invGrid = Instance.new("UIGridLayout")
invGrid.CellSize = UDim2.fromOffset(264, 98)
invGrid.CellPadding = UDim2.fromOffset(12, 10)
invGrid.SortOrder = Enum.SortOrder.LayoutOrder
invGrid.Parent = invGridHolder

local invCards: { [Config.DartTypeId]: ShopCardUI } = {}
for orderIdx, dartId in ipairs(Config.INVENTORY_ORDER) do
	local spec = Config.DART_TYPES[dartId]
	local card = Instance.new("Frame")
	card.Name = "InvCard_" .. dartId
	card.LayoutOrder = orderIdx
	card.BackgroundColor3 = Color3.fromRGB(24, 24, 38)
	card.ZIndex = 23
	card.Parent = invGridHolder
	addCorner(card, 12)
	local cardStroke = addStroke(card, if dartId == "Bow" then Color3.fromRGB(246, 206, 68) else Color3.fromRGB(64, 68, 96), 1.6)

	local badge = Instance.new("Frame")
	badge.Size = UDim2.fromOffset(48, 42)
	badge.Position = UDim2.fromOffset(10, 10)
	badge.BackgroundColor3 = spec.BodyColor
	badge.ZIndex = 24
	badge.Parent = card
	addCorner(badge, 10)
	addStroke(badge, spec.Color, 2)

	local badgeTag = Instance.new("TextLabel")
	badgeTag.Size = UDim2.fromScale(1, 1)
	badgeTag.BackgroundTransparency = 1
	badgeTag.Font = Enum.Font.GothamBlack
	badgeTag.TextSize = 11
	badgeTag.TextColor3 = spec.Color
	badgeTag.Text = spec.ShortTag
	badgeTag.ZIndex = 25
	badgeTag.Parent = badge

	local titleLbl = Instance.new("TextLabel")
	titleLbl.Size = UDim2.new(1, -70, 0, 18)
	titleLbl.Position = UDim2.fromOffset(66, 8)
	titleLbl.BackgroundTransparency = 1
	titleLbl.Font = Enum.Font.GothamBlack
	titleLbl.TextSize = 13
	titleLbl.TextXAlignment = Enum.TextXAlignment.Left
	titleLbl.TextColor3 = if dartId == "Bow" then Color3.fromRGB(248, 214, 82) else Color3.fromRGB(238, 242, 252)
	titleLbl.Text = spec.Name
	titleLbl.ZIndex = 24
	titleLbl.Parent = card

	local descLbl = Instance.new("TextLabel")
	descLbl.Size = UDim2.new(1, -70, 0, 26)
	descLbl.Position = UDim2.fromOffset(66, 27)
	descLbl.BackgroundTransparency = 1
	descLbl.Font = Enum.Font.GothamMedium
	descLbl.TextSize = 10
	descLbl.TextWrapped = true
	descLbl.TextXAlignment = Enum.TextXAlignment.Left
	descLbl.TextYAlignment = Enum.TextYAlignment.Top
	descLbl.TextColor3 = Color3.fromRGB(184, 192, 214)
	descLbl.Text = spec.Description
	descLbl.ZIndex = 24
	descLbl.Parent = card

	local actionBtn = Instance.new("TextButton")
	actionBtn.Size = UDim2.new(1, -20, 0, 26)
	actionBtn.Position = UDim2.new(0, 10, 1, -34)
	actionBtn.BackgroundColor3 = Color3.fromRGB(48, 42, 24)
	actionBtn.Font = Enum.Font.GothamBlack
	actionBtn.TextSize = 12
	actionBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	actionBtn.Text = "Надеть"
	actionBtn.ZIndex = 24
	actionBtn.Parent = card
	addCorner(actionBtn, 8)
	local actionStroke = addStroke(actionBtn, Color3.fromRGB(168, 134, 242), 1.4)

	actionBtn.Activated:Connect(function()
		SoundManager.Play("UiClick")
		if unlockedDarts[dartId] then
			selectOrBuyDartRemote:FireServer(dartId)
		elseif dartId == "Bow" then
			-- Переход к квестам Босса Енота
			isInvOpen = false
			invOverlay.Visible = false
			isQuestOpen = true
			questOverlay.Visible = true
		else
			-- Покупка прямо из инвентаря или переход в магазин
			selectOrBuyDartRemote:FireServer(dartId)
		end
	end)

	invCards[dartId] = {
		Frame = card,
		Stroke = cardStroke,
		ActionBtn = actionBtn,
		ActionStroke = actionStroke,
	}
end

local function setQuestOpen(open: boolean)
	closeAllModals()
	questOverlay.Visible = false
	invOverlay.Visible = false
	isQuestOpen = open
	questOverlay.Visible = open
	if open then
		isPointerDown = false
		isAimActive = false
		setPreviewVisible(false)
	end
end

local function setInvOpen(open: boolean)
	closeAllModals()
	questOverlay.Visible = false
	invOverlay.Visible = false
	isInvOpen = open
	invOverlay.Visible = open
	if open then
		isPointerDown = false
		isAimActive = false
		setPreviewVisible(false)
	end
end

shopOpenBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	local target = not isShopOpen
	questOverlay.Visible = false
	invOverlay.Visible = false
	setShopOpen(target)
end)
shopCloseBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	setShopOpen(false)
end)
shopOverlay.Activated:Connect(function()
	SoundManager.Play("UiClick")
	setShopOpen(false)
end)

questOpenBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	setQuestOpen(not isQuestOpen)
end)
questCloseBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	setQuestOpen(false)
end)
questOverlay.Activated:Connect(function()
	SoundManager.Play("UiClick")
	setQuestOpen(false)
end)

invOpenBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	setInvOpen(not isInvOpen)
end)
invCloseBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	setInvOpen(false)
end)
invOverlay.Activated:Connect(function()
	SoundManager.Play("UiClick")
	setInvOpen(false)
end)

questActionBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	if questIndex > #Config.QUESTS then
		setInvOpen(true)
		return
	end
	local q = Config.QUESTS[questIndex]
	if not q then
		return
	end
	if not questActive then
		questActionRemote:FireServer("Accept")
	elseif questProgress >= q.Target then
		questActionRemote:FireServer("Claim")
	end
end)

local topQuestTitle: TextLabel
local topQuestDesc: TextLabel
local topQuestBarFill: Frame
local topQuestProgLbl: TextLabel
local topQuestQuickBtn: TextButton
local topRaccoonStroke: UIStroke

local function refreshQuestUI()
	if questIndex > #Config.QUESTS then
		questHeader.Text = "БОСС ЕНОТ • ВСЕ 10 КВЕСТОВ ПРОЙДЕНЫ!"
		questDialogueLbl.Text = "«" .. Config.RACCOON_FINAL_QUOTE .. "»"
		questTitleLbl.Text = "Легендарная награда получена!"
		questDescLbl.Text = "Лук Босса Енота (3 HP + пробитие) ждёт в Инвентаре."
		questBarFill.Size = UDim2.fromScale(1, 1)
		questBarFill.BackgroundColor3 = Color3.fromRGB(98, 224, 148)
		questProgressText.Text = "10 / 10 ЗАВЕРШЕНО"
		questRewardLbl.Text = "Статус: Лук Босса Енота открыт!"
		questActionBtn.Text = "Открыть Инвентарь"
		questActionBtn.BackgroundColor3 = Color3.fromRGB(34, 108, 68)
		questActionStroke.Color = Color3.fromRGB(115, 236, 162)
		questMiniTracker.Text = "Енот: Лук получен! (10/10)"
		questBtnStroke.Color = Color3.fromRGB(115, 236, 162)
		if topQuestTitle then
			topQuestTitle.Text = "БОСС ЕНОТ • 10/10 ПРОЙДЕНО!"
			topQuestDesc.Text = "«Ты достоин чего-то лучшего!»"
			topQuestBarFill.Size = UDim2.fromScale(1, 1)
			topQuestBarFill.BackgroundColor3 = Color3.fromRGB(98, 224, 148)
			topQuestProgLbl.Text = "ЛУК В ИНВЕНТАРЕ"
			topQuestQuickBtn.Text = "Инвентарь"
			topQuestQuickBtn.BackgroundColor3 = Color3.fromRGB(36, 118, 72)
			topRaccoonStroke.Color = Color3.fromRGB(115, 236, 162)
		end
		return
	end

	local q = Config.QUESTS[questIndex]
	if not q then
		return
	end
	questHeader.Text = string.format("БОСС ЕНОТ • КВЕСТ %d / %d", questIndex, #Config.QUESTS)
	questDialogueLbl.Text = "«" .. q.Dialogue .. "»"
	questTitleLbl.Text = string.format("Квест %d: %s", q.Id, q.Title)
	questDescLbl.Text = q.Description
	local ratio = math.clamp(questProgress / math.max(1, q.Target), 0, 1)
	questBarFill.Size = UDim2.fromScale(ratio, 1)
	questProgressText.Text = string.format("%d / %d", math.min(questProgress, q.Target), q.Target)

	local finalHint = if questIndex == #Config.QUESTS
		then " + ФИНАЛЬНАЯ НАГРАДА: ЛУК!"
		else " • За 10/10: ЛУК (3 HP)"
	questRewardLbl.Text = string.format("Награда: +%d монет%s", q.RewardCoins, finalHint)

	if topQuestTitle then
		topQuestTitle.Text = string.format("БОСС ЕНОТ • КВЕСТ %d/%d (+%d)", questIndex, #Config.QUESTS, q.RewardCoins)
		topQuestDesc.Text = q.Title .. ": " .. q.Description
		topQuestBarFill.Size = UDim2.fromScale(ratio, 1)
		topQuestProgLbl.Text = string.format("%d / %d", math.min(questProgress, q.Target), q.Target)
	end

	if not questActive then
		questBarFill.BackgroundColor3 = Color3.fromRGB(122, 130, 162)
		questActionBtn.Text = "Взять квест"
		questActionBtn.BackgroundColor3 = Color3.fromRGB(142, 98, 24)
		questActionStroke.Color = Color3.fromRGB(246, 206, 78)
		questMiniTracker.Text = string.format("Енот: доступен квест %d/10", questIndex)
		questBtnStroke.Color = Color3.fromRGB(224, 178, 56)
		if topQuestQuickBtn then
			topQuestBarFill.BackgroundColor3 = Color3.fromRGB(122, 130, 162)
			topQuestQuickBtn.Text = "Взять"
			topQuestQuickBtn.BackgroundColor3 = Color3.fromRGB(132, 74, 214)
			topRaccoonStroke.Color = Color3.fromRGB(178, 96, 242)
		end
	elseif questProgress >= q.Target then
		questBarFill.BackgroundColor3 = Color3.fromRGB(98, 224, 148)
		questActionBtn.Text = if questIndex == #Config.QUESTS then "Забрать ЛУК и награду!" else "Забрать награду!"
		questActionBtn.BackgroundColor3 = Color3.fromRGB(36, 128, 76)
		questActionStroke.Color = Color3.fromRGB(124, 244, 168)
		questMiniTracker.Text = string.format("Енот: квест %d ГОТОВ! Забери!", questIndex)
		questBtnStroke.Color = Color3.fromRGB(115, 242, 162)
		if topQuestQuickBtn then
			topQuestBarFill.BackgroundColor3 = Color3.fromRGB(98, 224, 148)
			topQuestQuickBtn.Text = "Забрать!"
			topQuestQuickBtn.BackgroundColor3 = Color3.fromRGB(36, 128, 76)
			topRaccoonStroke.Color = Color3.fromRGB(115, 242, 162)
		end
	else
		questBarFill.BackgroundColor3 = Color3.fromRGB(236, 186, 52)
		questActionBtn.Text = string.format("В процессе (%d / %d)", questProgress, q.Target)
		questActionBtn.BackgroundColor3 = Color3.fromRGB(40, 42, 62)
		questActionStroke.Color = Color3.fromRGB(112, 118, 152)
		questMiniTracker.Text = string.format("Квест %d: %d/%d (%s)", questIndex, questProgress, q.Target, q.Title)
		questBtnStroke.Color = Color3.fromRGB(224, 178, 56)
		if topQuestQuickBtn then
			topQuestBarFill.BackgroundColor3 = Color3.fromRGB(236, 186, 52)
			topQuestQuickBtn.Text = "Квест"
			topQuestQuickBtn.BackgroundColor3 = Color3.fromRGB(44, 42, 68)
			topRaccoonStroke.Color = Color3.fromRGB(236, 186, 56)
		end
	end
end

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

	-- Обновляем карточки Инвентаря (включая Прокачанный дротик и Лук Босса Енота)
	for _, dartId in ipairs(Config.INVENTORY_ORDER) do
		local spec = Config.DART_TYPES[dartId]
		local ui = invCards[dartId]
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
			ui.Stroke.Color = if dartId == "Bow" then Color3.fromRGB(246, 206, 68) else Color3.fromRGB(94, 98, 136)
		elseif dartId == "Bow" then
			local doneCount = math.min(questIndex - 1, #Config.QUESTS)
			ui.ActionBtn.Text = string.format("Квесты Енота: %d/10", doneCount)
			ui.ActionBtn.BackgroundColor3 = Color3.fromRGB(46, 36, 24)
			ui.ActionStroke.Color = Color3.fromRGB(224, 178, 56)
			ui.Stroke.Color = Color3.fromRGB(152, 118, 44)
		else
			local canAfford = currentCoins >= spec.Price
			ui.ActionBtn.Text = string.format("Купить (%d)", spec.Price)
			ui.ActionBtn.BackgroundColor3 = if canAfford then Color3.fromRGB(132, 92, 24) else Color3.fromRGB(34, 32, 44)
			ui.ActionStroke.Color = if canAfford then Color3.fromRGB(242, 198, 68) else Color3.fromRGB(86, 76, 88)
			ui.Stroke.Color = Color3.fromRGB(56, 60, 84)
		end
	end

	refreshQuestUI()
end

-- === ВЕРХНИЙ ЦЕНТР: 2D БОСС ЕНОТ С КВЕСТАМИ НАВЕРХУ + УРОВЕНЬ + КОМБО + TRIAL ===
local centerTop = Instance.new("Frame")
centerTop.Name = "CenterTop"
centerTop.Size = UDim2.fromOffset(440, 150)
centerTop.Position = UDim2.new(0.5, -220, 0, 8)
centerTop.BackgroundTransparency = 1
centerTop.Parent = screenGui

-- Верхняя 2D-панель квеста Босса Енота (всегда видна наверху!)
local topRaccoonBar = Instance.new("TextButton")
topRaccoonBar.Name = "TopRaccoonQuestBar"
topRaccoonBar.Size = UDim2.fromOffset(436, 68)
topRaccoonBar.Position = UDim2.fromOffset(2, 0)
topRaccoonBar.BackgroundColor3 = Color3.fromRGB(22, 18, 34)
topRaccoonBar.BackgroundTransparency = 0.08
topRaccoonBar.AutoButtonColor = false
topRaccoonBar.Text = ""
topRaccoonBar.Parent = centerTop
addCorner(topRaccoonBar, 14)
topRaccoonStroke = addStroke(topRaccoonBar, Color3.fromRGB(178, 96, 242), 2)

-- 2D-портрет Босса Енота в фиолетовой куртке слева в верхней панели
createRaccoonPortrait(topRaccoonBar, UDim2.fromOffset(54, 54), UDim2.fromOffset(8, 7), 3)

topQuestTitle = Instance.new("TextLabel")
topQuestTitle.Size = UDim2.new(1, -172, 0, 18)
topQuestTitle.Position = UDim2.fromOffset(70, 6)
topQuestTitle.BackgroundTransparency = 1
topQuestTitle.Font = Enum.Font.GothamBlack
topQuestTitle.TextSize = 12
topQuestTitle.TextXAlignment = Enum.TextXAlignment.Left
topQuestTitle.TextColor3 = Color3.fromRGB(246, 208, 92)
topQuestTitle.Text = "БОСС ЕНОТ • КВЕСТ 1/10"
topQuestTitle.Parent = topRaccoonBar

topQuestDesc = Instance.new("TextLabel")
topQuestDesc.Size = UDim2.new(1, -172, 0, 16)
topQuestDesc.Position = UDim2.fromOffset(70, 24)
topQuestDesc.BackgroundTransparency = 1
topQuestDesc.Font = Enum.Font.GothamBold
topQuestDesc.TextSize = 11
topQuestDesc.TextXAlignment = Enum.TextXAlignment.Left
topQuestDesc.TextColor3 = Color3.fromRGB(224, 230, 248)
topQuestDesc.Text = "Идеальный глаз: 5 Bullseye"
topQuestDesc.Parent = topRaccoonBar

local topQuestBarBg = Instance.new("Frame")
topQuestBarBg.Size = UDim2.new(1, -176, 0, 12)
topQuestBarBg.Position = UDim2.fromOffset(70, 46)
topQuestBarBg.BackgroundColor3 = Color3.fromRGB(36, 32, 54)
topQuestBarBg.BorderSizePixel = 0
topQuestBarBg.Parent = topRaccoonBar
addCorner(topQuestBarBg, 6)

topQuestBarFill = Instance.new("Frame")
topQuestBarFill.Size = UDim2.fromScale(0, 1)
topQuestBarFill.BackgroundColor3 = Color3.fromRGB(236, 186, 52)
topQuestBarFill.BorderSizePixel = 0
topQuestBarFill.Parent = topQuestBarBg
addCorner(topQuestBarFill, 6)

topQuestProgLbl = Instance.new("TextLabel")
topQuestProgLbl.Size = UDim2.fromScale(1, 1)
topQuestProgLbl.BackgroundTransparency = 1
topQuestProgLbl.Font = Enum.Font.GothamBlack
topQuestProgLbl.TextSize = 9
topQuestProgLbl.TextColor3 = Color3.fromRGB(255, 255, 255)
topQuestProgLbl.Text = "0 / 5"
topQuestProgLbl.Parent = topQuestBarBg

topQuestQuickBtn = Instance.new("TextButton")
topQuestQuickBtn.Size = UDim2.fromOffset(88, 36)
topQuestQuickBtn.Position = UDim2.new(1, -96, 0.5, -18)
topQuestQuickBtn.BackgroundColor3 = Color3.fromRGB(132, 74, 214)
topQuestQuickBtn.Font = Enum.Font.GothamBlack
topQuestQuickBtn.TextSize = 12
topQuestQuickBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
topQuestQuickBtn.Text = "Взять"
topQuestQuickBtn.Parent = topRaccoonBar
addCorner(topQuestQuickBtn, 10)
addStroke(topQuestQuickBtn, Color3.fromRGB(236, 198, 92), 1.4)

topRaccoonBar.Activated:Connect(function()
	SoundManager.Play("UiClick")
	setQuestOpen(true)
end)

topQuestQuickBtn.Activated:Connect(function()
	SoundManager.Play("UiClick")
	if questIndex > #Config.QUESTS then
		setInvOpen(true)
		return
	end
	local q = Config.QUESTS[questIndex]
	if not q then
		return
	end
	if not questActive then
		questActionRemote:FireServer("Accept")
	elseif questProgress >= q.Target then
		questActionRemote:FireServer("Claim")
	else
		setQuestOpen(true)
	end
end)

local levelPill = Instance.new("Frame")
levelPill.Size = UDim2.fromOffset(156, 26)
levelPill.Position = UDim2.new(0.5, -78, 0, 74)
levelPill.BackgroundColor3 = Color3.fromRGB(20, 20, 32)
levelPill.BackgroundTransparency = 0.14
levelPill.Parent = centerTop
addCorner(levelPill, 8)
addStroke(levelPill, Color3.fromRGB(142, 108, 224), 1.4)

local levelLabel = Instance.new("TextLabel")
levelLabel.Size = UDim2.fromScale(1, 1)
levelLabel.BackgroundTransparency = 1
levelLabel.Font = Enum.Font.GothamBlack
levelLabel.TextSize = 13
levelLabel.TextColor3 = Color3.fromRGB(235, 240, 252)
levelLabel.Text = "УРОВЕНЬ 1"
levelLabel.Parent = levelPill

local comboLabel = Instance.new("TextLabel")
comboLabel.Name = "ComboLabel"
comboLabel.Size = UDim2.fromOffset(220, 32)
comboLabel.Position = UDim2.new(0.5, -110, 0, 104)
comboLabel.BackgroundTransparency = 1
comboLabel.Font = Enum.Font.GothamBlack
comboLabel.TextSize = 22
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
trialHud.Size = UDim2.fromOffset(286, 52)
trialHud.Position = UDim2.new(0.5, -143, 0, 104)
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
		if typeof(data.QuestIndex) == "number" then
			questIndex = data.QuestIndex
		end
		if typeof(data.QuestActive) == "boolean" then
			questActive = data.QuestActive
		end
		if typeof(data.QuestProgress) == "number" then
			questProgress = data.QuestProgress
		end
		applyModeState(data)
		refreshShopUI()
	elseif eventType == "QuestUpdate" then
		if typeof(data.QuestIndex) == "number" then
			questIndex = data.QuestIndex
		end
		if typeof(data.QuestActive) == "boolean" then
			questActive = data.QuestActive
		end
		if typeof(data.QuestProgress) == "number" then
			questProgress = data.QuestProgress
		end
		refreshQuestUI()
		if data.JustCompleted == true then
			SoundManager.Play("CoinPickup")
			showCenterBanner("КВЕСТ ВЫПОЛНЕН!", "Открой «Квесты Босса Енотов» и забери награду!", Color3.fromRGB(246, 208, 72), 1.8)
		end
	elseif eventType == "QuestClaimed" then
		SoundManager.Play("CoinPickup")
		local rew = (data.RewardCoins :: number?) or 60
		showCenterBanner("НАГРАДА ПОЛУЧЕНА!", string.format("+%d монет • Доступен следующий квест Енота!", rew), Color3.fromRGB(115, 236, 162), 1.6)
	elseif eventType == "BowUnlocked" then
		SoundManager.Play("LevelComplete")
		showCenterBanner("ТЫ ДОСТОИН ЧЕГО-ТО ЛУЧШЕГО!", "Босс Енот подарил тебе ЛУК (3 HP)! Он уже в Инвентаре!", Color3.fromRGB(248, 212, 68), 3.2)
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
	if gameProcessed or isAnyModalOpen() then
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
	if not isPointerDown or isAnyModalOpen() then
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

	local shouldFire = isAimActive and not isAnyModalOpen()
	isPointerDown = false
	isAimActive = false
	activeTouchInput = nil
	setPreviewVisible(false)

	if shouldFire then
		if equippedDart == "Strong" or equippedDart == "Bow" then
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

	if isAimActive and not isAnyModalOpen() then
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
