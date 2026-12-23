-- ============================================================================
-- wu-pdvehicle | Client Main (Commands, Keybinds, Paint Sync, NUI, Auto-Sync)
-- ============================================================================

local uiOpen = false
local editingVeh = 0
local editingPreOpenPaint = nil -- キャンセル時に開く直前へ戻すための塗装
local editingOrigPaint = nil    -- 初回PD化前の本来の塗装（original選択・解除時の復元先）
local editingDraft = nil
local editingTestLights = false

local syncedNetIds = {} -- サーバーへの重複sync問い合わせ防止キャッシュ
local paintAppliedNet = {} -- [netId] = paintPresetId
local exitWatchVeh = 0 -- 降車検知スレッド（点灯中の自車のみ監視、通常0ms）

-- ============================================================================
-- ペイント取得・適用・元色復元（ナンバープレートは絶対に触らない）
-- ============================================================================

local function captureVehiclePaint(veh)
    local p, s = GetVehicleColours(veh)
    local pearl, wheel = GetVehicleExtraColours(veh)
    local info = {
        p = p,
        s = s,
        pearl = pearl,
        wheel = wheel,
    }
    if GetIsVehiclePrimaryColourCustom(veh) then
        local r, g, b = GetVehicleCustomPrimaryColour(veh)
        info.cp = { r, g, b }
    end
    if GetIsVehicleSecondaryColourCustom(veh) then
        local r, g, b = GetVehicleCustomSecondaryColour(veh)
        info.cs = { r, g, b }
    end
    return info
end

local function restoreVehiclePaint(veh, origPaint)
    if not veh or veh == 0 or not DoesEntityExist(veh) or type(origPaint) ~= 'table' then return end
    ClearVehicleCustomPrimaryColour(veh)
    ClearVehicleCustomSecondaryColour(veh)
    SetVehicleColours(veh, tonumber(origPaint.p) or 0, tonumber(origPaint.s) or 0)
    SetVehicleExtraColours(veh, tonumber(origPaint.pearl) or 0, tonumber(origPaint.wheel) or 0)
    if type(origPaint.cp) == 'table' and #origPaint.cp == 3 then
        SetVehicleCustomPrimaryColour(veh, origPaint.cp[1], origPaint.cp[2], origPaint.cp[3])
    end
    if type(origPaint.cs) == 'table' and #origPaint.cs == 3 then
        SetVehicleCustomSecondaryColour(veh, origPaint.cs[1], origPaint.cs[2], origPaint.cs[3])
    end
end

local function findPaintPreset(presetId)
    for i = 1, #Config.PaintPresets do
        if Config.PaintPresets[i].id == presetId then
            return Config.PaintPresets[i]
        end
    end
    return nil
end

local function applyPaintPreset(veh, presetId, origPaintFallback)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return end
    if presetId == 'original' then
        if origPaintFallback then
            restoreVehiclePaint(veh, origPaintFallback)
        end
        return
    end

    local preset = findPaintPreset(presetId)
    if not preset then return end

    ClearVehicleCustomPrimaryColour(veh)
    ClearVehicleCustomSecondaryColour(veh)
    local _, wheel = GetVehicleExtraColours(veh)
    SetVehicleColours(veh, preset.primary or 0, preset.secondary or 0)
    SetVehicleExtraColours(veh, preset.pearlescent or 0, wheel)
end

-- ============================================================================
-- デフォルトドラフト生成 & 権限チェック
-- ============================================================================

local function buildDefaultConfig()
    local d = Config.Decals.Defaults or {}
    return {
        enabled = true,
        paint = 'original',
        lb = { x = 0.0, y = 0.0, z = 0.0 },
        dc = {
            color   = Config.Decals.DefaultColor or 'white',
            scale   = d.scale or 1.0,
            ld      = d.ld ~= false,
            rd      = d.rd ~= false,
            hd      = d.hd == true,
            rr      = d.rr ~= false,
            sideZ   = 0.0,
            sideY   = 0.0,
            sideOut = 0.0,
            hoodZ   = 0.0,
            hoodY   = 0.0,
            rearZ   = 0.0,
            rearOut = 0.0,
        },
    }
