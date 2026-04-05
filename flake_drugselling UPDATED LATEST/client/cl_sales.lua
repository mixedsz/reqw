-- Initialize ESX or QBCore
if GetResourceState(Config.ESXgetSharedObject) == "started" then
    ESX = exports[Config.ESXgetSharedObject]:getSharedObject()
else
    if GetResourceState(Config.QBCoreGetCoreObject) == "started" then
        QBCore = exports[Config.QBCoreGetCoreObject]:GetCoreObject()
    end
end

-- State variables
local isSelling = false
local canStartNewSale = true
local isInSaleProcess = false
local startLocation = nil
local currentBuyerPed = nil
local buyerSpawned = false
local interactedPeds = {}
local isSaleAnimating = false

-- Mark ped as interacted
local function markPedInteracted(ped)
    interactedPeds[ped] = true
end

-- Check if ped was interacted with
local function wasPedInteracted(ped)
    return interactedPeds[ped] == true
end

-- Remove target from entity
local function removeTargetFromEntity(entity)
    if not DoesEntityExist(entity) then
        return
    end

    if Config.System == "ox_target" then
        exports.ox_target:removeLocalEntity(entity)
    elseif Config.System == "qb-target" then
        exports["qb-target"]:RemoveTargetEntity(entity)
    end
end

-- Walk ped away from the player and despawn after they have walked off
local function despawnBuyerPed(ped)
    if not DoesEntityExist(ped) then return end

    local playerCoords = GetEntityCoords(PlayerPedId())
    local pedCoords = GetEntityCoords(ped)
    local dir = pedCoords - playerCoords
    local dist = #dir

    if dist < 1.0 then
        -- Ped is basically on top of player; pick a random outward direction
        local angle = math.random() * 6.28
        dir = vector3(math.cos(angle), math.sin(angle), 0.0)
        dist = 1.0
    end

    -- Walk the ped 30 units away from the player
    local awayCoords = playerCoords + dir * (30.0 / dist)
    TaskGoStraightToCoord(ped, awayCoords.x, awayCoords.y, awayCoords.z, 1.0, -1, 0.0, 0.0)

    Citizen.CreateThread(function()
        Wait(5000)
        if DoesEntityExist(ped) then
            DeletePed(ped)
        end
        interactedPeds[ped] = nil
    end)
end

-- Register start selling commands
if Config.Commands.enable then
    for _, command in ipairs(Config.Commands.startcommands) do
        RegisterCommand(command, function(source, args, rawCommand)
            TriggerEvent("flake_drugselling:startSelling")
        end)

        TriggerEvent('chat:addSuggestion', '/' .. command, 'Start selling', {})
    end
end

-- Register stop selling command
RegisterCommand(Config.Commands.stopcommand, function(source, args, rawCommand)
    if not isSelling then
        Config.Notify(Config.Notifications.notsellinganything, "error")
        return
    end

    resetSellState()
    Config.Notify(Config.Notifications.stoppedSelling, "inform")
end)

