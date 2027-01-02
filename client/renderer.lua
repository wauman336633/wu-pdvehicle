-- ============================================================================
-- wu-pdvehicle | Ultra-Lightweight 3D Renderer (Roof Lightbar & POLICE Decals)
-- 特徴:
--   1. 周囲にPD車両が0台のときは描画ループ完全停止 (0.00ms idle)
--   2. 車両1台につき GetEntityMatrix 1回のみ、ローカル座標はキャッシュ済みの純Lua計算
--   3. カメラ背面カリング＋距離カリング＋画面外カリング(IsEntityOnScreen)
--   4. デフォルト0エンティティ薄型LEDバー描画 + 任意カスタム.ydrプロップスロット両対応
-- ============================================================================

PdRenderer = {}

local TXD_NAME = 'wu_pdveh_txd'
local TEX_LB_LENS      = 'lb_lens'
local TEX_LB_GLOW      = 'lb_glow'

local decalTextureMap = {} -- [colorId] = txdTexName

local DEFAULT_LIGHTBAR_COLORS = {
    left  = { off = { 115, 28, 34 },  on = { 255, 52, 64 },   light = { 255, 24, 34 },  glow = { 255, 32, 42 },  core = { 255, 225, 225 } },
    right = { off = { 26, 58, 120 },  on = { 52, 158, 255 },  light = { 24, 118, 255 }, glow = { 28, 125, 255 }, core = { 215, 240, 255 } },
}

local function getRoleLightColors(role)
    local roleDef = Config.GetRoleConfig and Config.GetRoleConfig(role)
    if roleDef and roleDef.lightbar and roleDef.lightbar.left and roleDef.lightbar.right then
        return roleDef.lightbar
    end
    local cfgColors = Config.Lightbar and Config.Lightbar.RoleColors
    if cfgColors and role and cfgColors[role] and cfgColors[role].left and cfgColors[role].right then
        return cfgColors[role]
    end
    return DEFAULT_LIGHTBAR_COLORS
end

local TWO_PI = math.pi * 2.0
local DEG2RAD = math.pi / 180.0
local HOOD_BASE_PITCH_RAD = math.atan(0.22)
local math_sin = math.sin
local math_cos = math.cos
local math_floor = math.floor

local texturesReady = false
local renderThreadRunning = false

-- ランタイムキャッシュ
local modelDimCache = {}  -- [modelHash] = { min = vec3, max = vec3 }
local modelBikeCache = {} -- [modelHash] = boolean
local activeVehicles = {} -- 配列: { veh, cfg, live, distSq }
local attachedProps = {}  -- [veh] = { lb = propHandle, dc = propHandle }

-- プレビュー上書き（/pdcar 調整中のみ使用）
local previewVeh = 0
local previewCfg = nil
local previewTestLights = false

-- GetEntityMatrix の forward/right 順序の自動キャリブレーション
local matrixChecked = false
local matrixFirstIsForward = true

-- 描画ネイティブのローカルキャッシュ（Lua高速化）
local DrawTexturedPoly = DrawTexturedPoly
local DrawPoly = DrawPoly
local DrawLightWithRange = DrawLightWithRange
local GetEntityMatrix = GetEntityMatrix
local GetEntityCoords = GetEntityCoords
local GetFinalRenderedCamCoord = GetFinalRenderedCamCoord
local GetFinalRenderedCamRot = GetFinalRenderedCamRot
local DoesEntityExist = DoesEntityExist
local IsEntityOnScreen = IsEntityOnScreen
local GetGameTimer = GetGameTimer

-- ============================================================================
-- テクスチャ初期化（起動時に1回だけVRAMへロード）
-- ============================================================================

local function initRuntimeTextures()
    if texturesReady then return end
    local txd = CreateRuntimeTxd(TXD_NAME)
    if not txd then return end

    decalTextureMap = {}

    local function registerDecalTex(colorId, assetPath)
        if type(colorId) ~= 'string' or colorId == '' or type(assetPath) ~= 'string' or assetPath == '' then
            return
        end
        if decalTextureMap[colorId] then return end
        local texKey = 'dc_' .. colorId
        CreateRuntimeTextureFromImage(txd, texKey, assetPath)
        decalTextureMap[colorId] = texKey
    end

    -- 1. Config.Roles に定義された全ロールのデカールテクスチャを自動ロード
    if type(Config.Roles) == 'table' then
        for i = 1, #Config.Roles do
            local colors = Config.Roles[i] and Config.Roles[i].decalColors
            if type(colors) == 'table' then
                for j = 1, #colors do
                    registerDecalTex(colors[j].id, colors[j].texture)
                end
            end
        end
    end

    -- 2. Config.Decals.Textures の追加・互換定義もすべてロード
    if Config.Decals and type(Config.Decals.Textures) == 'table' then
        for colorId, assetPath in pairs(Config.Decals.Textures) do
            registerDecalTex(colorId, assetPath)
        end
    end

    -- 3. 最低限のフォールバック保証
    registerDecalTex('white', 'assets/police_white.png')
    registerDecalTex('black', 'assets/police_black.png')

    CreateRuntimeTextureFromImage(txd, TEX_LB_LENS, 'assets/lb_lens.png')
    CreateRuntimeTextureFromImage(txd, TEX_LB_GLOW, 'assets/lb_glow.png')

    texturesReady = true
end

-- ============================================================================
-- ジオメトリ計算ヘルパー（車両1台あたり GetEntityMatrix 1回）
-- ============================================================================

local function getVehicleDims(veh)
    local hash = GetEntityModel(veh)
    local cached = modelDimCache[hash]
    if cached then return cached end
    local minD, maxD = GetModelDimensions(hash)
    cached = { min = minD, max = maxD }
    modelDimCache[hash] = cached
    return cached
end

local function isBikeVehicle(veh)
    local hash = GetEntityModel(veh)
    local cached = modelBikeCache[hash]
    if cached ~= nil then return cached end
    local isBike = (GetVehicleClass(veh) == 8) or IsThisModelABike(hash)
    modelBikeCache[hash] = isBike == true
    return modelBikeCache[hash]
end

local function getVehicleBasis(veh)
    local v1, v2, up, pos = GetEntityMatrix(veh)
    if not matrixChecked then
        local fwd = GetEntityForwardVector(veh)
        local d1 = v1.x * fwd.x + v1.y * fwd.y + v1.z * fwd.z
        local d2 = v2.x * fwd.x + v2.y * fwd.y + v2.z * fwd.z
        matrixFirstIsForward = (d1 >= d2)
        matrixChecked = true
    end
    if matrixFirstIsForward then
        return v2, v1, up, pos -- right, forward, up, pos
    else
        return v1, v2, up, pos -- right, forward, up, pos
    end
end

---ローカル座標 (lx=right, ly=forward, lz=up) をワールド座標へ変換（ネイティブ呼び出しゼロ）
local function toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, lx, ly, lz)
    return
        px + rx * lx + fx * ly + ux * lz,
        py + ry * lx + fy * ly + uy * lz,
        pz + rz * lx + fz * ly + uz * lz
end