end

local function cloneTable(t)
    if type(t) ~= 'table' then return t end
    local copy = {}
    for k, v in pairs(t) do
        copy[k] = cloneTable(v)
    end
    return copy
end

local function clientHasAllowedJob(requireDuty)
    if Bridge.FrameworkName == 'standalone' then
        return Config.StandaloneAllowAll ~= false
    end

    local pd = Bridge.Framework.GetPlayerData()
    local job = pd and pd.job
    if not job then return false end

    local currentName = tostring(job.name or ''):lower()
    local currentGrade = tonumber(job.grade) or 0
    local matched = false

    for k, v in pairs(Config.AllowedJobs or {}) do
        if type(k) == 'string' then
            if currentName == k:lower() and currentGrade >= (tonumber(v) or 0) then
                matched = true
                break
            end
        elseif type(v) == 'string' then
            if currentName == v:lower() then
                matched = true
                break
            end
        end
    end

    if not matched then return false end
    if requireDuty and job.onduty == false then return false end
    return true
end

-- ============================================================================
-- NUI 開閉 & リアルタイムプレビュー制御
-- ============================================================================

local function closePanel(revertPreview)
    if not uiOpen then return end
    uiOpen = false
    SetNuiFocus(false, false)
    SetNuiFocusKeepInput(false)

    if revertPreview and editingVeh ~= 0 and DoesEntityExist(editingVeh) then
        if editingPreOpenPaint then
            restoreVehiclePaint(editingVeh, editingPreOpenPaint)
        end
    end

    editingVeh = 0
    editingPreOpenPaint = nil
    editingOrigPaint = nil
    editingDraft = nil
    editingTestLights = false
    PdRenderer.SetPreview(0, nil, false)

    SendNUIMessage({ action = 'close' })
end

local function openPanel()
    if uiOpen then
        closePanel(true)
        return
    end

    local ped = PlayerPedId()
    local veh = GetVehiclePedIsIn(ped, false)
    if veh == 0 or not DoesEntityExist(veh) then
        Bridge.UI.Notify(L('error_not_in_vehicle'), 'error')
        return
    end
    if GetPedInVehicleSeat(veh, -1) ~= ped then
        Bridge.UI.Notify(L('error_not_driver'), 'error')
        return
    end

    local vehClass = GetVehicleClass(veh)
    if Config.DisallowedClasses and Config.DisallowedClasses[vehClass] then
        Bridge.UI.Notify(L('error_disallowed_class'), 'error')
        return
    end

    if not clientHasAllowedJob(Config.RequireDuty == true) then
        Bridge.UI.Notify(L('error_no_job'), 'error')
        return
    end

    if Hooks and Hooks.CanOpenPanel and not Hooks.CanOpenPanel(veh) then
        return
    end

    local netId = NetworkGetNetworkIdFromEntity(veh)
    local res = Bridge.Callback.Await('wu-pdvehicle:openPanel', netId)
    if type(res) ~= 'table' or not res.ok then
        local errKey = (type(res) == 'table' and res.error) or 'error_no_job'
        Bridge.UI.Notify(L(errKey), 'error')
        return
    end

    editingVeh = veh
    editingPreOpenPaint = captureVehiclePaint(veh)
    editingOrigPaint = res.origPaint or editingPreOpenPaint
    editingTestLights = false

    local draft = res.record and cloneTable(res.record) or buildDefaultConfig()
    draft.enabled = true
    editingDraft = draft

    local modelHash = GetEntityModel(veh)
    local displayName = GetLabelText(GetDisplayNameFromVehicleModel(modelHash))
    if not displayName or displayName == 'NULL' then
        displayName = GetDisplayNameFromVehicleModel(modelHash) or 'Vehicle'
    end

    local paintPresetsPayload = {}
    for i = 1, #Config.PaintPresets do
        local p = Config.PaintPresets[i]
        paintPresetsPayload[#paintPresetsPayload + 1] = {
            id = p.id,
            label = L(p.labelKey),
            desc = L(p.descKey),
        }
    end

    uiOpen = true
    SetNuiFocus(true, true)
    SetNuiFocusKeepInput(false)

    -- 初期プレビュー反映
    PdRenderer.SetPreview(editingVeh, editingDraft, false)

    SendNUIMessage({
        action = 'open',
        theme = Config.UITheme,
        locales = GetLocaleTable(),
        vehicle = {
            plate = res.plate,
            model = displayName,
            hasRecord = res.hasRecord == true,
        },
        config = editingDraft,
        paintPresets = paintPresetsPayload,
        limits = {
            lb = Config.Lightbar.OffsetLimits,
            dc = Config.Decals.Limits,
        },
    })
