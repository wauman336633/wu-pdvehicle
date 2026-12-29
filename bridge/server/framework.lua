Bridge = Bridge or {}
Bridge.Framework = Bridge.Framework or {}

local fwObject = nil

---サーバー側フレームワークオブジェクトを遅延取得する
local function getFrameworkObject()
    if fwObject then return fwObject end
    local fw = Bridge.FrameworkName or (Bridge.Active and Bridge.Active.Framework) or 'standalone'

    if fw == 'qb' and Bridge.ResourceState('qb-core') then
        local ok, obj = pcall(function()
            return exports['qb-core']:GetCoreObject()
        end)
        if ok then fwObject = obj end
    elseif fw == 'esx' and Bridge.ResourceState('es_extended') then
        local ok, obj = pcall(function()
            return exports['es_extended']:getSharedObject()
        end)
        if ok then fwObject = obj end
    end

    return fwObject
end

---Standalone用のKVP所持金キーを生成する
local function getStandaloneMoneyKey(source, moneyType)
    local id = Bridge.Framework.GetIdentifier(source) or tostring(source)
    return ('%s:standalone_money:%s:%s'):format(GetCurrentResourceName(), id, moneyType or 'cash')
end

---フレームワーク固有のPlayerオブジェクトを取得する
---@param source number プレイヤーのサーバーID
---@return table|nil
function Bridge.Framework.GetPlayer(source)
    source = tonumber(source)
    if not source or source <= 0 then return nil end

    local fw = Bridge.FrameworkName or 'standalone'

    if fw == 'qbx' and Bridge.ResourceState('qbx_core') then
        local ok, player = pcall(function()
            return exports.qbx_core:GetPlayer(source)
        end)
        if ok then return player end
    elseif fw == 'qb' then
        local core = getFrameworkObject()
        if core and core.Functions and core.Functions.GetPlayer then
            return core.Functions.GetPlayer(source)
        end
    elseif fw == 'esx' then
        local esx = getFrameworkObject()
        if esx and esx.GetPlayerFromId then
            return esx.GetPlayerFromId(source)
        end
    end

    -- Standalone fallback object
    return {
        source = source,
        standalone = true,
    }
end

---プレイヤーの一意識別子（citizenid / identifier / license）を取得する
---@param source number プレイヤーのサーバーID
---@return string|nil
function Bridge.Framework.GetIdentifier(source)
    source = tonumber(source)
    if not source or source <= 0 then return nil end

    local fw = Bridge.FrameworkName or 'standalone'
    local player = Bridge.Framework.GetPlayer(source)

    if (fw == 'qb' or fw == 'qbx') and player and player.PlayerData then
        return player.PlayerData.citizenid
    elseif fw == 'esx' and player and player.identifier then
        return player.identifier
    end

    -- Standalone: license 識別子を取得（未取得時は discord -> steam -> source フォールバック）
    if GetPlayerIdentifierByType then
        local license = GetPlayerIdentifierByType(source, 'license')
        if license then return license end
        local discord = GetPlayerIdentifierByType(source, 'discord')
        if discord then return discord end
    end

    local numIds = GetNumPlayerIdentifiers(source) or 0
    for i = 0, numIds - 1 do
        local id = GetPlayerIdentifier(source, i)
        if id and id:find('^license:') then
            return id
        end
    end

    return ('standalone:%d'):format(source)
end