---正規直交基底 (R, F, U) をローカル (pitch, roll, yaw) [度] で回転する（すべて0なら高速パス）
local function rotateBasis(rx, ry, rz, fx, fy, fz, ux, uy, uz, pitchDeg, rollDeg, yawDeg)
    if (pitchDeg == 0.0 or not pitchDeg) and (rollDeg == 0.0 or not rollDeg) and (yawDeg == 0.0 or not yawDeg) then
        return rx, ry, rz, fx, fy, fz, ux, uy, uz
    end

    local r1x, r1y, r1z = rx, ry, rz
    local f1x, f1y, f1z = fx, fy, fz
    local u1x, u1y, u1z = ux, uy, uz

    -- 1. Yaw (Z軸まわり: +で反時計回り / 左向き)
    if yawDeg and yawDeg ~= 0.0 then
        local rad = yawDeg * DEG2RAD
        local c, s = math_cos(rad), math_sin(rad)
        local nrx = r1x * c + f1x * s
        local nry = r1y * c + f1y * s
        local nrz = r1z * c + f1z * s
        local nfx = -r1x * s + f1x * c
        local nfy = -r1y * s + f1y * c
        local nfz = -r1z * s + f1z * c
        r1x, r1y, r1z = nrx, nry, nrz
        f1x, f1y, f1z = nfx, nfy, nfz
    end

    -- 2. Pitch (X軸まわり: +で前上がり)
    if pitchDeg and pitchDeg ~= 0.0 then
        local rad = pitchDeg * DEG2RAD
        local c, s = math_cos(rad), math_sin(rad)
        local nfx = f1x * c + u1x * s
        local nfy = f1y * c + u1y * s
        local nfz = f1z * c + u1z * s
        local nux = -f1x * s + u1x * c
        local nuy = -f1y * s + u1y * c
        local nuz = -f1z * s + u1z * c
        f1x, f1y, f1z = nfx, nfy, nfz
        u1x, u1y, u1z = nux, nuy, nuz
    end

    -- 3. Roll (Y軸まわり: +で右下がり)
    if rollDeg and rollDeg ~= 0.0 then
        local rad = rollDeg * DEG2RAD
        local c, s = math_cos(rad), math_sin(rad)
        local nrx = r1x * c - u1x * s
        local nry = r1y * c - u1y * s
        local nrz = r1z * c - u1z * s
        local nux = r1x * s + u1x * c
        local nuy = r1y * s + u1y * c
        local nuz = r1z * s + u1z * c
        r1x, r1y, r1z = nrx, nry, nrz
        u1x, u1y, u1z = nux, nuy, nuz
    end

    return r1x, r1y, r1z, f1x, f1y, f1z, u1x, u1y, u1z
end

---カメラ向き判定付きテクスチャクワッド描画（背面は0ポリゴンでスキップ）
--- pTL=左上(0,0), pTR=右上(1,0), pBR=右下(1,1), pBL=左下(0,1)
local function drawTexturedQuad(
    camX, camY, camZ,
    nx, ny, nz,
    tlx, tly, tlz,
    trx, try_, trz,
    brx, bry, brz,
    blx, bly, blz,
    r, g, b, a,
    texName
)
    -- 面の中心とカメラのベクトル内積で背面カリング
    local cx = (tlx + brx) * 0.5
    local cy = (tly + bry) * 0.5
    local cz = (tlz + brz) * 0.5
    local dot = (camX - cx) * nx + (camY - cy) * ny + (camZ - cz) * nz
    if dot <= -0.02 then
        return
    end

    -- 表・裏両巻き描画（背面は上で弾済みのため、見えている面のみ確実に可視化）
    DrawTexturedPoly(
        tlx, tly, tlz,
        trx, try_, trz,
        brx, bry, brz,
        r, g, b, a,
        TXD_NAME, texName,
        0.0, 0.0, 1.0,
        1.0, 0.0, 1.0,
        1.0, 1.0, 1.0
    )
    DrawTexturedPoly(
        tlx, tly, tlz,
        brx, bry, brz,
        trx, try_, trz,
        r, g, b, a,
        TXD_NAME, texName,
        0.0, 0.0, 1.0,
        1.0, 1.0, 1.0,
        1.0, 0.0, 1.0
    )
    DrawTexturedPoly(
        tlx, tly, tlz,
        brx, bry, brz,
        blx, bly, blz,
        r, g, b, a,
        TXD_NAME, texName,
        0.0, 0.0, 1.0,
        1.0, 1.0, 1.0,
        0.0, 1.0, 1.0
    )
    DrawTexturedPoly(
        tlx, tly, tlz,
        blx, bly, blz,
        brx, bry, brz,
        r, g, b, a,
        TXD_NAME, texName,
        0.0, 0.0, 1.0,
        0.0, 1.0, 1.0,
        1.0, 1.0, 1.0
    )
end

---単色ポリゴンクワッド描画（ライトバー上面・側面ハウジング用、背面カリング付き）
local function drawSolidQuad(
    camX, camY, camZ,
    nx, ny, nz,
    ax, ay, az,
    bx, by, bz,
    cx, cy, cz,
    dx, dy, dz,
    r, g, b, a
)
    local mx = (ax + cx) * 0.5
    local my = (ay + cy) * 0.5
    local mz = (az + cz) * 0.5
    if ((camX - mx) * nx + (camY - my) * ny + (camZ - mz) * nz) <= -0.02 then
        return
    end
    DrawPoly(ax, ay, az, bx, by, bz, cx, cy, cz, r, g, b, a)
    DrawPoly(ax, ay, az, cx, cy, cz, bx, by, bz, r, g, b, a)
    DrawPoly(ax, ay, az, cx, cy, cz, dx, dy, dz, r, g, b, a)
    DrawPoly(ax, ay, az, dx, dy, dz, cx, cy, cz, r, g, b, a)
end

-- ============================================================================
-- 屋根上パトランプ描画（マウント脚付き薄型エアロLEDバー + 光学レンズ + 滑らかコロナ光）
-- ============================================================================

local function lerpInt(a, b, t)
    return math_floor(a + (b - a) * t + 0.5)
end

---カメラ常時正対の3Dコロナ/ブルーム描画（距離遠近・壁オクルージョン対応）
local function drawGlowBillboard(
    wx, wy, wz,
    cFx, cFy, cFz, cRx, cRy, cRz, cUx, cUy, cUz,
    halfW, halfH,
    r, g, b, a
)
    if a <= 4 then return end
    -- バー本体にめり込まないようカメラ方向へわずかに手前へオフセット
    local bx = wx - cFx * 0.14
    local by = wy - cFy * 0.14
    local bz = wz - cFz * 0.14

    local rx = cRx * halfW
    local ry = cRy * halfW
    local rz = cRz * halfW
    local ux = cUx * halfH
    local uy = cUy * halfH
    local uz = cUz * halfH

    local tlx, tly, tlz = bx - rx + ux, by - ry + uy, bz - rz + uz
    local trx, try_, trz = bx + rx + ux, by + ry + uy, bz + rz + uz
    local brx, bry, brz = bx + rx - ux, by + ry - uy, bz + rz - uz
    local blx, bly, blz = bx - rx - ux, by - ry - uy, bz - rz - uz

    DrawTexturedPoly(
        tlx, tly, tlz, trx, try_, trz, brx, bry, brz,
        r, g, b, a, TXD_NAME, TEX_LB_GLOW,
        0.0, 0.0, 1.0, 1.0, 0.0, 1.0, 1.0, 1.0, 1.0
    )
    DrawTexturedPoly(
        tlx, tly, tlz, brx, bry, brz, trx, try_, trz,
        r, g, b, a, TXD_NAME, TEX_LB_GLOW,
        0.0, 0.0, 1.0, 1.0, 1.0, 1.0, 1.0, 0.0, 1.0
    )
    DrawTexturedPoly(
        tlx, tly, tlz, brx, bry, brz, blx, bly, blz,
        r, g, b, a, TXD_NAME, TEX_LB_GLOW,
        0.0, 0.0, 1.0, 1.0, 1.0, 1.0, 0.0, 1.0, 1.0
    )
    DrawTexturedPoly(
        tlx, tly, tlz, blx, bly, blz, brx, bry, brz,
        r, g, b, a, TXD_NAME, TEX_LB_GLOW,
        0.0, 0.0, 1.0, 0.0, 1.0, 1.0, 1.0, 1.0, 1.0
    )
