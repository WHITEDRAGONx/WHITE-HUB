function StandFarm:Init(modules)
    if modules.TaskManager and type(modules.TaskManager.Scope)=="function" then taskScope=modules.TaskManager:Scope("StandFarm") end
    runToken = runToken + 1
    running=false
    clearTransfer() -- Cancels an old instance; new module has no transfer reference yet.
    cleanupDialogue(true)
    config, inventory, logger, movement = modules.Config, modules.Inventory, modules.RuntimeLog, modules.Movement
    remoteAudit=modules.RemoteAudit
    webhook, notifiedToken = modules.Webhook, nil
    itemFarm = modules.Farm
    combatFarm = modules.CombatFarm
    catalog = modules.GameCatalog
    stateManager,taskManager=modules.StateManager,modules.TaskManager
    resumeRetryQueued=nil
    serverHop = modules.ServerHop
    transfer=modules.StandTransfer
    metrics,metricClock,chain=newMetrics(),nil, {hops=0,visited={}}
    recovering,claimedResume=false,nil
    awaitingTransfer=false
    hopFailureRestartPending=false
    preparedCharacter, respawnFrom, worthinessCharacter = nil, nil, nil
    running, rolls, stoppedOn = false, 0, nil
    requiemPurchaseUnavailable = false
    activeMode = "stand"
    activeConsumables = {"Mysterious Arrow", "Rib Cage of The Saint's Corpse"}
    activeConsumable = "Mysterious Arrow"
    activeTargets, activeSkins = {}, {}
    manualStorageCheckpoint, manualStorageBusy, manualStorageLastVerified = nil, false, nil
    skinRequests={};skinRevision=skinRevision+1
    log("INFO","Build STAND-FARM-20261201-R37-PUCCI-TURNIN-FAST-RETRY; keeps ON through errors, conflicts and rejoin")
    local tierInfo=nil
    if catalog and type(catalog.GetTierCatalogInfo)=="function" then
        local ok,value=pcall(catalog.GetTierCatalogInfo,catalog)
        if ok then tierInfo=value end
    end
    if tierInfo then
        log("INFO",("Official YBA Trading Tier List %s loaded: %d skins; A-tier+ protection starts at %s points")
            :format(tostring(tierInfo.version),tonumber(tierInfo.count) or 0,tostring(tierInfo.valuableFloor or 925)))
    end
    status = "Idle"
    -- StandFarmEnabled is the user's existing persisted toggle. Never reset it
    -- in Init: a normal Server Hop/rejoin recreates all modules. The loader will
    -- try a guarded resume AFTER initialization and arrival state verification.
    if config:Get("StandFarmEnabled") == true then
        log("INFO", "[SessionResume] Saved Stand Farm ON; waiting for guarded startup")
    end
    local waitingItem = config:Get("StandFarmRestockPendingItem")
    if waitingItem == "Rokakaka" or waitingItem == "Mysterious Arrow"
        or waitingItem == "Rib Cage of The Saint's Corpse" or waitingItem == "Lucky Arrow" then
        if config:Get("StandFarmEnabled")~=true then
            config:Set("StandFarmEnabled",true)
            log("WARN","Recovered saved Stand Farm intent from pending restock marker: "..waitingItem)
        else
            log("INFO","Previous restock transfer wanted "..waitingItem.."; persistent Stand Farm intent is ON")
        end
    end
end

