# wu-pdvehicle — Portable Police & EMS Civilian Vehicle Conversion for FiveM

所有している一般車両をコマンドひとつで警察（PD）・救急（EMS）仕様に変換し、ガレージ収納・再出庫やサーバー再起動後も設定を維持できる、**超軽量・ポータブル・マルチフレームワーク対応**の FiveM Mod です。

**特定フレームワークへの外部ファイル依存が一切ない単体完結型（Portable Multi-Framework Architecture）**のため、**Qbox / QBCore / ESX / Standalone** のどの環境でも `resources/` にフォルダを配置するだけでそのまま動作します。

---

## 主な特徴 (Features)

1. **マルチフレームワーク完全対応（外部依存ゼロ）**
   - `Qbox (qbx_core)` / `QBCore (qb-core)` / `ESX (es_extended)` / `Standalone` を自動検出。`fxmanifest.lua` 内に `@...` 外部参照を持たないため、どの環境でもそのまま起動できます。
   - 永続化も `oxmysql`（テーブル `wu_pdvehicles` を自動作成・手動SQLインポート不要）と FiveM 標準 `KVP` を自動切替。
2. **0.00ms 省電力設計 ＆ 超軽量レンダリング**
   - 周囲に PD 車両が 0 台のときは描画スレッドが完全停止（`0.00ms` アイドル）。
   - サーバー側インメモリキャッシュにより、通常出庫・確認時の DB クエリは 0 回。
   - デフォルトの屋根上パトランプはエンティティ生成ゼロの薄型 3D LED バー描画（任意でカスタム `.ydr` プロップへ切替可能）。
   - 背面カリング・距離カリング・画面外カリング・`GetEntityMatrix` 1回/台キャッシュで高 FPS を維持。
3. **屋根上パトランプ & ロール別 3D サイレン（カスタム音声差し替え対応）**
   - `Q`：1キーサイクル切替（**両方 ON → 光 ON / 音 OFF → 両方 OFF**）
   - `R`：サイレントーン切替（警察は Wail / Yelp / Priority、EMS は日本救急車ピーポー音など**ロールごとに独立定義**）
   - **ハイブリッド 3D 音声エンジン**：GTA V ネイティブ音声（バニラ / カスタム `.awc` バンク）と、内蔵 Web Audio 3D 空間オーディオ（`assets/sounds/` 配下の `.ogg` / `.wav` / `.mp3` ファイル）の両方に対応。外部オーディオ Mod 不要で、ファイルを上書きするだけで好きなサイレン音へ差し替えられます。
   - `RegisterKeyMapping` 採用のため、プレイヤーごとに GTA V 設定から自由にキー変更可能。
   - 降車時の一時停止＆再乗車時の自動復帰（`PauseOnExit`）に対応。
4. **3D「POLICE / EMS」デカール（透過 PNG 差し替え対応）**
   - 警察（PD）向けに白・黒の `POLICE` 透過 PNG（`assets/police_white.png`, `assets/police_black.png`）、救急（EMS）向けに赤文字・白縁取りの `EMS` 透過 PNG（`assets/ems_red.png`）を同梱。
   - **左ドア / 右ドア / ボンネット / リア** を個別に ON/OFF・サイズ・位置微調整可能。
5. **ペイントプリセット & 元色完全復元**
   - PD 向けに `元の色を維持` / `白黒パンダ` / `マットブラック`、EMS 向けに `元の色を維持` / `救急ホワイト` / `レスキューレッド` を用意。仕様解除時は本来の塗装へ自動復元します。
   - ナンバープレートは一切変更しないため、ガレージや鍵システムと競合しません。

---

## 対応環境 (Compatibility)

| 項目 | 自動検出・対応リソース |
| :--- | :--- |
| **Framework** | `qbx_core` (Qbox) / `qb-core` (QBCore) / `es_extended` (ESX) / Standalone |
| **Storage** | `oxmysql`（`wu_pdvehicles` テーブル自動作成） / FiveM Server KVP |
| **UI / Notify** | `ox_lib` / `qb-core` / `es_extended` / GTA V Native |
| **Garage** | `qbx_garages` 直接フック + 汎用 OneSync `entityCreated` + 乗車時自動同期（`qb-garages` や他社ガレージ対応） |

---

## 導入方法 (Installation)