end

---左右マウントブラケット脚（屋根から浮かない接地感を演出）
local function drawMountFoot(
    camX, camY, camZ,
    rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz,
    footX, cy, zBot, zTop, fw, fd
)
    fw = fw or 0.032
    fd = fd or 0.095
    local aX, aY, aZ = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, footX - fw, cy + fd, zBot)
    local bX, bY, bZ = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, footX + fw, cy + fd, zBot)
    local cX, cY, cZ = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, footX + fw, cy + fd, zTop)
    local dX, dY, dZ = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, footX - fw, cy + fd, zTop)

    local eX, eY, eZ = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, footX - fw, cy - fd, zBot)
    local fX, fY, fZ = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, footX + fw, cy - fd, zBot)
    local gX, gY, gZ = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, footX + fw, cy - fd, zTop)
    local hX, hY, hZ = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, footX - fw, cy - fd, zTop)

    -- 前・後・外・内の4面（マットブラック金属）
    drawSolidQuad(camX, camY, camZ,  fx,  fy,  fz, dX, dY, dZ, cX, cY, cZ, bX, bY, bZ, aX, aY, aZ, 18, 20, 26, 255)
    drawSolidQuad(camX, camY, camZ, -fx, -fy, -fz, gX, gY, gZ, hX, hY, hZ, eX, eY, eZ, fX, fY, fZ, 18, 20, 26, 255)
    drawSolidQuad(camX, camY, camZ, -rx, -ry, -rz, dX, dY, dZ, hX, hY, hZ, eX, eY, eZ, aX, aY, aZ, 24, 28, 34, 255)
    drawSolidQuad(camX, camY, camZ,  rx,  ry,  rz, gX, gY, gZ, cX, cY, cZ, bX, bY, bZ, fX, fY, fZ, 24, 28, 34, 255)
end

