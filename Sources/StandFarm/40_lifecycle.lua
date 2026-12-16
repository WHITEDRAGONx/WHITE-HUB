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
    storagePendingToken=nil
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
    return false, "[SafetyReview] Automated Stand Farm is held; use manual in-game Stand interaction"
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
            if storagePendingToken==token then
                stoppedOn="Storage interrupted; check the slot and equipped Stand before restarting"
                config:Set("StandFarmEnabled",false)
                log("ERROR",stoppedOn.." | "..tostring(err):sub(1,200))
                return
            end
            stoppedOn = "Stand Farm runtime failed; automatic retry pending"
            config:Set("StandFarmEnabled", true)
            log("ERROR", "Stand Farm runtime failed: " .. tostring(err):sub(1, 240) .. "; saved toggle remains ON")
            queueResume(5)
        end
    end)
    return true, "Stand Farm started"
end

function StandFarm:ConfirmManualStorage(slotLabel)
    return false, "[SafetyReview] Automated storage verification/clicking is disabled; store through the in-game Stands menu"
    return false, "[SafetyReview] Automated storage verification/clicking is disabled; store through the in-game Stands menu"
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


-- Resolve the rendered HUD by its labels. The list and the "Currently Selected"
-- panel both say SLOT n. Only a list entry has a colon followed by contents.
do
local function trimLabel(value)
    return (tostring(value or ""):gsub("%s+"," "):match("^%s*(.-)%s*$"))
end

local function labelOf(object)
    if not (object:IsA("TextLabel") or object:IsA("TextButton")) then return "" end
    return trimLabel(object.ContentText or object.Text)
end

local function rendered(object,hud)
    return object:IsA("GuiObject") and visible(object,hud)
        and object.AbsoluteSize.X>0 and object.AbsoluteSize.Y>0
end

local function liveHUD()
    local gui=player and player:FindFirstChild("PlayerGui")
    local hud
    if gui then
        for _,child in ipairs(gui:GetChildren()) do
            if child.Name=="HUD" and child:IsA("ScreenGui") and child.Enabled then
                if hud then return nil,gui end
                hud=child
            end
        end
    end
    return hud,gui
end