---正規化されたプレイヤー情報を取得する
---@param source number プレイヤーのサーバーID
---@return table|nil `{ source, identifier, name, job = { name, label, grade, onduty }, money = { cash, bank } }`
function Bridge.Framework.GetPlayerInfo(source)
    source = tonumber(source)
    if not source or source <= 0 then return nil end

    local fw = Bridge.FrameworkName or 'standalone'
    local player = Bridge.Framework.GetPlayer(source)
    local identifier = Bridge.Framework.GetIdentifier(source)
    if not identifier then return nil end

    if (fw == 'qb' or fw == 'qbx') and player and player.PlayerData then
        local pd = player.PlayerData
        local charinfo = pd.charinfo or {}
        local fullName = GetPlayerName(source) or 'Unknown'
        if charinfo.firstname or charinfo.lastname then
            fullName = ('%s %s'):format(charinfo.firstname or '', charinfo.lastname or ''):gsub('^%s*(.-)%s*$', '%1')
        end

        local job = pd.job or {}
        local gradeLevel = 0
        local gradeName = ''
        if type(job.grade) == 'table' then
            gradeLevel = tonumber(job.grade.level) or 0
            gradeName = tostring(job.grade.name or '')
        else
            gradeLevel = tonumber(job.grade) or 0
        end

        local gang = pd.gang or {}
        local gangGradeLevel = 0
        local gangGradeName = ''
        if type(gang.grade) == 'table' then
            gangGradeLevel = tonumber(gang.grade.level) or 0
            gangGradeName = tostring(gang.grade.name or '')
        else
            gangGradeLevel = tonumber(gang.grade) or 0
        end

        local money = pd.money or {}

        -- マルチジョブ保有リスト（配列: UI向け）と高速参照マップ（{ [lowerJobName] = grade }）を両方構築
        local jobsMap = {}
        local heldJobs = {}
        local rawJobsMap = type(pd.jobs) == 'table' and pd.jobs or {}
        local sharedJobs = nil
        if Bridge.ResourceState('qbx_core') then
            local okJ, jDefs = pcall(function() return exports.qbx_core:GetJobs() end)
            if okJ and type(jDefs) == 'table' then sharedJobs = jDefs end
            local gOk, groups = pcall(function() return exports.qbx_core:GetGroups(source) end)
            if gOk and type(groups) == 'table' then
                for gName, gGrade in pairs(groups) do
                    if type(gName) == 'string' then
                        local lk = gName:lower()
                        local gl = math.floor(tonumber(gGrade) or 0)
                        if jobsMap[lk] == nil or gl > jobsMap[lk] then
                            jobsMap[lk] = gl
                        end
                    end
                end
            end
        end

        local primaryJobName = tostring(job.name or 'unemployed'):lower()
        local seenHeld = {}
        for jName, gLvl in pairs(rawJobsMap) do
            if type(jName) == 'string' then
                local lk = jName:lower()
                local gl = type(gLvl) == 'table' and math.floor(tonumber(gLvl.level) or 0) or math.floor(tonumber(gLvl) or 0)
                if jobsMap[lk] == nil or gl > jobsMap[lk] then
                    jobsMap[lk] = gl
                end
                if lk ~= '' and lk ~= 'unemployed' and not seenHeld[lk] then
                    seenHeld[lk] = true
                    local def = sharedJobs and sharedJobs[lk]
                    local gDef = def and def.grades and (def.grades[gl] or def.grades[tostring(gl)])
                    heldJobs[#heldJobs + 1] = {
                        name = lk,
                        label = (def and def.label) or lk,
                        grade = gl,
                        gradeName = (gDef and gDef.name) or ('G' .. gl),
                        isPrimary = (lk == primaryJobName),
                    }
                end
            end
        end
        if primaryJobName ~= '' then
            jobsMap[primaryJobName] = gradeLevel
        end
        if primaryJobName ~= 'unemployed' and not seenHeld[primaryJobName] then
            heldJobs[#heldJobs + 1] = {
                name = primaryJobName,
                label = job.label or primaryJobName,
                grade = gradeLevel,
                gradeName = gradeName ~= '' and gradeName or ('G' .. gradeLevel),
                isPrimary = true,
            }
        end
        table.sort(heldJobs, function(a, b)
            if a.isPrimary ~= b.isPrimary then return a.isPrimary end
            return a.label < b.label
        end)

        return {
            source = source,
            identifier = identifier,
            name = fullName,
            job = {
                name = job.name or 'unemployed',
                label = job.label or 'Unemployed',
                grade = gradeLevel,
                gradeName = gradeName,
                onduty = (job.onduty == true or job.onduty == 1),
            },
            jobs = heldJobs,
            jobsMap = jobsMap,
            gang = {
                name = gang.name or 'none',
                label = gang.label or 'No Gang',
                grade = gangGradeLevel,
                gradeName = gangGradeName,
            },
            money = {
                cash = tonumber(money.cash) or 0,
                bank = tonumber(money.bank) or 0,
            },
        }
    elseif fw == 'esx' and player then
        local job = (player.getJob and player.getJob()) or player.job or {}
        local name = (player.getName and player.getName()) or GetPlayerName(source) or 'Unknown'
        local jobName = job.name or 'unemployed'
        local jobGrade = tonumber(job.grade) or 0
        local jobGradeName = tostring(job.grade_label or job.grade_name or '')
        local jobsMap = { [tostring(jobName):lower()] = jobGrade }
        local heldJobs = {}
        if tostring(jobName):lower() ~= 'unemployed' then
            heldJobs[1] = {
                name = tostring(jobName):lower(),
                label = job.label or jobName,
                grade = jobGrade,
                gradeName = jobGradeName ~= '' and jobGradeName or ('G' .. jobGrade),
                isPrimary = true,
            }
        end

        return {
            source = source,
            identifier = identifier,
            name = name,
            job = {
                name = jobName,
                label = job.label or 'Unemployed',
                grade = jobGrade,
                gradeName = jobGradeName,
                onduty = true,
            },
            jobs = heldJobs,
            jobsMap = jobsMap,
            gang = {
                name = 'none',
                label = 'No Gang',
                grade = 0,
                gradeName = 'Unaffiliated',
            },
            money = {
                cash = Bridge.Framework.GetMoney(source, 'cash'),
                bank = Bridge.Framework.GetMoney(source, 'bank'),
            },
        }
    end

    -- Standalone
    return {
        source = source,
        identifier = identifier,
        name = GetPlayerName(source) or ('Player %d'):format(source),
        job = {
            name = 'unemployed',
            label = 'Unemployed',
            grade = 0,
            gradeName = 'Freelancer',
            onduty = true,
        },
        gang = {
            name = 'none',
            label = 'No Gang',
            grade = 0,
            gradeName = 'Unaffiliated',
        },
        money = {
            cash = Bridge.Framework.GetMoney(source, 'cash'),
            bank = Bridge.Framework.GetMoney(source, 'bank'),
        },
    }
