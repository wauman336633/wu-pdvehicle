ServerConfig = ServerConfig or {}

-- ============================================================================
-- サーバー専用設定（クライアントには送信されません）
-- ============================================================================

-- Discord Webhook URL（空文字の場合はコンソールログのみ）
ServerConfig.WebhookUrl = ''

-- 設定保存リクエストのクールダウン秒数（連打・スパム防止）
ServerConfig.CooldownSeconds = 1

-- MySQL モード時に起動時オートマイグレーションを実行するか
ServerConfig.AutoMigrateSQL = true

-- KVP / SQL ストレージプレフィックス
ServerConfig.StoragePrefix = 'wu_pdvehicle'

-- 1車両あたりの最大保存数制限（0 = 無制限）
ServerConfig.MaxVehiclesPerPlayer = 0