local function renderRoofLightbar(
    camX, camY, camZ,
    cFx, cFy, cFz, cRx, cRy, cRz, cUx, cUy, cUz,
    rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz,
    dims, isBike, lbOff, role, lightsOn, redOuter, redInner, blueOuter, blueInner, drawMesh
)
    local cfgLb = Config.Lightbar
    local cfgCompact = cfgLb.Compact or {}
    local cfgBike = cfgLb.Bike or {}
    local roleColors = getRoleLightColors(role)
    local cL = roleColors.left
    local cR = roleColors.right

    local style = (lbOff and lbOff.style) or 'standard'
    local isCompact = (style == 'compact')
    local isNone = (style == 'none')

    local baseY = isBike and (dims.min.y * (cfgBike.RearYRatio or 0.58)) or 0.0
    local marginZ = isBike and (cfgBike.RoofMarginZ or -0.10) or (cfgLb.RoofMarginZ or 0.02)

    local cx = (lbOff and lbOff.x) or 0.0
    local cy = baseY + ((lbOff and lbOff.y) or 0.0)
    local baseZ = dims.max.z + marginZ + ((lbOff and lbOff.z) or 0.0)

    local lbPitch = (lbOff and tonumber(lbOff.pitch)) or 0.0
    local lbRoll  = (lbOff and tonumber(lbOff.roll))  or 0.0
    local lbYaw   = (lbOff and tonumber(lbOff.yaw))   or 0.0

    -- ライトバー中心をピボットとしたローカル基底（角度すべて0なら車両基底をそのまま流用）
    local lpx, lpy, lpz = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, cx, cy, baseZ)
    local lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz = rotateBasis(
        rx, ry, rz, fx, fy, fz, ux, uy, uz, lbPitch, lbRoll, lbYaw
    )

    local hw = ((isCompact and cfgCompact.Width) or cfgLb.Width or 1.06) * 0.5
    local hd = ((isCompact and cfgCompact.Depth) or cfgLb.Depth or 0.24) * 0.5
    local h  = (isCompact and cfgCompact.Height) or cfgLb.Height or 0.085

    local redAvg  = (redOuter + redInner) * 0.5
    local blueAvg = (blueOuter + blueInner) * 0.5

    -- 1. 滑らかな動的ワールド光源（路面・壁への連続ウェーブ反射光 / style=='none' 時も点灯）
    if lightsOn and Config.Performance.EnableWorldLights ~= false then
        local range = cfgLb.LightRange or 14.0
        local maxIntensity = cfgLb.LightIntensity or 3.2
        if isNone then
            local lightOffX = 0.18
            local lightZ = dims.max.z + 0.14
            if redAvg > 0.05 then
                local lx, ly, lz = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, -lightOffX, 0.0, lightZ)
                DrawLightWithRange(lx, ly, lz, cL.light[1], cL.light[2], cL.light[3], range, maxIntensity * redAvg)
            end
            if blueAvg > 0.05 then
                local bx, by, bz = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, lightOffX, 0.0, lightZ)
                DrawLightWithRange(bx, by, bz, cR.light[1], cR.light[2], cR.light[3], range, maxIntensity * blueAvg)
            end
        else
            local lightOffX = isCompact and (hw * 0.65) or 0.36
            local lightZ = isCompact and 0.10 or 0.14
            if redAvg > 0.05 then
                local lx, ly, lz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -lightOffX, 0.0, lightZ)
                DrawLightWithRange(lx, ly, lz, cL.light[1], cL.light[2], cL.light[3], range, maxIntensity * redAvg)
            end
            if blueAvg > 0.05 then
                local bx, by, bz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, lightOffX, 0.0, lightZ)
                DrawLightWithRange(bx, by, bz, cR.light[1], cR.light[2], cR.light[3], range, maxIntensity * blueAvg)
            end
        end
    end

    if isNone or not drawMesh then return end

    -- 2. エアロLEDバー寸法定義（マウント脚 + 薄型アルミ土台 + 面取り光学レンズ + トップキャップ）
    --    ピボット (lpx, lpy, lpz) からの相対ローカル座標で描画するため、角度変更時も全体が一貫して回転する
    local zFoot  = -(isCompact and 0.032 or 0.055) -- 車体・キャリアにしっかり差し込む脚の下端
    local zBase  = 0.0                              -- アルミシャーシ下端
    local zLens0 = (isCompact and 0.011 or 0.018)
    local zLens1 = h - (isCompact and 0.008 or 0.012)
    local zTop   = h

    -- マウント脚（左右2本）
    local footW = isCompact and 0.016 or 0.032
    local footD = isCompact and 0.045 or 0.095
    drawMountFoot(camX, camY, camZ, lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -hw * 0.72, 0.0, zFoot, zBase + 0.004, footW, footD)
    drawMountFoot(camX, camY, camZ, lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  hw * 0.72, 0.0, zFoot, zBase + 0.004, footW, footD)

    -- コーナー面取り幅（八角形エアロシルエット）
    local bevX = hw * 0.84
    local bevY = hd * 0.52
    local midX = hw * 0.11

    -- 消灯スモーク <-> 点灯フル発光の連続ティント計算
    local rLv = lightsOn and redAvg or 0.0
    local bLv = lightsOn and blueAvg or 0.0

    local rTintR = lerpInt(cL.off[1], cL.on[1], rLv)
    local rTintG = lerpInt(cL.off[2], cL.on[2], rLv)
    local rTintB = lerpInt(cL.off[3], cL.on[3], rLv)

    local bTintR = lerpInt(cR.off[1], cR.on[1], bLv)
    local bTintG = lerpInt(cR.off[2], cR.on[2], bLv)
    local bTintB = lerpInt(cR.off[3], cR.on[3], bLv)

    -- レンズ外周8点（下段 zLens0 / 上段 zLens1）
    local pFL0x, pFL0y, pFL0z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -bevX,  hd, zLens0)
    local pFL1x, pFL1y, pFL1z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -bevX,  hd, zLens1)
    local pFMl0x, pFMl0y, pFMl0z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -midX,  hd, zLens0)
    local pFMl1x, pFMl1y, pFMl1z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -midX,  hd, zLens1)
    local pFMr0x, pFMr0y, pFMr0z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  midX,  hd, zLens0)
    local pFMr1x, pFMr1y, pFMr1z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  midX,  hd, zLens1)
    local pFR0x, pFR0y, pFR0z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  bevX,  hd, zLens0)
    local pFR1x, pFR1y, pFR1z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  bevX,  hd, zLens1)

    local pBL0x, pBL0y, pBL0z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -bevX, -hd, zLens0)
    local pBL1x, pBL1y, pBL1z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -bevX, -hd, zLens1)
    local pBMl0x, pBMl0y, pBMl0z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -midX, -hd, zLens0)
    local pBMl1x, pBMl1y, pBMl1z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -midX, -hd, zLens1)
    local pBMr0x, pBMr0y, pBMr0z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  midX, -hd, zLens0)
    local pBMr1x, pBMr1y, pBMr1z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  midX, -hd, zLens1)
    local pBR0x, pBR0y, pBR0z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  bevX, -hd, zLens0)
    local pBR1x, pBR1y, pBR1z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  bevX, -hd, zLens1)

    local pLF0x, pLF0y, pLF0z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -hw,  bevY, zLens0)
    local pLF1x, pLF1y, pLF1z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -hw,  bevY, zLens1)
    local pLB0x, pLB0y, pLB0z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -hw, -bevY, zLens0)
    local pLB1x, pLB1y, pLB1z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -hw, -bevY, zLens1)

    local pRF0x, pRF0y, pRF0z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  hw,  bevY, zLens0)
    local pRF1x, pRF1y, pRF1z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  hw,  bevY, zLens1)
    local pRB0x, pRB0y, pRB0z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  hw, -bevY, zLens0)
    local pRB1x, pRB1y, pRB1z = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  hw, -bevY, zLens1)

    -- ベースアルミシャーシ（下段の引き締めフレーム）
    local bFLx, bFLy, bFLz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -bevX,  hd, zBase)
    local bFRx, bFRy, bFRz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  bevX,  hd, zBase)
    local bBLx, bBLy, bBLz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -bevX, -hd, zBase)
    local bBRx, bBRy, bBRz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  bevX, -hd, zBase)
    drawSolidQuad(camX, camY, camZ,  lfx,  lfy,  lfz, pFL0x, pFL0y, pFL0z, pFR0x, pFR0y, pFR0z, bFRx, bFRy, bFRz, bFLx, bFLy, bFLz, 22, 26, 33, 255)
    drawSolidQuad(camX, camY, camZ, -lfx, -lfy, -lfz, pBR0x, pBR0y, pBR0z, pBL0x, pBL0y, pBL0z, bBLx, bBLy, bBLz, bBRx, bBRy, bBRz, 22, 26, 33, 255)

    -- 前面 (+forward): 左赤光学レンズ / 中央ダークブリッジ / 右青光学レンズ
    drawTexturedQuad(camX, camY, camZ, lfx, lfy, lfz,
        pFMl1x, pFMl1y, pFMl1z, pFL1x, pFL1y, pFL1z, pFL0x, pFL0y, pFL0z, pFMl0x, pFMl0y, pFMl0z,
        rTintR, rTintG, rTintB, 255, TEX_LB_LENS)
    drawSolidQuad(camX, camY, camZ, lfx, lfy, lfz,
        pFMl1x, pFMl1y, pFMl1z, pFMr1x, pFMr1y, pFMr1z, pFMr0x, pFMr0y, pFMr0z, pFMl0x, pFMl0y, pFMl0z,
        24, 28, 36, 255)
    drawTexturedQuad(camX, camY, camZ, lfx, lfy, lfz,
        pFR1x, pFR1y, pFR1z, pFMr1x, pFMr1y, pFMr1z, pFMr0x, pFMr0y, pFMr0z, pFR0x, pFR0y, pFR0z,
        bTintR, bTintG, bTintB, 255, TEX_LB_LENS)

    -- 背面 (-forward): 左赤光学レンズ / 中央ダークブリッジ / 右青光学レンズ
    drawTexturedQuad(camX, camY, camZ, -lfx, -lfy, -lfz,
        pBL1x, pBL1y, pBL1z, pBMl1x, pBMl1y, pBMl1z, pBMl0x, pBMl0y, pBMl0z, pBL0x, pBL0y, pBL0z,
        rTintR, rTintG, rTintB, 255, TEX_LB_LENS)
    drawSolidQuad(camX, camY, camZ, -lfx, -lfy, -lfz,
        pBMl1x, pBMl1y, pBMl1z, pBMr1x, pBMr1y, pBMr1z, pBMr0x, pBMr0y, pBMr0z, pBMl0x, pBMl0y, pBMl0z,
        24, 28, 36, 255)
    drawTexturedQuad(camX, camY, camZ, -lfx, -lfy, -lfz,
        pBMr1x, pBMr1y, pBMr1z, pBR1x, pBR1y, pBR1z, pBR0x, pBR0y, pBR0z, pBMr0x, pBMr0y, pBMr0z,
        bTintR, bTintG, bTintB, 255, TEX_LB_LENS)

    -- 左右コーナー面取り＆エンドレンズ（斜め45度アングルでエアロ形状を表現）
    local nLFx, nLFy, nLFz = (-lrx + lfx) * 0.707, (-lry + lfy) * 0.707, (-lrz + lfz) * 0.707
    local nLBx, nLBy, nLBz = (-lrx - lfx) * 0.707, (-lry - lfy) * 0.707, (-lrz - lfz) * 0.707
    local nRFx, nRFy, nRFz = ( lrx + lfx) * 0.707, ( lry + lfy) * 0.707, ( lrz + lfz) * 0.707
    local nRBx, nRBy, nRBz = ( lrx - lfx) * 0.707, ( lry - lfy) * 0.707, ( lrz - lfz) * 0.707

    drawTexturedQuad(camX, camY, camZ, nLFx, nLFy, nLFz,
        pFL1x, pFL1y, pFL1z, pLF1x, pLF1y, pLF1z, pLF0x, pLF0y, pLF0z, pFL0x, pFL0y, pFL0z,
        rTintR, rTintG, rTintB, 255, TEX_LB_LENS)
    drawTexturedQuad(camX, camY, camZ, -lrx, -lry, -lrz,
        pLF1x, pLF1y, pLF1z, pLB1x, pLB1y, pLB1z, pLB0x, pLB0y, pLB0z, pLF0x, pLF0y, pLF0z,
        rTintR, rTintG, rTintB, 255, TEX_LB_LENS)
    drawTexturedQuad(camX, camY, camZ, nLBx, nLBy, nLBz,
        pLB1x, pLB1y, pLB1z, pBL1x, pBL1y, pBL1z, pBL0x, pBL0y, pBL0z, pLB0x, pLB0y, pLB0z,
        rTintR, rTintG, rTintB, 255, TEX_LB_LENS)

    drawTexturedQuad(camX, camY, camZ, nRFx, nRFy, nRFz,
        pRF1x, pRF1y, pRF1z, pFR1x, pFR1y, pFR1z, pFR0x, pFR0y, pFR0z, pRF0x, pRF0y, pRF0z,
        bTintR, bTintG, bTintB, 255, TEX_LB_LENS)
    drawTexturedQuad(camX, camY, camZ, lrx, lry, lrz,
        pRB1x, pRB1y, pRB1z, pRF1x, pRF1y, pRF1z, pRF0x, pRF0y, pRF0z, pRB0x, pRB0y, pRB0z,
        bTintR, bTintG, bTintB, 255, TEX_LB_LENS)
    drawTexturedQuad(camX, camY, camZ, nRBx, nRBy, nRBz,
        pBR1x, pBR1y, pBR1z, pRB1x, pRB1y, pRB1z, pRB0x, pRB0y, pRB0z, pBR0x, pBR0y, pBR0z,
        bTintR, bTintG, bTintB, 255, TEX_LB_LENS)

    -- トップアルミカバー（中央がわずかに盛り上がったエアロキャップ）
    local tFLx, tFLy, tFLz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -bevX * 0.94,  hd * 0.82, zTop)
    local tFRx, tFRy, tFRz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  bevX * 0.94,  hd * 0.82, zTop)
    local tBLx, tBLy, tBLz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -bevX * 0.94, -hd * 0.82, zTop)
    local tBRx, tBRy, tBRz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  bevX * 0.94, -hd * 0.82, zTop)

    drawSolidQuad(camX, camY, camZ, lux, luy, luz, tFLx, tFLy, tFLz, tFRx, tFRy, tFRz, tBRx, tBRy, tBRz, tBLx, tBLy, tBLz, 26, 31, 40, 255)
    -- 前後テーパー傾斜縁
    drawSolidQuad(camX, camY, camZ, (lfx + lux) * 0.7, (lfy + luy) * 0.7, (lfz + luz) * 0.7,
        tFLx, tFLy, tFLz, tFRx, tFRy, tFRz, pFR1x, pFR1y, pFR1z, pFL1x, pFL1y, pFL1z, 34, 40, 52, 255)
    drawSolidQuad(camX, camY, camZ, (-lfx + lux) * 0.7, (-lfy + luy) * 0.7, (-lfz + luz) * 0.7,
        tBRx, tBRy, tBRz, tBLx, tBLy, tBLz, pBL1x, pBL1y, pBL1z, pBR1x, pBR1y, pBR1z, 34, 40, 52, 255)
    -- 左右トップ蓋
    drawSolidQuad(camX, camY, camZ, lux, luy, luz, pLF1x, pLF1y, pLF1z, tFLx, tFLy, tFLz, tBLx, tBLy, tBLz, pLB1x, pLB1y, pLB1z, 22, 26, 34, 255)
    drawSolidQuad(camX, camY, camZ, lux, luy, luz, tFRx, tFRy, tFRz, pRF1x, pRF1y, pRF1z, pRB1x, pRB1y, pRB1z, tBRx, tBRy, tBRz, 22, 26, 34, 255)

    -- 3. 点灯時の滑らかな3Dコロナ/ブルーム発光（左右2灯ずつ、わずかな位相差で波打つ輝き）
    if lightsOn then
        local zMid = (zLens0 + zLens1) * 0.5
        local gs = isCompact and (cfgCompact.GlowScale or 0.55) or 1.0
        -- 左・外側
        if redOuter > 0.08 then
            local wx, wy, wz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -hw * 0.68, 0.0, zMid)
            drawGlowBillboard(wx, wy, wz, cFx, cFy, cFz, cRx, cRy, cRz, cUx, cUy, cUz, 0.42 * gs, 0.24 * gs, cL.glow[1], cL.glow[2], cL.glow[3], math_floor(195 * redOuter))
            drawGlowBillboard(wx, wy, wz, cFx, cFy, cFz, cRx, cRy, cRz, cUx, cUy, cUz, 0.16 * gs, 0.10 * gs, cL.core[1], cL.core[2], cL.core[3], math_floor(220 * redOuter))
        end
        -- 左・内側
        if redInner > 0.08 then
            local wx, wy, wz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz, -hw * 0.30, 0.0, zMid)
            drawGlowBillboard(wx, wy, wz, cFx, cFy, cFz, cRx, cRy, cRz, cUx, cUy, cUz, 0.36 * gs, 0.20 * gs, cL.glow[1], cL.glow[2], cL.glow[3], math_floor(175 * redInner))
            drawGlowBillboard(wx, wy, wz, cFx, cFy, cFz, cRx, cRy, cRz, cUx, cUy, cUz, 0.14 * gs, 0.09 * gs, cL.core[1], cL.core[2], cL.core[3], math_floor(200 * redInner))
        end
        -- 右・内側
        if blueInner > 0.08 then
            local wx, wy, wz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  hw * 0.30, 0.0, zMid)
            drawGlowBillboard(wx, wy, wz, cFx, cFy, cFz, cRx, cRy, cRz, cUx, cUy, cUz, 0.36 * gs, 0.20 * gs, cR.glow[1], cR.glow[2], cR.glow[3], math_floor(175 * blueInner))
            drawGlowBillboard(wx, wy, wz, cFx, cFy, cFz, cRx, cRy, cRz, cUx, cUy, cUz, 0.14 * gs, 0.09 * gs, cR.core[1], cR.core[2], cR.core[3], math_floor(200 * blueInner))
        end
        -- 右・外側
        if blueOuter > 0.08 then
            local wx, wy, wz = toWorld(lrx, lry, lrz, lfx, lfy, lfz, lux, luy, luz, lpx, lpy, lpz,  hw * 0.68, 0.0, zMid)
            drawGlowBillboard(wx, wy, wz, cFx, cFy, cFz, cRx, cRy, cRz, cUx, cUy, cUz, 0.42 * gs, 0.24 * gs, cR.glow[1], cR.glow[2], cR.glow[3], math_floor(195 * blueOuter))
            drawGlowBillboard(wx, wy, wz, cFx, cFy, cFz, cRx, cRy, cRz, cUx, cUy, cUz, 0.16 * gs, 0.10 * gs, cR.core[1], cR.core[2], cR.core[3], math_floor(220 * blueOuter))
        end
    end
