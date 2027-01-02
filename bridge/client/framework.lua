Bridge = Bridge or {}
Bridge.Framework = Bridge.Framework or {}

local fwObject = nil
local playerLoadedCallbacks = {}
local jobUpdateCallbacks = {}

-- クロスリソース Export（exports.qbx_core:GetPlayerData / GetGroups）の毎フレーム連打による
-- メインスレッド詰まり（FPS低下）を防ぐイベント駆動＋短時間TTLキャッシュ
local cachedPlayerData = nil
local cachedPlayerDataAt = -1
local PLAYER_DATA_CACHE_TTL_MS = 500

---クライアント側 PlayerData キャッシュを即時無効化する
function Bridge.Framework.InvalidateCache()
    cachedPlayerData = nil
    cachedPlayerDataAt = -1
end

---フレームワークオブジェクトを遅延取得する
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

---QBCore / Qbox の PlayerData を統一形式に変換
local function normalizeQBPlayerData(pd)
    if not pd or not next(pd) then return nil end
    local charinfo = pd.charinfo or {}
    local fullName = pd.name or 'Unknown'
    if charinfo.firstname or charinfo.lastname then
        fullName = ('%s %s'):format(charinfo.firstname or '', charinfo.lastname or ''):gsub('^%s*(.-)%s*$', '%1')
    end

    local job = pd.job or {}
    local gradeLevel = 0
    local jobIsBoss = job.isboss == true
    if type(job.grade) == 'table' then
        gradeLevel = tonumber(job.grade.level) or 0
        if job.grade.isboss == true then jobIsBoss = true end
    else
        gradeLevel = tonumber(job.grade) or 0
    end

    local gang = pd.gang or {}
    local gangGradeLevel = 0
    local gangIsBoss = gang.isboss == true
    if type(gang.grade) == 'table' then
        gangGradeLevel = tonumber(gang.grade.level) or 0
        if gang.grade.isboss == true then gangIsBoss = true end
    else
        gangGradeLevel = tonumber(gang.grade) or 0
    end

    local jobs = {}
    if type(pd.jobs) == 'table' then
        for jName, jGrade in pairs(pd.jobs) do
            if type(jName) == 'string' then
                local g = type(jGrade) == 'table' and tonumber(jGrade.level) or tonumber(jGrade) or 0
                jobs[jName:lower()] = g
            end
        end
    end
    if type(job.name) == 'string' and job.name ~= '' then
        jobs[job.name:lower()] = gradeLevel
    end

    local money = pd.money or {}

    return {
        identifier = pd.citizenid or tostring(GetPlayerServerId(PlayerId())),
        name = fullName,
        job = {
            name = job.name or 'unemployed',
            label = job.label or 'Unemployed',
            type = job.type or '',
            grade = gradeLevel,
            onduty = (job.onduty == true or job.onduty == 1),
            isboss = jobIsBoss,
        },
        gang = {
            name = gang.name or 'none',
            label = gang.label or 'No Gang',
            grade = gangGradeLevel,
            isboss = gangIsBoss,
        },
        jobs = jobs,
        money = {
            cash = tonumber(money.cash) or 0,
            bank = tonumber(money.bank) or 0,
        },
    }
end

---ESX の PlayerData を統一形式に変換
local function normalizeESXPlayerData(pd)
    if not pd or not next(pd) then return nil end
    local job = pd.job or {}
    local cash, bank = 0, 0
    if type(pd.accounts) == 'table' then
        for _, acc in ipairs(pd.accounts) do
            if acc.name == 'money' or acc.name == 'cash' then
                cash = tonumber(acc.money) or 0
            elseif acc.name == 'bank' then
                bank = tonumber(acc.money) or 0
            end
        end
    end

    local jobName = job.name or 'unemployed'
    local jobGrade = tonumber(job.grade) or 0
    local jobs = { [tostring(jobName):lower()] = jobGrade }

    return {
        identifier = pd.identifier or tostring(GetPlayerServerId(PlayerId())),
        name = ('%s %s'):format(pd.firstName or '', pd.lastName or ''):gsub('^%s*(.-)%s*$', '%1'),
        job = {
            name = jobName,
            label = job.label or 'Unemployed',
            grade = jobGrade,
            onduty = true,
            isboss = (job.grade_name == 'boss'),
        },
        gang = {
            name = 'none',
            label = 'No Gang',
            grade = 0,
            isboss = false,
        },
        jobs = jobs,
        money = {
            cash = cash,
            bank = bank,
        },
    }
