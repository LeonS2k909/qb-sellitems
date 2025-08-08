fx_version 'cerulean'
game 'gta5'
lua54 'yes'

name 'sell-items'
author 'Leon'
description 'Drop-n-sell items using ox_lib & qb-target with move/place'
version '1.2.0'

-- ox_lib must be initialized before any lib.* usage
shared_script '@ox_lib/init.lua'
shared_script 'config.lua'

client_scripts {
    'client.lua',
}

server_scripts {
    'server.lua',
}

dependencies {
    'qb-core',
    'qb-target',
    'ox_lib'
}
