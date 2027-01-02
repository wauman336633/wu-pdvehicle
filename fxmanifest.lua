fx_version 'cerulean'
game 'gta5'
lua54 'yes'
use_experimental_fxv2_oal 'yes'

name 'wu-pdvehicle'
author 'wu'
description 'Lightweight Portable Police & EMS Civilian Vehicle Conversion Mod (Roof Lightbar, 3D Sirens, POLICE/EMS Decals & Garage Persistence)'
version '1.3.0'

-- Zero External File Dependencies:
-- Do NOT add '@qb-core/...', '@ox_lib/...', '@oxmysql/...' here.
-- All integrations are resolved dynamically in bridge/ via GetResourceState() and exports.

shared_scripts {
    'config/shared.lua',
    'locales/init.lua',
    'locales/ja.lua',
    'locales/en.lua',
    'bridge/init.lua',
    'bridge/shared/callback.lua',
}

client_scripts {
    'bridge/client/framework.lua',
    'bridge/client/ui.lua',
    'config/hooks.lua',
    'client/siren.lua',
    'client/renderer.lua',
    'client/main.lua',
}

server_scripts {
    'config/server.lua',
    'bridge/server/framework.lua',
    'bridge/server/storage.lua',
    'config/hooks.lua',
    'server/main.lua',
}

ui_page 'web/index.html'
nui_callback_strict_mode 'true'

files {
    'web/index.html',
    'web/style.css',
    'web/app.js',
    'web/siren_audio.js',
    'assets/police_white.png',
    'assets/police_black.png',
    'assets/ems_red.png',
    'assets/lb_lens.png',
    'assets/lb_glow.png',
    'assets/sounds/*',
}
