Locales = Locales or {}

local FALLBACK_LOCALE = 'en'

--- ロケール文字列を正規化する（'auto' / 空文字は nil、'ja-JP' -> 'ja' 等に対応）
--- @param raw any
--- @return string|nil
local function normalizeLocaleCode(raw)
    if type(raw) ~= 'string' then return nil end
    local trimmed = raw:match('^%s*(.-)%s*$'):lower()
    if trimmed == '' or trimmed == 'auto' then return nil end
    if Locales[trimmed] then return trimmed end
    local short = trimmed:match('^([a-z]+)[_%-]')
    if short and Locales[short] then return short end
    return trimmed
end

--- 現在の設定言語コードを返す
--- @return string
local function getActiveLocale()
    local cfgLang = normalizeLocaleCode(Config and Config.Locale)
    if cfgLang and Locales[cfgLang] then
        return cfgLang
    end

    local oxLang = normalizeLocaleCode(GetConvar('ox:locale', ''))
    if oxLang and Locales[oxLang] then
        return oxLang
    end

    local qbLang = normalizeLocaleCode(GetConvar('qb_locale', ''))
    if qbLang and Locales[qbLang] then
        return qbLang
    end

    if Locales['ja'] then
        return 'ja'
    end

    return FALLBACK_LOCALE
end

--- 指定キーの翻訳文字列を取得し、%{var} プレースホルダを置換する
--- @param key string 翻訳キー
--- @param subs table? 置換変数のテーブル（例: { amount = 500 }）
--- @return string
function L(key, subs)
    if not key then return '' end

    local activeLang = getActiveLocale()
    local dict = Locales[activeLang] or {}
    local fallbackDict = Locales[FALLBACK_LOCALE] or {}

    local text = dict[key] or fallbackDict[key] or key

    if type(subs) == 'table' then
        text = text:gsub('%%{([%w_]+)}', function(varName)
            local val = subs[varName]
            return val ~= nil and tostring(val) or ('%{' .. varName .. '}')
        end)
    end

    return text
end

--- 互換エイリアス: `_L(key, arg1, ...)`（`%s` 可変引数フォーマットおよび `%{var}` テーブル置換の両対応）
--- @param key string
--- @param ... any
--- @return string
function _L(key, ...)
    local n = select('#', ...)
    if n == 0 then
        return L(key)
    end
    local first = ...
    if n == 1 and type(first) == 'table' then
        return L(key, first)
    end
    local text = L(key)
    local ok, formatted = pcall(string.format, text, ...)
    return ok and formatted or text
end

--- NUIへの一括注入用に、フォールバック言語とマージ済みの現在の言語辞書テーブル一式を返す
--- @return table<string, string>
function GetLocaleTable()
    local merged = {}
    local fallbackDict = Locales[FALLBACK_LOCALE] or {}
    for k, v in pairs(fallbackDict) do
        merged[k] = v
    end

    local activeLang = getActiveLocale()
    local activeDict = Locales[activeLang] or {}
    for k, v in pairs(activeDict) do
        merged[k] = v
    end

    return merged
end