end

-- ============================================================================
-- 3D「POLICE / EMS」デカール描画（左ドア / 右ドア / ボンネット / リア個別ON/OFF）
-- ============================================================================

local function resolveDecalTexture(dc, role)
    local colorId = dc and dc.color
    if colorId and decalTextureMap[colorId] then
        return decalTextureMap[colorId]
    end
    local roleDef = Config.GetRoleConfig and Config.GetRoleConfig(role)
    if roleDef and type(roleDef.decalColors) == 'table' and roleDef.decalColors[1] then
        local firstId = roleDef.decalColors[1].id
        if firstId and decalTextureMap[firstId] then
            return decalTextureMap[firstId]
        end
    end
    return decalTextureMap['white']
end

---中心ワールド座標と面基底 (T=右, B=上, N=法線) からデカールクワッドを描画
local function drawDecalQuad(
    camX, camY, camZ,
    wx, wy, wz,
    tx, ty, tz,
    bx, by, bz,
    nx, ny, nz,
    hw, hh,
    tex
)
    local htx, hty, htz = tx * hw, ty * hw, tz * hw
    local hbx, hby, hbz = bx * hh, by * hh, bz * hh

    local tlx, tly, tlz = wx - htx + hbx, wy - hty + hby, wz - htz + hbz
    local trx, try_, trz = wx + htx + hbx, wy + hty + hby, wz + htz + hbz
    local brx, bry, brz = wx + htx - hbx, wy + hty - hby, wz + htz - hbz
    local blx, bly, blz = wx - htx - hbx, wy - hty - hby, wz - htz - hbz

    drawTexturedQuad(
        camX, camY, camZ, nx, ny, nz,
        tlx, tly, tlz, trx, try_, trz, brx, bry, brz, blx, bly, blz,
        255, 255, 255, 255, tex
    )