-- Build one small view per navigation step. Never flatten the HUD/PlayerGui
-- or descend into hidden lists. A large visible HUD yields between batches;
-- the final, panel-only check must fit in one turn before the Equip click.
local function storageView(ctx,hud,root)
    local view={hud=hud,root=root,labels={},buttons={},text={}}
    ctx.last=view
    local broad=root==hud
    local queue={root}
    local cursor,visited=1,0
    while cursor<=#queue do
        local parent=queue[cursor]
        cursor=cursor+1
        for _,node in ipairs(parent:GetChildren()) do
            visited=visited+1
            if visited>(broad and 4096 or 384) then return nil,"UI inspection limit reached" end
            if broad and visited%64==0 then
                task.wait()
                if not active(ctx.token) or liveHUD()~=hud then return nil,"HUD or task changed" end
            end
            local gui=node:IsA("GuiObject")
            local shown=not gui or node.Visible
            if shown and (gui or node:IsA("Folder")) then queue[#queue+1]=node end
            if gui then
                local text=labelOf(node)
                local sized=shown and node.AbsoluteSize.X>0 and node.AbsoluteSize.Y>0
                -- The hamburger caption is only displayed on hover.
                if text~="" and (sized or text:lower()=="main menu") then
                    view.labels[#view.labels+1]=node
                    view.text[node]=text
                end
                if sized and node:IsA("GuiButton") then view.buttons[#view.buttons+1]=node end
            end
        end
    end
    return view
end

-- Reuse the last inspection. Each WARN creates a traceback in RuntimeLog.
local function dumpStorageUI(ctx,reason)
    local view=ctx.last
    local details={}
    if view then
        for _,node in ipairs(view.labels) do
            local value=view.text[node]:lower()
            if value=="main menu" or value=="stands" or value=="equip stand"
                or value:match("^slot ") or value:match("^equipped") or value:match("^currently selected") then
                details[#details+1]=("%s [%s, visible=%s] %s"):format(
                    node:GetFullName():sub(1,128),node.ClassName,tostring(node.Visible),view.text[node]:sub(1,70))
                if #details>=7 then break end
            end
        end
        if #details==0 then
            for i=1,math.min(4,#view.buttons) do
                local b=view.buttons[i]
                details[i]=b:GetFullName():sub(1,128).." ["..b.ClassName.."]"
            end
        end
    end
    log("WARN",("[StoreUI] %s | %s | %s"):format(ctx.phase,tostring(reason):sub(1,200),table.concat(details," | ")))
end

local function overlaps(a,b)
    local p,s,q,t=a.AbsolutePosition,a.AbsoluteSize,b.AbsolutePosition,b.AbsoluteSize
    return p.X<q.X+t.X and q.X<p.X+s.X and p.Y<q.Y+t.Y and q.Y<p.Y+s.Y
end

-- A label may be inside a button, or next to a transparent button in its
-- own row. Never substitute an arbitrary Frame or an entire list for a button.
local function controlFor(label,view,tooltip)
    local hud=view.hud
    local node=label
    while node and node~=hud do
        if node:IsA("GuiButton") then
            if rendered(node,hud) then return node,node end
            return nil
        end
        node=node.Parent
    end
    node=label
    while node and node~=hud do
        local match,buttons=nil,0
        for _,child in ipairs(view.buttons) do
            if child:IsDescendantOf(node) then
                buttons=buttons+1
                if tooltip or overlaps(child,label) then
                    if match then return nil end
                    match=child
                end
            end
        end
        if match then
            -- A list can have sibling overlays for multiple rows. In that
            -- case only the individual label is evidence about its contents.
            if buttons>1 then return match end
            return match,node
        end
        if tooltip and node~=label then return nil end
        node=node.Parent
    end
end

local function menuControl(view,tab)
    local found,character,styles
    for _,node in ipairs(view.labels) do
        local label=view.text[node]:lower()
        local shown=node.Visible
        if shown and label=="character" then character=true end
        if shown and label=="fighting styles" then styles=true end
        -- MAIN MENU is a hover caption on the hamburger. It can be hidden,
        -- but the actual button must be visible and unique inside its group.
        local button
        if tab then
            if shown and label=="stands" then button=controlFor(node,view) end
        elseif label=="main menu" then
            button=controlFor(node,view,true)
        end
        if button then
            if found and found~=button then return nil,"ambiguous menu controls" end
            found=button
        end
    end
    if not tab and not found then
        for _,node in ipairs(view.buttons) do
            if node.Name=="Menu" and not view.text[node] then
                if found then return nil,"ambiguous menu controls" end
                found=node
            end
        end
    end
    if tab and not (character and styles) then return nil,"main menu not rendered" end
    return found,found and "ready" or (tab and "Stands tab missing" or "MAIN MENU button missing")
end

local function clickStorage(token,button,hud,action,nativeControl)
    local current,gui=liveHUD()
    local reason
    if not active(token) then reason="farm stopped"
    elseif hud~=current then reason="HUD replaced"
    elseif not button or not rendered(button,hud) then reason="not rendered"
    elseif not button:IsA("GuiButton") then reason="not a button"
    elseif not button.Interactable then reason="Interactable=false"
    elseif not nativeControl and not button.Active then reason="Active=false"
    elseif dialogueGui() then reason="dialogue open" end
    if reason then
        log("WARN","[StoreUI] "..action.." unavailable: "..reason)
        return false
    end
    -- Native image buttons can listen for pointer input independently of Activated.
    -- Never change their properties or click through an overlay.
    if nativeControl then
        log("INFO","[StoreUI] "..action.." pointer input Active="..tostring(button.Active))
    end
    local p,s=button.AbsolutePosition,button.AbsoluteSize
    -- PlayerGui hit testing uses GUI coordinates. Mouse input uses screen pixels.
    local service=game:GetService("GuiService")
    local inset=service and service:GetGuiInset()
    local x,y=math.floor(p.X+s.X/2),math.floor(p.Y+s.Y/2)
    local blocker="no hit"
    for _,hit in ipairs(gui:GetGuiObjectsAtPosition(x,y)) do
        if hit==button then
            log("INFO","[StoreUI] "..action.." -> "..button:GetFullName().." ("..button.ClassName..")")
            local sx,sy=x+(inset and inset.X or 0),y+(inset and inset.Y or 0)
            local ok,err=pcall(function()
                if service then
                    VirtualInputManager:SendMouseMoveEvent(sx,sy,game)
                end
                VirtualInputManager:SendMouseButtonEvent(sx,sy,0,true,game,0)
                VirtualInputManager:SendMouseButtonEvent(sx,sy,0,false,game,0)
            end)
            if not ok then log("WARN","[StoreUI] "..action.." input failed: "..tostring(err)) end
            return ok
        end
        if hit:IsA("GuiButton") or (hit.Active and not hit:IsDescendantOf(button)) then
            blocker=hit.Name
            break
        end
    end
    log("WARN","[StoreUI] "..action.." blocked: "..blocker)
    return false
end

local function readSelection(anchor,view)
    local hud=view.hud
    local caption=view.text[anchor]:lower()
    local function parse(value)
        if value=="equipped" then return 0 end
        return tonumber(value:match("^slot%s+([123])$"))
    end
    local suffix=caption:match("^currently selected%s*:%s*(.+)$")
    if suffix then return parse(suffix) end
    local node=anchor
    while node and node~=hud do
        local selected
        for _,child in ipairs(view.labels) do
            if child.Visible and child:IsDescendantOf(node) then
                local text=view.text[child]:lower()
                -- A missing selection label must never fall through to the list.
                if text:match("^slot%s+%d+%s*:") or text:match("^equipped%s*:") then return nil end
                local value=parse(text)
                if value then
                    if selected and selected~=value then return nil end
                    selected=value
                end
            end
        end
        if selected then return selected end
        node=node.Parent
    end
end

local function rowContents(label,scope,view)
    local value=trimLabel(view.text[label]:match("^[^:]+:(.*)$"))
    -- Some rows have a separate value or a second line for the base Stand.
    -- Only use text in the same control, never the text of its list parent.
    if scope then
        local extra
        for _,node in ipairs(view.labels) do
            if node~=label and node.Visible and node:IsDescendantOf(scope) and overlaps(node,scope) then
                local text=view.text[node]
                if text~=view.text[label] then
                    if extra and extra~=text then return nil end
                    extra=text
                end
            end
        end
        if extra then
            if value=="" then value=extra
            elseif extra:match("^%b()$") then value=value.." "..extra
            else return nil end
        end
    end
    if value~="" then return value end
end

local function readStoragePage(view)
    local hud=view.hud
    local rows,selection,caption,equip={},nil,nil,nil
    for _,node in ipairs(view.labels) do
        local text=view.text[node]:lower()
        if node.Visible then
            local index=tonumber(text:match("^slot%s+([123])%s*:"))
            if text:match("^equipped%s*:") then index=0 end
            if index then
                local button,scope=controlFor(node,view)
                local value=rowContents(node,scope,view)
                local old=rows[index]
                if not value or (old and (old.button~=button or old.value~=value)) then
                    return nil,"ambiguous or incomplete row "..index,true
                end
                rows[index]={button=button,value=value,label=node}
            elseif text=="currently selected" or text:match("^currently selected%s*:") then
                local value=readSelection(node,view)
                if not value or (selection and selection~=value) then return nil,"ambiguous selection",true end
                selection,caption=value,node
            elseif text=="equip stand" or text=="equip selected stand" then
                local button=controlFor(node,view)
                if not button or (equip and equip~=button) then return nil,"ambiguous Equip Stand",true end
                equip=button
            end
        end
    end
    if not rows[0] or not equip or not selection then
        return nil,"missing EQUIPPED, Currently Selected or Equip Stand",equip or caption or rows[0]
    end
    if not (rows[1] or rows[2] or rows[3]) then return nil,"no numbered SLOT n: rows",true end
    local panel=rows[0].label.Parent
    while panel and panel~=hud and not equip:IsDescendantOf(panel) do panel=panel.Parent end
    if not panel or panel==hud or not caption:IsDescendantOf(panel) then
        return nil,"Stands controls are in different panels",true
    end
    local used={[equip]=true}
    for _,row in pairs(rows) do
        if not row.label:IsDescendantOf(panel) or (row.button and used[row.button]) then
            return nil,"slot row outside Stands panel or sharing another control",true
        end
        if row.button then used[row.button]=true end
    end
    return {rows=rows,selection=selection,equip=equip,hud=hud,panel=panel}
end

local function nativePage(hud)
    local main=hud:FindFirstChild("Main")
    local frames=main and main:FindFirstChild("Frames")
    local stands=frames and frames:FindFirstChild("Stands")
    return stands and stands:IsA("GuiObject") and stands or nil
end

-- Native HUD uses image buttons. Only the selected value and the owned
-- rows carry text. Do not infer a row from the purchase or selection panel.
local function unique(parent,name)
    local found
    for _,node in ipairs(parent:GetChildren()) do
        if node.Name==name then
            if found then return nil end
            found=node
        end
    end
    return found
end

local function readNative(ctx,hud,panel)
    local list=unique(panel,"ScrollingFrame")
    local selected=unique(panel,"Currently_Selected")
    local equip=unique(panel,"Equip")
    local value=selected and unique(selected,"TextLabel")
    if not list or not visible(list,hud) then return nil,"ScrollingFrame missing, duplicated or hidden" end
    -- Inspect the owned rows even if selection-dependent controls are still
    -- hidden. Only the final, fresh read may authorize an Equip click.
    local index,waiting
    if not value or not value:IsA("TextLabel") then
        return nil,"Currently_Selected.TextLabel missing or ambiguous"
    elseif not rendered(value,hud) then
        waiting="Currently_Selected.TextLabel hidden"
    else
        local label=labelOf(value):lower()
        index=label=="equipped" and 0 or tonumber(label:match("^slot%s*([123])$"))
        if not index then return nil,"Unconfirmed selection: "..label:sub(1,40) end
    end
    if not equip or not equip:IsA("GuiButton") then
        return nil,"Equip button missing or ambiguous"
    elseif not rendered(equip,hud) or not equip.Interactable then
        waiting=waiting or (not rendered(equip,hud) and "Equip hidden" or "Equip Interactable=false")
        equip=nil
    end
    local rows={}
    for i=0,3 do
        local key=i==0 and "Equipped" or "Slot"..i
        local button=unique(list,key)
        local text=button and unique(button,"TextLabel")
        if not button or not button:IsA("GuiButton") or not rendered(button,hud)
            or not text or not text:IsA("TextLabel") or not rendered(text,hud) then
            return nil,"Missing or ambiguous ScrollingFrame."..key..".TextLabel"
        end
        local raw=labelOf(text)
        local prefix=i==0 and "^equipped%s*:%s*" or "^slot%s*"..i.."%s*:%s*"
        local _,last=raw:lower():find(prefix)
        if not last or last>=#raw then return nil,"Incomplete "..key.." label: "..raw:sub(1,70) end
        rows[i]={button=button,label=text,value=raw:sub(last+1)}
    end
    return {rows=rows,selection=index,equip=equip,hud=hud,panel=panel,native=true,waiting=waiting}
end

local function nativeLayout(panel)
    return panel:FindFirstChild("Currently_Selected") or panel:FindFirstChild("Equip")
end

local function refreshPage(ctx,page)
    local hud=liveHUD()
    if hud~=page.hud or not visible(page.panel,hud) then return nil,"Stands panel changed" end
    if page.native or nativeLayout(page.panel) then
        if nativePage(hud)~=page.panel then return nil,"Native panel replaced" end
        return readNative(ctx,hud,page.panel)
    end
    local view,why=storageView(ctx,hud,page.panel)
    if not view then return nil,why end
    return readStoragePage(view)
end

local function waitForManualPage(ctx,hud)
    -- A known, hidden panel can be watched by reference even if the
    -- hamburger has no trustworthy label. Do not guess a click target.
    local modules=_G.WhiteHubModules
    local ui=modules and modules.UI
    local message="Open YBA Menu > Stands within 20s. Do not press Equip Stand."
    ctx.phase="waiting for Stands"
    log("INFO","[StoreUI] "..message)
    if ui and type(ui.ShowPopup)=="function" then pcall(ui.ShowPopup,ui,message,3) end
    local deadline=os.clock()+20
    while active(ctx.token) and os.clock()<deadline and liveHUD()==hud do
        local panel=nativePage(hud)
        if panel and visible(panel,hud) then
            local page=refreshPage(ctx,{hud=hud,panel=panel})
            if page then return page end
            if not waitActive(ctx.token,0.4) then break end
            return refreshPage(ctx,{hud=hud,panel=panel})
        end
        task.wait(0.25)
    end
    return nil,"Stands panel did not open"
end

local function openStoragePage(ctx)
    local token=ctx.token
    local modules=_G.WhiteHubModules
    local ui=modules and modules.UI
    if ui and type(ui.MinimizeForStorage)=="function" and ui:MinimizeForStorage() then
        log("INFO","[StoreUI] Minimizing WHITE HUB before YBA menu")
        if not waitActive(token,0.25) then return nil,"Stopped" end
    end
    local opened,entered=false,false
    local reason="No unique active HUD"
    local pauses={0,0.15,0.35,0.5,0.75,1,1.25}
    for attempt,delay in ipairs(pauses) do
        if delay>0 and not waitActive(token,delay) then return nil,"Stopped" end
        if not active(token) then return nil,"Stopped" end
        local hud=liveHUD()
        if hud then
            local known=nativePage(hud)
            local shown=known and visible(known,hud)
            local owned=known and known:FindFirstChild("ScrollingFrame")
            if owned and not visible(owned,hud) then shown=false end
            local main=hud:FindFirstChild("Main")
            local tab=main and unique(main,"ToggleStands")
            local menu=main and unique(main,"ToggleHUD")
            if known and nativeLayout(known) then
                if shown then
                    local page,why=readNative(ctx,hud,known)
                    if page then return page end
                    reason=why
                elseif not entered and tab and rendered(tab,hud) then
                    ctx.phase="opening ToggleStands"
                    -- A sliding panel can briefly cover the tab. Recheck on the
                    -- next bounded pass only if no input was sent.
                    entered=clickStorage(token,tab,hud,"ToggleStands")
                elseif not entered and not opened then
                    ctx.phase="opening ToggleHUD"
                    if not menu or not clickStorage(token,menu,hud,"ToggleHUD") then return waitForManualPage(ctx,hud) end
                    opened=true
                end
            else
                -- With a known panel we can wait on its visibility in O(1).
                if not (entered and known and not shown) then
                    local view,issue=storageView(ctx,hud,shown and known or hud)
                    if not view then return nil,issue end
                    local page,why,partial=readStoragePage(view)
                    if page then return page end
                    reason=why
                    if not entered and not partial and not shown then
                        local tab,tabReason=menuControl(view,true)
                        if tab then
                            ctx.phase="opening Stands"
                            if not clickStorage(token,tab,hud,"Stands") then
                                if known then return waitForManualPage(ctx,hud) end
                                return nil,"Stands tab obstructed"
                            end
                            entered=true
                        elseif not opened and tabReason=="main menu not rendered" then
                            local menu,menuReason=menuControl(view,false)
                            if not menu then
                                if known then return waitForManualPage(ctx,hud) end
                                return nil,menuReason..". Open Stands manually before KEEP + STORE"
                            end
                            ctx.phase="opening MAIN MENU"
                            if not clickStorage(token,menu,hud,"MAIN MENU") then
                                if known then return waitForManualPage(ctx,hud) end
                                return nil,"MAIN MENU obstructed"
                            end
                            opened=true
                        else reason=tabReason end
                    elseif not entered and attempt>=2 then
                        return nil,reason
                    end
                end
            end
        elseif attempt>=2 then return nil,reason end
    end
    local hud=liveHUD()
    local panel=hud and nativePage(hud)
    if panel and (not visible(panel,hud) or reason:find("ScrollingFrame",1,true)) then return waitForManualPage(ctx,hud) end
    return nil,reason
end

-- Use the same canonical Stand spellings as the target picker. "None" from
-- ReturnStandSkin also describes a plain Stand, e.g. SLOT 1: Cream.
local standByLabel={}
for _,name in ipairs({
        "Star Platinum", "The World", "Crazy Diamond", "Killer Queen",
        "Gold Experience", "King Crimson", "Silver Chariot", "Whitesnake",
        "Stone Free", "The Hand", "Hierophant Green", "Magician's Red",
        "Purple Haze", "White Album", "Aerosmith", "Six Pistols", "Cream",
        "Mr. President", "Scary Monsters", "The World Alternate Universe",
        "D4C", "Tusk ACT 1", "Soft & Wet", "Sticky Fingers", "Anubis",
        "Hermit Purple", "Beach Boy", "Red Hot Chili Pepper",
        "Gold Experience Requiem", "Chariot Requiem", "C-Moon", "Made in Heaven",
        "Tusk ACT 2", "Tusk ACT 3", "Tusk ACT 4", "D4C: Love Train",
        "Killer Queen: Bites the Dust", "King Crimson Requiem",
        "Crazy Diamond Requiem", "Star Platinum: The World",
        "The World Over Heaven", "Diver Down", "Shadow The World",
        "Weather Report", "Soft & Wet: Go Beyond", "Chili Pepper (Alternate Universe)",
}) do standByLabel[name:lower()]=name end

local function sameLabel(a,b)
    return trimLabel(a):lower()==trimLabel(b):lower()
end

local function emptyLabel(value)
    return sameLabel(value,"Empty") or sameLabel(value,"None")
end

local function showsResult(value,stand,skin)
    if skin=="None" then return sameLabel(value,stand) end
    local suffix="("..stand..")"
    if not sameLabel(value:sub(-#suffix),suffix) then return false end
    local name=trimLabel(value:sub(1,-#suffix-1))
    return sameLabel(name,skin) or (catalog and type(catalog.SkinMatches)=="function"
        and catalog:SkinMatches(name,skin,stand)==true)
end

local function classifyRow(index,row,skin,result)
    local slot={index=index,slot="Slot"..index,display="Slot "..index,skin=skin,text=row.value}
    if emptyLabel(row.value) then
        if skin~="None" then return nil,"empty marker conflicts with slot skin" end
        slot.empty=true
        return slot
    end
    slot.occupied=true
    if skin=="None" then
        slot.stand=standByLabel[row.value:lower()]
        if not slot.stand then return nil,"unrecognized plain Stand or incomplete skin read" end
        slot.tier="No skin"
        slot.nonvaluable=true
    else
        local stand=row.value:match("(%b())$")
        if not stand then return nil,"missing base Stand on skinned row" end
        slot.stand=stand:sub(2,-2)
        if not showsResult(row.value,slot.stand,skin) then return nil,"row and slot skin disagree" end
        local info=catalog and catalog:GetSkinInfo(skin,slot.stand)
        local points=info and tonumber(info.totalPoints)
        slot.points=points
        slot.tier=info and info.tier
        slot.nonvaluable=info~=nil and not info.variant and points~=nil and points<925
            and sameLabel(info.stand,slot.stand) and valuableSkinClass(skin,slot.stand)==false
            and config:Get("StandFarmKeepAnyShiny")~=true
        if slot.nonvaluable then slot.stand=info.stand end
    end
    slot.swapProtected = containsName(activeTargets,slot.stand)
        or selectedSkinMatches(skin,slot.stand)
        or (skin==result.skin and (skin~="None" or sameLabel(slot.stand,result.stand)))
    if slot.swapProtected then
        slot.nonvaluable=false
    end
    return slot
end

local function sameRows(before,after)
    if not after or before.hud~=after.hud then return false end
    for i=0,3 do
        local a,b=before.rows[i],after.rows[i]
        if (a and a.value)~=(b and b.value) then return false end
    end
    return true
end

local function chooseSlot(token,char,page,result,approval)
    local empty,plain,ranked,unknown
    local swapOptions={}
    local approvedCandidate
    for index=1,3 do
        local row=page.rows[index]
        if row and not sameLabel(row.value,"Locked") then
            local skin,why=getSkinAt(char,"Slot"..index,token)
            if not active(token) or getCharacter()~=char or readStand()~=result.stand then
                return nil,"Character/Stand changed while checking slots"
            end
            local slot
            if skin then slot,why=classifyRow(index,row,skin,result) end
            if not slot or not row.button then
                unknown="Slot "..index..": "..tostring(why or "no unique button")
            elseif slot.empty then
                empty=empty or slot
            elseif slot.occupied then
                -- Never offer a configured Stand/skin target or the same result
                -- that is being stored as a destructive swap candidate.
                if slot.swapProtected then
                    -- Preserve explicit user protection even after manual selection.
                -- Only offer occupied slots whose current skin can be valued
                -- from the catalog. Unknown/unranked entries are never exposed
                -- as destructive swap targets.
                elseif skin~="None" and (slot.points==nil or slot.tier==nil) then
                    unknown="Slot "..index..": skin value is not verified in the catalog"
                else
                    table.insert(swapOptions,{
                        slot=slot.slot,display=slot.display,stand=slot.stand,skin=slot.skin,
                        text=slot.text,tier=slot.tier,points=slot.points,occupied=true,
                    })
                    if approval and approval.explicit and approval.slot==slot.slot then
                        approvedCandidate=slot
                    end
                    if slot.nonvaluable and (not approval or not approval.explicit)
                        and (not approval or approval.slot==slot.slot) then
                        if skin=="None" then plain=plain or slot
                        elseif not ranked or slot.points<ranked.points then ranked=slot end
                    end
                end
            end
        end
    end
    -- Never ask to sacrifice a Stand if a row could not be identified safely.
    if not empty and unknown then return nil,unknown end

    local chosen
    if approval and approval.explicit then
        chosen=approvedCandidate
    else
        chosen=empty or plain or ranked
    end

    if approval and (not chosen or not chosen.occupied or not approval.occupied
        or approval.slot~=chosen.slot or approval.skin~=chosen.skin
        or approval.stand~=chosen.stand or approval.text~=chosen.text
        or (approval.explicit~=true and not chosen.nonvaluable)) then
        return nil,"Approved slot changed or is no longer eligible"
    end

    if not chosen then
        if #swapOptions>0 then
            return nil,"All verified storage slots are occupied; choose which Stand to replace",swapOptions
        end
        return nil,"No empty or verified non-valuable slot"
    end
    return chosen
end

local function readyToEquip(ctx,char,result,page,chosen)
    local token=ctx.token
    if getSkin(char,token)~=result.skin or getSkinAt(char,chosen.slot,token)~=chosen.skin
        or not active(token) or getCharacter()~=char or readStand()~=result.stand then
        return nil,"Protected result or slot skin changed"
    end
    local fresh=refreshPage(ctx,page)
    if not sameRows(page,fresh) or fresh.waiting or not fresh.equip or fresh.selection~=chosen.index then
        return nil,"Slot list or Currently Selected changed before Equip Stand"
    end
    return fresh
end

-- One native click can update the labels before a loading screen replaces
-- the Character and HUD. Observe the transition, then require two consistent
-- readings on the same ready Character, including the displaced skin.
local function confirmStorage(ctx,original,chosen,result)
    local token=ctx.token
    local deadline=os.clock()+18
    local started=os.clock()
    local stableChar,stableAt,sawTransfer
    local delay=0.15
    local expected=chosen.empty and "None" or chosen.stand
    while active(token) and os.clock()<deadline do
        local char=getCharacter()
        local ready=char and char:FindFirstChild("HumanoidRootPart") and char:FindFirstChild("RemoteFunction")
            and player:FindFirstChildOfClass("Backpack") and readStand()==expected
        local page,partial
        -- Do not rescan during loading or while the old Stand is still
        -- equipped. A plain Stand requires capturing the post-click row.
        if ready or (result.skin=="None" and not sawTransfer) then
            local hud=liveHUD()
            if hud==original.hud and visible(original.panel,hud) then
                page=refreshPage(ctx,original)
                partial=not page
            elseif hud then
                local panel=nativePage(hud)
                if panel and visible(panel,hud) then
                    page=refreshPage(ctx,{hud=hud,panel=panel})
                    partial=not page
                end
            end
        end
        local row=page and page.rows[chosen.index]
        local equipped=page and page.rows[0].value
        if page then
            local equippedLabel=tostring(equipped or ""):gsub("^%s*EQUIPPED:%s*","")
            -- Some YBA HUD layouts show only the Stand name in the EQUIPPED row.
            -- The equipped skin is independently verified through ReturnStandSkin below;
            -- do not require the skin label to be duplicated in the visible row.
            local equippedOccupiedMatch=chosen.occupied and (
                showsResult(equipped,chosen.stand,chosen.skin)
                or sameLabel(equippedLabel,chosen.stand)
            )
            sawTransfer=row and showsResult(row.value,result.stand,result.skin)
                and ((chosen.empty and emptyLabel(equipped)) or equippedOccupiedMatch)
        end
        -- A plain Stand has no unique skin identifier. Its post-swap row
        -- must actually be seen. A missing page alone proves nothing.
        local evidence=not partial and (sawTransfer or (not page and result.skin~="None"))
        if ready and evidence and getSkinAt(char,chosen.slot,token)==result.skin
            and (chosen.empty or getSkin(char,token)==chosen.skin)
            and active(token) and getCharacter()==char and readStand()==expected then
            if stableChar~=char then
                stableChar,stableAt=char,os.clock()
            elseif os.clock()-stableAt>=0.5 and os.clock()-started>=2 then
                return true
            end
            task.wait(0.5)
        else
            stableChar=nil
            task.wait(delay)
            delay=math.min(delay*1.6,1.5)
        end
    end
    return false
end

local function storeResult(ctx,result,approval)
    local token=ctx.token
    local char=getCharacter()
    if not char or readStand()~=result.stand or getSkin(char,token)~=result.skin then
        return false,"Protected result changed before storage"
    end
    ctx.phase="locating menu"
    local page,why=openStoragePage(ctx)
    if not page then return false,why end
    ctx.phase="reading slots"
    if not showsResult(page.rows[0].value,result.stand,result.skin) then
        return false,"EQUIPPED row does not match the protected result"
    end
    local chosen,reason,swapOptions=chooseSlot(token,char,page,result,approval)
    if not chosen then
        if type(swapOptions)=="table" and #swapOptions>0 then
            return false,reason,swapOptions,true
        end
        return false,reason
    end
    local hud=page.hud
    local fresh=refreshPage(ctx,page)
    if not active(token) or not sameRows(page,fresh) then return false,"Slot rows changed during inspection" end
    log("INFO","[StoreUI] "..chosen.display.." = "..chosen.text.." | "..fresh.rows[chosen.index].label:GetFullName())
    if chosen.occupied and not approval then
        return false,chosen.display.." requires swap approval",chosen,true
    end

    ctx.phase="selecting "..chosen.display
    if fresh.waiting then log("INFO","[StoreUI] "..fresh.waiting.."; checking selected row") end
    if fresh.selection~=chosen.index or fresh.waiting then
        local rowButton=fresh.rows[chosen.index].button
        local list=rowButton.Parent
        if fresh.selection~=chosen.index and list and list:IsA("ScrollingFrame") and list.CanvasPosition then
            local offset=rowButton.AbsolutePosition.Y-list.AbsolutePosition.Y
            if offset<0 or offset+rowButton.AbsoluteSize.Y>list.AbsoluteSize.Y then
                local pos=list.CanvasPosition
                list.CanvasPosition=Vector2.new(pos.X,math.max(0,pos.Y+offset))
                if not waitActive(token,0.15) then return false,"Stopped" end
                fresh=refreshPage(ctx,page)
                if not sameRows(page,fresh) then return false,"Slot changed while scrolling" end
            end
        end
        if fresh.native and fresh.selection~=chosen.index then
            for _,delay in ipairs({0.1,0.2,0.4,0.8}) do
                if fresh.rows[chosen.index].button.Interactable then break end
                if not waitActive(token,delay) then return false,"Stopped" end
                fresh=refreshPage(ctx,page)
                if not sameRows(page,fresh) then return false,"Slot changed before click" end
            end
        end
        if fresh.selection~=chosen.index and not clickStorage(token,fresh.rows[chosen.index].button,hud,chosen.display,fresh.native) then
            return false,"Could not click "..chosen.display
        end
        for _,delay in ipairs({0.1,0.2,0.4,0.8,1.5}) do
            if not waitActive(token,delay) then return false,"Stopped" end
            fresh=refreshPage(ctx,page)
            if fresh and not fresh.waiting and fresh.selection==chosen.index then break end
        end
    end
    if fresh and fresh.waiting then return false,fresh.waiting.." after selecting "..chosen.display end
    if not fresh or fresh.selection~=chosen.index then return false,"Currently Selected did not confirm "..chosen.display end
    log("INFO","[StoreUI] Currently Selected confirmed: "..chosen.display)
    ctx.phase="checking selection"
    local verified,checkReason=readyToEquip(ctx,char,result,page,chosen)
    if not verified then return false,checkReason end
    storagePendingToken=token
    skinRevision=skinRevision+1
    if not clickStorage(token,verified.equip,hud,"Equip Stand / "..chosen.display,verified.native) then
        return false,"Equip Stand was not available"
    end
    ctx.phase="confirming transfer"
    if not confirmStorage(ctx,verified,chosen,result) then
        return false,"Swap unconfirmed for "..chosen.display.."; check storage manually. No retry or Rokakaka"
    end
    manualStorageCheckpoint=nil
    manualStorageLastVerified={
        stand=result.stand,skin=result.skin,slot=chosen.display,verifiedAt=os.time(),swapped=chosen.occupied==true,
    }
    if chosen.empty then
        storagePendingToken=nil
    elseif result.skin=="None" then
        chosen.checkPlainRow=function()
            local current=refreshPage(ctx,verified)
            local row=current and current.rows[chosen.index]
            return row and sameLabel(row.value,result.stand)
        end
    end
    local message=("Storage verified: %s + %s in %s; equipped=%s"):format(
        result.stand,result.skin,chosen.display,tostring(readStand()))
    log("INFO",message)
    return true,message,chosen,false
end

function StandFarm:StoreProtectedStand(token,result,authorizedSlot)
    return false, "[SafetyReview] Script-driven protected Stand storage is disabled; store through the in-game Stands menu"
    return false, "[SafetyReview] Script-driven protected Stand storage is disabled; store through the in-game Stands menu"
    if type(result)~="table" or type(result.stand)~="string" or result.stand=="" or result.stand=="None"
        or type(result.skin)~="string" or result.skin=="" then return false,"Invalid protected Stand data" end
    if not active(token) then return false,"Stand Farm stopped" end
    if manualStorageBusy or storagePendingToken==token or interactionBusy or pending or callbackInFlight>0
        or skillInFlight>0 or restockInFlight>0 or hopInFlight>0 or awaitingTransfer or dialogueGui() then
        return false,"Another Stand Farm action is unresolved"
    end
    manualStorageBusy=true
    local ctx={token=token,phase="checking protected result"}
    log("INFO","[StoreUI] "..(authorizedSlot and "Rechecking approved slot" or "KEEP + STORE started"))
    local ok,stored,message,slot,needsApproval=pcall(storeResult,ctx,result,authorizedSlot)
    manualStorageBusy=false
    if not ok then message="Storage interrupted: "..tostring(stored); stored=false end
    if not stored and not needsApproval and active(token) then
        pcall(dumpStorageUI,ctx,message)
    end
    return stored,message,slot,needsApproval==true
end
end

function StandFarm:GetResumeSupport()
    local service=game:GetService("TeleportService")
    return transfer~=nil and transfer:Available() and service~=nil and service.TeleportInitFailed~=nil
end

function StandFarm:RecoverTransfer()
    return false, "[SafetyReview] Automatic Stand Farm transfer recovery is disabled"
    return false, "[SafetyReview] Automatic Stand Farm transfer recovery is disabled"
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
    return false, "[SafetyReview] Automatic Stand Farm resume is disabled; saved settings are preserved"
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
    if not keepIntent or storagePendingToken==runToken then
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
