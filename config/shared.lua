Config = Config or {}

-- ============================================================================
-- 1. 基本・デバッグ・言語設定
-- ============================================================================
Config.Debug = false
Config.Locale = GetConvar('qb_locale', 'ja')

-- ============================================================================
-- 2. マルチ環境 Bridge 自動検出・ストレージ設定
-- ============================================================================
-- 'auto' | 'qb' | 'qbx' | 'esx' | 'standalone'
Config.Framework = 'auto'
-- 'auto' | 'ox' | 'qb' | 'native'
Config.UI = 'auto'
-- 'auto' | 'mysql' | 'kvp'
-- 'auto' は oxmysql 起動中なら自動で MySQL (wu_pdvehicles自動作成)、未導入時は KVP を使用します
Config.Storage = 'auto'

-- ============================================================================
-- 3. コマンド・権限・ロール（車両仕様）定義
-- ============================================================================
-- 共通コマンド名（PD・EMS・その他追加ジョブすべてこの1コマンドで開けます）
Config.Command = 'jobcar'
-- 必要に応じて追加エイリアスを指定可能（例: { 'pdcar', 'emscar' }）
Config.CommandAliases = {}

-- 利用可能なジョブと最低グレード（兼務マルチジョブも自動判定されます）
Config.AllowedJobs = {
    police = 0,
    ambulance = 0,
    ems = 0,
}

-- ジョブ名 -> 車両仕様ロールID のマッピング
-- 新しいジョブを追加する場合は、ここ＋Config.AllowedJobs＋下の Config.Roles に追記するだけです
Config.JobRoles = {
    police    = 'police',
    bcso      = 'police',
    sasp      = 'police',
    ambulance = 'ems',
    ems       = 'ems',
}

-- 車両仕様ロール定義（配列順が兼務プレイヤーのUI切替ボタン順になります）
Config.Roles = {
    {
        id                = 'police',
        labelKey          = 'role_police',
        titleKey          = 'ui_title',
        subtitleKey       = 'ui_subtitle',
        badgeActiveKey    = 'ui_badge_active',
        decalSectionKey   = 'ui_section_decals',
        disableBtnKey     = 'ui_btn_disable',
        notifySavedKey    = 'notify_saved',
        notifyDisabledKey = 'notify_disabled',
        themePrimary      = '#2563eb',
        ledLeft           = '#ef4444',
        ledRight          = '#2563eb',
        decalColors       = {
            { id = 'white', labelKey = 'ui_color_white', texture = 'assets/police_white.png' },
            { id = 'black', labelKey = 'ui_color_black', texture = 'assets/police_black.png' },
        },
        lightbar = {
            left  = { off = { 115, 28, 34 },  on = { 255, 52, 64 },   light = { 255, 24, 34 },  glow = { 255, 32, 42 },  core = { 255, 225, 225 } },
            right = { off = { 26, 58, 120 },  on = { 52, 158, 255 },  light = { 24, 118, 255 }, glow = { 28, 125, 255 }, core = { 215, 240, 255 } },
        },
        -- 警察（PD）専用サイレン音定義
        -- type = 'native' : GTA V バニラ音声 / カスタム .awc サーバーサイレンパック（任意で audioBank 指定可）
        -- type = 'audio'  : assets/sounds/ 内の .ogg / .wav / .mp3 ファイルを 3D 空間オーディオ再生（ファイル差し替え対応）
        sirens = {
            { id = 1, labelKey = 'siren_wail',     type = 'native', audioName = 'VEHICLES_HORNS_SIREN_1',        audioRef = 0 },
            { id = 2, labelKey = 'siren_yelp',     type = 'native', audioName = 'VEHICLES_HORNS_SIREN_2',        audioRef = 0 },
            { id = 3, labelKey = 'siren_priority', type = 'native', audioName = 'VEHICLES_HORNS_POLICE_WARNING', audioRef = 0 },
        },
    },
    {
        id                = 'ems',
        labelKey          = 'role_ems',
        titleKey          = 'ui_title_ems',
        subtitleKey       = 'ui_subtitle_ems',
        badgeActiveKey    = 'ui_badge_active_ems',
        decalSectionKey   = 'ui_section_decals_ems',
        disableBtnKey     = 'ui_btn_disable_ems',
        notifySavedKey    = 'notify_saved_ems',
        notifyDisabledKey = 'notify_disabled_ems',
        themePrimary      = '#dc2626',
        ledLeft           = '#ef4444',
        ledRight          = '#ef4444',
        decalColors       = {
            { id = 'ems_red', labelKey = 'ui_color_ems_red', texture = 'assets/ems_red.png' },
        },
        lightbar = {
            left  = { off = { 115, 28, 34 },  on = { 255, 52, 64 },   light = { 255, 24, 34 },  glow = { 255, 32, 42 },  core = { 255, 225, 225 } },
            right = { off = { 115, 28, 34 },  on = { 255, 52, 64 },   light = { 255, 24, 34 },  glow = { 255, 32, 42 },  core = { 255, 225, 225 } },
        },
        -- 救急（EMS）専用サイレン音定義（デフォルト: 日本救急車ピーポー仮音源）
        -- 音を差し替える場合は assets/sounds/ のファイルを上書きするか、file に別の .ogg / .wav / .mp3 を指定してください
        -- GTA ネイティブ音声（または .awc パック）を使う場合は type = 'native', audioName = 'VEHICLES_HORNS_AMBULANCE_WARNING' のように指定可能です
        sirens = {
            {
                id          = 1,
                labelKey    = 'siren_ems_peepo',
                type        = 'audio',
                file        = 'assets/sounds/ems_peepo.wav',
                volume      = 0.85,
                maxDistance = 110.0,
                loop        = true,
            },
            {
                id          = 2,
                labelKey    = 'siren_ems_yelp',
                type        = 'audio',
                file        = 'assets/sounds/ems_yelp.wav',
                volume      = 0.85,
                maxDistance = 110.0,
                loop        = true,
            },
            {
                id          = 3,
                labelKey    = 'siren_ems_hilo',
                type        = 'audio',
                file        = 'assets/sounds/ems_hilo.wav',
                volume      = 0.85,
                maxDistance = 110.0,
                loop        = true,
            },
        },
    },
}

