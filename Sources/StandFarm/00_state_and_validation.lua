-- Shared task facade; bind after dependency initialization, never override global task.
local rawTask=task
local taskScope=nil
local task=setmetatable({
    spawn=function(fn,...) if taskScope then return taskScope.spawn(fn,...) end;return rawTask.spawn(fn,...) end,
    delay=function(seconds,fn,...) if taskScope then return taskScope.delay(seconds,fn,...) end;return rawTask.delay(seconds,fn,...) end,
    defer=function(fn,...) if taskScope then return taskScope.defer(fn,...) end;return rawTask.defer(fn,...) end,
},{__index=rawTask})
-- WH-RUNTIME-20261206-STANDFARM-R2
-- WH-RUNTIME-20261206-STANDFARM-R1
-- WHITE HUB V5 - STAND FARM
-- STAND-FARM-20261201-R40-SHARED-INVENTORY-EQUIP
-- Shared Item Farm pickup + ServerHop transfer; conservative skin preservation.
-- No Inventory, Merchant, or unverified Stand-storage remote edits.
local Players = game:GetService("Players")
local VirtualInputManager = game:GetService("VirtualInputManager")
local player = Players.LocalPlayer
local StandFarm = {}

local config, inventory, logger, movement, itemFarm, webhook, combatFarm, catalog, remoteAudit
local notifiedToken
local requiemPurchaseUnavailable = false
local running, runToken = false, 0
local status = "Idle"
local rolls, stoppedOn = 0, nil
local activeMode = "stand"
local activeConsumable = "Mysterious Arrow"
local activeTargets, activeSkins = {}, {}
local activeConsumables = {"Mysterious Arrow", "Rib Cage of The Saint's Corpse"}
local restockInFlight, restockingItem = 0, nil
local serverHop, hopInFlight = nil, 0
local transfer, failureConnection, claimedResume
local hopFailureRestartPending = false
local lastHopFailureLogAt = 0
local recovering = false
local awaitingTransfer = false
local chain = {hops=0,visited={}}
local metrics, metricClock = {}, nil
local interactionBusy, pending = false, nil
local manualStorageCheckpoint, manualStorageBusy, manualStorageLastVerified = nil, false, nil
local resumeRetryQueued=nil
local stateManager,taskManager
local skinRequests={}
local skinRevision=0
local hiddenDialogues, selectedCallbacks = {}, {}
local callbackInFlight, skillInFlight = 0, 0
local preparedCharacter, respawnFrom, worthinessCharacter
local cmoonDamageAttempted, cmoonDamageRetryAt = false, 0
local cleanupDialogue, prepareCharacter

local function newMetrics()
    return {attempts=0,arrows=0,luckyArrows=0,ribs=0,rokas=0,requiems=0,greenBabies=0,rolls=0,restocks=0,elapsed=0,lastStand="",lastSkin=""}
end
local function metricSnapshot()
    local out={}
    for k,v in pairs(metrics) do out[k]=v end
    out.elapsed=(out.elapsed or 0)+(metricClock and os.clock()-metricClock or 0)
    return out
end
local function freezeMetrics()
    metrics=metricSnapshot(); metricClock=nil
end
local function clearTransfer()
    if failureConnection then pcall(function() failureConnection:Disconnect() end); failureConnection=nil end
    if transfer then transfer:Invalidate() end
end
local ALLOWED_CONSUMABLES = {
    ["Mysterious Arrow"] = true,
    ["Rib Cage of The Saint's Corpse"] = true,
    ["Lucky Arrow"] = true,
}

local REQUIEM_EVOLUTIONS = {
    ["Star Platinum"] = "Star Platinum: The World",
    ["Killer Queen"] = "Killer Queen: Bites the Dust",
    ["Gold Experience"] = "Gold Experience Requiem",
    ["Silver Chariot"] = "Chariot Requiem",
    ["King Crimson"] = "King Crimson Requiem",
}

