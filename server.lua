local QBCore = exports['qb-core']:GetCoreObject()

-- Listings are kept in memory:
-- listing = { id, seller, coords = vec3, item = {name,label,info}, amount, price, created }
local Listings = {}
local ListingCounter = 0

local function NewId()
    ListingCounter = ListingCounter + 1
    return ('sell_%d_%d'):format(GetGameTimer(), ListingCounter)
end

-- === Send all listings to a player (sync on load/restart)
RegisterNetEvent('sell-items:server:requestListings', function()
    local src = source
    TriggerClientEvent('sell-items:client:syncListings', src, Listings)
end)

-- === Inventory (QBCore callback; safe-guarded)
QBCore.Functions.CreateCallback('sell-items:server:getInventory', function(source, cb)
    local ok, result = pcall(function()
        local Player = QBCore.Functions.GetPlayer(source)
        if not Player then return {} end
        return Player.PlayerData.items or {}
    end)
    if not ok then
        print(('[sell-items] getInventory pcall error: %s'):format(result))
        cb({})
        return
    end
    cb(result)
end)

-- === Create listing (removes the item from the seller)
RegisterNetEvent('sell-items:server:createListing', function(payload)
    local src = source
    local Player = QBCore.Functions.GetPlayer(src)
    if not Player then return end
    if not payload or type(payload) ~= 'table' then return end

    local slot   = tonumber(payload.slot)
    local amount = tonumber(payload.amount)
    local price  = tonumber(payload.price)
    local coords = payload.coords

    if not slot or not amount or not price or not coords then
        TriggerClientEvent('QBCore:Notify', src, 'Invalid data.', 'error')
        return
    end
    if amount < Config.MinAmount then
        TriggerClientEvent('QBCore:Notify', src, ('Amount must be >= %d.'):format(Config.MinAmount), 'error')
        return
    end
    if price < Config.MinPrice then
        TriggerClientEvent('QBCore:Notify', src, ('Price must be >= $%d.'):format(Config.MinPrice), 'error')
        return
    end

    local items = Player.PlayerData.items or {}
    local slotItem = items[slot]
    if not slotItem or not slotItem.name or (slotItem.amount or 0) < amount then
        TriggerClientEvent('QBCore:Notify', src, 'You do not have that item/amount in that slot.', 'error')
        return
    end

    -- Remove the item from inventory
    local removed = Player.Functions.RemoveItem(slotItem.name, amount, slot)
    if not removed then
        TriggerClientEvent('QBCore:Notify', src, 'Failed to remove item.', 'error')
        return
    end
    TriggerClientEvent('inventory:client:ItemBox', src, QBCore.Shared.Items[slotItem.name], 'remove')

    -- Create listing
    local id = NewId()
    local label = (QBCore.Shared.Items[slotItem.name] and QBCore.Shared.Items[slotItem.name].label) or slotItem.name
    local listing = {
        id = id,
        seller = src,
        coords = vector3(coords.x, coords.y, coords.z),
        item = {
            name = slotItem.name,
            label = label,
            info  = slotItem.info or {},
        },
        amount = amount,
        price = price,
        created = os.time()
    }
    Listings[id] = listing

    -- Broadcast to everyone
    TriggerClientEvent('sell-items:client:addListing', -1, listing)
    TriggerClientEvent('QBCore:Notify', src, ('Listed %dx %s for $%s.'):format(amount, label, price), 'success')
end)