end

-- ============================================================================
-- NUI コールバック
-- ============================================================================

RegisterNUICallback('close', function(_, cb)
    closePanel(true)
    cb({ ok = true })
end)

RegisterNUICallback('preview', function(data, cb)
    if not uiOpen or editingVeh == 0 or not DoesEntityExist(editingVeh) then
        cb({ ok = false })
        return
    end

    if type(data) == 'table' then
        if type(data.config) == 'table' then
            editingDraft = data.config
            editingDraft.enabled = true
            applyPaintPreset(editingVeh, editingDraft.paint, editingOrigPaint)
        end
        if data.testLights ~= nil then
            editingTestLights = data.testLights == true
        end
        PdRenderer.SetPreview(editingVeh, editingDraft, editingTestLights)
    end
    cb({ ok = true })
end)

RegisterNUICallback('save', function(data, cb)
    if not uiOpen or editingVeh == 0 or not DoesEntityExist(editingVeh) then
        cb({ ok = false })
        return
    end

    local payload = (type(data) == 'table' and type(data.config) == 'table') and data.config or editingDraft
    payload.origPaint = editingOrigPaint

    local veh = editingVeh
    local netId = NetworkGetNetworkIdFromEntity(veh)
    local res = Bridge.Callback.Await('wu-pdvehicle:saveConfig', netId, payload)

    if type(res) ~= 'table' or not res.ok then
        local errKey = (type(res) == 'table' and res.error) or 'error_save_failed'
        Bridge.UI.Notify(L(errKey), 'error')
        cb({ ok = false, error = L(errKey) })
        return
    end

    applyPaintPreset(veh, payload.paint, editingOrigPaint)
    paintAppliedNet[netId] = payload.paint
    Bridge.UI.Notify(L('notify_saved'), 'success')
    closePanel(false)
    PdRenderer.RefreshPool()
    cb({ ok = true })
end)

RegisterNUICallback('disable', function(_, cb)
    if not uiOpen or editingVeh == 0 or not DoesEntityExist(editingVeh) then
        cb({ ok = false })
        return
    end

    local veh = editingVeh
    local netId = NetworkGetNetworkIdFromEntity(veh)
    local res = Bridge.Callback.Await('wu-pdvehicle:disableConfig', netId)

    if type(res) ~= 'table' or not res.ok then
        local errKey = (type(res) == 'table' and res.error) or 'error_save_failed'
        Bridge.UI.Notify(L(errKey), 'error')
        cb({ ok = false })
        return
    end

    -- 初回バックアップされていた元の塗装へ完全復元
    local orig = res.origPaint or editingOrigPaint
    if orig then
        restoreVehiclePaint(veh, orig)
    end
    paintAppliedNet[netId] = nil

    Bridge.UI.Notify(L('notify_disabled'), 'inform')
    closePanel(false)
    PdRenderer.RefreshPool()
    cb({ ok = true })
end)

-- ============================================================================
-- コマンド & RegisterKeyMapping（パトランプ / サイレン / トーン）
-- ============================================================================