end

---所持金を取得する
---@param source number サーバーID
---@param moneyType? 'cash'|'bank' 通貨種別（デフォルト 'cash'）
---@return number
function Bridge.Framework.GetMoney(source, moneyType)
    moneyType = moneyType or 'cash'
    local fw = Bridge.FrameworkName or 'standalone'
    local player = Bridge.Framework.GetPlayer(source)

    if (fw == 'qb' or fw == 'qbx') and player then
        if player.Functions and player.Functions.GetMoney then
            return tonumber(player.Functions.GetMoney(moneyType)) or 0
        elseif player.PlayerData and player.PlayerData.money then
            return tonumber(player.PlayerData.money[moneyType]) or 0
        end
    elseif fw == 'esx' and player then
        local esxAccount = (moneyType == 'cash') and 'money' or moneyType
        if player.getAccount then
            local acc = player.getAccount(esxAccount)
            return acc and tonumber(acc.money) or 0
        end
    end

    -- Standalone: Server KVP上の仮想所持金（初期値 10000）
    local key = getStandaloneMoneyKey(source, moneyType)
    local val = GetResourceKvpInt(key)
    if val == 0 and GetResourceKvpString(key .. '_init') ~= '1' then
        SetResourceKvpInt(key, 10000)
        SetResourceKvp(key .. '_init', '1')
        return 10000
    end
    return val
end

---所持金を追加する
---@param source number サーバーID
---@param moneyType? 'cash'|'bank' 通貨種別
---@param amount number 金額
---@param reason? string 理由
---@return boolean
function Bridge.Framework.AddMoney(source, moneyType, amount, reason)
    moneyType = moneyType or 'cash'
    amount = math.floor(tonumber(amount) or 0)
    if amount <= 0 then return false end

    local fw = Bridge.FrameworkName or 'standalone'
    local player = Bridge.Framework.GetPlayer(source)

    if (fw == 'qb' or fw == 'qbx') and player and player.Functions and player.Functions.AddMoney then
        return player.Functions.AddMoney(moneyType, amount, reason or Bridge.ResourceName) == true
    elseif fw == 'esx' and player then
        local esxAccount = (moneyType == 'cash') and 'money' or moneyType
        if player.addAccountMoney then
            player.addAccountMoney(esxAccount, amount, reason or Bridge.ResourceName)
            return true
        end
    end

    -- Standalone: Server KVP上の仮想所持金を更新
    local current = Bridge.Framework.GetMoney(source, moneyType)
    local key = getStandaloneMoneyKey(source, moneyType)
    SetResourceKvpInt(key, current + amount)
    SetResourceKvp(key .. '_init', '1')
    return true
end

---所持金を減算する
---@param source number サーバーID
---@param moneyType? 'cash'|'bank' 通貨種別
---@param amount number 金額
---@param reason? string 理由
---@return boolean
function Bridge.Framework.RemoveMoney(source, moneyType, amount, reason)
    moneyType = moneyType or 'cash'
    amount = math.floor(tonumber(amount) or 0)
    if amount <= 0 then return false end

    local current = Bridge.Framework.GetMoney(source, moneyType)
    if current < amount then return false end

    local fw = Bridge.FrameworkName or 'standalone'
    local player = Bridge.Framework.GetPlayer(source)

    if (fw == 'qb' or fw == 'qbx') and player and player.Functions and player.Functions.RemoveMoney then
        return player.Functions.RemoveMoney(moneyType, amount, reason or Bridge.ResourceName) == true
    elseif fw == 'esx' and player then
        local esxAccount = (moneyType == 'cash') and 'money' or moneyType
        if player.removeAccountMoney then
            player.removeAccountMoney(esxAccount, amount, reason or Bridge.ResourceName)
            return true
        end
    end

    -- Standalone: Server KVP上の仮想所持金を減算
    local key = getStandaloneMoneyKey(source, moneyType)
    SetResourceKvpInt(key, current - amount)
    SetResourceKvp(key .. '_init', '1')
    return true
end

---使用可能アイテムを登録する
---@param itemName string アイテム名
---@param cb fun(source: number, item: table)
function Bridge.Framework.RegisterUsableItem(itemName, cb)
    if type(itemName) ~= 'string' or type(cb) ~= 'function' then return end
    local fw = Bridge.FrameworkName or 'standalone'

    if fw == 'qbx' and Bridge.ResourceState('qbx_core') then
        pcall(function()
            exports.qbx_core:CreateUseableItem(itemName, function(source, item)
                cb(source, item)
            end)
        end)
        return
    elseif fw == 'qb' then
        local core = getFrameworkObject()
        if core and core.Functions and core.Functions.CreateUseableItem then
            core.Functions.CreateUseableItem(itemName, function(source, item)
                cb(source, item)
            end)
            return
        end
    elseif fw == 'esx' then
        local esx = getFrameworkObject()
        if esx and esx.RegisterUsableItem then
            esx.RegisterUsableItem(itemName, function(source, _, item)
                cb(source, item or { name = itemName })
            end)
            return
        end
    end

    Bridge.Debug('RegisterUsableItem skipped (standalone mode):', itemName)