TriggerEvent('chat:addSuggestion', '/' .. Config.Commands.stopcommand, 'Stop selling', {})
-- Event: Spawn buyer
RegisterNetEvent('flake_drugselling:spawnBuyer', function()
    -- Check if already spawned or not selling
    if buyerSpawned or not isSelling then
        return
    end

    local playerPed = PlayerPedId()

    -- Check if player is in vehicle
    if IsPedInAnyVehicle(playerPed) then
        Config.Notify(Config.Notifications.cannotSellFromVehicle, "error")
        resetSellState()
        return
    end

    -- Check if player has drugs
    local drugItem, drugCount = getDrugs()
    if not drugItem or drugCount == 0 then
        Config.Notify(Config.Notifications.nothingtosell, "error")
        resetSellState()
        return
    end

    -- Check if player moved too far
    local currentCoords = GetEntityCoords(playerPed)
    local maxDistance = Config.Movement and Config.Movement.maxdistance or 100.0
    if #(currentCoords - startLocation) > maxDistance then
        Config.Notify(Config.Notifications.movedTooFar, "error")
        resetSellState()
        return
    end

    buyerSpawned = true

    -- Setup buyer data
    local buyerData = {}
    buyerData.hash = GetHashKey(Config.PedList[math.random(1, #Config.PedList)])

    -- Load ped model
    RequestModel(buyerData.hash)
    while not HasModelLoaded(buyerData.hash) do
        Wait(0)
    end

    -- Get random offset
    buyerData.offset = Config.Offsets[math.random(1, #Config.Offsets)]

    -- Calculate spawn coordinates
    buyerData.coords = GetOffsetFromEntityInWorldCoords(playerPed, buyerData.offset.x, buyerData.offset.y, buyerData.offset.z or 0.0)

    -- Get ground Z coordinate
    local found, groundZ = GetGroundZFor_3dCoord(buyerData.coords.x, buyerData.coords.y, buyerData.coords.z, 0)

    if not found then
        Config.Notify(Config.Notifications.buyerScared, "error")
        buyerSpawned = false
        Wait(5000)
        if isSelling then
            TriggerEvent("flake_drugselling:spawnBuyer")
        end
        return
    end

    -- Create buyer ped
    buyerData.ped = CreatePed(4, buyerData.hash, buyerData.coords.x, buyerData.coords.y, groundZ, 0.0, true, false)
    SetEntityAsMissionEntity(buyerData.ped, true, true)
    PlaceObjectOnGroundProperly(buyerData.ped)

    -- Make ped walk to player (will be updated in the loop below)
    local playerCoords = GetEntityCoords(playerPed)
    TaskGoToCoordAnyMeans(buyerData.ped, playerCoords.x, playerCoords.y, playerCoords.z, 2.0, 0, 0, 786603, 3212836864)

    currentBuyerPed = buyerData.ped

    -- Thread to continuously update ped destination to follow player
    Citizen.CreateThread(function()
        local lastUpdateTime = GetGameTimer()
        while buyerSpawned and DoesEntityExist(buyerData.ped) and currentBuyerPed == buyerData.ped do
            local currentTime = GetGameTimer()

            -- Update ped destination every 2 seconds
            if currentTime - lastUpdateTime > 2000 then
                local currentPlayerCoords = GetEntityCoords(PlayerPedId())
                TaskGoToCoordAnyMeans(buyerData.ped, currentPlayerCoords.x, currentPlayerCoords.y, currentPlayerCoords.z, 2.0, 0, 0, 786603, 3212836864)
                lastUpdateTime = currentTime
            end

            Wait(500)
        end
    end)

    -- Setup target system (not needed when AutoSell is enabled)
    if not (Config.AutoSell and Config.AutoSell.enabled) and Config.System == "ox_target" then
        exports.ox_target:addLocalEntity(buyerData.ped, {
            {
                name = "flake_drugselling:attemptSale",
                icon = "fa-solid fa-sack-dollar",
                label = "Sell to Customer",
                distance = 2.5,
                canInteract = function(entity, distance, coords)
                    return isSelling and distance < 2.5
                end,
                onSelect = function(data)
                    markPedInteracted(buyerData.ped)
                end
            }
        })
    elseif not (Config.AutoSell and Config.AutoSell.enabled) and Config.System == "qb-target" then
        exports["qb-target"]:AddTargetEntity(buyerData.ped, {
            options = {
                {
                    icon = "fa-solid fa-sack-dollar",
                    label = "Sell to Customer",
                    action = function(entity)
                        markPedInteracted(buyerData.ped)
                    end
                }
            },
            distance = 2.5
        })
    end

    local spawnTime = GetGameTimer()

    -- Buyer interaction thread
    Citizen.CreateThread(function()
        local autoSellTimer = 0
        while true do
            if not buyerSpawned or currentBuyerPed ~= buyerData.ped then
                break
            end

            -- Check if buyer is dead
            if IsPedDeadOrDying(buyerData.ped, true) then
                Config.Notify("The buyer was killed!", "error")
                removeTargetFromEntity(buyerData.ped)

                -- Set a flag to prevent the ped from being used
                SetEntityAsMissionEntity(buyerData.ped, false, true)
                DeletePed(buyerData.ped)

                buyerSpawned = false
                currentBuyerPed = nil

                -- Spawn new buyer after delay
                Wait(3000)
                if isSelling then
                    TriggerEvent("flake_drugselling:spawnBuyer")
                end
                return
            end

            local buyerCoords = GetEntityCoords(buyerData.ped)
            local playerCoords = GetEntityCoords(playerPed)
            local distanceToBuyer = #(buyerCoords - playerCoords)
            local distanceFromStart = #(playerCoords - startLocation)

            -- Check if player moved too far from start location
            local maxDistance = Config.Movement and Config.Movement.maxdistance or 100.0
            if distanceFromStart > maxDistance then
                Config.Notify(Config.Notifications.movedTooFar, "error")
                removeTargetFromEntity(buyerData.ped)
                despawnBuyerPed(buyerData.ped)

                resetSellState()
                return
            end

            local shouldInteract = false

            -- Handle interaction based on system
            if Config.AutoSell and Config.AutoSell.enabled then
                -- AutoSell: automatically trigger sale when ped is in range
                if distanceToBuyer < 2.5 and not isSaleAnimating then
                    if autoSellTimer == 0 then
                        autoSellTimer = GetGameTimer()
                    elseif GetGameTimer() - autoSellTimer >= (Config.AutoSell.delay or 1500) then
                        shouldInteract = true
                        autoSellTimer = 0
                    end
                else
                    autoSellTimer = 0
                end
            elseif Config.System == "textui" then
                if distanceToBuyer < 1.5 then
                    Config.showTextUI()
                    if IsControlJustPressed(1, 38) then -- E key
                        if distanceToBuyer < 2.5 then
                            shouldInteract = true
                        end
                    end
                else
                    Config.hideTextUI()
                end
            else
                if wasPedInteracted(buyerData.ped) then
                    shouldInteract = true
                end
            end

            -- Process sale interaction
            if shouldInteract then
                Config.hideTextUI()
                removeTargetFromEntity(buyerData.ped)

                local drugItem, drugCount = getDrugs()
                if not drugItem or drugCount == 0 then
                    Config.Notify(Config.Notifications.nothingtosell, "error")
                    despawnBuyerPed(buyerData.ped)

                    buyerSpawned = false
                    currentBuyerPed = nil

                    resetSellState()
                    return
                end

                -- Skill check
                if Config.SkillCheck.enabled then
                    if math.random(100) <= Config.SkillCheck.chance then
                        local success = lib.skillCheck(Config.SkillCheck.difficulties, Config.SkillCheck.keys)
                        if not success then
                            Config.Notify("You fumbled the sale...", "error")
                            despawnBuyerPed(buyerData.ped)

                            buyerSpawned = false
                            currentBuyerPed = nil

                            -- Spawn new buyer
                            Wait(5000)
                            if isSelling then
                                TriggerEvent("flake_drugselling:spawnBuyer")
                            end
                            return
                        end
                    end
                end

                -- Check rejection chance
                local drugConfig = Config.SellList[drugItem]
                if math.random(100) <= drugConfig.reject then
                    Config.Notify(Config.Notifications.saleRejected, "error")
                    despawnBuyerPed(buyerData.ped)

                    buyerSpawned = false
                    currentBuyerPed = nil

                    -- Spawn new buyer
                    Wait(5000)
                    if isSelling then
                        TriggerEvent("flake_drugselling:spawnBuyer")
                    end
                else
                    -- Process sale
                    sell_ped(buyerData.ped, drugItem, drugCount)
                end
                return
            end

            -- Check timeout (30 seconds)
            if GetGameTimer() - spawnTime > 30000 then
                Config.hideTextUI()
                Config.Notify(Config.Notifications.buyerSpooked, "error")
                removeTargetFromEntity(buyerData.ped)
                despawnBuyerPed(buyerData.ped)

                buyerSpawned = false
                currentBuyerPed = nil

                -- Spawn new buyer
                Wait(5000)
                if isSelling then
                    TriggerEvent("flake_drugselling:spawnBuyer")
                end
                return
            end

            Wait(0)
        end
    end)
end)
-- Event: Start selling
RegisterNetEvent('flake_drugselling:startSelling', function()
    if isInSaleProcess then
        Config.Notify("You are already in the middle of a sale. Finish it first before starting another.", "error")
        return
    end

    -- Get player job
    local playerJob = nil
    if ESX then
        playerJob = ESX.GetPlayerData().job.name
    elseif QBCore then
        playerJob = QBCore.Functions.GetPlayerData().job.name
    end

    -- Check blacklisted jobs
    for _, job in pairs(Config.BlacklistedJobs) do
        if playerJob == job then
            Config.Notify(Config.Notifications.notjob, "error")
            return
        end
    end

    -- Check cop requirement
    if Config.CopRequired > 0 then
        local copCount = getOnlineCopCount()
        if copCount < Config.CopRequired then
            Config.Notify(string.format("You need at least %d cops online to sell drugs.", Config.CopRequired), "error")
            return
        end
    end

    -- Check restricted zones
    if Config.RestrictedZones.enabled then
        local playerCoords = GetEntityCoords(PlayerPedId())
        local inZone = false
        local zoneName = ""

        for _, zone in ipairs(Config.RestrictedZones.zones) do
            local distance = #(playerCoords - zone.coords)
            if distance <= zone.radius then
                inZone = true
                zoneName = zone.name
                break
            end
        end

        if not inZone then
            Config.Notify("You must be in a selling zone to sell drugs!", "error")
            return
        end
    end

    -- Check if can start new sale
    if not canStartNewSale then
        Config.Notify(Config.Notifications.alreadySelling, "error")
        return
    end

    -- Check if player has phone item (if enabled)
    if Config.SalesItem.enable then
        local hasPhone = lib.callback.await('flake_drugselling:hasPhoneItem', false)
        if not hasPhone then
            Config.Notify(Config.Notifications.nophone, "error")
            return
        end
    end

    -- Check if player has drugs
    local drugItem, drugCount = getDrugs()
    if not drugItem or drugCount == 0 then
        Config.Notify(Config.Notifications.nothingtosell, "error")
        return
    end

    -- Set state
    canStartNewSale = false
    isSelling = true
    isInSaleProcess = true
    startLocation = GetEntityCoords(PlayerPedId())

    Config.Notify(Config.Notifications.startedSelling, "success")

    -- Phone animation thread
    Citizen.CreateThread(function()
        local playerPed = PlayerPedId()
        local animDict = "anim@heists@heist_safehouse_intro@phone"
        local animName = "phone_intro"

        -- Load animation
        RequestAnimDict(animDict)
        while not HasAnimDictLoaded(animDict) do
            Wait(0)
        end

        -- Load phone prop
        local phoneModel = "prop_amb_phone"
        RequestModel(phoneModel)
        while not HasModelLoaded(phoneModel) do
            Wait(0)
        end

        -- Create phone object
        local phoneObj = CreateObject(phoneModel, 0.0, 0.0, 0.0, true, true, true)
        AttachEntityToEntity(phoneObj, playerPed, GetPedBoneIndex(playerPed, 57005), 0.15, 0.07, -0.03, -275.0, 75.0, 0.0, true, true, false, true, 1, true)

        -- Play animation
        TaskPlayAnim(playerPed, animDict, animName, 8.0, 8.0, -1, 50, 0, false, false, false)

        Citizen.Wait(5000)

        -- Cleanup
        DeleteEntity(phoneObj)
        ClearPedTasks(playerPed)

        -- Spawn buyer
        if isSelling then
            TriggerEvent("flake_drugselling:spawnBuyer")
        end
    end)
end)
-- Function to handle selling to ped
function sell_ped(buyerPed, drugItem, drugCount)
    isSaleAnimating = true
    local playerPed = PlayerPedId()

    -- Make peds face each other
    TaskTurnPedToFaceEntity(playerPed, buyerPed, -1)
    TaskTurnPedToFaceEntity(buyerPed, playerPed, -1)

    -- Load animation
    RequestAnimDict("mp_common")
    while not HasAnimDictLoaded("mp_common") do
        Wait(0)
    end

    -- Get drug prop model
    local drugConfig = Config.SellList[drugItem]
    local propModel = (drugConfig and drugConfig.prop) or "hei_prop_pill_bag_01"

    -- Load drug prop
    RequestModel(propModel)
    while not HasModelLoaded(propModel) do
        Wait(0)
    end

    -- Create drug prop in player's hand
    local drugProp = CreateObject(propModel, 0, 0, 0, true, true, true)
    AttachEntityToEntity(drugProp, playerPed, GetPedBoneIndex(playerPed, 28422), 0.05, 0.01, -0.05, 0.0, 180.0, 0.0, true, true, false, true, 1, true)

    -- Player gives item animation
    TaskPlayAnim(playerPed, "mp_common", "givetake1_a", 8.0, -8.0, -1, 50, 0, false, false, false)
    Wait(1000)

    -- Transfer drug prop to buyer
    AttachEntityToEntity(drugProp, buyerPed, GetPedBoneIndex(buyerPed, 60309), 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, true, true, false, true, 1, true)

    -- Load money prop
    RequestModel(1597489407) -- prop_anim_cash_pile_01
    while not HasModelLoaded(1597489407) do
        Wait(0)
    end

    -- Create money prop in buyer's hand
    local moneyProp = CreateObject(1597489407, 0, 0, 0, true, true, true)
    AttachEntityToEntity(moneyProp, buyerPed, GetPedBoneIndex(buyerPed, 60309), 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, true, true, false, true, 1, true)

    -- Buyer gives money animation
    TaskPlayAnim(buyerPed, "mp_common", "givetake1_a", 8.0, -8.0, -1, 50, 0, false, false, false)
    Wait(500)

    -- Transfer money to player
    AttachEntityToEntity(moneyProp, playerPed, GetPedBoneIndex(playerPed, 28422), 0.05, 0.01, -0.05, 0.0, 180.0, 0.0, true, true, false, true, 1, true)
    Wait(500)

    -- Clear animations
    ClearPedTasks(playerPed)
    ClearPedTasks(buyerPed)

    -- Delete props
    DeleteEntity(moneyProp)
    DeleteEntity(drugProp)

    Wait(500)

    -- Trigger server event to process sale
    TriggerServerEvent("flake_drugselling:server:sellDrug", drugItem, drugCount)

    -- Police alert chance
    if Config.SaleAlerts.enable then
        if math.random(100) <= Config.SaleAlerts.chance then
            local coords = GetEntityCoords(playerPed)
            Config.Alerts(coords)
        end
    end

    -- Make buyer walk away after sale
    removeTargetFromEntity(buyerPed)
    despawnBuyerPed(buyerPed)

    -- Mark as no longer spawned
    buyerSpawned = false
    currentBuyerPed = nil

    -- Spawn next buyer after delay
    if isSelling then
        Wait(5000)
        isSaleAnimating = false
        TriggerEvent("flake_drugselling:spawnBuyer")
    else
        isSaleAnimating = false
        canStartNewSale = true
    end
end

-- Reset sell state
function resetSellState()
    isSelling = false
    canStartNewSale = true
    isInSaleProcess = false
    buyerSpawned = false
    isSaleAnimating = false
    interactedPeds = {}

    if currentBuyerPed then
        if DoesEntityExist(currentBuyerPed) then
            removeTargetFromEntity(currentBuyerPed)
            DeletePed(currentBuyerPed)
            currentBuyerPed = nil
        end
    end
end

-- Export for ox_inventory item usage
exports('usePhone', function(data, slot)
    -- Build context menu options
    local options = {}

    -- If player is selling, show stop option
    if isSelling or isInSaleProcess then
        options[#options + 1] = {
            title = 'Stop Selling',
            description = 'End your current drug selling session',
            icon = 'ban',
            onSelect = function()
                resetSellState()
                Config.Notify(Config.Notifications.stoppedSelling, "inform")
            end
        }
    else
        -- If player is not selling, show start option
        options[#options + 1] = {
            title = 'Start Selling',
            description = 'Begin selling drugs to customers',
            icon = 'sack-dollar',
            onSelect = function()
                TriggerEvent('flake_drugselling:startSelling')
            end
        }
    end

    -- Show context menu
    lib.registerContext({
        id = 'drugselling_phone_menu',
        title = 'Drug Dealing',
        options = options
    })

    lib.showContext('drugselling_phone_menu')
end)

-- Get available drugs from inventory
function getDrugs()
    local drugItem, drugCount = lib.callback.await("flake_drugselling:getallavailableDrugs", false)
    if drugItem and drugCount then
        return drugItem, drugCount
    end
    return nil, 0
end
-- Check if player is a cop
function ClientJobCheck()
    if ESX then
        local job = ESX.GetPlayerData().job
        if job then
            for _, policeJob in ipairs(Config.PoliceJobs) do
                if job.name == policeJob then
                    return true
                end
            end
        end
        return false
    elseif QBCore then
        local playerData = QBCore.Functions.GetPlayerData()
        if playerData then
            if playerData.job then
                for _, policeJob in ipairs(Config.PoliceJobs) do
                    if playerData.job.name == policeJob then
                        return true
                    end
                end
            end
        end
        return false
    end
    return false
end

-- Get online cop count
function getOnlineCopCount()
    local count = 0
    local players = GetActivePlayers()
    for _, player in ipairs(players) do
        if ClientJobCheck() then
            count = count + 1
        end
    end
    return count
end

-- Calculate progress percentage (duplicate from cl_rank.lua for local use)
local function calculateProgressLocal(current, min, max)
    if max <= min then
        return 100
    end
    local range = max - min
    local progress = current - min
    return math.floor((progress / range) * 100)
end

-- Get rank info (duplicate from cl_rank.lua for local use)
local function getRankInfoLocal(points)
    local currentRank = 0
    local currentRankPoints = 0
    local nextRankPoints = Config.Ranks[1].points
    local rankLabel = "Beginner"

    for i, rank in ipairs(Config.Ranks) do
        if points >= rank.points then
            currentRank = i
            currentRankPoints = rank.points
            rankLabel = rank.label
        else
            break
        end
    end

    if currentRank == 0 then
        nextRankPoints = Config.Ranks[1].points
    elseif currentRank < #Config.Ranks then
        nextRankPoints = Config.Ranks[currentRank + 1].points
    else
        nextRankPoints = currentRankPoints + 1
    end

    return {
        currentRank = currentRank == 0 and 1 or currentRank,
        nextRank = currentRank == 0 and 1 or math.min(currentRank + 1, #Config.Ranks),
        rankLabel = rankLabel,
        progress = calculateProgressLocal(points, currentRankPoints, nextRankPoints)
    }
end

-- Rank command cooldown
local rankCommandCooldown = true

-- Register rank command
RegisterCommand(Config.DealerRank, function(source, args, rawCommand)
    if rankCommandCooldown then
        local levelData = lib.callback.await("flake_drugselling:getLevel", false)
        if levelData and levelData.levelpoints then
            local points = tonumber(levelData.levelpoints)
            local rankInfo = getRankInfoLocal(points)

            ShowRankProgressBar(points, 0)

            if rankInfo.currentRank < #Config.Ranks then
                local nextRankLabel = Config.Ranks[rankInfo.nextRank].label
                Config.Notify(string.format("Rank: %s (%d%% to %s)", rankInfo.rankLabel, rankInfo.progress, nextRankLabel), "inform")
            else
                Config.Notify(string.format("Rank: %s (Max Rank)", rankInfo.rankLabel), "inform")
            end

            Citizen.SetTimeout(5000, function()
                SendNUIMessage({
                    action = "hideRankBar"
                })
            end)
        else
            Config.Notify("Failed to retrieve player level.", "error")
        end

        rankCommandCooldown = false
        SetTimeout(2500, function()
            rankCommandCooldown = true
        end)
    else
        Config.Notify("Please wait a little before doing this again!", "error")
        SetTimeout(2500, function()
            rankCommandCooldown = true
        end)
    end
end)
