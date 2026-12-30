--!strict
--[[
	DartAlleyConfig (ModuleScript)
	Путь в Roblox Studio: ReplicatedStorage/DartAlleyConfig

	Единый конфиг для 2.5D-игры "Dart Alley":
	- Геометрия арены и камеры
	- Физика параболического броска
	- Типы блоков (Normal, Armored, Explosive, Jackpot)
	- Типы дротиков для магазина (5 слотов)
	- Конфигурация режимов Trials (Score Trial, Boss Trial)
	- Генератор волн/уровней
]]

export type BlockTypeId = "Normal" | "Armored" | "Explosive" | "Jackpot"
export type DartTypeId = "Basic" | "Triple" | "Piercing" | "Explosive" | "Ricochet"
export type GameMode = "Normal" | "ScoreTrial" | "BossTrial"

export type BlockTypeSpec = {
	Id: BlockTypeId,
	DisplayName: string,
	MaxHp: number,
	BaseCoins: number,
	Color: Color3,
	RingColor: Color3,
	AccentColor: Color3,
	DamagedColor: Color3,
	Material: Enum.Material,
	ExplosiveRadius: number?,
}

export type DartTypeSpec = {
	Id: DartTypeId,
	Slot: number,
	Name: string,
	ShortTag: string,
	Price: number,
	Color: Color3,
	TrailColor: Color3,
	Description: string,
}

export type WaveSlot = {
	BlockType: BlockTypeId,
	Height: number,
	HpBonus: number,
}

local DartAlleyConfig = {}

-- Плоскость 2.5D-игры
DartAlleyConfig.PLAY_PLANE_Z = 0

-- Параметры фиксированной 2.5D-камеры
DartAlleyConfig.CAMERA_POSITION = Vector3.new(0, 12.6, 44)
DartAlleyConfig.CAMERA_LOOK_AT = Vector3.new(0, 11.2, 0)
DartAlleyConfig.CAMERA_FOV = 46

-- Ключевые координаты арены (Workspace.GameArena)
DartAlleyConfig.FLOOR_Y = 0
DartAlleyConfig.CEILING_Y = 27.5
DartAlleyConfig.PLAYER_STAND_POS = Vector3.new(-23.5, 3.5, 0)
DartAlleyConfig.THROW_ORIGIN_OFFSET = Vector3.new(1.5, 2.2, 0)
DartAlleyConfig.GEAR_CENTER = Vector3.new(-2, 11.4, 0)
DartAlleyConfig.GEAR_RADIUS = 4.8
DartAlleyConfig.TOWER_X = 21.5
DartAlleyConfig.TOWER_WIDTH = 5.6
DartAlleyConfig.TOWER_DEPTH = 5.6
DartAlleyConfig.BULLSEYE_RADIUS = 0.95 -- радиус попадания в "яблочко" (крит x2)

-- Физика снаряда и прицеливания
DartAlleyConfig.GRAVITY = 68
DartAlleyConfig.MIN_LAUNCH_SPEED = 24
DartAlleyConfig.MAX_LAUNCH_SPEED = 86
DartAlleyConfig.POWER_DISTANCE_SCALE = 2.65
DartAlleyConfig.THROW_COOLDOWN = 0.32
DartAlleyConfig.MAX_FLIGHT_TIME = 4.8
DartAlleyConfig.GEAR_BOUNCE_RESTITUTION = 0.52

-- Чувствительность и мёртвая зона прицеливания
DartAlleyConfig.DEFAULT_SENSITIVITY = 1.0
DartAlleyConfig.MIN_SENSITIVITY = 0.3
DartAlleyConfig.MAX_SENSITIVITY = 2.0
DartAlleyConfig.AIM_DEADZONE_PX = 14
DartAlleyConfig.AIM_SMOOTHING = 18

-- Превью траектории (неоновые фиолетовые точки)
DartAlleyConfig.PREVIEW_DOT_COUNT = 26
DartAlleyConfig.PREVIEW_TIME_STEP = 0.052
DartAlleyConfig.PREVIEW_COLOR = Color3.fromRGB(192, 72, 255)

