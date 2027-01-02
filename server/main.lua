-- ============================================================================
-- wu-pdvehicle | Server Main (In-Memory Cache + Auto-Migrate SQL/KVP + StateBag)
-- ============================================================================

local pdCache = {}            -- [normPlate] = record
local playerCooldown = {}     -- [source] = timestamp (ms)
local pendingSyncEntities = {} -- [entity] = true (重複リトライ防止)
local sqlReady = false
local storageReady = false

local KVP_INDEX_KEY = 'pd_plate_index'
local KVP_ITEM_PREFIX = 'pd_veh:'

-- ============================================================================
-- ユーティリティ & サニタイズ
-- ============================================================================

local function clamp(val, minVal, maxVal, fallback)
    local n = tonumber(val)
    if not n or n ~= n then return fallback end
    if n < minVal then return minVal end
    if n > maxVal then return maxVal end
    return math.floor(n * 1000 + 0.5) / 1000
end

local function normalizePlate(plate)
    return Bridge.Framework.NormalizePlate(plate)
end

local function getStorageMode()
    local mode = (Config and Config.Storage) or (Bridge.StorageName) or 'auto'
    if (mode == 'auto' or mode == 'mysql' or mode == 'sql') and Bridge.Storage.IsSQLAvailable() then
        return 'mysql'
    end
    return 'kvp'
end

local function normalizeRole(role)
    local def = Config.GetRoleConfig(role)
    return (def and def.id) or Config.GetDefaultRoleId()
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