end

---Standalone のデフォルト PlayerData
local function getStandalonePlayerData()
    local serverId = GetPlayerServerId(PlayerId())
    return {
        identifier = ('standalone:%s'):format(serverId),
        name = GetPlayerName(PlayerId()) or ('Player %d'):format(serverId),
        job = {
            name = 'unemployed',
            label = 'Unemployed',
            grade = 0,
            onduty = true,
            isboss = false,
        },
        gang = {
            name = 'none',
            label = 'No Gang',
            grade = 0,
            isboss = false,
        },
        jobs = { unemployed = 0 },
        money = {
            cash = 0,
            bank = 0,
        },
    }
end

---クライアント側のプレイヤーデータを正規化形式で取得する
---高頻度ループや ox_target の canInteract から呼ばれても負荷が跳ねないよう、
---イベント駆動無効化＋短時間キャッシュ（500ms）を行う。
---@param forceRefresh? boolean true の場合はキャッシュを無視して最新を取得
---@return table playerData `{ identifier, name, job, gang, jobs, money }`
function Bridge.Framework.GetPlayerData(forceRefresh)
    local now = GetGameTimer()
    if not forceRefresh and cachedPlayerData and (now - cachedPlayerDataAt) < PLAYER_DATA_CACHE_TTL_MS then
        return cachedPlayerData
    end

    local fw = Bridge.FrameworkName or 'standalone'
    local result = nil

    if fw == 'qbx' and Bridge.ResourceState('qbx_core') then
        local ok, pd = pcall(function()
            return exports.qbx_core:GetPlayerData()
        end)
        if ok and pd then
            local normalized = normalizeQBPlayerData(pd)
            if normalized then
                -- Qbox マルチジョブ（GetGroups）も統合して兼務ジョブを漏れなく取得
                local gOk, groups = pcall(function()
                    return exports.qbx_core:GetGroups()
                end)
                if gOk and type(groups) == 'table' then
                    normalized.jobs = normalized.jobs or {}
                    for gName, gGrade in pairs(groups) do
                        if type(gName) == 'string' then
                            local key = gName:lower()
                            local gradeNum = tonumber(gGrade) or 0
                            if normalized.jobs[key] == nil or gradeNum > normalized.jobs[key] then
                                normalized.jobs[key] = gradeNum
                            end
                        end
                    end
                end
                result = normalized
            end
        end
    elseif fw == 'qb' then
        local core = getFrameworkObject()
        if core and core.Functions and core.Functions.GetPlayerData then
            local pd = core.Functions.GetPlayerData()
            result = normalizeQBPlayerData(pd)
        end
    elseif fw == 'esx' then
        local esx = getFrameworkObject()
        if esx and esx.GetPlayerData then
            local pd = esx.GetPlayerData()
            result = normalizeESXPlayerData(pd)
        end
    end

    if not result then
        result = getStandalonePlayerData()
    end

    cachedPlayerData = result
    cachedPlayerDataAt = now
    return result
end

---クライアント側プレイヤーが所持する全ジョブ（メイン＋兼務マルチジョブ）を取得する
---@return table<string, number> jobs `{ [lowerJobName] = grade }`
function Bridge.Framework.GetPlayerJobs()
    local pData = Bridge.Framework.GetPlayerData()
    local jobs = {}
    if type(pData) == 'table' then
        if type(pData.jobs) == 'table' then
            for k, v in pairs(pData.jobs) do
                if type(k) == 'string' then
                    jobs[k:lower()] = tonumber(v) or 0
                end
            end
        end
        if type(pData.job) == 'table' and type(pData.job.name) == 'string' and pData.job.name ~= '' then
            local key = pData.job.name:lower()
            local grade = tonumber(pData.job.grade) or 0
            if jobs[key] == nil or grade > jobs[key] then
                jobs[key] = grade
            end
        end
    end
    return jobs