1. [**Releases**](../../releases) から最新の `wu-pdvehicle.zip` をダウンロードして解凍するか、`resources/` ディレクトリ内で以下を実行します：
   ```bash
   git clone https://github.com/wauman336633/wu-pdvehicle.git
   ```
2. `server.cfg` に以下を追加します（`qbx_core` / `qb-core` / `oxmysql` / `ox_lib` より後ろに記述してください）：
   ```cfg
   ensure wu-pdvehicle
   ```
3. 必要に応じて `config/shared.lua`・`config/server.lua`・`config/hooks.lua` を編集します。

> **Note**: 手動での `.sql` インポートや外部ライブラリの事前インストールは一切不要です。

---

## 使い方 (Usage)

1. 自分が所有している一般車両の運転席に乗ります（警察 `police` または救急 `ambulance` / `ems` などの対象ジョブ。兼務マルチジョブにも対応）。
2. チャットで共通コマンド **`/jobcar`** を実行します。
3. 複数ジョブを兼務している場合（例: PD と EMS を兼務）は、パネル上部の **「車両仕様（ジョブ切替）」** から仕様を自由に切り替えて設定できます。
4. 右側のコンパクトパネルでペイント・屋根パトランプ位置・3D デカール（部位 ON/OFF・色・サイズ・位置）をリアルタイムプレビューしながら調整し、「保存して適用」を押します。
5. 運転席から **`Q`** でパトランプ・サイレンを切り替え、**`R`** でサイレントーンを切り替えます。
6. ガレージに収納して再出庫しても、サーバー再起動後も自動で復元されます。

---

## 設定ガイド (`config/shared.lua` / `config/server.lua`)

本体スクリプト（`client/`, `server/`）を編集することなく、設定ファイルだけでサーバー仕様に合わせて調整できます。

```lua
-- マルチ環境 Bridge 自動検出 ('auto' 推奨)
Config.Framework = 'auto' -- 'auto' | 'qb' | 'qbx' | 'esx' | 'standalone'
Config.UI        = 'auto' -- 'auto' | 'ox' | 'qb' | 'native'
Config.Storage   = 'auto' -- 'auto' | 'mysql' | 'kvp'

-- コマンド・権限・ロール定義
Config.Command        = 'jobcar'
Config.CommandAliases = {}
Config.AllowedJobs    = { police = 0, ambulance = 0, ems = 0 }
Config.JobRoles       = { police = 'police', bcso = 'police', sasp = 'police', ambulance = 'ems', ems = 'ems' }
Config.RequireDuty  = false          -- true: 出勤中のみ許可
Config.RequireOwned = true           -- true: 自分の所有車両のみ許可
Config.RequireZones = false          -- true: Config.Zones 内のみ許可

-- 初期キーバインド（プレイヤーごとに GTA V 設定から変更可能）
Config.Keybinds = {
    CycleEmergency = 'Q',
    CycleTone      = 'R',
}
```

### カスタマイズヒント

- **サイレン音の差し替え**: `assets/sounds/ems_peepo.wav` 等を好みの `.ogg` / `.wav` / `.mp3` に上書きするか、`config/shared.lua` の `Config.Roles[].sirens` で `type = 'audio'`（ファイル指定）または `type = 'native'`（GTA 音声 / `.awc` バンク指定）をロール別に設定できます。詳細は [`assets/sounds/README.md`](./assets/sounds/README.md) を参照してください。
- **デカール文字の変更**: `assets/police_white.png` / `assets/police_black.png`（透過 PNG、推奨 512×128）を差し替えるだけで「LSPD」「SHERIFF」などへ変更できます。
- **カスタム `.ydr` パトランプの利用**: `config/shared.lua` の `Config.Lightbar.Mode = 'prop'` と `Config.Lightbar.PropModel = 'モデル名'` を設定してください。
- **Discord ログ / 独自判定の追加**: `config/server.lua` の `ServerConfig.WebhookUrl` や、`config/hooks.lua` の `Hooks.CanOpenPanel` / `Hooks.CanModifyVehicle` を利用できます。

---

## ライセンス (License)

本リソースはカスタム利用規約（[LICENSE](./LICENSE)）のもとで公開されています。
- **許可**: ご自身の FiveM サーバーへの無料導入、およびサーバー内部利用のための設定・コード改変。
- **禁止**: 作者の許可なき無断再配布・二次配布、および有料販売（Tebex 等での転売）。