function StandFarm:Start(resumeRecord)
    local m=_G.WhiteHubModules
    if m and m.AutoPrestigeRuntime and m.AutoPrestigeRuntime:IsBusy() then
        return false,"Auto Prestige work/result pending"
    end
    if itemFarmBusy() then return false,"Item Farm action still finishing; wait before starting Stand Farm" end
    if combatFarm and type(combatFarm.IsRunning)=="function" then
        local combatRunning,combatMode=combatFarm:IsRunning()
        if combatRunning and combatMode=="PlayerTarget" then return false,"Player Target is active; stop it first" end
    end
    if resumeRecord~=nil and resumeRecord~=claimedResume then return false,"Unclaimed resume request" end
    if awaitingTransfer then return false,"Teleport already requested; wait for arrival or verify failure before reloading" end
    clearConfirmedPending()
    if running or interactionBusy or callbackInFlight > 0 or skillInFlight > 0
        or restockInFlight > 0 or hopInFlight > 0 then
        return false, "Stand Farm already running or cancelling callbacks"
    end
    if pending then return false, "Previous item result unresolved; verify manually before reloading" end
    if manualStorageBusy then return false, "Manual storage verification is still running" end
    if dialogueGui() then return false, "Close existing dialogue before starting Stand Farm" end
    if manualStorageCheckpoint
        and config:Get("StandFarmKeepValuableSkin") == false
        and config:Get("StandFarmKeepAnyShiny") ~= true then
        log("WARN", "Skin protection was disabled; clearing its manual-storage checkpoint")
        manualStorageCheckpoint = nil
    end
    if manualStorageCheckpoint then
        -- The checkpoint protects the equipped result, not an item that the
        -- player has already removed. Slot verification remains optional.
        local checkpoint = manualStorageCheckpoint
        local checkpointToken = runToken
        local char = getCharacter()
        local stand = readStand()
        if not char or not stand or stand=="" then
            return false,"Waiting for current Character/Stand state before releasing skin protection"
        end
        local function stillCurrent()
            return runToken==checkpointToken and not running
                and manualStorageCheckpoint==checkpoint
                and getCharacter()==char and readStand()==stand
                and not dialogueGui()
        end
        if stand=="None" then
            -- Keep the original verified-storage notification when it really
            -- was stored. A failed slot lookup is not proof of storage, nor a
            -- reason to require a rejoin when the equipped Stand is empty.
            local verified = self:ConfirmManualStorage()
            if not verified then
                task.wait(0.3)
                if not stillCurrent() then
                    return false,"Stand/Character changed while checking cleared checkpoint; retry safely"
                end
                manualStorageCheckpoint=nil
                manualStorageLastVerified=nil
                log("INFO","[StandFarm] Equipped Stand is empty; previous protection released without claiming storage verification")
            elseif runToken~=checkpointToken or running or getCharacter()~=char or readStand()~="None" then
                return false,"Stand/Character changed after storage verification; retry safely"
            end
        else
            local skin, skinReason = getSkin(char,nil)
            if not skin or skin=="" then
                return false,skinReason or "Current skin not confirmed; protection retained"
            end
            if not stillCurrent() then return false,"Stand/Character changed during protection check; retry safely" end
            if stand==checkpoint.stand and skin==checkpoint.skin then
                log("INFO","Protected Stand/skin is still equipped; starting the decision prompt instead of requiring manual storage")
            else
                manualStorageCheckpoint=nil
                manualStorageLastVerified=nil
                log("INFO","[StandFarm] Equipped Stand/skin changed; evaluating the new result with current protection rules")
            end
        end
    end
    if dialogueGui() then return false, "Close existing dialogue before starting Stand Farm" end

    local consumables, selectionReason = consumableSelection()
    if not consumables then return false, selectionReason end
    local targets, targetReason = targetSelection()
    if not targets then return false, targetReason end
    local skins, skinReason = skinSelection()
    if not skins then return false, skinReason end
    local conflict=standConflict()
    if conflict then return false,conflict end

    activeTargets, activeSkins = copyNames(targets), copyNames(skins)
    local progressionValid, progressionReason = progressionTargetsValid(activeTargets, activeSkins)
    if not progressionValid then return false, progressionReason end
    local startToken = runToken
    local stand = readStand()
    if not stand then return false, "PlayerStats.Stand unavailable" end
    local currentPity=readPity()
    local pityLimit=tonumber(config:Get("StandFarmPityLimit")) or 0
    if currentPity==nil then return false,"Pity state unavailable; keeping Stand Farm enabled and waiting" end
    if pityLimit>0 and currentPity>=pityLimit then
        config:Set("StandFarmEnabled",false)
        stoppedOn=("Pity requirement reached: %d/%d"):format(currentPity,pityLimit)
        log("INFO",stoppedOn)
        return false,stoppedOn
    end
    if stand ~= "None" then
        local char = getCharacter()
        if not char then return false, "Character not ready" end
        local _, reason, storageResult = shouldReplace(stand, char, nil)
        if reason then
            if storageResult and (storageResult.kind == "manual_storage_required"
                or storageResult.kind == "target_found") then
                -- Let the worker present the same explicit KEEP/DISCARD choice
                -- for a protected Stand already equipped when the user starts the farm.
                log("INFO","Existing protected Stand/skin detected; deferring decision to the Stand Farm popup")
            else
                return false, reason
            end
        end
    end

    if runToken ~= startToken or running then return false, "Start cancelled" end
    local currentConsumables, currentReason = consumableSelection()
    local currentTargets, currentTargetReason = targetSelection()
    local currentSkins, currentSkinReason = skinSelection()
    if not currentConsumables or not sameOrderedNames(currentConsumables, consumables) then
        return false, currentReason or "Consumable selection changed during skin check; Start cancelled"
    end
    if not currentTargets or not sameNameSet(currentTargets, targets)
        or not currentSkins or not sameNameSet(currentSkins, skins) then
        return false, currentTargetReason or currentSkinReason or "Stand/skin targets changed during skin check; Start cancelled"
    end
    if resumeRecord then
        local expectedConsumables = resumeRecord.consumables or {resumeRecord.source}
        if not sameOrderedNames(consumables, expectedConsumables)
            or not table.find(consumables, resumeRecord.source)
            or not sameNameSet(targets, resumeRecord.targets or {})
            or not sameNameSet(skins, resumeRecord.skins or {}) then
            return false, "Consumable/target selection changed during transfer; automatic resume cancelled"
        end
        if (resumeRecord.source == "Lucky Arrow" and config:Get("StandFarmUseLuckyArrow") ~= true)
            or os.time() >= resumeRecord.expires or readStand() ~= resumeRecord.stand
            or readPity() ~= resumeRecord.pity
            or (tonumber(config:Get("StandFarmPityLimit")) or 0) ~= resumeRecord.pityLimit
            or (tonumber(config:Get("StandFarmMaxHops")) or 3) ~= resumeRecord.maxHops then
            return false, "Arrival state/budget changed during verification; no consumption"
        end
    end
    if itemFarmBusy() then return false,"Item Farm action started during skin check; nothing consumed" end
    if dialogueGui() then return false, "Dialogue opened during skin check" end

    runToken = runToken + 1
    local token = runToken
    hopFailureRestartPending = false
    running, stoppedOn = true, nil
    requiemPurchaseUnavailable = false
    activeMode = "stand"
    activeTargets, activeSkins = copyNames(targets), copyNames(skins)
    activeConsumables = copyNames(consumables)
    activeConsumable = resumeRecord and resumeRecord.source or activeConsumables[1]
    clearTransfer()
    if resumeRecord then
        metrics = resumeRecord.metrics
        rolls = metrics.rolls
        chain = {hops=resumeRecord.hops,visited=copyNames(resumeRecord.visited)}
    else
        chain = {hops=0,visited={}}
    end
    metrics.startPity = metrics.startPity or readPity()
    metricClock = os.clock()
    claimedResume = nil
    preparedCharacter, worthinessCharacter = nil, nil
    config:Set("StandFarmEnabled", true)
    config:Set("StandFarmRestockPendingItem", "")
    task.spawn(function()
        local ok, err = xpcall(function() loop(token, "stand") end, debug.traceback)
        if not ok then cleanupDialogue(true); interactionBusy = false end
        if not ok and runToken == token then
            freezeMetrics()
            running = false
            stoppedOn = "Stand Farm runtime failed; automatic retry pending"
            config:Set("StandFarmEnabled", true)
            log("ERROR", "Stand Farm runtime failed: " .. tostring(err):sub(1, 240) .. "; saved toggle remains ON")
            queueResume(5)
        end
    end)
    return true, "Stand Farm started"
