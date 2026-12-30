--!strict
--[[
	DartAlleyServer (Script)
	Путь в Roblox Studio: ServerScriptService/DartAlleyServer

	Серверная логика прототипа "Dart Alley" (улучшенный визуал):
	1. Убирает стандартный Baseplate и строит уютную 2.5D-арену из деревянных досок
	   с балками, настенными лампами, тёплым освещением и эффектами Bloom/ColorCorrection.
	2. Генерирует стилизованную шестерёнку (бронза + сталь + неоновый сердечник),
	   круглые золотые монеты на полу и башню из цветных блоков с HP-полосками.
	3. Симулирует параболический полёт объёмного 3D-дротика через swept Raycast.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Lighting = game:GetService("Lighting")
local Debris = game:GetService("Debris")

local Config = require(ReplicatedStorage:WaitForChild("DartAlleyConfig"))

-- Создаём папку для RemoteEvent'ов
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
local resetRoundRemote = getOrCreateRemote("ResetRound")
local feedbackRemote = getOrCreateRemote("FeedbackEvent")

-- Контейнеры арены в Workspace
local arenaFolder: Folder
local gearModel: Model
local gearPivot: BasePart
local towerFolder: Folder
local coinsFolder: Folder
local projectilesFolder: Folder

type ActiveDart = {
	Owner: Player,
	Model: Model,
	Origin: Vector3,
	Velocity: Vector3,
	Elapsed: number,
	TotalElapsed: number,
	Bounces: number,
	LastPos: Vector3,
}

local activeDarts: { ActiveDart } = {}
local lastThrowTime: { [Player]: number } = {}
local lastResetTime: { [Player]: number } = {}
local floorCoins: { BasePart } = {}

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
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	if props.Shape then
		part.Shape = props.Shape
	end
	part.Parent = props.Parent
	return part
end

-- Настраивает тёплое аркадное освещение и постобработку
local function setupLighting()
	Lighting.ClockTime = 15.5
	Lighting.Brightness = 1.85
	Lighting.Ambient = Color3.fromRGB(76, 58, 44)
	Lighting.OutdoorAmbient = Color3.fromRGB(88, 70, 52)
	Lighting.GlobalShadows = true
	Lighting.FogEnd = 10000

	local bloom = Lighting:FindFirstChild("DartAlleyBloom") :: BloomEffect?
	if not bloom then
		bloom = Instance.new("BloomEffect")
		bloom.Name = "DartAlleyBloom"
		bloom.Parent = Lighting
	end
	bloom.Intensity = 0.22
	bloom.Size = 18
	bloom.Threshold = 1.55

	local cc = Lighting:FindFirstChild("DartAlleyColorCorrection") :: ColorCorrectionEffect?
	if not cc then
		cc = Instance.new("ColorCorrectionEffect")
		cc.Name = "DartAlleyColorCorrection"
		cc.Parent = Lighting
	end
	cc.Brightness = 0.01
	cc.Contrast = 0.1
	cc.Saturation = 0.14
	cc.TintColor = Color3.fromRGB(255, 248, 238)
end

-- Создаёт эффект искр или вспышки
local function spawnBurstEffect(position: Vector3, color: Color3, count: number, speedRange: NumberRange)
	local fxPart = Instance.new("Part")
	fxPart.Name = "BurstFX"
	fxPart.Size = Vector3.new(0.4, 0.4, 0.4)
	fxPart.Position = position
	fxPart.Anchored = true
	fxPart.CanCollide = false
	fxPart.Transparency = 1
	fxPart.Parent = projectilesFolder

	local emitter = Instance.new("ParticleEmitter")
	emitter.Color = ColorSequence.new(color, Color3.fromRGB(255, 248, 210))
	emitter.LightEmission = 1
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.6),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Lifetime = NumberRange.new(0.25, 0.58)
	emitter.Speed = speedRange
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Rate = 0
	emitter.Parent = fxPart

	emitter:Emit(count)
	Debris:AddItem(fxPart, 1.0)
end

-- Обновляет бейдж и полоску HP на сегменте башни
local function updateSegmentLabel(segment: BasePart)
	local billboard = segment:FindFirstChild("SegmentInfo") :: BillboardGui?
	if not billboard then
		return
	end
	local container = billboard:FindFirstChild("Card") :: Frame?
	if not container then
		return
	end
	local label = container:FindFirstChild("Label") :: TextLabel?
	local barFill = container:FindFirstChild("BarBg") and container.BarBg:FindFirstChild("BarFill") :: Frame?

	local hp = (segment:GetAttribute("HP") :: number?) or 1
	local maxHp = math.max(1, (segment:GetAttribute("MaxHP") :: number?) or 1)
	local reward = (segment:GetAttribute("Reward") :: number?) or 10

	if label then
		label.Text = string.format("+%d", reward)
	end
	if barFill then
		barFill.Size = UDim2.fromScale(math.clamp(hp / maxHp, 0, 1), 1)
	end
end

-- Генерация башни из разноцветных сегментов справа
local function buildTower()
	towerFolder:ClearAllChildren()

	-- Деревянно-металлический пьедестал под башней
	makePart({
		Name = "TowerPedestal",
		Size = Vector3.new(Config.TOWER_WIDTH + 2.4, 1.2, Config.TOWER_DEPTH + 2.4),
		CFrame = CFrame.new(Config.TOWER_X, Config.FLOOR_Y + 0.6, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(78, 52, 34),
		Material = Enum.Material.WoodPlanks,
		Parent = towerFolder,
	})
	makePart({
		Name = "TowerPedestalRim",
		Size = Vector3.new(Config.TOWER_WIDTH + 2.6, 0.28, Config.TOWER_DEPTH + 2.6),
		CFrame = CFrame.new(Config.TOWER_X, Config.FLOOR_Y + 1.15, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(230, 178, 62),
		Material = Enum.Material.Metal,
		CanCollide = false,
		Parent = towerFolder,
	})

	local currentY = Config.FLOOR_Y + 1.3
	for index, spec in ipairs(Config.TOWER_SEGMENTS) do
		local centerY = currentY + spec.Height * 0.5
		local seg = makePart({
			Name = string.format("Segment_%d_%s", index, spec.Name),
			Size = Vector3.new(Config.TOWER_WIDTH, spec.Height - 0.16, Config.TOWER_DEPTH),
			CFrame = CFrame.new(Config.TOWER_X, centerY, Config.PLAY_PLANE_Z),
			Color = spec.Color,
			Material = Enum.Material.SmoothPlastic,
			Parent = towerFolder,
		})

		-- Тонкая светящаяся полоска-акцент по центру каждого блока (для сочности)
		local trim = makePart({
			Name = "AccentTrim",
			Size = Vector3.new(Config.TOWER_WIDTH + 0.12, 0.24, Config.TOWER_DEPTH + 0.12),
			CFrame = CFrame.new(Config.TOWER_X, centerY - spec.Height * 0.38, Config.PLAY_PLANE_Z),
			Color = spec.AccentColor,
			Material = Enum.Material.Neon,
			CanCollide = false,
			CastShadow = false,
			Parent = seg,
		})
		trim:SetAttribute("IsTowerTrim", true)

		seg:SetAttribute("IsTowerSegment", true)
		seg:SetAttribute("HP", spec.MaxHp)
		seg:SetAttribute("MaxHP", spec.MaxHp)
		seg:SetAttribute("Reward", spec.Reward)
		seg:SetAttribute("BaseColor", spec.Color)
		seg:SetAttribute("DamagedColor", spec.DamagedColor)

		-- Аккуратная карточка с наградой и полоской прочности
		local billboard = Instance.new("BillboardGui")
		billboard.Name = "SegmentInfo"
		billboard.Size = UDim2.fromOffset(92, 42)
		billboard.StudsOffset = Vector3.new(0, 0.05, Config.TOWER_DEPTH * 0.55)
		billboard.AlwaysOnTop = false
		billboard.Parent = seg

		local card = Instance.new("Frame")
		card.Name = "Card"
		card.Size = UDim2.fromScale(1, 1)
		card.BackgroundColor3 = Color3.fromRGB(24, 18, 14)
		card.BackgroundTransparency = 0.28
		card.Parent = billboard

		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 8)
		corner.Parent = card

		local label = Instance.new("TextLabel")
		label.Name = "Label"
		label.Size = UDim2.new(1, -8, 0.62, 0)
		label.Position = UDim2.fromOffset(4, 2)
		label.BackgroundTransparency = 1
		label.TextColor3 = Color3.fromRGB(255, 232, 118)
		label.TextStrokeTransparency = 0.3
		label.Font = Enum.Font.GothamBlack
		label.TextScaled = true
		label.Parent = card

		local barBg = Instance.new("Frame")
		barBg.Name = "BarBg"
		barBg.Size = UDim2.new(1, -14, 0, 7)
		barBg.Position = UDim2.new(0, 7, 1, -11)
		barBg.BackgroundColor3 = Color3.fromRGB(45, 36, 30)
		barBg.BorderSizePixel = 0
		barBg.Parent = card

		local barBgCorner = Instance.new("UICorner")
		barBgCorner.CornerRadius = UDim.new(1, 0)
		barBgCorner.Parent = barBg

		local barFill = Instance.new("Frame")
		barFill.Name = "BarFill"
		barFill.Size = UDim2.fromScale(1, 1)
		barFill.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		barFill.BorderSizePixel = 0
		barFill.Parent = barBg

		local barFillCorner = Instance.new("UICorner")
		barFillCorner.CornerRadius = UDim.new(1, 0)
		barFillCorner.Parent = barFill

		updateSegmentLabel(seg)
		currentY += spec.Height
	end
end

-- Генерация объёмных круглых золотых монет в зоне пола
local function buildFloorCoins()
	coinsFolder:ClearAllChildren()
	table.clear(floorCoins)

	for i, pos in ipairs(Config.FLOOR_COIN_POSITIONS) do
		local coin = makePart({
			Name = "FloorCoin_" .. tostring(i),
			Size = Vector3.new(0.45, 2.2, 2.2),
			CFrame = CFrame.new(pos) * CFrame.Angles(0, math.rad(90), 0),
			Color = Color3.fromRGB(255, 206, 44),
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
		light.Color = Color3.fromRGB(255, 206, 44)
		light.Brightness = 1.4
		light.Range = 7.5
		light.Parent = coin

		table.insert(floorCoins, coin)
	end
end

-- Генерация красивой крутящейся шестерёнки (бронза + сталь + 8 зубцов + неоновый центр)
local function buildGearObstacle()
	gearModel = Instance.new("Model")
	gearModel.Name = "GearObstacle"
	gearModel.Parent = arenaFolder

	-- Задняя крепёжная ось, уходящая в деревянную стену
	makePart({
		Name = "GearWallAxle",
		Size = Vector3.new(6.8, 1.5, 1.5),
		CFrame = CFrame.new(Config.GEAR_CENTER.X, Config.GEAR_CENTER.Y, -3.5) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(68, 56, 46),
		Material = Enum.Material.Metal,
		Shape = Enum.PartType.Cylinder,
		CanCollide = false,
		Parent = arenaFolder,
	})

	-- Основной диск шестерёнки
	gearPivot = makePart({
		Name = "GearHub",
		Size = Vector3.new(1.9, Config.GEAR_RADIUS * 1.18, Config.GEAR_RADIUS * 1.18),
		CFrame = CFrame.new(Config.GEAR_CENTER) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(116, 124, 138),
		Material = Enum.Material.Metal,
		Shape = Enum.PartType.Cylinder,
		Parent = gearModel,
	})
	gearPivot:SetAttribute("IsGear", true)
	gearModel.PrimaryPart = gearPivot

	-- Бронзовое декоративное кольцо
	local bronzeRing = makePart({
		Name = "GearBronzeRing",
		Size = Vector3.new(2.15, Config.GEAR_RADIUS * 0.78, Config.GEAR_RADIUS * 0.78),
		CFrame = CFrame.new(Config.GEAR_CENTER) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(186, 132, 62),
		Material = Enum.Material.Metal,
		Shape = Enum.PartType.Cylinder,
		Parent = gearModel,
	})
	bronzeRing:SetAttribute("IsGear", true)

	-- Светящийся янтарный сердечник
	local core = makePart({
		Name = "GearCore",
		Size = Vector3.new(2.35, 1.9, 1.9),
		CFrame = CFrame.new(Config.GEAR_CENTER) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(255, 124, 48),
		Material = Enum.Material.Neon,
		Shape = Enum.PartType.Cylinder,
		Parent = gearModel,
	})
	core:SetAttribute("IsGear", true)

	-- 8 стальных зубцов по окружности
	local toothCount = 8
	for i = 1, toothCount do
		local angle = (i - 1) * (math.pi * 2 / toothCount)
		local offset = Vector3.new(math.cos(angle), math.sin(angle), 0) * (Config.GEAR_RADIUS * 0.74)
		local tooth = makePart({
			Name = "GearTooth_" .. tostring(i),
			Size = Vector3.new(2.5, 1.35, 2.0),
			CFrame = CFrame.new(Config.GEAR_CENTER + offset) * CFrame.Angles(0, 0, angle),
			Color = Color3.fromRGB(154, 162, 178),
			Material = Enum.Material.Metal,
			Parent = gearModel,
		})
		tooth:SetAttribute("IsGear", true)
	end
end

-- Строит красивую деревянную стену из досок, балок и настенных фонарей (полностью перекрывает фон)
local function buildWoodenBackdrop(parent: Instance)
	local wallFolder = Instance.new("Folder")
	wallFolder.Name = "WoodenBackdrop"
	wallFolder.Parent = parent

	-- Палитра тёплых оттенков деревянных досок
	local plankColors = {
		Color3.fromRGB(134, 90, 56),
		Color3.fromRGB(118, 78, 48),
		Color3.fromRGB(144, 98, 62),
		Color3.fromRGB(108, 70, 42),
		Color3.fromRGB(128, 84, 52),
	}

	-- Горизонтальные деревянные доски (от Y = -10 до Y = 46, ширина 130 студов — закрывают весь экран!)
	local plankHeight = 2.8
	local wallZ = -7.2
	local row = 0
	for y = -8, 44, plankHeight do
		row += 1
		local color = plankColors[((row - 1) % #plankColors) + 1]
		local zJitter = if (row % 2 == 0) then 0.08 else -0.06
		makePart({
			Name = "WoodPlank_" .. tostring(row),
			Size = Vector3.new(132, plankHeight - 0.1, 1.4),
			CFrame = CFrame.new(0, y, wallZ + zJitter),
			Color = color,
			Material = Enum.Material.WoodPlanks,
			CanCollide = false,
			CastShadow = false,
			Parent = wallFolder,
		})
	end

	-- Тёмная подложка позади стыков досок, чтобы между досками была глубина
	makePart({
		Name = "WallBacking",
		Size = Vector3.new(134, 62, 1),
		CFrame = CFrame.new(0, 18, wallZ - 0.9),
		Color = Color3.fromRGB(48, 30, 18),
		Material = Enum.Material.Wood,
		CanCollide = false,
		CastShadow = false,
		Parent = wallFolder,
	})

	-- Вертикальные деревянные балки-стойки для объёма
	for idx, xPos in ipairs({ -34, -14, 6, 30 }) do
		makePart({
			Name = "WoodBeam_" .. tostring(idx),
			Size = Vector3.new(2.2, 58, 1.8),
			CFrame = CFrame.new(xPos, 18, wallZ + 0.9),
			Color = Color3.fromRGB(82, 52, 30),
			Material = Enum.Material.Wood,
			CanCollide = false,
			Parent = wallFolder,
		})
	end

	-- Нижний деревянный плинтус и верхняя поперечная балка
	makePart({
		Name = "BaseboardBeam",
		Size = Vector3.new(132, 2.2, 2.2),
		CFrame = CFrame.new(0, 0.8, wallZ + 1.0),
		Color = Color3.fromRGB(74, 46, 26),
		Material = Enum.Material.Wood,
		CanCollide = false,
		Parent = wallFolder,
	})
	makePart({
		Name = "TopCrossBeam",
		Size = Vector3.new(132, 2.8, 2.6),
		CFrame = CFrame.new(0, 25.5, wallZ + 1.1),
		Color = Color3.fromRGB(74, 46, 26),
		Material = Enum.Material.Wood,
		CanCollide = false,
		Parent = wallFolder,
	})

	-- Тёплые настенные фонари-лампы вдоль деревянной стены
	for idx, xPos in ipairs({ -24, -4, 18 }) do
		local fixture = makePart({
			Name = "WallLampMount_" .. tostring(idx),
			Size = Vector3.new(1.4, 1.8, 1.2),
			CFrame = CFrame.new(xPos, 21.8, wallZ + 1.3),
			Color = Color3.fromRGB(58, 48, 42),
			Material = Enum.Material.Metal,
			CanCollide = false,
			Parent = wallFolder,
		})
		local bulb = makePart({
			Name = "WallLampBulb_" .. tostring(idx),
			Size = Vector3.new(1.5, 1.5, 1.5),
			CFrame = CFrame.new(xPos, 20.8, wallZ + 1.8),
			Color = Color3.fromRGB(255, 224, 145),
			Material = Enum.Material.Neon,
			Shape = Enum.PartType.Ball,
			CanCollide = false,
			CastShadow = false,
			Parent = fixture,
		})
		local lampLight = Instance.new("PointLight")
		lampLight.Color = Color3.fromRGB(255, 216, 140)
		lampLight.Brightness = 1.8
		lampLight.Range = 28
		lampLight.Parent = bulb
	end
end

-- Полная сборка обновлённой 2.5D-арены "Dart Alley"
local function buildArena()
	setupLighting()

	local old = workspace:FindFirstChild("DartAlleyArena")
	if old then
		old:Destroy()
	end

	-- Полностью убираем некрасивый стандартный Baseplate!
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

	-- Скрываем стандартный SpawnLocation
	local defaultSpawn = workspace:FindFirstChild("SpawnLocation")
	if defaultSpawn and defaultSpawn:IsA("SpawnLocation") then
		defaultSpawn.Enabled = false
		defaultSpawn.Transparency = 1
		defaultSpawn.CanCollide = false
	end

	arenaFolder = Instance.new("Folder")
	arenaFolder.Name = "DartAlleyArena"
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

	-- Деревянная стена из досок на заднем плане
	buildWoodenBackdrop(arenaFolder)

	-- Деревянный пол-аллея (широкий, чтобы закрывал весь низ кадра)
	makePart({
		Name = "AlleyFloor",
		Size = Vector3.new(132, 4, 24),
		CFrame = CFrame.new(0, Config.FLOOR_Y - 2, 2),
		Color = Color3.fromRGB(92, 60, 38),
		Material = Enum.Material.WoodPlanks,
		Parent = arenaFolder,
	})

	-- Передняя деревянная кромка пола
	makePart({
		Name = "FloorFrontTrim",
		Size = Vector3.new(132, 0.5, 0.9),
		CFrame = CFrame.new(0, Config.FLOOR_Y + 0.1, 6.2),
		Color = Color3.fromRGB(64, 40, 24),
		Material = Enum.Material.Wood,
		CanCollide = false,
		Parent = arenaFolder,
	})

	-- Светящаяся золотисто-фиолетовая дорожка-зона под монетами
	makePart({
		Name = "CoinZoneFrame",
		Size = Vector3.new(25.2, 0.24, 6.4),
		CFrame = CFrame.new(-1, Config.FLOOR_Y + 0.12, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(66, 44, 30),
		Material = Enum.Material.Wood,
		CanCollide = false,
		Parent = arenaFolder,
	})
	makePart({
		Name = "CoinZonePad",
		Size = Vector3.new(24, 0.18, 5.2),
		CFrame = CFrame.new(-1, Config.FLOOR_Y + 0.2, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(132, 74, 245),
		Material = Enum.Material.Neon,
		CanCollide = false,
		CastShadow = false,
		Parent = arenaFolder,
	})

	-- Стильная платформа игрока слева (дерево + золотая кромка + неоновая линия броска)
	makePart({
		Name = "PlayerPlatform",
		Size = Vector3.new(7.4, 1.1, 7.4),
		CFrame = CFrame.new(Config.PLAYER_STAND_POS.X, Config.FLOOR_Y + 0.55, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(88, 56, 36),
		Material = Enum.Material.WoodPlanks,
		Parent = arenaFolder,
	})
	makePart({
		Name = "PlayerPlatformRim",
		Size = Vector3.new(7.6, 0.24, 7.6),
		CFrame = CFrame.new(Config.PLAYER_STAND_POS.X, Config.FLOOR_Y + 1.05, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(238, 186, 66),
		Material = Enum.Material.Metal,
		CanCollide = false,
		Parent = arenaFolder,
	})
	makePart({
		Name = "ThrowLineGlow",
		Size = Vector3.new(0.28, 0.28, 6.6),
		CFrame = CFrame.new(Config.PLAYER_STAND_POS.X + 3.55, Config.FLOOR_Y + 1.12, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(195, 78, 255),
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
	buildTower()
	buildFloorCoins()
end

-- Начисляет монеты игроку
local function addCoins(player: Player, amount: number)
	local current = (player:GetAttribute("Coins") :: number?) or 0
	local updated = current + amount
	player:SetAttribute("Coins", updated)

	local leaderstats = player:FindFirstChild("leaderstats")
	if leaderstats then
		local coinsValue = leaderstats:FindFirstChild("Coins")
		if coinsValue and coinsValue:IsA("IntValue") then
			coinsValue.Value = updated
		end
	end
end

-- Позиционируем персонажа на платформе слева лицом к башне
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
	if player:GetAttribute("Coins") == nil then
		player:SetAttribute("Coins", 0)
	end
	if not player:FindFirstChild("leaderstats") then
		local leaderstats = Instance.new("Folder")
		leaderstats.Name = "leaderstats"
		leaderstats.Parent = player

		local coinsValue = Instance.new("IntValue")
		coinsValue.Name = "Coins"
		coinsValue.Value = (player:GetAttribute("Coins") :: number?) or 0
		coinsValue.Parent = leaderstats
	end
	player.CharacterAdded:Connect(positionCharacter)
	if player.Character then
		positionCharacter(player.Character)
	end
end

Players.PlayerAdded:Connect(setupPlayer)
for _, player in ipairs(Players:GetPlayers()) do
	setupPlayer(player)
end

-- Создаёт объёмный стильный 3D-дротик (наконечник + корпус + оперение + шлейф)
local function createDartVisual(origin: Vector3, velocity: Vector3): Model
	local dartModel = Instance.new("Model")
	dartModel.Name = "DartProjectile"

	local baseCF = CFrame.lookAt(origin, origin + velocity)

	-- Основной корпус
	local body = Instance.new("Part")
	body.Name = "Body"
	body.Size = Vector3.new(0.32, 0.32, 1.8)
	body.Color = Color3.fromRGB(230, 188, 72)
	body.Material = Enum.Material.Metal
	body.Anchored = true
	body.CanCollide = false
	body.CFrame = baseCF
	body.Parent = dartModel
	dartModel.PrimaryPart = body

	-- Стальной наконечник спереди (-Z в локальных координатах lookAt)
	local tip = Instance.new("Part")
	tip.Name = "Tip"
	tip.Size = Vector3.new(0.18, 0.18, 0.65)
	tip.Color = Color3.fromRGB(220, 228, 240)
	tip.Material = Enum.Material.Metal
	tip.Anchored = true
	tip.CanCollide = false
	tip.CFrame = baseCF * CFrame.new(0, 0, -1.15)
	tip.Parent = dartModel

	-- Неоновое фиолетовое оперение сзади (+Z)
	local finV = Instance.new("Part")
	finV.Name = "FinVertical"
	finV.Size = Vector3.new(0.08, 0.85, 0.65)
	finV.Color = Color3.fromRGB(198, 78, 255)
	finV.Material = Enum.Material.Neon
	finV.Anchored = true
	finV.CanCollide = false
	finV.CFrame = baseCF * CFrame.new(0, 0, 0.85)
	finV.Parent = dartModel

	local finH = Instance.new("Part")
	finH.Name = "FinHorizontal"
	finH.Size = Vector3.new(0.85, 0.08, 0.65)
	finH.Color = Color3.fromRGB(198, 78, 255)
	finH.Material = Enum.Material.Neon
	finH.Anchored = true
	finH.CanCollide = false
	finH.CFrame = baseCF * CFrame.new(0, 0, 0.85)
	finH.Parent = dartModel

	-- Светящийся шлейф
	local a0 = Instance.new("Attachment")
	a0.Position = Vector3.new(0, 0.18, 1.05)
	a0.Parent = body

	local a1 = Instance.new("Attachment")
	a1.Position = Vector3.new(0, -0.18, 1.05)
	a1.Parent = body

	local trail = Instance.new("Trail")
	trail.Attachment0 = a0
	trail.Attachment1 = a1
	trail.Lifetime = 0.3
	trail.Color = ColorSequence.new(Color3.fromRGB(205, 85, 255), Color3.fromRGB(255, 215, 90))
	trail.Transparency = NumberSequence.new(0.1, 1)
	trail.LightEmission = 1
	trail.Parent = body

	dartModel.Parent = projectilesFolder
	return dartModel
end

-- Обработка попадания в сегмент башни
local function handleTowerHit(player: Player, segment: BasePart, hitPos: Vector3)
	local hp = (segment:GetAttribute("HP") :: number?) or 1
	local reward = (segment:GetAttribute("Reward") :: number?) or 10
	local baseColor = (segment:GetAttribute("BaseColor") :: Color3?) or segment.Color
	local damagedColor = (segment:GetAttribute("DamagedColor") :: Color3?) or baseColor

	hp -= 1
	segment:SetAttribute("HP", hp)

	if hp <= 0 then
		addCoins(player, reward)
		spawnBurstEffect(hitPos, baseColor, 28, NumberRange.new(10, 26))
		feedbackRemote:FireClient(player, "SegmentDestroyed", reward)
		segment:Destroy()
	else
		updateSegmentLabel(segment)
		spawnBurstEffect(hitPos, Color3.fromRGB(255, 250, 220), 12, NumberRange.new(6, 15))
		segment.Material = Enum.Material.Neon
		segment.Color = Color3.fromRGB(255, 255, 255)
		task.delay(0.12, function()
			if segment.Parent then
				segment.Material = Enum.Material.SmoothPlastic
				segment.Color = damagedColor
			end
		end)
		feedbackRemote:FireClient(player, "SegmentHit", hp)
	end
end

-- Приём запроса на бросок от клиента (Server Authority)
throwDartRemote.OnServerEvent:Connect(function(player: Player, rawVelocity: unknown)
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

	local origin = Config.PLAYER_STAND_POS + Config.THROW_ORIGIN_OFFSET
	local character = player.Character
	if character then
		local hrp = character:FindFirstChild("HumanoidRootPart")
		if hrp and hrp:IsA("BasePart") then
			origin = Vector3.new(hrp.Position.X, hrp.Position.Y, Config.PLAY_PLANE_Z) + Config.THROW_ORIGIN_OFFSET
		end
	end

	local velocity = Config.ClampLaunchVelocity(vec)
	local dartModel = createDartVisual(origin, velocity)

	table.insert(activeDarts, {
		Owner = player,
		Model = dartModel,
		Origin = origin,
		Velocity = velocity,
		Elapsed = 0,
		TotalElapsed = 0,
		Bounces = 0,
		LastPos = origin,
	})
end)

-- Сброс башни и монет
resetRoundRemote.OnServerEvent:Connect(function(player: Player)
	local now = os.clock()
	if lastResetTime[player] and (now - lastResetTime[player]) < 0.5 then
		return
	end
	lastResetTime[player] = now

	for _, dart in ipairs(activeDarts) do
		if dart.Model.Parent then
			dart.Model:Destroy()
		end
	end
	table.clear(activeDarts)

	buildTower()
	buildFloorCoins()
	feedbackRemote:FireClient(player, "RoundReset", 0)
end)

-- Главный цикл симуляции
local gearAngle = 0
local elapsedGlobal = 0

buildArena()

RunService.Heartbeat:Connect(function(dt: number)
	elapsedGlobal += dt

	-- 1. Вращение шестерёнки вокруг оси Z
	gearAngle += Config.GEAR_ROTATION_SPEED * dt
	if gearModel and gearPivot and gearPivot.Parent then
		local hubCF = CFrame.new(Config.GEAR_CENTER) * CFrame.Angles(0, 0, gearAngle)
		gearModel:PivotTo(hubCF * CFrame.Angles(0, math.rad(90), 0))
	end

	-- 2. Парение и вращение круглых золотых монет
	for i = #floorCoins, 1, -1 do
		local coin = floorCoins[i]
		if not coin.Parent then
			table.remove(floorCoins, i)
		else
			local baseY = (coin:GetAttribute("BaseY") :: number?) or 1.65
			local phase = (coin:GetAttribute("Phase") :: number?) or 0
			local bobY = baseY + math.sin(elapsedGlobal * 3.2 + phase) * 0.35
			coin.CFrame = CFrame.new(coin.Position.X, bobY, Config.PLAY_PLANE_Z)
				* CFrame.Angles(0, elapsedGlobal * 2.4 + phase, 0)
		end
	end

	-- 3. Симуляция дротиков через swept Raycast
	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Include
	rayParams.FilterDescendantsInstances = { arenaFolder }

	for i = #activeDarts, 1, -1 do
		local dart = activeDarts[i]
		dart.Elapsed += dt
		dart.TotalElapsed += dt

		if dart.TotalElapsed >= Config.MAX_FLIGHT_TIME or not dart.Model.Parent then
			if dart.Model.Parent then
				dart.Model:Destroy()
			end
			table.remove(activeDarts, i)
			continue
		end

		local nextPos = Config.SampleTrajectory(dart.Origin, dart.Velocity, dart.Elapsed)
		local delta = nextPos - dart.LastPos
		local currentVel = dart.Velocity + Vector3.new(0, -Config.GRAVITY * dart.Elapsed, 0)

		local hit = workspace:Raycast(dart.LastPos, delta, rayParams)
		if hit and hit.Instance then
			local hitPart = hit.Instance

			if hitPart:GetAttribute("IsFloorCoin") then
				local reward = (hitPart:GetAttribute("Reward") :: number?) or Config.FLOOR_COIN_REWARD
				addCoins(dart.Owner, reward)
				spawnBurstEffect(hit.Position, Color3.fromRGB(255, 214, 51), 18, NumberRange.new(6, 16))
				feedbackRemote:FireClient(dart.Owner, "CoinCollected", reward)
				hitPart:Destroy()
				dart.Model:PivotTo(CFrame.lookAt(nextPos, nextPos + currentVel))
				dart.LastPos = nextPos
			elseif hitPart:GetAttribute("IsGear") then
				spawnBurstEffect(hit.Position, Color3.fromRGB(255, 165, 40), 24, NumberRange.new(10, 22))
				feedbackRemote:FireClient(dart.Owner, "GearHit", 0)

				if dart.Bounces < Config.MAX_BOUNCES then
					local normal = Vector3.new(hit.Normal.X, hit.Normal.Y, 0)
					if normal.Magnitude < 0.01 then
						normal = Vector3.new(-1, 0.5, 0).Unit
					else
						normal = normal.Unit
					end
					local reflected = (currentVel - 2 * currentVel:Dot(normal) * normal) * Config.GEAR_BOUNCE_RESTITUTION
					dart.Origin = hit.Position + normal * 0.45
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
			elseif hitPart:GetAttribute("IsTowerSegment") or hitPart:GetAttribute("IsTowerTrim") then
				local targetSeg = if hitPart:GetAttribute("IsTowerTrim") and hitPart.Parent and hitPart.Parent:IsA("BasePart")
					then hitPart.Parent
					else hitPart
				handleTowerHit(dart.Owner, targetSeg, hit.Position)
				dart.Model:Destroy()
				table.remove(activeDarts, i)
			elseif hitPart.Name == "AlleyFloor" or hitPart.Name == "TowerPedestal" or hitPart.Name == "PlayerPlatform" then
				dart.Model:PivotTo(CFrame.lookAt(hit.Position, hit.Position + currentVel))
				Debris:AddItem(dart.Model, 0.45)
				table.remove(activeDarts, i)
			else
				dart.Model:PivotTo(CFrame.lookAt(nextPos, nextPos + currentVel))
				dart.LastPos = nextPos
			end
		else
			if currentVel.Magnitude > 0.1 then
				dart.Model:PivotTo(CFrame.lookAt(nextPos, nextPos + currentVel))
			end
			dart.LastPos = nextPos
		end
	end
end)