---プレイヤーが所持する全ジョブ（メイン＋兼務マルチジョブ）から利用可能なロール一覧を算出
---@param source number
---@return string[] availableRoles, string|nil primaryRole
local function getAllowedRolesForPlayer(source)
    local allRoles = {}
    for i = 1, #(Config.Roles or {}) do
        local r = Config.Roles[i]
        if r and r.id then
            allRoles[#allRoles + 1] = r.id
        end
    end
    if #allRoles == 0 then
        allRoles[1] = Config.GetDefaultRoleId()
    end

    if Bridge.FrameworkName == 'standalone' then
        return allRoles, allRoles[1]
    end

    local jobs, primaryJob = Bridge.Framework.GetPlayerJobs(source)
    local allowedSet = {}

    for k, v in pairs(Config.AllowedJobs or {}) do
        local targetName, minGrade
        if type(k) == 'string' then
            targetName = k:lower()
            minGrade = tonumber(v) or 0
        elseif type(v) == 'string' then
            targetName = v:lower()
            minGrade = 0
        end

        if targetName and jobs[targetName] ~= nil and jobs[targetName] >= minGrade then
            local mappedRole = normalizeRole(Config.JobRoles and Config.JobRoles[targetName])
            allowedSet[mappedRole] = true
        end
    end

    -- Config.Roles の定義順を保って重複なし配列化
    local result = {}
    for i = 1, #allRoles do
        local rid = allRoles[i]
        if allowedSet[rid] then
            result[#result + 1] = rid
        end
    end

    -- アクティブジョブに対応するロール（初期選択の優先ヒント）
    local primaryRole = nil
    if primaryJob and type(primaryJob.name) == 'string' then
        local pName = primaryJob.name:lower()
        local pGrade = tonumber(primaryJob.grade) or 0
        for k, v in pairs(Config.AllowedJobs or {}) do
            local targetName = (type(k) == 'string') and k:lower() or ((type(v) == 'string') and v:lower() or nil)
            local minGrade = (type(k) == 'string') and (tonumber(v) or 0) or 0
            if targetName == pName and pGrade >= minGrade then
                local mapped = normalizeRole(Config.JobRoles and Config.JobRoles[pName])
                if allowedSet[mapped] then
                    primaryRole = mapped
                end
                break
            end
        end
    end

    return result, primaryRole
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

local function getDefaultDecalColorForRole(roleId)
    local roleDef = Config.GetRoleConfig(roleId)
    local colors = roleDef and roleDef.decalColors
    if type(colors) == 'table' and colors[1] and colors[1].id then
        return colors[1].id
    end
    return (Config.Decals and Config.Decals.DefaultColor) or 'white'
end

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

local function isValidPaintPreset(id, role)
    if type(id) ~= 'string' then return false end
    for i = 1, #Config.PaintPresets do
        if Config.PaintPresets[i].id == id then
            return isPresetAllowedForRole(Config.PaintPresets[i], role)
        end
    end
    return false
end

local function sanitizeLightbarStyle(style)
    if style == 'compact' or style == 'none' or style == 'standard' then
        return style
    end
    return 'standard'
end

local function sanitizeOrigPaint(raw)
    if type(raw) ~= 'table' then return nil end
    local out = {
        p = math.floor(tonumber(raw.p) or 0),
        s = math.floor(tonumber(raw.s) or 0),
        pearl = math.floor(tonumber(raw.pearl) or 0),
        wheel = math.floor(tonumber(raw.wheel) or 0),
    }
    if type(raw.cp) == 'table' and #raw.cp == 3 then
        out.cp = {
            math.floor(clamp(raw.cp[1], 0, 255, 0)),
            math.floor(clamp(raw.cp[2], 0, 255, 0)),
            math.floor(clamp(raw.cp[3], 0, 255, 0)),
        }
    end
    if type(raw.cs) == 'table' and #raw.cs == 3 then
        out.cs = {
            math.floor(clamp(raw.cs[1], 0, 255, 0)),
            math.floor(clamp(raw.cs[2], 0, 255, 0)),
            math.floor(clamp(raw.cs[3], 0, 255, 0)),
        }
    end
    return out
end

local function sanitizeConfig(raw, existing, role)
    raw = type(raw) == 'table' and raw or {}
    local lbRaw = type(raw.lb) == 'table' and raw.lb or {}
    local dcRaw = type(raw.dc) == 'table' and raw.dc or {}

    local lbLim = Config.Lightbar.OffsetLimits
    local dcLim = Config.Decals.Limits
    local dcDef = Config.Decals.Defaults

    local normalizedRole = normalizeRole(role)
    local paintId = isValidPaintPreset(raw.paint, normalizedRole) and raw.paint or 'original'
    local decalColor = isValidDecalColorForRole(dcRaw.color, normalizedRole)
        and dcRaw.color
        or getDefaultDecalColorForRole(normalizedRole)

    -- 初回PD/EMS化時の元の塗装バックアップを保護（2回目以降の保存で上書きしない）
    local origPaint = (existing and existing.origPaint) or sanitizeOrigPaint(raw.origPaint)

    return {
        enabled = true,
        role = normalizedRole,
        paint = paintId,
        origPaint = origPaint,
        lb = {
            style = sanitizeLightbarStyle(lbRaw.style),
            x     = clamp(lbRaw.x,     lbLim.x.min,     lbLim.x.max,     0.0),
            y     = clamp(lbRaw.y,     lbLim.y.min,     lbLim.y.max,     0.0),
            z     = clamp(lbRaw.z,     lbLim.z.min,     lbLim.z.max,     0.0),
            pitch = clamp(lbRaw.pitch, lbLim.pitch.min, lbLim.pitch.max, 0.0),
            roll  = clamp(lbRaw.roll,  lbLim.roll.min,  lbLim.roll.max,  0.0),
            yaw   = clamp(lbRaw.yaw,   lbLim.yaw.min,   lbLim.yaw.max,   0.0),
        },
        dc = {
            color     = decalColor,
            scale     = clamp(dcRaw.scale,     dcLim.scale.min,     dcLim.scale.max,     dcDef.scale or 1.0),
            ld        = dcRaw.ld ~= nil and (dcRaw.ld == true) or (dcDef.ld == true),
            rd        = dcRaw.rd ~= nil and (dcRaw.rd == true) or (dcDef.rd == true),
            hd        = dcRaw.hd ~= nil and (dcRaw.hd == true) or (dcDef.hd == true),
            rr        = dcRaw.rr ~= nil and (dcRaw.rr == true) or (dcDef.rr == true),
            sideZ     = clamp(dcRaw.sideZ,     dcLim.sideZ.min,     dcLim.sideZ.max,     0.0),
            sideY     = clamp(dcRaw.sideY,     dcLim.sideY.min,     dcLim.sideY.max,     0.0),
            sideOut   = clamp(dcRaw.sideOut,   dcLim.sideOut.min,   dcLim.sideOut.max,   0.0),
            sideTilt  = clamp(dcRaw.sideTilt,  dcLim.sideTilt.min,  dcLim.sideTilt.max,  0.0),
            sideRoll  = clamp(dcRaw.sideRoll,  dcLim.sideRoll.min,  dcLim.sideRoll.max,  0.0),
            sideYaw   = clamp(dcRaw.sideYaw,   dcLim.sideYaw.min,   dcLim.sideYaw.max,   0.0),
            hoodZ     = clamp(dcRaw.hoodZ,     dcLim.hoodZ.min,     dcLim.hoodZ.max,     0.0),
            hoodY     = clamp(dcRaw.hoodY,     dcLim.hoodY.min,     dcLim.hoodY.max,     0.0),
            hoodPitch = clamp(dcRaw.hoodPitch, dcLim.hoodPitch.min, dcLim.hoodPitch.max, 0.0),
            hoodYaw   = clamp(dcRaw.hoodYaw,   dcLim.hoodYaw.min,   dcLim.hoodYaw.max,   0.0),
            rearZ     = clamp(dcRaw.rearZ,     dcLim.rearZ.min,     dcLim.rearZ.max,     0.0),
            rearOut   = clamp(dcRaw.rearOut,   dcLim.rearOut.min,   dcLim.rearOut.max,   0.0),
            rearPitch = clamp(dcRaw.rearPitch, dcLim.rearPitch.min, dcLim.rearPitch.max, 0.0),
            rearRoll  = clamp(dcRaw.rearRoll,  dcLim.rearRoll.min,  dcLim.rearRoll.max,  0.0),
        },
    }
end

---StateBagへ載せる最小ペイロード（通信サイズ最小化のため origPaint/owner は含めない）
local function buildStatePayload(record)
    if not record or not record.enabled then return nil end
    return {
        e = true,
        role = normalizeRole(record.role),
        paint = record.paint,
        lb = record.lb,
        dc = record.dc,
    }
end

-- ============================================================================
-- ストレージ層（起動時1回だけ全ロード、以降は O(1) メモリ参照）
-- ============================================================================

local function ensureSQLTable()
    if sqlReady then return true end
    if not Bridge.Storage.IsSQLAvailable() then return false end
    if ServerConfig.AutoMigrateSQL == false then
        sqlReady = true
        return true
    end

    local ok = Bridge.Storage.EnsureTable([[
        CREATE TABLE IF NOT EXISTS `wu_pdvehicles` (
            `plate` VARCHAR(16) NOT NULL,
            `owner` VARCHAR(128) NOT NULL DEFAULT '',
            `config_json` LONGTEXT NOT NULL,
            `updated_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
            PRIMARY KEY (`plate`),
            INDEX `idx_owner` (`owner`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
    ]])
    if ok then
        sqlReady = true
    end
    return ok
end

local function loadAllRecords()
    pdCache = {}
    if getStorageMode() == 'mysql' and ensureSQLTable() then
        local rows = Bridge.Storage.Query('SELECT `plate`, `owner`, `config_json` FROM `wu_pdvehicles`', {})
        if type(rows) == 'table' then
            for i = 1, #rows do
                local row = rows[i]
                local plate = normalizePlate(row.plate)
                if plate ~= '' and type(row.config_json) == 'string' then
                    local ok, decoded = pcall(json.decode, row.config_json)
                    if ok and type(decoded) == 'table' then
                        decoded.plate = plate
                        decoded.owner = tostring(row.owner or decoded.owner or '')
                        pdCache[plate] = decoded
                    end
                end
            end
        end
        Bridge.Debug(('Loaded PD vehicles from MySQL (count=%d)'):format((type(rows) == 'table') and #rows or 0))
    else
        local index = Bridge.Storage.GetKvp(KVP_INDEX_KEY, {})
        local count = 0
        if type(index) == 'table' then
            for plate, flag in pairs(index) do
                if flag then
                    local rec = Bridge.Storage.GetKvp(KVP_ITEM_PREFIX .. plate, nil)
                    if type(rec) == 'table' then
                        rec.plate = plate
                        pdCache[plate] = rec
                        count = count + 1
                    end
                end
            end
        end
        Bridge.Debug(('Loaded PD vehicles from KVP (count=%d)'):format(count))
    end
    storageReady = true
end

local function persistRecord(plate, record)
    if getStorageMode() == 'mysql' and ensureSQLTable() then
        local ok, encoded = pcall(json.encode, record)
        if not ok then return false end
        local res = Bridge.Storage.Update(
            [[
                INSERT INTO `wu_pdvehicles` (`plate`, `owner`, `config_json`)
                VALUES (?, ?, ?)
                ON DUPLICATE KEY UPDATE `owner` = VALUES(`owner`), `config_json` = VALUES(`config_json`)
            ]],
            { plate, tostring(record.owner or ''), encoded }
        )
        return res ~= nil
    else
        local ok = Bridge.Storage.SetKvp(KVP_ITEM_PREFIX .. plate, record)
        if not ok then return false end
        local index = Bridge.Storage.GetKvp(KVP_INDEX_KEY, {})
        if type(index) ~= 'table' then index = {} end
        index[plate] = true
        Bridge.Storage.SetKvp(KVP_INDEX_KEY, index)
        return true
    end
end

local function deleteRecord(plate)
    if getStorageMode() == 'mysql' and ensureSQLTable() then
        Bridge.Storage.Update('DELETE FROM `wu_pdvehicles` WHERE `plate` = ?', { plate })
    else
        Bridge.Storage.DeleteKvp(KVP_ITEM_PREFIX .. plate)
        local index = Bridge.Storage.GetKvp(KVP_INDEX_KEY, {})
        if type(index) == 'table' and index[plate] then
            index[plate] = nil
            Bridge.Storage.SetKvp(KVP_INDEX_KEY, index)
        end
    end
end

local function countOwnerVehicles(ownerId)
    local count = 0
    for _, rec in pairs(pdCache) do
        if rec.owner == ownerId then
            count = count + 1
        end
    end
    return count
end

-- ============================================================================
-- StateBag 適用 & 自動復元
-- ============================================================================

local function applyStateToVehicle(veh, plateHint)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return false end
    if GetEntityType(veh) ~= 2 then return false end

    local plate = normalizePlate(plateHint or GetVehicleNumberPlateText(veh))
    if plate == '' then return false end

    local record = pdCache[plate]
    if not record then return false end

    local st = Entity(veh).state
    local payload = buildStatePayload(record)
    st:set('wu_pdveh', payload, true)
    local live = st.wu_pdveh_live
    if type(live) ~= 'table' then
        st:set('wu_pdveh_live', { l = false, s = false, t = 1 }, true)
    else
        local maxTones = math.max(1, #Config.GetRoleSirens(payload and payload.role))
        local curTone = math.floor(tonumber(live.t) or 1)
        if curTone < 1 or curTone > maxTones then
            st:set('wu_pdveh_live', {
                l = live.l == true,
                s = live.s == true,
                t = 1,
                mem = live.mem,
                silent = true,
            }, true)
        end
    end
    Bridge.Debug(('Restored PD state on vehicle %d (plate=%s)'):format(veh, plate))
    return true
end

local function clearStateFromVehicle(veh)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return end
    local st = Entity(veh).state
    st:set('wu_pdveh', nil, true)
    st:set('wu_pdveh_live', nil, true)
end

---車両エンティティの取得と乗車確認（サーバー側検証）
local function getPlayerDrivingVehicle(source, expectedNetId)
    local ped = GetPlayerPed(source)
    if not ped or ped == 0 or not DoesEntityExist(ped) then
        return nil, 'error_invalid_player'
    end

    local veh = GetVehiclePedIsIn(ped, false)
    if not veh or veh == 0 or not DoesEntityExist(veh) then
        return nil, 'error_not_in_vehicle'
    end

    if expectedNetId and NetworkGetNetworkIdFromEntity(veh) ~= expectedNetId then
        return nil, 'error_not_in_vehicle'
    end

    if GetPedInVehicleSeat(veh, -1) ~= ped then
        return nil, 'error_not_driver'
    end

    return veh, nil
end

---ゾーン制限チェック（Config.RequireZones = true 時のみ）
local function isInsideAllowedZone(source)
    if not Config.RequireZones then return true end
    local zones = Config.Zones
    if type(zones) ~= 'table' or #zones == 0 then return true end

    local ped = GetPlayerPed(source)
    if not ped or ped == 0 then return false end
    local coords = GetEntityCoords(ped)

    for i = 1, #zones do
        local z = zones[i]
        if z and z.coords and #(coords - z.coords) <= (tonumber(z.radius) or 25.0) then
            return true
        end
    end
    return false
end

-- ============================================================================
-- サーバーコールバック（パネル起動・保存・解除）
-- ============================================================================

Bridge.Callback.Register('wu-pdvehicle:openPanel', function(source, netId)
    if not storageReady then loadAllRecords() end

    local jobOk, jobErr = Bridge.Framework.HasAllowedJob(source, Config.AllowedJobs, Config.RequireDuty)
    if not jobOk then
        return { ok = false, error = jobErr }
    end

    local veh, vehErr = getPlayerDrivingVehicle(source, netId)
    if not veh then
        return { ok = false, error = vehErr }
    end

    if not isInsideAllowedZone(source) then
        return { ok = false, error = 'error_out_of_zone' }
    end

    local plate = normalizePlate(GetVehicleNumberPlateText(veh))
    if plate == '' then
        return { ok = false, error = 'error_not_in_vehicle' }
    end

    if Config.RequireOwned and not Bridge.Framework.IsVehicleOwned(source, plate, veh) then
        return { ok = false, error = 'error_not_owned' }
    end

    local availableRoles, primaryRole = getAllowedRolesForPlayer(source)
    if #availableRoles == 0 then
        return { ok = false, error = 'error_no_job' }
    end

    local record = pdCache[plate]
    local recordRole = record and normalizeRole(record.role) or nil

    -- 初期ロール優先順: 1. 車両の既存保存ロール(権限内) -> 2. 現在のアクティブジョブ -> 3. 先頭許可ロール
    local activeRole
    if recordRole and isRoleInList(availableRoles, recordRole) then
        activeRole = recordRole
    elseif primaryRole and isRoleInList(availableRoles, primaryRole) then
        activeRole = primaryRole
    else
        activeRole = availableRoles[1]
    end

    return {
        ok = true,
        plate = plate,
        role = activeRole,
        availableRoles = availableRoles,
        hasRecord = record ~= nil,
        origPaint = record and record.origPaint or nil,
        record = record and {
            enabled = true,
            role = recordRole,
            paint = record.paint,
            lb = record.lb,
            dc = record.dc,
        } or nil,
    }
end)

Bridge.Callback.Register('wu-pdvehicle:saveConfig', function(source, netId, rawData)
    if not storageReady then loadAllRecords() end

    local now = GetGameTimer()
    local cdMs = (tonumber(ServerConfig.CooldownSeconds) or 1) * 1000
    if playerCooldown[source] and (now - playerCooldown[source]) < cdMs then
        return { ok = false, error = 'error_cooldown' }
    end
    playerCooldown[source] = now

    local jobOk, jobErr = Bridge.Framework.HasAllowedJob(source, Config.AllowedJobs, Config.RequireDuty)
    if not jobOk then
        return { ok = false, error = jobErr }
    end

    local veh, vehErr = getPlayerDrivingVehicle(source, netId)
    if not veh then
        return { ok = false, error = vehErr }
    end

    if not isInsideAllowedZone(source) then
        return { ok = false, error = 'error_out_of_zone' }
    end

    local plate = normalizePlate(GetVehicleNumberPlateText(veh))
    if plate == '' then
        return { ok = false, error = 'error_save_failed' }
    end

    if Config.RequireOwned and not Bridge.Framework.IsVehicleOwned(source, plate, veh) then
        return { ok = false, error = 'error_not_owned' }
    end

    local existing = pdCache[plate]
    local ownerId = Bridge.Framework.GetIdentifier(source) or ('src:' .. tostring(source))

    local maxPerPlayer = tonumber(ServerConfig.MaxVehiclesPerPlayer) or 0
    if not existing and maxPerPlayer > 0 and countOwnerVehicles(ownerId) >= maxPerPlayer then
        return { ok = false, error = 'error_max_vehicles' }
    end

    if Hooks and Hooks.CanModifyVehicle then
        local hookOk, hookErr = Hooks.CanModifyVehicle(source, 'save', plate, rawData)
        if not hookOk then
            return { ok = false, error = hookErr or 'error_save_failed' }
        end
    end

    local availableRoles, primaryRole = getAllowedRolesForPlayer(source)
    if #availableRoles == 0 then
        return { ok = false, error = 'error_no_job' }
    end

    local requestedRole = type(rawData) == 'table' and rawData.role or nil
    local role
    if requestedRole and isRoleInList(availableRoles, requestedRole) then
        role = requestedRole
    elseif primaryRole and isRoleInList(availableRoles, primaryRole) then
        role = primaryRole
    else
        role = availableRoles[1]
    end

    local record = sanitizeConfig(rawData, existing, role)
    record.plate = plate
    record.owner = (existing and existing.owner ~= '' and existing.owner) or ownerId

    if not persistRecord(plate, record) then
        return { ok = false, error = 'error_save_failed' }
    end

    pdCache[plate] = record
    applyStateToVehicle(veh, plate)

    if Hooks and Hooks.OnVehicleUpdated then
        pcall(Hooks.OnVehicleUpdated, source, 'save', plate, record)
    end
    if Hooks and Hooks.SendLog then
        pcall(Hooks.SendLog, source, ('Job Vehicle Saved (%s)'):format(record.role:upper()), ('Role: `%s` | Plate: `%s` | Paint: `%s`'):format(record.role, plate, record.paint))
    end

    return {
        ok = true,
        plate = plate,
        role = record.role,
        record = buildStatePayload(record),
    }
end)

Bridge.Callback.Register('wu-pdvehicle:disableConfig', function(source, netId)
    if not storageReady then loadAllRecords() end

    local jobOk, jobErr = Bridge.Framework.HasAllowedJob(source, Config.AllowedJobs, Config.RequireDuty)
    if not jobOk then
        return { ok = false, error = jobErr }
    end

    local veh, vehErr = getPlayerDrivingVehicle(source, netId)
    if not veh then
        return { ok = false, error = vehErr }
    end

    local plate = normalizePlate(GetVehicleNumberPlateText(veh))
    if plate == '' then
        return { ok = false, error = 'error_save_failed' }
    end

    if Config.RequireOwned and not Bridge.Framework.IsVehicleOwned(source, plate, veh) then
        return { ok = false, error = 'error_not_owned' }
    end

    if Hooks and Hooks.CanModifyVehicle then
        local hookOk, hookErr = Hooks.CanModifyVehicle(source, 'disable', plate, nil)
        if not hookOk then
            return { ok = false, error = hookErr or 'error_save_failed' }
        end
    end

    local existing = pdCache[plate]
    local origPaint = existing and existing.origPaint or nil
    local removedRole = normalizeRole(existing and existing.role)

    pdCache[plate] = nil
    deleteRecord(plate)
    clearStateFromVehicle(veh)

    if Hooks and Hooks.OnVehicleUpdated then
        pcall(Hooks.OnVehicleUpdated, source, 'disable', plate, nil)
    end
    if Hooks and Hooks.SendLog then
        pcall(Hooks.SendLog, source, ('Job Vehicle Disabled (%s)'):format(removedRole:upper()), ('Role: `%s` | Plate: `%s`'):format(removedRole, plate))
    end

    return {
        ok = true,
        role = removedRole,
        origPaint = origPaint,
    }
end)

-- ============================================================================
-- ライト / サイレン ライブ状態同期（全クライアント StateBag 配信）
-- ============================================================================

local liveStateCooldown = {}

RegisterNetEvent('wu-pdvehicle:server:setLiveState', function(netId, action)
    local src = source
    if type(netId) ~= 'number' or netId ~= netId or netId == math.huge or netId == -math.huge or type(action) ~= 'string' then return end

    local now = GetGameTimer()
    local perPlayer = liveStateCooldown[src]
    if not perPlayer then
        perPlayer = {}
        liveStateCooldown[src] = perPlayer
    end
    local minInterval = (action == 'driver_exit') and 300 or 100
    if perPlayer[action] and (now - perPlayer[action]) < minInterval then
        return
    end
    perPlayer[action] = now

    local ctrl = Config.SirenControl or {}
    if ctrl.RequireJob ~= false then
        local jobOk = Bridge.Framework.HasAllowedJob(src, Config.AllowedJobs, ctrl.RequireDuty == true)
        if not jobOk then return end
    end

    local ped = GetPlayerPed(src)
    if not ped or ped == 0 then return end

    -- 降車時の一時停止（既に車両から降りているため netId から対象車両を解決・距離≤8m＆Bucket検証）
    if action == 'driver_exit' then
        if ctrl.PauseOnExit == false then return end
        local veh = NetworkGetEntityFromNetworkId(netId)
        if not veh or veh == 0 or not DoesEntityExist(veh) or GetEntityType(veh) ~= 2 then return end
        if GetPlayerRoutingBucket(src) ~= GetEntityRoutingBucket(veh) then return end
        local pCoords = GetEntityCoords(ped)
        local vCoords = GetEntityCoords(veh)
        if #(pCoords - vCoords) > 8.0 then return end
        -- 誰か別のドライバーがすでに運転席にいる場合は止めない
        local currentDriver = GetPedInVehicleSeat(veh, -1)
        if currentDriver ~= 0 and currentDriver ~= ped then return end

        local st = Entity(veh).state
        if not st.wu_pdveh then return end
        local live = st.wu_pdveh_live
        if type(live) ~= 'table' or (not live.l and not live.s) then return end

        st:set('wu_pdveh_live', {
            l = false,
            s = false,
            t = tonumber(live.t) or 1,
            mem = { l = live.l == true, s = live.s == true },
            silent = true,
        }, true)
        return
    end

    local veh = GetVehiclePedIsIn(ped, false)
    if not veh or veh == 0 or NetworkGetNetworkIdFromEntity(veh) ~= netId then return end
    if ctrl.RequireDriver ~= false and GetPedInVehicleSeat(veh, -1) ~= ped then return end

    local st = Entity(veh).state
    if not st.wu_pdveh then
        -- もし未同期ならキャッシュから即復旧を試みる
        if not applyStateToVehicle(veh) then return end
    end

    local pdState = st.wu_pdveh
    local roleId = (type(pdState) == 'table' and pdState.role) or Config.GetDefaultRoleId()
    local roleSirens = Config.GetRoleSirens(roleId)
    local maxTones = math.max(1, #roleSirens)

    local live = st.wu_pdveh_live
    local lights = (type(live) == 'table' and live.l == true) or false
    local siren  = (type(live) == 'table' and live.s == true) or false
    local tone   = (type(live) == 'table' and math.floor(tonumber(live.t) or 1)) or 1
    if tone < 1 or tone > maxTones then
        tone = 1
    end

    -- 再乗車時の自動復帰
    if action == 'driver_enter' then
        if ctrl.PauseOnExit == false then return end
        local mem = (type(live) == 'table' and type(live.mem) == 'table') and live.mem or nil
        if not mem or (not mem.l and not mem.s) then return end
        st:set('wu_pdveh_live', {
            l = mem.l == true,
            s = mem.s == true,
            t = tone,
            mem = nil,
            silent = true,
        }, true)
        return
    end

    if action == 'cycle_emergency' then
        if not lights and not siren then
            -- 両方OFF -> 両方ON
            lights = true
            siren = true
        elseif lights and siren then
            -- 両方ON -> 光ON / 音OFF
            lights = true
            siren = false
        else
            -- 光ON / 音OFF -> 両方OFF
            lights = false
            siren = false
        end
    elseif action == 'cycle_tone' then
        tone = (tone % maxTones) + 1
    else
        return
    end

    st:set('wu_pdveh_live', { l = lights, s = siren, t = tone, mem = nil }, true)
end)

---車両スポーン直後やプレート遅延反映に備えた段階的リトライ同期
---@param entity number
---@param delays? number[]
local function scheduleVehicleSync(entity, delays)
    if not storageReady or not next(pdCache) then return end
    if not entity or entity == 0 or not DoesEntityExist(entity) then return end
    if GetEntityType(entity) ~= 2 then return end
    if Entity(entity).state.wu_pdveh then return end
    if pendingSyncEntities[entity] then return end

    pendingSyncEntities[entity] = true
    local steps = delays or { 150, 600, 1500, 3000 }

    CreateThread(function()
        local elapsed = 0
        for i = 1, #steps do
            local target = steps[i]
            local waitMs = target - elapsed
            if waitMs > 0 then
                Wait(waitMs)
                elapsed = target
            end
            if not DoesEntityExist(entity) then break end
            if Entity(entity).state.wu_pdveh then break end
            if applyStateToVehicle(entity) then break end
        end
        pendingSyncEntities[entity] = nil
    end)
end

---サードパーティガレージ等でプレート設定が遅れた場合の同期フォールバック
RegisterNetEvent('wu-pdvehicle:server:requestSync', function(netId)
    if type(netId) ~= 'number' or not storageReady or not next(pdCache) then return end
    local veh = NetworkGetEntityFromNetworkId(netId)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return end
    if GetEntityType(veh) ~= 2 then return end
    if Entity(veh).state.wu_pdveh then return end

    if not applyStateToVehicle(veh) then
        -- クライアント側 SetVehicleNumberPlateText のサーバー反映遅延に備えて短時間だけ再照合
        scheduleVehicleSync(veh, { 350, 1000 })
    end
end)

-- ============================================================================
-- ガレージ出庫・スポーン時の自動復元フック
-- ============================================================================

-- 1. Qbox Garages 直接フック（最速・確実）
AddEventHandler('qbx_garages:server:vehicleSpawned', function(veh)
    if not storageReady then return end
    if not veh or veh == 0 or not DoesEntityExist(veh) then return end
    if not applyStateToVehicle(veh) then
        scheduleVehicleSync(veh, { 250, 900 })
    end
end)

-- 2. 汎用 OneSync 車両生成フック（他社ガレージ・リログ後スポーンも自動復元）
AddEventHandler('entityCreated', function(entity)
    if not storageReady or not next(pdCache) then return end
    if not entity or entity == 0 or not DoesEntityExist(entity) then return end
    if GetEntityType(entity) ~= 2 then return end
    local popType = GetEntityPopulationType(entity)
    if popType >= 1 and popType <= 5 then return end

    -- 他社ガレージの遅延プレート適用・レプリケーション遅延まで段階的に照合（成功次第即終了）
    scheduleVehicleSync(entity, { 150, 600, 1500, 3000 })
end)

-- 3. 起動時ロード＆既存車両への再適用（ensure / restart wu-pdvehicle 時も即復元）
CreateThread(function()
    Wait(250)
    loadAllRecords()

    local vehicles = GetAllVehicles()
    if type(vehicles) == 'table' then
        for i = 1, #vehicles do
            local veh = vehicles[i]
            if DoesEntityExist(veh) then
                applyStateToVehicle(veh)
            end
        end
    end
end)

AddEventHandler('playerDropped', function()
    playerCooldown[source] = nil
    liveStateCooldown[source] = nil
end)