-- Монеты на полу
DartAlleyConfig.FLOOR_COIN_POSITIONS = {
	Vector3.new(-11, 1.55, 0),
	Vector3.new(-6, 1.55, 0),
	Vector3.new(-1, 1.55, 0),
	Vector3.new(4, 1.55, 0),
	Vector3.new(9, 1.55, 0),
}
DartAlleyConfig.FLOOR_COIN_REWARD = 15

-- Комбо
DartAlleyConfig.MAX_COMBO_MULTIPLIER = 5

-- Конфиг особых и обычных блоков башни
DartAlleyConfig.BLOCK_TYPES = {
	Normal = {
		Id = "Normal",
		DisplayName = "Мишень",
		MaxHp = 1,
		BaseCoins = 15,
		Color = Color3.fromRGB(46, 204, 128),
		RingColor = Color3.fromRGB(238, 245, 255),
		AccentColor = Color3.fromRGB(80, 255, 175),
		DamagedColor = Color3.fromRGB(32, 130, 82),
		Material = Enum.Material.SmoothPlastic,
	},
	Armored = {
		Id = "Armored",
		DisplayName = "Броня",
		MaxHp = 3,
		BaseCoins = 40,
		Color = Color3.fromRGB(78, 92, 118),
		RingColor = Color3.fromRGB(175, 195, 224),
		AccentColor = Color3.fromRGB(95, 185, 255),
		DamagedColor = Color3.fromRGB(48, 56, 72),
		Material = Enum.Material.Metal,
	},
	Explosive = {
		Id = "Explosive",
		DisplayName = "Взрывной",
		MaxHp = 1,
		BaseCoins = 30,
		Color = Color3.fromRGB(236, 48, 68),
		RingColor = Color3.fromRGB(255, 196, 66),
		AccentColor = Color3.fromRGB(255, 72, 92),
		DamagedColor = Color3.fromRGB(150, 24, 38),
		Material = Enum.Material.Neon,
		ExplosiveRadius = 1,
	},
	Jackpot = {
		Id = "Jackpot",
		DisplayName = "Джекпот x5",
		MaxHp = 1,
		BaseCoins = 75,
		Color = Color3.fromRGB(255, 202, 36),
		RingColor = Color3.fromRGB(255, 250, 210),
		AccentColor = Color3.fromRGB(255, 230, 95),
		DamagedColor = Color3.fromRGB(190, 140, 18),
		Material = Enum.Material.Neon,
	},
} :: { [BlockTypeId]: BlockTypeSpec }

-- Магазин дротиков (5 слотов)
DartAlleyConfig.DART_ORDER = { "Basic", "Triple", "Piercing", "Explosive", "Ricochet" } :: { DartTypeId }
DartAlleyConfig.DART_TYPES = {
	Basic = {
		Id = "Basic",
		Slot = 1,
		Name = "Обычный",
		ShortTag = "1x",
		Price = 0,
		Color = Color3.fromRGB(205, 85, 255),
		TrailColor = Color3.fromRGB(185, 72, 255),
		Description = "Классический точный дротик",
	},
	Triple = {
		Id = "Triple",
		Slot = 2,
		Name = "Тройной",
		ShortTag = "3x",
		Price = 120,
		Color = Color3.fromRGB(64, 212, 255),
		TrailColor = Color3.fromRGB(64, 212, 255),
		Description = "Выпускает 3 дротика веером",
	},
	Piercing = {
		Id = "Piercing",
		Slot = 3,
		Name = "Пробивной",
		ShortTag = ">>",
		Price = 250,
		Color = Color3.fromRGB(85, 255, 148),
		TrailColor = Color3.fromRGB(85, 255, 148),
		Description = "Пробивает первый блок насквозь",
	},
	Explosive = {
		Id = "Explosive",
		Slot = 4,
		Name = "Взрывной",
		ShortTag = "TNT",
		Price = 400,
		Color = Color3.fromRGB(255, 82, 72),
		TrailColor = Color3.fromRGB(255, 128, 48),
		Description = "Наносит урон по области",
	},
	Ricochet = {
		Id = "Ricochet",
		Slot = 5,
		Name = "Рикошет",
		ShortTag = "2x",
		Price = 550,
		Color = Color3.fromRGB(255, 214, 58),
		TrailColor = Color3.fromRGB(255, 224, 96),
		Description = "Отскакивает до 2 раз",
	},
} :: { [DartTypeId]: DartTypeSpec }

