--!strict
--[[
	DartAlleyConfig (ModuleScript)
	Путь в Roblox Studio: ReplicatedStorage/DartAlleyConfig

	Единый конфиг для 2.5D-игры "Dart Alley":
	- Геометрия арены и камеры
	- Физика параболического броска
	- Типы блоков (глубокие приятные цвета, БЕЗ больших Neon-поверхностей)
	- Магазин дротиков (включая "Сильный дротик" за 100 монет с уроном 2 HP)
	- Режимы Trials и генератор волн
]]

export type BlockTypeId = "Normal" | "Armored" | "Explosive" | "Jackpot"
export type DartTypeId = "Basic" | "Strong" | "Triple" | "Piercing" | "Explosive" | "Ricochet" | "Bow"
export type GameMode = "Normal" | "ScoreTrial" | "BossTrial"
export type QuestGoalType = "Bullseye" | "Coins" | "Combo" | "Hits" | "ExplosiveBlocks" | "JackpotBlocks" | "Waves" | "DestroyBlocks"

export type QuestSpec = {
	Id: number,
	Title: string,
	Description: string,
	GoalType: QuestGoalType,
	Target: number,
	RewardCoins: number,
	Dialogue: string,
}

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
	Damage: number,
	Price: number,
	BodyColor: Color3,
	Color: Color3,
	TrailColor: Color3,
	Scale: number,
	Description: string,
}

export type WaveSlot = {
	BlockType: BlockTypeId,
	Height: number,
	HpBonus: number,
}

local DartAlleyConfig = {}

DartAlleyConfig.PLAY_PLANE_Z = 0
DartAlleyConfig.CAMERA_POSITION = Vector3.new(0, 12.6, 44)
DartAlleyConfig.CAMERA_LOOK_AT = Vector3.new(0, 11.2, 0)
DartAlleyConfig.CAMERA_FOV = 46

DartAlleyConfig.FLOOR_Y = 0
DartAlleyConfig.CEILING_Y = 27.5
DartAlleyConfig.PLAYER_STAND_POS = Vector3.new(-23.5, 3.5, 0)
DartAlleyConfig.THROW_ORIGIN_OFFSET = Vector3.new(1.5, 2.2, 0)
DartAlleyConfig.GEAR_CENTER = Vector3.new(-2, 11.4, 0)
DartAlleyConfig.GEAR_RADIUS = 4.8
DartAlleyConfig.TOWER_X = 21.5
DartAlleyConfig.TOWER_WIDTH = 5.6
DartAlleyConfig.TOWER_DEPTH = 5.6
DartAlleyConfig.BULLSEYE_RADIUS = 0.9

DartAlleyConfig.GRAVITY = 68
DartAlleyConfig.MIN_LAUNCH_SPEED = 24
DartAlleyConfig.MAX_LAUNCH_SPEED = 86
DartAlleyConfig.POWER_DISTANCE_SCALE = 2.65
DartAlleyConfig.THROW_COOLDOWN = 0.32
DartAlleyConfig.MAX_FLIGHT_TIME = 4.8
DartAlleyConfig.GEAR_BOUNCE_RESTITUTION = 0.52

DartAlleyConfig.DEFAULT_SENSITIVITY = 1.0
DartAlleyConfig.MIN_SENSITIVITY = 0.3
DartAlleyConfig.MAX_SENSITIVITY = 2.0
DartAlleyConfig.AIM_DEADZONE_PX = 14
DartAlleyConfig.AIM_SMOOTHING = 18

-- Маленькие точки траектории (разрешённый аккуратный Neon)
DartAlleyConfig.PREVIEW_DOT_COUNT = 26
DartAlleyConfig.PREVIEW_TIME_STEP = 0.052
DartAlleyConfig.PREVIEW_COLOR = Color3.fromRGB(176, 86, 238)