-- === Buy a listing (pays seller, gives buyer the item)
RegisterNetEvent('sell-items:server:buy', function(id)
    local buyerSrc = source
    local listing = Listings[id]
    if not listing then
        TriggerClientEvent('QBCore:Notify', buyerSrc, 'That item is no longer available.', 'error')
        return
    end
    if buyerSrc == listing.seller then
        TriggerClientEvent('QBCore:Notify', buyerSrc, "You can't buy your own listing.", 'error')
        return
    end

    local buyer  = QBCore.Functions.GetPlayer(buyerSrc)
    local seller = QBCore.Functions.GetPlayer(listing.seller)
    if not buyer then return end

    local price = tonumber(listing.price) or 0
    if price <= 0 then
        TriggerClientEvent('QBCore:Notify', buyerSrc, 'Invalid price.', 'error')
        return
    end

    local function takeMoney(p, amount)
        if p.Functions.RemoveMoney('cash', amount, 'bought-listing') then
            return 'cash'
        elseif Config.UseBankFallback and p.Functions.RemoveMoney('bank', amount, 'bought-listing (bank)') then
            return 'bank'
        end
        return nil
    end

    local paidWith = takeMoney(buyer, price)
    if not paidWith then
        TriggerClientEvent('QBCore:Notify', buyerSrc, "You don't have enough money.", 'error')
        return
    end

    -- Pay the seller if online
    if seller then
        seller.Functions.AddMoney('cash', price, 'sold-listing')
        TriggerClientEvent('QBCore:Notify', listing.seller, ('Your %dx %s sold for $%s.'):format(listing.amount, listing.item.label, price), 'success')
    end

    -- Give item to buyer (keep metadata)
    local ok = buyer.Functions.AddItem(listing.item.name, listing.amount, false, listing.item.info)
    if not ok then
        buyer.Functions.AddMoney(paidWith, price, 'refund-buy-failed')
        TriggerClientEvent('QBCore:Notify', buyerSrc, 'Inventory full. Purchase cancelled and refunded.', 'error')
        return
    end
    TriggerClientEvent('inventory:client:ItemBox', buyerSrc, QBCore.Shared.Items[listing.item.name], 'add')

    Listings[id] = nil
    TriggerClientEvent('sell-items:client:removeListing', -1, id)
end)

-- === Seller takes listing back
RegisterNetEvent('sell-items:server:takeBack', function(id)
    local src = source
    local listing = Listings[id]
    if not listing then
        TriggerClientEvent('QBCore:Notify', src, 'No longer available.', 'error')
        return
    end
    if listing.seller ~= src then
        TriggerClientEvent('QBCore:Notify', src, 'Not your listing.', 'error')
        return
    end

    local Player = QBCore.Functions.GetPlayer(src)
    if not Player then return end

    local ok = Player.Functions.AddItem(listing.item.name, listing.amount, false, listing.item.info)
    if not ok then
        TriggerClientEvent('QBCore:Notify', src, 'Inventory full. Clear space first.', 'error')
        return
    end
    TriggerClientEvent('inventory:client:ItemBox', src, QBCore.Shared.Items[listing.item.name], 'add')

    Listings[id] = nil
    TriggerClientEvent('sell-items:client:removeListing', -1, id)
    TriggerClientEvent('QBCore:Notify', src, 'Listing taken back.', 'success')
end)

-- === Update listing coords (Move / Place)
RegisterNetEvent('sell-items:server:updateCoords', function(id, newCoords)
    local src = source
    local listing = Listings[id]
    if not listing then
        TriggerClientEvent('QBCore:Notify', src, 'Listing not found.', 'error')
        return
    end
    if listing.seller ~= src then
        TriggerClientEvent('QBCore:Notify', src, 'You can only move your own listing.', 'error')
        return
    end
    if not newCoords or not newCoords.x or not newCoords.y or not newCoords.z then
        TriggerClientEvent('QBCore:Notify', src, 'Invalid position.', 'error')
        return
    end

    listing.coords = vector3(newCoords.x, newCoords.y, newCoords.z)
    TriggerClientEvent('sell-items:client:updateListing', -1, listing)
end)

-- Cleanup when a seller disconnects
AddEventHandler('playerDropped', function()
    local src = source
    local toRemove = {}
    for id, l in pairs(Listings) do
        if l.seller == src then
            toRemove[#toRemove+1] = id
        end
    end
    for _, id in ipairs(toRemove) do
        Listings[id] = nil
        TriggerClientEvent('sell-items:client:removeListing', -1, id)
    end
end)

-- Cleanup on resource stop
AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    TriggerClientEvent('sell-items:client:clearAll', -1)
end)