RegisterCommand(Config.Command or 'pdcar', function()
    openPanel()
end, false)

CreateThread(function()
    TriggerEvent('chat:addSuggestion', '/' .. (Config.Command or 'pdcar'), L('cmd_description'))
end)

local function handleEmergencyControl(action, controlType)
    if uiOpen then return end

    local ped = PlayerPedId()
    local veh = GetVehiclePedIsIn(ped, false)
    if veh == 0 or not DoesEntityExist(veh) then return end

    local ctrl = Config.SirenControl or {}
    if ctrl.RequireDriver ~= false and GetPedInVehicleSeat(veh, -1) ~= ped then
        return
    end

    -- PD仕様車両でない場合は完全スルー（一般車両の通常キー動作を一切邪魔しない）
    local st = Entity(veh).state
    if not st.wu_pdveh then return end

    if ctrl.RequireJob ~= false and not clientHasAllowedJob(ctrl.RequireDuty == true) then
        return
    end

    if Hooks and Hooks.CanOperateEmergency and not Hooks.CanOperateEmergency(veh, controlType) then
        return
    end

    local netId = NetworkGetNetworkIdFromEntity(veh)
    TriggerServerEvent('wu-pdvehicle:server:setLiveState', netId, action)
end

RegisterCommand('+wu_pdveh_emergency', function()
    handleEmergencyControl('cycle_emergency', 'emergency')
end, false)
RegisterCommand('-wu_pdveh_emergency', function() end, false)
RegisterKeyMapping('+wu_pdveh_emergency', L('key_cycle_emergency'), 'keyboard', (Config.Keybinds and Config.Keybinds.CycleEmergency) or 'Q')

RegisterCommand('+wu_pdveh_tone', function()
    handleEmergencyControl('cycle_tone', 'tone')
end, false)
RegisterCommand('-wu_pdveh_tone', function() end, false)
RegisterKeyMapping('+wu_pdveh_tone', L('key_cycle_tone'), 'keyboard', (Config.Keybinds and Config.Keybinds.CycleTone) or 'R')

-- ============================================================================
-- リアクティブ StateBag 購読 & 乗車イベント同期（常時ポーリング最小化）
-- ============================================================================

local function getEntityFromBagName(bagName)
    if type(bagName) ~= 'string' then return 0 end
    local netId = tonumber(bagName:match('^entity:(%d+)$'))
    if not netId then return 0 end
    if not NetworkDoesEntityExistWithNetworkId(netId) then return 0 end
    return NetworkGetEntityFromNetworkId(netId), netId
end

AddStateBagChangeHandler('wu_pdveh', nil, function(bagName, _, value)
    local veh, netId = getEntityFromBagName(bagName)
    if veh ~= 0 and DoesEntityExist(veh) and type(value) == 'table' and value.e == true then
        if value.paint and value.paint ~= 'original' and NetworkHasControlOfEntity(veh) and paintAppliedNet[netId] ~= value.paint then
            applyPaintPreset(veh, value.paint, nil)
            paintAppliedNet[netId] = value.paint
        end
    elseif netId then
        paintAppliedNet[netId] = nil
    end
    PdRenderer.RefreshPool()
end)

---点灯中のPD車両を運転中のみ稼働する超軽量降車ウォッチャー（消灯・非乗車時は完全停止 0.00ms）
local function startExitWatcher(veh)
    if not (Config.SirenControl and Config.SirenControl.PauseOnExit ~= false) then return end
    if not veh or veh == 0 or not DoesEntityExist(veh) then return end
    if exitWatchVeh == veh then return end

    exitWatchVeh = veh
    CreateThread(function()
        local watched = veh
        while exitWatchVeh == watched do
            Wait(250)
            if not DoesEntityExist(watched) then
                break
            end
            local live = Entity(watched).state.wu_pdveh_live
            if type(live) ~= 'table' or (not live.l and not live.s) then
                -- 手動で消灯済みなら監視終了
                break
            end

            local ped = PlayerPedId()
            if GetVehiclePedIsIn(ped, false) ~= watched or GetPedInVehicleSeat(watched, -1) ~= ped then
                -- 運転席から降りた -> 光・音を停止して直前状態を記憶させる
                local netId = NetworkGetNetworkIdFromEntity(watched)
                if netId and netId ~= 0 then
                    TriggerServerEvent('wu-pdvehicle:server:setLiveState', netId, 'driver_exit')
                end
                break
            end
        end
        if exitWatchVeh == watched then
            exitWatchVeh = 0
        end
    end)