DartAlleyConfig.FLOOR_COIN_POSITIONS = {
	Vector3.new(-11, 1.55, 0),
	Vector3.new(-6, 1.55, 0),
	Vector3.new(-1, 1.55, 0),
	Vector3.new(4, 1.55, 0),
	Vector3.new(9, 1.55, 0),
}
DartAlleyConfig.FLOOR_COIN_REWARD = 15
DartAlleyConfig.MAX_COMBO_MULTIPLIER = 5

-- Глубокие, приятные матовые и металлические материалы (БЕЗ больших Neon-блоков!)
DartAlleyConfig.BLOCK_TYPES = {
	Normal = {
		Id = "Normal",
		DisplayName = "Мишень",
		MaxHp = 1,
		BaseCoins = 15,
		Color = Color3.fromRGB(36, 128, 86),
		RingColor = Color3.fromRGB(224, 232, 240),
		AccentColor = Color3.fromRGB(68, 195, 134),
		DamagedColor = Color3.fromRGB(26, 88, 58),
		Material = Enum.Material.SmoothPlastic,
	},
	Armored = {
		Id = "Armored",
		DisplayName = "Броня",
		MaxHp = 3,
		BaseCoins = 40,
		Color = Color3.fromRGB(64, 76, 98),
		RingColor = Color3.fromRGB(172, 190, 214),
		AccentColor = Color3.fromRGB(92, 160, 224),
		DamagedColor = Color3.fromRGB(40, 46, 62),
		Material = Enum.Material.Metal,
	},
	Explosive = {
		Id = "Explosive",
		DisplayName = "Взрывной",
		MaxHp = 1,
		BaseCoins = 30,
		Color = Color3.fromRGB(168, 38, 52),
		RingColor = Color3.fromRGB(242, 188, 72),
		AccentColor = Color3.fromRGB(224, 68, 76),
		DamagedColor = Color3.fromRGB(110, 24, 34),
		Material = Enum.Material.SmoothPlastic,
		ExplosiveRadius = 1,
	},
	Jackpot = {
		Id = "Jackpot",
		DisplayName = "Джекпот x5",
		MaxHp = 1,
		BaseCoins = 75,
		Color = Color3.fromRGB(196, 148, 38),
		RingColor = Color3.fromRGB(248, 236, 190),
		AccentColor = Color3.fromRGB(238, 192, 68),
		DamagedColor = Color3.fromRGB(138, 102, 24),
		Material = Enum.Material.Metal,
	},
} :: { [BlockTypeId]: BlockTypeSpec }

