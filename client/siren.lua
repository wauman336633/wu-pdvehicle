-- ============================================================================
-- wu-pdvehicle | Lightweight 3D Police Siren Manager
-- 距離カリング＆確実な SoundId 解放によりリーク・負荷ゼロを維持します
-- ============================================================================

PdSiren = {}

local activeSounds = {} -- [vehicleHandle] = { id = soundId, tone = number }

local function getSirenSpec(toneIdx)
    local sirens = Config.Sirens or {}
    local idx = tonumber(toneIdx) or 1
    if idx < 1 or idx > #sirens then idx = 1 end
    return sirens[idx], idx
end

---指定車両のサイレンを即座に停止・解放する
---@param veh number
function PdSiren.Stop(veh)
    local entry = activeSounds[veh]
    if not entry then return end
    StopSound(entry.id)
    ReleaseSoundId(entry.id)
    activeSounds[veh] = nil
end

---指定車両のサイレン状態を同期する（スキャンサイクルから呼び出し）
---@param veh number 車両エンティティハンドル
---@param shouldPlay boolean 再生すべきか
---@param toneIdx number トーン番号 (1..N)
function PdSiren.Sync(veh, shouldPlay, toneIdx)
    if not shouldPlay or not veh or veh == 0 or not DoesEntityExist(veh) then
        if activeSounds[veh] then
            PdSiren.Stop(veh)
        end
        return
    end

    local spec, normalizedTone = getSirenSpec(toneIdx)
    if not spec or not spec.audioName then
        if activeSounds[veh] then
            PdSiren.Stop(veh)
        end
        return
    end

    local current = activeSounds[veh]
    if current and current.tone == normalizedTone then
        -- 既に同一トーンで再生中なら何もしない
        return
    end

    -- トーン切替または新規開始
    if current then
        StopSound(current.id)
        ReleaseSoundId(current.id)
        activeSounds[veh] = nil
    end

    local soundId = GetSoundId()
    if soundId == -1 then
        Bridge.Debug('PdSiren: GetSoundId returned -1 (sound pool exhausted)')
        return
    end

    local audioRef = (spec.audioRef and spec.audioRef ~= 0) and spec.audioRef or 0
    PlaySoundFromEntity(soundId, spec.audioName, veh, audioRef, false, 0)
    activeSounds[veh] = {
        id = soundId,
        tone = normalizedTone,
    }
end

---存在しない車両や範囲外になった車両のサイレンを回収する
---@param validSet table<number, boolean>
function PdSiren.Prune(validSet)
    for veh, _ in pairs(activeSounds) do
        if not validSet[veh] or not DoesEntityExist(veh) then
            PdSiren.Stop(veh)
        end
    end
end

---リソース停止時に全サウンドIDを確実に解放する
function PdSiren.StopAll()
    for veh, _ in pairs(activeSounds) do
        PdSiren.Stop(veh)
    end
end
