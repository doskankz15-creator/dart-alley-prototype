--!strict
--[[
	DartAlleyConfig (ModuleScript)
	Путь в Roblox Studio: ReplicatedStorage/DartAlleyConfig

	Общие константы и математика траектории для 2.5D-прототипа "Dart Alley".
]]

export type SegmentSpec = {
	Name: string,
	Color: Color3,
	AccentColor: Color3,
	DamagedColor: Color3,
	MaxHp: number,
	Reward: number,
	Height: number,
}

local DartAlleyConfig = {}

-- Плоскость 2.5D игры (все игровые объекты лежат на Z = 0)
DartAlleyConfig.PLAY_PLANE_Z = 0

-- Параметры фиксированной 2.5D камеры сбоку
DartAlleyConfig.CAMERA_POSITION = Vector3.new(0, 12.2, 43)
DartAlleyConfig.CAMERA_LOOK_AT = Vector3.new(0, 10.8, 0)
DartAlleyConfig.CAMERA_FOV = 45

-- Позиции ключевых элементов арены
DartAlleyConfig.FLOOR_Y = 0
DartAlleyConfig.PLAYER_STAND_POS = Vector3.new(-23.5, 3.5, 0)
DartAlleyConfig.THROW_ORIGIN_OFFSET = Vector3.new(1.5, 2.2, 0)
DartAlleyConfig.GEAR_CENTER = Vector3.new(-2, 11.2, 0)
DartAlleyConfig.GEAR_RADIUS = 5.0
DartAlleyConfig.GEAR_ROTATION_SPEED = 1.55 -- рад/сек
DartAlleyConfig.TOWER_X = 21.5
DartAlleyConfig.TOWER_WIDTH = 5.6
DartAlleyConfig.TOWER_DEPTH = 5.6

-- Физика снаряда (единая для клиента и сервера)
DartAlleyConfig.GRAVITY = 68
DartAlleyConfig.MIN_LAUNCH_SPEED = 24
DartAlleyConfig.MAX_LAUNCH_SPEED = 84
DartAlleyConfig.POWER_DISTANCE_SCALE = 2.6
DartAlleyConfig.THROW_COOLDOWN = 0.35
DartAlleyConfig.MAX_FLIGHT_TIME = 4.5
DartAlleyConfig.MAX_BOUNCES = 1
DartAlleyConfig.GEAR_BOUNCE_RESTITUTION = 0.45

-- Превью траектории (неоновые фиолетовые точки)
DartAlleyConfig.PREVIEW_DOT_COUNT = 26
DartAlleyConfig.PREVIEW_TIME_STEP = 0.052
DartAlleyConfig.PREVIEW_COLOR = Color3.fromRGB(195, 78, 255)

-- Сегменты башни снизу вверх (цвет, акцент, прочность, награда)
DartAlleyConfig.TOWER_SEGMENTS = {
	{
		Name = "GreenBase",
		Color = Color3.fromRGB(56, 204, 108),
		AccentColor = Color3.fromRGB(130, 255, 168),
		DamagedColor = Color3.fromRGB(36, 134, 70),
		MaxHp = 1,
		Reward = 10,
		Height = 3.1,
	},
	{
		Name = "GreenMid",
		Color = Color3.fromRGB(48, 192, 98),
		AccentColor = Color3.fromRGB(120, 248, 158),
		DamagedColor = Color3.fromRGB(32, 124, 64),
		MaxHp = 1,
		Reward = 15,
		Height = 3.1,
	},
	{
		Name = "YellowLow",
		Color = Color3.fromRGB(255, 198, 42),
		AccentColor = Color3.fromRGB(255, 236, 130),
		DamagedColor = Color3.fromRGB(192, 140, 22),
		MaxHp = 2,
		Reward = 25,
		Height = 3.1,
	},
	{
		Name = "YellowHigh",
		Color = Color3.fromRGB(255, 174, 34),
		AccentColor = Color3.fromRGB(255, 222, 110),
		DamagedColor = Color3.fromRGB(184, 118, 18),
		MaxHp = 2,
		Reward = 35,
		Height = 3.1,
	},
	{
		Name = "RedLow",
		Color = Color3.fromRGB(238, 66, 74),
		AccentColor = Color3.fromRGB(255, 142, 148),
		DamagedColor = Color3.fromRGB(154, 32, 38),
		MaxHp = 3,
		Reward = 50,
		Height = 3.1,
	},
	{
		Name = "RedTop",
		Color = Color3.fromRGB(218, 44, 66),
		AccentColor = Color3.fromRGB(255, 125, 145),
		DamagedColor = Color3.fromRGB(138, 24, 38),
		MaxHp = 3,
		Reward = 75,
		Height = 3.1,
	},
} :: { SegmentSpec }

-- Позиции золотых монет в зоне пола между игроком и башней
DartAlleyConfig.FLOOR_COIN_POSITIONS = {
	Vector3.new(-11, 1.65, 0),
	Vector3.new(-6, 1.65, 0),
	Vector3.new(-1, 1.65, 0),
	Vector3.new(4, 1.65, 0),
	Vector3.new(9, 1.65, 0),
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