end

---サーバーから対象クライアントに通知を送信する
---@param source number サーバーID
---@param message string メッセージ
---@param notifyType? 'inform'|'info'|'success'|'error'|'warning'
---@param duration? number ミリ秒
function Bridge.Framework.Notify(source, message, notifyType, duration)
    source = tonumber(source)
    if not source or source <= 0 then return end
    message = tostring(message or '')
    notifyType = notifyType or 'info'
    duration = tonumber(duration) or 5000

    if Bridge.ResourceState('ox_lib') then
        TriggerClientEvent('ox_lib:notify', source, {
            description = message,
            type = notifyType == 'info' and 'inform' or notifyType,
            duration = duration,
        })
        return
    end

    if Bridge.ResourceState('qb-core') then
        local qbType = (notifyType == 'info' or notifyType == 'inform') and 'primary' or notifyType
        TriggerClientEvent('QBCore:Notify', source, message, qbType, duration)
        return
    end

    if Bridge.ResourceState('es_extended') then
        TriggerClientEvent('esx:showNotification', source, message, notifyType, duration)
        return
    end

    TriggerClientEvent(('%s:client:notify'):format(Bridge.ResourceName), source, message, notifyType, duration)
end

---プレイヤーが管理者権限（ACE / フレームワーク権限 / Identifierホワイトリスト）を持つか判定する
---@param source number サーバーID
---@param permissions? string|string[] 許可する権限名リスト（省略時は {'admin', 'god', 'command'}）
---@return boolean
function Bridge.Framework.IsAdmin(source, permissions)
    source = tonumber(source)
    if not source or source <= 0 then return false end

    -- 1. ServerConfig / Config の個別Identifierホワイトリスト判定
    local whitelist = (ServerConfig and ServerConfig.AdminIdentifiers) or (Config and Config.AdminIdentifiers)
    if type(whitelist) == 'table' and #whitelist > 0 then
        local playerIds = {}
        local numIds = GetNumPlayerIdentifiers(source) or 0
        for i = 0, numIds - 1 do
            local id = GetPlayerIdentifier(source, i)
            if id then
                playerIds[id:lower()] = true
            end
        end
        local fwId = Bridge.Framework.GetIdentifier(source)
        if fwId then
            playerIds[fwId:lower()] = true
        end

        for _, allowedId in ipairs(whitelist) do
            if type(allowedId) == 'string' and allowedId ~= '' and playerIds[allowedId:lower()] then
                return true
            end
        end
    end

    -- 2. 権限リストの正規化
    local perms = permissions or (ServerConfig and ServerConfig.AdminPermissions) or (Config and Config.AdminPermissions) or { 'admin', 'god', 'command' }
    if type(perms) == 'string' then
        perms = { perms }
    end

    local srcStr = tostring(source)

    -- 3. FiveM 標準 ACE Permission 判定
    for _, perm in ipairs(perms) do
        if type(perm) == 'string' and perm ~= '' then
            if IsPlayerAceAllowed(srcStr, perm) then
                return true
            end
            if IsPlayerAceAllowed(srcStr, 'qbcore.' .. perm) then
                return true
            end
            if IsPlayerAceAllowed(srcStr, 'group.' .. perm) then
                return true
            end
        end
    end

    -- 4. フレームワーク固有の権限判定
    local fw = Bridge.FrameworkName or 'standalone'
    if fw == 'qbx' and Bridge.ResourceState('qbx_core') then
        local ok, res = pcall(function()
            return exports.qbx_core:HasPermission(source, perms)
        end)
        if ok and res == true then return true end
    elseif fw == 'qb' then
        local core = getFrameworkObject()
        if core and core.Functions and core.Functions.HasPermission then
            local ok, res = pcall(function()
                return core.Functions.HasPermission(source, perms)
            end)
            if ok and res == true then return true end
        end
    elseif fw == 'esx' then
        local player = Bridge.Framework.GetPlayer(source)
        if player and player.getGroup then
            local group = tostring(player.getGroup() or ''):lower()
            for _, perm in ipairs(perms) do
                if group == tostring(perm):lower() or group == 'superadmin' then
                    return true
                end
            end
        end
    end

    return false
end

---現在オンラインの全プレイヤー一覧を正規化して取得する
---@return table[] `{ { source, name, accountName, identifier, job, jobData, gangData } }`
function Bridge.Framework.GetOnlinePlayers()
    local list = {}
    local rawPlayers = GetPlayers() or {}

    for _, srcStr in ipairs(rawPlayers) do
        local src = tonumber(srcStr)
        if src and src > 0 then
            local info = Bridge.Framework.GetPlayerInfo(src)
            local accountName = GetPlayerName(src) or ('Player %d'):format(src)
            local charName = (info and info.name) or accountName
            local jobData = (info and info.job) or { name = 'unemployed', label = 'Unemployed', grade = 0, gradeName = '', onduty = true }
            local gangData = (info and info.gang) or { name = 'none', label = 'No Gang', grade = 0, gradeName = '' }

            list[#list + 1] = {
                source = src,
                name = charName,
                accountName = accountName,
                identifier = (info and info.identifier) or ('player:%d'):format(src),
                job = jobData.label or 'Unemployed',
                jobData = jobData,
                jobsData = (info and info.jobs) or {},
                gangData = gangData,
            }
        end
    end

    table.sort(list, function(a, b)
        return a.source < b.source
    end)

    return list