end

AddStateBagChangeHandler('wu_pdveh_live', nil, function(bagName, _, value)
    local veh = getEntityFromBagName(bagName)
    if veh ~= 0 and DoesEntityExist(veh) then
        local ped = PlayerPedId()
        if GetVehiclePedIsIn(ped, false) == veh and GetPedInVehicleSeat(veh, -1) == ped and type(value) == 'table' then
            if value.l or value.s then
                startExitWatcher(veh)
            end
            if not value.silent then
                local toneSpec = Config.Sirens[tonumber(value.t) or 1]
                local toneLabel = toneSpec and L(toneSpec.labelKey) or 'WAIL'
                if value.l and value.s then
                    Bridge.UI.Notify(L('notify_emergency_both', { tone = toneLabel }), 'inform', 1600)
                elseif value.l then
                    Bridge.UI.Notify(L('notify_emergency_lights_only'), 'inform', 1500)
                else
                    Bridge.UI.Notify(L('notify_emergency_off'), 'inform', 1500)
                end
            end
        end
    end
    PdRenderer.RefreshPool()
end)

-- 乗車イベント駆動（プレート遅延復元 ＋ 降車前に点灯していたPD状態の自動復帰）
AddEventHandler('gameEventTriggered', function(name, args)
    if name ~= 'CEventNetworkPlayerEnteredVehicle' then return end
    local veh = args and args[2]
    if not veh or veh == 0 or not DoesEntityExist(veh) then return end

    local netId = NetworkGetNetworkIdFromEntity(veh)
    if not netId or netId == 0 then return end

    if not Entity(veh).state.wu_pdveh and not syncedNetIds[netId] then
        syncedNetIds[netId] = true
        TriggerServerEvent('wu-pdvehicle:server:requestSync', netId)
    end

    if Config.SirenControl and Config.SirenControl.PauseOnExit ~= false then
        -- 乗車直後に運転席か判定し、記憶済みの光・音状態があれば即復帰
        SetTimeout(120, function()
            if not DoesEntityExist(veh) then return end
            local ped = PlayerPedId()
            if GetVehiclePedIsIn(ped, false) ~= veh or GetPedInVehicleSeat(veh, -1) ~= ped then return end
            local live = Entity(veh).state.wu_pdveh_live
            if type(live) == 'table' and type(live.mem) == 'table' and (live.mem.l or live.mem.s) then
                local ctrl = Config.SirenControl or {}
                if ctrl.RequireJob == false or clientHasAllowedJob(ctrl.RequireDuty == true) then
                    TriggerServerEvent('wu-pdvehicle:server:setLiveState', netId, 'driver_enter')
                end
            elseif type(live) == 'table' and (live.l or live.s) then
                startExitWatcher(veh)
            end
        end)
    end
end)

-- 低頻度近接スキャナ（デフォルト 1000ms 間隔。描画スレッドのON/OFFと距離カリングを統制）
CreateThread(function()
    local interval = math.max(400, tonumber(Config.Performance.ScanIntervalMs) or 1000)
    while true do
        PdRenderer.RefreshPool()
        Wait(interval)
    end
end)

-- リソース停止時クリーンアップ
AddEventHandler('onResourceStop', function(resName)
    if resName ~= GetCurrentResourceName() then return end
    if uiOpen then
        SetNuiFocus(false, false)
    end
    PdRenderer.CleanupAll()
end)
