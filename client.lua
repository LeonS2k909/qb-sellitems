local QBCore = exports['qb-core']:GetCoreObject()

local Listings = {}        -- [id] = listing
local Zones    = {}        -- [id] = zoneName
local Props    = {}        -- [id] = prop entity
local DrawThreadActive = false

-- Placement state
local Moving = false
local MoveListingId = nil

-- ===== Utils =====
local function DrawText3D(coords, text)
    local onScreen,_x,_y = World3dToScreen2d(coords.x, coords.y, coords.z)
    local px,py,pz = table.unpack(GetGameplayCamCoords())
    local dist = #(coords - vector3(px,py,pz))
    local scale = (1.0 / dist) * 2
    local fov = (1.0 / GetGameplayCamFov()) * 100
    scale = scale * fov

    if onScreen then
        SetTextScale(0.0 * scale, 0.35 * scale)
        SetTextFont(4)
        SetTextProportional(1)
        SetTextColour(255, 255, 255, 215)
        SetTextOutline()
        SetTextCentre(true)
        BeginTextCommandDisplayText("STRING")
        AddTextComponentSubstringPlayerName(text)
        EndTextCommandDisplayText(_x, _y)
    end
end

local function ensureDrawThread()
    if DrawThreadActive then return end
    DrawThreadActive = true
    CreateThread(function()
        while next(Listings) ~= nil do
            local ped = PlayerPedId()
            local pcoords = GetEntityCoords(ped)
            for _, l in pairs(Listings) do
                local coords = l.coords + vector3(0.0, 0.0, 0.95)
                if #(pcoords - l.coords) <= Config.DrawDistance then
                    local txt = ("~g~$%s~s~  %sx %s"):format(l.price or 0, l.amount or 0, (l.item and l.item.label) or 'Item')
                    DrawText3D(coords, txt)
                end
            end
            Wait(0)
        end
        DrawThreadActive = false
    end)
end

local function placeCoordsInFront()
    local ped = PlayerPedId()
    local forward = GetEntityForwardVector(ped)
    local origin = GetEntityCoords(ped)
    local pos = origin + (forward * Config.PlaceDistance)
    local _, groundZ = GetGroundZFor_3dCoord(pos.x, pos.y, pos.z, false)
    if groundZ ~= 0 then pos = vector3(pos.x, pos.y, groundZ) end
    return pos
end

-- Camera-based ground ray
local function RaycastGround(maxDist)
    local camPos = GetGameplayCamCoord()
    local camRot = GetGameplayCamRot(2)
    local pitch = math.rad(camRot.x)
    local yaw   = math.rad(camRot.z)

    local dir = vector3(
        -math.sin(yaw) * math.cos(pitch),
         math.cos(yaw) * math.cos(pitch),
         math.sin(pitch)
    )

    local dist = maxDist or 12.0
    local dest = camPos + (dir * dist)

    local handle = StartShapeTestRay(camPos.x, camPos.y, camPos.z, dest.x, dest.y, dest.z, 1, PlayerPedId(), 0)
    local _, hit, endCoords = GetShapeTestResult(handle)

    if hit == 1 then
        local _, groundZ = GetGroundZFor_3dCoord(endCoords.x, endCoords.y, endCoords.z, false)
        if groundZ ~= 0 then
            return vector3(endCoords.x, endCoords.y, groundZ)
        end
        return endCoords
    end
    return nil
end

local function ensurePropForListing(listing)
    if Props[listing.id] and DoesEntityExist(Props[listing.id]) then
        return Props[listing.id]
    end
    RequestModel(Config.DropModel)
    while not HasModelLoaded(Config.DropModel) do Wait(0) end
    local obj = CreateObject(Config.DropModel, listing.coords.x, listing.coords.y, listing.coords.z - 1.0, false, false, false)
    PlaceObjectOnGroundProperly(obj)
    FreezeEntityPosition(obj, true)
    SetEntityAsMissionEntity(obj, true, true)
    Props[listing.id] = obj
    SetModelAsNoLongerNeeded(Config.DropModel)
    return obj
end

local function deletePropForListing(id)
    local obj = Props[id]
    if obj and DoesEntityExist(obj) then DeleteObject(obj) end
    Props[id] = nil
end

local function setGhost(obj, enabled)
    if not obj or not DoesEntityExist(obj) then return end
    if enabled then
        SetEntityAlpha(obj, 140, false)
    else
        ResetEntityAlpha(obj)
        SetEntityAlpha(obj, 255, false)
    end
end