end

---登録されている全車両（Shared.Vehicles）を正規化して取得する
---@param imageBaseUrl? string デフォルトは 'https://docs.fivem.net/vehicles'
---@return table[] `{ { model, name, brand, category, type, price, image } }`
function Bridge.Framework.GetAllVehicles(imageBaseUrl)
    local baseUrl = (type(imageBaseUrl) == 'string' and imageBaseUrl ~= '') and imageBaseUrl:gsub('/+$', '') or 'https://docs.fivem.net/vehicles'
    local rawVehicles = nil

    if Bridge.ResourceState('qbx_core') then
        local ok, vehs = pcall(function()
            return exports.qbx_core:GetVehiclesByName()
        end)
        if ok and type(vehs) == 'table' then
            rawVehicles = vehs
        end
    end

    if not rawVehicles and Bridge.ResourceState('qb-core') then
        local core = getFrameworkObject()
        if core and core.Shared and type(core.Shared.Vehicles) == 'table' then
            rawVehicles = core.Shared.Vehicles
        end
    end

    local result = {}
    if type(rawVehicles) ~= 'table' then
        return result
    end

    local seen = {}
    for key, v in pairs(rawVehicles) do
        if type(v) == 'table' then
            local model = tostring(v.model or key):lower()
            if model ~= '' and not seen[model] then
                seen[model] = true
                result[#result + 1] = {
                    model = model,
                    name = tostring(v.name or model),
                    brand = tostring(v.brand or ''),
                    category = tostring(v.category or 'other'):lower(),
                    type = tostring(v.type or 'automobile'):lower(),
                    price = tonumber(v.price) or 0,
                    image = ('%s/%s.webp'):format(baseUrl, model),
                }
            end
        end
    end

    table.sort(result, function(a, b)
        return a.name:lower() < b.name:lower()
    end)

    return result
end

---grades テーブル（数値キーまたは文字列キー）を昇順配列へ正規化する
---@param rawGrades table
---@return table[] `{ { level, name, payment, isboss } }`
local function normalizeGradesTable(rawGrades)
    local grades = {}
    if type(rawGrades) ~= 'table' then return grades end

    for k, g in pairs(rawGrades) do
        local level = tonumber(k)
        if level ~= nil and type(g) == 'table' then
            grades[#grades + 1] = {
                level = level,
                name = tostring(g.name or g.label or ('Grade ' .. level)),
                payment = tonumber(g.payment) or 0,
                isboss = g.isboss == true,
            }
        end
    end

    table.sort(grades, function(a, b)
        return a.level < b.level
    end)

    return grades
end

---登録されている全ジョブ（Shared.Jobs）を正規化して取得する
---@return table[] `{ { name, label, type, defaultDuty, grades = { { level, name, payment, isboss } } } }`
function Bridge.Framework.GetAllJobs()
    local rawJobs = nil

    if Bridge.ResourceState('qbx_core') then
        local ok, jobs = pcall(function()
            return exports.qbx_core:GetJobs()
        end)
        if ok and type(jobs) == 'table' then
            rawJobs = jobs
        end
    end

    if not rawJobs and Bridge.ResourceState('qb-core') then
        local core = getFrameworkObject()
        if core and core.Shared and type(core.Shared.Jobs) == 'table' then
            rawJobs = core.Shared.Jobs
        end
    end

    local result = {}
    if type(rawJobs) ~= 'table' then return result end

    for jobKey, v in pairs(rawJobs) do
        if type(v) == 'table' then
            local name = tostring(jobKey)
            result[#result + 1] = {
                name = name,
                label = tostring(v.label or name),
                type = tostring(v.type or 'general'):lower(),
                defaultDuty = v.defaultDuty ~= false,
                grades = normalizeGradesTable(v.grades),
            }
        end
    end

    table.sort(result, function(a, b)
        if a.name == 'unemployed' then return true end
        if b.name == 'unemployed' then return false end
        return a.label:lower() < b.label:lower()
    end)

    return result
end

