--!strict
--[[
	DartAlleyConfig (ModuleScript)
	Путь в Roblox Studio: ReplicatedStorage/DartAlleyConfig

	Общие константы и математика траектории для 2.5D-прототипа "Dart Alley".
	Используется и сервером (симуляция полёта и генерация арены),
	и клиентом (камера, прицеливание и превью дуги из неоновых точек).
]]

export type SegmentSpec = {
	Name: string,
	Color: Color3,
	DamagedColor: Color3,
	MaxHp: number,
	Reward: number,
	Height: number,
}

local DartAlleyConfig = {}

-- Плоскость 2.5D игры (все игровые объекты лежат на Z = 0)
DartAlleyConfig.PLAY_PLANE_Z = 0

-- Параметры фиксированной 2.5D камеры сбоку
DartAlleyConfig.CAMERA_POSITION = Vector3.new(0, 12.5, 42)
DartAlleyConfig.CAMERA_LOOK_AT = Vector3.new(0, 11, 0)
DartAlleyConfig.CAMERA_FOV = 46

-- Позиции ключевых элементов арены
DartAlleyConfig.FLOOR_Y = 0
DartAlleyConfig.PLAYER_STAND_POS = Vector3.new(-24, 3.5, 0)
DartAlleyConfig.THROW_ORIGIN_OFFSET = Vector3.new(1.5, 2.2, 0) -- точка вылета дротика относительно позиции игрока
DartAlleyConfig.GEAR_CENTER = Vector3.new(-2, 11.5, 0)
DartAlleyConfig.GEAR_RADIUS = 5.2
DartAlleyConfig.GEAR_ROTATION_SPEED = 1.6 -- рад/сек
DartAlleyConfig.TOWER_X = 22
DartAlleyConfig.TOWER_WIDTH = 5.5
DartAlleyConfig.TOWER_DEPTH = 5.5

-- Физика снаряда (единая для клиента и сервера)
DartAlleyConfig.GRAVITY = 68 -- студов/сек^2 (аркадная парабола)
DartAlleyConfig.MIN_LAUNCH_SPEED = 24
DartAlleyConfig.MAX_LAUNCH_SPEED = 84
DartAlleyConfig.POWER_DISTANCE_SCALE = 2.6 -- перевод расстояния от игрока до курсора в скорость
DartAlleyConfig.THROW_COOLDOWN = 0.35 -- секунды между бросками
DartAlleyConfig.MAX_FLIGHT_TIME = 4.5
DartAlleyConfig.MAX_BOUNCES = 1 -- отскок от шестерёнки
DartAlleyConfig.GEAR_BOUNCE_RESTITUTION = 0.45

-- Превью траектории (неоновые фиолетовые точки)
DartAlleyConfig.PREVIEW_DOT_COUNT = 24
DartAlleyConfig.PREVIEW_TIME_STEP = 0.055
DartAlleyConfig.PREVIEW_COLOR = Color3.fromRGB(185, 65, 255)

-- Сегменты башни снизу вверх (цвет, прочность, награда в монетах)
DartAlleyConfig.TOWER_SEGMENTS = {
	{
		Name = "GreenBase",
		Color = Color3.fromRGB(62, 205, 98),
		DamagedColor = Color3.fromRGB(38, 130, 62),
		MaxHp = 1,
		Reward = 10,
		Height = 3.2,
	},
	{
		Name = "GreenMid",
		Color = Color3.fromRGB(62, 205, 98),
		DamagedColor = Color3.fromRGB(38, 130, 62),
		MaxHp = 1,
		Reward = 15,
		Height = 3.2,
	},
	{
		Name = "YellowLow",
		Color = Color3.fromRGB(255, 208, 48),
		DamagedColor = Color3.fromRGB(186, 142, 25),
		MaxHp = 2,
		Reward = 25,
		Height = 3.2,
	},
	{
		Name = "YellowHigh",
		Color = Color3.fromRGB(255, 208, 48),
		DamagedColor = Color3.fromRGB(186, 142, 25),
		MaxHp = 2,
		Reward = 30,
		Height = 3.2,
	},
	{
		Name = "RedLow",
		Color = Color3.fromRGB(240, 68, 68),
		DamagedColor = Color3.fromRGB(155, 34, 34),
		MaxHp = 3,
		Reward = 50,
		Height = 3.2,
	},
	{
		Name = "RedTop",
		Color = Color3.fromRGB(240, 68, 68),
		DamagedColor = Color3.fromRGB(155, 34, 34),
		MaxHp = 3,
		Reward = 75,
		Height = 3.2,
	},
} :: { SegmentSpec }

-- Позиции светящихся монет-блоков в зоне пола между игроком и башней
DartAlleyConfig.FLOOR_COIN_POSITIONS = {
	Vector3.new(-11, 1.3, 0),
	Vector3.new(-6, 1.3, 0),
	Vector3.new(-1, 1.3, 0),
	Vector3.new(4, 1.3, 0),
	Vector3.new(9, 1.3, 0),
}
DartAlleyConfig.FLOOR_COIN_REWARD = 20

-- Вычисляет точку параболической траектории в момент времени t
function DartAlleyConfig.SampleTrajectory(origin: Vector3, velocity: Vector3, t: number): Vector3
	local g = Vector3.new(0, -DartAlleyConfig.GRAVITY, 0)
	return origin + velocity * t + 0.5 * g * (t * t)
end

-- Ограничивает вектор скорости в плоскости Z = 0 и в допустимом диапазоне скоростей
function DartAlleyConfig.ClampLaunchVelocity(rawVelocity: Vector3): Vector3
	local planar = Vector3.new(rawVelocity.X, rawVelocity.Y, 0)
	local mag = planar.Magnitude
	if mag < 0.001 then
		return Vector3.new(DartAlleyConfig.MIN_LAUNCH_SPEED, 10, 0)
	end
	local clampedMag = math.clamp(mag, DartAlleyConfig.MIN_LAUNCH_SPEED, DartAlleyConfig.MAX_LAUNCH_SPEED)
	return planar.Unit * clampedMag
end

return DartAlleyConfig
