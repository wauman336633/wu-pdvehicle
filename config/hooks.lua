Hooks = Hooks or {}

-- ============================================================================
-- カスタムフック定義（本体コードを書き換えずにサーバー独自ルールを追加可能）
-- ============================================================================

if not IsDuplicityVersion() then
    --- /pdcar パネルを開く直前のクライアント側追加判定
    --- @param vehicle number 車両エンティティハンドル
    --- @return boolean
    function Hooks.CanOpenPanel(vehicle)
        return true
    end

    --- パトランプ・サイレン操作前のクライアント側追加判定
    --- @param vehicle number 車両エンティティハンドル
    --- @param controlType 'emergency'|'tone'
    --- @return boolean
    function Hooks.CanOperateEmergency(vehicle, controlType)
        return true
    end
else
    --- PD車両設定を保存・解除する前のサーバー側追加検証
    --- @param source number プレイヤーのサーバーID
    --- @param action 'save'|'disable'
    --- @param plate string 正規化済みナンバープレート
    --- @param payload table
    --- @return boolean, string?
    function Hooks.CanModifyVehicle(source, action, plate, payload)
        if not source or source <= 0 then
            return false, 'error_invalid_player'
        end
        return true, nil
    end

    --- PD車両設定の保存・解除が完了した直後に呼ばれるフック
    --- @param source number
    --- @param action 'save'|'disable'
    --- @param plate string
    --- @param record table|nil
    function Hooks.OnVehicleUpdated(source, action, plate, record)
        if Config.Debug then
            print(('[wu-pdvehicle] [%s] src=%s plate=%s'):format(tostring(action), tostring(source), tostring(plate)))
        end
    end

    --- 監査ログ・Discord Webhook送信フック
    --- @param source number
    --- @param title string
    --- @param message string
    function Hooks.SendLog(source, title, message)
        local webhook = ServerConfig and ServerConfig.WebhookUrl or ''
        if webhook == '' then
            return
        end

        local payload = json.encode({
            username = 'wu-pdvehicle',
            embeds = {
                {
                    title = title,
                    description = ('**Player ID:** `%s`\n%s'):format(tostring(source), tostring(message)),
                    color = 2450155,
                }
            }
        })

        PerformHttpRequest(webhook, function() end, 'POST', payload, {
            ['Content-Type'] = 'application/json'
        })
    end
end