-- Магазин дротиков (покупаемые в магазине) и полное оружие (включая Лук из квестов Босса Енота)
DartAlleyConfig.DART_ORDER = { "Basic", "Strong", "Triple", "Piercing", "Explosive", "Ricochet" } :: { DartTypeId }
DartAlleyConfig.INVENTORY_ORDER = { "Basic", "Strong", "Triple", "Piercing", "Explosive", "Ricochet", "Bow" } :: { DartTypeId }
DartAlleyConfig.DART_TYPES = {
	Basic = {
		Id = "Basic",
		Slot = 1,
		Name = "Обычный дротик",
		ShortTag = "1 HP",
		Damage = 1,
		Price = 0,
		BodyColor = Color3.fromRGB(186, 196, 212),
		Color = Color3.fromRGB(168, 92, 235),
		TrailColor = Color3.fromRGB(158, 82, 224),
		Scale = 1.0,
		Description = "Классический точный дротик • Урон: 1 HP",
	},
	Strong = {
		Id = "Strong",
		Slot = 2,
		Name = "Прокачанный дротик",
		ShortTag = "2 HP",
		Damage = 2,
		Price = 100,
		BodyColor = Color3.fromRGB(28, 26, 32),
		Color = Color3.fromRGB(236, 178, 42),
		TrailColor = Color3.fromRGB(240, 96, 42),
		Scale = 1.28,
		Description = "Сильный чёрно-золотой дротик • Урон: 2 HP",
	},
	Triple = {
		Id = "Triple",
		Slot = 3,
		Name = "Тройной",
		ShortTag = "3x",
		Damage = 1,
		Price = 180,
		BodyColor = Color3.fromRGB(160, 198, 220),
		Color = Color3.fromRGB(64, 188, 228),
		TrailColor = Color3.fromRGB(64, 188, 228),
		Scale = 0.95,
		Description = "Выпускает 3 дротика веером • Урон: 1 HP",
	},
	Piercing = {
		Id = "Piercing",
		Slot = 4,
		Name = "Пробивной",
		ShortTag = ">>",
		Damage = 1,
		Price = 260,
		BodyColor = Color3.fromRGB(142, 186, 162),
		Color = Color3.fromRGB(72, 214, 134),
		TrailColor = Color3.fromRGB(72, 214, 134),
		Scale = 1.05,
		Description = "Проходит сквозь первый блок • Урон: 1 HP",
	},
	Explosive = {
		Id = "Explosive",
		Slot = 5,
		Name = "Взрывной",
		ShortTag = "TNT",
		Damage = 1,
		Price = 400,
		BodyColor = Color3.fromRGB(58, 32, 36),
		Color = Color3.fromRGB(224, 72, 62),
		TrailColor = Color3.fromRGB(235, 118, 48),
		Scale = 1.12,
		Description = "Взрывает соседние блоки • Урон: 1 HP + AoE",
	},
	Ricochet = {
		Id = "Ricochet",
		Slot = 6,
		Name = "Рикошет",
		ShortTag = "2x",
		Damage = 1,
		Price = 550,
		BodyColor = Color3.fromRGB(190, 172, 112),
		Color = Color3.fromRGB(235, 198, 66),
		TrailColor = Color3.fromRGB(235, 198, 66),
		Scale = 1.0,
		Description = "Отскакивает до 2 раз • Урон: 1 HP",
	},
	Bow = {
		Id = "Bow",
		Slot = 7,
		Name = "Лук Босса Енота",
		ShortTag = "ЛУК 3HP",
		Damage = 3,
		Price = 0, -- выдаётся за 10 квестов Босса Енота
		BodyColor = Color3.fromRGB(112, 72, 38),
		Color = Color3.fromRGB(246, 206, 68),
		TrailColor = Color3.fromRGB(246, 206, 68),
		Scale = 1.35,
		Description = "Награда за 10 квестов Енота • 3 HP + пробитие!",
	},
} :: { [DartTypeId]: DartTypeSpec }