end

function StandFarm:ConfirmManualStorage(slotLabel)
    local checkpoint = manualStorageCheckpoint
    if not checkpoint then return false, "No manual skin-storage checkpoint is pending" end
    if manualStorageBusy then return false, "Manual storage verification is already running" end
    if running then
        return false, "Stand Farm worker must be idle before storage verification"
    end
    if pending or interactionBusy or callbackInFlight > 0 or skillInFlight > 0
        or restockInFlight > 0 or hopInFlight > 0 or awaitingTransfer then
        return false, "Another Stand Farm action is unresolved; storage was not verified"
    end

    local slotArguments = {
        ["Slot 1"]="Slot1", ["Slot 2"]="Slot2", ["Slot 3"]="Slot3",
        Slot1="Slot1", Slot2="Slot2", Slot3="Slot3",
    }
    local slots = {}
    if slotLabel ~= nil then
        local remoteSlot = slotArguments[slotLabel]
        if not remoteSlot then return false, "Choose Slot 1, Slot 2 or Slot 3" end
        slots[1] = {label=remoteSlot,display=slotLabel}
    else
        slots = {
            {label="Slot1",display="Slot 1"},
            {label="Slot2",display="Slot 2"},
            {label="Slot3",display="Slot 3"},
        }
    end

    manualStorageBusy = true
    local token = runToken
    local function finish(ok, message)
        manualStorageBusy = false
        if not ok then log("WARN", message) end
        return ok, message
    end

    local char = getCharacter()
    if not char then return finish(false, "Character not ready; manual storage remains pending") end
    if readStand() ~= "None" then
        return finish(false, "Equipped Stand is not empty; store it through the in-game Stands menu first")
    end

    local verifiedSlot = nil
    for _, slot in ipairs(slots) do
        local firstSkin, firstReason = getSkinAt(char, slot.label, nil)
        if not firstSkin then return finish(false, firstReason or "Could not read storage slots") end
        if firstSkin == checkpoint.skin then
            task.wait(0.3)
            if runToken ~= token or manualStorageCheckpoint ~= checkpoint then
                return finish(false, "Manual storage verification was cancelled; checkpoint remains pending")
            end
            if player.Character ~= char or getCharacter() ~= char or readStand() ~= "None" then
                return finish(false, "Equipped Stand/Character changed during verification; checkpoint remains pending")
            end
            local secondSkin, secondReason = getSkinAt(char, slot.label, nil)
            if not secondSkin then return finish(false, secondReason or "Second slot read failed") end
            if secondSkin == checkpoint.skin then
                verifiedSlot = slot.display
                break
            end
        end
    end

    if not verifiedSlot then
        return finish(false, "Protected skin was not found in Slot 1, 2 or 3; checkpoint remains pending")
    end
    if runToken ~= token or manualStorageCheckpoint ~= checkpoint
        or player.Character ~= char or readStand() ~= "None" then
        return finish(false, "Final state changed; manual storage was not confirmed")
    end

    manualStorageLastVerified = {
        stand = checkpoint.stand,
        skin = checkpoint.skin,
        slot = verifiedSlot,
        verifiedAt = os.time(),
    }
    manualStorageCheckpoint = nil
    local message = ("Storage verified: %s + %s is in %s; equipped Stand is empty.")
        :format(checkpoint.stand, checkpoint.skin, verifiedSlot)
    log("INFO", message)
    notifyStorageWebhook("manual_storage_verified", checkpoint, verifiedSlot)
    return finish(true, message)
end


