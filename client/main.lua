-- ============================================================================
-- wu-pdvehicle | Client Main (Commands, Keybinds, Paint Sync, NUI, Auto-Sync)
-- ============================================================================

local uiOpen = false
local editingVeh = 0
local editingPreOpenPaint = nil -- キャンセル時に開く直前へ戻すための塗装
local editingOrigPaint = nil    -- 初回PD化前の本来の塗装（original選択・解除時の復元先）
local editingDraft = nil
local editingRole = Config.GetDefaultRoleId()
local editingAvailableRoles = {}
local editingTestLights = false

local syncAttempts = {}    -- [vehHandle] = { plate = string, lastAt = ms, tries = number }
local paintAppliedVeh = {} -- [vehHandle] = paintPresetId
local exitWatchVeh = 0     -- 降車検知スレッド（点灯中の自車のみ監視、通常0ms）

local function normalizePlate(plate)
    if type(plate) ~= 'string' then return '' end
    return plate:upper():gsub('%s+', '')
end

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

local function isPresetAllowedForRole(preset, role)
    if type(preset) ~= 'table' then return false end
    if type(preset.roles) ~= 'table' or #preset.roles == 0 then
        return true
    end
    for i = 1, #preset.roles do
        if preset.roles[i] == role then
            return true
        end
    end
    return false
end

local function isRoleInList(roleList, roleId)
    if type(roleList) ~= 'table' or type(roleId) ~= 'string' then return false end
    for i = 1, #roleList do
        if roleList[i] == roleId then
            return true
        end
    end
    return false
end

local function getDefaultDecalColorForRole(roleId)
    local roleDef = Config.GetRoleConfig(roleId)
    if roleDef and type(roleDef.decalColors) == 'table' and roleDef.decalColors[1] and roleDef.decalColors[1].id then
        return roleDef.decalColors[1].id
    end
    return (Config.Decals and Config.Decals.DefaultColor) or 'white'
end

local function isValidDecalColorForRole(colorId, roleId)
    local roleDef = Config.GetRoleConfig(roleId)
    local colors = roleDef and roleDef.decalColors
    if type(colors) ~= 'table' or #colors == 0 then
        return colorId == 'white' or colorId == 'black'
    end
    for i = 1, #colors do
        if colors[i].id == colorId then
            return true
        end
    end
    return false
end

local function isBikeVehicle(veh)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return false end
    return (GetVehicleClass(veh) == 8) or IsThisModelABike(GetEntityModel(veh))
end

local function normalizeLightbarStyle(style, fallback)
    if style == 'standard' or style == 'compact' or style == 'none' then
        return style
    end
    return fallback or 'standard'
end

local function buildDefaultConfig(role, isBike)
    local d = (isBike and Config.Decals.BikeDefaults) or Config.Decals.Defaults or {}
    local roleDef = Config.GetRoleConfig(role)
    local normalizedRole = (roleDef and roleDef.id) or Config.GetDefaultRoleId()
    local defaultStyle = (isBike and Config.Lightbar.Bike and Config.Lightbar.Bike.DefaultStyle) or 'standard'
    return {
        enabled = true,
        role = normalizedRole,
        paint = 'original',
        lb = {
            style = normalizeLightbarStyle(defaultStyle, 'standard'),
            x = 0.0,
            y = 0.0,
            z = 0.0,
            pitch = 0.0,
            roll = 0.0,
            yaw = 0.0,
        },
        dc = {
            color     = getDefaultDecalColorForRole(normalizedRole),
            scale     = d.scale or 1.0,
            ld        = d.ld ~= false,
            rd        = d.rd ~= false,
            hd        = d.hd == true,
            rr        = d.rr ~= false,
            sideZ     = 0.0,
            sideY     = 0.0,
            sideOut   = 0.0,
            sideTilt  = 0.0,
            sideRoll  = 0.0,
            sideYaw   = 0.0,
            hoodZ     = 0.0,
            hoodY     = 0.0,
            hoodPitch = 0.0,
            hoodYaw   = 0.0,
            rearZ     = 0.0,
            rearOut   = 0.0,
            rearPitch = 0.0,
            rearRoll  = 0.0,
        },
    }
end