end

local function renderPoliceDecals(
    camX, camY, camZ,
    rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz,
    dims, dc, role
)
    if not dc then return end
    if not (dc.ld or dc.rd or dc.hd or dc.rr) then return end

    local tex = resolveDecalTexture(dc, role)
    if not tex then return end
    local scale = tonumber(dc.scale) or 1.0
    local cfgDc = Config.Decals

    -- 側面共通の角度（左右対称になるよう適用）
    local sideTilt = tonumber(dc.sideTilt) or 0.0
    local sideRoll = tonumber(dc.sideRoll) or 0.0
    local sideYaw  = tonumber(dc.sideYaw)  or 0.0

    -- 1. 左ドア (-right 向き: 左から見て 前が左・後ろが右 -> T=-F, B=U, N=-R)
    if dc.ld then
        local hw = (cfgDc.SideWidth or 0.88) * 0.5 * scale
        local hh = (cfgDc.SideHeight or 0.22) * 0.5 * scale
        local lx = dims.min.x - 0.022 - (dc.sideOut or 0.0)
        local cy = (dc.sideY or 0.0)
        local cz = 0.05 + (dc.sideZ or 0.0)

        local wx, wy, wz = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, lx, cy, cz)
        local tx, ty, tz = -fx, -fy, -fz
        local bx, by, bz =  ux,  uy,  uz
        local nx, ny, nz = -rx, -ry, -rz

        if sideYaw ~= 0.0 then
            local c, s = math_cos(sideYaw * DEG2RAD), math_sin(sideYaw * DEG2RAD)
            local ntx, nty, ntz = tx * c + nx * s, ty * c + ny * s, tz * c + nz * s
            local nnx, nny, nnz = nx * c - tx * s, ny * c - ty * s, nz * c - tz * s
            tx, ty, tz = ntx, nty, ntz
            nx, ny, nz = nnx, nny, nnz
        end
        if sideTilt ~= 0.0 then
            local c, s = math_cos(sideTilt * DEG2RAD), math_sin(sideTilt * DEG2RAD)
            local nbx, nby, nbz = bx * c - nx * s, by * c - ny * s, bz * c - nz * s
            local nnx, nny, nnz = nx * c + bx * s, ny * c + by * s, nz * c + bz * s
            bx, by, bz = nbx, nby, nbz
            nx, ny, nz = nnx, nny, nnz
        end
        if sideRoll ~= 0.0 then
            local c, s = math_cos(sideRoll * DEG2RAD), math_sin(sideRoll * DEG2RAD)
            local ntx, nty, ntz = tx * c - bx * s, ty * c - by * s, tz * c - bz * s
            local nbx, nby, nbz = tx * s + bx * c, ty * s + by * c, tz * s + bz * c
            tx, ty, tz = ntx, nty, ntz
            bx, by, bz = nbx, nby, nbz
        end

        drawDecalQuad(camX, camY, camZ, wx, wy, wz, tx, ty, tz, bx, by, bz, nx, ny, nz, hw, hh, tex)
    end

    -- 2. 右ドア (+right 向き: 右から見て 後ろが左・前が右 -> T=+F, B=U, N=+R)
    if dc.rd then
        local hw = (cfgDc.SideWidth or 0.88) * 0.5 * scale
        local hh = (cfgDc.SideHeight or 0.22) * 0.5 * scale
        local lx = dims.max.x + 0.022 + (dc.sideOut or 0.0)
        local cy = (dc.sideY or 0.0)
        local cz = 0.05 + (dc.sideZ or 0.0)

        local wx, wy, wz = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, lx, cy, cz)
        local tx, ty, tz = fx, fy, fz
        local bx, by, bz = ux, uy, uz
        local nx, ny, nz = rx, ry, rz

        if sideYaw ~= 0.0 then
            local c, s = math_cos(sideYaw * DEG2RAD), math_sin(sideYaw * DEG2RAD)
            local ntx, nty, ntz = tx * c - nx * s, ty * c - ny * s, tz * c - nz * s
            local nnx, nny, nnz = nx * c + tx * s, ny * c + ty * s, nz * c + tz * s
            tx, ty, tz = ntx, nty, ntz
            nx, ny, nz = nnx, nny, nnz
        end
        if sideTilt ~= 0.0 then
            local c, s = math_cos(sideTilt * DEG2RAD), math_sin(sideTilt * DEG2RAD)
            local nbx, nby, nbz = bx * c - nx * s, by * c - ny * s, bz * c - nz * s
            local nnx, nny, nnz = nx * c + bx * s, ny * c + by * s, nz * c + bz * s
            bx, by, bz = nbx, nby, nbz
            nx, ny, nz = nnx, nny, nnz
        end
        if sideRoll ~= 0.0 then
            local c, s = math_cos(sideRoll * DEG2RAD), math_sin(sideRoll * DEG2RAD)
            local ntx, nty, ntz = tx * c + bx * s, ty * c + by * s, tz * c + bz * s
            local nbx, nby, nbz = -tx * s + bx * c, -ty * s + by * c, -tz * s + bz * c
            tx, ty, tz = ntx, nty, ntz
            bx, by, bz = nbx, nby, nbz
        end

        drawDecalQuad(camX, camY, camZ, wx, wy, wz, tx, ty, tz, bx, by, bz, nx, ny, nz, hw, hh, tex)
    end

    -- 3. ボンネット (+up 向き、基準前傾 + hoodPitch 調整 + hoodYaw 向き回転)
    if dc.hd then
        local hw = (cfgDc.HoodWidth or 0.78) * 0.5 * scale
        local hh = (cfgDc.HoodHeight or 0.195) * 0.5 * scale
        local cy = dims.max.y * 0.58 + (dc.hoodY or 0.0)
        local cz = dims.max.z * 0.34 + (dc.hoodZ or 0.0)

        local wx, wy, wz = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, 0.0, cy, cz)
        local pitchRad = HOOD_BASE_PITCH_RAD + (tonumber(dc.hoodPitch) or 0.0) * DEG2RAD
        local cp, sp = math_cos(pitchRad), math_sin(pitchRad)

        local tx, ty, tz = -rx, -ry, -rz
        local bx, by, bz = -fx * cp + ux * sp, -fy * cp + uy * sp, -fz * cp + uz * sp
        local nx, ny, nz =  fx * sp + ux * cp,  fy * sp + uy * cp,  fz * sp + uz * cp

        local hoodYaw = tonumber(dc.hoodYaw) or 0.0
        if hoodYaw ~= 0.0 then
            local c, s = math_cos(hoodYaw * DEG2RAD), math_sin(hoodYaw * DEG2RAD)
            local ntx, nty, ntz = tx * c + bx * s, ty * c + by * s, tz * c + bz * s
            local nbx, nby, nbz = -tx * s + bx * c, -ty * s + by * c, -tz * s + bz * c
            tx, ty, tz = ntx, nty, ntz
            bx, by, bz = nbx, nby, nbz
        end

        drawDecalQuad(camX, camY, camZ, wx, wy, wz, tx, ty, tz, bx, by, bz, nx, ny, nz, hw, hh, tex)
    end

    -- 4. リア (-forward 向き + rearPitch 傾斜角 + rearRoll 斜め回転)
    if dc.rr then
        local hw = (cfgDc.RearWidth or 0.62) * 0.5 * scale
        local hh = (cfgDc.RearHeight or 0.155) * 0.5 * scale
        local cy = dims.min.y - 0.025 - (dc.rearOut or 0.0)
        local cz = dims.max.z * 0.18 + (dc.rearZ or 0.0)

        local wx, wy, wz = toWorld(rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz, 0.0, cy, cz)
        local pitchRad = (tonumber(dc.rearPitch) or 0.0) * DEG2RAD
        local cp, sp = math_cos(pitchRad), math_sin(pitchRad)

        local tx, ty, tz = rx, ry, rz
        local bx, by, bz = ux * cp + fx * sp, uy * cp + fy * sp, uz * cp + fz * sp
        local nx, ny, nz = -fx * cp + ux * sp, -fy * cp + uy * sp, -fz * cp + uz * sp

        local rearRoll = tonumber(dc.rearRoll) or 0.0
        if rearRoll ~= 0.0 then
            local c, s = math_cos(rearRoll * DEG2RAD), math_sin(rearRoll * DEG2RAD)
            local ntx, nty, ntz = tx * c + bx * s, ty * c + by * s, tz * c + bz * s
            local nbx, nby, nbz = -tx * s + bx * c, -ty * s + by * c, -tz * s + bz * c
            tx, ty, tz = ntx, nty, ntz
            bx, by, bz = nbx, nby, nbz
        end

        drawDecalQuad(camX, camY, camZ, wx, wy, wz, tx, ty, tz, bx, by, bz, nx, ny, nz, hw, hh, tex)
    end