-- 出勤中（OnDuty）のみ許可するか（false = オフデューティでも利用可能）
Config.RequireDuty = false

-- 自分自身が所有する車両のみ許可するか（true 推奨 / Standalone環境では自動バイパス）
Config.RequireOwned = true

-- Standalone環境（フレームワーク未導入）で全プレイヤーに許可するか
Config.StandaloneAllowAll = true

-- 特定ゾーン（警察署ガレージ等）でのみ設定変更を許可するか
Config.RequireZones = false
Config.Zones = {
    -- 例: { label = 'Mission Row PD', coords = vector3(441.2, -981.9, 30.7), radius = 35.0 },
}

-- PD化を禁止する車両クラス（GTA V VehicleClass）
-- 13:自転車, 14:ボート, 15:ヘリ, 16:飛行機, 18:既存緊急車両, 21:列車
Config.DisallowedClasses = {
    [13] = true,
    [14] = true,
    [15] = true,
    [16] = true,
    [18] = true,
    [21] = true,
}

-- ============================================================================
-- 4. パトランプ＆サイレン操作キー（RegisterKeyMapping 初期値）
-- プレイヤーは GTA V 設定 > キー割り当て > FiveM から自由に再割り当て可能です
-- ============================================================================
Config.Keybinds = {
    CycleEmergency = 'Q', -- パトランプ＆サイレン切替（両方ON -> 光のみ -> 両方OFF）
    CycleTone      = 'R', -- サイレントーン切替 (Wail / Yelp / Priority)
}

-- パトランプ・サイレンの操作権限
Config.SirenControl = {
    RequireJob    = true,  -- AllowedJobs の警察官のみ操作可能（同僚が運転しても操作可）
    RequireDuty   = false, -- true の場合 OnDuty 時のみ操作可能
    RequireDriver = true,  -- 運転席のみ操作可能
    PauseOnExit   = true,  -- true: 運転席から降りると光・音を自動停止し、再乗車で直前の状態へ復帰
}

-- 3D サイレン音声トーンの共通フォールバック定義
-- 各ロール固有の音は上の Config.Roles[].sirens で個別に上書きされます
Config.Sirens = {
    { id = 1, labelKey = 'siren_wail',     type = 'native', audioName = 'VEHICLES_HORNS_SIREN_1',        audioRef = 0 },
    { id = 2, labelKey = 'siren_yelp',     type = 'native', audioName = 'VEHICLES_HORNS_SIREN_2',        audioRef = 0 },
    { id = 3, labelKey = 'siren_priority', type = 'native', audioName = 'VEHICLES_HORNS_POLICE_WARNING', audioRef = 0 },
}