-- Store the exact protected result through YBA's rendered Stands menu.
-- Occupied slots are swapped (the old stored Stand becomes equipped), never silently deleted.
function StandFarm:StoreProtectedStand(token, result, authorizedSlot)
    if type(result)~="table" or type(result.stand)~="string" or type(result.skin)~="string" then
        return false,"Invalid protected Stand data"
    end
    if not active(token) then return false,"Stand Farm stopped" end
    if manualStorageBusy then return false,"Storage operation already running" end
    if interactionBusy or pending or callbackInFlight>0 or skillInFlight>0
        or restockInFlight>0 or hopInFlight>0 or awaitingTransfer then
        return false,"Another Stand Farm action is unresolved; storage was not started"
    end

    manualStorageBusy=true
    local function finish(ok,message,slot,needsApproval)
        manualStorageBusy=false
        if not ok then log("WARN",message) end
        return ok,message,slot,needsApproval==true
    end

    local char=getCharacter()
    if not char or player.Character~=char or readStand()~=result.stand then
        return finish(false,"Protected Stand changed before storage; nothing was clicked")
    end
    local currentSkin,skinReason=getSkin(char,token)
    if not currentSkin or currentSkin~=result.skin then
        return finish(false,skinReason or "Protected skin no longer matches; storage cancelled")
    end

    local playerGui=player and player:FindFirstChild("PlayerGui")
    local hud=playerGui and playerGui:FindFirstChild("HUD")
    local main=hud and hud:FindFirstChild("Main")
    local frames=main and main:FindFirstChild("Frames")
    local standsFrame=frames and frames:FindFirstChild("Stands")
    if not hud or not main or not frames or not standsFrame then
        return finish(false,"YBA Stands menu was not found at HUD.Main.Frames.Stands; storage was not attempted")
    end

    local function clean(value)
        return tostring(value or ""):lower():gsub("[^%w%s]"," "):gsub("%s+"," "):match("^%s*(.-)%s*$")
    end
    local function textBlob(object)
        if not object then return "" end
        local parts={}
        if object:IsA("TextButton") or object:IsA("TextLabel") or object:IsA("TextBox") then
            if object.Text and object.Text~="" then parts[#parts+1]=object.Text end
        end
        for _,child in ipairs(object:GetDescendants()) do
            if child:IsA("TextButton") or child:IsA("TextLabel") or child:IsA("TextBox") then
                if child.Text and child.Text~="" then parts[#parts+1]=child.Text end
            end
        end
        return table.concat(parts," ")
    end
    local function findButton(root,phrase)
        local target=clean(phrase)
        local exactButtons,exactControls,partialButtons={}, {}, {}
        local function addUnique(list,object)
            if object and not table.find(list,object) then list[#list+1]=object end
        end
        local function belongsToStandPage(object)
            return object==standsFrame or standsFrame:IsDescendantOf(object)
        end
        for _,object in ipairs(root:GetDescendants()) do
            if object:IsA("GuiObject") and not belongsToStandPage(object) then
                local name=clean(object.Name)
                local body=clean(textBlob(object))
                if object:IsA("GuiButton") then
                    if name==target or body==target then
                        addUnique(exactButtons,object)
                    elseif body:find(target,1,true) or name:find(target,1,true) then
                        addUnique(partialButtons,object)
                    end
                elseif name==target or body==target then
                    -- Some YBA tabs are a Frame with the click target/text as a
                    -- child, rather than a TextButton carrying its own label.
                    addUnique(exactControls,object)
                end
            end
        end
        if #exactButtons==1 then return exactButtons[1] end
        if #exactButtons>1 then return nil,"ambiguous button: "..phrase end
        if #exactControls==1 then return exactControls[1] end
        if #exactControls>1 then return nil,"ambiguous control: "..phrase end
        if #partialButtons==1 then return partialButtons[1] end
        if #partialButtons>1 then return nil,"ambiguous button: "..phrase end

        -- Resolve a text-only tab label to its nearest clickable ancestor.
        local textControls={}
        for _,object in ipairs(root:GetDescendants()) do
            if (object:IsA("TextLabel") or object:IsA("TextButton") or object:IsA("TextBox"))
                and clean(object.Text)==target then
                local node=object
                while node and node~=root do
                    if node:IsA("GuiButton") then
                        addUnique(textControls,node)
                        break
                    end
                    if node~=object and node:IsA("GuiObject") then
                        local activeNode=false
                        pcall(function() activeNode=node.Active or node.Selectable end)
                        if activeNode then
                            addUnique(textControls,node)
                            break
                        end
                    end
                    node=node.Parent
                end
            end
        end
        if #textControls==1 then return textControls[1] end
        if #textControls>1 then return nil,"ambiguous text control: "..phrase end
        return nil,"button/control not found: "..phrase
    end
    local function activateButton(button)
        if not button or not button.Parent then return false,"button disappeared" end
        local signalOk,signal=pcall(function() return button.MouseButton1Click end)
        if signalOk and signal and type(getconnections)=="function" then
            local inspectOk,connections=pcall(getconnections,signal)
            if inspectOk and type(connections)=="table" then
                local eligible={}
                for _,connection in pairs(connections) do
                    local enabled,connected,fire
                    pcall(function() enabled=connection.Enabled;connected=connection.Connected;fire=connection.Fire end)
                    if enabled~=false and connected~=false and type(fire)=="function" then
                        eligible[#eligible+1]=connection
                    end
                end
                if #eligible==1 then
                    local fired=pcall(function() eligible[1]:Fire() end)
                    if fired then task.wait(0.25);return true,"connection-fire" end
                end
            end
        end
        if visible(button,hud) and clickButton(token,button,hud) then
            task.wait(0.25)
            return true,"rendered-input"
        end
        return false,"button has no unique safe click route"
    end
    local function waitForVisible(object,seconds)
        local deadline=os.clock()+(seconds or 4)
        repeat
            if not active(token) then return false end
            if object and visible(object,hud) then return true end
            task.wait(0.1)
        until os.clock()>=deadline
        return object and visible(object,hud) or false
    end

    -- Open the native menu only when the Stands page is not already visible.
    if not visible(standsFrame,hud) then
        local menuButton=findButton(main,"Menu")
        if menuButton and visible(menuButton,hud) then
            activateButton(menuButton)
            task.wait(0.25)
        end
        local standsButton,standsButtonReason=findButton(main,"Stands")
        if not standsButton then
            return finish(false,"Could not identify the native Stands tab ("..tostring(standsButtonReason)..")")
        end
        local clicked,clickReason=activateButton(standsButton)
        if not clicked or not waitForVisible(standsFrame,5) then
            return finish(false,"Could not open the native Stands page: "..tostring(clickReason))
        end
    end

    local function slotButtonFor(index)
        local number=tostring(index)
        local wanted="slot "..number
        local compact="slot"..number
        local matches={}
        local function addUnique(object)
            if object and not table.find(matches,object) then matches[#matches+1]=object end
        end
        local function hasSlotLabel(value)
            local body=clean(value)
            return body:match("^"..wanted.."%s")~=nil
                or body:match("^"..compact.."%s")~=nil
                or body:find(wanted,1,true)~=nil
                or body:find(compact,1,true)~=nil
        end
        local function slotCount(value)
            local body=clean(value)
            local count=0
            for i=1,3 do
                if body:find("slot "..tostring(i),1,true)
                    or body:find("slot"..tostring(i),1,true) then count=count+1 end
            end
            return count
        end
        local function overlaps(a,b)
            if not a or not b then return false end
            local ap,as,bp,bs=a.AbsolutePosition,a.AbsoluteSize,b.AbsolutePosition,b.AbsoluteSize
            return ap.X<bp.X+bs.X and ap.X+as.X>bp.X
                and ap.Y<bp.Y+bs.Y and ap.Y+as.Y>bp.Y
        end
        local function resolveLabel(label)
            local cursor=label
            while cursor and cursor~=standsFrame do
                if cursor:IsA("GuiButton") then return cursor end
                cursor=cursor.Parent
            end
            cursor=label.Parent
            while cursor and cursor~=standsFrame do
                if cursor:IsA("GuiObject") then
                    local body=clean(textBlob(cursor))
                    if hasSlotLabel(body) and slotCount(body)<=1 then
                        local contained={}
                        for _,child in ipairs(cursor:GetDescendants()) do
                            if child:IsA("GuiButton") and visible(child,hud)
                                and child.AbsoluteSize.X>0 and child.AbsoluteSize.Y>0
                                and overlaps(child,label) then
                                addUnique(contained,child)
                            end
                        end
                        if #contained==1 then return contained[1] end
                        if #contained>1 then return nil end
                        if visible(cursor,hud) and cursor.AbsoluteSize.X>0 and cursor.AbsoluteSize.Y>0 then
                            return cursor
                        end
                    end
                end
                cursor=cursor.Parent
            end
            return nil
        end

        for _,object in ipairs(standsFrame:GetDescendants()) do
            if object:IsA("TextLabel") or object:IsA("TextButton") or object:IsA("TextBox") then
                local label=clean(object.Text)
                if hasSlotLabel(label) and not label:find("purchase new slot",1,true)
                    and not label:find("unlock",1,true) then
                    addUnique(resolveLabel(object))
                end
            end
            if object:IsA("GuiObject") then
                local name=clean(object.Name)
                if name==compact or name==wanted then
                    if visible(object,hud) and object.AbsoluteSize.X>0 and object.AbsoluteSize.Y>0 then
                        if object:IsA("GuiButton") then
                            addUnique(object)
                        else
                            local buttons={}
                            for _,child in ipairs(object:GetDescendants()) do
                                if child:IsA("GuiButton") and visible(child,hud)
                                    and child.AbsoluteSize.X>0 and child.AbsoluteSize.Y>0 then
                                    addUnique(buttons,child)
                                end
                            end
                            if #buttons==1 then addUnique(buttons[1])
                            elseif #buttons==0 then addUnique(object) end
                        end
                    end
                end
            end
        end
        if #matches==1 then return matches[1] end
        if #matches>1 then
            local buttonMatches={}
            for _,object in ipairs(matches) do
                if object:IsA("GuiButton") then addUnique(buttonMatches,object) end
            end
            if #buttonMatches==1 then return buttonMatches[1] end
        end
        return nil
    end

    local slots={}
    for index=1,3 do
        local button=slotButtonFor(index)
        if button then
            local charNow=getCharacter()
            if not charNow or player.Character~=charNow then
                return finish(false,"Character changed while reading storage slots")
            end
            local storedSkin,slotReason=getSkinAt(charNow,"Slot"..tostring(index),token)
            if not storedSkin then
                return finish(false,slotReason or ("Could not verify Slot "..tostring(index)))
            end
            local rowText=textBlob(button)
            local parent=button.Parent
            if parent and parent~=standsFrame and #rowText<100 then
                rowText=rowText.." "..textBlob(parent)
            end
            local normalized=clean(rowText)
            local locked=normalized:find("locked",1,true) or normalized:find("unlock",1,true)
                or normalized:find("purchase",1,true)
            if not locked then
                local explicitlyEmpty=normalized:find("empty",1,true)~=nil
                    or normalized:match("slot %d+%s*:%s*none")~=nil
                    or normalized:match("slot %d+%s+none")~=nil
                local contentAfterSlot=normalized:gsub("slot "..tostring(index),"",1)
                    :gsub("^%s*:%s*",""):gsub("^%s+","")
                local hasName=contentAfterSlot~="" and contentAfterSlot~="none"
                    and not contentAfterSlot:find("equipped",1,true)
                    and not contentAfterSlot:find("empty",1,true)
                local occupied=(storedSkin~="None") or (not explicitlyEmpty and hasName)
                -- "None" from ReturnStandSkin is not sufficient to prove an
                -- empty slot: an unskinned Stand can also return None. Only
                -- a visible EMPTY/NONE marker is safe to overwrite automatically.
                local isEmpty=explicitlyEmpty
                local stateKnown=explicitlyEmpty or occupied
                local slotStand=nil
                if storedSkin~="None" and catalog and type(catalog.GetStandForSkin)=="function" then
                    local mapOk,mapped=pcall(catalog.GetStandForSkin,catalog,storedSkin)
                    if mapOk and type(mapped)=="string" then slotStand=mapped end
                elseif occupied then
                    slotStand=contentAfterSlot:sub(1,100)
                end
                local tierInfo=nil
                local valuable=false
                local nonvaluable=false
                local classification=nil
                if occupied and storedSkin~="None" then
                    if catalog and type(catalog.GetSkinInfo)=="function" then
                        local infoOk,info=pcall(catalog.GetSkinInfo,catalog,storedSkin,slotStand)
                        if infoOk and type(info)=="table" then tierInfo=info end
                    end
                    classification=valuableSkinClass(storedSkin,slotStand)
                    local points=tierInfo and tonumber(tierInfo.totalPoints) or nil
                    valuable=classification==true or (points~=nil and points>=925) or false
                    -- Never treat missing catalog data as proof of a low tier.
                    nonvaluable=type(slotStand)=="string" and slotStand~=""
                        and (classification==false or (points~=nil and points<925))
                elseif occupied and storedSkin=="None" then
                    -- An unskinned Stand has no skin to sacrifice; only approve
                    -- it when its name can be read and shown in the swap prompt.
                    nonvaluable=type(slotStand)=="string" and slotStand~=""
                end
                if stateKnown then
                    slots[#slots+1]={
                        index=index,slot="Slot"..tostring(index),display="Slot "..tostring(index),
                        button=button,skin=storedSkin,stand=slotStand,text=rowText,
                        occupied=occupied==true,empty=isEmpty==true,valuable=valuable==true,
                        nonvaluable=nonvaluable==true,
                        tier=tierInfo and tierInfo.tier or (storedSkin=="None" and "No skin" or "Unranked"),
                        points=tierInfo and tonumber(tierInfo.totalPoints) or nil,
                    }
                else
                    log("WARN","[Store] ".."Slot "..tostring(index).." state is ambiguous; skipping it to avoid replacing an unknown Stand")
                end
            end
        end
    end

    if #slots==0 then
        local uiHints={}
        for _,object in ipairs(standsFrame:GetDescendants()) do
            if visible(object,hud) and object:IsA("GuiObject") then
                local name=clean(object.Name)
                local body=clean(textBlob(object))
                if (name:find("slot",1,true) or body:find("slot",1,true)
                    or body:find("equipped",1,true) or body:find("none",1,true))
                    and #uiHints<12 then
                    local hint=(object.ClassName..":"..tostring(object.Name).." ["..body:sub(1,90).."]")
                    if not table.find(uiHints,hint) then uiHints[#uiHints+1]=hint end
                end
            end
        end
        log("WARN","[Store] No slot row control matched. Visible UI hints: "
            ..(#uiHints>0 and table.concat(uiHints," | ") or "no slot/equipped/none labels found"))
        return finish(false,"No clickable Slot 1–3 row could be resolved from the visible Stands UI")
    end
    table.sort(slots,function(a,b)
        if a.empty~=b.empty then return a.empty end
        return a.index<b.index
    end)
    local chosen=nil
    if authorizedSlot then
        for _,slot in ipairs(slots) do
            if slot.slot==authorizedSlot.slot then chosen=slot;break end
        end
        if not chosen or chosen.empty or not chosen.occupied or chosen.valuable or not chosen.nonvaluable
            or chosen.skin~=authorizedSlot.skin or tostring(chosen.stand or "")~=tostring(authorizedSlot.stand or "") then
            return finish(false,"Approved slot contents changed; no swap was performed")
        end
    else
        for _,slot in ipairs(slots) do
            if slot.empty then chosen=slot;break end
        end
        if not chosen then
            for _,slot in ipairs(slots) do
                if slot.occupied and slot.nonvaluable and not slot.valuable then chosen=slot;break end
            end
        end
    end
    if not chosen then
        return finish(false,"No empty or confirmed non-valuable storage slot is available")
    end

    if chosen.occupied and not authorizedSlot then
        local publicInfo={
            slot=chosen.slot,display=chosen.display,skin=chosen.skin,
            stand=chosen.stand or "Unknown Stand",tier=chosen.tier,
            points=chosen.points,occupied=true,
        }
        return finish(false,"Selected "..chosen.display.." is occupied; Discord approval is required before swapping",publicInfo,true)
    end

    local currentChar=getCharacter()
    if not currentChar or player.Character~=currentChar or readStand()~=result.stand then
        return finish(false,"Protected Stand changed before selecting the storage slot")
    end
    local verifySkin,verifyReason=getSkin(currentChar,token)
    if verifySkin~=result.skin then
        return finish(false,verifyReason or "Protected skin changed before storage selection")
    end

    local freshButton=slotButtonFor(chosen.index)
    if not freshButton then return finish(false,"The selected slot button disappeared") end
    local selected,selectReason=activateButton(freshButton)
    if not selected then return finish(false,"Could not select "..chosen.display..": "..tostring(selectReason)) end

    local equipButton,equipReason=findButton(standsFrame,"Equip Stand")
    if not equipButton then
        equipButton,equipReason=findButton(standsFrame,"Equip Selected Stand")
    end
    if not equipButton then
        return finish(false,"The selected slot is visible but YBA's Equip Stand button was not found: "..tostring(equipReason))
    end
    if not visible(equipButton,hud) then
        return finish(false,"Equip Stand is not visible for the selected slot; no action was sent")
    end
    if readStand()~=result.stand or getCharacter()~=currentChar then
        return finish(false,"Stand/Character changed before Equip Stand; no action was sent")
    end

    local equipped,equipClickReason=activateButton(equipButton)
    if not equipped then
        return finish(false,"Could not activate Equip Stand: "..tostring(equipClickReason))
    end

    local deadline=os.clock()+12
    local verified=false
    local lastReadReason=nil
    while active(token) and os.clock()<deadline do
        local liveChar=getCharacter()
        if liveChar and player.Character==liveChar then
            local liveSlotSkin,readReason=getSkinAt(liveChar,chosen.slot,token)
            if not liveSlotSkin then
                lastReadReason=readReason
            else
                local liveStand=readStand()
                local slotUiText=""
                local liveSlotButton=slotButtonFor(chosen.index)
                if liveSlotButton then slotUiText=clean(textBlob(liveSlotButton)) end
                local slotContainsResult=liveSlotSkin==result.skin
                if result.skin=="None" then
                    slotContainsResult=slotUiText:find(clean(result.stand),1,true)~=nil
                end
                local equippedStateMatches=chosen.empty and liveStand=="None"
                    or (chosen.occupied and chosen.stand and clean(liveStand)==clean(chosen.stand))
                if slotContainsResult and equippedStateMatches then
                    verified=true
                    break
                end
            end
        end
        task.wait(0.3)
    end
    if not verified then
        return finish(false,"YBA did not confirm "..result.stand.." + "..result.skin.." in "..chosen.display
            .."; preserving the result and not retrying automatically. "..tostring(lastReadReason or ""))
    end

    local checkpoint=manualStorageCheckpoint or {
        stand=result.stand,skin=result.skin,createdAt=os.time(),
    }
    manualStorageCheckpoint=nil
    manualStorageLastVerified={
        stand=result.stand,skin=result.skin,slot=chosen.display,verifiedAt=os.time(),
        swapped=chosen.occupied==true,
    }
    local message=("Storage verified: %s + %s is now in %s%s.")
        :format(result.stand,result.skin,chosen.display,
            chosen.occupied and " (previous slot Stand was swapped into the equipped position)" or "")
    log("INFO",message)
    return finish(true,message,chosen,false)
end

function StandFarm:GetResumeSupport()
    local service=game:GetService("TeleportService")
    return transfer~=nil and transfer:Available() and service~=nil and service.TeleportInitFailed~=nil
end

function StandFarm:RecoverTransfer()
    if recovering or not transfer or not transfer:Read() then return false end
    local record,reason=transfer:Claim(game.PlaceId,tostring(game.JobId))
    if not record then log("INFO",reason .. "; beta remains stopped"); return false end
    local token=runToken
    local function settingsMatch()
        local sources=consumableSelection()
        local targets=targetSelection()
        local skins=skinSelection()
        local expected=record.consumables or {record.source}
        if not sources or not sameOrderedNames(sources,expected) or not table.find(sources,record.source)
            or not targets or not skins
            or not sameNameSet(targets,record.targets or {})
            or not sameNameSet(skins,record.skins or {}) then
            return false
        end
        return runToken==token and not running and not pending and not interactionBusy
            and callbackInFlight==0 and skillInFlight==0 and hopInFlight==0 and restockInFlight==0
            and record.mode=="stand" and config:Get("StandFarmAutoRestock")==true
            and not config:Get("StayInPrivateServer")
            and not config:Get("FarmEnabled") and not config:Get("AutoPrestige")
            and not config:Get("QuestFarmEnabled") and not config:Get("NPCFarmEnabled")
            and (record.source~="Lucky Arrow" or config:Get("StandFarmUseLuckyArrow")==true)
            and sameNameSet(targets, record.targets or {})
            and sameNameSet(skins, record.skins or {})
            and (tonumber(config:Get("StandFarmPityLimit")) or 0)==record.pityLimit
            and (tonumber(config:Get("StandFarmMaxHops")) or 3)==record.maxHops
    end
    if not settingsMatch() then log("WARN","Arrival transfer settings changed; beta remains stopped"); return false end
    recovering=true
    log("INFO","Owned transfer claimed once; waiting for player state before optional resume")
    task.spawn(function()
        local resumed=false
        local failureReason=nil
        local ok,err=pcall(function()
            local deadline=os.clock()+30
            while settingsMatch() and os.clock()<deadline and os.time()<record.expires do
                local char=getCharacter()
                if char and char:FindFirstChild("HumanoidRootPart") and char:FindFirstChild("RemoteFunction")
                    and player:FindFirstChildOfClass("Backpack") and not dialogueGui() and not itemFarmBusy()
                    and readStand()==record.stand and readPity()==record.pity then
                    claimedResume=record
                    local started,startReason=self:Start(record)
                    claimedResume=nil
                    if started then
                        resumed=true
                    else
                        failureReason=startReason
                        if config:Get("StandFarmEnabled")==true then
                            log("WARN","Transfer resume held: "..tostring(startReason).."; falling back to persistent Stand Farm intent")
                        end
                    end
                    return
                end
                task.wait(0.2)
            end
            failureReason="Arrival state/transfer requirements were not confirmed before timeout"
        end)
        recovering=false
        claimedResume=nil
        if not ok then failureReason="Arrival recovery error: "..tostring(err) end
        if not resumed and runToken==token and config:Get("StandFarmEnabled")==true
            and not running and not awaitingTransfer then
            log("WARN","[SessionResume] Owned transfer did not resume ("..tostring(failureReason).."); persistent Stand Farm intent remains ON")
            queueResume(1)
        end
    end)
    return true
end

-- No second toggle: restore the existing Stand Farm switch after a regular
-- hop, kick/rejoin, or a loader restart if the saved choice is still ON.
-- Only Start() is allowed to consume items; its normal skin/stand/ownership
-- checks are NOT bypassed. This method is called once by the loader.
function StandFarm:ResumeSavedSession()
    if not config or config:Get("StandFarmEnabled") ~= true
        or running or recovering or awaitingTransfer then return false end
    local token=runToken
    recovering=true
    log("INFO","[SessionResume] Stand Farm intent is ON; guarded startup/retry supervisor active")
    task.spawn(function()
        local nextStatusAt=os.clock()+30
        local lastWaitReason=nil
        local started=false
        while runToken==token and config:Get("StandFarmEnabled")==true
            and not running and not awaitingTransfer do
            local conflict=standConflict()

            if conflict then
                lastWaitReason=conflict
            elseif pending or interactionBusy or callbackInFlight>0 or skillInFlight>0
                or restockInFlight>0 or hopInFlight>0 or itemFarmBusy() or dialogueGui() then
                lastWaitReason="an item/dialogue/movement action is still finishing"
            else
                local char=getCharacter()
                local pity=readPity()
                local stand=readStand()
                local backpack=player:FindFirstChildOfClass("Backpack")
                if char and char:FindFirstChild("HumanoidRootPart")
                    and char:FindFirstChild("RemoteFunction") and backpack
                    and stand and pity~=nil then
                    local limit=tonumber(config:Get("StandFarmPityLimit")) or 0
                    if limit>0 and pity>=limit then
                        config:Set("StandFarmEnabled",false)
                        stoppedOn=("Pity requirement reached before resume: %d/%d"):format(pity,limit)
                        log("INFO",stoppedOn.."; toggle OFF")
                        break
                    end
                    local callOk,ok,reason=pcall(function() return self:Start() end)
                    if callOk and ok then
                        started=true
                        log("INFO","[SessionResume] Stand Farm resumed; pity="
                            ..tostring(readPity()).." stand="..tostring(readStand()))
                        break
                    end
                    if not callOk then reason=ok end
                    if config:Get("StandFarmEnabled")~=true then
                        -- Start turned the toggle OFF only for a confirmed
                        -- valuable/shiny protection, selected target, or pity completion.
                        break
                    end
                    lastWaitReason="Start retry: "..tostring(reason)
                else
                    lastWaitReason="waiting for Character, Stand, pity, Backpack or RemoteFunction replication"
                end
            end

            if os.clock()>=nextStatusAt then
                nextStatusAt=os.clock()+30
                log("WARN","[SessionResume] Stand Farm remains ON while "..tostring(lastWaitReason or "waiting for safe startup"))
            end
            task.wait(conflict and 1 or 0.75)
        end
        recovering=false
        if not started and runToken==token and config:Get("StandFarmEnabled")==true
            and not running and not awaitingTransfer then
            queueResume(1)
        end
    end)
    return true
end

function StandFarm:ResetStatistics()
    if running or pending or interactionBusy or hopInFlight>0 or restockInFlight>0 or recovering or awaitingTransfer then
        return false,"Stop and resolve pending actions before resetting statistics"
    end
    metrics,metricClock,rolls=newMetrics(),nil,0
    return true
end

function StandFarm:Pause(reason)
    local keepIntent=config and config:Get("StandFarmEnabled")==true
    if not keepIntent then
        return self:Stop()
    end
    runToken=runToken+1
    running=false
    hopFailureRestartPending=false
    freezeMetrics()
    cleanupDialogue(true)
    if combatFarm and type(combatFarm.IsRunning)=="function" then
        local combatRunning,combatMode=combatFarm:IsRunning()
        if combatRunning and combatMode=="StandFarm" then
            pcall(function() combatFarm:Stop() end)
        end
        if type(combatFarm.ReleaseStandFarmItemPause)=="function" then
            pcall(function() combatFarm:ReleaseStandFarmItemPause() end)
        end
    end
    config:Set("StandFarmEnabled",true)
    stoppedOn="Paused while "..tostring(reason or "another user-selected feature").." is active"
    status=stoppedOn
    log("INFO",stoppedOn.."; saved toggle remains ON and will resume when safe")
    queueResume(1)
    return true
end

function StandFarm:Stop()
    runToken = runToken + 1
    running = false
    hopFailureRestartPending = false
    freezeMetrics()
    clearTransfer()
    claimedResume=nil
    cleanupDialogue(true)
    if config then config:Set("StandFarmEnabled", false); config:Set("StandFarmRestockPendingItem", "") end
    if combatFarm and type(combatFarm.IsRunning)=="function" then
        local combatRunning, combatMode = combatFarm:IsRunning()
        if combatRunning and combatMode=="StandFarm" then
            pcall(function() combatFarm:Stop() end)
        end
        if type(combatFarm.ReleaseStandFarmItemPause)=="function" then
            pcall(function() combatFarm:ReleaseStandFarmItemPause() end)
        end
    end
    stoppedOn = "Stopped by user"
    log("INFO", "Stand Farm stopped by user")
    return true
end

function StandFarm:IsRunning()
    return running
end

function StandFarm:HasPendingWork()
    clearConfirmedPending()
    if manualStorageCheckpoint and not manualStorageBusy and not running and getCharacter()
        and readStand()=="None" and not dialogueGui() then
        manualStorageCheckpoint=nil
        manualStorageLastVerified=nil
        log("INFO","[StandFarm] Cleared obsolete protection after equipped Stand became empty")
    end
    return running or pending~=nil or interactionBusy or callbackInFlight>0 or skillInFlight>0
        or restockInFlight>0 or hopInFlight>0 or recovering or awaitingTransfer
        or manualStorageBusy or manualStorageCheckpoint~=nil
        or (respawnFrom~=nil and player.Character==respawnFrom)
end

function StandFarm:GetStatus()
    local counters=metricSnapshot()
    counters.hops=chain.hops
    counters.pity_delta=readPity() and counters.startPity and readPity()-counters.startPity or nil
    local limit=tonumber(config and config:Get("StandFarmPityLimit")) or 0
    counters.pity_remaining=limit>0 and readPity() and math.max(0,limit-readPity()) or nil
    counters.rolls_per_hour=(counters.elapsed or 0)>0 and (counters.rolls or 0)*3600/counters.elapsed or 0
    local phase=running and (pending and "WAITING_RESULT" or restockInFlight>0 and "RESTOCKING" or "RUNNING")
        or awaitingTransfer and "TRANSFERRING" or recovering and "RECOVERING"
        or manualStorageCheckpoint and "PROTECTED" or stoppedOn and "STOPPED" or "IDLE"
    return { running = running, phase=phase, message = status,
        rolls = rolls, pity = readPity(), stand = readStand(), stop_reason = stoppedOn,
        mode = activeMode, consumable = activeConsumable, restocking_item = restockingItem,
        hopping = hopInFlight > 0,
        metrics=counters,recovering=recovering,awaiting_transfer=awaitingTransfer,
        consumables = copyNames(activeConsumables),
        keep_valuable_skin = config and config:Get("StandFarmKeepValuableSkin") == true,
        auto_requiem = config and config:Get("StandFarmAutoRequiem") == true,
        auto_mih = config and config:Get("StandFarmAutoMIH") == true,
        pending_item = pending and pending.name or nil,
        manual_storage_required = manualStorageCheckpoint ~= nil,
        manual_storage_stand = manualStorageCheckpoint and manualStorageCheckpoint.stand or nil,
        manual_storage_skin = manualStorageCheckpoint and manualStorageCheckpoint.skin or nil,
        manual_storage_busy = manualStorageBusy,
        manual_storage_last_verified = manualStorageLastVerified }
end

function StandFarm:Destroy()
    skinRevision=skinRevision+1;skinRequests={}
    runToken = runToken + 1
    running = false
    hopFailureRestartPending = false
    freezeMetrics()

    -- Mandatory CleanHop releases the old runtime only after TeleportState.InProgress.
    -- Preserve only a fresh, exact StandTransfer issued by this same server for
    -- the destination selected by ServerHop; otherwise clear stale transfer state.
    local ownedRecord=nil
    if transfer and type(transfer.Read)=="function" then
        local ok,record=pcall(function() return transfer:Read() end)
        if ok and type(record)=="table"
            and record.mode=="stand"
            and record.place==game.PlaceId
            and record.origin==tostring(game.JobId)
            and record.destination~=tostring(game.JobId)
            and type(record.expires)=="number"
            and record.expires>os.time()
            and type(record.source)=="string"
            and type(record.restockItem or record.source)=="string" then
            ownedRecord=record
        end
    end

    if ownedRecord then
        awaitingTransfer=true
        if config then
            config:Set("StandFarmEnabled",true)
            config:Set("StandFarmRestockPendingItem",ownedRecord.restockItem or ownedRecord.source)
        end
        log("INFO","[CleanHop] Preserving verified StandTransfer for destination "..tostring(ownedRecord.destination))
    else
        clearTransfer()
    end
    claimedResume=nil
    cleanupDialogue(true)
end

return StandFarm
