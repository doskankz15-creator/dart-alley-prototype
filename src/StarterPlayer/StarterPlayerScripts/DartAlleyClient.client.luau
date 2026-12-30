--!strict
--[[
	DartAlleyClient (LocalScript)
	Путь в Roblox Studio: StarterPlayer/StarterPlayerScripts/DartAlleyClient

	Клиентская логика прототипа "Dart Alley":
	1. Фиксированная 2.5D камера сбоку (Scriptable).
	2. Прицеливание по зажатию ЛКМ или тапу/удержанию на мобильном экране.
	3. Визуализация параболической траектории неоновыми фиолетовыми точками.
	4. Отправка броска на сервер при отпускании.
	5. Верхний HUD: счётчик монет, всплывающий статус и кнопка сброса башни.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local Config = require(ReplicatedStorage:WaitForChild("DartAlleyConfig"))
local remotesFolder = ReplicatedStorage:WaitForChild("DartAlleyRemotes")
local throwDartRemote = remotesFolder:WaitForChild("ThrowDart") :: RemoteEvent
local resetRoundRemote = remotesFolder:WaitForChild("ResetRound") :: RemoteEvent
local feedbackRemote = remotesFolder:WaitForChild("FeedbackEvent") :: RemoteEvent

-- Состояние прицеливания
local isAiming = false
local activeTouchInput: InputObject? = nil
local currentAimVelocity = Vector3.new(Config.MIN_LAUNCH_SPEED, 16, 0)

-- Возвращает точку вылета дротика в плоскости Z = 0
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

-- Проецирует экранные координаты (мышь или палец) на плоскость Z = 0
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

-- Вычисляет вектор начальной скорости по экранной позиции курсора/пальца
local function computeVelocityFromScreen(screenX: number, screenY: number, isViewportCoords: boolean): Vector3
	local worldPoint = screenPosToPlayPlane(screenX, screenY, isViewportCoords)
	if not worldPoint then
		return currentAimVelocity
	end
	local origin = getThrowOrigin()
	local delta = Vector3.new(worldPoint.X - origin.X, worldPoint.Y - origin.Y, 0)
	-- Запрещаем бросать строго назад за спину
	if delta.X < 2 then
		delta = Vector3.new(2, delta.Y, 0)
	end
	return Config.ClampLaunchVelocity(delta * Config.POWER_DISTANCE_SCALE)
end

-- Пул неоновых фиолетовых точек для превью дуги полёта
local previewFolder = Instance.new("Folder")
previewFolder.Name = "DartTrajectoryPreview"
previewFolder.Parent = workspace

local previewDots: { Part } = {}
for i = 1, Config.PREVIEW_DOT_COUNT do
	local alpha = (i - 1) / math.max(1, Config.PREVIEW_DOT_COUNT - 1)
	local sizeVal = 0.62 * (1 - alpha * 0.55)

	local dot = Instance.new("Part")
	dot.Name = "Dot_" .. tostring(i)
	dot.Shape = Enum.PartType.Ball
	dot.Size = Vector3.new(sizeVal, sizeVal, sizeVal)
	dot.Color = Config.PREVIEW_COLOR
	dot.Material = Enum.Material.Neon
	dot.Anchored = true
	dot.CanCollide = false
	dot.CastShadow = false
	dot.Transparency = 1 -- скрыто до начала прицеливания
	dot.Parent = previewFolder

	table.insert(previewDots, dot)
end

local function setPreviewVisible(visible: boolean)
	for i, dot in ipairs(previewDots) do
		if visible then
			local alpha = (i - 1) / math.max(1, #previewDots - 1)
			dot.Transparency = 0.08 + alpha * 0.55
		else
			dot.Transparency = 1
		end
	end
end

local function updateTrajectoryPreview()
	local origin = getThrowOrigin()
	for i, dot in ipairs(previewDots) do
		local t = i * Config.PREVIEW_TIME_STEP
		local pos = Config.SampleTrajectory(origin, currentAimVelocity, t)
		dot.Position = pos
	end
end

-- Создаём простой верхний UI: счётчик монет и кнопка сброса башни
local function buildHud(): (TextLabel, TextLabel)
	local oldGui = playerGui:FindFirstChild("DartAlleyHUD")
	if oldGui then
		oldGui:Destroy()
	end

	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "DartAlleyHUD"
	screenGui.ResetOnSpawn = false
	screenGui.IgnoreGuiInset = false
	screenGui.Parent = playerGui

	-- Верхняя панель
	local topBar = Instance.new("Frame")
	topBar.Name = "TopBar"
	topBar.Size = UDim2.new(1, -32, 0, 56)
	topBar.Position = UDim2.new(0, 16, 0, 12)
	topBar.BackgroundTransparency = 1
	topBar.Parent = screenGui

	-- Счётчик монет (слева сверху)
	local coinPill = Instance.new("Frame")
	coinPill.Name = "CoinPill"
	coinPill.Size = UDim2.fromOffset(210, 48)
	coinPill.Position = UDim2.fromOffset(0, 4)
	coinPill.BackgroundColor3 = Color3.fromRGB(22, 24, 36)
	coinPill.BackgroundTransparency = 0.15
	coinPill.Parent = topBar

	local coinCorner = Instance.new("UICorner")
	coinCorner.CornerRadius = UDim.new(0, 12)
	coinCorner.Parent = coinPill

	local coinStroke = Instance.new("UIStroke")
	coinStroke.Color = Color3.fromRGB(255, 214, 51)
	coinStroke.Thickness = 2
	coinStroke.Parent = coinPill

	local coinLabel = Instance.new("TextLabel")
	coinLabel.Name = "CoinLabel"
	coinLabel.Size = UDim2.fromScale(1, 1)
	coinLabel.BackgroundTransparency = 1
	coinLabel.Font = Enum.Font.GothamBold
	coinLabel.TextSize = 22
	coinLabel.TextColor3 = Color3.fromRGB(255, 224, 96)
	coinLabel.Text = "Монеты: 0"
	coinLabel.Parent = coinPill

	-- Всплывающий статус в центре сверху
	local statusLabel = Instance.new("TextLabel")
	statusLabel.Name = "StatusLabel"
	statusLabel.Size = UDim2.fromOffset(300, 40)
	statusLabel.Position = UDim2.new(0.5, -150, 0, 8)
	statusLabel.BackgroundTransparency = 1
	statusLabel.Font = Enum.Font.GothamBold
	statusLabel.TextSize = 22
	statusLabel.TextColor3 = Color3.fromRGB(235, 210, 255)
	statusLabel.TextStrokeTransparency = 0.3
	statusLabel.Text = ""
	statusLabel.Parent = topBar

	-- Кнопка сброса башни / перезапуска раунда (справа сверху)
	local resetButton = Instance.new("TextButton")
	resetButton.Name = "ResetButton"
	resetButton.Size = UDim2.fromOffset(180, 48)
	resetButton.Position = UDim2.new(1, -180, 0, 4)
	resetButton.BackgroundColor3 = Color3.fromRGB(130, 62, 235)
	resetButton.Font = Enum.Font.GothamBold
	resetButton.TextSize = 18
	resetButton.TextColor3 = Color3.fromRGB(255, 255, 255)
	resetButton.Text = "Сбросить башню"
	resetButton.AutoButtonColor = true
	resetButton.Parent = topBar

	local btnCorner = Instance.new("UICorner")
	btnCorner.CornerRadius = UDim.new(0, 12)
	btnCorner.Parent = resetButton

	local btnStroke = Instance.new("UIStroke")
	btnStroke.Color = Color3.fromRGB(200, 145, 255)
	btnStroke.Thickness = 2
	btnStroke.Parent = resetButton

	resetButton.Activated:Connect(function()
		resetRoundRemote:FireServer()
	end)

	-- Подсказка снизу
	local hint = Instance.new("TextLabel")
	hint.Name = "HintLabel"
	hint.Size = UDim2.new(1, 0, 0, 32)
	hint.Position = UDim2.new(0, 0, 1, -40)
	hint.BackgroundTransparency = 1
	hint.Font = Enum.Font.GothamMedium
	hint.TextSize = 16
	hint.TextColor3 = Color3.fromRGB(220, 224, 240)
	hint.TextStrokeTransparency = 0.4
	hint.Text = "Зажми ЛКМ (или экран) чтобы прицелиться и отпусти для броска"
	hint.Parent = screenGui

	return coinLabel, statusLabel
end

local coinLabel, statusLabel = buildHud()

local function updateCoinsUI()
	local coins = (player:GetAttribute("Coins") :: number?) or 0
	coinLabel.Text = "Монеты: " .. tostring(coins)
end

updateCoinsUI()
player:GetAttributeChangedSignal("Coins"):Connect(updateCoinsUI)

-- Показ короткого текстового отклика по центру экрана
local statusNonce = 0
local function showStatus(text: string, color: Color3)
	statusNonce += 1
	local myNonce = statusNonce
	statusLabel.Text = text
	statusLabel.TextColor3 = color
	statusLabel.TextTransparency = 0
	statusLabel.TextStrokeTransparency = 0.3

	task.delay(0.9, function()
		if statusNonce ~= myNonce then
			return
		end
		TweenService:Create(
			statusLabel,
			TweenInfo.new(0.35),
			{ TextTransparency = 1, TextStrokeTransparency = 1 }
		):Play()
	end)
end

feedbackRemote.OnClientEvent:Connect(function(eventType: string, value: number)
	if eventType == "GearHit" then
		showStatus("Отскок от шестерёнки!", Color3.fromRGB(255, 165, 60))
	elseif eventType == "SegmentDestroyed" then
		showStatus(string.format("Блок разрушен! +%d монет", value), Color3.fromRGB(115, 255, 145))
	elseif eventType == "SegmentHit" then
		showStatus(string.format("Попадание! Осталось HP: %d", value), Color3.fromRGB(255, 235, 120))
	elseif eventType == "CoinCollected" then
		showStatus(string.format("Монета! +%d", value), Color3.fromRGB(255, 220, 70))
	elseif eventType == "RoundReset" then
		showStatus("Башня сброшена!", Color3.fromRGB(190, 140, 255))
	end
end)

-- Обработка ввода: ЛКМ на ПК и тап/удержание на мобильном
UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
	if gameProcessed then
		return
	end

	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		isAiming = true
		activeTouchInput = nil
		local pos = UserInputService:GetMouseLocation()
		currentAimVelocity = computeVelocityFromScreen(pos.X, pos.Y, true)
		setPreviewVisible(true)
		updateTrajectoryPreview()
	elseif input.UserInputType == Enum.UserInputType.Touch then
		isAiming = true
		activeTouchInput = input
		currentAimVelocity = computeVelocityFromScreen(input.Position.X, input.Position.Y, false)
		setPreviewVisible(true)
		updateTrajectoryPreview()
	end
end)

UserInputService.InputChanged:Connect(function(input: InputObject)
	if not isAiming then
		return
	end

	if input.UserInputType == Enum.UserInputType.MouseMovement and activeTouchInput == nil then
		local pos = UserInputService:GetMouseLocation()
		currentAimVelocity = computeVelocityFromScreen(pos.X, pos.Y, true)
	elseif input == activeTouchInput then
		currentAimVelocity = computeVelocityFromScreen(input.Position.X, input.Position.Y, false)
	end
end)

UserInputService.InputEnded:Connect(function(input: InputObject)
	if not isAiming then
		return
	end

	local isMouseRelease = input.UserInputType == Enum.UserInputType.MouseButton1 and activeTouchInput == nil
	local isTouchRelease = input == activeTouchInput

	if isMouseRelease or isTouchRelease then
		isAiming = false
		activeTouchInput = nil
		setPreviewVisible(false)
		throwDartRemote:FireServer(currentAimVelocity)
	end
end)

-- Фиксированная 2.5D камера сбоку + обновление дуги прицеливания каждый кадр
RunService.RenderStepped:Connect(function()
	local camera = workspace.CurrentCamera
	if camera then
		if camera.CameraType ~= Enum.CameraType.Scriptable then
			camera.CameraType = Enum.CameraType.Scriptable
		end
		camera.FieldOfView = Config.CAMERA_FOV
		camera.CFrame = CFrame.lookAt(Config.CAMERA_POSITION, Config.CAMERA_LOOK_AT)
	end

	if isAiming then
		if activeTouchInput == nil then
			local pos = UserInputService:GetMouseLocation()
			currentAimVelocity = computeVelocityFromScreen(pos.X, pos.Y, true)
		end
		updateTrajectoryPreview()
	end
end)