end

-- ============================================================================
-- オプション カスタムプロップ管理（Config.Lightbar.Mode == 'prop' 時のみ稼働）
-- ============================================================================

local function ensurePropAttached(veh, lbOff)
    if Config.Lightbar.Mode ~= 'prop' or not Config.Lightbar.PropModel then return end
    if lbOff and lbOff.style == 'none' then return end
    local modelHash = type(Config.Lightbar.PropModel) == 'number'
        and Config.Lightbar.PropModel
        or joaat(Config.Lightbar.PropModel)

    if not IsModelInCdimage(modelHash) then return end

    local entry = attachedProps[veh]
    local dims = getVehicleDims(veh)
    local isBike = isBikeVehicle(veh)
    local cfgBike = Config.Lightbar.Bike or {}
    local baseY = isBike and (dims.min.y * (cfgBike.RearYRatio or 0.58)) or 0.0
    local marginZ = isBike and (cfgBike.RoofMarginZ or -0.10) or (Config.Lightbar.RoofMarginZ or 0.02)
    local ox = (lbOff and lbOff.x) or 0.0
    local oy = baseY + ((lbOff and lbOff.y) or 0.0)
    local oz = dims.max.z + marginZ + ((lbOff and lbOff.z) or 0.0)
    local rotX = (lbOff and tonumber(lbOff.pitch)) or 0.0
    local rotY = (lbOff and tonumber(lbOff.roll))  or 0.0
    local rotZ = (lbOff and tonumber(lbOff.yaw))   or 0.0

    if entry and DoesEntityExist(entry.lb) then
        if entry.ox ~= ox or entry.oy ~= oy or entry.oz ~= oz
            or entry.rx ~= rotX or entry.ry ~= rotY or entry.rz ~= rotZ then
            AttachEntityToEntity(entry.lb, veh, 0, ox, oy, oz, rotX, rotY, rotZ, false, false, false, false, 2, true)
            entry.ox, entry.oy, entry.oz = ox, oy, oz
            entry.rx, entry.ry, entry.rz = rotX, rotY, rotZ
        end
        return
    end

    RequestModel(modelHash)
    local timeout = GetGameTimer() + 1500
    while not HasModelLoaded(modelHash) and GetGameTimer() < timeout do
        Wait(10)
    end
    if not HasModelLoaded(modelHash) then return end

    local coords = GetEntityCoords(veh)
    local prop = CreateObject(modelHash, coords.x, coords.y, coords.z + 2.0, false, false, false)
    SetEntityCollision(prop, false, false)
    SetEntityCompletelyDisableCollision(prop, true, false)
    AttachEntityToEntity(prop, veh, 0, ox, oy, oz, rotX, rotY, rotZ, false, false, false, false, 2, true)
    SetModelAsNoLongerNeeded(modelHash)

    attachedProps[veh] = { lb = prop, ox = ox, oy = oy, oz = oz, rx = rotX, ry = rotY, rz = rotZ }
end

