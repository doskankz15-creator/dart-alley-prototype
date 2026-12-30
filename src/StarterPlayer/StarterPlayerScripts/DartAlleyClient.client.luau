--!strict
--[[
	DartAlleyClient (LocalScript)
	Путь в Roblox Studio: StarterPlayer/StarterPlayerScripts/DartAlleyClient

	Клиентская логика прототипа "Dart Alley" (улучшенный HUD и плавные анимации):
	1. Фиксированная 2.5D камера сбоку (Scriptable).
	2. Прицеливание по зажатию ЛКМ или касанию на мобильном экране.
	3. Превью траектории из неоновых фиолетовых точек.
	4. Красивый аркадный HUD: объёмный счётчик монет с золотой монеткой и pop-анимацией,
	   всплывающий +бонус, стильная кнопка сброса башни и аккуратная подсказка снизу.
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
local hasThrownOnce = false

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
		return currentAimVelocity
	end
	local origin = getThrowOrigin()
	local delta = Vector3.new(worldPoint.X - origin.X, worldPoint.Y - origin.Y, 0)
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
	local sizeVal = 0.65 * (1 - alpha * 0.52)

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

local function setPreviewVisible(visible: boolean)
	for i, dot in ipairs(previewDots) do
		if visible then
			local alpha = (i - 1) / math.max(1, #previewDots - 1)
			dot.Transparency = 0.05 + alpha * 0.55
		else
			dot.Transparency = 1
		end
	end
end

local function updateTrajectoryPreview()
	local origin = getThrowOrigin()
	for i, dot in ipairs(previewDots) do
		local t = i * Config.PREVIEW_TIME_STEP
		dot.Position = Config.SampleTrajectory(origin, currentAimVelocity, t)
	end
end

-- Создаём стильный аркадный HUD
local function buildHud()
	local oldGui = playerGui:FindFirstChild("DartAlleyHUD")
	if oldGui then
		oldGui:Destroy()
	end

	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "DartAlleyHUD"
	screenGui.ResetOnSpawn = false
	screenGui.IgnoreGuiInset = false
	screenGui.Parent = playerGui

	local topBar = Instance.new("Frame")
	topBar.Name = "TopBar"
	topBar.Size = UDim2.new(1, -36, 0, 72)
	topBar.Position = UDim2.new(0, 18, 0, 12)
	topBar.BackgroundTransparency = 1
	topBar.Parent = screenGui

	-- === СЧЁТЧИК МОНЕТ (левый верхний угол) ===
	local coinShadow = Instance.new("Frame")
	coinShadow.Name = "CoinShadow"
	coinShadow.Size = UDim2.fromOffset(224, 58)
	coinShadow.Position = UDim2.fromOffset(0, 8)
	coinShadow.BackgroundColor3 = Color3.fromRGB(28, 16, 8)
	coinShadow.BackgroundTransparency = 0.35
	coinShadow.Parent = topBar
	local shadowCorner = Instance.new("UICorner")
	shadowCorner.CornerRadius = UDim.new(0, 16)
	shadowCorner.Parent = coinShadow

	local coinPill = Instance.new("Frame")
	coinPill.Name = "CoinPill"
	coinPill.Size = UDim2.fromOffset(224, 56)
	coinPill.Position = UDim2.fromOffset(0, 4)
	coinPill.BackgroundColor3 = Color3.fromRGB(48, 30, 18)
	coinPill.Parent = topBar

	local coinScale = Instance.new("UIScale")
	coinScale.Scale = 1
	coinScale.Parent = coinPill

	local coinCorner = Instance.new("UICorner")
	coinCorner.CornerRadius = UDim.new(0, 16)
	coinCorner.Parent = coinPill

	local coinGrad = Instance.new("UIGradient")
	coinGrad.Rotation = 90
	coinGrad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(72, 46, 28)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(36, 22, 14)),
	})
	coinGrad.Parent = coinPill

	local coinStroke = Instance.new("UIStroke")
	coinStroke.Color = Color3.fromRGB(255, 206, 64)
	coinStroke.Thickness = 2.5
	coinStroke.Parent = coinPill

	-- Иконка золотой монетки слева внутри карточки
	local coinIcon = Instance.new("Frame")
	coinIcon.Name = "CoinIcon"
	coinIcon.Size = UDim2.fromOffset(38, 38)
	coinIcon.Position = UDim2.new(0, 10, 0.5, -19)
	coinIcon.BackgroundColor3 = Color3.fromRGB(255, 212, 54)
	coinIcon.Parent = coinPill

	local iconCorner = Instance.new("UICorner")
	iconCorner.CornerRadius = UDim.new(1, 0)
	iconCorner.Parent = coinIcon

	local iconGrad = Instance.new("UIGradient")
	iconGrad.Rotation = 45
	iconGrad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 244, 156)),
		ColorSequenceKeypoint.new(0.55, Color3.fromRGB(255, 198, 38)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(214, 134, 12)),
	})
	iconGrad.Parent = coinIcon

	local iconStroke = Instance.new("UIStroke")
	iconStroke.Color = Color3.fromRGB(255, 246, 185)
	iconStroke.Thickness = 2
	iconStroke.Parent = coinIcon

	local iconSymbol = Instance.new("TextLabel")
	iconSymbol.Size = UDim2.fromScale(1, 1)
	iconSymbol.BackgroundTransparency = 1
	iconSymbol.Font = Enum.Font.GothamBlack
	iconSymbol.TextSize = 22
	iconSymbol.TextColor3 = Color3.fromRGB(130, 72, 6)
	iconSymbol.Text = "★"
	iconSymbol.Parent = coinIcon

	-- Подпись "МОНЕТЫ"
	local coinTitle = Instance.new("TextLabel")
	coinTitle.Size = UDim2.new(1, -64, 0, 16)
	coinTitle.Position = UDim2.fromOffset(58, 6)
	coinTitle.BackgroundTransparency = 1
	coinTitle.Font = Enum.Font.GothamBold
	coinTitle.TextSize = 11
	coinTitle.TextXAlignment = Enum.TextXAlignment.Left
	coinTitle.TextColor3 = Color3.fromRGB(224, 196, 150)
	coinTitle.Text = "МОНЕТЫ"
	coinTitle.Parent = coinPill

	-- Значение счётчика
	local coinValueLabel = Instance.new("TextLabel")
	coinValueLabel.Name = "CoinValue"
	coinValueLabel.Size = UDim2.new(1, -64, 0, 30)
	coinValueLabel.Position = UDim2.fromOffset(58, 20)
	coinValueLabel.BackgroundTransparency = 1
	coinValueLabel.Font = Enum.Font.GothamBlack
	coinValueLabel.TextSize = 26
	coinValueLabel.TextXAlignment = Enum.TextXAlignment.Left
	coinValueLabel.TextColor3 = Color3.fromRGB(255, 230, 102)
	coinValueLabel.TextStrokeColor3 = Color3.fromRGB(68, 36, 8)
	coinValueLabel.TextStrokeTransparency = 0.25
	coinValueLabel.Text = "0"
	coinValueLabel.Parent = coinPill

	-- Всплывающий текст "+25" рядом со счётчиком
	local coinDeltaLabel = Instance.new("TextLabel")
	coinDeltaLabel.Name = "CoinDelta"
	coinDeltaLabel.Size = UDim2.fromOffset(90, 28)
	coinDeltaLabel.Position = UDim2.fromOffset(232, 18)
	coinDeltaLabel.BackgroundTransparency = 1
	coinDeltaLabel.Font = Enum.Font.GothamBlack
	coinDeltaLabel.TextSize = 22
	coinDeltaLabel.TextXAlignment = Enum.TextXAlignment.Left
	coinDeltaLabel.TextColor3 = Color3.fromRGB(130, 255, 148)
	coinDeltaLabel.TextStrokeTransparency = 0.2
	coinDeltaLabel.TextTransparency = 1
	coinDeltaLabel.Text = ""
	coinDeltaLabel.Parent = topBar

	-- === БАННЕР СТАТУСА ПО ЦЕНТРУ СВЕРХУ ===
	local statusBanner = Instance.new("Frame")
	statusBanner.Name = "StatusBanner"
	statusBanner.Size = UDim2.fromOffset(320, 44)
	statusBanner.Position = UDim2.new(0.5, -160, 0, 10)
	statusBanner.BackgroundColor3 = Color3.fromRGB(34, 22, 16)
	statusBanner.BackgroundTransparency = 1
	statusBanner.Parent = topBar

	local statusCorner = Instance.new("UICorner")
	statusCorner.CornerRadius = UDim.new(0, 14)
	statusCorner.Parent = statusBanner

	local statusStroke = Instance.new("UIStroke")
	statusStroke.Color = Color3.fromRGB(255, 206, 80)
	statusStroke.Thickness = 2
	statusStroke.Transparency = 1
	statusStroke.Parent = statusBanner

	local statusLabel = Instance.new("TextLabel")
	statusLabel.Name = "StatusLabel"
	statusLabel.Size = UDim2.fromScale(1, 1)
	statusLabel.BackgroundTransparency = 1
	statusLabel.Font = Enum.Font.GothamBlack
	statusLabel.TextSize = 20
	statusLabel.TextColor3 = Color3.fromRGB(255, 240, 200)
	statusLabel.TextStrokeTransparency = 1
	statusLabel.TextTransparency = 1
	statusLabel.Text = ""
	statusLabel.Parent = statusBanner

	-- === КНОПКА СБРОСА БАШНИ (правый верхний угол) ===
	local resetShadow = Instance.new("Frame")
	resetShadow.Name = "ResetShadow"
	resetShadow.Size = UDim2.fromOffset(204, 56)
	resetShadow.Position = UDim2.new(1, -204, 0, 9)
	resetShadow.BackgroundColor3 = Color3.fromRGB(64, 24, 122)
	resetShadow.Parent = topBar
	local resetShadowCorner = Instance.new("UICorner")
	resetShadowCorner.CornerRadius = UDim.new(0, 16)
	resetShadowCorner.Parent = resetShadow

	local resetButton = Instance.new("TextButton")
	resetButton.Name = "ResetButton"
	resetButton.Size = UDim2.fromOffset(204, 54)
	resetButton.Position = UDim2.new(1, -204, 0, 4)
	resetButton.BackgroundColor3 = Color3.fromRGB(142, 62, 240)
	resetButton.Text = ""
	resetButton.AutoButtonColor = false
	resetButton.Parent = topBar

	local btnCorner = Instance.new("UICorner")
	btnCorner.CornerRadius = UDim.new(0, 16)
	btnCorner.Parent = resetButton

	local btnBg = Instance.new("Frame")
	btnBg.Name = "GradientBg"
	btnBg.Size = UDim2.fromScale(1, 1)
	btnBg.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	btnBg.BorderSizePixel = 0
	btnBg.ZIndex = 1
	btnBg.Parent = resetButton

	local btnBgCorner = Instance.new("UICorner")
	btnBgCorner.CornerRadius = UDim.new(0, 16)
	btnBgCorner.Parent = btnBg

	local btnGrad = Instance.new("UIGradient")
	btnGrad.Rotation = 90
	btnGrad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(178, 96, 255)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(112, 42, 218)),
	})
	btnGrad.Parent = btnBg

	local btnStroke = Instance.new("UIStroke")
	btnStroke.Color = Color3.fromRGB(238, 204, 255)
	btnStroke.Thickness = 2.2
	btnStroke.Parent = resetButton

	local btnLabel = Instance.new("TextLabel")
	btnLabel.Name = "Label"
	btnLabel.Size = UDim2.fromScale(1, 1)
	btnLabel.BackgroundTransparency = 1
	btnLabel.ZIndex = 2
	btnLabel.Font = Enum.Font.GothamBlack
	btnLabel.TextSize = 18
	btnLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
	btnLabel.TextStrokeColor3 = Color3.fromRGB(48, 16, 94)
	btnLabel.TextStrokeTransparency = 0.2
	btnLabel.Text = "Сбросить башню"
	btnLabel.Parent = resetButton

	resetButton.MouseButton1Down:Connect(function()
		resetButton.Position = UDim2.new(1, -204, 0, 7)
	end)
	resetButton.MouseButton1Up:Connect(function()
		resetButton.Position = UDim2.new(1, -204, 0, 4)
	end)
	resetButton.MouseLeave:Connect(function()
		resetButton.Position = UDim2.new(1, -204, 0, 4)
	end)
	resetButton.Activated:Connect(function()
		resetRoundRemote:FireServer()
	end)

	-- === АККУРАТНАЯ ПЛАШКА ПОДСКАЗКИ СНИЗУ ===
	local hintPill = Instance.new("Frame")
	hintPill.Name = "HintPill"
	hintPill.Size = UDim2.fromOffset(490, 36)
	hintPill.Position = UDim2.new(0.5, -245, 1, -48)
	hintPill.BackgroundColor3 = Color3.fromRGB(28, 18, 12)
	hintPill.BackgroundTransparency = 0.3
	hintPill.Parent = screenGui

	local hintCorner = Instance.new("UICorner")
	hintCorner.CornerRadius = UDim.new(1, 0)
	hintCorner.Parent = hintPill

	local hintStroke = Instance.new("UIStroke")
	hintStroke.Color = Color3.fromRGB(205, 145, 85)
	hintStroke.Thickness = 1.5
	hintStroke.Transparency = 0.4
	hintStroke.Parent = hintPill

	local hintLabel = Instance.new("TextLabel")
	hintLabel.Size = UDim2.fromScale(1, 1)
	hintLabel.BackgroundTransparency = 1
	hintLabel.Font = Enum.Font.GothamBold
	hintLabel.TextSize = 15
	hintLabel.TextColor3 = Color3.fromRGB(246, 232, 206)
	hintLabel.Text = "🎯  Зажми ЛКМ (или экран) чтобы прицелиться и отпусти для броска"
	hintLabel.Parent = hintPill

	return {
		CoinValue = coinValueLabel,
		CoinScale = coinScale,
		CoinDelta = coinDeltaLabel,
		StatusBanner = statusBanner,
		StatusStroke = statusStroke,
		StatusLabel = statusLabel,
		HintPill = hintPill,
		HintLabel = hintLabel,
	}