-- カスタム音声ファイル（type = 'audio'）用の内蔵 3D 空間オーディオ設定
-- 再生中の車両が 0 台のときは更新ループが完全停止（0.00ms）します
Config.SirenAudio = {
    MasterVolume      = 0.70,  -- 全体音量倍率 (0.0 - 1.0)
    UpdateIntervalMs  = 60,    -- 距離減衰・左右定位の更新間隔 (ms)
    RefDistance       = 10.0,  -- この距離(m)以内は最大音量（減衰開始距離）
    RolloffFactor     = 1.6,   -- 距離減衰の傾き（大きいほど遠方で早く小さくなる）
    SameVehicleMult   = 0.45,  -- サイレン発信元の自車に乗車中の音量倍率（耳疲れ軽減）
    InsideVehicleMult = 0.60,  -- 別車両の車内にいるときの音量倍率
    LowpassMaxHz      = 16000, -- 至近距離・車外時のローパス上限周波数 (Hz)
    LowpassMinHz      = 2400,  -- 遠距離時のローパス下限周波数 (Hz)
    LowpassInsideHz   = 4200,  -- 車内乗車時のローパス上限周波数 (Hz)
}

-- ============================================================================
-- 5. 車体ペイントプリセット（PD/EMS化解除時は自動で元の塗装へ復元します）
--    roles を省略したプリセットは全ロール共通で表示されます
-- ============================================================================
Config.PaintPresets = {
    {
        id = 'original',
        labelKey = 'paint_original',
        descKey = 'paint_original_desc',
    },
    {
        id = 'panda',
        roles = { 'police' },
        labelKey = 'paint_panda',
        descKey = 'paint_panda_desc',
        primary = 0,       -- Metallic Black
        secondary = 111,   -- Ice White
        pearlescent = 0,
    },
    {
        id = 'matte_black',
        roles = { 'police' },
        labelKey = 'paint_matte_black',
        descKey = 'paint_matte_black_desc',
        primary = 12,      -- Matte Black
        secondary = 12,    -- Matte Black
        pearlescent = 0,
    },
    {
        id = 'ems_white',
        roles = { 'ems' },
        labelKey = 'paint_ems_white',
        descKey = 'paint_ems_white_desc',
        primary = 111,     -- Ice White
        secondary = 28,    -- Torino Red
        pearlescent = 0,
    },
    {
        id = 'ems_red',
        roles = { 'ems' },
        labelKey = 'paint_ems_red',
        descKey = 'paint_ems_red_desc',
        primary = 28,      -- Torino Red
        secondary = 111,   -- Ice White
        pearlescent = 0,
    },
}

-- ============================================================================
-- 6. 屋根上パトランプ設定（屋根上専用・0エンティティ超軽量描画 or カスタムプロップ）
-- ============================================================================
Config.Lightbar = {
    -- 'lightweight' : エンティティ生成ゼロの超軽量3D薄型LEDバー描画（デフォルト・全環境対応）
    -- 'prop'        : 下記 PropModel を屋根にアタッチ（カスタム .ydr パトランプパック導入時向け）
    Mode = 'lightweight',
    PropModel = nil, -- 例: 'fbiold' または 'prop_warninglight_01'

    -- 薄型LEDバーの標準寸法（メートル）
    Width = 1.06,
    Depth = 0.24,
    Height = 0.085,
    RoofMarginZ = 0.02,

    -- 小型コンパクトLEDバー寸法（バイク・覆面車両向け）
    Compact = {
        Width = 0.28,
        Depth = 0.12,
        Height = 0.055,
        GlowScale = 0.55,
    },

    -- バイク（VehicleClass 8 / IsThisModelABike）向け初期配置設定
    Bike = {
        DefaultStyle = 'compact', -- 'standard' | 'compact' | 'none'
        RearYRatio = 0.58,        -- dims.min.y に掛ける係数（リア・テール上部寄り）
        RoofMarginZ = -0.10,      -- dims.max.z からの高さ補正（スクリーン/ミラー上端よりやや下げてテール付近へ）
    },

    -- 滑らかな発光サイクル・光源設定
    CycleDurationMs = 900, -- 左右が滑らかに1往復する周期(ms)（大きいほどゆったり）
    LightRange = 14.0,     -- 周囲を照らす光の到達距離(m)
    LightIntensity = 3.2,  -- 光の最大強さ

    -- 位置・角度微調整の許容範囲（位置: メートル / 角度: 度）
    OffsetLimits = {
        x     = { min = -0.35, max = 0.35 },
        y     = { min = -1.50, max = 1.50 },
        z     = { min = -0.60, max = 0.60 },
        pitch = { min = -45,   max = 45 },
        roll  = { min = -45,   max = 45 },
        yaw   = { min = -180,  max = 180 },
    },
}