-- 10 квестов от Босса Енота (после 10-го: «Ты достоин чего-то лучшего!» -> Лук в инвентарь)
-- Вставь сюда rbxassetid://... после импорта assets/boss_raccoon_2d.jpg в Asset Manager (иначе рисуется 2D-портрет Енота в фиолетовой куртке)
DartAlleyConfig.BOSS_RACCOON_IMAGE_ID = ""
DartAlleyConfig.RACCOON_FINAL_QUOTE = "Ты достоин чего-то лучшего! Держи мой легендарный Лук — он уже в твоём инвентаре!"
DartAlleyConfig.QUESTS = {
	{
		Id = 1,
		Title = "Идеальный глаз",
		Description = "Сделай 5 идеальных попаданий в центр (Bullseye)",
		GoalType = "Bullseye",
		Target = 5,
		RewardCoins = 60,
		Dialogue = "Покажи мне свою меткость! Попади в яблочко 5 раз.",
	},
	{
		Id = 2,
		Title = "Любитель блестяшек",
		Description = "Собери 5 золотых монет на полу",
		GoalType = "Coins",
		Target = 5,
		RewardCoins = 70,
		Dialogue = "Еноты обожают блестяшки! Сбей 5 монет с пола.",
	},
	{
		Id = 3,
		Title = "Первая серия",
		Description = "Достигни комбо x3 подряд",
		GoalType = "Combo",
		Target = 3,
		RewardCoins = 80,
		Dialogue = "Не промахивайся! Собери серию попаданий COMBO x3.",
	},
	{
		Id = 4,
		Title = "Меткий стрелок",
		Description = "Попади по блокам башни 10 раз",
		GoalType = "Hits",
		Target = 10,
		RewardCoins = 90,
		Dialogue = "Хорошо идёшь! Теперь сделай 10 точных попаданий по башне.",
	},
	{
		Id = 5,
		Title = "Подрывник аллеи",
		Description = "Взорви 3 взрывных блока (BOOM)",
		GoalType = "ExplosiveBlocks",
		Target = 3,
		RewardCoins = 100,
		Dialogue = "Люблю громкий бум! Взорви 3 красных блока BOOM.",
	},
	{
		Id = 6,
		Title = "Король комбо",
		Description = "Достигни максимального комбо x5",
		GoalType = "Combo",
		Target = 5,
		RewardCoins = 120,
		Dialogue = "Пора доказать мастерство: добей серию до COMBO x5!",
	},
	{
		Id = 7,
		Title = "Охота за золотом",
		Description = "Разрушь 2 блока Джекпот (x5 GOLD)",
		GoalType = "JackpotBlocks",
		Target = 2,
		RewardCoins = 140,
		Dialogue = "На вершине башни лежит золото. Сбей 2 блока x5 GOLD!",
	},
	{
		Id = 8,
		Title = "Покоритель волн",
		Description = "Пройди 2 полные волны башни",
		GoalType = "Waves",
		Target = 2,
		RewardCoins = 160,
		Dialogue = "Снеси башню целиком 2 раза и получишь щедрую награду.",
	},
	{
		Id = 9,
		Title = "Снайпер-виртуоз",
		Description = "Сделай ещё 5 идеальных попаданий (Bullseye)",
		GoalType = "Bullseye",
		Target = 5,
		RewardCoins = 180,
		Dialogue = "Почти финиш! Ещё 5 идеальных попаданий прямо в центр.",
	},
	{
		Id = 10,
		Title = "Финальное испытание Енота",
		Description = "Разрушь 15 блоков башни",
		GoalType = "DestroyBlocks",
		Target = 15,
		RewardCoins = 250,
		Dialogue = "Последний шаг! Разрушь 15 блоков — и тебя ждёт легендарная награда!",
	},
} :: { QuestSpec }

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

function DartAlleyConfig.GetGearMotion(level: number, mode: GameMode): (number, number, number)
	if mode == "BossTrial" then
		return 2.2, 3.4, 1.4
	elseif mode == "ScoreTrial" then
		return 1.75, 2.0, 1.1
	end
	local rotSpeed = math.min(1.4 + (level - 1) * 0.24, 3.2)
	local moveAmp = if level >= 2 then math.min(1.4 + (level - 2) * 0.7, 4.0) else 0
	local moveFreq = math.min(0.9 + (level - 1) * 0.15, 1.9)
	return rotSpeed, moveAmp, moveFreq
end

function DartAlleyConfig.SampleTrajectory(origin: Vector3, velocity: Vector3, t: number): Vector3
	local g = Vector3.new(0, -DartAlleyConfig.GRAVITY, 0)
	return origin + velocity * t + 0.5 * g * (t * t)
end

function DartAlleyConfig.ClampLaunchVelocity(rawVelocity: Vector3): Vector3
	local planar = Vector3.new(rawVelocity.X, rawVelocity.Y, 0)
	local mag = planar.Magnitude
	if mag < 0.001 then
		return Vector3.new(DartAlleyConfig.MIN_LAUNCH_SPEED, 10, 0)
	end
	local clampedMag = math.clamp(mag, DartAlleyConfig.MIN_LAUNCH_SPEED, DartAlleyConfig.MAX_LAUNCH_SPEED)
	return planar.Unit * clampedMag
end

function DartAlleyConfig.RotatePlanar(velocity: Vector3, angleDeg: number): Vector3
	local rad = math.rad(angleDeg)
	local c = math.cos(rad)
	local s = math.sin(rad)
	return Vector3.new(velocity.X * c - velocity.Y * s, velocity.X * s + velocity.Y * c, 0)
end

return DartAlleyConfig
