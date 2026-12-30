--!strict
--[[
	DartAlleyServer (Script)
	Путь в Roblox Studio: ServerScriptService/DartAlleyServer

	Серверная логика 2.5D-игры "Dart Alley":
	- Этап 1: Тёмная неоновая аркадная арена (Workspace.GameArena), кирпичная стена,
	  неоновая вывеска "DART ALLEY", тёплые подвесные лампы, объёмные мишени с кольцами
	  и Bullseye, плавное осыпание башни через TweenService, объёмная шестерёнка.
	- Этап 4: Особые блоки (Normal, Armored, Explosive, Jackpot), комбо x1..x5 и волны.
	- Этап 5: Магазин 5 дротиков (Basic, Triple, Piercing, Explosive, Ricochet),
	  режимы Score Trial и Boss Trial, сохранение через DataStoreService (в pcall).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Lighting = game:GetService("Lighting")
local TweenService = game:GetService("TweenService")
local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local Debris = game:GetService("Debris")

local Config = require(ReplicatedStorage:WaitForChild("DartAlleyConfig"))

-- DataStore (безопасная обёртка в pcall для работы в Studio без API Access)
local dataStore: DataStore? = nil
do
	local ok, store = pcall(function()
		return DataStoreService:GetDataStore("DartAlleyProgress_v1")
	end)
	if ok and store then
		dataStore = store
	end
end

-- Создаём RemoteEvent'ы в ReplicatedStorage/DartAlleyRemotes
local remotesFolder = ReplicatedStorage:FindFirstChild("DartAlleyRemotes") :: Folder?
if not remotesFolder then
	remotesFolder = Instance.new("Folder")
	remotesFolder.Name = "DartAlleyRemotes"
	remotesFolder.Parent = ReplicatedStorage
end

local function getOrCreateRemote(name: string): RemoteEvent
	local existing = remotesFolder:FindFirstChild(name)
	if existing and existing:IsA("RemoteEvent") then
		return existing
	end
	local remote = Instance.new("RemoteEvent")
	remote.Name = name
	remote.Parent = remotesFolder
	return remote
end

local throwDartRemote = getOrCreateRemote("ThrowDart")
local selectOrBuyDartRemote = getOrCreateRemote("SelectOrBuyDart")
local startTrialRemote = getOrCreateRemote("StartTrial")
local resetRoundRemote = getOrCreateRemote("ResetRound")
local saveSettingsRemote = getOrCreateRemote("SaveSettings")
local gameEventRemote = getOrCreateRemote("GameEvent")

-- Типы состояния игрока и объектов
type PlayerProfile = {
	Coins: number,
	Level: number,
	UnlockedDarts: { [string]: boolean },
	EquippedDart: Config.DartTypeId,
	ThrowSensitivity: number,
	Combo: number,
}

type TowerSegmentEntry = {
	Model: Model,
	Body: BasePart,
	BlockType: Config.BlockTypeId,
	Height: number,
	CenterY: number,
	HP: number,
	MaxHP: number,
	BaseCoins: number,
	Destroyed: boolean,
}

type ActiveDart = {
	Owner: Player,
	DartType: Config.DartTypeId,
	Model: Model,
	Origin: Vector3,
	Velocity: Vector3,
	Elapsed: number,
	TotalElapsed: number,
	Bounces: number,
	MaxBounces: number,
	PiercesLeft: number,
	HitModels: { [Model]: boolean },
	HasHitTarget: boolean,
	HitGear: boolean,
	LastPos: Vector3,
}

-- Состояние арены (всё строго внутри Workspace.GameArena)
local arenaFolder: Folder
local gearModel: Model
local gearPivot: BasePart
local gearAxle: BasePart
local towerFolder: Folder
local coinsFolder: Folder
local projectilesFolder: Folder

local towerSegments: { TowerSegmentEntry } = {}
local bossModel: Model? = nil
local bossBody: BasePart? = nil
local bossHp = 0
local bossMaxHp = 18

local currentMode: Config.GameMode = "Normal"
local currentLevel = 1
local trialDartsLeft = 0
local trialScore = 0
local trialTargetScore = 250
local trialOwner: Player? = nil
local waveTransitioning = false

local activeDarts: { ActiveDart } = {}
local floorCoins: { BasePart } = {}
local profiles: { [Player]: PlayerProfile } = {}
local lastThrowTime: { [Player]: number } = {}
local lastActionTime: { [Player]: number } = {}

-- Вспомогательная функция создания детали
local function makePart(props: {
	Name: string,
	Size: Vector3,
	CFrame: CFrame,
	Color: Color3,
	Material: Enum.Material?,
	Anchored: boolean?,
	CanCollide: boolean?,
	CastShadow: boolean?,
	Transparency: number?,
	Shape: Enum.PartType?,
	Parent: Instance,
}): Part
	local part = Instance.new("Part")
	part.Name = props.Name
	part.Size = props.Size
	part.CFrame = props.CFrame
	part.Color = props.Color
	part.Material = props.Material or Enum.Material.SmoothPlastic
	part.Anchored = if props.Anchored ~= nil then props.Anchored else true
	part.CanCollide = if props.CanCollide ~= nil then props.CanCollide else true
	part.CastShadow = if props.CastShadow ~= nil then props.CastShadow else true
	part.Transparency = props.Transparency or 0
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	if props.Shape then
		part.Shape = props.Shape
	end
	part.Parent = props.Parent
	return part
end

-- Плавное перемещение модели через TweenService (без физических багов)
local function tweenModelPivot(model: Model, targetCFrame: CFrame, duration: number, style: Enum.EasingStyle)
	local cfVal = Instance.new("CFrameValue")
	cfVal.Value = model:GetPivot()
	local conn = cfVal:GetPropertyChangedSignal("Value"):Connect(function()
		if model.Parent then
			model:PivotTo(cfVal.Value)
		end
	end)
	local tween = TweenService:Create(
		cfVal,
		TweenInfo.new(duration, style, Enum.EasingDirection.Out),
		{ Value = targetCFrame }
	)
	tween.Completed:Connect(function()
		conn:Disconnect()
		cfVal:Destroy()
	end)
	tween:Play()
end

-- Эффект частиц (искры шестерёнки, взрыв, золотой фонтан джекпота, попадание)
local function spawnBurstEffect(
	position: Vector3,
	color1: Color3,
	color2: Color3,
	count: number,
	speedRange: NumberRange,
	sizeStart: number?
)
	local fxPart = Instance.new("Part")
	fxPart.Name = "BurstFX"
	fxPart.Size = Vector3.new(0.4, 0.4, 0.4)
	fxPart.Position = position
	fxPart.Anchored = true
	fxPart.CanCollide = false
	fxPart.Transparency = 1
	fxPart.Parent = projectilesFolder

	local emitter = Instance.new("ParticleEmitter")
	emitter.Color = ColorSequence.new(color1, color2)
	emitter.LightEmission = 1
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, sizeStart or 0.55),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Lifetime = NumberRange.new(0.25, 0.65)
	emitter.Speed = speedRange
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Rate = 0
	emitter.Parent = fxPart

	emitter:Emit(count)
	Debris:AddItem(fxPart, 1.1)
end

-- Настройка тёмной неоновой аркадной атмосферы (Этап 1)
local function setupLighting()
	Lighting.ClockTime = 2.0
	Lighting.Brightness = 1.4
	Lighting.Ambient = Color3.fromRGB(28, 26, 44)
	Lighting.OutdoorAmbient = Color3.fromRGB(22, 22, 38)
	Lighting.GlobalShadows = true
	Lighting.FogEnd = 10000

	local bloom = Lighting:FindFirstChild("DartAlleyBloom") :: BloomEffect?
	if not bloom then
		bloom = Instance.new("BloomEffect")
		bloom.Name = "DartAlleyBloom"
		bloom.Parent = Lighting
	end
	bloom.Intensity = 0.28
	bloom.Size = 20
	bloom.Threshold = 1.35

	local cc = Lighting:FindFirstChild("DartAlleyColorCorrection") :: ColorCorrectionEffect?
	if not cc then
		cc = Instance.new("ColorCorrectionEffect")
		cc.Name = "DartAlleyColorCorrection"
		cc.Parent = Lighting
	end
	cc.Brightness = 0.02
	cc.Contrast = 0.14
	cc.Saturation = 0.16
	cc.TintColor = Color3.fromRGB(246, 242, 255)
end

-- Отправка полного состояния игрока на клиент
local function syncProfileToClient(player: Player)
	local p = profiles[player]
	if not p then
		return
	end
	player:SetAttribute("Coins", p.Coins)
	player:SetAttribute("Level", p.Level)
	player:SetAttribute("Combo", p.Combo)
	player:SetAttribute("EquippedDart", p.EquippedDart)
	player:SetAttribute("ThrowSensitivity", p.ThrowSensitivity)

	local leaderstats = player:FindFirstChild("leaderstats")
	if leaderstats then
		local coinsVal = leaderstats:FindFirstChild("Coins")
		if coinsVal and coinsVal:IsA("IntValue") then
			coinsVal.Value = p.Coins
		end
		local levelVal = leaderstats:FindFirstChild("Level")
		if levelVal and levelVal:IsA("IntValue") then
			levelVal.Value = p.Level
		end
	end

	gameEventRemote:FireClient(player, "ProfileSync", {
		Coins = p.Coins,
		Level = p.Level,
		Combo = p.Combo,
		UnlockedDarts = p.UnlockedDarts,
		EquippedDart = p.EquippedDart,
		ThrowSensitivity = p.ThrowSensitivity,
		Mode = currentMode,
		TrialDartsLeft = trialDartsLeft,
		TrialScore = trialScore,
		TrialTargetScore = trialTargetScore,
		BossHp = bossHp,
		BossMaxHp = bossMaxHp,
	})
end

local function broadcastModeState()
	for _, plr in ipairs(Players:GetPlayers()) do
		gameEventRemote:FireClient(plr, "ModeState", {
			Mode = currentMode,
			Level = currentLevel,
			TrialDartsLeft = trialDartsLeft,
			TrialScore = trialScore,
			TrialTargetScore = trialTargetScore,
			BossHp = bossHp,
			BossMaxHp = bossMaxHp,
		})
	end
end

-- Загрузка и сохранение прогресса через DataStoreService (в pcall)
local function loadPlayerProfile(player: Player): PlayerProfile
	local profile: PlayerProfile = {
		Coins = 0,
		Level = 1,
		UnlockedDarts = { Basic = true },
		EquippedDart = "Basic",
		ThrowSensitivity = Config.DEFAULT_SENSITIVITY,
		Combo = 0,
	}

	if dataStore and player.UserId > 0 then
		local ok, saved = pcall(function()
			return (dataStore :: DataStore):GetAsync(tostring(player.UserId))
		end)
		if ok and typeof(saved) == "table" then
			local data = saved :: { [string]: any }
			if typeof(data.Coins) == "number" then
				profile.Coins = math.max(0, math.floor(data.Coins))
			end
			if typeof(data.Level) == "number" then
				profile.Level = math.max(1, math.floor(data.Level))
			end
			if typeof(data.ThrowSensitivity) == "number" then
				profile.ThrowSensitivity = math.clamp(data.ThrowSensitivity, Config.MIN_SENSITIVITY, Config.MAX_SENSITIVITY)
			end
			if typeof(data.UnlockedDarts) == "table" then
				for dartId, unlocked in pairs(data.UnlockedDarts) do
					if unlocked == true and Config.DART_TYPES[dartId :: Config.DartTypeId] then
						profile.UnlockedDarts[dartId] = true
					end
				end
			end
			if typeof(data.EquippedDart) == "string" and profile.UnlockedDarts[data.EquippedDart] then
				profile.EquippedDart = data.EquippedDart :: Config.DartTypeId
			end
		end
	end

	return profile
end

local function savePlayerProfile(player: Player)
	local p = profiles[player]
	if not p or not dataStore or player.UserId <= 0 then
		return
	end
	local payload = {
		Coins = p.Coins,
		Level = p.Level,
		UnlockedDarts = p.UnlockedDarts,
		EquippedDart = p.EquippedDart,
		ThrowSensitivity = p.ThrowSensitivity,
	}
	pcall(function()
		(dataStore :: DataStore):SetAsync(tostring(player.UserId), payload)
	end)
end

-- Добавление монет игроку
local function addCoins(player: Player, amount: number)
	local p = profiles[player]
	if not p or amount == 0 then
		return
	end
	p.Coins = math.max(0, p.Coins + math.floor(amount))
	player:SetAttribute("Coins", p.Coins)
	local leaderstats = player:FindFirstChild("leaderstats")
	if leaderstats then
		local coinsVal = leaderstats:FindFirstChild("Coins")
		if coinsVal and coinsVal:IsA("IntValue") then
			coinsVal.Value = p.Coins
		end
	end
end

-- Обновление комбо игрока
local function setCombo(player: Player, newCombo: number)
	local p = profiles[player]
	if not p then
		return
	end
	local clamped = math.clamp(newCombo, 0, Config.MAX_COMBO_MULTIPLIER)
	if p.Combo ~= clamped then
		p.Combo = clamped
		player:SetAttribute("Combo", clamped)
		gameEventRemote:FireClient(player, "ComboChanged", { Combo = clamped })
	end
end

-- Обновляет визуальное состояние HP на сегменте башни
local function updateSegmentVisual(entry: TowerSegmentEntry)
	local body = entry.Body
	if not body.Parent then
		return
	end
	local gui = body:FindFirstChild("TargetFace") :: SurfaceGui?
	if gui then
		local hpLabel = gui:FindFirstChild("HpLabel", true) :: TextLabel?
		if hpLabel then
			if entry.MaxHP > 1 then
				hpLabel.Visible = true
				hpLabel.Text = tostring(entry.HP)
			else
				hpLabel.Visible = false
			end
		end
	end

	-- Бронированный блок тускнеет и показывает трещину при получении урона
	if entry.BlockType == "Armored" and entry.HP < entry.MaxHP then
		local spec = Config.BLOCK_TYPES.Armored
		local ratio = entry.HP / math.max(1, entry.MaxHP)
		body.Color = spec.DamagedColor:Lerp(spec.Color, ratio)
		local crack = entry.Model:FindFirstChild("CrackLine") :: BasePart?
		if crack then
			crack.Transparency = 0
		end
	end
end

-- Создаёт детализированный сегмент-мишень с объёмной рамкой, концентрическими кольцами и Bullseye
local function createTargetSegment(
	index: number,
	blockType: Config.BlockTypeId,
	centerY: number,
	height: number,
	hpBonus: number
): TowerSegmentEntry
	local spec = Config.BLOCK_TYPES[blockType]
	local maxHp = spec.MaxHp + hpBonus

	local model = Instance.new("Model")
	model.Name = string.format("Target_%d_%s", index, blockType)

	local bodyHeight = height - 0.16
	local body = makePart({
		Name = "Body",
		Size = Vector3.new(Config.TOWER_WIDTH, bodyHeight, Config.TOWER_DEPTH),
		CFrame = CFrame.new(Config.TOWER_X, centerY, Config.PLAY_PLANE_Z),
		Color = spec.Color,
		Material = spec.Material,
		Parent = model,
	})
	model.PrimaryPart = body

	-- Объёмная рамка/ободок вокруг сегмента
	local rimColor = if blockType == "Armored" then Color3.fromRGB(165, 182, 206) else spec.AccentColor
	local rimMat = if blockType == "Armored" then Enum.Material.DiamondPlate else Enum.Material.Neon
	local rimThickness = if blockType == "Armored" then 0.28 else 0.16

	makePart({
		Name = "TopRim",
		Size = Vector3.new(Config.TOWER_WIDTH + 0.22, rimThickness, Config.TOWER_DEPTH + 0.22),
		CFrame = CFrame.new(Config.TOWER_X, centerY + bodyHeight * 0.5 - rimThickness * 0.4, Config.PLAY_PLANE_Z),
		Color = rimColor,
		Material = rimMat,
		CanCollide = false,
		CastShadow = false,
		Parent = model,
	})
	makePart({
		Name = "BottomRim",
		Size = Vector3.new(Config.TOWER_WIDTH + 0.22, rimThickness, Config.TOWER_DEPTH + 0.22),
		CFrame = CFrame.new(Config.TOWER_X, centerY - bodyHeight * 0.5 + rimThickness * 0.4, Config.PLAY_PLANE_Z),
		Color = rimColor,
		Material = rimMat,
		CanCollide = false,
		CastShadow = false,
		Parent = model,
	})

	-- Боковая неоновая подсветка граней со стороны игрока (-X)
	makePart({
		Name = "LeftNeonEdge",
		Size = Vector3.new(0.18, bodyHeight * 0.72, Config.TOWER_DEPTH * 0.55),
		CFrame = CFrame.new(Config.TOWER_X - Config.TOWER_WIDTH * 0.5 - 0.04, centerY, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(255, 224, 92),
		Material = Enum.Material.Neon,
		CanCollide = false,
		CastShadow = false,
		Parent = model,
	})

	-- Центральная объёмная точка "яблочка" (Bullseye) на передней грани (+Z) и левой грани (-X)
	makePart({
		Name = "BullseyeFront",
		Size = Vector3.new(0.18, 0.88, 0.88),
		CFrame = CFrame.new(Config.TOWER_X, centerY, Config.PLAY_PLANE_Z + Config.TOWER_DEPTH * 0.5 + 0.05)
			* CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(255, 224, 62),
		Material = Enum.Material.Neon,
		Shape = Enum.PartType.Cylinder,
		CanCollide = false,
		CastShadow = false,
		Parent = model,
	})

	-- Декоративная линия трещины для бронированного блока (появляется при уроне)
	if blockType == "Armored" then
		makePart({
			Name = "CrackLine",
			Size = Vector3.new(2.8, 0.16, 0.12),
			CFrame = CFrame.new(Config.TOWER_X, centerY + 0.25, Config.PLAY_PLANE_Z + Config.TOWER_DEPTH * 0.5 + 0.08)
				* CFrame.Angles(0, 0, math.rad(28)),
			Color = Color3.fromRGB(18, 22, 30),
			Material = Enum.Material.SmoothPlastic,
			CanCollide = false,
			CastShadow = false,
			Transparency = 1,
			Parent = model,
		})
	end

	-- Концентрические кольца дартс-мишени на передней грани (+Z, обращённой к камере)
	local surfaceGui = Instance.new("SurfaceGui")
	surfaceGui.Name = "TargetFace"
	surfaceGui.Face = Enum.NormalId.Front
	surfaceGui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	surfaceGui.PixelsPerStud = 40
	surfaceGui.LightInfluence = 0.2
	surfaceGui.Parent = body

	local ringHolder = Instance.new("Frame")
	ringHolder.Size = UDim2.fromScale(1, 1)
	ringHolder.BackgroundTransparency = 1
	ringHolder.Parent = surfaceGui

	-- Внешнее и внутреннее кольца мишени
	for ringIdx, scaleVal in ipairs({ 0.86, 0.56 }) do
		local ring = Instance.new("Frame")
		ring.Name = "Ring_" .. tostring(ringIdx)
		ring.AnchorPoint = Vector2.new(0.5, 0.5)
		ring.Position = UDim2.fromScale(0.5, 0.5)
		ring.Size = UDim2.fromScale(scaleVal * (bodyHeight / Config.TOWER_WIDTH), scaleVal)
		ring.BackgroundTransparency = 1
		ring.Parent = ringHolder

		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = ring

		local stroke = Instance.new("UIStroke")
		stroke.Color = spec.RingColor
		stroke.Thickness = if ringIdx == 1 then 4 else 3
		stroke.Transparency = 0.12
		stroke.Parent = ring
	end

	-- Специальный значок / цифра HP на блоке
	local badge = Instance.new("TextLabel")
	badge.Name = "HpLabel"
	badge.AnchorPoint = Vector2.new(0.5, 0.5)
	badge.Position = UDim2.fromScale(0.5, 0.5)
	badge.Size = UDim2.fromScale(0.45, 0.55)
	badge.BackgroundTransparency = 1
	badge.Font = Enum.Font.GothamBlack
	badge.TextScaled = true
	badge.TextColor3 = Color3.fromRGB(255, 255, 255)
	badge.TextStrokeColor3 = Color3.fromRGB(16, 18, 28)
	badge.TextStrokeTransparency = 0.15
	badge.Text = tostring(maxHp)
	badge.Visible = maxHp > 1
	badge.Parent = ringHolder

	-- Пометка особого блока (TNT / x5)
	if blockType == "Explosive" or blockType == "Jackpot" then
		local tag = Instance.new("TextLabel")
		tag.AnchorPoint = Vector2.new(0.5, 0)
		tag.Position = UDim2.fromScale(0.5, 0.04)
		tag.Size = UDim2.fromScale(0.8, 0.28)
		tag.BackgroundTransparency = 1
		tag.Font = Enum.Font.GothamBlack
		tag.TextScaled = true
		tag.TextColor3 = Color3.fromRGB(255, 245, 190)
		tag.TextStrokeTransparency = 0.2
		tag.Text = if blockType == "Explosive" then "BOOM" else "x5 GOLD"
		tag.Parent = ringHolder
	end

	body:SetAttribute("IsTowerSegment", true)
	model.Parent = towerFolder

	local entry: TowerSegmentEntry = {
		Model = model,
		Body = body,
		BlockType = blockType,
		Height = height,
		CenterY = centerY,
		HP = maxHp,
		MaxHP = maxHp,
		BaseCoins = spec.BaseCoins,
		Destroyed = false,
	}
	updateSegmentVisual(entry)
	return entry
end

-- Плавное осыпание оставшихся верхних сегментов вниз через TweenService
local function collapseTowerSegments()
	local currentY = Config.FLOOR_Y + 1.3
	for _, entry in ipairs(towerSegments) do
		if not entry.Destroyed and entry.Model.Parent then
			local targetCenterY = currentY + entry.Height * 0.5
			if math.abs(targetCenterY - entry.CenterY) > 0.05 then
				entry.CenterY = targetCenterY
				tweenModelPivot(
					entry.Model,
					CFrame.new(Config.TOWER_X, targetCenterY, Config.PLAY_PLANE_Z),
					0.26,
					Enum.EasingStyle.Bounce
				)
			end
			currentY += entry.Height
		end
	end
end

-- Сборка башни для обычного режима или Score Trial
local function buildTowerForWave(level: number)
	towerFolder:ClearAllChildren()
	table.clear(towerSegments)
	bossModel = nil
	bossBody = nil

	-- Индустриальный пьедестал под башней
	makePart({
		Name = "TowerPedestal",
		Size = Vector3.new(Config.TOWER_WIDTH + 2.4, 1.2, Config.TOWER_DEPTH + 2.4),
		CFrame = CFrame.new(Config.TOWER_X, Config.FLOOR_Y + 0.6, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(36, 40, 56),
		Material = Enum.Material.DiamondPlate,
		Parent = towerFolder,
	})
	makePart({
		Name = "TowerPedestalNeon",
		Size = Vector3.new(Config.TOWER_WIDTH + 2.6, 0.2, Config.TOWER_DEPTH + 2.6),
		CFrame = CFrame.new(Config.TOWER_X, Config.FLOOR_Y + 1.22, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(0, 224, 255),
		Material = Enum.Material.Neon,
		CanCollide = false,
		CastShadow = false,
		Parent = towerFolder,
	})

	local layout = Config.GetWaveLayout(level)
	local currentY = Config.FLOOR_Y + 1.3
	for idx, slot in ipairs(layout) do
		local centerY = currentY + slot.Height * 0.5
		local entry = createTargetSegment(idx, slot.BlockType, centerY, slot.Height, slot.HpBonus)
		table.insert(towerSegments, entry)
		currentY += slot.Height
	end
end

-- Сборка большой неоновой мишени-босса для Boss Trial (Этап 5)
local function buildBossTarget()
	towerFolder:ClearAllChildren()
	table.clear(towerSegments)

	local model = Instance.new("Model")
	model.Name = "BossTarget"
	model.Parent = towerFolder

	local bossCenter = Vector3.new(Config.TOWER_X, 11.5, Config.PLAY_PLANE_Z)
	local body = makePart({
		Name = "BossBody",
		Size = Vector3.new(3.2, 11.5, 11.5),
		CFrame = CFrame.new(bossCenter) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(48, 22, 72),
		Material = Enum.Material.SmoothPlastic,
		Shape = Enum.PartType.Cylinder,
		Parent = model,
	})
	body:SetAttribute("IsBossTarget", true)
	model.PrimaryPart = body

	-- Концентрические неоновые 3D-кольца мишени-босса
	local rings = {
		{ diam = 11.8, thick = 3.0, color = Color3.fromRGB(255, 48, 128) },
		{ diam = 8.4, thick = 3.35, color = Color3.fromRGB(0, 232, 255) },
		{ diam = 5.2, thick = 3.55, color = Color3.fromRGB(190, 72, 255) },
		{ diam = 2.4, thick = 3.75, color = Color3.fromRGB(255, 214, 52) }, -- Bullseye!
	}
	for i, r in ipairs(rings) do
		local ringPart = makePart({
			Name = "BossRing_" .. tostring(i),
			Size = Vector3.new(r.thick, r.diam, r.diam),
			CFrame = CFrame.new(bossCenter) * CFrame.Angles(0, math.rad(90), 0),
			Color = r.color,
			Material = Enum.Material.Neon,
			Shape = Enum.PartType.Cylinder,
			CanCollide = false,
			CastShadow = false,
			Parent = model,
		})
		ringPart:SetAttribute("IsBossTarget", true)
	end

	bossModel = model
	bossBody = body
	bossMaxHp = Config.TRIALS.BossTrial.BossHp
	bossHp = bossMaxHp
end

-- Генерация светящихся золотых монет на полу
local function buildFloorCoins()
	coinsFolder:ClearAllChildren()
	table.clear(floorCoins)

	for i, pos in ipairs(Config.FLOOR_COIN_POSITIONS) do
		local coin = makePart({
			Name = "FloorCoin_" .. tostring(i),
			Size = Vector3.new(0.42, 2.0, 2.0),
			CFrame = CFrame.new(pos) * CFrame.Angles(0, math.rad(90), 0),
			Color = Color3.fromRGB(255, 212, 48),
			Material = Enum.Material.Neon,
			Shape = Enum.PartType.Cylinder,
			CanCollide = false,
			CastShadow = false,
			Parent = coinsFolder,
		})
		coin:SetAttribute("IsFloorCoin", true)
		coin:SetAttribute("Reward", Config.FLOOR_COIN_REWARD)
		coin:SetAttribute("BaseY", pos.Y)
		coin:SetAttribute("Phase", i * 0.85)

		local light = Instance.new("PointLight")
		light.Color = Color3.fromRGB(255, 212, 48)
		light.Brightness = 1.2
		light.Range = 7
		light.Parent = coin

		table.insert(floorCoins, coin)
	end
end

-- Объёмная металлическая шестерёнка с 8 зубцами и направляющей рельсой
local function buildGearObstacle()
	gearModel = Instance.new("Model")
	gearModel.Name = "GearObstacle"
	gearModel.Parent = arenaFolder

	-- Вертикальная направляющая рельса на задней стене
	makePart({
		Name = "GearRail",
		Size = Vector3.new(1.1, 13, 0.8),
		CFrame = CFrame.new(Config.GEAR_CENTER.X, Config.GEAR_CENTER.Y, -6.2),
		Color = Color3.fromRGB(48, 54, 70),
		Material = Enum.Material.Metal,
		CanCollide = false,
		Parent = arenaFolder,
	})

	gearAxle = makePart({
		Name = "GearAxle",
		Size = Vector3.new(6.8, 1.4, 1.4),
		CFrame = CFrame.new(Config.GEAR_CENTER.X, Config.GEAR_CENTER.Y, -3.4) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(62, 68, 86),
		Material = Enum.Material.Metal,
		Shape = Enum.PartType.Cylinder,
		CanCollide = false,
		Parent = arenaFolder,
	})

	gearPivot = makePart({
		Name = "GearHub",
		Size = Vector3.new(1.9, Config.GEAR_RADIUS * 1.18, Config.GEAR_RADIUS * 1.18),
		CFrame = CFrame.new(Config.GEAR_CENTER) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(110, 122, 144),
		Material = Enum.Material.DiamondPlate,
		Shape = Enum.PartType.Cylinder,
		Parent = gearModel,
	})
	gearPivot:SetAttribute("IsGear", true)
	gearModel.PrimaryPart = gearPivot

	local ring = makePart({
		Name = "GearRim",
		Size = Vector3.new(2.15, Config.GEAR_RADIUS * 0.78, Config.GEAR_RADIUS * 0.78),
		CFrame = CFrame.new(Config.GEAR_CENTER) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(196, 142, 64),
		Material = Enum.Material.Metal,
		Shape = Enum.PartType.Cylinder,
		Parent = gearModel,
	})
	ring:SetAttribute("IsGear", true)

	local core = makePart({
		Name = "GearCore",
		Size = Vector3.new(2.38, 1.9, 1.9),
		CFrame = CFrame.new(Config.GEAR_CENTER) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(255, 138, 42),
		Material = Enum.Material.Neon,
		Shape = Enum.PartType.Cylinder,
		Parent = gearModel,
	})
	core:SetAttribute("IsGear", true)

	local toothCount = 8
	for i = 1, toothCount do
		local angle = (i - 1) * (math.pi * 2 / toothCount)
		local offset = Vector3.new(math.cos(angle), math.sin(angle), 0) * (Config.GEAR_RADIUS * 0.74)
		local tooth = makePart({
			Name = "GearTooth_" .. tostring(i),
			Size = Vector3.new(2.4, 1.35, 2.0),
			CFrame = CFrame.new(Config.GEAR_CENTER + offset) * CFrame.Angles(0, 0, angle),
			Color = Color3.fromRGB(158, 170, 194),
			Material = Enum.Material.Metal,
			Parent = gearModel,
		})
		tooth:SetAttribute("IsGear", true)
	end
end

-- Тёмная индустриальная кирпичная стена, подвесные жёлтые лампы и неоновая вывеска "DART ALLEY"
local function buildArcadeBackdrop(parent: Instance)
	local wallFolder = Instance.new("Folder")
	wallFolder.Name = "ArcadeBackdrop"
	wallFolder.Parent = parent

	local wallZ = -7.2

	-- Основная тёмная кирпичная стена (полностью закрывает фон)
	makePart({
		Name = "BrickBackWall",
		Size = Vector3.new(136, 62, 2),
		CFrame = CFrame.new(0, 18, wallZ),
		Color = Color3.fromRGB(30, 32, 46),
		Material = Enum.Material.Brick,
		CanCollide = false,
		CastShadow = false,
		Parent = wallFolder,
	})

	-- Индустриальные стальные колонны
	for idx, xPos in ipairs({ -34, -14, 10, 32 }) do
		makePart({
			Name = "SteelPillar_" .. tostring(idx),
			Size = Vector3.new(2.2, 58, 1.6),
			CFrame = CFrame.new(xPos, 18, wallZ + 1.1),
			Color = Color3.fromRGB(40, 44, 62),
			Material = Enum.Material.Metal,
			CanCollide = false,
			Parent = wallFolder,
		})
	end

	-- Верхняя потолочная балка
	makePart({
		Name = "CeilingBeam",
		Size = Vector3.new(136, 2.6, 12),
		CFrame = CFrame.new(0, Config.CEILING_Y, -1.5),
		Color = Color3.fromRGB(26, 28, 42),
		Material = Enum.Material.Metal,
		CanCollide = false,
		Parent = wallFolder,
	})

	-- Неоновые декоративные линии на стене
	for _, strip in ipairs({
		{ y = 3.2, color = Color3.fromRGB(162, 62, 255) },
		{ y = 24.8, color = Color3.fromRGB(0, 212, 255) },
	}) do
		makePart({
			Name = "NeonAccent_" .. tostring(strip.y),
			Size = Vector3.new(124, 0.25, 0.25),
			CFrame = CFrame.new(0, strip.y, wallZ + 1.15),
			Color = strip.color,
			Material = Enum.Material.Neon,
			CanCollide = false,
			CastShadow = false,
			Parent = wallFolder,
		})
	end

	-- Неоновая вывеска "DART ALLEY" (SurfaceGui + мягкое свечение)
	local signBacking = makePart({
		Name = "DartAlleySign",
		Size = Vector3.new(22, 4.4, 0.6),
		CFrame = CFrame.new(-1, 20.8, wallZ + 1.35),
		Color = Color3.fromRGB(18, 16, 30),
		Material = Enum.Material.SmoothPlastic,
		CanCollide = false,
		CastShadow = false,
		Parent = wallFolder,
	})
	makePart({
		Name = "SignGlowFrame",
		Size = Vector3.new(22.5, 4.9, 0.35),
		CFrame = CFrame.new(-1, 20.8, wallZ + 1.15),
		Color = Color3.fromRGB(192, 62, 255),
		Material = Enum.Material.Neon,
		CanCollide = false,
		CastShadow = false,
		Parent = signBacking,
	})

	local signGui = Instance.new("SurfaceGui")
	signGui.Name = "NeonSignGui"
	signGui.Face = Enum.NormalId.Front
	signGui.LightInfluence = 0
	signGui.Parent = signBacking

	local signText = Instance.new("TextLabel")
	signText.Size = UDim2.fromScale(1, 1)
	signText.BackgroundTransparency = 1
	signText.Font = Enum.Font.GothamBlack
	signText.TextScaled = true
	signText.Text = "DART ALLEY"
	signText.TextColor3 = Color3.fromRGB(120, 245, 255)
	signText.TextStrokeColor3 = Color3.fromRGB(195, 58, 255)
	signText.TextStrokeTransparency = 0.05
	signText.Parent = signGui

	local signLight = Instance.new("PointLight")
	signLight.Color = Color3.fromRGB(150, 95, 255)
	signLight.Brightness = 1.4
	signLight.Range = 22
	signLight.Parent = signBacking

	-- Тёплые жёлтые подвесные лампы сверху
	for idx, xPos in ipairs({ -22, -2, 20 }) do
		makePart({
			Name = "LampCord_" .. tostring(idx),
			Size = Vector3.new(0.18, 3.6, 0.18),
			CFrame = CFrame.new(xPos, 25.0, -1.5),
			Color = Color3.fromRGB(32, 34, 46),
			Material = Enum.Material.Metal,
			CanCollide = false,
			Parent = wallFolder,
		})
		makePart({
			Name = "LampShade_" .. tostring(idx),
			Size = Vector3.new(2.8, 0.9, 2.8),
			CFrame = CFrame.new(xPos, 23.1, -1.5),
			Color = Color3.fromRGB(48, 52, 68),
			Material = Enum.Material.Metal,
			CanCollide = false,
			Parent = wallFolder,
		})
		local bulb = makePart({
			Name = "LampBulb_" .. tostring(idx),
			Size = Vector3.new(1.3, 0.9, 1.3),
			CFrame = CFrame.new(xPos, 22.55, -1.5),
			Color = Color3.fromRGB(255, 218, 118),
			Material = Enum.Material.Neon,
			Shape = Enum.PartType.Ball,
			CanCollide = false,
			CastShadow = false,
			Parent = wallFolder,
		})
		local lampLight = Instance.new("PointLight")
		lampLight.Color = Color3.fromRGB(255, 214, 122)
		lampLight.Brightness = 2.0
		lampLight.Range = 30
		lampLight.Parent = bulb
	end
end

-- Полная сборка арены строго внутри Workspace.GameArena
local function buildArena()
	setupLighting()

	-- Удаляем только свою папку GameArena (и старую DartAlleyArena, если осталась)
	local oldGameArena = workspace:FindFirstChild("GameArena")
	if oldGameArena then
		oldGameArena:Destroy()
	end
	local oldLegacy = workspace:FindFirstChild("DartAlleyArena")
	if oldLegacy then
		oldLegacy:Destroy()
	end

	-- Скрываем Baseplate визуально, НЕ удаляя его
	local baseplate = workspace:FindFirstChild("Baseplate")
	if baseplate and baseplate:IsA("BasePart") then
		baseplate.Transparency = 1
		baseplate.CanCollide = false
		baseplate.CastShadow = false
		for _, child in ipairs(baseplate:GetChildren()) do
			if child:IsA("Texture") or child:IsA("Decal") then
				child.Transparency = 1
			end
		end
	end

	local defaultSpawn = workspace:FindFirstChild("SpawnLocation")
	if defaultSpawn and defaultSpawn:IsA("SpawnLocation") then
		defaultSpawn.Enabled = false
		defaultSpawn.Transparency = 1
		defaultSpawn.CanCollide = false
	end

	arenaFolder = Instance.new("Folder")
	arenaFolder.Name = "GameArena"
	arenaFolder.Parent = workspace

	towerFolder = Instance.new("Folder")
	towerFolder.Name = "Tower"
	towerFolder.Parent = arenaFolder

	coinsFolder = Instance.new("Folder")
	coinsFolder.Name = "FloorCoins"
	coinsFolder.Parent = arenaFolder

	projectilesFolder = Instance.new("Folder")
	projectilesFolder.Name = "Projectiles"
	projectilesFolder.Parent = arenaFolder

	buildArcadeBackdrop(arenaFolder)

	-- Тёмный индустриальный пол коридора
	makePart({
		Name = "AlleyFloor",
		Size = Vector3.new(136, 4, 24),
		CFrame = CFrame.new(0, Config.FLOOR_Y - 2, 2),
		Color = Color3.fromRGB(28, 30, 44),
		Material = Enum.Material.Concrete,
		Parent = arenaFolder,
	})
	makePart({
		Name = "FloorFrontNeon",
		Size = Vector3.new(136, 0.25, 0.45),
		CFrame = CFrame.new(0, Config.FLOOR_Y + 0.08, 6.2),
		Color = Color3.fromRGB(152, 62, 255),
		Material = Enum.Material.Neon,
		CanCollide = false,
		CastShadow = false,
		Parent = arenaFolder,
	})

	-- Неоновая зона монет на полу
	makePart({
		Name = "CoinZonePad",
		Size = Vector3.new(24, 0.16, 5.2),
		CFrame = CFrame.new(-1, Config.FLOOR_Y + 0.1, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(122, 54, 235),
		Material = Enum.Material.Neon,
		CanCollide = false,
		CastShadow = false,
		Parent = arenaFolder,
	})

	-- Платформа игрока слева
	makePart({
		Name = "PlayerPlatform",
		Size = Vector3.new(7.4, 1.1, 7.4),
		CFrame = CFrame.new(Config.PLAYER_STAND_POS.X, Config.FLOOR_Y + 0.55, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(38, 44, 64),
		Material = Enum.Material.DiamondPlate,
		Parent = arenaFolder,
	})
	makePart({
		Name = "ThrowLineGlow",
		Size = Vector3.new(0.28, 0.28, 6.8),
		CFrame = CFrame.new(Config.PLAYER_STAND_POS.X + 3.55, Config.FLOOR_Y + 1.12, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(0, 224, 255),
		Material = Enum.Material.Neon,
		CanCollide = false,
		CastShadow = false,
		Parent = arenaFolder,
	})

	local spawnLoc = Instance.new("SpawnLocation")
	spawnLoc.Name = "DartAlleySpawn"
	spawnLoc.Size = Vector3.new(4, 0.4, 4)
	spawnLoc.CFrame = CFrame.new(Config.PLAYER_STAND_POS.X, Config.FLOOR_Y + 1.25, Config.PLAY_PLANE_Z)
		* CFrame.Angles(0, -math.rad(90), 0)
	spawnLoc.Anchored = true
	spawnLoc.CanCollide = false
	spawnLoc.Transparency = 1
	spawnLoc.Duration = 0
	spawnLoc.Parent = arenaFolder

	buildGearObstacle()
	buildTowerForWave(currentLevel)
	buildFloorCoins()
end

-- Фиксация персонажа на платформе слева
local function positionCharacter(character: Model)
	local hrp = character:WaitForChild("HumanoidRootPart", 5) :: BasePart?
	local humanoid = character:WaitForChild("Humanoid", 5) :: Humanoid?
	if not hrp or not humanoid then
		return
	end
	humanoid.WalkSpeed = 0
	humanoid.JumpPower = 0
	humanoid.JumpHeight = 0

	task.defer(function()
		if hrp.Parent then
			hrp.CFrame = CFrame.lookAt(
				Config.PLAYER_STAND_POS,
				Config.PLAYER_STAND_POS + Vector3.new(10, 0, 0)
			)
		end
	end)
end

local function setupPlayer(player: Player)
	local profile = loadPlayerProfile(player)
	profiles[player] = profile

	if not player:FindFirstChild("leaderstats") then
		local leaderstats = Instance.new("Folder")
		leaderstats.Name = "leaderstats"
		leaderstats.Parent = player

		local coinsVal = Instance.new("IntValue")
		coinsVal.Name = "Coins"
		coinsVal.Value = profile.Coins
		coinsVal.Parent = leaderstats

		local levelVal = Instance.new("IntValue")
		levelVal.Name = "Level"
		levelVal.Value = profile.Level
		levelVal.Parent = leaderstats
	end

	-- Синхронизируем уровень арены с уровнем первого вошедшего игрока
	if #Players:GetPlayers() == 1 and currentMode == "Normal" and profile.Level > currentLevel then
		currentLevel = profile.Level
		buildTowerForWave(currentLevel)
	end

	player.CharacterAdded:Connect(positionCharacter)
	if player.Character then
		positionCharacter(player.Character)
	end

	task.defer(function()
		if player.Parent then
			syncProfileToClient(player)
		end
	end)
end

Players.PlayerAdded:Connect(setupPlayer)
Players.PlayerRemoving:Connect(function(player: Player)
	savePlayerProfile(player)
	profiles[player] = nil
	lastThrowTime[player] = nil
	lastActionTime[player] = nil
end)

game:BindToClose(function()
	for _, player in ipairs(Players:GetPlayers()) do
		savePlayerProfile(player)
	end
end)

-- Очистка летящих дротиков
local function clearActiveDarts()
	for _, dart in ipairs(activeDarts) do
		if dart.Model.Parent then
			dart.Model:Destroy()
		end
	end
	table.clear(activeDarts)
end

-- Создаёт объёмный 3D-дротик с цветом и шлейфом выбранного типа
local function createDartVisual(origin: Vector3, velocity: Vector3, dartType: Config.DartTypeId): Model
	local spec = Config.DART_TYPES[dartType]
	local dartModel = Instance.new("Model")
	dartModel.Name = "Dart_" .. dartType

	local baseCF = CFrame.lookAt(origin, origin + velocity)

	local body = Instance.new("Part")
	body.Name = "Body"
	body.Size = Vector3.new(0.32, 0.32, 1.8)
	body.Color = Color3.fromRGB(220, 228, 240)
	body.Material = Enum.Material.Metal
	body.Anchored = true
	body.CanCollide = false
	body.CFrame = baseCF
	body.Parent = dartModel
	dartModel.PrimaryPart = body

	local tip = Instance.new("Part")
	tip.Name = "Tip"
	tip.Size = Vector3.new(0.18, 0.18, 0.65)
	tip.Color = Color3.fromRGB(255, 220, 90)
	tip.Material = Enum.Material.Metal
	tip.Anchored = true
	tip.CanCollide = false
	tip.CFrame = baseCF * CFrame.new(0, 0, -1.15)
	tip.Parent = dartModel

	for _, finSize in ipairs({ Vector3.new(0.08, 0.9, 0.68), Vector3.new(0.9, 0.08, 0.68) }) do
		local fin = Instance.new("Part")
		fin.Size = finSize
		fin.Color = spec.Color
		fin.Material = Enum.Material.Neon
		fin.Anchored = true
		fin.CanCollide = false
		fin.CFrame = baseCF * CFrame.new(0, 0, 0.85)
		fin.Parent = dartModel
	end

	local a0 = Instance.new("Attachment")
	a0.Position = Vector3.new(0, 0.18, 1.05)
	a0.Parent = body
	local a1 = Instance.new("Attachment")
	a1.Position = Vector3.new(0, -0.18, 1.05)
	a1.Parent = body

	local trail = Instance.new("Trail")
	trail.Attachment0 = a0
	trail.Attachment1 = a1
	trail.Lifetime = 0.32
	trail.Color = ColorSequence.new(spec.TrailColor, Color3.fromRGB(255, 255, 255))
	trail.Transparency = NumberSequence.new(0.08, 1)
	trail.LightEmission = 1
	trail.Parent = body

	dartModel.Parent = projectilesFolder
	return dartModel
end

-- Находит запись сегмента по попавшей детали
local function findSegmentEntry(hitPart: BasePart): (TowerSegmentEntry?, number?)
	local model = hitPart:FindFirstAncestorOfClass("Model")
	if not model then
		return nil, nil
	end
	for idx, entry in ipairs(towerSegments) do
		if entry.Model == model and not entry.Destroyed then
			return entry, idx
		end
	end
	return nil, nil
end

-- Проверка завершения волны или испытания
local function checkWaveOrTrialProgress(player: Player)
	if waveTransitioning then
		return
	end

	if currentMode == "Normal" then
		local alive = 0
		for _, entry in ipairs(towerSegments) do
			if not entry.Destroyed then
				alive += 1
			end
		end
		if alive == 0 then
			waveTransitioning = true
			local waveBonus = 50 + currentLevel * 15
			addCoins(player, waveBonus)
			local p = profiles[player]
			if p then
				p.Level = math.max(p.Level, currentLevel + 1)
			end
			currentLevel += 1
			syncProfileToClient(player)
			gameEventRemote:FireClient(player, "LevelComplete", {
				Level = currentLevel - 1,
				NextLevel = currentLevel,
				Bonus = waveBonus,
			})
			task.spawn(savePlayerProfile, player)

			task.delay(1.5, function()
				clearActiveDarts()
				buildTowerForWave(currentLevel)
				buildFloorCoins()
				waveTransitioning = false
				broadcastModeState()
			end)
		end
	elseif currentMode == "ScoreTrial" then
		if trialScore >= trialTargetScore then
			waveTransitioning = true
			local reward = Config.TRIALS.ScoreTrial.RewardCoins
			addCoins(player, reward)
			syncProfileToClient(player)
			gameEventRemote:FireClient(player, "TrialResult", {
				Trial = "ScoreTrial",
				Success = true,
				Reward = reward,
				Score = trialScore,
			})
			task.delay(1.8, function()
				currentMode = "Normal"
				clearActiveDarts()
				buildTowerForWave(currentLevel)
				buildFloorCoins()
				waveTransitioning = false
				broadcastModeState()
			end)
		else
			-- Если башня кончилась раньше дротиков, быстро спавним свежую
			local alive = 0
			for _, entry in ipairs(towerSegments) do
				if not entry.Destroyed then
					alive += 1
				end
			end
			if alive == 0 and trialDartsLeft > 0 then
				buildTowerForWave(currentLevel + 1)
			end
		end
	elseif currentMode == "BossTrial" then
		if bossHp <= 0 then
			waveTransitioning = true
			local reward = Config.TRIALS.BossTrial.RewardCoins
			if bossModel and bossModel.Parent then
				spawnBurstEffect(bossModel:GetPivot().Position, Color3.fromRGB(255, 210, 60), Color3.fromRGB(255, 60, 140), 45, NumberRange.new(12, 32), 0.9)
				bossModel:Destroy()
			end
			addCoins(player, reward)
			syncProfileToClient(player)
			gameEventRemote:FireClient(player, "TrialResult", {
				Trial = "BossTrial",
				Success = true,
				Reward = reward,
			})
			task.delay(1.8, function()
				currentMode = "Normal"
				clearActiveDarts()
				buildTowerForWave(currentLevel)
				buildFloorCoins()
				waveTransitioning = false
				broadcastModeState()
			end)
		end
	end
end

-- Проверка поражения в Trial, когда все дротики приземлились и бросков больше нет
local function checkTrialFailure()
	if waveTransitioning or currentMode == "Normal" then
		return
	end
	if trialDartsLeft <= 0 and #activeDarts == 0 then
		local owner = trialOwner
		local modeFailed = currentMode
		waveTransitioning = true
		if owner and owner.Parent then
			gameEventRemote:FireClient(owner, "TrialResult", {
				Trial = modeFailed,
				Success = false,
				Score = trialScore,
			})
		end
		task.delay(1.6, function()
			currentMode = "Normal"
			clearActiveDarts()
			buildTowerForWave(currentLevel)
			buildFloorCoins()
			waveTransitioning = false
			broadcastModeState()
		end)
	end
end

-- Наносит урон сегменту башни (поддерживает крит Bullseye, цепной взрыв Explosive и Jackpot x5)
local function damageSegment(
	player: Player,
	entry: TowerSegmentEntry,
	segIndex: number,
	damage: number,
	hitPos: Vector3,
	isBullseye: boolean,
	isChainExplosion: boolean
)
	if entry.Destroyed or not entry.Model.Parent then
		return
	end

	local p = profiles[player]
	local comboMult = if p then math.max(1, p.Combo) else 1
	local finalDamage = if isBullseye then damage * 2 else damage
	entry.HP -= finalDamage

	if entry.HP <= 0 then
		entry.Destroyed = true
		local baseReward = entry.BaseCoins
		local totalCoins = baseReward * comboMult * (if isBullseye then 2 else 1)
		addCoins(player, totalCoins)

		if currentMode == "ScoreTrial" then
			trialScore += totalCoins
		end

		local spec = Config.BLOCK_TYPES[entry.BlockType]
		if entry.BlockType == "Jackpot" then
			-- Фонтан золотых искр для джекпота
			spawnBurstEffect(hitPos, Color3.fromRGB(255, 224, 64), Color3.fromRGB(255, 255, 230), 42, NumberRange.new(12, 30), 0.75)
		elseif entry.BlockType == "Explosive" then
			spawnBurstEffect(hitPos, Color3.fromRGB(255, 62, 48), Color3.fromRGB(255, 200, 60), 38, NumberRange.new(12, 28), 0.85)
		else
			spawnBurstEffect(hitPos, spec.Color, Color3.fromRGB(255, 255, 255), 24, NumberRange.new(8, 22), 0.6)
		end

		gameEventRemote:FireClient(player, "HitFeedback", {
			Kind = if entry.BlockType == "Explosive"
				then "Explosion"
				elseif entry.BlockType == "Jackpot" then "Jackpot"
				elseif isBullseye then "Bullseye"
				else "Destroy",
			Position = hitPos,
			Points = totalCoins,
			Combo = if p then p.Combo else 1,
			IsCrit = isBullseye,
			Coins = if p then p.Coins else 0,
		})

		entry.Model:Destroy()

		-- Если это взрывной блок — уничтожаем по 1 блоку сверху и снизу!
		if entry.BlockType == "Explosive" and not isChainExplosion then
			for _, neighborOffset in ipairs({ -1, 1 }) do
				local nIdx = segIndex + neighborOffset
				local neighbor = towerSegments[nIdx]
				if neighbor and not neighbor.Destroyed and neighbor.Body.Parent then
					damageSegment(player, neighbor, nIdx, 99, neighbor.Body.Position, false, true)
				end
			end
		end

		collapseTowerSegments()
		broadcastModeState()
		checkWaveOrTrialProgress(player)
	else
		-- Сегмент выжил: вспышка и обновление HP
		updateSegmentVisual(entry)
		local origColor = entry.Body.Color
		local origMat = entry.Body.Material
		entry.Body.Material = Enum.Material.Neon
		entry.Body.Color = if isBullseye then Color3.fromRGB(255, 226, 82) else Color3.fromRGB(255, 255, 255)
		task.delay(0.11, function()
			if entry.Body.Parent and not entry.Destroyed then
				entry.Body.Material = origMat
				entry.Body.Color = origColor
				updateSegmentVisual(entry)
			end
		end)

		spawnBurstEffect(
			hitPos,
			if isBullseye then Color3.fromRGB(255, 218, 64) else Color3.fromRGB(200, 235, 255),
			Color3.fromRGB(255, 255, 255),
			14,
			NumberRange.new(6, 16),
			0.45
		)

		local chipScore = (if isBullseye then 15 else 5) * comboMult
		if currentMode == "ScoreTrial" then
			trialScore += chipScore
		end

		gameEventRemote:FireClient(player, "HitFeedback", {
			Kind = if isBullseye then "Bullseye" else "Hit",
			Position = hitPos,
			Points = chipScore,
			Combo = if p then p.Combo else 1,
			IsCrit = isBullseye,
			Coins = if p then p.Coins else 0,
		})
		broadcastModeState()
	end
end

-- Урон по Боссу (Boss Trial)
local function damageBoss(player: Player, hitPos: Vector3, baseDamage: number)
	if not bossBody or not bossBody.Parent or bossHp <= 0 then
		return
	end
	local p = profiles[player]
	local distFromCenter = (Vector2.new(hitPos.X, hitPos.Y) - Vector2.new(bossBody.Position.X, bossBody.Position.Y)).Magnitude
	local isBullseye = distFromCenter <= 1.6
	local dmg = baseDamage * (if isBullseye then 2 else 1)
	bossHp = math.max(0, bossHp - dmg)

	spawnBurstEffect(
		hitPos,
		if isBullseye then Color3.fromRGB(255, 224, 62) else Color3.fromRGB(255, 62, 165),
		Color3.fromRGB(255, 255, 255),
		if isBullseye then 28 else 16,
		NumberRange.new(8, 22),
		0.6
	)

	gameEventRemote:FireClient(player, "HitFeedback", {
		Kind = if isBullseye then "Bullseye" else "Hit",
		Position = hitPos,
		Points = dmg * 10,
		Combo = if p then p.Combo else 1,
		IsCrit = isBullseye,
		Coins = if p then p.Coins else 0,
	})

	broadcastModeState()
	checkWaveOrTrialProgress(player)
end

-- Запуск одного снаряда
local function spawnSingleDart(player: Player, origin: Vector3, velocity: Vector3, dartType: Config.DartTypeId)
	local dartModel = createDartVisual(origin, velocity, dartType)
	local maxBounces = if dartType == "Ricochet" then 2 else 1
	local piercesLeft = if dartType == "Piercing" then 1 else 0

	table.insert(activeDarts, {
		Owner = player,
		DartType = dartType,
		Model = dartModel,
		Origin = origin,
		Velocity = velocity,
		Elapsed = 0,
		TotalElapsed = 0,
		Bounces = 0,
		MaxBounces = maxBounces,
		PiercesLeft = piercesLeft,
		HitModels = {},
		HasHitTarget = false,
		HitGear = false,
		LastPos = origin,
	})
end

-- === REMOTE HANDLERS ===

throwDartRemote.OnServerEvent:Connect(function(player: Player, rawVelocity: unknown)
	if waveTransitioning then
		return
	end
	if typeof(rawVelocity) ~= "Vector3" then
		return
	end
	local vec = rawVelocity :: Vector3
	if vec.X ~= vec.X or vec.Y ~= vec.Y or vec.Z ~= vec.Z then
		return
	end

	local now = os.clock()
	if lastThrowTime[player] and (now - lastThrowTime[player]) < Config.THROW_COOLDOWN then
		return
	end
	lastThrowTime[player] = now

	if currentMode ~= "Normal" then
		if trialDartsLeft <= 0 then
			return
		end
		trialDartsLeft -= 1
		trialOwner = player
		broadcastModeState()
	end

	local origin = Config.PLAYER_STAND_POS + Config.THROW_ORIGIN_OFFSET
	local character = player.Character
	if character then
		local hrp = character:FindFirstChild("HumanoidRootPart")
		if hrp and hrp:IsA("BasePart") then
			origin = Vector3.new(hrp.Position.X, hrp.Position.Y, Config.PLAY_PLANE_Z) + Config.THROW_ORIGIN_OFFSET
		end
	end

	local velocity = Config.ClampLaunchVelocity(vec)
	local p = profiles[player]
	local dartType: Config.DartTypeId = if p then p.EquippedDart else "Basic"

	if dartType == "Triple" then
		for _, deg in ipairs({ -6, 0, 6 }) do
			spawnSingleDart(player, origin, Config.RotatePlanar(velocity, deg), dartType)
		end
	else
		spawnSingleDart(player, origin, velocity, dartType)
	end
end)

selectOrBuyDartRemote.OnServerEvent:Connect(function(player: Player, rawDartId: unknown)
	if typeof(rawDartId) ~= "string" then
		return
	end
	local dartId = rawDartId :: Config.DartTypeId
	local spec = Config.DART_TYPES[dartId]
	local p = profiles[player]
	if not spec or not p then
		return
	end

	if p.UnlockedDarts[dartId] then
		p.EquippedDart = dartId
		syncProfileToClient(player)
		task.spawn(savePlayerProfile, player)
	else
		if p.Coins >= spec.Price then
			p.Coins -= spec.Price
			p.UnlockedDarts[dartId] = true
			p.EquippedDart = dartId
			syncProfileToClient(player)
			gameEventRemote:FireClient(player, "ShopResult", {
				Success = true,
				DartId = dartId,
				Message = "Куплен: " .. spec.Name,
			})
			task.spawn(savePlayerProfile, player)
		else
			gameEventRemote:FireClient(player, "ShopResult", {
				Success = false,
				DartId = dartId,
				Message = "Недостаточно монет!",
			})
		end
	end
end)

startTrialRemote.OnServerEvent:Connect(function(player: Player, rawMode: unknown)
	if typeof(rawMode) ~= "string" then
		return
	end
	local now = os.clock()
	if lastActionTime[player] and (now - lastActionTime[player]) < 0.4 then
		return
	end
	lastActionTime[player] = now

	clearActiveDarts()
	waveTransitioning = false
	trialOwner = player
	setCombo(player, 0)

	if rawMode == "ScoreTrial" then
		currentMode = "ScoreTrial"
		trialDartsLeft = Config.TRIALS.ScoreTrial.MaxDarts
		trialScore = 0
		trialTargetScore = Config.TRIALS.ScoreTrial.TargetScore
		buildTowerForWave(currentLevel)
		buildFloorCoins()
	elseif rawMode == "BossTrial" then
		currentMode = "BossTrial"
		trialDartsLeft = Config.TRIALS.BossTrial.MaxDarts
		trialScore = 0
		buildBossTarget()
		buildFloorCoins()
	else
		currentMode = "Normal"
		trialDartsLeft = 0
		trialScore = 0
		buildTowerForWave(currentLevel)
		buildFloorCoins()
	end

	broadcastModeState()
end)

resetRoundRemote.OnServerEvent:Connect(function(player: Player)
	local now = os.clock()
	if lastActionTime[player] and (now - lastActionTime[player]) < 0.4 then
		return
	end
	lastActionTime[player] = now

	clearActiveDarts()
	waveTransitioning = false
	setCombo(player, 0)

	if currentMode == "BossTrial" then
		trialDartsLeft = Config.TRIALS.BossTrial.MaxDarts
		buildBossTarget()
	elseif currentMode == "ScoreTrial" then
		trialDartsLeft = Config.TRIALS.ScoreTrial.MaxDarts
		trialScore = 0
		buildTowerForWave(currentLevel)
	else
		buildTowerForWave(currentLevel)
	end
	buildFloorCoins()
	broadcastModeState()
end)

saveSettingsRemote.OnServerEvent:Connect(function(player: Player, rawSensitivity: unknown)
	if typeof(rawSensitivity) ~= "number" then
		return
	end
	local p = profiles[player]
	if not p then
		return
	end
	p.ThrowSensitivity = math.clamp(rawSensitivity, Config.MIN_SENSITIVITY, Config.MAX_SENSITIVITY)
	player:SetAttribute("ThrowSensitivity", p.ThrowSensitivity)
	task.spawn(savePlayerProfile, player)
end)

-- === ИНИЦИАЛИЗАЦИЯ И ГЛАВНЫЙ ЦИКЛ ===

buildArena()
for _, player in ipairs(Players:GetPlayers()) do
	setupPlayer(player)
end

local gearAngle = 0
local elapsedGlobal = 0

RunService.Heartbeat:Connect(function(dt: number)
	elapsedGlobal += dt

	-- 1. Вращение и (на уровнях 2+) вертикальное движение шестерёнки
	local rotSpeed, moveAmp, moveFreq = Config.GetGearMotion(currentLevel, currentMode)
	gearAngle += rotSpeed * dt
	local gearY = Config.GEAR_CENTER.Y + math.sin(elapsedGlobal * moveFreq) * moveAmp
	if gearModel and gearPivot and gearPivot.Parent then
		local centerPos = Vector3.new(Config.GEAR_CENTER.X, gearY, Config.PLAY_PLANE_Z)
		gearModel:PivotTo(CFrame.new(centerPos) * CFrame.Angles(0, 0, gearAngle) * CFrame.Angles(0, math.rad(90), 0))
		if gearAxle and gearAxle.Parent then
			gearAxle.CFrame = CFrame.new(Config.GEAR_CENTER.X, gearY, -3.4) * CFrame.Angles(0, math.rad(90), 0)
		end
	end

	-- 2. Лёгкое покачивание босса в Boss Trial
	if currentMode == "BossTrial" and bossModel and bossModel.Parent then
		local bossY = 11.5 + math.sin(elapsedGlobal * 1.4) * 2.2
		bossModel:PivotTo(CFrame.new(Config.TOWER_X, bossY, Config.PLAY_PLANE_Z) * CFrame.Angles(0, math.rad(90), 0))
	end

	-- 3. Анимация монет на полу
	for i = #floorCoins, 1, -1 do
		local coin = floorCoins[i]
		if not coin.Parent then
			table.remove(floorCoins, i)
		else
			local baseY = (coin:GetAttribute("BaseY") :: number?) or 1.55
			local phase = (coin:GetAttribute("Phase") :: number?) or 0
			local bobY = baseY + math.sin(elapsedGlobal * 3.2 + phase) * 0.32
			coin.CFrame = CFrame.new(coin.Position.X, bobY, Config.PLAY_PLANE_Z)
				* CFrame.Angles(0, elapsedGlobal * 2.4 + phase, 0)
		end
	end

	-- 4. Симуляция дротиков через swept Raycast
	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Include
	rayParams.FilterDescendantsInstances = { arenaFolder }

	local hadDarts = #activeDarts > 0

	for i = #activeDarts, 1, -1 do
		local dart = activeDarts[i]
		dart.Elapsed += dt
		dart.TotalElapsed += dt

		if dart.TotalElapsed >= Config.MAX_FLIGHT_TIME or not dart.Model.Parent then
			if not dart.HasHitTarget then
				setCombo(dart.Owner, 0)
			end
			if dart.Model.Parent then
				dart.Model:Destroy()
			end
			table.remove(activeDarts, i)
			continue
		end

		local nextPos = Config.SampleTrajectory(dart.Origin, dart.Velocity, dart.Elapsed)
		local delta = nextPos - dart.LastPos
		local currentVel = dart.Velocity + Vector3.new(0, -Config.GRAVITY * dart.Elapsed, 0)

		-- Отражение дротика "Рикошет" от потолка или правой границы
		if dart.DartType == "Ricochet" and dart.Bounces < dart.MaxBounces then
			if nextPos.Y >= Config.CEILING_Y - 1.5 and currentVel.Y > 0 then
				dart.Origin = Vector3.new(nextPos.X, Config.CEILING_Y - 1.6, Config.PLAY_PLANE_Z)
				dart.Velocity = Vector3.new(currentVel.X, -math.abs(currentVel.Y) * 0.8, 0)
				dart.Elapsed = 0
				dart.Bounces += 1
				dart.LastPos = dart.Origin
				spawnBurstEffect(dart.Origin, Color3.fromRGB(255, 224, 72), Color3.fromRGB(255, 255, 255), 14, NumberRange.new(6, 15), 0.4)
				continue
			end
		end

		local hit = workspace:Raycast(dart.LastPos, delta, rayParams)
		if hit and hit.Instance then
			local hitPart = hit.Instance
			local hitModel = hitPart:FindFirstAncestorOfClass("Model")

			if hitPart:GetAttribute("IsFloorCoin") then
				local reward = (hitPart:GetAttribute("Reward") :: number?) or Config.FLOOR_COIN_REWARD
				addCoins(dart.Owner, reward)
				if currentMode == "ScoreTrial" then
					trialScore += reward
				end
				spawnBurstEffect(hit.Position, Color3.fromRGB(255, 220, 56), Color3.fromRGB(255, 255, 220), 18, NumberRange.new(6, 16), 0.5)
				local p = profiles[dart.Owner]
				gameEventRemote:FireClient(dart.Owner, "HitFeedback", {
					Kind = "Coin",
					Position = hit.Position,
					Points = reward,
					Coins = if p then p.Coins else 0,
				})
				hitPart:Destroy()
				dart.Model:PivotTo(CFrame.lookAt(nextPos, nextPos + currentVel))
				dart.LastPos = nextPos
			elseif hitPart:GetAttribute("IsGear") then
				-- Яркие жёлтые искры + реалистичный отскок от шестерёнки
				spawnBurstEffect(hit.Position, Color3.fromRGB(255, 215, 48), Color3.fromRGB(255, 130, 30), 26, NumberRange.new(10, 24), 0.55)
				gameEventRemote:FireClient(dart.Owner, "HitFeedback", {
					Kind = "Gear",
					Position = hit.Position,
				})
				dart.HitGear = true
				if dart.DartType ~= "Ricochet" then
					setCombo(dart.Owner, 0)
				end

				if dart.Bounces < dart.MaxBounces then
					local normal = Vector3.new(hit.Normal.X, hit.Normal.Y, 0)
					if normal.Magnitude < 0.01 then
						normal = Vector3.new(-1, 0.4, 0).Unit
					else
						normal = normal.Unit
					end
					local restitution = if dart.DartType == "Ricochet" then 0.85 else Config.GEAR_BOUNCE_RESTITUTION
					local reflected = (currentVel - 2 * currentVel:Dot(normal) * normal) * restitution
					dart.Origin = hit.Position + normal * 0.5
					dart.Velocity = Vector3.new(reflected.X, reflected.Y, 0)
					dart.Elapsed = 0
					dart.Bounces += 1
					dart.LastPos = dart.Origin
					if dart.Velocity.Magnitude > 0.5 then
						dart.Model:PivotTo(CFrame.lookAt(dart.Origin, dart.Origin + dart.Velocity))
					end
				else
					dart.Model:Destroy()
					table.remove(activeDarts, i)
				end
			elseif hitPart:GetAttribute("IsBossTarget") then
				if hitModel and dart.HitModels[hitModel] then
					dart.LastPos = nextPos
					continue
				end
				dart.HasHitTarget = true
				local p = profiles[dart.Owner]
				setCombo(dart.Owner, (if p then p.Combo else 0) + 1)
				local dmg = if dart.DartType == "Explosive" then 3 elseif dart.DartType == "Piercing" then 2 else 1
				damageBoss(dart.Owner, hit.Position, dmg)
				dart.Model:Destroy()
				table.remove(activeDarts, i)
			else
				local segEntry, segIdx = findSegmentEntry(hitPart)
				if segEntry and segIdx then
					if dart.HitModels[segEntry.Model] then
						dart.Model:PivotTo(CFrame.lookAt(nextPos, nextPos + currentVel))
						dart.LastPos = nextPos
						continue
					end
					dart.HitModels[segEntry.Model] = true
					dart.HasHitTarget = true

					local p = profiles[dart.Owner]
					setCombo(dart.Owner, (if p then p.Combo else 0) + 1)

					-- Проверка попадания в "яблочко" (Bullseye)
					local isBullseye = math.abs(hit.Position.Y - segEntry.Body.Position.Y) <= Config.BULLSEYE_RADIUS
					damageSegment(dart.Owner, segEntry, segIdx, 1, hit.Position, isBullseye, false)

					-- Взрывной дротик наносит AoE-урон соседним сегментам
					if dart.DartType == "Explosive" then
						spawnBurstEffect(hit.Position, Color3.fromRGB(255, 86, 48), Color3.fromRGB(255, 210, 60), 32, NumberRange.new(10, 26), 0.8)
						for _, off in ipairs({ -1, 1 }) do
							local nEntry = towerSegments[segIdx + off]
							if nEntry and not nEntry.Destroyed and nEntry.Body.Parent then
								damageSegment(dart.Owner, nEntry, segIdx + off, 1, nEntry.Body.Position, false, true)
							end
						end
					end

					-- Пробивной дротик проходит сквозь первый блок и продолжает полёт!
					if dart.PiercesLeft > 0 then
						dart.PiercesLeft -= 1
						dart.Model:PivotTo(CFrame.lookAt(nextPos, nextPos + currentVel))
						dart.LastPos = nextPos
					else
						dart.Model:Destroy()
						table.remove(activeDarts, i)
					end
				elseif hitPart.Name == "AlleyFloor" or hitPart.Name == "TowerPedestal" or hitPart.Name == "PlayerPlatform" then
					if dart.DartType == "Ricochet" and dart.Bounces < dart.MaxBounces then
						local normal = Vector3.new(0, 1, 0)
						local reflected = (currentVel - 2 * currentVel:Dot(normal) * normal) * 0.78
						dart.Origin = hit.Position + normal * 0.45
						dart.Velocity = Vector3.new(reflected.X, reflected.Y, 0)
						dart.Elapsed = 0
						dart.Bounces += 1
						dart.LastPos = dart.Origin
						spawnBurstEffect(dart.Origin, Color3.fromRGB(255, 224, 72), Color3.fromRGB(255, 255, 255), 14, NumberRange.new(6, 14), 0.4)
					else
						if not dart.HasHitTarget then
							setCombo(dart.Owner, 0)
						end
						dart.Model:PivotTo(CFrame.lookAt(hit.Position, hit.Position + currentVel))
						Debris:AddItem(dart.Model, 0.4)
						table.remove(activeDarts, i)
					end
				else
					dart.Model:PivotTo(CFrame.lookAt(nextPos, nextPos + currentVel))
					dart.LastPos = nextPos
				end
			end
		else
			if currentVel.Magnitude > 0.1 then
				dart.Model:PivotTo(CFrame.lookAt(nextPos, nextPos + currentVel))
			end
			dart.LastPos = nextPos
		end
	end

	if hadDarts and #activeDarts == 0 then
		checkTrialFailure()
	end
end)