-- Try different qb-target toggles depending on version
local function setTargetingEnabled(enabled)
    local ok = pcall(function() exports['qb-target']:EnableTargeting(enabled) end)
    if not ok then
        pcall(function() exports['qb-target']:DisableTargeting(not enabled) end)
    end
end

-- Build/replace a qb-target zone for a listing
local function remakeZone(listing)
    local old = Zones[listing.id]
    if old then
        exports['qb-target']:RemoveZone(old)
        Zones[listing.id] = nil
    end

    local zoneName = 'sell_' .. listing.id
    Zones[listing.id] = zoneName

    local options = {}

    -- Buy (not shown to seller)
    options[#options+1] = {
        icon = 'fas fa-shopping-basket',
        label = ('Buy %sx %s for $%s'):format(listing.amount or 0, (listing.item and listing.item.label) or 'Item', listing.price or 0),
        distance = 2.0,
        action = function()
            if listing.seller == cache.serverId then return end
            TriggerServerEvent('sell-items:server:buy', listing.id)
        end
    }

    -- Seller-only actions
    if listing.seller == cache.serverId then
        options[#options+1] = {
            icon = 'fas fa-up-down-left-right',
            label = 'Move / Place',
            distance = 2.0,
            action = function()
                if Moving then return end
                Moving = true
                MoveListingId = listing.id

                -- Remove the zone immediately to avoid qb-target re-checking options while we move
                local z = Zones[listing.id]
                if z then
                    exports['qb-target']:RemoveZone(z)
                    Zones[listing.id] = nil
                end

                setTargetingEnabled(false)
                lib.notify({
                    title = 'Placement',
                    description = 'Aim at the ground. Press ~g~[E]~s~ to place, ~r~[BACKSPACE]~s~ to cancel.',
                    type = 'inform'
                })
            end
        }
        options[#options+1] = {
            icon = 'fas fa-undo',
            label = 'Take Back',
            distance = 2.0,
            action = function()
                TriggerServerEvent('sell-items:server:takeBack', listing.id)
            end
        }
    end

    local ok, err = pcall(function()
        exports['qb-target']:AddCircleZone(
            zoneName,
            listing.coords,
            Config.TargetRadius,
            { name = zoneName, debugPoly = false },
            { options = options, distance = 2.0 }
        )
    end)
    if not ok then
        print(('[sell-items] qb-target AddCircleZone error for %s: %s'):format(listing.id, err))
    end
end

