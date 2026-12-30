--!strict
--[[
	SoundManager (ModuleScript)
	Путь в Roblox Studio: ReplicatedStorage/SoundManager

	Клиентский менеджер звуков для "Dart Alley":
	- Единая таблица CONFIG.Sounds с рабочими бесплатными ассетами из Creator Store
	  (ProSoundEffects / APMOfficial — легко заменить на свои SoundId).
	- Повышение PlaybackSpeed (+0.08 за уровень комбо) при серии попаданий.
	- Поддержка Mute и общей громкости (MasterVolume 0..1).
]]

local SoundService = game:GetService("SoundService")
local Debris = game:GetService("Debris")

export type SoundSpec = {
	SoundId: string,
	Volume: number,
	PlaybackSpeed: number,
}

local CONFIG = {
	MasterVolume = 0.85,
	Muted = false,
	ComboPitchStep = 0.08,
	MaxComboPitchSteps = 8,

	-- Все SoundId вынесены в одну таблицу (официальные бесплатные SFX из Creator Store)
	Sounds = {
		AimTick = {
			SoundId = "rbxassetid://9113263454", -- ProSoundEffects Pop (короткий тихий щелчок)
			Volume = 0.16,
			PlaybackSpeed = 2.0,
		},
		ThrowWhoosh = {
			SoundId = "rbxassetid://9119467553", -- ProSoundEffects Whoosh
			Volume = 0.42,
			PlaybackSpeed = 1.45,
		},
		TargetHit = {
			SoundId = "rbxassetid://9113263454", -- ProSoundEffects Pop Hit
			Volume = 0.55,
			PlaybackSpeed = 1.05,
		},
		BullseyeCrit = {
			SoundId = "rbxassetid://9047227065", -- APMOfficial Bright Hit
			Volume = 0.65,
			PlaybackSpeed = 1.3,
		},
		GearClang = {
			SoundId = "rbxassetid://9119072660", -- ProSoundEffects Metal Clang
			Volume = 0.58,
			PlaybackSpeed = 1.15,
		},
		Explosion = {
			SoundId = "rbxassetid://9116524438", -- ProSoundEffects Heavy Impact
			Volume = 0.72,
			PlaybackSpeed = 0.72,
		},
		CoinPickup = {
			SoundId = "rbxassetid://9047227058", -- APMOfficial Bright Pop
			Volume = 0.5,
			PlaybackSpeed = 1.4,
		},
		UiClick = {
			SoundId = "rbxassetid://9113263454", -- Короткий клик UI
			Volume = 0.28,
			PlaybackSpeed = 1.75,
		},
		LevelComplete = {
			SoundId = "rbxassetid://1839881844", -- APMOfficial Victory Fanfare Sting
			Volume = 0.65,
			PlaybackSpeed = 1.0,
		},
	} :: { [string]: SoundSpec },
}

local SoundManager = {}
SoundManager.CONFIG = CONFIG

local soundFolder = SoundService:FindFirstChild("DartAlleySFX") :: Folder?
if not soundFolder then
	soundFolder = Instance.new("Folder")
	soundFolder.Name = "DartAlleySFX"
	soundFolder.Parent = SoundService
end

local isMuted = CONFIG.Muted
local masterVolume = CONFIG.MasterVolume

function SoundManager.IsMuted(): boolean
	return isMuted
end

function SoundManager.SetMuted(muted: boolean)
	isMuted = muted
end

function SoundManager.GetMasterVolume(): number
	return masterVolume
end

function SoundManager.SetMasterVolume(volume: number)
	masterVolume = math.clamp(volume, 0, 1)
end

-- Проигрывает звук по имени из CONFIG.Sounds
function SoundManager.Play(soundName: string, pitchOffset: number?, volumeScale: number?)
	if isMuted or masterVolume <= 0.001 then
		return
	end

	local spec = CONFIG.Sounds[soundName]
	if not spec or spec.SoundId == "" then
		return
	end

	local sound = Instance.new("Sound")
	sound.Name = soundName
	sound.SoundId = spec.SoundId
	sound.Volume = spec.Volume * masterVolume * (volumeScale or 1)
	sound.PlaybackSpeed = math.clamp(spec.PlaybackSpeed + (pitchOffset or 0), 0.35, 3.0)
	sound.Parent = soundFolder

	sound.Ended:Connect(function()
		if sound.Parent then
			sound:Destroy()
		end
	end)

	sound:Play()
	Debris:AddItem(sound, 4.0)
end

-- Проигрывает звук попадания по мишени с ростом тона от комбо (+0.08 за уровень)
function SoundManager.PlayTargetHit(comboLevel: number)
	local steps = math.clamp(comboLevel - 1, 0, CONFIG.MaxComboPitchSteps)
	SoundManager.Play("TargetHit", steps * CONFIG.ComboPitchStep)
end

return SoundManager