-- Конфиг испытаний (Trials)
DartAlleyConfig.TRIALS = {
	ScoreTrial = {
		Title = "Score Trial",
		Subtitle = "5 дротиков • Цель 250",
		MaxDarts = 5,
		TargetScore = 250,
		RewardCoins = 200,
	},
	BossTrial = {
		Title = "Boss Trial",
		Subtitle = "8 дротиков • Босс 18 HP",
		MaxDarts = 8,
		BossHp = 18,
		RewardCoins = 350,
	},
}

-- Генерация состава башни для уровня (волны)
function DartAlleyConfig.GetWaveLayout(level: number): { WaveSlot }
	local clampedLevel = math.max(1, level)
	local segmentCount = math.clamp(5 + math.floor((clampedLevel - 1) / 2), 5, 7)
	local height = if segmentCount >= 7 then 2.85 else 3.15
	local extraHp = math.floor((clampedLevel - 1) / 3)

	local slots: { WaveSlot } = {}
	for i = 1, segmentCount do
		local blockType: BlockTypeId = "Normal"
		if i == segmentCount then
			blockType = "Jackpot"
		elseif i == math.ceil(segmentCount / 2) and clampedLevel >= 1 then
			blockType = "Explosive"
		elseif (i == 2 or i == segmentCount - 1) and (clampedLevel >= 2 or i == segmentCount - 1) then
			blockType = "Armored"
		elseif clampedLevel >= 3 and (i % 2 == 1) then
			blockType = "Armored"
		end

		table.insert(slots, {
			BlockType = blockType,
			Height = height,
			HpBonus = if blockType == "Armored" then extraHp else 0,
		})
	end

	return slots
end

-- Параметры движения шестерёнки в зависимости от уровня
function DartAlleyConfig.GetGearMotion(level: number, mode: GameMode): (number, number, number)
	if mode == "BossTrial" then
		return 2.4, 3.6, 1.5 -- скорость вращения, амплитуда Y, частота Y
	elseif mode == "ScoreTrial" then
		return 1.85, 2.2, 1.15
	end
	local rotSpeed = math.min(1.45 + (level - 1) * 0.25, 3.4)
	local moveAmp = if level >= 2 then math.min(1.5 + (level - 2) * 0.7, 4.2) else 0
	local moveFreq = math.min(0.9 + (level - 1) * 0.16, 2.0)
	return rotSpeed, moveAmp, moveFreq
end

-- Вычисляет точку параболической траектории в момент времени t
function DartAlleyConfig.SampleTrajectory(origin: Vector3, velocity: Vector3, t: number): Vector3
	local g = Vector3.new(0, -DartAlleyConfig.GRAVITY, 0)
	return origin + velocity * t + 0.5 * g * (t * t)
end

-- Ограничивает вектор скорости в плоскости Z = 0
function DartAlleyConfig.ClampLaunchVelocity(rawVelocity: Vector3): Vector3
	local planar = Vector3.new(rawVelocity.X, rawVelocity.Y, 0)
	local mag = planar.Magnitude
	if mag < 0.001 then
		return Vector3.new(DartAlleyConfig.MIN_LAUNCH_SPEED, 10, 0)
	end
	local clampedMag = math.clamp(mag, DartAlleyConfig.MIN_LAUNCH_SPEED, DartAlleyConfig.MAX_LAUNCH_SPEED)
	return planar.Unit * clampedMag
end

-- Поворот 2D-вектора скорости в плоскости XY на угол в градусах
function DartAlleyConfig.RotatePlanar(velocity: Vector3, angleDeg: number): Vector3
	local rad = math.rad(angleDeg)
	local c = math.cos(rad)
	local s = math.sin(rad)
	return Vector3.new(velocity.X * c - velocity.Y * s, velocity.X * s + velocity.Y * c, 0)
end

return DartAlleyConfig