---登録されている全ギャング（Shared.Gangs）を正規化して取得する
---@return table[] `{ { name, label, grades = { { level, name, payment, isboss } } } }`
function Bridge.Framework.GetAllGangs()
    local rawGangs = nil

    if Bridge.ResourceState('qbx_core') then
        local ok, gangs = pcall(function()
            return exports.qbx_core:GetGangs()
        end)
        if ok and type(gangs) == 'table' then
            rawGangs = gangs
        end
    end

    if not rawGangs and Bridge.ResourceState('qb-core') then
        local core = getFrameworkObject()
        if core and core.Shared and type(core.Shared.Gangs) == 'table' then
            rawGangs = core.Shared.Gangs
        end
    end

    local result = {}
    if type(rawGangs) ~= 'table' then return result end

    for gangKey, v in pairs(rawGangs) do
        if type(v) == 'table' then
            local name = tostring(gangKey)
            result[#result + 1] = {
                name = name,
                label = tostring(v.label or name),
                grades = normalizeGradesTable(v.grades),
            }
        end
    end

    table.sort(result, function(a, b)
        if a.name == 'none' then return true end
        if b.name == 'none' then return false end
        return a.label:lower() < b.label:lower()
    end)

    return result
end

---プレイヤーのジョブと階級を設定する
---@param source number サーバーID
---@param jobName string ジョブ名
---@param gradeLevel number 階級レベル
---@return boolean
function Bridge.Framework.SetJob(source, jobName, gradeLevel)
    source = tonumber(source)
    gradeLevel = math.floor(tonumber(gradeLevel) or 0)
    if not source or not jobName or jobName == '' then return false end

    local player = Bridge.Framework.GetPlayer(source)
    if player and player.Functions and player.Functions.SetJob then
        local ok, res = pcall(function()
            return player.Functions.SetJob(jobName, gradeLevel)
        end)
        if ok and res ~= false then return true end
    elseif player and player.setJob then
        local ok = pcall(function()
            player.setJob(jobName, gradeLevel)
        end)
        if ok then return true end
    end

    return false
end

---マルチジョブ：プレイヤーの保有ジョブ枠に追加（主職は維持）
---@param source number
---@param jobName string
---@param gradeLevel number
---@return boolean ok, string? errCode
function Bridge.Framework.AddJob(source, jobName, gradeLevel)
    source = tonumber(source)
    gradeLevel = math.floor(tonumber(gradeLevel) or 0)
    if not source or not jobName or jobName == '' or jobName == 'unemployed' then
        return false, 'error_invalid_job'
    end

    if Bridge.FrameworkName == 'qbx' and Bridge.ResourceState('qbx_core') then
        local citizenid = Bridge.Framework.GetIdentifier(source)
        if not citizenid then return false, 'error_invalid_player' end
        local ok, res, errObj = pcall(function()
            return exports.qbx_core:AddPlayerToJob(citizenid, jobName, gradeLevel)
        end)
        if ok and res == true then
            return true, nil
        end
        if type(errObj) == 'table' and errObj.code == 'max_jobs' then
            return false, 'error_max_jobs_reached'
        end
        return false, 'error_invalid_job'
    end

    -- 非Qbox環境は通常SetJobへフォールバック
    return Bridge.Framework.SetJob(source, jobName, gradeLevel), nil
end

---マルチジョブ：プレイヤーの保有ジョブから指定ジョブを削除
---@param source number
---@param jobName string
---@return boolean ok
function Bridge.Framework.RemoveJob(source, jobName)
    source = tonumber(source)
    if not source or not jobName or jobName == '' or jobName == 'unemployed' then
        return false
    end

    if Bridge.FrameworkName == 'qbx' and Bridge.ResourceState('qbx_core') then
        local citizenid = Bridge.Framework.GetIdentifier(source)
        if not citizenid then return false end
        local ok, res = pcall(function()
            return exports.qbx_core:RemovePlayerFromJob(citizenid, jobName)
        end)
        return ok and res == true
    end

    return Bridge.Framework.SetJob(source, 'unemployed', 0)
end

---マルチジョブ：保有済みジョブを主職へ切替
---@param source number
---@param jobName string
---@return boolean ok
function Bridge.Framework.SetPrimaryJob(source, jobName)
    source = tonumber(source)
    if not source or not jobName or jobName == '' then return false end

    if Bridge.FrameworkName == 'qbx' and Bridge.ResourceState('qbx_core') then
        local citizenid = Bridge.Framework.GetIdentifier(source)
        if not citizenid then return false end
        local ok, res = pcall(function()
            return exports.qbx_core:SetPlayerPrimaryJob(citizenid, jobName)
        end)
        return ok and res == true
    end

    return Bridge.Framework.SetJob(source, jobName, 0)
end

---プレイヤーのジョブ出勤状態（OnDuty）を切り替える
---@param source number サーバーID
---@param onDuty boolean 出勤状態
---@return boolean
function Bridge.Framework.SetJobDuty(source, onDuty)
    source = tonumber(source)
    if not source then return false end
    local dutyBool = onDuty == true

    local player = Bridge.Framework.GetPlayer(source)
    if player and player.Functions and player.Functions.SetJobDuty then
        pcall(function()
            player.Functions.SetJobDuty(dutyBool)
        end)
        TriggerClientEvent('QBCore:Client:SetDuty', source, dutyBool)
        return true
    end

    return false
end