-- ============================================================================
-- 7. 3D「POLICE / EMS」デカール設定（透過PNG 差替対応 / オプション .ydr スロット対応）
-- ============================================================================
Config.Decals = {
    DefaultColor = 'white', -- PD既定: 'white' | 'black' （EMSは自動で 'ems_red'）
    Textures = {
        white   = 'assets/police_white.png',
        black   = 'assets/police_black.png',
        ems_red = 'assets/ems_red.png',
    },
    -- 任意のカスタム .ydr デカールプロップを使いたい場合のみモデル名を指定（通常は nil）
    OptionalPropModel = nil,

    -- 標準サイズ（幅 x 高さ メートル）
    SideWidth  = 0.88,
    SideHeight = 0.22,
    HoodWidth  = 0.78,
    HoodHeight = 0.195,
    RearWidth  = 0.62,
    RearHeight = 0.155,

    -- 既定の部位ON/OFF（四輪車）
    Defaults = {
        ld = true,  -- 左ドア
        rd = true,  -- 右ドア
        hd = false, -- ボンネット
        rr = true,  -- リア
        scale = 1.0,
    },

    -- バイク向け既定の部位ON/OFF（左右側面のみ小さく初期ON）
    BikeDefaults = {
        ld = true,
        rd = true,
        hd = false,
        rr = false,
        scale = 0.35,
    },

    -- スライダー調整範囲（位置: メートル / 角度: 度）
    Limits = {
        scale     = { min = 0.25, max = 1.60 },
        sideZ     = { min = -0.45, max = 0.45 },
        sideY     = { min = -0.80, max = 0.80 },
        sideOut   = { min = -0.25, max = 0.25 },
        sideTilt  = { min = -45,   max = 45 },
        sideRoll  = { min = -45,   max = 45 },
        sideYaw   = { min = -45,   max = 45 },
        hoodZ     = { min = -0.40, max = 0.40 },
        hoodY     = { min = -0.70, max = 0.70 },
        hoodPitch = { min = -60,   max = 60 },
        hoodYaw   = { min = -180,  max = 180 },
        rearZ     = { min = -0.40, max = 0.40 },
        rearOut   = { min = -0.30, max = 0.30 },
        rearPitch = { min = -60,   max = 60 },
        rearRoll  = { min = -180,  max = 180 },
    },
}

-- ============================================================================
-- 8. 軽量化・パフォーマンス設定
-- ============================================================================
Config.Performance = {
    ScanIntervalMs    = 1000, -- 周囲のPD車両を検出するスキャン間隔（ms）
    MaxRenderDistance = 75.0, -- パトランプと点滅ライトを描画する最大距離（m）
    MaxDecalDistance  = 45.0, -- POLICEデカールを描画する最大距離（m）
    MaxSirenDistance  = 110.0,-- 3Dサイレン音を再生する最大距離（m）
    EnableWorldLights = true, -- 路面・壁への赤青反射光（DrawLightWithRange）を有効化
}

-- ============================================================================
-- 9. Zero-Build NUI テーマ設定
-- ============================================================================
Config.UITheme = {
    primaryColor = '#2563eb',
    accentColor = '#ef4444',
    backgroundOpacity = '0.88',
    borderRadius = '12px',
    position = 'right',
}

-- ============================================================================
-- 10. 共通ロール参照ヘルパー（クライアント・サーバー共用）
-- ============================================================================
function Config.GetDefaultRoleId()
    if type(Config.Roles) == 'table' and Config.Roles[1] and Config.Roles[1].id then
        return Config.Roles[1].id
    end
    return 'police'
end

function Config.GetRoleConfig(roleId)
    if type(Config.Roles) ~= 'table' or #Config.Roles == 0 then
        return nil
    end
    if type(roleId) == 'string' and roleId ~= '' then
        for i = 1, #Config.Roles do
            if Config.Roles[i].id == roleId then
                return Config.Roles[i]
            end
        end
    end
    return Config.Roles[1]
end

---指定ロールのサイレントーン一覧を取得（ロール未定義時は Config.Sirens へフォールバック）
---@param roleId? string
---@return table[]
function Config.GetRoleSirens(roleId)
    local roleDef = Config.GetRoleConfig(roleId)
    if roleDef and type(roleDef.sirens) == 'table' and #roleDef.sirens > 0 then
        return roleDef.sirens
    end
    return (type(Config.Sirens) == 'table' and Config.Sirens) or {}
end

---指定ロール＆トーン番号のサイレン仕様を取得（範囲外は 1 に正規化）
---@param roleId? string
---@param toneIdx? number
---@return table|nil spec, number normalizedTone, number totalCount
function Config.GetSirenSpec(roleId, toneIdx)
    local sirens = Config.GetRoleSirens(roleId)
    local count = #sirens
    if count == 0 then
        return nil, 1, 0
    end
    local idx = math.floor(tonumber(toneIdx) or 1)
    if idx < 1 or idx > count then
        idx = 1
    end
    return sirens[idx], idx, count
end