local function buildRolePayload(roleId)
    local roleDef = Config.GetRoleConfig(roleId)
    if not roleDef then return nil end

    local paintPresets = {}
    for i = 1, #Config.PaintPresets do
        local p = Config.PaintPresets[i]
        if isPresetAllowedForRole(p, roleDef.id) then
            paintPresets[#paintPresets + 1] = {
                id = p.id,
                label = L(p.labelKey),
                desc = L(p.descKey),
            }
        end
    end

    local decalColors = {}
    for i = 1, #(roleDef.decalColors or {}) do
        local c = roleDef.decalColors[i]
        decalColors[#decalColors + 1] = {
            id = c.id,
            label = L(c.labelKey),
        }
    end

    return {
        id = roleDef.id,
        label = L(roleDef.labelKey),
        title = L(roleDef.titleKey),
        subtitle = L(roleDef.subtitleKey),
        badgeActive = L(roleDef.badgeActiveKey),
        decalSection = L(roleDef.decalSectionKey),
        disableBtn = L(roleDef.disableBtnKey),
        themePrimary = roleDef.themePrimary or (Config.UITheme and Config.UITheme.primaryColor) or '#2563eb',
        ledLeft = roleDef.ledLeft or '#ef4444',
        ledRight = roleDef.ledRight or '#2563eb',
        decalColors = decalColors,
        paintPresets = paintPresets,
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
    local primaryJob = pd and pd.job
    local jobs = Bridge.Framework.GetPlayerJobs()
    if not primaryJob and not next(jobs) then return false end

    local matchedAny = false
    local primaryMatched = false
    local primaryName = primaryJob and tostring(primaryJob.name or ''):lower() or ''
    local primaryGrade = primaryJob and (tonumber(primaryJob.grade) or 0) or 0

    for k, v in pairs(Config.AllowedJobs or {}) do
        local targetName, minGrade
        if type(k) == 'string' then
            targetName = k:lower()
            minGrade = tonumber(v) or 0
        elseif type(v) == 'string' then
            targetName = v:lower()
            minGrade = 0
        end

        if targetName then
            if jobs[targetName] ~= nil and jobs[targetName] >= minGrade then
                matchedAny = true
            end
            if primaryName == targetName and primaryGrade >= minGrade then
                primaryMatched = true
            end
        end
    end

    if not matchedAny then return false end
    if requireDuty then
        if not primaryMatched or (primaryJob and primaryJob.onduty == false) then
            return false
        end
    end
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
    editingRole = Config.GetDefaultRoleId()
    editingAvailableRoles = {}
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

    local availableIds = (type(res.availableRoles) == 'table' and #res.availableRoles > 0)
        and res.availableRoles
        or { (Config.GetRoleConfig(res.role) or {}).id or Config.GetDefaultRoleId() }
    local role = isRoleInList(availableIds, res.role) and res.role or availableIds[1]

    editingVeh = veh
    editingPreOpenPaint = captureVehiclePaint(veh)
    editingOrigPaint = res.origPaint or editingPreOpenPaint
    editingRole = role
    editingAvailableRoles = availableIds
    editingTestLights = false

    local isBike = isBikeVehicle(veh)
    local draft = res.record and cloneTable(res.record) or buildDefaultConfig(role, isBike)
    draft.enabled = true
    draft.role = role
    draft.lb = draft.lb or { x = 0.0, y = 0.0, z = 0.0 }
    draft.lb.style = normalizeLightbarStyle(draft.lb.style, 'standard')
    draft.dc = draft.dc or {}
    if not isValidDecalColorForRole(draft.dc.color, role) then
        draft.dc.color = getDefaultDecalColorForRole(role)
    end

    local rolesPayload = {}
    local activeRolePayload = nil
    for i = 1, #availableIds do
        local rp = buildRolePayload(availableIds[i])
        if rp then
            rolesPayload[#rolesPayload + 1] = rp
            if rp.id == role then
                activeRolePayload = rp
            end
        end
    end

    local paintAllowed = false
    if activeRolePayload then
        for i = 1, #activeRolePayload.paintPresets do
            if activeRolePayload.paintPresets[i].id == draft.paint then
                paintAllowed = true
                break
            end
        end
    end
    if not paintAllowed then
        draft.paint = 'original'
    end

    local modelHash = GetEntityModel(veh)
    local displayName = GetLabelText(GetDisplayNameFromVehicleModel(modelHash))
    if not displayName or displayName == 'NULL' then
        displayName = GetDisplayNameFromVehicleModel(modelHash) or 'Vehicle'
    end

    editingDraft = draft

    uiOpen = true
    SetNuiFocus(true, true)
    SetNuiFocusKeepInput(false)

    -- 初期プレビュー反映
    PdRenderer.SetPreview(editingVeh, editingDraft, false)

    local defaultDecalScale = (isBike and Config.Decals.BikeDefaults and Config.Decals.BikeDefaults.scale)
        or (Config.Decals.Defaults and Config.Decals.Defaults.scale)
        or 1.0

    SendNUIMessage({
        action = 'open',
        role = role,
        roles = rolesPayload,
        theme = Config.UITheme,
        locales = GetLocaleTable(),
        vehicle = {
            plate = res.plate,
            model = displayName,
            hasRecord = res.hasRecord == true,
            isBike = isBike,
        },
        defaults = {
            dcScale = defaultDecalScale,
        },
        config = editingDraft,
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
            if type(editingDraft.role) == 'string' and isRoleInList(editingAvailableRoles, editingDraft.role) then
                editingRole = editingDraft.role
            else
                editingDraft.role = editingRole
            end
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
    if type(payload.role) == 'string' and isRoleInList(editingAvailableRoles, payload.role) then
        editingRole = payload.role
    else
        payload.role = editingRole
    end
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

    local savedRoleDef = Config.GetRoleConfig(res.role or editingRole)
    local notifyKey = (savedRoleDef and savedRoleDef.notifySavedKey) or 'notify_saved'
    applyPaintPreset(veh, payload.paint, editingOrigPaint)
    paintAppliedVeh[veh] = payload.paint
    Bridge.UI.Notify(L(notifyKey), 'success')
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
    paintAppliedVeh[veh] = nil

    local removedRoleDef = Config.GetRoleConfig(res.role or editingRole)
    local notifyKey = (removedRoleDef and removedRoleDef.notifyDisabledKey) or 'notify_disabled'
    Bridge.UI.Notify(L(notifyKey), 'inform')
    closePanel(false)
    PdRenderer.RefreshPool()
    cb({ ok = true })
end)

-- ============================================================================
-- コマンド & RegisterKeyMapping（パトランプ / サイレン / トーン）
-- ============================================================================

local registeredCommands = {}

local function registerPanelCommand(cmdName)
    if type(cmdName) ~= 'string' or cmdName == '' then return end
    local key = cmdName:lower()
    if registeredCommands[key] then return end
    registeredCommands[key] = true

    RegisterCommand(cmdName, function()
        openPanel()
    end, false)
end

registerPanelCommand(Config.Command or 'jobcar')
if type(Config.CommandAliases) == 'table' then
    for i = 1, #Config.CommandAliases do
        registerPanelCommand(Config.CommandAliases[i])
    end
end

CreateThread(function()
    for cmdName, _ in pairs(registeredCommands) do
        TriggerEvent('chat:addSuggestion', '/' .. cmdName, L('cmd_description'))
    end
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
    local veh = getEntityFromBagName(bagName)
    if veh ~= 0 and DoesEntityExist(veh) and type(value) == 'table' and value.e == true then
        syncAttempts[veh] = nil
        if value.paint and value.paint ~= 'original' and NetworkHasControlOfEntity(veh) and paintAppliedVeh[veh] ~= value.paint then
            applyPaintPreset(veh, value.paint, nil)
            paintAppliedVeh[veh] = value.paint
        end
    elseif veh ~= 0 then
        paintAppliedVeh[veh] = nil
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
                local pdCfg = Entity(veh).state.wu_pdveh
                local roleId = (type(pdCfg) == 'table' and pdCfg.role) or Config.GetDefaultRoleId()
                local toneSpec = Config.GetSirenSpec(roleId, value.t)
                local toneLabel = (toneSpec and toneSpec.labelKey and L(toneSpec.labelKey))
                    or (toneSpec and toneSpec.label)
                    or 'SIREN'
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

---未同期車両（NetID再利用・遅延プレート適用・ワープ乗車対応）を安全にサーバーへ照合依頼する
---@param veh number
local function maybeRequestVehicleSync(veh)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return end
    if Entity(veh).state.wu_pdveh then
        syncAttempts[veh] = nil
        return
    end
    if not NetworkGetEntityIsNetworked(veh) then return end

    local netId = NetworkGetNetworkIdFromEntity(veh)
    if not netId or netId == 0 then return end

    local plate = normalizePlate(GetVehicleNumberPlateText(veh))
    if plate == '' then return end

    local now = GetGameTimer()
    local entry = syncAttempts[veh]

    -- プレートまたはNetIDが変化した（例: 仮プレート -> ガレージ本来のプレート / ハンドル再利用）場合は即リセット
    if not entry or entry.plate ~= plate or entry.netId ~= netId then
        syncAttempts[veh] = { plate = plate, netId = netId, lastAt = now, tries = 1 }
        TriggerServerEvent('wu-pdvehicle:server:requestSync', netId)
        return
    end

    -- 同一プレートのまま未同期の場合は 1.5 秒間隔で最大 3 回まで再確認（サーバー反映遅延吸収）
    if entry.tries < 3 and (now - entry.lastAt) >= 1500 then
        entry.tries = entry.tries + 1
        entry.lastAt = now
        TriggerServerEvent('wu-pdvehicle:server:requestSync', netId)
    end
end

---削除済み車両のクライアントキャッシュを解放し、未同期の乗車車両／近距離ガレージ車両を自動補完する
local function scanAndSyncNearbyVehicles()
    for veh, _ in pairs(syncAttempts) do
        if not DoesEntityExist(veh) then
            syncAttempts[veh] = nil
        end
    end
    for veh, _ in pairs(paintAppliedVeh) do
        if not DoesEntityExist(veh) then
            paintAppliedVeh[veh] = nil
        end
    end

    local ped = PlayerPedId()
    local myVeh = GetVehiclePedIsIn(ped, false)
    if myVeh ~= 0 and DoesEntityExist(myVeh) then
        maybeRequestVehicleSync(myVeh)
    end

    -- 車外スポーン型ガレージ対応: 半径25m以内のミッション生成車両（NPC車除外）のみプレート確認
    local pCoords = GetEntityCoords(ped)
    local px, py, pz = pCoords.x, pCoords.y, pCoords.z
    local vehicles = GetGamePool('CVehicle')
    for i = 1, #vehicles do
        local veh = vehicles[i]
        if veh ~= myVeh and DoesEntityExist(veh) and not Entity(veh).state.wu_pdveh and IsEntityAMissionEntity(veh) then
            local vPos = GetEntityCoords(veh)
            local dx, dy, dz = vPos.x - px, vPos.y - py, vPos.z - pz
            if (dx * dx + dy * dy + dz * dz) <= 625.0 then
                maybeRequestVehicleSync(veh)
            end
        end
    end
end

-- 乗車イベント駆動（プレート遅延復元 ＋ 降車前に点灯していたPD状態の自動復帰）
AddEventHandler('gameEventTriggered', function(name, args)
    if name ~= 'CEventNetworkPlayerEnteredVehicle' then return end
    local veh = args and args[2]
    if not veh or veh == 0 or not DoesEntityExist(veh) then return end

    local netId = NetworkGetNetworkIdFromEntity(veh)
    if not netId or netId == 0 then return end

    maybeRequestVehicleSync(veh)
    -- ワープ直後にガレージがプレートを書き換えるケースに備えて 300ms 後にも変化を確認
    SetTimeout(300, function()
        if DoesEntityExist(veh) and not Entity(veh).state.wu_pdveh then
            maybeRequestVehicleSync(veh)
        end
    end)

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

-- 低頻度近接スキャナ（デフォルト 1000ms 間隔。描画スレッドのON/OFF・距離カリング・他社ガレージ同期を統制）
CreateThread(function()
    local interval = math.max(400, tonumber(Config.Performance.ScanIntervalMs) or 1000)
    while true do
        scanAndSyncNearbyVehicles()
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