---プレイヤーのギャングと階級を設定する
---@param source number サーバーID
---@param gangName string ギャング名
---@param gradeLevel number 階級レベル
---@return boolean
function Bridge.Framework.SetGang(source, gangName, gradeLevel)
    source = tonumber(source)
    gradeLevel = math.floor(tonumber(gradeLevel) or 0)
    if not source or not gangName or gangName == '' then return false end

    local player = Bridge.Framework.GetPlayer(source)
    if player and player.Functions and player.Functions.SetGang then
        local ok, res = pcall(function()
            return player.Functions.SetGang(gangName, gradeLevel)
        end)
        if ok and res ~= false then return true end
    end

    return false
end

---対象プレイヤーに車両の鍵を付与する（Qbox / QBCore 両対応）
---@param source number サーバーID
---@param plate string ナンバープレート
---@param vehicleEntity? number サーバー側の車両Entityハンドル
function Bridge.Framework.GiveVehicleKeys(source, plate, vehicleEntity)
    source = tonumber(source)
    if not source or source <= 0 then return end

    if vehicleEntity and vehicleEntity ~= 0 and Bridge.ResourceState('qbx_vehiclekeys') then
        pcall(function()
            exports.qbx_vehiclekeys:GiveKeys(source, vehicleEntity)
        end)
    end

    if type(plate) == 'string' and plate ~= '' then
        TriggerClientEvent('vehiclekeys:client:SetOwner', source, plate)
        TriggerClientEvent('qb-vehiclekeys:client:AddKeys', source, plate)
    end
end

---対象プレイヤーの所有車としてデータベース（player_vehicles）に車両を永久登録する
---@param source number 対象プレイヤーのサーバーID
---@param model string 車両モデル名（例: 'adder'）
---@param plate string ナンバープレート（最大8文字）
---@param props? table ox_lib / QBCore 車両プロパティテーブル
---@param vehicleEntity? number スポーン済み車両Entityハンドル（ある場合はstatebagにもvehicleidを設定）
---@return boolean ok, string? errorCode
function Bridge.Framework.RegisterOwnedVehicle(source, model, plate, props, vehicleEntity)
    source = tonumber(source)
    if not source or source <= 0 or type(model) ~= 'string' or model == '' then
        return false, 'error_invalid_vehicle'
    end

    local citizenid = Bridge.Framework.GetIdentifier(source)
    if not citizenid then
        return false, 'error_invalid_player'
    end

    props = type(props) == 'table' and props or {}
    if type(plate) == 'string' and plate ~= '' then
        props.plate = plate
    end

    -- 1. Qbox (qbx_vehicles)
    if Bridge.ResourceState('qbx_vehicles') then
        local ok, vehicleId, err = pcall(function()
            return exports.qbx_vehicles:CreatePlayerVehicle({
                model = model,
                citizenid = citizenid,
                props = props,
            })
        end)

        if ok and vehicleId then
            if vehicleEntity and vehicleEntity ~= 0 and DoesEntityExist(vehicleEntity) then
                pcall(function()
                    Entity(vehicleEntity).state:set('vehicleid', vehicleId, true)
                end)
            end
            return true, nil
        elseif ok and err and err.code == 'duplicate_plate' then
            return false, 'error_duplicate_plate'
        end
    end

    -- 2. QBCore / oxmysql fallback (player_vehicles 直接INSERT)
    if Bridge.ResourceState('oxmysql') then
        local cleanPlate = tostring(props.plate or plate or ''):gsub('^%s*(.-)%s*$', '%1')
        if cleanPlate == '' then
            cleanPlate = ('ADM%05d'):format(math.random(10000, 99999))
        end
        props.plate = cleanPlate
        props.engineHealth = props.engineHealth or 1000.0
        props.bodyHealth = props.bodyHealth or 1000.0
        props.fuelLevel = props.fuelLevel or 100.0
        local modelHash = joaat(model)
        props.model = modelHash

        local existsOk, existing = pcall(function()
            return exports.oxmysql:scalar_async('SELECT 1 FROM player_vehicles WHERE plate = ? LIMIT 1', { cleanPlate })
        end)
        if existsOk and existing ~= nil then
            return false, 'error_duplicate_plate'
        end

        local license = nil
        if GetPlayerIdentifierByType then
            license = GetPlayerIdentifierByType(source, 'license')
        end
        local player = Bridge.Framework.GetPlayer(source)
        if not license and player and player.PlayerData then
            license = player.PlayerData.license
        end

        local insOk, insertId = pcall(function()
            return exports.oxmysql:insert_async(
                'INSERT INTO player_vehicles (license, citizenid, vehicle, hash, mods, plate, state) VALUES (?, ?, ?, ?, ?, ?, ?)',
                {
                    license or citizenid,
                    citizenid,
                    model,
                    tostring(modelHash),
                    json.encode(props),
                    cleanPlate,
                    0,
                }
            )
        end)

        if insOk and insertId then
            return true, nil
        end
    end

    return false, 'error_vehicle_db_failed'
end

---プレート文字列を正規化する（大文字化・前後空白とスペース除去）
---@param plate string
---@return string
function Bridge.Framework.NormalizePlate(plate)
    if type(plate) ~= 'string' then return '' end
    return plate:upper():gsub('%s+', '')
