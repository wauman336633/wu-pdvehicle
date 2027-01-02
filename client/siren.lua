-- ============================================================================
-- wu-pdvehicle | Lightweight Hybrid 3D Siren Manager (Native + Custom 3D Audio)
-- 1. ロール別サイレン分離（police / ems / 追加ロールごとに個別定義可能）
-- 2. type = 'native' : GTA V バニラ音声 / カスタム .awc バンク (PlaySoundFromEntity)
-- 3. type = 'audio'  : assets/sounds/ 内の .ogg / .wav / .mp3 を内蔵 3D Web Audio で再生
-- 4. 距離カリング＆再生中0台時は更新ループ完全停止（0.00ms アイドル）
-- ============================================================================

PdSiren = {}

local DEG2RAD = math.pi / 180.0
local math_cos = math.cos
local math_sin = math.sin
local math_sqrt = math.sqrt
local math_min = math.min
local math_max = math.max

local activeSounds = {} -- [vehicleHandle] = { mode, key, role, tone, id?, file?, volume?, maxDist?, loop? }
local loadedBanks = {}  -- [bankName] = true
local audioUpdateRunning = false
local lastSentNonEmpty = false

local function isTruthy(v)
    return v == true or v == 1
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function getSirenMode(spec)
    if type(spec) ~= 'table' then return nil end
    if spec.type == 'audio' or (spec.type == nil and type(spec.file) == 'string' and spec.file ~= '') then
        if type(spec.file) == 'string' and spec.file ~= '' then
            return 'audio'
        end
        return nil
    end
    if type(spec.audioName) == 'string' and spec.audioName ~= '' then
        return 'native'
    end
    return nil
end

local function ensureAudioBank(bankName)
    if type(bankName) ~= 'string' or bankName == '' then return end
    if loadedBanks[bankName] then return end
    RequestScriptAudioBank(bankName, false)
    loadedBanks[bankName] = true
end

local function countActiveAudioSounds()
    local count = 0
    for _, entry in pairs(activeSounds) do
        if entry.mode == 'audio' then
            count = count + 1
        end
    end
    return count
end

---GTA V の SFX 音量設定 (0..10) を 0.0..1.0 に正規化して取得
local function getGtaSfxScale()
    if type(GetProfileSetting) ~= 'function' then return 1.0 end
    local ok, raw = pcall(GetProfileSetting, 300)
    if not ok then return 1.0 end
    local n = tonumber(raw)
    if not n or n < 0 or n > 10 then return 1.0 end
    return n / 10.0
end