end

local hud = buildHud()
local lastDisplayedCoins = (player:GetAttribute("Coins") :: number?) or 0
hud.CoinValue.Text = tostring(lastDisplayedCoins)

local function animateCoinGain(delta: number)
	-- Pop-анимация карточки счётчика
	hud.CoinScale.Scale = 1.16
	TweenService:Create(
		hud.CoinScale,
		TweenInfo.new(0.28, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
		{ Scale = 1 }
	):Play()

	if delta > 0 then
		hud.CoinDelta.Text = "+" .. tostring(delta)
		hud.CoinDelta.Position = UDim2.fromOffset(232, 24)
		hud.CoinDelta.TextTransparency = 0
		hud.CoinDelta.TextStrokeTransparency = 0.2
		TweenService:Create(
			hud.CoinDelta,
			TweenInfo.new(0.75, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{
				Position = UDim2.fromOffset(232, 2),
				TextTransparency = 1,
				TextStrokeTransparency = 1,
			}
		):Play()
	end
end

player:GetAttributeChangedSignal("Coins"):Connect(function()
	local newCoins = (player:GetAttribute("Coins") :: number?) or 0
	local delta = newCoins - lastDisplayedCoins
	lastDisplayedCoins = newCoins
	hud.CoinValue.Text = tostring(newCoins)
	if delta > 0 then
		animateCoinGain(delta)
	end
end)

-- Всплывающий баннер-статус по центру сверху
local statusNonce = 0
local function showStatus(text: string, accentColor: Color3)
	statusNonce += 1
	local myNonce = statusNonce

	hud.StatusLabel.Text = text
	hud.StatusLabel.TextColor3 = accentColor
	hud.StatusStroke.Color = accentColor

	hud.StatusBanner.BackgroundTransparency = 0.22
	hud.StatusStroke.Transparency = 0.15
	hud.StatusLabel.TextTransparency = 0
	hud.StatusLabel.TextStrokeTransparency = 0.35

	task.delay(0.95, function()
		if statusNonce ~= myNonce then
			return
		end
		local info = TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
		TweenService:Create(hud.StatusBanner, info, { BackgroundTransparency = 1 }):Play()
		TweenService:Create(hud.StatusStroke, info, { Transparency = 1 }):Play()
		TweenService:Create(hud.StatusLabel, info, { TextTransparency = 1, TextStrokeTransparency = 1 }):Play()
	end)
end

feedbackRemote.OnClientEvent:Connect(function(eventType: string, value: number)
	if eventType == "GearHit" then
		showStatus("⚡ Отскок от шестерёнки!", Color3.fromRGB(255, 174, 72))
	elseif eventType == "SegmentDestroyed" then
		showStatus(string.format("💥 Блок разрушен! +%d монет", value), Color3.fromRGB(122, 255, 152))
	elseif eventType == "SegmentHit" then
		showStatus(string.format("🎯 Попадание! Осталось HP: %d", value), Color3.fromRGB(255, 232, 118))
	elseif eventType == "CoinCollected" then
		showStatus(string.format("★ Монета собрана! +%d", value), Color3.fromRGB(255, 222, 74))
	elseif eventType == "RoundReset" then
		showStatus("Башня восстановлена!", Color3.fromRGB(210, 158, 255))
	end
end)

-- Обработка ввода (ПК и мобильные)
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

		if not hasThrownOnce then
			hasThrownOnce = true
			TweenService:Create(hud.HintPill, TweenInfo.new(0.6), { BackgroundTransparency = 0.72 }):Play()
			TweenService:Create(hud.HintLabel, TweenInfo.new(0.6), { TextTransparency = 0.45 }):Play()
		end
	end
end)

-- Фиксированная 2.5D камера сбоку + обновление дуги прицеливания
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