end

---プレイヤーが所持する全ジョブ（メイン＋兼務マルチジョブ）を取得する
---@param source number サーバーID
---@return table<string, number> jobs `{ [lowerJobName] = grade }`, table|nil primaryJob
function Bridge.Framework.GetPlayerJobs(source)
    local info = Bridge.Framework.GetPlayerInfo(source)
    if not info then return {}, nil end

    local jobs = {}
    if type(info.jobsMap) == 'table' then
        for k, v in pairs(info.jobsMap) do
            if type(k) == 'string' then
                jobs[k:lower()] = tonumber(v) or 0
            end
        end
    elseif type(info.jobs) == 'table' then
        for k, v in pairs(info.jobs) do
            if type(k) == 'string' then
                jobs[k:lower()] = tonumber(v) or 0
            elseif type(v) == 'table' and type(v.name) == 'string' then
                jobs[v.name:lower()] = tonumber(v.grade) or 0
            end
        end
    end
    if type(info.job) == 'table' and type(info.job.name) == 'string' and info.job.name ~= '' then
        local key = info.job.name:lower()
        local grade = tonumber(info.job.grade) or 0
        if jobs[key] == nil or grade > jobs[key] then
            jobs[key] = grade
        end
    end
    return jobs, info.job
end

---プレイヤーが許可ジョブ（および必要に応じ出勤状態）を満たしているか判定する（兼務マルチジョブ対応）
---@param source number サーバーID
---@param allowedJobs table 例: { police = 0, ambulance = 0 } または { 'police' }
---@param requireDuty? boolean true の場合、アクティブジョブが出勤中(onduty)であることを必須にする
---@return boolean ok, string? errorKey
function Bridge.Framework.HasAllowedJob(source, allowedJobs, requireDuty)
    local fw = Bridge.FrameworkName or 'standalone'
    if fw == 'standalone' then
        if Config and Config.StandaloneAllowAll ~= false then
            return true, nil
        end
        return false, 'error_no_job'
    end

    local jobs, primaryJob = Bridge.Framework.GetPlayerJobs(source)
    if not primaryJob and not next(jobs) then
        return false, 'error_no_job'
    end

    local matchedAny = false
    local primaryMatched = false
    local primaryName = primaryJob and tostring(primaryJob.name or ''):lower() or ''
    local primaryGrade = primaryJob and (tonumber(primaryJob.grade) or 0) or 0

    if type(allowedJobs) == 'table' then
        for k, v in pairs(allowedJobs) do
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
    end

    if not matchedAny then
        return false, 'error_no_job'
    end

    if requireDuty then
        if not primaryMatched or (primaryJob and primaryJob.onduty == false) then
            return false, 'error_off_duty'
        end
    end

    return true, nil
end

---指定プレート（または車両Entity）が該当プレイヤーの所有車両か検証する
---@param source number サーバーID
---@param plate string ナンバープレート
---@param vehicleEntity? number 車両Entityハンドル
---@return boolean
function Bridge.Framework.IsVehicleOwned(source, plate, vehicleEntity)
    local fw = Bridge.FrameworkName or 'standalone'
    if fw == 'standalone' then
        return true
    end

    local identifier = Bridge.Framework.GetIdentifier(source)
    if not identifier or identifier == '' then
        return false
    end

    local normPlate = Bridge.Framework.NormalizePlate(plate)
    if normPlate == '' then
        return false
    end

    -- 1. Qbox (qbx_vehicles): StateBag の vehicleid があれば O(1)/高速確認
    if fw == 'qbx' and Bridge.ResourceState('qbx_vehicles') and vehicleEntity and vehicleEntity ~= 0 and DoesEntityExist(vehicleEntity) then
        local vehId = Entity(vehicleEntity).state.vehicleid
        if vehId then
            local ok, pv = pcall(function()
                return exports.qbx_vehicles:GetPlayerVehicle(vehId)
            end)
            if ok and type(pv) == 'table' then
                return tostring(pv.citizenid or '') == tostring(identifier)
            end
        end
    end

    -- 2. MySQL 所有車両テーブル確認 (Qbox/QBCore: player_vehicles, ESX: owned_vehicles)
    if Bridge.Storage and Bridge.Storage.IsSQLAvailable() then
        if fw == 'qbx' or fw == 'qb' then
            local found = Bridge.Storage.Scalar(
                "SELECT 1 FROM `player_vehicles` WHERE REPLACE(UPPER(TRIM(`plate`)), ' ', '') = ? AND `citizenid` = ? LIMIT 1",
                { normPlate, tostring(identifier) }
            )
            return found ~= nil
        elseif fw == 'esx' then
            local found = Bridge.Storage.Scalar(
                "SELECT 1 FROM `owned_vehicles` WHERE REPLACE(UPPER(TRIM(`plate`)), ' ', '') = ? AND `owner` = ? LIMIT 1",
                { normPlate, tostring(identifier) }
            )
            return found ~= nil
        end
    end

    -- SQL未導入の特殊環境では車両所有判定をブロックしない
    return true
end
