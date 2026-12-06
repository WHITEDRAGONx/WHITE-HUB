local function collectSpawnedConsumables(token)
    if config:Get("StandFarmAutoRestock")~=true then return true end
    if not itemFarm or type(itemFarm.Restock)~="function" then
        return false,"Item Farm spawned-consumable API unavailable"
    end
    local function ownerActive()
        local pity=readPity()
        local limit=tonumber(config:Get("StandFarmPityLimit")) or 0
        return active(token) and config:Get("StandFarmAutoRestock")==true
            and not pending and not interactionBusy and not dialogueGui()
            and pity~=nil and (limit<=0 or pity<limit)
            and not config:Get("FarmEnabled") and not config:Get("AutoPrestige")
            and not config:Get("QuestFarmEnabled") and not config:Get("NPCFarmEnabled")
    end

    local attempts=0
    while active(token) and ownerActive() do
        attempts=attempts+1
        restockInFlight=restockInFlight+1
        restockingItem="Spawned consumables"
        local callOk,swept,reason=pcall(function()
            -- This mode intentionally ignores the 1-item stock requirement. It
            -- snapshots and drains every recognized consumable currently spawned.
            return itemFarm:Restock("Mysterious Arrow",ownerActive,"stand",1,nil,
                "spawned-batch",SPAWNED_STAND_CONSUMABLES)
        end)
        restockInFlight=math.max(0,restockInFlight-1)
        restockingItem=nil

        if not active(token) then return false,"Stand Farm stopped during spawned-consumable sweep" end
        if callOk and swept==true then
            log("INFO","[StandPickup] "..tostring(reason or "Spawned-consumable snapshot complete"))
            return true
        end
        local failure=callOk and reason or swept
        if attempts>=5 then
            return false,"Spawned-consumable sweep could not finish after 5 attempts: "..tostring(failure)
        end
        log("WARN","[StandPickup] Retrying spawned-consumable snapshot: "..tostring(failure))
        task.wait(0.5)
    end
    return false,"Auto Restock owner is no longer active"
end

local function ensureSelectedConsumable(token)
    if #activeConsumables == 0 then
        return false, "Select at least one Stand Farm consumable"
    end

    local currentIndex = table.find(activeConsumables, activeConsumable) or 1
    local function chooseOwned()
        -- Lucky Arrow can still be used when the user authorized and selected it,
        -- but it never blocks the normal roll-stock requirement or causes a hop.
        for offset = 0, #activeConsumables - 1 do
            local index = ((currentIndex + offset - 1) % #activeConsumables) + 1
            local name = activeConsumables[index]
            if getTool(name) then
                if name ~= activeConsumable then
                    log("INFO", "Consumable rotation: switched to " .. name .. " (previous source ran out)")
                end
                activeConsumable = name
                return true,nil,false,name
            end
        end
        return false
    end

    local owned,ownedReason,ownedChanged,ownedName=chooseOwned()
    if owned then return owned,ownedReason,ownedChanged,ownedName end

    local regularSources={}
    for offset = 0, #activeConsumables - 1 do
        local index = ((currentIndex + offset - 1) % #activeConsumables) + 1
        local name = activeConsumables[index]
        if name ~= "Lucky Arrow" then regularSources[#regularSources+1]=name end
    end

    if #regularSources == 0 then
        -- Lucky Arrows are optional bonus rolls. If the selection contains only
        -- Lucky Arrow and none is owned, wait for inventory; do not farm/spin/
        -- hop servers trying to satisfy a Lucky Arrow stock requirement.
        local nextStatusAt=os.clock()+30
        while active(token) do
            local found,reason,changed,name=chooseOwned()
            if found then return true,reason,changed,name end
            if os.clock()>=nextStatusAt then
                nextStatusAt=os.clock()+30
                log("INFO","Waiting for selected Lucky Arrow inventory; Lucky Arrow is excluded from Auto Restock server-hop requirements")
            end
            task.wait(1)
        end
        return false,"Stopped"
    end

    -- Mysterious Arrow and Rib Cage are alternatives: one usable selected
    -- source is enough for the next roll; both are not required at once.
    local restockName=nil
    if itemFarm and type(itemFarm.HasSpawn)=="function" then
        for _,name in ipairs(regularSources) do
            local ok,available=pcall(function() return itemFarm:HasSpawn(name) end)
            if ok and available then
                restockName=name
                break
            end
        end
    end
    if not restockName then
        restockName=regularSources[1]
    end

    local ok,reason,changed=ensureItem(token,restockName)
    if ok then
        if restockName ~= activeConsumable then
            log("INFO", "Consumable rotation: selected " .. restockName)
        end
        activeConsumable=restockName
        return true,nil,changed,restockName
    end
    return false,reason or ("Could not restock "..restockName),false,restockName
end