---全カスタム音声サイレンの3D音量・左右パン・ローパスを計算して NUI へ一括送信
local function pushAudioFrame()
    local items = {}
    local audioCfg = Config.SirenAudio or {}
    local masterVol = clamp(tonumber(audioCfg.MasterVolume) or 0.70, 0.0, 1.0)
    local refDist = math_max(1.0, tonumber(audioCfg.RefDistance) or 10.0)
    local rolloff = math_max(0.1, tonumber(audioCfg.RolloffFactor) or 1.6)
    local sameVehMult = clamp(tonumber(audioCfg.SameVehicleMult) or 0.45, 0.0, 1.0)
    local insideVehMult = clamp(tonumber(audioCfg.InsideVehicleMult) or 0.60, 0.0, 1.0)
    local lpMax = tonumber(audioCfg.LowpassMaxHz) or 16000
    local lpMin = tonumber(audioCfg.LowpassMinHz) or 2400
    local lpInside = tonumber(audioCfg.LowpassInsideHz) or 4200

    local paused = isTruthy(IsPauseMenuActive())
    local sfxScale = getGtaSfxScale()

    local cam = GetFinalRenderedCamCoord()
    local camX, camY, camZ = cam.x, cam.y, cam.z
    local camRot = GetFinalRenderedCamRot(2)
    local radZ = camRot.z * DEG2RAD
    local cRx, cRy = math_cos(radZ), math_sin(radZ)

    local ped = PlayerPedId()
    local myVeh = GetVehiclePedIsIn(ped, false)

    for veh, entry in pairs(activeSounds) do
        if entry.mode == 'audio' then
            if DoesEntityExist(veh) then
                local vPos = GetEntityCoords(veh)
                local dx = vPos.x - camX
                local dy = vPos.y - camY
                local dz = vPos.z - camZ
                local dist = math_sqrt(dx * dx + dy * dy + dz * dz)
                local maxDist = math_max(refDist + 1.0, entry.maxDist or 110.0)

                local vol = 0.0
                local pan = 0.0
                local cutoff = lpMax

                if not paused and dist < maxDist then
                    local atten = 1.0
                    if dist > refDist then
                        local inv = refDist / (refDist + rolloff * (dist - refDist))
                        local fadeZone = math_max(5.0, maxDist * 0.15)
                        local edgeFade = math_min(1.0, (maxDist - dist) / fadeZone)
                        atten = inv * edgeFade
                    end

                    local envMult = 1.0
                    local distT = clamp((dist - refDist) / math_max(1.0, maxDist - refDist), 0.0, 1.0)
                    cutoff = lpMax - (lpMax - lpMin) * (distT ^ 0.7)

                    if myVeh ~= 0 and myVeh == veh then
                        envMult = sameVehMult
                        pan = 0.0
                        cutoff = math_min(cutoff, lpInside)
                    else
                        if myVeh ~= 0 then
                            envMult = insideVehMult
                            cutoff = math_min(cutoff, lpInside)
                        end
                        if dist > 1.5 then
                            local horizDist = math_sqrt(dx * dx + dy * dy)
                            if horizDist > 0.05 then
                                local dotR = (dx / horizDist) * cRx + (dy / horizDist) * cRy
                                local panStrength = math_min(1.0, (dist - 1.5) / 6.0) * 0.85
                                pan = clamp(dotR * panStrength, -0.85, 0.85)
                            end
                        end
                    end

                    vol = clamp(masterVol * (entry.volume or 0.85) * sfxScale * envMult * atten, 0.0, 1.0)
                end

                items[#items + 1] = {
                    id = tostring(veh),
                    file = entry.file,
                    loop = entry.loop ~= false,
                    volume = vol,
                    pan = pan,
                    cutoff = cutoff,
                }
            else
                activeSounds[veh] = nil
            end
        end
    end

    if #items > 0 or lastSentNonEmpty then
        lastSentNonEmpty = (#items > 0)
        SendNUIMessage({
            action = 'siren_audio_frame',
            items = items,
        })
    end

    return #items
end

---カスタム音声の3D空間更新ループ（対象0台で即終了 -> 0.00ms アイドル）
local function ensureAudioUpdateLoop()
    if audioUpdateRunning then return end
    if countActiveAudioSounds() == 0 then return end

    audioUpdateRunning = true
    CreateThread(function()
        local interval = math_max(30, tonumber(Config.SirenAudio and Config.SirenAudio.UpdateIntervalMs) or 60)
        while true do
            local remaining = pushAudioFrame()
            if remaining == 0 then
                break
            end
            Wait(interval)
        end
        audioUpdateRunning = false
    end)
end

---指定車両のサイレンを即座に停止・解放する
---@param veh number
---@param skipPush? boolean
function PdSiren.Stop(veh, skipPush)
    local entry = activeSounds[veh]
    if not entry then return end

    local wasAudio = (entry.mode == 'audio')
    if entry.mode == 'native' and entry.id ~= nil then
        StopSound(entry.id)
        ReleaseSoundId(entry.id)
    end
    activeSounds[veh] = nil

    if wasAudio and not skipPush then
        pushAudioFrame()
    end
end

---指定車両のサイレン状態を同期する（スキャンサイクルから呼び出し）
---@param veh number 車両エンティティハンドル
---@param shouldPlay boolean 再生すべきか
---@param toneIdx number トーン番号 (1..N)
---@param roleId? string 車両ロールID ('police' | 'ems' | ...)
function PdSiren.Sync(veh, shouldPlay, toneIdx, roleId)
    if not shouldPlay or not veh or veh == 0 or not DoesEntityExist(veh) then
        if activeSounds[veh] then
            PdSiren.Stop(veh)
        end
        return
    end

    local resolvedRole = (type(roleId) == 'string' and roleId ~= '') and roleId or Config.GetDefaultRoleId()
    local spec, normalizedTone = Config.GetSirenSpec(resolvedRole, toneIdx)
    local mode = getSirenMode(spec)
    if not spec or not mode then
        if activeSounds[veh] then
            PdSiren.Stop(veh)
        end
        return
    end

    local specKey = ('%s:%s:%d:%s'):format(mode, resolvedRole, normalizedTone, tostring(spec.file or spec.audioName or ''))
    local current = activeSounds[veh]
    if current and current.key == specKey then
        -- 既に同一ロール・同一トーンで再生中なら何もしない
        return
    end

    -- ロール切替・トーン切替・新規開始
    if current then
        PdSiren.Stop(veh, true)
    end

    if mode == 'native' then
        if spec.audioBank then
            ensureAudioBank(spec.audioBank)
        end
        local soundId = GetSoundId()
        if soundId == -1 then
            Bridge.Debug('PdSiren: GetSoundId returned -1 (sound pool exhausted)')
            return
        end

        local audioRef = (spec.audioRef and spec.audioRef ~= 0) and spec.audioRef or 0
        PlaySoundFromEntity(soundId, spec.audioName, veh, audioRef, false, 0)
        activeSounds[veh] = {
            mode = 'native',
            key = specKey,
            role = resolvedRole,
            tone = normalizedTone,
            id = soundId,
        }
        if lastSentNonEmpty then
            pushAudioFrame()
        end
    else
        local defaultMaxDist = tonumber(Config.Performance and Config.Performance.MaxSirenDistance) or 110.0
        activeSounds[veh] = {
            mode = 'audio',
            key = specKey,
            role = resolvedRole,
            tone = normalizedTone,
            file = spec.file,
            volume = clamp(tonumber(spec.volume) or 0.85, 0.0, 1.0),
            maxDist = tonumber(spec.maxDistance) or defaultMaxDist,
            loop = spec.loop ~= false,
        }
        pushAudioFrame()
        ensureAudioUpdateLoop()
    end
end

---存在しない車両や範囲外になった車両のサイレンを回収する
---@param validSet table<number, boolean>
function PdSiren.Prune(validSet)
    local removedAudio = false
    for veh, entry in pairs(activeSounds) do
        if not validSet[veh] or not DoesEntityExist(veh) then
            if entry.mode == 'audio' then
                removedAudio = true
            end
            PdSiren.Stop(veh, true)
        end
    end
    if removedAudio then
        pushAudioFrame()
    end
end

---リソース停止時に全サウンドIDとカスタム音声を確実に解放する
function PdSiren.StopAll()
    for veh, _ in pairs(activeSounds) do
        PdSiren.Stop(veh, true)
    end
    if lastSentNonEmpty then
        lastSentNonEmpty = false
        SendNUIMessage({
            action = 'siren_audio_stop_all',
        })
    end
end