end

---指定したジョブおよび最低グレード条件を満たしているか判定する（兼務マルチジョブ対応）
---@param jobName string|string[] ジョブ名またはジョブ名配列
---@param minGrade? number 最低グレード（省略時 0）
---@return boolean
function Bridge.Framework.HasJob(jobName, minGrade)
    if not jobName then return true end
    minGrade = tonumber(minGrade) or 0

    local jobs = Bridge.Framework.GetPlayerJobs()
    if type(jobName) == 'table' then
        for _, name in ipairs(jobName) do
            local key = tostring(name or ''):lower()
            if jobs[key] ~= nil and jobs[key] >= minGrade then
                return true
            end
        end
        return false
    end

    local key = tostring(jobName or ''):lower()
    return jobs[key] ~= nil and jobs[key] >= minGrade
end

---プレイヤーロード時のコールバックを登録する
---@param cb fun(playerData: table)
function Bridge.Framework.OnPlayerLoaded(cb)
    if type(cb) ~= 'function' then return end
    playerLoadedCallbacks[#playerLoadedCallbacks + 1] = cb
end

---ジョブ変更時のコールバックを登録する
---@param cb fun(jobData: table)
function Bridge.Framework.OnJobUpdate(cb)
    if type(cb) ~= 'function' then return end
    jobUpdateCallbacks[#jobUpdateCallbacks + 1] = cb
end

local function notifyPlayerLoaded()
    Bridge.Framework.InvalidateCache()
    local data = Bridge.Framework.GetPlayerData(true)
    for i = 1, #playerLoadedCallbacks do
        pcall(playerLoadedCallbacks[i], data)
    end
end

local function notifyJobUpdate()
    Bridge.Framework.InvalidateCache()
    local data = Bridge.Framework.GetPlayerData(true)
    local job = data and data.job
    for i = 1, #jobUpdateCallbacks do
        pcall(jobUpdateCallbacks[i], job)
    end
end

-- 各フレームワークのイベントリスナー統合（状態変更時は即座にキャッシュ無効化）
RegisterNetEvent('QBCore:Player:SetPlayerData', function()
    Bridge.Framework.InvalidateCache()
end)

RegisterNetEvent('QBCore:Client:OnPlayerLoaded', function()
    notifyPlayerLoaded()
end)

RegisterNetEvent('QBCore:Client:OnPlayerUnload', function()
    Bridge.Framework.InvalidateCache()
end)

RegisterNetEvent('QBCore:Client:OnJobUpdate', function()
    notifyJobUpdate()
end)

RegisterNetEvent('QBCore:Client:OnGangUpdate', function()
    Bridge.Framework.InvalidateCache()
end)

RegisterNetEvent('QBCore:Client:SetDuty', function()
    Bridge.Framework.InvalidateCache()
end)

RegisterNetEvent('qbx_core:client:onGroupUpdate', function()
    Bridge.Framework.InvalidateCache()
end)

RegisterNetEvent('esx:playerLoaded', function()
    Bridge.Framework.InvalidateCache()
    Wait(500)
    notifyPlayerLoaded()
end)

RegisterNetEvent('esx:setJob', function()
    Bridge.Framework.InvalidateCache()
    Wait(100)
    notifyJobUpdate()
end)

RegisterNetEvent('esx:setAccountMoney', function()
    Bridge.Framework.InvalidateCache()
end)

-- Standalone またはリソース再起動時に既にスポーン済みの場合のハンドリング
AddEventHandler('playerSpawned', function()
    Bridge.Framework.InvalidateCache()
    if Bridge.FrameworkName == 'standalone' then
        notifyPlayerLoaded()
    end
end)