local function consumableSelection()
    local value = config and config:Get("StandFarmConsumables")
    if value == nil then
        local legacy = config and config:Get("StandFarmConsumable")
        value = {ALLOWED_CONSUMABLES[legacy] and legacy or "Mysterious Arrow"}
    end
    if type(value) ~= "table" then
        return nil, "Invalid consumable selection; no items consumed"
    end

    local out, seen, count = {}, {}, 0
    for index, name in pairs(value) do
        count = count + 1
        if type(index) ~= "number" or index % 1 ~= 0 or index < 1 or index > #value
            or count > 3 or not ALLOWED_CONSUMABLES[name] or seen[name] then
            return nil, "Invalid consumable selection; no items consumed"
        end
        if name == "Lucky Arrow" and config:Get("StandFarmUseLuckyArrow") ~= true then
            return nil, "Lucky Arrow is selected but not authorized. Enable its authorization first."
        end
        out[#out + 1] = name
        seen[name] = true
    end
    if count ~= #value then return nil, "Invalid consumable selection; no items consumed" end
    if #out == 0 then return nil, "Select at least one Stand Farm consumable" end
    return out
end

local function copyNames(values)
    local out = {}
    for index, value in ipairs(values or {}) do out[index] = value end
    return out
end

local function sameOrderedNames(a, b)
    if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then return false end
    for index, name in ipairs(a) do
        if b[index] ~= name then return false end
    end
    return true
end

-- Official Trading Tier List v1.81 is the source of truth for Stand Farm protection.
-- Unlisted skins and unranked variants return nil; nil is NOT a valuable tier.
local function valuableSkinClass(skin, stand)
    if not catalog or type(catalog.IsValuableSkin)~="function" then return nil end
    local ok,value=pcall(catalog.IsValuableSkin,catalog,skin,stand)
    if not ok then return nil end
    return value
end

local function log(level, message)
    status = message
    if logger and type(logger.Write) == "function" then
        pcall(logger.Write, logger, level, "StandFarm", "[StandFarm] " .. message)
    else
        print("[StandFarm] " .. message)
    end
end

local function itemFarmBusy()
    return itemFarm and type(itemFarm.IsBusy)=="function" and itemFarm:IsBusy()
end

local function queueResume(delaySeconds)
    local queuedToken=runToken
    if resumeRetryQueued==queuedToken then return end
    resumeRetryQueued=queuedToken
    local function resume()
        if resumeRetryQueued==queuedToken then resumeRetryQueued=nil end
        if runToken~=queuedToken then return end
        if not config or config:Get("StandFarmEnabled")~=true or running or awaitingTransfer then return end
        if combatFarm and type(combatFarm.IsRunning)=="function" then
            local combatRunning,combatMode=combatFarm:IsRunning()
            if combatRunning and combatMode=="PlayerTarget" then
                queueResume(2) -- keep the saved ON intent; retry after the Player Target ends
                return
            end
        end
        -- A prior supervisor may still be unwinding a remote wait. Queue again
        -- instead of dropping the user's saved ON request.
        if recovering then
            queueResume(1)
            return
        end
        StandFarm:ResumeSavedSession()
    end
    local delay=math.max(0.1,tonumber(delaySeconds) or 1)
    if taskManager and type(taskManager.Delay)=="function" then taskManager:Delay("StandFarm.Resume",delay,resume)
    else task.delay(delay,resume) end
end

local function standConflict()
    if stateManager and type(stateManager.StandConflict)=="function" then return stateManager:StandConflict() end
    for _,key in ipairs({"FarmEnabled","EventItemsFarmEnabled","QuestFarmEnabled","NPCFarmEnabled","AutoPrestige"}) do
        if config and config:Get(key)==true then return key.." is active" end
    end
end
local function active(token)
    return running and runToken == token and config
        and config:Get("StandFarmEnabled") == true and not standConflict()
end

local function waitActive(token, seconds)
    local started = os.clock()
    while active(token) and os.clock() - started < seconds do
        task.wait(math.min(0.2, seconds))
    end
    return active(token)
end

local function stats()
    return player and player:FindFirstChild("PlayerStats")
end

local function readStand()
    local s = stats()
    local val = s and s:FindFirstChild("Stand")
    return val and tostring(val.Value) or nil
end

local function readPity()
    local s = stats()
    local val = s and s:FindFirstChild("PityCount")
    return val and tonumber(val.Value) or nil
end

-- Snapshot a terminal result once. HTTP never blocks consumption/cancellation,
-- and an obsolete task must not send after Stop, reload or a new run.
local function notifyCompletion(token, outcome)
    if runToken ~= token or notifiedToken == token or awaitingTransfer then return end
    local sender = webhook
    if not sender or type(sender.SendStandFarmResult) ~= "function" then return end
    local url = config and config:Get("WebhookURL")
    if type(url) ~= "string" or url == "" then return end
    notifiedToken = token
    local counters = metricSnapshot()
    local standSnapshot = outcome and outcome.stand or readStand()
    local skinSnapshot = outcome and outcome.skin or nil
    if skinSnapshot == "" then skinSnapshot = nil end
    if standSnapshot == "None" then skinSnapshot = "None" end
    if skinSnapshot == nil and standSnapshot and standSnapshot ~= "None" then
        local char = player and player.Character
        local remote = char and char:FindFirstChild("RemoteFunction")
        if remote then
            local finished, lookupOk, lookupValue = false, false, nil
            task.spawn(function()
                lookupOk, lookupValue = pcall(function()
                    return remote:InvokeServer("ReturnStandSkin", "Stand")
                end)
                finished = true
            end)
            local deadline = os.clock() + 3
            while not finished and os.clock() < deadline and runToken == token do
                task.wait(0.05)
            end
            if finished and lookupOk and type(lookupValue) == "string" and lookupValue ~= ""
                and player.Character == char and readStand() == standSnapshot then
                skinSnapshot = lookupValue
            else
                log("WARN", "Webhook skin lookup unavailable; no stale skin value was used")
            end
        end
    end
    local result = {
        kind = outcome and outcome.kind
            or (manualStorageCheckpoint and "manual_storage_required" or "stopped"),
        desired_skin = outcome and outcome.desired_skin or false,
        mode = activeMode, consumable = activeConsumable,
        stand = standSnapshot,
        skin = skinSnapshot,
        pity = readPity(), rolls = counters.rolls or rolls,
        elapsed = counters.elapsed, reason = stoppedOn or "Farm settings changed",
        pending = pending ~= nil,
        manual_storage_required = manualStorageCheckpoint ~= nil,
        manual_storage_verified = false,
        manual_storage_slot = nil,
    }
    task.spawn(function()
        if runToken ~= token then return end
        local ok = pcall(sender.SendStandFarmResult, sender, result)
        if not ok and runToken == token and logger and type(logger.Write) == "function" then
            pcall(logger.Write, logger, "WARN", "StandFarm", "Stand farm webhook failed; farm result is unchanged")
        end
    end)
end

-- Manual-storage notices are emitted only for a detected checkpoint or a
-- verification that passed both the equipped-Stand and slot-skin checks.
local function notifyStorageWebhook(kind, checkpoint, slotLabel)
    local sender = webhook
    if not sender or type(sender.SendStandFarmResult) ~= "function" then return end
    local url = config and config:Get("WebhookURL")
    if type(url) ~= "string" or url == "" or type(checkpoint) ~= "table" then return end
    local counters = metricSnapshot()
    local verified = kind == "manual_storage_verified"
    local decisionPending = kind == "stand_found_pending"
    if decisionPending then
        -- The discovery notification already contains the full result; avoid a
        -- second, redundant completion message after the in-game KEEP decision.
        notifiedToken = runToken
    end
    local result = {
        kind = kind,
        mode = "stand",
        consumable = activeConsumable,
        stand = checkpoint.stand,
        skin = checkpoint.skin,
        any_shiny = checkpoint.any_shiny == true,
        valuable = checkpoint.valuable == true,
        desired_skin = checkpoint.desired_skin == true,
        pity = readPity(),
        rolls = counters.rolls or rolls,
        elapsed = counters.elapsed,
        reason = decisionPending and (checkpoint.reason or "Protected Stand/skin found; waiting for in-game decision")
            or (verified and ("Manual transfer verified in " .. tostring(slotLabel))
            or "Valuable A-tier+ or Keep Any Shiny skin detected; manual storage is required before another roll"),
        decision_pending = decisionPending,
        manual_storage_required = not verified and not decisionPending,
        manual_storage_verified = verified,
        manual_storage_slot = slotLabel,
        pending = pending ~= nil,
    }
    task.spawn(function()
        pcall(sender.SendStandFarmResult, sender, result)
    end)
end

local function getCharacter()
    local char = player and player.Character
    if not char then return nil end
    local humanoid = char:FindFirstChildWhichIsA("Humanoid")
    if not humanoid or humanoid.Health <= 0 then return nil end
    return char, humanoid
end

local function getTool(name)
    if inventory and type(inventory.FindConsumableTool) == "function" then
        local item = inventory:FindConsumableTool(name)
        if item and item:IsA("Tool") then return item end
    end
    local char = player and player.Character
    local backpack = player and player:FindFirstChildOfClass("Backpack")
    local charTool = char and char:FindFirstChild(name)
    if charTool and charTool:IsA("Tool") then return charTool end
    local item = backpack and backpack:FindFirstChild(name)
    return item and item:IsA("Tool") and item or nil
end

-- Green Baby now uses the exact same shared, confirmed equip routine as
-- Merchant selling. The only extra steps are its single activation click and
-- the bounded dialogue driver that follows.
local function equipInteractionTool(token,name,char,humanoid)
    if not active(token) or not char or player.Character~=char or not humanoid then
        return nil,"Character is not ready for item equip"
    end
    if not inventory or type(inventory.EquipTool)~="function" then
        return nil,"Shared Inventory:EquipTool service is unavailable"
    end
    return inventory:EquipTool(name,char,2.0,function()
        return active(token) and player.Character==char
    end,false)
end

-- Use a single shared reading of the explicit Stand state.
local function summonedStandState(char)
    if inventory and type(inventory.GetStandSummonedState)=="function" then
        return inventory:GetStandSummonedState(char)
    end
    return false,false,"Shared Stand state unavailable"
end
local function desummonAfterRoll(token,standName)
    if not active(token) then return false end
    if config:Get("StandFarmAutoMIH")==true
        and (standName=="Whitesnake" or standName=="C-Moon") then
        log("INFO","[StandPickup] Auto MIH owns "..tostring(standName).."; preserving the Stand and skipping desummon")
        return true
    end
    local char=getCharacter()
    if not char or player.Character~=char or readStand()~=standName then
        log("WARN","[StandPickup] Stand/Character changed after roll; no toggle sent")
        return false
    end
    if not inventory or type(inventory.SetStandSummoned)~="function" then
        log("WARN","[StandPickup] Shared verified Stand state controller is unavailable")
        return false
    end
    local summoned,known=summonedStandState(char)
    if not known or not summoned then return true end
    -- Best effort only: do not make pickup or the next roll depend on Q.
    local changed,info=inventory:SetStandSummoned(false,char,function()
        return active(token) and player.Character==char and readStand()==standName
    end,0.6)
    if not active(token) or player.Character~=char then return false end
    if not changed then
        log("INFO","[StandPickup] Optional desummon unconfirmed; continuing: "..tostring(info))
        return false
    end
    log("INFO","[StandPickup] Stand desummoned and confirmed; PlayerStats.Stand remains "..tostring(standName))
    return true
end

-- At most one outstanding read per character/slot. A timeout must not spawn
-- another server request until the original finishes. A later, completed read
-- is only usable if the character and Stand revision are still current.
local function getSkinAt(char, slot, token)
    local remote=char and char:FindFirstChild("RemoteFunction")
    if not remote then return nil,"Stand skin check unavailable: missing RemoteFunction" end
    if slot~="Stand" and slot~="Slot1" and slot~="Slot2" and slot~="Slot3" then return nil,"Invalid Stand storage slot" end
    local stand=readStand()
    local rec=skinRequests[slot]
    if rec and (rec.char~=char or rec.remote~=remote) then rec=nil;skinRequests[slot]=nil end
    if not rec or rec.done then
        rec={char=char,remote=remote,stand=stand,revision=skinRevision,done=false}
        skinRequests[slot]=rec
        task.spawn(function()
            rec.ok,rec.value=pcall(function() return remote:InvokeServer("ReturnStandSkin",slot) end)
            rec.done=true
        end)
    end
    local deadline=os.clock()+3
    while not rec.done and os.clock()<deadline do
        if token and not active(token) then rec.abandoned=true;return nil,"Stopped" end
        if player.Character~=char or readStand()~=stand then rec.abandoned=true;return nil,"Stand/Character changed during skin read" end
        task.wait(0.05)
    end
    if token and not active(token) then rec.abandoned=true;return nil,"Stopped" end
    if not rec.done then rec.abandoned=true;return nil,"Stand skin read still pending; preserving current Stand" end
    if skinRequests[slot]==rec then skinRequests[slot]=nil end
    if rec.abandoned or not rec.ok or type(rec.value)~="string" or rec.value==""
        or player.Character~=char or readStand()~=stand
        or rec.stand~=stand or rec.revision~=skinRevision then
        return nil,"Stand skin check unavailable or state changed; preserving current Stand"
    end
    return rec.value
end

local function getSkin(char, token)
    return getSkinAt(char, "Stand", token)
end

local function containsName(list, value)
    return type(list) == "table" and table.find(list, value) ~= nil
end

local function sameNameSet(a, b)
    if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then return false end
    for _, name in ipairs(a) do if not containsName(b, name) then return false end end
    return true
end

local function cleanTargetSelection(key, legacyKey)
    local value = config and config:Get(key)
    if value == nil and legacyKey then
        local legacy = config and config:Get(legacyKey)
        value = type(legacy) == "string" and legacy ~= "" and {legacy} or {}
    end
    if value == nil then value = {} end
    if type(value) ~= "table" then return nil, "Invalid " .. key .. "; no items consumed" end
    local out, seen, count = {}, {}, 0
    for index, name in pairs(value) do
        count = count + 1
        if type(index) ~= "number" or index % 1 ~= 0 or index < 1 or index > #value
            or count > 25 or type(name) ~= "string" or name == "" or name == "None"
            or #name > 100 or name:find("%c") then
            return nil, "Invalid " .. key .. "; no items consumed"
        end
        if not seen[name] then out[#out + 1], seen[name] = name, true end
    end
    if count ~= #value then return nil, "Invalid " .. key .. "; no items consumed" end
    table.sort(out)
    return out
end

local function targetSelection()
    return cleanTargetSelection("StandFarmTargets", "StandFarmTarget")
end

local function skinSelection()
    local values, reason = cleanTargetSelection("StandFarmSkinTargets")
    if not values then return nil, reason end
    if catalog and type(catalog.CanonicalSkinTargets)=="function" then
        return catalog:CanonicalSkinTargets(values)
    end
    return values
end

local function selectedSkinMatches(skin, stand)
    for _, name in ipairs(activeSkins) do
        if catalog and type(catalog.SkinMatches)=="function" then
            if catalog:SkinMatches(name,skin,stand) then return true end
        elseif name==skin then return true end
    end
    return false
end

local function selectedTarget(name)
    return containsName(activeTargets, name) or containsName(activeSkins, name)
end

local function normalizeTargetName(value)
    return tostring(value or ""):lower():gsub("[^%w]", "")
end

local function skinMapsToStand(skinName, standName)
    if not catalog or type(catalog.GetStandForSkin)~="function" then return false end
    local ok,mapped=pcall(function() return catalog:GetStandForSkin(skinName) end)
    return ok and mapped~=nil and normalizeTargetName(mapped)==normalizeTargetName(standName)
end

local function selectedSkinMapsToStand(standName, skins)
    for _,skinName in ipairs(skins or activeSkins) do
        if skinMapsToStand(skinName,standName) then return true end
    end
    return false
end

-- MIH is protected by the hunt filters only when the player selected the
-- Stand itself or the exact currently equipped skin. A different MIH skin
-- in the wishlist must not make an unrelated current skin permanently safe.
local function selectedMIHStandOrSkin(skin)
    local mihKey = normalizeTargetName("Made in Heaven")
    for _,name in ipairs(activeTargets) do
        if normalizeTargetName(name)==mihKey then return true end
    end
    for _,name in ipairs(activeSkins) do
        local key=normalizeTargetName(name)
        if key==mihKey then
            return true
        end
    end
    return selectedSkinMatches(skin,"Made in Heaven")
end

local function selectedRequiemTargetForBase(stand, skin)
    -- Auto Requiem is only allowed on a confirmed skinless base Stand.
    -- Skinned bases must follow the normal target/skin protection and Roka rules.
    if skin ~= "None" then return nil end
    if not config or config:Get("StandFarmAutoRequiem") ~= true then return nil end
    -- A failed/unavailable Arrowsmith purchase should not freeze Stand Farm.
    -- Skip Auto Requiem for this run, but resume automatically if the Arrow is
    -- acquired manually while the worker is still active.
    if requiemPurchaseUnavailable then
        if inventory and inventory:Count("Requiem Arrow")>0 then
            requiemPurchaseUnavailable=false
            log("INFO","[AutoRequiem] Requiem Arrow appeared in inventory; automatic evolution re-enabled")
        else
            return nil
        end
    end
    local evolved = REQUIEM_EVOLUTIONS[stand]
    if evolved then return evolved end
    if stand == "Crazy Diamond" and selectedTarget("Crazy Diamond Requiem") then
        return "Crazy Diamond Requiem"
    end
    return nil
end

local function pauseUnavailableRequiemPurchase(reason)
    if requiemPurchaseUnavailable then return end
    requiemPurchaseUnavailable=true
    local message="Auto Requiem could not obtain a Requiem Arrow: "..tostring(reason)
        ..". Talk to Prestige Master Rin inside Steel Ball Run and complete the purchase unlock. Stand Farm will keep running normally with Rokakaka and the selected roll consumables."
    log("WARN","[AutoRequiem] "..message)
    local modules=_G.WhiteHubModules
    local ui=modules and modules.UI
    if ui and type(ui.ShowPopup)=="function" then
        pcall(function()
            ui:ShowPopup("Auto Requiem unavailable. Talk to Prestige Master Rin in Steel Ball Run to unlock the Requiem Arrow. Stand Farm will continue normally.",8)
        end)
    end
end

local function selectedMIHTarget()
    -- Auto MIH owns only the Whitesnake -> C-Moon -> Made in Heaven progression.
    -- Once MIH is obtained, its preservation is decided by skin quality and the
    -- player's actual Stand/skin selections, not by this automation toggle.
    return config and config:Get("StandFarmAutoMIH") == true
end

local function progressionTargetsValid(targets, skins)
    activeTargets, activeSkins = targets or {}, skins or {}
    -- Auto Requiem and Auto MIH resolve compatible base Stands at runtime.
    -- A completed MIH still follows the player's target and skin-protection rules.
    return true
end

local function shouldReplace(stand, char, token)
    if stand == nil then return false, "PlayerStats.Stand unavailable" end
    if stand == "None" then return false, nil end

    local skin, reason = getSkin(char, token)
    if not skin then return false, reason end
    if readStand() ~= stand or getCharacter() ~= char then
        return false, "Stand/character changed during skin check; preserving result"
    end
    if skin == "" then
        return false, "Stand skin check inconclusive; preserving current Stand"
    end

    if skin ~= "None" then metrics.lastSkin = skin:sub(1,100) end

    -- A completed Made in Heaven is not automatically reserved by Auto MIH.
    -- Preserve it only for the selected Stand/current skin, a valuable A-tier+
    -- skin (when Keep Valuable Skin is enabled), or Keep Any Shiny. An unknown
    -- MIH skin is not treated as valuable: it remains eligible for Roka/roll.
    if normalizeTargetName(stand)==normalizeTargetName("Made in Heaven") then
        if selectedMIHStandOrSkin(skin) then
            return false, "Target found: Made in Heaven / selected skin; preserved.",
                {kind="target_found",stand=stand,skin=skin,desired_skin=true}
        end
        local mihClass = valuableSkinClass(skin,stand)
        local mihKeepValuable = config:Get("StandFarmKeepValuableSkin") ~= false
        local mihKeepAnyShiny = config:Get("StandFarmKeepAnyShiny") == true
        local mihHasGoodSkin = skin~="None" and mihKeepValuable and mihClass==true
        if not mihHasGoodSkin and not mihKeepAnyShiny then
            if manualStorageCheckpoint and manualStorageCheckpoint.stand==stand
                and manualStorageCheckpoint.skin==skin then
                manualStorageCheckpoint=nil
            end
            return true, nil
        end
    end

    local requiemTarget = selectedRequiemTargetForBase(stand, skin)
    if requiemTarget then
        return false, nil, {kind="requiem_pending",stand=stand,target=requiemTarget,skin=skin}
    end
    if selectedMIHTarget() and (stand=="Whitesnake" or stand=="C-Moon") then
        return false, nil, {kind="mih_pending",stand=stand,target="Made in Heaven",skin=skin}
    end

    -- Optional filters only define what the user is hunting for. Leaving both
    -- empty means every Stand/skin is eligible unless a protection rule stops it.
    local hasTarget = #activeTargets > 0 or #activeSkins > 0
    local standMatches = #activeTargets == 0 or containsName(activeTargets, stand)
    local skinMatches = #activeSkins == 0 or selectedSkinMatches(skin,stand)
    if hasTarget and standMatches and skinMatches then
        return false, "Target found: " .. stand .. " + " .. tostring(skin) .. "; preserved.",
            {kind="target_found",stand=stand,skin=skin,desired_skin=true}
    end

    if skin ~= "None" then
        local classification = valuableSkinClass(skin,stand)
        local keepAnyShiny = config:Get("StandFarmKeepAnyShiny") == true
        local keepValuable = config:Get("StandFarmKeepValuableSkin") ~= false
        local protectAny = keepAnyShiny
        -- Only an explicit A/S/S+ classification is valuable. Unknown/unranked
        -- variants must remain eligible for replacement instead of stopping the farm.
        local protectValuable = keepValuable and classification == true
        if protectAny or protectValuable then
            local detail = protectAny and "shiny skin (Keep Any Shiny)" or "valuable A-tier+ skin"
            if not manualStorageCheckpoint then
                manualStorageCheckpoint = {
                    stand = stand,
                    skin = skin:sub(1,100),
                    createdAt = os.time(),
                }
            end
            return false, detail .. " detected (" .. stand .. " + " .. skin
                .. "); replacement blocked. Store it or remove it manually before restarting.",
                {kind="manual_storage_required",stand=stand,skin=skin,desired_skin=false,
                    valuable=classification == true,any_shiny=protectAny}
        end
    end

    return true, nil
end

-- Inspect rendered ancestors; hidden template buttons must never be clicked.
local function visible(object, gui)
    if not object or not object:IsDescendantOf(gui) then return false end
    local node = object
    while node do
        if node:IsA("GuiObject") and not node.Visible then return false end
        if node:IsA("ScreenGui") and not node.Enabled
            and hiddenDialogues[node] == nil then return false end
        if node == gui then return true end
        node = node.Parent
    end
    return false
end

local function dialogueGui()
    local gui = player and player:FindFirstChild("PlayerGui")
    return gui and gui:FindFirstChild("DialogueGui")
end

local function resolveButton(object, gui)
    if not object then return nil end
    local button = object:IsA("GuiButton") and object
        or object:FindFirstChildWhichIsA("GuiButton", true)
    if button and visible(button, gui) and button.AbsoluteSize.X > 0
        and button.AbsoluteSize.Y > 0 then return button end
    return nil
end

local function dialogueButton(gui)
    local options = gui:FindFirstChild("Options", true)
    local first = options and resolveButton(options:FindFirstChild("Option1"), gui)
    if first then return first, "Option1" end
    -- An unsupported visible option page must not be skipped by Continue.
    if options and visible(options, gui) then
        for _, object in ipairs(options:GetDescendants()) do
            if object:IsA("GuiButton") and visible(object, gui) then
                return nil, "unsupported-options"
            end
        end
    end
    local continueButton = gui:FindFirstChild("ClickContinue", true)
    local ready = resolveButton(continueButton, gui)
    if ready then return ready, "ClickContinue" end
    -- The Quest fast path also advances a hidden Continue during text animation.
    -- Accept it only when its own signal already has an actual bound handler.
    if continueButton and continueButton:IsA("GuiButton") and type(getconnections) == "function" then
        local ok, connections = pcall(getconnections, continueButton.MouseButton1Click)
        if ok and type(connections) == "table" then
            for _, connection in pairs(connections) do
                local fire, fn
                pcall(function() fire, fn = connection.Fire, connection.Function end)
                if type(fire) == "function" or type(fn) == "function" then
                    return continueButton, "ClickContinue"
                end
            end
        end
    end
    return nil, "ClickContinue"
end

local function stageSignature(gui, kind)
    if kind == "ClickContinue" then
        -- Animated body text is not a new Continue page; do not wait for its
        -- typewriter to settle before using the already-bound fast callback.
        return kind .. "|" .. tostring(gui:FindFirstChild("ClickContinue", true))
    end
    -- Only the option controls describe a choice page. Scanning the whole GUI
    -- every poll adds work and makes body typewriter updates delay selection.
    local options = gui:FindFirstChild("Options", true)
    local parts = {kind}
    for _, object in ipairs(options and options:GetDescendants() or {}) do
        if (object:IsA("TextLabel") or object:IsA("TextButton")) and visible(object, gui) then
            parts[#parts + 1] = object.Name .. "=" .. tostring(object.Text):sub(1, 200)
        end
    end
    return table.concat(parts, "|")
end

local function clickButton(token, button, gui)
    if not active(token) or not visible(button, gui) then return false end
    -- Rendered input fallback when fast dialogue APIs are unavailable.
    local ok = pcall(function()
        local p, size = button.AbsolutePosition, button.AbsoluteSize
        local x, y = p.X + size.X / 2, p.Y + size.Y / 2
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, true, game, 0)
        -- Always release the input; no yield between press/release.
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, false, game, 0)
    end)
    return ok
end

-- Adapted from the current Quest fast-dialogue path, scoped to the owned
-- consumable GUI. No GC scans, constant patches or Merchant state sharing.
local function indexedUpvalue(reader, fn, index)
    local values = table.pack(pcall(reader, fn, index))
    if not values[1] then return false end
    if values.n >= 3 and type(values[2]) == "string" then
        return true, values[3] -- standard debug API: name, value
    end
    if values.n >= 2 then return true, values[2] end -- executor API: value
    return false
end

local function hideOwnedDialogue(gui)
    if not gui or dialogueGui() ~= gui or not gui:IsA("ScreenGui") then return end
    if hiddenDialogues[gui] == nil then hiddenDialogues[gui] = gui.Enabled end
    pcall(function() gui.Enabled = false end)
end

cleanupDialogue = function(restoreSelection)
    if restoreSelection then
        for fn, record in pairs(selectedCallbacks) do
            if dialogueGui() == record.gui then
                local okAnchor, anchor = indexedUpvalue(record.reader, fn, 2)
                local okValue, value = indexedUpvalue(record.reader, fn, 1)
                if okAnchor and anchor == record.anchor and okValue and value == "Option1" then
                    pcall(record.setter, fn, 1, record.original)
                end
            end
        end
    end
    selectedCallbacks = {}
    for gui, enabled in pairs(hiddenDialogues) do
        pcall(function() gui.Enabled = enabled end)
    end
    hiddenDialogues = {}
end

local function selectFastOption(token, button, gui)
    local reader, setter
    if type(getupvalue) == "function" and type(setupvalue) == "function" then
        reader, setter = getupvalue, setupvalue
    elseif debug and type(debug.getupvalue) == "function" and type(debug.setupvalue) == "function" then
        reader, setter = debug.getupvalue, debug.setupvalue
    end
    if type(getconnections) ~= "function" or not reader or not setter then
        return false, "fast-option-unsupported"
    end
    local ok, connections = pcall(getconnections, button.MouseButton1Click)
    if not ok or type(connections) ~= "table" then return false, "no-connections" end
    for _, connection in pairs(connections) do
        local fn
        pcall(function() fn = connection.Function end)
        if type(fn) == "function" then
            local okAnchor, anchor = indexedUpvalue(reader, fn, 2)
            local okValue, value = indexedUpvalue(reader, fn, 1)
            -- Require the proven U[2] option container binding BEFORE writing.
            if okAnchor and typeof(anchor) == "Instance"
                and anchor == button.Parent and anchor.Name == "Option1"
                and okValue and (value == nil or type(value) == "string") then
                if not active(token) or dialogueGui() ~= gui then return false, "Stopped" end
                if not selectedCallbacks[fn] then
                    selectedCallbacks[fn] = {gui = gui, anchor = anchor, reader = reader,
                        setter = setter, original = value}
                end
                local written = pcall(setter, fn, 1, "Option1")
                local verified, selected = indexedUpvalue(reader, fn, 1)
                if written and verified and selected == "Option1" then
                    if not active(token) then cleanupDialogue(true); return false, "Stopped" end
                    hideOwnedDialogue(gui)
                    return true, "fast-option"
                end
            end
        end
    end
    return false, "callback-mismatch"
end

local function dispatchBoundSignal(token, button, gui)
    if callbackInFlight > 0 then return false, "callback-pending" end
    local signal = button.MouseButton1Click
    local call, method
    if type(getconnections) == "function" then
        local ok, connections = pcall(getconnections, signal)
        if ok and type(connections) == "table" then
            for _, connection in pairs(connections) do
                local fire, fn
                pcall(function() fire, fn = connection.Fire, connection.Function end)
                if type(fire) == "function" then
                    call, method = function() connection:Fire() end, "connection-fire"
                elseif type(fn) == "function" then
                    call, method = fn, "bound-callback"
                end
                if call then break end
            end
        end
    end
    if not call and type(firesignal) == "function" then
        call, method = function() firesignal(signal) end, "firesignal"
    end
    if not call then return false, "signal-unsupported" end
    if not active(token) or dialogueGui() ~= gui then return false, "Stopped" end
    hideOwnedDialogue(gui)
    callbackInFlight = callbackInFlight + 1
    -- A game handler may yield. Stop must not wait for it, and a second
    -- handler must not overlap while it is still in flight.
    task.spawn(function()
        if active(token) and dialogueGui() == gui then pcall(call) end
        callbackInFlight = callbackInFlight - 1
    end)
    return true, method
end

local function advanceDialogue(token, button, gui, kind, attempt, renderedReady)
    if not active(token) or dialogueGui() ~= gui then return false, "Stopped" end
    if not visible(button, gui) then
        if kind == "ClickContinue" then return dispatchBoundSignal(token, button, gui) end
        return false, "hidden-option"
    end
    local reason = "continue"
    if kind == "Option1" and attempt == 0 then
        local ok
        ok, reason = selectFastOption(token, button, gui)
        if ok then return true, reason end
    end
    if callbackInFlight > 0 then return false, "callback-pending" end
    -- Quest TEST ALL route: if selection did not advance, dispatch ONLY
    -- this button's actual connected handler, not an unrelated game closure.
    local ok, method = dispatchBoundSignal(token, button, gui)
    if ok then return true, method end
    if not active(token) or method == "callback-pending" then return false, method end
    -- Verified internal handlers need no rendered-page settling delay. Keep
    -- that delay for physical input, which depends on a stable visible button.
    if not renderedReady then return false, "render-wait" end
    cleanupDialogue(true) -- real input requires a rendered ScreenGui
    if clickButton(token, button, gui) then
        return true, "visible-fallback:" .. reason .. ":" .. method
    end
    return false, "input-unavailable:" .. reason .. ":" .. method
end

local function resultConfirmed(name)
    local stand = readStand()
    local record = pending
    if not stand or not record then return false end
    if record.expectedStand ~= nil then
        if stand ~= record.expectedStand then return false end
        if record.countBefore ~= nil and inventory and inventory:Count(name) >= record.countBefore then
            return false
        end
        return true
    end
    if record.beforeStand ~= nil and name ~= "Rokakaka" and stand == record.beforeStand then
        return false
    end
    if record.countBefore ~= nil and inventory
        and inventory:Count(name) >= record.countBefore then
        return false
    end
    if name == "Rokakaka" then return stand == "None" end
    return stand ~= "None"
end

local function clearConfirmedPending()
    if pending and resultConfirmed(pending.name) and not dialogueGui() then
        pending = nil
    end
end