local function cleanupProps(validSet)
    for veh, entry in pairs(attachedProps) do
        if not validSet[veh] or not DoesEntityExist(veh) then
            if entry.lb and DoesEntityExist(entry.lb) then
                DeleteEntity(entry.lb)
            end
            attachedProps[veh] = nil
        end
    end
end

-- ============================================================================
-- オンデマンド描画ループ（対象が0台なら即終了 -> 0.00ms アイドル）
-- ============================================================================

local function ensureRenderLoop()
    if renderThreadRunning then return end
    if #activeVehicles == 0 then return end

    initRuntimeTextures()
    if not texturesReady then return end

    renderThreadRunning = true
    CreateThread(function()
        local cycleMs = math.max(300, tonumber(Config.Lightbar.CycleDurationMs) or 900)
        local maxDecalDistSq = (tonumber(Config.Performance.MaxDecalDistance) or 45.0) ^ 2
        local drawLightbarMesh = (Config.Lightbar.Mode ~= 'prop' or not Config.Lightbar.PropModel)

        while #activeVehicles > 0 do
            local cam = GetFinalRenderedCamCoord()
            local camX, camY, camZ = cam.x, cam.y, cam.z

            -- カメラ基底ベクトルを1フレーム1回だけ計算（コロナビルボード用）
            local camRot = GetFinalRenderedCamRot(2)
            local radX = camRot.x * DEG2RAD
            local radZ = camRot.z * DEG2RAD
            local cosX, sinX = math_cos(radX), math_sin(radX)
            local cosZ, sinZ = math_cos(radZ), math_sin(radZ)
            local cFx, cFy, cFz = -sinZ * cosX, cosZ * cosX, sinX
            local cRx, cRy, cRz = cosZ, sinZ, 0.0
            local cUx, cUy, cUz = sinZ * sinX, -cosZ * sinX, cosX

            -- 正弦波による滑らかなスイープ明滅カーブ（外側と内側でわずかな位相差）
            local phase = ((GetGameTimer() % cycleMs) / cycleMs) * TWO_PI
            local wOuter = math_sin(phase)
            local wInner = math_sin(phase - 0.55)
            local ro = 0.5 + 0.5 * wOuter; local redOuter  = ro * ro
            local ri = 0.5 + 0.5 * wInner; local redInner  = ri * ri
            local bo = 0.5 - 0.5 * wOuter; local blueOuter = bo * bo
            local bi = 0.5 - 0.5 * wInner; local blueInner = bi * bi

            for i = 1, #activeVehicles do
                local item = activeVehicles[i]
                local veh = item.veh
                if DoesEntityExist(veh) then
                    local cfg = item.cfg
                    local lightsOn = item.lightsOn
                    local onScreen = IsEntityOnScreen(veh)

                    -- 画面外でも近距離でライト点灯中なら反射光のみ更新、それ以外は完全スキップ
                    if onScreen or (lightsOn and item.distSq < 900.0) then
                        local dims = getVehicleDims(veh)
                        local isBike = isBikeVehicle(veh)
                        local rightV, fwdV, upV, posV = getVehicleBasis(veh)
                        local rx, ry, rz = rightV.x, rightV.y, rightV.z
                        local fx, fy, fz = fwdV.x, fwdV.y, fwdV.z
                        local ux, uy, uz = upV.x, upV.y, upV.z
                        local px, py, pz = posV.x, posV.y, posV.z

                        renderRoofLightbar(
                            camX, camY, camZ,
                            cFx, cFy, cFz, cRx, cRy, cRz, cUx, cUy, cUz,
                            rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz,
                            dims, isBike, cfg.lb, cfg.role, lightsOn, redOuter, redInner, blueOuter, blueInner, onScreen and drawLightbarMesh
                        )

                        if onScreen and item.distSq <= maxDecalDistSq then
                            renderPoliceDecals(
                                camX, camY, camZ,
                                rx, ry, rz, fx, fy, fz, ux, uy, uz, px, py, pz,
                                dims, cfg.dc, cfg.role
                            )
                        end
                    end
                end
            end

            Wait(0)
        end

        renderThreadRunning = false
    end)
end

-- ============================================================================
-- 公開API（スキャナ & プレビュー制御）
-- ============================================================================

---周囲のPD車両一覧を更新し、サイレン・プロップ・描画スレッドを一括同期する
function PdRenderer.RefreshPool()
    local ped = PlayerPedId()
    local pCoords = GetEntityCoords(ped)
    local px, py, pz = pCoords.x, pCoords.y, pCoords.z

    local maxRenderDistSq = (tonumber(Config.Performance.MaxRenderDistance) or 75.0) ^ 2
    local maxSirenDistSq  = (tonumber(Config.Performance.MaxSirenDistance) or 110.0) ^ 2
    local scanLimitSq     = math.max(maxRenderDistSq, maxSirenDistSq)

    local nextList = {}
    local validProps = {}
    local validSirens = {}

    local vehicles = GetGamePool('CVehicle')
    for i = 1, #vehicles do
        local veh = vehicles[i]
        if DoesEntityExist(veh) then
            local isPreview = (previewVeh ~= 0 and veh == previewVeh and previewCfg ~= nil)
            local cfg = isPreview and previewCfg or Entity(veh).state.wu_pdveh

            if type(cfg) == 'table' and (cfg.e == true or cfg.enabled == true) then
                local vPos = GetEntityCoords(veh)
                local dx, dy, dz = vPos.x - px, vPos.y - py, vPos.z - pz
                local distSq = dx * dx + dy * dy + dz * dz

                if distSq <= scanLimitSq then
                    local live = Entity(veh).state.wu_pdveh_live
                    local lightsOn = (type(live) == 'table' and live.l == true) or (isPreview and previewTestLights)
                    local sirenOn  = (type(live) == 'table' and live.s == true) or false
                    local tone     = (type(live) == 'table' and tonumber(live.t)) or 1

                    if distSq <= maxRenderDistSq then
                        nextList[#nextList + 1] = {
                            veh = veh,
                            cfg = cfg,
                            lightsOn = lightsOn,
                            distSq = distSq,
                        }
                        if Config.Lightbar.Mode == 'prop' and Config.Lightbar.PropModel and (not cfg.lb or cfg.lb.style ~= 'none') then
                            validProps[veh] = true
                            ensurePropAttached(veh, cfg.lb)
                        end
                    end

                    if distSq <= maxSirenDistSq and sirenOn then
                        validSirens[veh] = true
                        PdSiren.Sync(veh, true, tone, cfg.role)
                    end
                end
            end
        end
    end

    activeVehicles = nextList
    cleanupProps(validProps)
    PdSiren.Prune(validSirens)

    if #activeVehicles > 0 then
        ensureRenderLoop()
    end
end

---NUI編集中のローカルリアルタイムプレビューを設定する
---@param veh number
---@param cfg table|nil
---@param testLights boolean
function PdRenderer.SetPreview(veh, cfg, testLights)
    previewVeh = veh or 0
    previewCfg = cfg
    previewTestLights = testLights == true
    PdRenderer.RefreshPool()
end

---リソース停止時の完全クリーンアップ
function PdRenderer.CleanupAll()
    activeVehicles = {}
    previewVeh = 0
    previewCfg = nil
    cleanupProps({})
    PdSiren.StopAll()
end
