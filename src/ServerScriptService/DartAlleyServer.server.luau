--!strict
--[[
	DartAlleyServer (Script)
	Путь в Roblox Studio: ServerScriptService/DartAlleyServer

	Серверная логика 2.5D-игры "Dart Alley":
	- Строгое комфортное освещение (без пересветов, 1 BloomEffect, без больших Neon-блоков).
	- Многослойные мишени с тёмной металлической рамкой, утопленной гранью, кольцами и HP-полоской.
	- Объёмная 3D-модель дротика (включая "Сильный дротик" за 100 монет с уроном 2 HP).
	- Безопасная серверная покупка/экипировка дротиков и сохранение в DataStoreService (pcall).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Lighting = game:GetService("Lighting")
local TweenService = game:GetService("TweenService")
local DataStoreService = game:GetService("DataStoreService")
local Debris = game:GetService("Debris")

local Config = require(ReplicatedStorage:WaitForChild("DartAlleyConfig"))

-- DataStore в pcall (безопасно в Studio без API Access)
local dataStore: DataStore? = nil
do
	local ok, store = pcall(function()
		return DataStoreService:GetDataStore("DartAlleyProgress_v1")
	end)
	if ok and store then
		dataStore = store
	end
end

local remotesFolder = ReplicatedStorage:FindFirstChild("DartAlleyRemotes") :: Folder?
if not remotesFolder then
	remotesFolder = Instance.new("Folder")
	remotesFolder.Name = "DartAlleyRemotes"
	remotesFolder.Parent = ReplicatedStorage
end

local function getOrCreateRemote(name: string): RemoteEvent
	local existingRemote = remotesFolder:FindFirstChild(name)
	if existingRemote and existingRemote:IsA("RemoteEvent") then
		return existingRemote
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
local questActionRemote = getOrCreateRemote("QuestAction")
local gameEventRemote = getOrCreateRemote("GameEvent")

type PlayerProfile = {
	Coins: number,
	Level: number,
	UnlockedDarts: { [string]: boolean },
	EquippedDart: Config.DartTypeId,
	ThrowSensitivity: number,
	Combo: number,
	QuestIndex: number,
	QuestActive: boolean,
	QuestProgress: number,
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
	Damage: number,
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
	emitter.LightEmission = 0.75
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, sizeStart or 0.48),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Lifetime = NumberRange.new(0.22, 0.58)
	emitter.Speed = speedRange
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Rate = 0
	emitter.Parent = fxPart

	emitter:Emit(count)
	Debris:AddItem(fxPart, 1.0)
end

-- === 1. СТРОГИЕ ЛИМИТЫ ОСВЕЩЕНИЯ (комфортно для глаз, без пересветов) ===
local function setupLighting()
	Lighting.ClockTime = 0
	Lighting.Brightness = 0.6
	Lighting.ExposureCompensation = -0.35
	Lighting.Ambient = Color3.fromRGB(22, 20, 30)
	Lighting.OutdoorAmbient = Color3.fromRGB(15, 15, 22)
	Lighting.GlobalShadows = true
	Lighting.ColorShift_Top = Color3.fromRGB(0, 0, 0)
	Lighting.ColorShift_Bottom = Color3.fromRGB(0, 0, 0)
	Lighting.FogEnd = 10000

	-- Удаляем все дубликаты BloomEffect и отключаем SunRays/DepthOfField
	local keptBloom: BloomEffect? = nil
	for _, child in ipairs(Lighting:GetChildren()) do
		if child:IsA("BloomEffect") then
			if not keptBloom then
				keptBloom = child
			else
				child:Destroy()
			end
		elseif child:IsA("SunRaysEffect") or child:IsA("DepthOfFieldEffect") then
			child.Enabled = false
		elseif child:IsA("ColorCorrectionEffect") then
			child.Enabled = false
		end
	end

	local bloom = keptBloom
	if not bloom then
		bloom = Instance.new("BloomEffect")
		bloom.Parent = Lighting
	end
	bloom.Name = "DartAlleyBloom"
	bloom.Enabled = true
	bloom.Intensity = 0.15
	bloom.Size = 14
	bloom.Threshold = 1.8
end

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
		QuestIndex = p.QuestIndex,
		QuestActive = p.QuestActive,
		QuestProgress = p.QuestProgress,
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

local function loadPlayerProfile(player: Player): PlayerProfile
	local profile: PlayerProfile = {
		Coins = 0,
		Level = 1,
		UnlockedDarts = { Basic = true },
		EquippedDart = "Basic",
		ThrowSensitivity = Config.DEFAULT_SENSITIVITY,
		Combo = 0,
		QuestIndex = 1,
		QuestActive = false,
		QuestProgress = 0,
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
			if typeof(data.QuestIndex) == "number" then
				profile.QuestIndex = math.clamp(math.floor(data.QuestIndex), 1, #Config.QUESTS + 1)
			end
			if typeof(data.QuestActive) == "boolean" then
				profile.QuestActive = data.QuestActive
			end
			if typeof(data.QuestProgress) == "number" then
				profile.QuestProgress = math.max(0, math.floor(data.QuestProgress))
			end
			if profile.QuestIndex > #Config.QUESTS then
				profile.UnlockedDarts.Bow = true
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
		QuestIndex = p.QuestIndex,
		QuestActive = p.QuestActive,
		QuestProgress = p.QuestProgress,
	}
	pcall(function()
		(dataStore :: DataStore):SetAsync(tostring(player.UserId), payload)
	end)
end

-- Засчитывает прогресс активного квеста Босса Енота (только на сервере!)
local function recordQuestProgress(player: Player, goalType: Config.QuestGoalType, amount: number, isMaxMode: boolean?)
	local p = profiles[player]
	if not p or not p.QuestActive or p.QuestIndex > #Config.QUESTS then
		return
	end
	local quest = Config.QUESTS[p.QuestIndex]
	if not quest or quest.GoalType ~= goalType then
		return
	end
	local prev = p.QuestProgress
	if isMaxMode then
		p.QuestProgress = math.min(quest.Target, math.max(p.QuestProgress, amount))
	else
		p.QuestProgress = math.min(quest.Target, p.QuestProgress + amount)
	end
	if p.QuestProgress ~= prev then
		gameEventRemote:FireClient(player, "QuestUpdate", {
			QuestIndex = p.QuestIndex,
			QuestActive = p.QuestActive,
			QuestProgress = p.QuestProgress,
			JustCompleted = p.QuestProgress >= quest.Target,
		})
	end
end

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
		if clamped >= 2 then
			recordQuestProgress(player, "Combo", clamped, true)
		end
	end
end

-- Обновляет читаемую полоску HP и цифру здоровья на сегменте башни
local function updateSegmentVisual(entry: TowerSegmentEntry)
	local body = entry.Body
	if not body.Parent then
		return
	end
	local gui = body:FindFirstChild("TargetFace") :: SurfaceGui?
	if gui then
		local hpHolder = gui:FindFirstChild("HpHolder", true) :: Frame?
		if hpHolder then
			if entry.MaxHP > 1 then
				hpHolder.Visible = true
				local hpText = hpHolder:FindFirstChild("HpText") :: TextLabel?
				local barFill = hpHolder:FindFirstChild("BarBg") and hpHolder.BarBg:FindFirstChild("BarFill") :: Frame?
				if hpText then
					hpText.Text = string.format("%d/%d HP", math.max(0, entry.HP), entry.MaxHP)
				end
				if barFill then
					local ratio = math.clamp(entry.HP / math.max(1, entry.MaxHP), 0, 1)
					barFill.Size = UDim2.fromScale(ratio, 1)
					barFill.BackgroundColor3 = if ratio <= 0.35
						then Color3.fromRGB(235, 76, 76)
						elseif ratio <= 0.7 then Color3.fromRGB(242, 194, 58)
						else Color3.fromRGB(82, 212, 134)
				end
			else
				hpHolder.Visible = false
			end
		end
	end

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

-- Многослойный сегмент-мишень: тёмная металлическая рамка, утопленная лицевая часть, кольца и Bullseye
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

	local bodyHeight = height - 0.18
	-- Утопленная лицевая часть сегмента (матовый/металлический материал, НЕ Neon!)
	local body = makePart({
		Name = "Body",
		Size = Vector3.new(Config.TOWER_WIDTH - 0.25, bodyHeight - 0.2, Config.TOWER_DEPTH - 0.35),
		CFrame = CFrame.new(Config.TOWER_X, centerY, Config.PLAY_PLANE_Z),
		Color = spec.Color,
		Material = spec.Material,
		Parent = model,
	})
	model.PrimaryPart = body

	-- Тёмная металлическая многослойная рамка вокруг утопленной грани
	local frameColor = Color3.fromRGB(34, 38, 50)
	local frameMat = Enum.Material.Metal
	local frameThick = 0.26
	local frontZ = Config.PLAY_PLANE_Z + Config.TOWER_DEPTH * 0.5 - 0.08

	makePart({
		Name = "FrameTop",
		Size = Vector3.new(Config.TOWER_WIDTH + 0.16, frameThick, Config.TOWER_DEPTH + 0.1),
		CFrame = CFrame.new(Config.TOWER_X, centerY + bodyHeight * 0.5 - frameThick * 0.35, Config.PLAY_PLANE_Z),
		Color = frameColor,
		Material = frameMat,
		CanCollide = false,
		Parent = model,
	})
	makePart({
		Name = "FrameBottom",
		Size = Vector3.new(Config.TOWER_WIDTH + 0.16, frameThick, Config.TOWER_DEPTH + 0.1),
		CFrame = CFrame.new(Config.TOWER_X, centerY - bodyHeight * 0.5 + frameThick * 0.35, Config.PLAY_PLANE_Z),
		Color = frameColor,
		Material = frameMat,
		CanCollide = false,
		Parent = model,
	})
	makePart({
		Name = "FrameLeft",
		Size = Vector3.new(frameThick, bodyHeight, Config.TOWER_DEPTH + 0.05),
		CFrame = CFrame.new(Config.TOWER_X - Config.TOWER_WIDTH * 0.5 + frameThick * 0.2, centerY, Config.PLAY_PLANE_Z),
		Color = frameColor,
		Material = frameMat,
		CanCollide = false,
		Parent = model,
	})
	makePart({
		Name = "FrameRight",
		Size = Vector3.new(frameThick, bodyHeight, Config.TOWER_DEPTH + 0.05),
		CFrame = CFrame.new(Config.TOWER_X + Config.TOWER_WIDTH * 0.5 - frameThick * 0.2, centerY, Config.PLAY_PLANE_Z),
		Color = frameColor,
		Material = frameMat,
		CanCollide = false,
		Parent = model,
	})

	-- Тонкая декоративная неоновая полоска (толщина 0.12 — строго в лимите!)
	makePart({
		Name = "ThinAccentStrip",
		Size = Vector3.new(0.12, bodyHeight * 0.68, 0.12),
		CFrame = CFrame.new(Config.TOWER_X - Config.TOWER_WIDTH * 0.5 - 0.04, centerY, frontZ - 0.2),
		Color = spec.AccentColor,
		Material = Enum.Material.Neon,
		CanCollide = false,
		CastShadow = false,
		Parent = model,
	})

	-- Крошечный контрастный центр "яблочка" (Bullseye)
	makePart({
		Name = "BullseyeDot",
		Size = Vector3.new(0.14, 0.62, 0.62),
		CFrame = CFrame.new(Config.TOWER_X, centerY, Config.PLAY_PLANE_Z + (Config.TOWER_DEPTH - 0.35) * 0.5 + 0.06)
			* CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(245, 204, 62),
		Material = Enum.Material.Neon,
		Shape = Enum.PartType.Cylinder,
		CanCollide = false,
		CastShadow = false,
		Parent = model,
	})

	-- Трещина для бронированного блока
	if blockType == "Armored" then
		makePart({
			Name = "CrackLine",
			Size = Vector3.new(2.6, 0.14, 0.08),
			CFrame = CFrame.new(Config.TOWER_X, centerY + 0.28, Config.PLAY_PLANE_Z + (Config.TOWER_DEPTH - 0.35) * 0.5 + 0.08)
				* CFrame.Angles(0, 0, math.rad(26)),
			Color = Color3.fromRGB(16, 18, 24),
			Material = Enum.Material.SmoothPlastic,
			CanCollide = false,
			CastShadow = false,
			Transparency = 1,
			Parent = model,
		})
	end

	-- Концентрические кольца дартс-мишени и читаемая полоска HP на передней грани
	local surfaceGui = Instance.new("SurfaceGui")
	surfaceGui.Name = "TargetFace"
	surfaceGui.Face = Enum.NormalId.Front
	surfaceGui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	surfaceGui.PixelsPerStud = 42
	surfaceGui.LightInfluence = 0.55
	surfaceGui.Parent = body

	local ringHolder = Instance.new("Frame")
	ringHolder.Size = UDim2.fromScale(1, 1)
	ringHolder.BackgroundTransparency = 1
	ringHolder.Parent = surfaceGui

	for ringIdx, scaleVal in ipairs({ 0.84, 0.54 }) do
		local ring = Instance.new("Frame")
		ring.Name = "Ring_" .. tostring(ringIdx)
		ring.AnchorPoint = Vector2.new(0.5, 0.5)
		ring.Position = UDim2.fromScale(0.5, 0.5)
		ring.Size = UDim2.fromScale(scaleVal * ((bodyHeight - 0.2) / (Config.TOWER_WIDTH - 0.25)), scaleVal)
		ring.BackgroundTransparency = 1
		ring.Parent = ringHolder

		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = ring

		local stroke = Instance.new("UIStroke")
		stroke.Color = spec.RingColor
		stroke.Thickness = if ringIdx == 1 then 4 else 3
		stroke.Transparency = 0.18
		stroke.Parent = ring
	end

	-- Блок отображения HP (для всех сегментов с MaxHP > 1)
	local hpHolder = Instance.new("Frame")
	hpHolder.Name = "HpHolder"
	hpHolder.AnchorPoint = Vector2.new(0.5, 1)
	hpHolder.Position = UDim2.fromScale(0.5, 0.94)
	hpHolder.Size = UDim2.fromScale(0.76, 0.34)
	hpHolder.BackgroundColor3 = Color3.fromRGB(16, 18, 28)
	hpHolder.BackgroundTransparency = 0.2
	hpHolder.Visible = maxHp > 1
	hpHolder.Parent = ringHolder
	local hpCorner = Instance.new("UICorner")
	hpCorner.CornerRadius = UDim.new(0, 6)
	hpCorner.Parent = hpHolder

	local hpText = Instance.new("TextLabel")
	hpText.Name = "HpText"
	hpText.Size = UDim2.fromScale(1, 0.58)
	hpText.BackgroundTransparency = 1
	hpText.Font = Enum.Font.GothamBlack
	hpText.TextScaled = true
	hpText.TextColor3 = Color3.fromRGB(245, 248, 255)
	hpText.TextStrokeColor3 = Color3.fromRGB(10, 12, 18)
	hpText.TextStrokeTransparency = 0.1
	hpText.Text = string.format("%d/%d HP", maxHp, maxHp)
	hpText.Parent = hpHolder

	local barBg = Instance.new("Frame")
	barBg.Name = "BarBg"
	barBg.Size = UDim2.new(1, -12, 0, 8)
	barBg.Position = UDim2.new(0, 6, 1, -11)
	barBg.BackgroundColor3 = Color3.fromRGB(36, 40, 56)
	barBg.BorderSizePixel = 0
	barBg.Parent = hpHolder
	local bCorner = Instance.new("UICorner")
	bCorner.CornerRadius = UDim.new(1, 0)
	bCorner.Parent = barBg

	local barFill = Instance.new("Frame")
	barFill.Name = "BarFill"
	barFill.Size = UDim2.fromScale(1, 1)
	barFill.BackgroundColor3 = Color3.fromRGB(82, 212, 134)
	barFill.BorderSizePixel = 0
	barFill.Parent = barBg
	local bfCorner = Instance.new("UICorner")
	bfCorner.CornerRadius = UDim.new(1, 0)
	bfCorner.Parent = barFill

	if blockType == "Explosive" or blockType == "Jackpot" then
		local tag = Instance.new("TextLabel")
		tag.AnchorPoint = Vector2.new(0.5, 0)
		tag.Position = UDim2.fromScale(0.5, 0.05)
		tag.Size = UDim2.fromScale(0.75, 0.25)
		tag.BackgroundTransparency = 1
		tag.Font = Enum.Font.GothamBlack
		tag.TextScaled = true
		tag.TextColor3 = Color3.fromRGB(248, 232, 178)
		tag.TextStrokeColor3 = Color3.fromRGB(16, 14, 22)
		tag.TextStrokeTransparency = 0.15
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

local function buildTowerForWave(level: number)
	towerFolder:ClearAllChildren()
	table.clear(towerSegments)
	bossModel = nil
	bossBody = nil

	makePart({
		Name = "TowerPedestal",
		Size = Vector3.new(Config.TOWER_WIDTH + 2.2, 1.2, Config.TOWER_DEPTH + 2.2),
		CFrame = CFrame.new(Config.TOWER_X, Config.FLOOR_Y + 0.6, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(36, 38, 48),
		Material = Enum.Material.Metal,
		Parent = towerFolder,
	})
	-- Тонкая декоративная полоска (0.14)
	makePart({
		Name = "TowerPedestalTrim",
		Size = Vector3.new(Config.TOWER_WIDTH + 2.3, 0.14, Config.TOWER_DEPTH + 2.3),
		CFrame = CFrame.new(Config.TOWER_X, Config.FLOOR_Y + 1.2, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(215, 168, 56),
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

-- Мишень-босс в матово-металлическом стиле с тонким неоновым Bullseye
local function buildBossTarget()
	towerFolder:ClearAllChildren()
	table.clear(towerSegments)

	local model = Instance.new("Model")
	model.Name = "BossTarget"
	model.Parent = towerFolder

	local bossCenter = Vector3.new(Config.TOWER_X, 11.5, Config.PLAY_PLANE_Z)
	local body = makePart({
		Name = "BossBody",
		Size = Vector3.new(3.0, 11.6, 11.6),
		CFrame = CFrame.new(bossCenter) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(36, 30, 48),
		Material = Enum.Material.Metal,
		Shape = Enum.PartType.Cylinder,
		Parent = model,
	})
	body:SetAttribute("IsBossTarget", true)
	model.PrimaryPart = body

	local rings = {
		{ diam = 11.2, thick = 3.15, color = Color3.fromRGB(162, 38, 72), mat = Enum.Material.SmoothPlastic },
		{ diam = 8.0, thick = 3.3, color = Color3.fromRGB(34, 42, 62), mat = Enum.Material.SmoothPlastic },
		{ diam = 4.8, thick = 3.45, color = Color3.fromRGB(186, 138, 36), mat = Enum.Material.Metal },
		{ diam = 1.6, thick = 3.6, color = Color3.fromRGB(245, 206, 64), mat = Enum.Material.Neon },
	}
	for i, r in ipairs(rings) do
		local ringPart = makePart({
			Name = "BossRing_" .. tostring(i),
			Size = Vector3.new(r.thick, r.diam, r.diam),
			CFrame = CFrame.new(bossCenter) * CFrame.Angles(0, math.rad(90), 0),
			Color = r.color,
			Material = r.mat,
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

-- Золотые металлические монеты на полу (БЕЗ лишних PointLight и без Neon!)
local function buildFloorCoins()
	coinsFolder:ClearAllChildren()
	table.clear(floorCoins)

	for i, pos in ipairs(Config.FLOOR_COIN_POSITIONS) do
		local coin = makePart({
			Name = "FloorCoin_" .. tostring(i),
			Size = Vector3.new(0.42, 1.9, 1.9),
			CFrame = CFrame.new(pos) * CFrame.Angles(0, math.rad(90), 0),
			Color = Color3.fromRGB(232, 180, 42),
			Material = Enum.Material.Metal,
			Shape = Enum.PartType.Cylinder,
			CanCollide = false,
			CastShadow = false,
			Parent = coinsFolder,
		})
		coin:SetAttribute("IsFloorCoin", true)
		coin:SetAttribute("Reward", Config.FLOOR_COIN_REWARD)
		coin:SetAttribute("BaseY", pos.Y)
		coin:SetAttribute("Phase", i * 0.85)

		table.insert(floorCoins, coin)
	end
end

-- Объёмная металлическая шестерёнка (матовая сталь + бронза + крошечный центр)
local function buildGearObstacle()
	gearModel = Instance.new("Model")
	gearModel.Name = "GearObstacle"
	gearModel.Parent = arenaFolder

	makePart({
		Name = "GearRail",
		Size = Vector3.new(1.0, 13, 0.8),
		CFrame = CFrame.new(Config.GEAR_CENTER.X, Config.GEAR_CENTER.Y, -6.2),
		Color = Color3.fromRGB(38, 42, 54),
		Material = Enum.Material.Metal,
		CanCollide = false,
		Parent = arenaFolder,
	})

	gearAxle = makePart({
		Name = "GearAxle",
		Size = Vector3.new(6.8, 1.3, 1.3),
		CFrame = CFrame.new(Config.GEAR_CENTER.X, Config.GEAR_CENTER.Y, -3.4) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(48, 52, 66),
		Material = Enum.Material.Metal,
		Shape = Enum.PartType.Cylinder,
		CanCollide = false,
		Parent = arenaFolder,
	})

	gearPivot = makePart({
		Name = "GearHub",
		Size = Vector3.new(1.85, Config.GEAR_RADIUS * 1.16, Config.GEAR_RADIUS * 1.16),
		CFrame = CFrame.new(Config.GEAR_CENTER) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(92, 102, 120),
		Material = Enum.Material.DiamondPlate,
		Shape = Enum.PartType.Cylinder,
		Parent = gearModel,
	})
	gearPivot:SetAttribute("IsGear", true)
	gearModel.PrimaryPart = gearPivot

	local ring = makePart({
		Name = "GearRim",
		Size = Vector3.new(2.1, Config.GEAR_RADIUS * 0.76, Config.GEAR_RADIUS * 0.76),
		CFrame = CFrame.new(Config.GEAR_CENTER) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(168, 122, 54),
		Material = Enum.Material.Metal,
		Shape = Enum.PartType.Cylinder,
		Parent = gearModel,
	})
	ring:SetAttribute("IsGear", true)

	local core = makePart({
		Name = "GearCore",
		Size = Vector3.new(2.3, 1.3, 1.3),
		CFrame = CFrame.new(Config.GEAR_CENTER) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(224, 134, 48),
		Material = Enum.Material.Metal,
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
			Size = Vector3.new(2.35, 1.3, 1.95),
			CFrame = CFrame.new(Config.GEAR_CENTER + offset) * CFrame.Angles(0, 0, angle),
			Color = Color3.fromRGB(128, 138, 158),
			Material = Enum.Material.Metal,
			Parent = gearModel,
		})
		tooth:SetAttribute("IsGear", true)
	end
end

-- Тёмно-кирпичная стена с объёмными балками, 3 подвесными лампами и аккуратной вывеской DART ALLEY
local function buildArcadeBackdrop(parent: Instance)
	local wallFolder = Instance.new("Folder")
	wallFolder.Name = "ArcadeBackdrop"
	wallFolder.Parent = parent

	local wallZ = -7.2

	-- Фактурная тёмно-кирпичная стена (БЕЗ Neon!)
	makePart({
		Name = "BrickBackWall",
		Size = Vector3.new(136, 62, 2),
		CFrame = CFrame.new(0, 18, wallZ),
		Color = Color3.fromRGB(40, 34, 44),
		Material = Enum.Material.Brick,
		CanCollide = false,
		CastShadow = false,
		Parent = wallFolder,
	})

	-- Объёмные декоративные колонны и горизонтальные балки
	for idx, xPos in ipairs({ -34, -14, 10, 32 }) do
		makePart({
			Name = "SlatePillar_" .. tostring(idx),
			Size = Vector3.new(2.2, 58, 1.8),
			CFrame = CFrame.new(xPos, 18, wallZ + 1.1),
			Color = Color3.fromRGB(34, 36, 46),
			Material = Enum.Material.Slate,
			CanCollide = false,
			Parent = wallFolder,
		})
	end

	makePart({
		Name = "WallBaseboard",
		Size = Vector3.new(136, 2.0, 1.6),
		CFrame = CFrame.new(0, 0.9, wallZ + 1.0),
		Color = Color3.fromRGB(34, 30, 36),
		Material = Enum.Material.WoodPlanks,
		CanCollide = false,
		Parent = wallFolder,
	})
	makePart({
		Name = "CeilingBeam",
		Size = Vector3.new(136, 2.6, 12),
		CFrame = CFrame.new(0, Config.CEILING_Y, -1.5),
		Color = Color3.fromRGB(24, 24, 32),
		Material = Enum.Material.Metal,
		CanCollide = false,
		Parent = wallFolder,
	})

	-- Тонкая декоративная полоска вдоль стены (0.14 толщина)
	makePart({
		Name = "WallThinTrim",
		Size = Vector3.new(124, 0.14, 0.14),
		CFrame = CFrame.new(0, 2.1, wallZ + 1.25),
		Color = Color3.fromRGB(142, 78, 210),
		Material = Enum.Material.Neon,
		CanCollide = false,
		CastShadow = false,
		Parent = wallFolder,
	})

	-- Вывеска "DART ALLEY" на тёмной деревянно-металлической табличке (без слепящего неона!)
	local signBacking = makePart({
		Name = "DartAlleySign",
		Size = Vector3.new(20, 4.0, 0.7),
		CFrame = CFrame.new(-1, 20.6, wallZ + 1.35),
		Color = Color3.fromRGB(34, 26, 22),
		Material = Enum.Material.WoodPlanks,
		CanCollide = false,
		CastShadow = false,
		Parent = wallFolder,
	})
	-- Тонкая золотая металлическая рамка вокруг таблички
	makePart({
		Name = "SignMetalFrame",
		Size = Vector3.new(20.5, 4.4, 0.45),
		CFrame = CFrame.new(-1, 20.6, wallZ + 1.15),
		Color = Color3.fromRGB(162, 124, 48),
		Material = Enum.Material.Metal,
		CanCollide = false,
		CastShadow = false,
		Parent = signBacking,
	})

	local signGui = Instance.new("SurfaceGui")
	signGui.Name = "SignGui"
	signGui.Face = Enum.NormalId.Front
	signGui.LightInfluence = 0.35
	signGui.Parent = signBacking

	local signText = Instance.new("TextLabel")
	signText.Size = UDim2.fromScale(1, 1)
	signText.BackgroundTransparency = 1
	signText.Font = Enum.Font.GothamBlack
	signText.TextScaled = true
	signText.Text = "DART ALLEY"
	signText.TextColor3 = Color3.fromRGB(246, 214, 132)
	signText.TextStrokeColor3 = Color3.fromRGB(24, 16, 12)
	signText.TextStrokeTransparency = 0.1
	signText.Parent = signGui

	-- Ровно 3 тёплые подвесные лампы сверху (Brightness = 0.95, Range = 25, Color = 255, 195, 115)
	for idx, xPos in ipairs({ -22, -2, 20 }) do
		makePart({
			Name = "LampCord_" .. tostring(idx),
			Size = Vector3.new(0.16, 3.6, 0.16),
			CFrame = CFrame.new(xPos, 25.0, -1.2),
			Color = Color3.fromRGB(26, 28, 36),
			Material = Enum.Material.Metal,
			CanCollide = false,
			Parent = wallFolder,
		})
		makePart({
			Name = "LampShade_" .. tostring(idx),
			Size = Vector3.new(3.0, 1.0, 3.0),
			CFrame = CFrame.new(xPos, 23.1, -1.2),
			Color = Color3.fromRGB(36, 38, 48),
			Material = Enum.Material.Metal,
			CanCollide = false,
			Parent = wallFolder,
		})
		local bulb = makePart({
			Name = "LampBulb_" .. tostring(idx),
			Size = Vector3.new(0.85, 0.65, 0.85),
			CFrame = CFrame.new(xPos, 22.5, -1.2),
			Color = Color3.fromRGB(255, 208, 130),
			Material = Enum.Material.Neon,
			Shape = Enum.PartType.Ball,
			CanCollide = false,
			CastShadow = false,
			Parent = wallFolder,
		})
		local lampLight = Instance.new("PointLight")
		lampLight.Color = Color3.fromRGB(255, 195, 115)
		lampLight.Brightness = 0.95
		lampLight.Range = 25
		lampLight.Parent = bulb
	end
end

local function buildArena()
	setupLighting()

	local oldGameArena = workspace:FindFirstChild("GameArena")
	if oldGameArena then
		oldGameArena:Destroy()
	end
	local oldLegacy = workspace:FindFirstChild("DartAlleyArena")
	if oldLegacy then
		oldLegacy:Destroy()
	end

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

	-- Матовый деревянно-сланцевый пол коридора
	makePart({
		Name = "AlleyFloor",
		Size = Vector3.new(136, 4, 24),
		CFrame = CFrame.new(0, Config.FLOOR_Y - 2, 2),
		Color = Color3.fromRGB(52, 42, 36),
		Material = Enum.Material.WoodPlanks,
		Parent = arenaFolder,
	})
	-- Тонкая декоративная полоска кромки пола (0.14)
	makePart({
		Name = "FloorFrontTrim",
		Size = Vector3.new(136, 0.14, 0.16),
		CFrame = CFrame.new(0, Config.FLOOR_Y + 0.06, 6.2),
		Color = Color3.fromRGB(145, 86, 214),
		Material = Enum.Material.Neon,
		CanCollide = false,
		CastShadow = false,
		Parent = arenaFolder,
	})

	-- Матовая зона монет на полу (Slate + тонкая 0.14 рамка)
	makePart({
		Name = "CoinZonePad",
		Size = Vector3.new(24, 0.18, 5.2),
		CFrame = CFrame.new(-1, Config.FLOOR_Y + 0.09, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(38, 30, 56),
		Material = Enum.Material.Slate,
		CanCollide = false,
		Parent = arenaFolder,
	})
	makePart({
		Name = "CoinZoneBorderFront",
		Size = Vector3.new(24.2, 0.12, 0.12),
		CFrame = CFrame.new(-1, Config.FLOOR_Y + 0.16, Config.PLAY_PLANE_Z + 2.6),
		Color = Color3.fromRGB(178, 128, 48),
		Material = Enum.Material.Neon,
		CanCollide = false,
		CastShadow = false,
		Parent = arenaFolder,
	})

	-- Платформа игрока слева (матовый металл + тонкая 0.14 линия броска)
	makePart({
		Name = "PlayerPlatform",
		Size = Vector3.new(7.4, 1.1, 7.4),
		CFrame = CFrame.new(Config.PLAYER_STAND_POS.X, Config.FLOOR_Y + 0.55, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(40, 44, 58),
		Material = Enum.Material.Metal,
		Parent = arenaFolder,
	})
	makePart({
		Name = "ThrowLineGlow",
		Size = Vector3.new(0.14, 0.14, 6.6),
		CFrame = CFrame.new(Config.PLAYER_STAND_POS.X + 3.55, Config.FLOOR_Y + 1.12, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(92, 198, 236),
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

-- 3D NPC «Босс Енот» (квест-гивер слева рядом с платформой игрока)
local function buildRaccoonBossNpc(parent: Instance)
	local npc = Instance.new("Model")
	npc.Name = "BossRaccoonNPC"
	npc.Parent = parent

	local basePos = Vector3.new(-29.5, Config.FLOOR_Y, -2.0)

	-- Деревянный ящик-постамент для Енота
	makePart({
		Name = "RaccoonCrate",
		Size = Vector3.new(3.4, 2.2, 3.4),
		CFrame = CFrame.new(basePos + Vector3.new(0, 1.1, 0)),
		Color = Color3.fromRGB(76, 54, 38),
		Material = Enum.Material.WoodPlanks,
		CanCollide = false,
		Parent = npc,
	})

	local bodyY = 3.55
	-- Туловище енота (серо-угольный мех)
	local torso = makePart({
		Name = "Torso",
		Size = Vector3.new(1.9, 2.2, 1.6),
		CFrame = CFrame.new(basePos + Vector3.new(0, bodyY, 0)) * CFrame.Angles(0, math.rad(18), 0),
		Color = Color3.fromRGB(88, 92, 102),
		Material = Enum.Material.SmoothPlastic,
		CanCollide = false,
		Parent = npc,
	})
	npc.PrimaryPart = torso

	-- Светлый животик
	makePart({
		Name = "Belly",
		Size = Vector3.new(1.3, 1.5, 0.35),
		CFrame = torso.CFrame * CFrame.new(0.85, -0.15, 0),
		Color = Color3.fromRGB(168, 172, 182),
		Material = Enum.Material.SmoothPlastic,
		CanCollide = false,
		Parent = npc,
	})

	-- Голова енота
	local head = makePart({
		Name = "Head",
		Size = Vector3.new(1.75, 1.55, 1.7),
		CFrame = torso.CFrame * CFrame.new(0.1, 1.85, 0),
		Color = Color3.fromRGB(112, 116, 128),
		Material = Enum.Material.SmoothPlastic,
		CanCollide = false,
		Parent = npc,
	})

	-- Фирменная чёрная маска енота вокруг глаз
	makePart({
		Name = "RaccoonMask",
		Size = Vector3.new(0.25, 0.55, 1.55),
		CFrame = head.CFrame * CFrame.new(0.82, 0.08, 0),
		Color = Color3.fromRGB(24, 24, 30),
		Material = Enum.Material.SmoothPlastic,
		CanCollide = false,
		Parent = npc,
	})

	-- Глазки
	for _, zOff in ipairs({ -0.35, 0.35 }) do
		makePart({
			Name = "Eye",
			Size = Vector3.new(0.14, 0.22, 0.22),
			CFrame = head.CFrame * CFrame.new(0.92, 0.1, zOff),
			Color = Color3.fromRGB(242, 208, 72),
			Material = Enum.Material.Neon,
			Shape = Enum.PartType.Ball,
			CanCollide = false,
			CastShadow = false,
			Parent = npc,
		})
	end

	-- Носик и мордочка
	makePart({
		Name = "Snout",
		Size = Vector3.new(0.55, 0.45, 0.72),
		CFrame = head.CFrame * CFrame.new(1.05, -0.22, 0),
		Color = Color3.fromRGB(184, 186, 194),
		Material = Enum.Material.SmoothPlastic,
		CanCollide = false,
		Parent = npc,
	})
	makePart({
		Name = "Nose",
		Size = Vector3.new(0.22, 0.22, 0.28),
		CFrame = head.CFrame * CFrame.new(1.32, -0.15, 0),
		Color = Color3.fromRGB(20, 20, 24),
		Material = Enum.Material.SmoothPlastic,
		CanCollide = false,
		Parent = npc,
	})

	-- Ушки
	for _, zOff in ipairs({ -0.58, 0.58 }) do
		makePart({
			Name = "Ear",
			Size = Vector3.new(0.35, 0.55, 0.42),
			CFrame = head.CFrame * CFrame.new(-0.05, 0.92, zOff),
			Color = Color3.fromRGB(58, 60, 68),
			Material = Enum.Material.SmoothPlastic,
			CanCollide = false,
			Parent = npc,
		})
	end

	-- Золотая корона Босса Енотов
	makePart({
		Name = "BossCrown",
		Size = Vector3.new(0.95, 0.42, 0.95),
		CFrame = head.CFrame * CFrame.new(0, 0.95, 0),
		Color = Color3.fromRGB(218, 172, 46),
		Material = Enum.Material.Metal,
		CanCollide = false,
		Parent = npc,
	})

	-- Пушистый полосатый хвост сзади
	for segIdx = 1, 4 do
		local isDark = (segIdx % 2 == 1)
		makePart({
			Name = "Tail_" .. tostring(segIdx),
			Size = Vector3.new(0.7, 0.62, 0.62),
			CFrame = torso.CFrame * CFrame.new(-1.05 - segIdx * 0.52, -0.55 + segIdx * 0.14, 0),
			Color = if isDark then Color3.fromRGB(32, 32, 38) else Color3.fromRGB(132, 136, 146),
			Material = Enum.Material.SmoothPlastic,
			CanCollide = false,
			Parent = npc,
		})
	end

	-- Аккуратная табличка над Боссом Енотом
	local bb = Instance.new("BillboardGui")
	bb.Name = "RaccoonLabel"
	bb.Size = UDim2.fromOffset(150, 42)
	bb.StudsOffset = Vector3.new(0, 2.3, 0)
	bb.AlwaysOnTop = false
	bb.Parent = head

	local card = Instance.new("Frame")
	card.Size = UDim2.fromScale(1, 1)
	card.BackgroundColor3 = Color3.fromRGB(20, 18, 28)
	card.BackgroundTransparency = 0.18
	card.Parent = bb
	local cCorner = Instance.new("UICorner")
	cCorner.CornerRadius = UDim.new(0, 8)
	cCorner.Parent = card
	local cStroke = Instance.new("UIStroke")
	cStroke.Color = Color3.fromRGB(224, 178, 56)
	cStroke.Thickness = 1.6
	cStroke.Parent = card

	local title = Instance.new("TextLabel")
	title.Size = UDim2.fromScale(1, 0.58)
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBlack
	title.TextScaled = true
	title.TextColor3 = Color3.fromRGB(246, 208, 92)
	title.Text = "БОСС ЕНОТ"
	title.Parent = card

	local sub = Instance.new("TextLabel")
	sub.Size = UDim2.fromScale(1, 0.42)
	sub.Position = UDim2.fromScale(0, 0.56)
	sub.BackgroundTransparency = 1
	sub.Font = Enum.Font.GothamBold
	sub.TextScaled = true
	sub.TextColor3 = Color3.fromRGB(210, 218, 236)
	sub.Text = "10 квестов • Лук!"
	sub.Parent = card
end

	buildGearObstacle()
	buildTowerForWave(currentLevel)
	buildFloorCoins()
	buildRaccoonBossNpc(arenaFolder)
end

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

local function clearActiveDarts()
	for _, dart in ipairs(activeDarts) do
		if dart.Model.Parent then
			dart.Model:Destroy()
		end
	end
	table.clear(activeDarts)
end

-- Детализированная 3D-модель дротика (металлический наконечник, корпус, хвостовик, оперение)
local function createDartVisual(origin: Vector3, velocity: Vector3, dartType: Config.DartTypeId): Model
	local spec = Config.DART_TYPES[dartType]
	local s = spec.Scale
	local isStrong = dartType == "Strong"
	local isBow = dartType == "Bow"

	local dartModel = Instance.new("Model")
	dartModel.Name = if isBow then "BowArrow" else ("Dart_" .. dartType)

	local baseCF = CFrame.lookAt(origin, origin + velocity)

	if isBow then
		-- Золотая стрела для Лука Босса Енота
		local shaft = Instance.new("Part")
		shaft.Name = "ArrowShaft"
		shaft.Shape = Enum.PartType.Cylinder
		shaft.Size = Vector3.new(2.8, 0.16, 0.16)
		shaft.Color = Color3.fromRGB(132, 86, 44)
		shaft.Material = Enum.Material.Wood
		shaft.Anchored = true
		shaft.CanCollide = false
		shaft.CFrame = baseCF * CFrame.Angles(0, math.rad(90), 0)
		shaft.Parent = dartModel
		dartModel.PrimaryPart = shaft

		local head = Instance.new("Part")
		head.Name = "ArrowHead"
		head.Size = Vector3.new(0.28, 0.36, 0.75)
		head.Color = Color3.fromRGB(242, 198, 56)
		head.Material = Enum.Material.Metal
		head.Anchored = true
		head.CanCollide = false
		head.CFrame = baseCF * CFrame.new(0, 0, -1.55)
		head.Parent = dartModel

		for _, fSize in ipairs({ Vector3.new(0.06, 0.72, 0.68), Vector3.new(0.72, 0.06, 0.68) }) do
			local feather = Instance.new("Part")
			feather.Name = "Feather"
			feather.Size = fSize
			feather.Color = Color3.fromRGB(246, 206, 68)
			feather.Material = Enum.Material.SmoothPlastic
			feather.Anchored = true
			feather.CanCollide = false
			feather.CFrame = baseCF * CFrame.new(0, 0, 1.2)
			feather.Parent = dartModel
		end

		local a0 = Instance.new("Attachment")
		a0.Position = Vector3.new(1.1, 0.2, 0)
		a0.Parent = shaft
		local a1 = Instance.new("Attachment")
		a1.Position = Vector3.new(1.1, -0.2, 0)
		a1.Parent = shaft

		local trail = Instance.new("Trail")
		trail.Attachment0 = a0
		trail.Attachment1 = a1
		trail.Lifetime = 0.45
		trail.Color = ColorSequence.new(Color3.fromRGB(248, 208, 68), Color3.fromRGB(115, 232, 168))
		trail.Transparency = NumberSequence.new(0.12, 1)
		trail.LightEmission = 0.75
		trail.Parent = shaft

		dartModel.Parent = projectilesFolder
		return dartModel
	end

	-- Основной металлический корпус (баррель)
	local barrel = Instance.new("Part")
	barrel.Name = "Barrel"
	barrel.Shape = Enum.PartType.Cylinder
	barrel.Size = Vector3.new(1.25 * s, 0.34 * s, 0.34 * s)
	barrel.Color = spec.BodyColor
	barrel.Material = Enum.Material.Metal
	barrel.Anchored = true
	barrel.CanCollide = false
	barrel.CFrame = baseCF * CFrame.Angles(0, math.rad(90), 0)
	barrel.Parent = dartModel
	dartModel.PrimaryPart = barrel

	-- Золотое/акцентное кольцо на корпусе
	local gripRing = Instance.new("Part")
	gripRing.Name = "GripRing"
	gripRing.Shape = Enum.PartType.Cylinder
	gripRing.Size = Vector3.new(0.28 * s, 0.4 * s, 0.4 * s)
	gripRing.Color = spec.Color
	gripRing.Material = Enum.Material.Metal
	gripRing.Anchored = true
	gripRing.CanCollide = false
	gripRing.CFrame = baseCF * CFrame.new(0, 0, -0.25 * s) * CFrame.Angles(0, math.rad(90), 0)
	gripRing.Parent = dartModel

	-- Острый стальной наконечник спереди (-Z)
	local tip = Instance.new("Part")
	tip.Name = "Tip"
	tip.Shape = Enum.PartType.Cylinder
	tip.Size = Vector3.new(0.75 * s, 0.14 * s, 0.14 * s)
	tip.Color = if isStrong then Color3.fromRGB(240, 194, 58) else Color3.fromRGB(215, 224, 236)
	tip.Material = Enum.Material.Metal
	tip.Anchored = true
	tip.CanCollide = false
	tip.CFrame = baseCF * CFrame.new(0, 0, -0.95 * s) * CFrame.Angles(0, math.rad(90), 0)
	tip.Parent = dartModel

	-- Хвостовик сзади (+Z)
	local shaft = Instance.new("Part")
	shaft.Name = "Shaft"
	shaft.Shape = Enum.PartType.Cylinder
	shaft.Size = Vector3.new(0.7 * s, 0.18 * s, 0.18 * s)
	shaft.Color = Color3.fromRGB(40, 42, 54)
	shaft.Material = Enum.Material.SmoothPlastic
	shaft.Anchored = true
	shaft.CanCollide = false
	shaft.CFrame = baseCF * CFrame.new(0, 0, 0.85 * s) * CFrame.Angles(0, math.rad(90), 0)
	shaft.Parent = dartModel

	-- 4-лопастное оперение сзади
	for _, finSize in ipairs({
		Vector3.new(0.08 * s, 0.86 * s, 0.64 * s),
		Vector3.new(0.86 * s, 0.08 * s, 0.64 * s),
	}) do
		local fin = Instance.new("Part")
		fin.Name = "Fin"
		fin.Size = finSize
		fin.Color = spec.Color
		fin.Material = if isStrong then Enum.Material.Metal else Enum.Material.SmoothPlastic
		fin.Anchored = true
		fin.CanCollide = false
		fin.CFrame = baseCF * CFrame.new(0, 0, 1.05 * s)
		fin.Parent = dartModel
	end

	-- Шлейф (у Сильного дротика — более сочный и длинный)
	local a0 = Instance.new("Attachment")
	a0.Position = Vector3.new(0.6 * s, if isStrong then 0.24 * s else 0.16 * s, 0)
	a0.Parent = barrel
	local a1 = Instance.new("Attachment")
	a1.Position = Vector3.new(0.6 * s, if isStrong then -0.24 * s else -0.16 * s, 0)
	a1.Parent = barrel

	local trail = Instance.new("Trail")
	trail.Attachment0 = a0
	trail.Attachment1 = a1
	trail.Lifetime = if isStrong then 0.42 else 0.28
	trail.Color = if isStrong
		then ColorSequence.new(Color3.fromRGB(255, 198, 48), Color3.fromRGB(220, 48, 38))
		else ColorSequence.new(spec.TrailColor, Color3.fromRGB(220, 225, 240))
	trail.Transparency = NumberSequence.new(0.15, 1)
	trail.LightEmission = 0.65
	trail.Parent = barrel

	dartModel.Parent = projectilesFolder
	return dartModel
end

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
			recordQuestProgress(player, "Waves", 1, false)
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
				spawnBurstEffect(bossModel:GetPivot().Position, Color3.fromRGB(245, 198, 56), Color3.fromRGB(215, 58, 92), 40, NumberRange.new(12, 28), 0.75)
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

local function damageSegment(
	player: Player,
	entry: TowerSegmentEntry,
	segIndex: number,
	baseDamage: number,
	hitPos: Vector3,
	isBullseye: boolean,
	isChainExplosion: boolean,
	isStrongDart: boolean
)
	if entry.Destroyed or not entry.Model.Parent then
		return
	end

	local p = profiles[player]
	local comboMult = if p then math.max(1, p.Combo) else 1
	local finalDamage = if isBullseye then baseDamage * 2 else baseDamage
	entry.HP -= finalDamage

	if not isChainExplosion then
		recordQuestProgress(player, "Hits", 1, false)
		if isBullseye then
			recordQuestProgress(player, "Bullseye", 1, false)
		end
	end

	if entry.HP <= 0 then
		entry.Destroyed = true
		recordQuestProgress(player, "DestroyBlocks", 1, false)
		if entry.BlockType == "Explosive" then
			recordQuestProgress(player, "ExplosiveBlocks", 1, false)
		elseif entry.BlockType == "Jackpot" then
			recordQuestProgress(player, "JackpotBlocks", 1, false)
		end
		local totalCoins = entry.BaseCoins * comboMult * (if isBullseye then 2 else 1)
		addCoins(player, totalCoins)

		if currentMode == "ScoreTrial" then
			trialScore += totalCoins
		end

		local spec = Config.BLOCK_TYPES[entry.BlockType]
		if entry.BlockType == "Jackpot" then
			spawnBurstEffect(hitPos, Color3.fromRGB(245, 202, 54), Color3.fromRGB(255, 240, 180), 36, NumberRange.new(10, 26), 0.65)
		elseif entry.BlockType == "Explosive" then
			spawnBurstEffect(hitPos, Color3.fromRGB(228, 62, 48), Color3.fromRGB(245, 185, 58), 34, NumberRange.new(10, 24), 0.72)
		elseif isStrongDart then
			spawnBurstEffect(hitPos, Color3.fromRGB(245, 186, 48), Color3.fromRGB(225, 62, 42), 30, NumberRange.new(10, 24), 0.62)
		else
			spawnBurstEffect(hitPos, spec.Color, Color3.fromRGB(225, 235, 245), 20, NumberRange.new(8, 18), 0.5)
		end

		gameEventRemote:FireClient(player, "HitFeedback", {
			Kind = if entry.BlockType == "Explosive"
				then "Explosion"
				elseif entry.BlockType == "Jackpot" then "Jackpot"
				elseif isBullseye then "Bullseye"
				else "Destroy",
			Position = hitPos,
			Points = totalCoins,
			DamageDealt = finalDamage,
			IsStrong = isStrongDart,
			Combo = if p then p.Combo else 1,
			IsCrit = isBullseye,
			Coins = if p then p.Coins else 0,
		})

		entry.Model:Destroy()

		if entry.BlockType == "Explosive" and not isChainExplosion then
			for _, neighborOffset in ipairs({ -1, 1 }) do
				local nIdx = segIndex + neighborOffset
				local neighbor = towerSegments[nIdx]
				if neighbor and not neighbor.Destroyed and neighbor.Body.Parent then
					damageSegment(player, neighbor, nIdx, 99, neighbor.Body.Position, false, true, false)
				end
			end
		end

		collapseTowerSegments()
		broadcastModeState()
		checkWaveOrTrialProgress(player)
	else
		updateSegmentVisual(entry)
		local origColor = entry.Body.Color
		entry.Body.Color = if isBullseye then Color3.fromRGB(235, 198, 72) else Color3.fromRGB(190, 200, 218)
		task.delay(0.11, function()
			if entry.Body.Parent and not entry.Destroyed then
				entry.Body.Color = origColor
				updateSegmentVisual(entry)
			end
		end)

		if isStrongDart then
			spawnBurstEffect(hitPos, Color3.fromRGB(245, 184, 48), Color3.fromRGB(225, 68, 44), 24, NumberRange.new(8, 22), 0.58)
		else
			spawnBurstEffect(
				hitPos,
				if isBullseye then Color3.fromRGB(245, 202, 58) else Color3.fromRGB(180, 212, 238),
				Color3.fromRGB(240, 240, 245),
				12,
				NumberRange.new(6, 15),
				0.42
			)
		end

		local chipScore = (if isBullseye then 15 else 5) * comboMult
		if currentMode == "ScoreTrial" then
			trialScore += chipScore
		end

		gameEventRemote:FireClient(player, "HitFeedback", {
			Kind = if isBullseye then "Bullseye" else "Hit",
			Position = hitPos,
			Points = chipScore,
			DamageDealt = finalDamage,
			IsStrong = isStrongDart,
			Combo = if p then p.Combo else 1,
			IsCrit = isBullseye,
			Coins = if p then p.Coins else 0,
		})
		broadcastModeState()
	end
end

local function damageBoss(player: Player, hitPos: Vector3, baseDamage: number, isStrongDart: boolean)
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
		if isStrongDart then Color3.fromRGB(245, 186, 48) else Color3.fromRGB(225, 68, 128),
		Color3.fromRGB(245, 235, 210),
		if isStrongDart then 28 else 16,
		NumberRange.new(8, 22),
		0.55
	)

	gameEventRemote:FireClient(player, "HitFeedback", {
		Kind = if isBullseye then "Bullseye" else "Hit",
		Position = hitPos,
		Points = dmg * 10,
		DamageDealt = dmg,
		IsStrong = isStrongDart,
		Combo = if p then p.Combo else 1,
		IsCrit = isBullseye,
		Coins = if p then p.Coins else 0,
	})

	broadcastModeState()
	checkWaveOrTrialProgress(player)
end

local function spawnSingleDart(player: Player, origin: Vector3, velocity: Vector3, dartType: Config.DartTypeId)
	local spec = Config.DART_TYPES[dartType]
	local dartModel = createDartVisual(origin, velocity, dartType)
	local maxBounces = if dartType == "Ricochet" then 2 else 1
	local piercesLeft = if dartType == "Piercing" or dartType == "Bow" then 1 else 0

	table.insert(activeDarts, {
		Owner = player,
		DartType = dartType,
		Damage = spec.Damage,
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

-- Безопасная серверная покупка и экипировка дротиков (в т.ч. Сильный дротик за 100 монет)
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
	elseif dartId == "Bow" then
		-- Лук нельзя купить за монеты — только за 10 квестов Босса Енота
		gameEventRemote:FireClient(player, "ShopResult", {
			Success = false,
			DartId = dartId,
			Message = "Пройди 10 квестов Босса Енота!",
		})
	else
		if p.Coins >= spec.Price then
			p.Coins -= spec.Price
			p.UnlockedDarts[dartId] = true
			p.EquippedDart = dartId
			syncProfileToClient(player)
			gameEventRemote:FireClient(player, "ShopResult", {
				Success = true,
				DartId = dartId,
				Message = "Куплен и добавлен в инвентарь: " .. spec.Name,
			})
			task.spawn(savePlayerProfile, player)
		else
			gameEventRemote:FireClient(player, "ShopResult", {
				Success = false,
				DartId = dartId,
				Message = string.format("Нужно %d монет!", spec.Price),
			})
		end
	end
end)

-- Квесты Босса Енота: взять квест ("Accept") или забрать награду ("Claim")
questActionRemote.OnServerEvent:Connect(function(player: Player, rawAction: unknown)
	if typeof(rawAction) ~= "string" then
		return
	end
	local p = profiles[player]
	if not p then
		return
	end

	if rawAction == "Accept" then
		if p.QuestIndex <= #Config.QUESTS and not p.QuestActive then
			p.QuestActive = true
			p.QuestProgress = 0
			syncProfileToClient(player)
			task.spawn(savePlayerProfile, player)
		end
	elseif rawAction == "Claim" then
		if p.QuestIndex <= #Config.QUESTS and p.QuestActive then
			local quest = Config.QUESTS[p.QuestIndex]
			if quest and p.QuestProgress >= quest.Target then
				addCoins(player, quest.RewardCoins)
				local completedId = quest.Id
				p.QuestIndex += 1
				p.QuestActive = false
				p.QuestProgress = 0

				-- После 10-го квеста Босс Енот выдаёт Лук в инвентарь!
				if p.QuestIndex > #Config.QUESTS then
					p.UnlockedDarts.Bow = true
					p.EquippedDart = "Bow"
					syncProfileToClient(player)
					gameEventRemote:FireClient(player, "BowUnlocked", {
						Quote = Config.RACCOON_FINAL_QUOTE,
						RewardCoins = quest.RewardCoins,
					})
				else
					syncProfileToClient(player)
					gameEventRemote:FireClient(player, "QuestClaimed", {
						CompletedId = completedId,
						RewardCoins = quest.RewardCoins,
						NextQuestIndex = p.QuestIndex,
					})
				end
				task.spawn(savePlayerProfile, player)
			end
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

buildArena()
for _, player in ipairs(Players:GetPlayers()) do
	setupPlayer(player)
end

local gearAngle = 0
local elapsedGlobal = 0

RunService.Heartbeat:Connect(function(dt: number)
	elapsedGlobal += dt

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

	if currentMode == "BossTrial" and bossModel and bossModel.Parent then
		local bossY = 11.5 + math.sin(elapsedGlobal * 1.4) * 2.2
		bossModel:PivotTo(CFrame.new(Config.TOWER_X, bossY, Config.PLAY_PLANE_Z) * CFrame.Angles(0, math.rad(90), 0))
	end

	for i = #floorCoins, 1, -1 do
		local coin = floorCoins[i]
		if not coin.Parent then
			table.remove(floorCoins, i)
		else
			local baseY = (coin:GetAttribute("BaseY") :: number?) or 1.55
			local phase = (coin:GetAttribute("Phase") :: number?) or 0
			local bobY = baseY + math.sin(elapsedGlobal * 3.0 + phase) * 0.28
			coin.CFrame = CFrame.new(coin.Position.X, bobY, Config.PLAY_PLANE_Z)
				* CFrame.Angles(0, elapsedGlobal * 2.2 + phase, 0)
		end
	end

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
		local isStrong = dart.DartType == "Strong" or dart.DartType == "Bow"

		if dart.DartType == "Ricochet" and dart.Bounces < dart.MaxBounces then
			if nextPos.Y >= Config.CEILING_Y - 1.5 and currentVel.Y > 0 then
				dart.Origin = Vector3.new(nextPos.X, Config.CEILING_Y - 1.6, Config.PLAY_PLANE_Z)
				dart.Velocity = Vector3.new(currentVel.X, -math.abs(currentVel.Y) * 0.8, 0)
				dart.Elapsed = 0
				dart.Bounces += 1
				dart.LastPos = dart.Origin
				spawnBurstEffect(dart.Origin, Color3.fromRGB(245, 204, 62), Color3.fromRGB(255, 240, 200), 12, NumberRange.new(6, 14), 0.38)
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
				recordQuestProgress(dart.Owner, "Coins", 1, false)
				if currentMode == "ScoreTrial" then
					trialScore += reward
				end
				spawnBurstEffect(hit.Position, Color3.fromRGB(245, 202, 54), Color3.fromRGB(255, 242, 195), 14, NumberRange.new(6, 14), 0.44)
				local p = profiles[dart.Owner]
				gameEventRemote:FireClient(dart.Owner, "HitFeedback", {
					Kind = "Coin",
					Position = hit.Position,
					Points = reward,
					Coins = if p then p.Coins else 0,
				})
				hitPart:Destroy()
				dart.Model:PivotTo(CFrame.lookAt(nextPos, nextPos + currentVel) * CFrame.Angles(0, math.rad(90), 0))
				dart.LastPos = nextPos
			elseif hitPart:GetAttribute("IsGear") then
				spawnBurstEffect(hit.Position, Color3.fromRGB(245, 202, 54), Color3.fromRGB(240, 126, 36), 22, NumberRange.new(10, 22), 0.5)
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
						dart.Model:PivotTo(CFrame.lookAt(dart.Origin, dart.Origin + dart.Velocity) * CFrame.Angles(0, math.rad(90), 0))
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
				local dmg = if dart.DartType == "Explosive" then 3 elseif dart.DartType == "Piercing" then 2 else dart.Damage
				damageBoss(dart.Owner, hit.Position, dmg, isStrong)
				dart.Model:Destroy()
				table.remove(activeDarts, i)
			else
				local segEntry, segIdx = findSegmentEntry(hitPart)
				if segEntry and segIdx then
					if dart.HitModels[segEntry.Model] then
						dart.Model:PivotTo(CFrame.lookAt(nextPos, nextPos + currentVel) * CFrame.Angles(0, math.rad(90), 0))
						dart.LastPos = nextPos
						continue
					end
					dart.HitModels[segEntry.Model] = true
					dart.HasHitTarget = true

					local p = profiles[dart.Owner]
					setCombo(dart.Owner, (if p then p.Combo else 0) + 1)

					local isBullseye = math.abs(hit.Position.Y - segEntry.Body.Position.Y) <= Config.BULLSEYE_RADIUS
					damageSegment(dart.Owner, segEntry, segIdx, dart.Damage, hit.Position, isBullseye, false, isStrong)

					if dart.DartType == "Explosive" then
						spawnBurstEffect(hit.Position, Color3.fromRGB(232, 74, 48), Color3.fromRGB(245, 196, 58), 28, NumberRange.new(10, 24), 0.7)
						for _, off in ipairs({ -1, 1 }) do
							local nEntry = towerSegments[segIdx + off]
							if nEntry and not nEntry.Destroyed and nEntry.Body.Parent then
								damageSegment(dart.Owner, nEntry, segIdx + off, 1, nEntry.Body.Position, false, true, false)
							end
						end
					end

					if dart.PiercesLeft > 0 then
						dart.PiercesLeft -= 1
						dart.Model:PivotTo(CFrame.lookAt(nextPos, nextPos + currentVel) * CFrame.Angles(0, math.rad(90), 0))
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
						spawnBurstEffect(dart.Origin, Color3.fromRGB(245, 204, 62), Color3.fromRGB(255, 240, 200), 12, NumberRange.new(6, 14), 0.38)
					else
						if not dart.HasHitTarget then
							setCombo(dart.Owner, 0)
						end
						dart.Model:PivotTo(CFrame.lookAt(hit.Position, hit.Position + currentVel) * CFrame.Angles(0, math.rad(90), 0))
						Debris:AddItem(dart.Model, 0.4)
						table.remove(activeDarts, i)
					end
				else
					dart.Model:PivotTo(CFrame.lookAt(nextPos, nextPos + currentVel) * CFrame.Angles(0, math.rad(90), 0))
					dart.LastPos = nextPos
				end
			end
		else
			if currentVel.Magnitude > 0.1 then
				dart.Model:PivotTo(CFrame.lookAt(nextPos, nextPos + currentVel) * CFrame.Angles(0, math.rad(90), 0))
			end
			dart.LastPos = nextPos
		end
	end

	if hadDarts and #activeDarts == 0 then
		checkTrialFailure()
	end
end)