-- ===== Placement Mode Loop =====
CreateThread(function()
    while true do
        if Moving and MoveListingId then
            local id = MoveListingId
            local listing = Listings[id]
            if not listing then
                Moving = false
                MoveListingId = nil
                setTargetingEnabled(true)
            else
                local hit = RaycastGround(12.0)
                local obj = ensurePropForListing(listing)
                setGhost(obj, true)

                if hit then
                    -- small white sphere on the spot (the flicker is normal — it's per-frame)
                    DrawMarker(28, hit.x, hit.y, hit.z + 0.02, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
                               0.25, 0.25, 0.25, 255, 255, 255, 140, false, false, 2, false, nil, nil, false)
                    SetEntityCoordsNoOffset(obj, hit.x, hit.y, hit.z - 1.0, false, false, false)
                    PlaceObjectOnGroundProperly(obj)
                end

                -- Lock some controls while placing (don’t block backspace)
                DisableControlAction(0, 24, true)  -- Attack (LMB)
                DisableControlAction(0, 25, true)  -- Aim (RMB)
                DisableControlAction(0, 44, true)  -- Cover
                DisableControlAction(0, 200, true) -- Pause/ESC

                -- Confirm with E
                if IsControlJustPressed(0, 38) then -- INPUT_PICKUP
                    local final = hit or listing.coords
                    setGhost(obj, false)
                    Moving = false
                    MoveListingId = nil
                    setTargetingEnabled(true)
                    TriggerServerEvent('sell-items:server:updateCoords', id, { x = final.x, y = final.y, z = final.z })
                    lib.notify({ title = 'Placement', description = 'Listing moved.', type = 'success' })
                    -- rebuild zone at new coords
                    remakeZone(Listings[id])
                -- Cancel with BACKSPACE
                elseif IsControlJustPressed(0, 177) then -- INPUT_CELLPHONE_CANCEL (Backspace)
                    setGhost(obj, false)
                    SetEntityCoordsNoOffset(obj, listing.coords.x, listing.coords.y, listing.coords.z - 1.0, false, false, false)
                    PlaceObjectOnGroundProperly(obj)
                    Moving = false
                    MoveListingId = nil
                    setTargetingEnabled(true)
                    lib.notify({ title = 'Placement', description = 'Cancelled.', type = 'error' })
                    -- rebuild zone at original coords
                    remakeZone(Listings[id])
                end
            end

            Wait(0)
        else
            Wait(200)
        end
    end
end)

-- ===== Server Events -> Client =====
RegisterNetEvent('sell-items:client:addListing', function(listing)
    if not listing or not listing.id then return end
    listing.coords = vector3(listing.coords.x, listing.coords.y, listing.coords.z)
    Listings[listing.id] = listing
    ensurePropForListing(listing)
    remakeZone(listing)
    ensureDrawThread()
end)

RegisterNetEvent('sell-items:client:removeListing', function(id)
    local zone = Zones[id]
    if zone then
        exports['qb-target']:RemoveZone(zone)
        Zones[id] = nil
    end
    deletePropForListing(id)
    Listings[id] = nil
end)

RegisterNetEvent('sell-items:client:updateListing', function(listing)
    if not listing or not listing.id then return end
    listing.coords = vector3(listing.coords.x, listing.coords.y, listing.coords.z)
    Listings[listing.id] = listing

    local obj = ensurePropForListing(listing)
    SetEntityCoordsNoOffset(obj, listing.coords.x, listing.coords.y, listing.coords.z - 1.0, false, false, false)
    PlaceObjectOnGroundProperly(obj)
    FreezeEntityPosition(obj, true)

    remakeZone(listing)
end)

RegisterNetEvent('sell-items:client:syncListings', function(serverListings)
    -- Clear everything
    for _, zone in pairs(Zones) do
        exports['qb-target']:RemoveZone(zone)
    end
    for id, _ in pairs(Props) do
        deletePropForListing(id)
    end
    Zones = {}
    Props = {}
    Listings = {}

    -- Rebuild
    for _, l in pairs(serverListings or {}) do
        l.coords = vector3(l.coords.x, l.coords.y, l.coords.z)
        Listings[l.id] = l
        ensurePropForListing(l)
        remakeZone(l)
    end
    if next(Listings) ~= nil then ensureDrawThread() end
end)

RegisterNetEvent('sell-items:client:clearAll', function()
    for _, zone in pairs(Zones) do
        exports['qb-target']:RemoveZone(zone)
    end
    for id, _ in pairs(Props) do
        deletePropForListing(id)
    end
    Zones = {}
    Props = {}
    Listings = {}
    Moving = false
    MoveListingId = nil
end)

-- ===== Resource lifecycle / player load =====
AddEventHandler('onResourceStart', function(res)
    if res ~= GetCurrentResourceName() then return end
    Wait(1000)
    TriggerServerEvent('sell-items:server:requestListings')
end)

RegisterNetEvent('QBCore:Client:OnPlayerLoaded', function()
    Wait(1500)
    TriggerServerEvent('sell-items:server:requestListings')
end)

-- ===== /sell command (QBCore callback for inv; ox_lib UI) =====
local function openSellDialog(inventory)
    local options = {}
    for slot, itm in pairs(inventory or {}) do
        if itm and itm.name and itm.amount and itm.amount > 0 then
            local data = QBCore.Shared.Items[itm.name]
            local label = (data and data.label) or itm.name
            options[#options+1] = {
                label = ('Slot %d | %s (x%d)'):format(tonumber(slot) or 0, label, itm.amount),
                value = tonumber(slot)
            }
        end
    end

    if #options == 0 then
        lib.notify({ title = 'Sell', description = 'You have no items to sell.', type = 'error' })
        return
    end

    local input = lib.inputDialog('Create Listing', {
        { type = 'select', label = 'Item (by Slot)', options = options, required = true },
        { type = 'number', label = 'Amount', default = 1, min = Config.MinAmount, required = true },
        { type = 'number', label = 'Price ($)', default = 100, min = Config.MinPrice, required = true }
    })
    if not input then return end

    local slot   = tonumber(input[1])
    local amount = tonumber(input[2])
    local price  = tonumber(input[3])

    if not slot or not amount or not price then
        lib.notify({ title = 'Sell', description = 'Invalid input.', type = 'error' })
        return
    end

    local coords = placeCoordsInFront()
    TriggerServerEvent('sell-items:server:createListing', {
        slot = slot,
        amount = amount,
        price = price,
        coords = { x = coords.x, y = coords.y, z = coords.z }
    })
end

RegisterCommand('sell', function()
    QBCore.Functions.TriggerCallback('sell-items:server:getInventory', function(items)
        openSellDialog(items)
    end)
end, false)

RegisterKeyMapping('sell', 'Create a sale listing', 'keyboard', 'INSERT')
