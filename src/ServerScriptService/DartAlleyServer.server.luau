--!strict
--[[
	DartAlleyServer (Script)
	Путь в Roblox Studio: ServerScriptService/DartAlleyServer

	Серверная логика прототипа "Dart Alley":
	1. Автоматически генерирует 2.5D-арену (коридор, пол с зоной монет,
	   крутящуюся шестерёнку, башню из разноцветных сегментов, точку спавна).
	2. Вращает шестерёнку и анимирует светящиеся монеты на полу.
	3. Принимает и валидирует броски дротиков (Server Authority),
	   симулирует параболический полёт через swept Raycast.
	4. Обрабатывает отскок с искрами от шестерёнки, урон/разрушение башни,
	   сбор монет и сброс раунда.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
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

-- Таблица активных дротиков и кулдаунов игроков
type ActiveDart = {
	Owner: Player,
	Part: BasePart,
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
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	if props.Shape then
		part.Shape = props.Shape
	end
	part.Parent = props.Parent
	return part
end

-- Создаёт эффект искр (при попадании в шестерёнку) или вспышки (при разрушении блока)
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
	emitter.Color = ColorSequence.new(color, Color3.fromRGB(255, 255, 255))
	emitter.LightEmission = 1
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.55),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Lifetime = NumberRange.new(0.25, 0.55)
	emitter.Speed = speedRange
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Rate = 0
	emitter.Parent = fxPart

	emitter:Emit(count)
	Debris:AddItem(fxPart, 1.0)
end

-- Обновляет текст на сегменте башни (HP и награда)
local function updateSegmentLabel(segment: BasePart)
	local billboard = segment:FindFirstChild("SegmentInfo") :: BillboardGui?
	if not billboard then
		return
	end
	local label = billboard:FindFirstChild("Label") :: TextLabel?
	if not label then
		return
	end
	local hp = (segment:GetAttribute("HP") :: number?) or 1
	local maxHp = (segment:GetAttribute("MaxHP") :: number?) or 1
	local reward = (segment:GetAttribute("Reward") :: number?) or 10
	label.Text = string.format("HP %d/%d\n+%d", hp, maxHp, reward)
end

-- Генерация башни из разноцветных сегментов справа
local function buildTower()
	towerFolder:ClearAllChildren()

	-- Пьедестал под башней
	makePart({
		Name = "TowerPedestal",
		Size = Vector3.new(Config.TOWER_WIDTH + 2, 1.2, Config.TOWER_DEPTH + 2),
		CFrame = CFrame.new(Config.TOWER_X, Config.FLOOR_Y + 0.6, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(52, 56, 72),
		Material = Enum.Material.Metal,
		Parent = towerFolder,
	})

	local currentY = Config.FLOOR_Y + 1.2
	for index, spec in ipairs(Config.TOWER_SEGMENTS) do
		local centerY = currentY + spec.Height * 0.5
		local seg = makePart({
			Name = string.format("Segment_%d_%s", index, spec.Name),
			Size = Vector3.new(Config.TOWER_WIDTH, spec.Height - 0.12, Config.TOWER_DEPTH),
			CFrame = CFrame.new(Config.TOWER_X, centerY, Config.PLAY_PLANE_Z),
			Color = spec.Color,
			Material = Enum.Material.SmoothPlastic,
			Parent = towerFolder,
		})

		seg:SetAttribute("IsTowerSegment", true)
		seg:SetAttribute("HP", spec.MaxHp)
		seg:SetAttribute("MaxHP", spec.MaxHp)
		seg:SetAttribute("Reward", spec.Reward)
		seg:SetAttribute("BaseColor", spec.Color)
		seg:SetAttribute("DamagedColor", spec.DamagedColor)

		-- Понятный индикатор прочности и очков прямо на блоке
		local billboard = Instance.new("BillboardGui")
		billboard.Name = "SegmentInfo"
		billboard.Size = UDim2.fromOffset(90, 44)
		billboard.StudsOffset = Vector3.new(0, 0, Config.TOWER_DEPTH * 0.55)
		billboard.AlwaysOnTop = false
		billboard.Parent = seg

		local label = Instance.new("TextLabel")
		label.Name = "Label"
		label.Size = UDim2.fromScale(1, 1)
		label.BackgroundTransparency = 1
		label.TextColor3 = Color3.fromRGB(255, 255, 255)
		label.TextStrokeTransparency = 0.25
		label.Font = Enum.Font.GothamBold
		label.TextScaled = true
		label.Parent = billboard

		updateSegmentLabel(seg)
		currentY += spec.Height
	end
end

-- Генерация светящихся монет/блоков в зоне пола между игроком и башней
local function buildFloorCoins()
	coinsFolder:ClearAllChildren()
	table.clear(floorCoins)

	for i, pos in ipairs(Config.FLOOR_COIN_POSITIONS) do
		local coin = makePart({
			Name = "FloorCoin_" .. tostring(i),
			Size = Vector3.new(1.8, 1.8, 1.8),
			CFrame = CFrame.new(pos) * CFrame.Angles(0, math.rad(45), math.rad(45)),
			Color = Color3.fromRGB(255, 214, 51),
			Material = Enum.Material.Neon,
			CanCollide = false,
			Parent = coinsFolder,
		})
		coin:SetAttribute("IsFloorCoin", true)
		coin:SetAttribute("Reward", Config.FLOOR_COIN_REWARD)
		coin:SetAttribute("BaseY", pos.Y)
		coin:SetAttribute("Phase", i * 0.9)

		local light = Instance.new("PointLight")
		light.Color = Color3.fromRGB(255, 214, 51)
		light.Brightness = 1.6
		light.Range = 7
		light.Parent = coin

		table.insert(floorCoins, coin)
	end
end

-- Генерация крутящейся шестерёнки (препятствия) в центре коридора
local function buildGearObstacle()
	gearModel = Instance.new("Model")
	gearModel.Name = "GearObstacle"
	gearModel.Parent = arenaFolder

	-- Центральный цилиндр-ось
	gearPivot = makePart({
		Name = "GearHub",
		Size = Vector3.new(2.2, Config.GEAR_RADIUS * 1.15, Config.GEAR_RADIUS * 1.15),
		CFrame = CFrame.new(Config.GEAR_CENTER) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(95, 106, 130),
		Material = Enum.Material.DiamondPlate,
		Shape = Enum.PartType.Cylinder,
		Parent = gearModel,
	})
	gearPivot:SetAttribute("IsGear", true)
	gearModel.PrimaryPart = gearPivot

	-- Неоновый сердечник для наглядности вращения
	local core = makePart({
		Name = "GearCore",
		Size = Vector3.new(2.4, 2.0, 2.0),
		CFrame = CFrame.new(Config.GEAR_CENTER) * CFrame.Angles(0, math.rad(90), 0),
		Color = Color3.fromRGB(255, 95, 65),
		Material = Enum.Material.Neon,
		Shape = Enum.PartType.Cylinder,
		Parent = gearModel,
	})
	core:SetAttribute("IsGear", true)

	-- 6 зубцов шестерёнки вокруг оси Z
	local toothCount = 6
	for i = 1, toothCount do
		local angle = (i - 1) * (math.pi * 2 / toothCount)
		local offset = Vector3.new(math.cos(angle), math.sin(angle), 0) * (Config.GEAR_RADIUS * 0.72)
		local tooth = makePart({
			Name = "GearTooth_" .. tostring(i),
			Size = Vector3.new(2.6, 1.5, 2.4),
			CFrame = CFrame.new(Config.GEAR_CENTER + offset) * CFrame.Angles(0, 0, angle),
			Color = Color3.fromRGB(140, 152, 178),
			Material = Enum.Material.Metal,
			Parent = gearModel,
		})
		tooth:SetAttribute("IsGear", true)
	end
end

-- Полная сборка 2.5D-арены "Dart Alley"
local function buildArena()
	local old = workspace:FindFirstChild("DartAlleyArena")
	if old then
		old:Destroy()
	end

	-- Скрываем стандартный SpawnLocation, чтобы игрок появлялся строго на нашей платформе слева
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

	-- Пол коридора
	makePart({
		Name = "AlleyFloor",
		Size = Vector3.new(66, 2, 14),
		CFrame = CFrame.new(0, Config.FLOOR_Y - 1, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(36, 40, 54),
		Material = Enum.Material.Concrete,
		Parent = arenaFolder,
	})

	-- Светящаяся зона на полу, где лежат монеты
	makePart({
		Name = "CoinZonePad",
		Size = Vector3.new(24, 0.25, 6),
		CFrame = CFrame.new(-1, Config.FLOOR_Y + 0.12, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(70, 55, 130),
		Material = Enum.Material.Neon,
		CanCollide = false,
		Parent = arenaFolder,
	})

	-- Задняя стена 2.5D-коридора
	makePart({
		Name = "BackWall",
		Size = Vector3.new(68, 32, 2),
		CFrame = CFrame.new(0, 15, -7),
		Color = Color3.fromRGB(24, 27, 38),
		Material = Enum.Material.SmoothPlastic,
		Parent = arenaFolder,
	})

	-- Неоновые декоративные полосы на задней стене для ощущения глубины и стиля Dart Alley
	for _, yPos in ipairs({ 5, 13, 21 }) do
		makePart({
			Name = "WallNeonStrip_" .. tostring(yPos),
			Size = Vector3.new(62, 0.3, 0.3),
			CFrame = CFrame.new(0, yPos, -5.85),
			Color = Color3.fromRGB(115, 65, 225),
			Material = Enum.Material.Neon,
			CanCollide = false,
			Parent = arenaFolder,
		})
	end

	-- Платформа и SpawnLocation игрока слева
	makePart({
		Name = "PlayerPlatform",
		Size = Vector3.new(7, 1, 7),
		CFrame = CFrame.new(Config.PLAYER_STAND_POS.X, Config.FLOOR_Y + 0.5, Config.PLAY_PLANE_Z),
		Color = Color3.fromRGB(58, 130, 246),
		Material = Enum.Material.Metal,
		Parent = arenaFolder,
	})

	local spawnLoc = Instance.new("SpawnLocation")
	spawnLoc.Name = "DartAlleySpawn"
	spawnLoc.Size = Vector3.new(4, 0.4, 4)
	spawnLoc.CFrame = CFrame.new(Config.PLAYER_STAND_POS.X, Config.FLOOR_Y + 1.2, Config.PLAY_PLANE_Z)
		* CFrame.Angles(0, -math.rad(90), 0) -- лицом вправо (+X) к башне
	spawnLoc.Anchored = true
	spawnLoc.CanCollide = false
	spawnLoc.Transparency = 1
	spawnLoc.Duration = 0
	spawnLoc.Parent = arenaFolder

	buildGearObstacle()
	buildTower()
	buildFloorCoins()
end

-- Начисляет монеты игроку (атрибут + leaderstats)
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

-- Настраивает позицию персонажа слева и разворачивает его к башне
local function positionCharacter(character: Model)
	local hrp = character:WaitForChild("HumanoidRootPart", 5) :: BasePart?
	local humanoid = character:WaitForChild("Humanoid", 5) :: Humanoid?
	if not hrp or not humanoid then
		return
	end

	-- Фиксируем игрока на линии броска в 2.5D-плоскости, чтобы он не уходил с экрана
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

Players.PlayerAdded:Connect(function(player: Player)
	player:SetAttribute("Coins", 0)

	local leaderstats = Instance.new("Folder")
	leaderstats.Name = "leaderstats"
	leaderstats.Parent = player

	local coinsValue = Instance.new("IntValue")
	coinsValue.Name = "Coins"
	coinsValue.Value = 0
	coinsValue.Parent = leaderstats

	player.CharacterAdded:Connect(positionCharacter)
	if player.Character then
		positionCharacter(player.Character)
	end
end)

-- Обработка для уже вошедших игроков (актуально для Studio Play Solo)
for _, player in ipairs(Players:GetPlayers()) do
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

-- Создаёт визуальный 3D-дротик
local function createDartVisual(origin: Vector3, velocity: Vector3): Part
	local dart = Instance.new("Part")
	dart.Name = "DartProjectile"
	dart.Size = Vector3.new(0.42, 0.42, 2.3)
	dart.Color = Color3.fromRGB(215, 95, 255)
	dart.Material = Enum.Material.Neon
	dart.Anchored = true
	dart.CanCollide = false
	dart.CFrame = CFrame.lookAt(origin, origin + velocity)
	dart.Parent = projectilesFolder

	-- Шлейф полёта
	local a0 = Instance.new("Attachment")
	a0.Position = Vector3.new(0, 0.16, 1.0)
	a0.Parent = dart

	local a1 = Instance.new("Attachment")
	a1.Position = Vector3.new(0, -0.16, 1.0)
	a1.Parent = dart

	local trail = Instance.new("Trail")
	trail.Attachment0 = a0
	trail.Attachment1 = a1
	trail.Lifetime = 0.28
	trail.Color = ColorSequence.new(Color3.fromRGB(190, 75, 255), Color3.fromRGB(95, 200, 255))
	trail.Transparency = NumberSequence.new(0.15, 1)
	trail.LightEmission = 1
	trail.Parent = dart

	return dart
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
		-- Разрушение сегмента и начисление монет
		addCoins(player, reward)
		spawnBurstEffect(hitPos, baseColor, 26, NumberRange.new(10, 24))
		feedbackRemote:FireClient(player, "SegmentDestroyed", reward)
		segment:Destroy()
	else
		-- Подсветка и смена цвета при получении урона
		updateSegmentLabel(segment)
		spawnBurstEffect(hitPos, Color3.fromRGB(255, 255, 255), 10, NumberRange.new(6, 14))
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

-- Приём запроса на бросок от клиента (с серверной валидацией)
throwDartRemote.OnServerEvent:Connect(function(player: Player, rawVelocity: unknown)
	if typeof(rawVelocity) ~= "Vector3" then
		return
	end
	local vec = rawVelocity :: Vector3
	if vec.X ~= vec.X or vec.Y ~= vec.Y or vec.Z ~= vec.Z then
		return -- защита от NaN
	end

	local now = os.clock()
	if lastThrowTime[player] and (now - lastThrowTime[player]) < Config.THROW_COOLDOWN then
		return
	end
	lastThrowTime[player] = now

	-- Вычисляем стартовую точку броска на сервере (игрок не может подменить origin)
	local origin = Config.PLAYER_STAND_POS + Config.THROW_ORIGIN_OFFSET
	local character = player.Character
	if character then
		local hrp = character:FindFirstChild("HumanoidRootPart")
		if hrp and hrp:IsA("BasePart") then
			origin = Vector3.new(hrp.Position.X, hrp.Position.Y, Config.PLAY_PLANE_Z) + Config.THROW_ORIGIN_OFFSET
		end
	end

	local velocity = Config.ClampLaunchVelocity(vec)
	local dartPart = createDartVisual(origin, velocity)

	table.insert(activeDarts, {
		Owner = player,
		Part = dartPart,
		Origin = origin,
		Velocity = velocity,
		Elapsed = 0,
		TotalElapsed = 0,
		Bounces = 0,
		LastPos = origin,
	})
end)

-- Сброс башни и монет (перезапуск раунда)
resetRoundRemote.OnServerEvent:Connect(function(player: Player)
	local now = os.clock()
	if lastResetTime[player] and (now - lastResetTime[player]) < 0.5 then
		return
	end
	lastResetTime[player] = now

	-- Очищаем летящие дротики
	for _, dart in ipairs(activeDarts) do
		if dart.Part.Parent then
			dart.Part:Destroy()
		end
	end
	table.clear(activeDarts)

	buildTower()
	buildFloorCoins()
	feedbackRemote:FireClient(player, "RoundReset", 0)
end)

-- Главный цикл симуляции: вращение шестерёнки, анимация монет, полёт дротиков
local gearAngle = 0
local elapsedGlobal = 0

buildArena()

RunService.Heartbeat:Connect(function(dt: number)
	elapsedGlobal += dt

	-- 1. Вращаем шестерёнку вокруг оси Z
	gearAngle += Config.GEAR_ROTATION_SPEED * dt
	if gearModel and gearPivot and gearPivot.Parent then
		local hubCF = CFrame.new(Config.GEAR_CENTER) * CFrame.Angles(0, 0, gearAngle)
		gearModel:PivotTo(hubCF * CFrame.Angles(0, math.rad(90), 0))
	end

	-- 2. Лёгкое парение и вращение монет на полу
	for i = #floorCoins, 1, -1 do
		local coin = floorCoins[i]
		if not coin.Parent then
			table.remove(floorCoins, i)
		else
			local baseY = (coin:GetAttribute("BaseY") :: number?) or 1.3
			local phase = (coin:GetAttribute("Phase") :: number?) or 0
			local bobY = baseY + math.sin(elapsedGlobal * 3 + phase) * 0.35
			coin.CFrame = CFrame.new(coin.Position.X, bobY, Config.PLAY_PLANE_Z)
				* CFrame.Angles(0, elapsedGlobal * 2.2 + phase, math.rad(45))
		end
	end

	-- 3. Симуляция активных дротиков через swept Raycast
	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Include
	rayParams.FilterDescendantsInstances = { arenaFolder }

	for i = #activeDarts, 1, -1 do
		local dart = activeDarts[i]
		dart.Elapsed += dt
		dart.TotalElapsed += dt

		if dart.TotalElapsed >= Config.MAX_FLIGHT_TIME or not dart.Part.Parent then
			if dart.Part.Parent then
				dart.Part:Destroy()
			end
			table.remove(activeDarts, i)
			continue
		end

		local nextPos = Config.SampleTrajectory(dart.Origin, dart.Velocity, dart.Elapsed)
		local delta = nextPos - dart.LastPos
		local currentVel = dart.Velocity + Vector3.new(0, -Config.GRAVITY * dart.Elapsed, 0)

		-- Проверяем попадание по пути от LastPos до nextPos
		local hit = workspace:Raycast(dart.LastPos, delta, rayParams)
		if hit and hit.Instance then
			local hitPart = hit.Instance

			if hitPart:GetAttribute("IsFloorCoin") then
				-- Подбираем светящуюся монету на полу (дротик летит дальше!)
				local reward = (hitPart:GetAttribute("Reward") :: number?) or Config.FLOOR_COIN_REWARD
				addCoins(dart.Owner, reward)
				spawnBurstEffect(hit.Position, Color3.fromRGB(255, 214, 51), 16, NumberRange.new(6, 15))
				feedbackRemote:FireClient(dart.Owner, "CoinCollected", reward)
				hitPart:Destroy()
				dart.Part.CFrame = CFrame.lookAt(nextPos, nextPos + currentVel)
				dart.LastPos = nextPos
			elseif hitPart:GetAttribute("IsGear") then
				-- Попадание в шестерёнку: искры + отскок (или поломка после макс. отскоков)
				spawnBurstEffect(hit.Position, Color3.fromRGB(255, 165, 40), 22, NumberRange.new(10, 22))
				feedbackRemote:FireClient(dart.Owner, "GearHit", 0)

				if dart.Bounces < Config.MAX_BOUNCES then
					local normal = Vector3.new(hit.Normal.X, hit.Normal.Y, 0)
					if normal.Magnitude < 0.01 then
						normal = Vector3.new(-1, 0.5, 0).Unit
					else
						normal = normal.Unit
					end
					-- Отражаем вектор скорости от поверхности шестерёнки
					local reflected = (currentVel - 2 * currentVel:Dot(normal) * normal) * Config.GEAR_BOUNCE_RESTITUTION
					dart.Origin = hit.Position + normal * 0.45
					dart.Velocity = Vector3.new(reflected.X, reflected.Y, 0)
					dart.Elapsed = 0
					dart.Bounces += 1
					dart.LastPos = dart.Origin
					dart.Part.Color = Color3.fromRGB(255, 130, 50)
					if dart.Velocity.Magnitude > 0.5 then
						dart.Part.CFrame = CFrame.lookAt(dart.Origin, dart.Origin + dart.Velocity)
					end
				else
					dart.Part:Destroy()
					table.remove(activeDarts, i)
				end
			elseif hitPart:GetAttribute("IsTowerSegment") then
				-- Попадание в сегмент башни
				handleTowerHit(dart.Owner, hitPart, hit.Position)
				dart.Part:Destroy()
				table.remove(activeDarts, i)
			elseif hitPart.Name == "AlleyFloor" or hitPart.Name == "TowerPedestal" or hitPart.Name == "PlayerPlatform" then
				-- Попадание в пол/препятствие: дротик воткнулся и исчезает через 0.4с
				dart.Part.CFrame = CFrame.lookAt(hit.Position, hit.Position + currentVel)
				Debris:AddItem(dart.Part, 0.4)
				table.remove(activeDarts, i)
			else
				dart.Part.CFrame = CFrame.lookAt(nextPos, nextPos + currentVel)
				dart.LastPos = nextPos
			end
		else
			if currentVel.Magnitude > 0.1 then
				dart.Part.CFrame = CFrame.lookAt(nextPos, nextPos + currentVel)
			else
				dart.Part.Position = nextPos
			end
			dart.LastPos = nextPos
		end
	end
end)
