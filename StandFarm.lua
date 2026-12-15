-- REVISION: c14c94fb237d4b09a3df7727f54602a6df115e9a11f2359068206ada798df4ea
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

-- Held from the one native Equip Stand click until storage (and, for a
-- swap, the single approved removal) is confirmed. Never carry across runs.
local storagePendingToken
local function interact(token, name, expectedBefore, expectedAfter, authorizedDiscard)
    if not active(token) then return false, "Stopped" end
    if interactionBusy or pending or dialogueGui() then
        return false, "Existing dialogue or pending result; close and verify it manually"
    end
    local char, humanoid = getCharacter()
    if not char or not humanoid then return false, "Character unavailable" end
    local before = readStand()
    local evolutionUse = expectedBefore ~= nil or expectedAfter ~= nil
    if evolutionUse then
        if (name ~= "Requiem Arrow" and name ~= "Green Baby")
            or type(expectedBefore) ~= "string" or type(expectedAfter) ~= "string" then
            return false, "Invalid evolution item request; nothing consumed"
        end
        if before ~= expectedBefore then
            return false, "Expected " .. tostring(expectedBefore) .. " but current Stand is " .. tostring(before)
        end
        if name == "Requiem Arrow" and REQUIEM_EVOLUTIONS[expectedBefore] ~= expectedAfter then
            return false, "Requiem Arrow target is not one of the verified base/evolved pairs"
        end
        if name == "Green Baby" and not (expectedBefore == "Whitesnake" and expectedAfter == "C-Moon") then
            return false, "Green Baby can only be used for Whitesnake to C-Moon"
        end
    elseif before == nil or (name ~= "Rokakaka" and before ~= "None")
        or (name == "Rokakaka" and before == "None") then
        return false, "Stand state changed before " .. name
    end
    local tool,equipReason=equipInteractionTool(token,name,char,humanoid)
    if not tool then return false,equipReason end
    if not waitActive(token,0.05) then return false,"Stopped" end
    if name=="Green Baby" then
        log("INFO","Green Baby equipped in Character hand; one Tool:Activate click will open its evolution dialogue")
    end
    if name == "Requiem Arrow" then
        -- Recheck after equipping/worthiness preparation, before any activation.
        local skin, skinReason = getSkin(char, token)
        if not active(token) then return false, "Stopped" end
        if getCharacter() ~= char or readStand() ~= before then
            return false, "Stand/character changed before Requiem activation; nothing consumed", true
        end
        if not skin or skin == "" then
            return false, skinReason or "Stand skin check inconclusive; Requiem Arrow not consumed"
        end
        if skin ~= "None" then
            return false, "Skinned base Stand; Auto Requiem skipped, rechecking normal Stand Farm requirements", true
        end
    end
    if name == "Rokakaka" then
        -- A user DISCARD is a one-use authorization for this exact equipped result.
        -- Re-read the server skin immediately before activation; never let this
        -- override apply to a different Stand, skin, Character, or later roll.
        if type(authorizedDiscard)=="table" then
            if authorizedDiscard.storageSwap then
                local proof=authorizedDiscard.storage
                if storagePendingToken~=token or not proof or proof~=manualStorageLastVerified
                    or not proof.swapped or proof.slot~=authorizedDiscard.display
                    or getSkinAt(char,authorizedDiscard.slot,token)~=proof.skin
                    or (proof.skin=="None" and not authorizedDiscard.checkPlainRow()) then
                    return false,"Stored result no longer confirmed in the approved slot; nothing consumed"
                end
            end
            local currentSkin,skinReason=getSkin(char,token)
            if not active(token) then return false,"Stopped" end
            if getCharacter()~=char or readStand()~=before
                or before~=authorizedDiscard.stand
                or currentSkin~=authorizedDiscard.skin then
                return false,"Discard authorization no longer matches the equipped Stand/skin; nothing consumed"
            end
            if not currentSkin or currentSkin=="" then
                return false,skinReason or "Discard skin check inconclusive; nothing consumed"
            end
        else
            -- Normal automatic replacement remains protected by the tier rules.
            local replace, reason = shouldReplace(before, char, token)
            if not active(token) then return false, "Stopped" end
            if not replace then return false, reason or "Stand no longer replaceable; nothing consumed" end
        end
    end
    if dialogueGui() then return false, "Another dialogue opened before activation" end
    if getCharacter() ~= char or readStand() ~= before then
        return false, "Stand/character changed before activation; nothing consumed"
    end
    local limit = tonumber(config:Get("StandFarmPityLimit")) or 0
    local pity = readPity()
    if pity == nil or (limit > 0 and pity >= limit) then
        return false, "Pity protection changed before activation; nothing consumed"
    end

    skinRevision=skinRevision+1 -- invalidate any in-flight skin read before changing the equipped Stand
    interactionBusy = true
    pending = {
        name = name,
        beforeStand = before,
        expectedStand = expectedAfter,
        countBefore = inventory and inventory:Count(name) or nil,
        character = char,
        startedAt = os.clock(),
    }
    local function finish(ok, reason)
        cleanupDialogue(not ok)
        interactionBusy = false
        -- Keep an uncertain consumption locked even after Stop/restart.
        clearConfirmedPending()
        return ok, reason
    end
    -- One activation on the current Character, plus at most one guarded recovery
    -- click after a respawn when the same item remains in inventory and no GUI is open.
    local activationAttempts=1
    metrics.attempts=(metrics.attempts or 0)+1
    local activated,activationError=pcall(function() tool:Activate() end)
    if not activated then return finish(false,"Could not activate "..name..": "..tostring(activationError).."; result pending") end
    if name=="Green Baby" then
        log("INFO","Green Baby Tool:Activate click sent; waiting for the evolution dialogue")
    end
    local openedAt = os.clock()
    local ownedGui, button, signature, stableSince
    local lastClick, clicks, lastSignature = 0, 0, nil
    local stageAttempts = {}
    local callbackWaitLogged = false
    local firstInputAt, lastInputAt, statAt, closedAt
    local pageNumber = 0
    local nextPendingStatusAt = os.clock() + 30
    local lastStallLogAt = 0
    while active(token) do
        if player.Character ~= char or not char.Parent or not humanoid or humanoid.Health <= 0 then
            local oldCharacter = char
            respawnFrom = oldCharacter
            preparedCharacter, worthinessCharacter = nil, nil
            log("WARN", name .. " interrupted by Character loss; waiting for respawn and safe-spot recovery (item will not be activated again)")
            local ready, recoveryReason = prepareCharacter(token)
            if not active(token) then return finish(false, "Stopped") end
            if ready then
                char, humanoid = getCharacter()
                ownedGui = dialogueGui()
                signature, button, stableSince = nil, nil, os.clock()
                lastSignature = nil
                pageNumber = pageNumber + 1
                openedAt = os.clock()
                log("INFO", name .. " pending result resumed after respawn; waiting for server confirmation")

                -- Green Baby's dialogue can be interrupted by the Character reset.
                -- Only re-click on the NEW Character if the item is still owned,
                -- Whitesnake is still equipped, and there is no existing dialogue.
                -- This is one bounded recovery, never a blind duplicate activation.
                if name=="Green Baby" and activationAttempts<2
                    and player.Character==char
                    and readStand()==before
                    and inventory and inventory:Count(name)>=(pending.countBefore or 1)
                    and not ownedGui then
                    local retryTool,retryEquipReason=equipInteractionTool(token,name,char,humanoid)
                    if retryTool and active(token) and player.Character==char
                        and readStand()==before and not dialogueGui()
                        and inventory:Count(name)>=(pending.countBefore or 1) then
                        activationAttempts=activationAttempts+1
                        local retryActivated,retryError=pcall(function() retryTool:Activate() end)
                        if retryActivated then
                            openedAt=os.clock()
                            ownedGui=nil
                            signature,button,stableSince=nil,nil,os.clock()
                            lastSignature=nil
                            log("INFO","Green Baby remains in inventory after Character reset; re-equipped and clicked once to reopen its evolution dialogue")
                        else
                            log("WARN","Green Baby recovery click failed: "..tostring(retryError))
                        end
                    elseif not retryTool then
                        log("WARN","Green Baby respawn recovery could not equip the still-owned item: "..tostring(retryEquipReason))
                    end
                end
            else
                log("WARN", "Waiting for " .. name .. " respawn recovery: " .. tostring(recoveryReason))
                task.wait(0.5)
            end
        end
        local now = os.clock()
        local pollDelay = 0.1
        if ownedGui and not dialogueGui() and not closedAt then closedAt = now end
        if resultConfirmed(name) then
            if not statAt then statAt = now end
            if not dialogueGui() then
                local counter = name=="Rokakaka" and "rokas"
                    or (name=="Mysterious Arrow" and "arrows"
                    or (name=="Lucky Arrow" and "luckyArrows"
                    or (name=="Requiem Arrow" and "requiems"
                    or (name=="Green Baby" and "greenBabies" or "ribs"))))
                metrics[counter]=(metrics[counter] or 0)+1
                log("INFO", name .. " confirmed by PlayerStats.Stand; clicks=" .. clicks)
                log("INFO", ("%s timing: inputs=%.2fs; stat=%.2fs; closed=%.2fs; after-input=%.2fs")
                    :format(name, firstInputAt and lastInputAt - firstInputAt or 0,
                        statAt - openedAt, (closedAt or now) - openedAt,
                        lastInputAt and statAt - lastInputAt or statAt - openedAt))
                return finish(true)
            end
            -- Result exists: never send another confirmation input.
        else
            local gui = dialogueGui()
            if gui then
                if ownedGui and ownedGui ~= gui then
                    log("WARN", name .. " dialogue instance changed; reacquiring its current page without reactivating the item")
                    ownedGui = gui
                    signature, button, stableSince = nil, nil, os.clock()
                    lastSignature = nil
                    pageNumber = pageNumber + 1
                else
                    ownedGui = gui
                end
                local nextButton, kind = dialogueButton(gui)
                local nextSignature = stageSignature(gui, kind)
                if nextSignature ~= signature or nextButton ~= button then
                    pageNumber = pageNumber + 1
                    signature, button, stableSince = nextSignature, nextButton, os.clock()
                end
                local pageKey = pageNumber .. "|" .. signature
                if button
                    and (callbackInFlight == 0 or kind == "Option1")
                    and (pageKey ~= lastSignature or os.clock() - lastClick >= 0.8) then
                    local attempts = stageAttempts[pageKey] or 0
                    if attempts >= 2 or clicks >= 12 then
                        if os.clock() - lastStallLogAt >= 30 then
                            lastStallLogAt = os.clock()
                            log("WARN", name .. " dialogue remains stalled; keeping the pending action locked instead of stopping/reusing the item")
                        end
                        pollDelay = 0.25
                    else
                        local advanced, method = advanceDialogue(token, button, gui, kind, attempts,
                            os.clock() - stableSince >= 0.1)
                        if not active(token) then return finish(false, "Stopped") end
                        if advanced then
                            clicks, stageAttempts[pageKey], lastClick = clicks + 1, attempts + 1, os.clock()
                            firstInputAt, lastInputAt = firstInputAt or lastClick, lastClick
                            lastSignature = pageKey
                            pollDelay = 0.03
                            log("INFO", name .. " dialogue " .. method .. " " .. kind .. " #" .. clicks .. "; result pending")
                        elseif method == "render-wait" then
                            pollDelay = 0.03
                        elseif method ~= "callback-pending" then
                            if os.clock() - lastStallLogAt >= 30 then
                                lastStallLogAt = os.clock()
                                log("WARN", name .. " dialogue handler not ready (" .. tostring(method) .. "); waiting without another item activation")
                            end
                            pollDelay = 0.25
                        end
                    end
                end
            elseif not ownedGui and os.clock() - openedAt >= 6 then
                if os.clock() - lastStallLogAt >= 30 then
                    lastStallLogAt = os.clock()
                    log("WARN", name .. " dialogue has not appeared; pending activation is locked and will not be duplicated")
                end
            end
        end
        if callbackInFlight > 0 and not callbackWaitLogged and os.clock() - openedAt >= 2 then
            callbackWaitLogged = true
            log("INFO", name .. " dialogue handler pending; waiting for Option1/result, no extra signal fired")
        end
        -- Briefly watch for the next page after input; pending results and
        -- unchanged pages remain at 10 Hz throughout the item animation.
        if os.clock() >= nextPendingStatusAt then
            nextPendingStatusAt = os.clock() + 30
            log("INFO", name .. " remains pending; waiting for the authoritative Stand/inventory result")
        end
        task.wait(pollDelay)
    end
    if not active(token) then return finish(false, "Stopped") end
    return finish(false, name .. " pending")
end

local function awaitStand(token, wanted, timeout)
    local nextStatusAt = os.clock() + 30
    while active(token) do
        local char = getCharacter()
        if not char or char ~= preparedCharacter then
            local oldCharacter = preparedCharacter
            if oldCharacter then respawnFrom = oldCharacter end
            preparedCharacter, worthinessCharacter = nil, nil
            local ready, recoveryReason = prepareCharacter(token)
            if not active(token) then return false end
            if not ready then
                log("WARN", "Stand result wait is holding while Character recovery continues: " .. tostring(recoveryReason))
                task.wait(0.5)
            end
        end
        local current = readStand()
        local matched = type(wanted) == "function" and wanted(current) or current == wanted
        if matched then return true end
        if os.clock() >= nextStatusAt then
            nextStatusAt = os.clock() + 30
            log("INFO", "Waiting for authoritative Stand state; no consumable will be repeated")
        end
        task.wait(0.25)
    end
    return false
end

-- XenonLock's established safe location. Park only once per Character:
-- startup and every confirmed respawn, never before each individual consumable.
local STAND_SAFE_SPOT = CFrame.new(978, -42, -49)
local nextSafeSpotStatusAt = 0

local function parkAtXenonSafeSpot(token, char, root, reason)
    local lastError
    while active(token) do
        if player.Character ~= char or not char.Parent or not root or root.Parent ~= char then
            return false, "Character changed before surface safe-spot parking"
        end

        local surfaceSpot, surfaceReason
        if movement and type(movement.GetSurfaceCFrame) == "function" then
            surfaceSpot, surfaceReason = movement:GetSurfaceCFrame(STAND_SAFE_SPOT, 3.25)
        end
        if not surfaceSpot then
            lastError = surfaceReason or "Surface resolver unavailable"
        else
            local distance = (root.Position - surfaceSpot.Position).Magnitude
            if distance <= 6 then
                pcall(function()
                    root.AssemblyLinearVelocity = Vector3.zero
                    root.AssemblyAngularVelocity = Vector3.zero
                end)
                return true
            end

            if movement then
                local called, moved, moveReason = pcall(function()
                    movement:ClearFocus()
                    return movement:TweenTo(surfaceSpot)
                end)
                pcall(function() movement:FixCamera() end)
                if not called then
                    lastError = tostring(moved)
                elseif not moved then
                    lastError = tostring(moveReason or "Surface Tween was not completed")
                else
                    if player.Character == char and root.Parent == char then
                        local after = (root.Position - surfaceSpot.Position).Magnitude
                        if after <= 10 then
                            pcall(function()
                                root.AssemblyLinearVelocity = Vector3.zero
                                root.AssemblyAngularVelocity = Vector3.zero
                            end)
                            log("INFO", "[SafeSpot][Tween] Reached visible surface location after " .. tostring(reason or "character ready"))
                            return true
                        end
                        lastError = ("Surface Tween ended %.1f studs from target"):format(after)
                    end
                end
            else
                lastError = "Movement service unavailable"
            end
        end

        if os.clock() >= nextSafeSpotStatusAt then
            nextSafeSpotStatusAt = os.clock() + 30
            log("WARN", "Waiting to confirm surface safe spot; Stand Farm remains active. " .. tostring(lastError or "retrying"))
        end
        task.wait(1)
    end
    return false, "Stopped"
end

prepareCharacter = function(token)
    local stableSince, candidate = nil, nil
    local nextStatusAt = os.clock() + 30
    local announced = false
    while active(token) do
        local char, humanoid = getCharacter()
        local root = char and char:FindFirstChild("HumanoidRootPart")
        local remote = char and char:FindFirstChild("RemoteFunction")
        local bag = player and player:FindFirstChildOfClass("Backpack")
        local ready = char and humanoid and root and remote and bag
            and (not respawnFrom or char ~= respawnFrom)
            and callbackInFlight == 0 and skillInFlight == 0
        if ready then
            if char == preparedCharacter and not respawnFrom then return true end
            if candidate ~= char then candidate, stableSince = char, os.clock() end
            if os.clock() - stableSince >= 1.0 then
                if not active(token) then return false, "Stopped" end
                if player.Character ~= char or humanoid.Health <= 0 then
                    candidate, stableSince = nil, nil
                else
                    local reason = respawnFrom and "Rokakaka/player respawn" or "Stand Farm startup/new Character"
                    local parked, parkReason = parkAtXenonSafeSpot(token, char, root, reason)
                    if not parked then
                        if not active(token) then return false, "Stopped" end
                        candidate, stableSince = nil, nil
                    else
                        preparedCharacter, respawnFrom, worthinessCharacter = char, nil, nil
                        pcall(function()
                            local camera = workspace.CurrentCamera
                            if camera then camera.CameraType = Enum.CameraType.Custom end
                        end)
                        log("INFO", "Character ready; Xenon safe spot confirmed")
                        return true
                    end
                end
            end
        else
            candidate, stableSince = nil, nil
        end
        if not announced then
            announced = true
            log("INFO", respawnFrom and "Waiting for NEW Character/root/remotes after respawn"
                or "Waiting for ready Character/root/remotes before Stand Farm")
        end
        if os.clock() >= nextStatusAt then
            nextStatusAt = os.clock() + 30
            log("INFO", "Stand Farm remains active while waiting for the Character to finish loading")
        end
        task.wait(0.2)
    end
    return false, "Stopped"
end

local function prepareWorthiness(token)
    local nextStatusAt = os.clock() + 30
    while active(token) do
        local char = getCharacter()
        if not char or char ~= preparedCharacter then
            local oldCharacter = preparedCharacter or player.Character
            if oldCharacter then respawnFrom = oldCharacter end
            preparedCharacter, worthinessCharacter = nil, nil
            local ready, reason = prepareCharacter(token)
            if not active(token) then return false, "Stopped" end
            if not ready then
                if os.clock() >= nextStatusAt then
                    nextStatusAt = os.clock() + 30
                    log("INFO", "Worthiness waits for Character recovery: " .. tostring(reason))
                end
                task.wait(0.5)
            end
            continue
        end
        if worthinessCharacter == char then return true end
        local remote = char:FindFirstChild("RemoteFunction")
        if not remote or skillInFlight > 0 then
            if os.clock() >= nextStatusAt then
                nextStatusAt = os.clock() + 30
                log("INFO", "Worthiness RemoteFunction/request is not ready; waiting without using a consumable")
            end
            task.wait(0.5)
            continue
        end
        if not active(token) then return false, "Stopped" end
        local finished, ok, result = false, false, nil
        skillInFlight = skillInFlight + 1
        log("INFO", "Unlocking Worthiness prerequisite for selected consumable (LearnSkill)")
        task.spawn(function()
            if active(token) and player.Character == char then
                ok, result = pcall(function()
                    return remote:InvokeServer("LearnSkill", {Skill = "Worthiness", SkillTreeType = "Character"})
                end)
            end
            finished = true
            skillInFlight = math.max(0, skillInFlight - 1)
        end)
        while active(token) and not finished do task.wait(0.1) end
        if not active(token) then return false, "Stopped" end
        if not finished or not ok then
            if os.clock() >= nextStatusAt then
                nextStatusAt = os.clock() + 30
                log("WARN", "Worthiness request failed; retrying prerequisite check without consuming an Arrow")
            end
            task.wait(1)
            continue
        end
        if result == false then
            return false, "Worthiness was rejected by the game; consumable not activated"
        end
        if player.Character ~= char or getCharacter() ~= char then
            respawnFrom = char
            preparedCharacter, worthinessCharacter = nil, nil
            local ready, reason = prepareCharacter(token)
            if not active(token) then return false, "Stopped" end
            if not ready then
                log("INFO", "Character changed during Worthiness; waiting for recovery: " .. tostring(reason))
            end
            continue
        end
        -- The game's return schema is not verified. The actual Arrow result is
        -- still required before a roll is counted.
        worthinessCharacter = char
        log("INFO", "Worthiness request returned (" .. type(result) .. "); selected consumable result still requires confirmation")
        return true
    end
    return false, "Stopped"
end

local function upgradeCmoonDestructivePower(token)
    if cmoonDamageAttempted then return true,"already processed" end
    if os.clock()<cmoonDamageRetryAt then
        return false,"waiting for the next C-Moon skill-tree retry window"
    end
    local char=getCharacter()
    if not char or player.Character~=char or readStand()~="C-Moon" then
        return false,"C-Moon/Character is not ready"
    end
    local remote=char:FindFirstChild("RemoteFunction")
    if not remote or not remote:IsA("RemoteFunction") then
        cmoonDamageRetryAt=os.clock()+5
        return false,"C-Moon RemoteFunction is unavailable"
    end

    -- YBA uses the Stand skill tree for Destructive Power ranks.
    -- Request ranks in prerequisite order; the server remains authoritative.
    local nodes={
        "Destructive Power I",
        "Destructive Power II",
        "Destructive Power III",
        "Destructive Power IV",
        "Destructive Power V",
    }
    local accepted,rejected=0,0
    log("INFO","C-Moon confirmed; investing in Destructive Power I-V for increased Stand damage")

    for _,skill in ipairs(nodes) do
        while active(token) and skillInFlight>0 do task.wait(0.05) end
        if not active(token) then return false,"Stopped" end
        if player.Character~=char or getCharacter()~=char or readStand()~="C-Moon" then
            cmoonDamageRetryAt=os.clock()+5
            return false,"C-Moon/Character changed during Destructive Power upgrades"
        end

        local finished,requestOk,result=false,false,nil
        skillInFlight=skillInFlight+1
        task.spawn(function()
            if active(token) and player.Character==char and readStand()=="C-Moon" then
                requestOk,result=pcall(function()
                    return remote:InvokeServer("LearnSkill",{
                        Skill=skill,
                        SkillTreeType="Stand",
                    })
                end)
            else
                requestOk=false
                result="C-Moon/Character changed before LearnSkill"
            end
            finished=true
            skillInFlight=math.max(0,skillInFlight-1)
        end)

        while active(token) and not finished do task.wait(0.05) end
        if not active(token) then return false,"Stopped" end
        if not finished or not requestOk then
            cmoonDamageRetryAt=os.clock()+15
            log("WARN","Destructive Power request failed for "..skill.."; will retry after the remote recovers: "..tostring(result))
            return false,"LearnSkill failed for "..skill..": "..tostring(result)
        end

        if result==false then
            rejected=rejected+1
            log("WARN","Destructive Power "..skill.." was declined by the server (possibly already unlocked, unavailable, or insufficient skill points)")
        else
            accepted=accepted+1
            log("INFO","Destructive Power request accepted: "..skill.." | response="..tostring(result))
        end
        task.wait(0.10)
    end

    cmoonDamageAttempted=true
    log("INFO",("C-Moon Destructive Power pass finished | accepted=%d rejected=%d; continuing Heaven's Plan")
        :format(accepted,rejected))
    return true,("accepted=%d rejected=%d"):format(accepted,rejected)
end

local function waitPendingResolution(token, sourceReason)
    local nextStatusAt = os.clock() + 30
    while active(token) and pending do
        clearConfirmedPending()
        if not pending then return true end

        local char = getCharacter()
        if not char or char ~= preparedCharacter then
            local oldCharacter = pending.character or preparedCharacter
            if oldCharacter then respawnFrom = oldCharacter end
            preparedCharacter, worthinessCharacter = nil, nil
            local ready, recoveryReason = prepareCharacter(token)
            if not active(token) then return false end
            if not ready then
                log("WARN", "Pending item remains locked while Character recovery continues: " .. tostring(recoveryReason))
                task.wait(0.5)
            end
        end

        if os.clock() >= nextStatusAt then
            nextStatusAt = os.clock() + 30
            log("INFO", tostring(pending.name) .. " result remains unresolved; no second activation will be sent. " .. tostring(sourceReason or ""))
        end
        task.wait(0.25)
    end
    return active(token)
end

local function restockHop(token, name)
    if config:Get("StandFarmAutoRestock") ~= true then
        return false,"Auto Restock disabled; waiting in the current server"
    end
    if config:Get("StayInPrivateServer") then
        log("INFO","ServerHop postponed because StayInPrivateServer is enabled; Stand Farm remains active here")
        return false,"StayInPrivateServer is enabled"
    end
    if not serverHop or type(serverHop.Hop) ~= "function" then
        return false,"Shared ServerHop API unavailable; Stand Farm remains active"
    end

    local char,standValue=getCharacter(),readStand()
    local teleportService=game:GetService("TeleportService")
    if not transfer or type(transfer.Available)~="function" or not transfer:Available()
        or not teleportService or not teleportService.TeleportInitFailed then
        local reason="StandTransfer/queue_on_teleport is unavailable; safe AFK resume cannot be queued"
        if os.clock()-lastHopFailureLogAt>=30 then
            lastHopFailureLogAt=os.clock()
            log("WARN",reason.."; staying in this server and retrying restock")
        end
        return false,reason
    end

    local maxHops=tonumber(config:Get("StandFarmMaxHops")) or 3
    if maxHops%1~=0 or maxHops<1 or maxHops>5 then
        return false,"Invalid internal hop cycle limit; Stand Farm remains active"
    end

    -- The hop budget is a bounded transfer batch, not a permanent stop.
    -- ServerHop's persistent NotSameServers cache continues excluding visited
    -- public servers; start a fresh batch after the configured batch completes.
    local baseHops=chain.hops
    local baseVisited=chain.visited
    if baseHops>=maxHops then
        baseHops=0
        baseVisited={}
        log("INFO","Stand Farm ServerHop batch renewed; continuing to seek another public server")
    end

    local function permitted()
        local pity=readPity()
        local limit=tonumber(config:Get("StandFarmPityLimit")) or 0
        return runToken==token and char~=nil and getCharacter()==char and readStand()==standValue
            and restockInFlight==1 and not pending and not interactionBusy
            and callbackInFlight==0 and skillInFlight==0 and not dialogueGui()
            and running and config:Get("StandFarmEnabled")==true
            and config:Get("StandFarmAutoRestock")==true and not config:Get("StayInPrivateServer")
            and not config:Get("FarmEnabled") and not config:Get("AutoPrestige")
            and not config:Get("QuestFarmEnabled") and not config:Get("NPCFarmEnabled")
            and pity~=nil and (limit<=0 or pity<limit)
    end

    local function guarded()
        if not permitted() then return false end
        if standValue~="None" then
            local replace=shouldReplace(standValue,char,nil)
            if not replace then return false end
        end
        return permitted()
    end

    if not guarded() then return false,"Restock transfer blocked by Stand/skin/ownership guard" end
    clearTransfer()
    local issuedRecord,transferFailed=nil,false
    local hopRequestAccepted=false
    local restartScheduled=false

    local function scheduleFailedHopRestart()
        if restartScheduled then return end
        restartScheduled=true
        task.spawn(function()
            local deadline=os.clock()+120
            while runToken==token and os.clock()<deadline
                and (running or restockInFlight>0 or hopInFlight>0 or itemFarmBusy()) do
                task.wait(0.25)
            end
            -- The existing worker normally continues after a pre-submit failure.
            -- Only recreate it when TeleportInitFailed arrived after an accepted
            -- request and the previous worker has already drained.
            while runToken==token and hopFailureRestartPending
                and config:Get("StandFarmEnabled")==true and not awaitingTransfer do
                if not running and restockInFlight==0 and hopInFlight==0 and not itemFarmBusy()
                    and not pending and not interactionBusy and not dialogueGui() then
                    hopFailureRestartPending=false
                    local started,startReason=StandFarm:Start()
                    if started then
                        log("INFO","Stand Farm worker restarted after failed teleport; restock/hop loop remains enabled")
                        return
                    end
                    if config:Get("StandFarmEnabled") ~= true then
                        hopFailureRestartPending=false
                        return -- Start() found a terminal protection/target condition and disabled the saved switch.
                    end
                    hopFailureRestartPending=true
                    if os.clock()-lastHopFailureLogAt>=30 then
                        lastHopFailureLogAt=os.clock()
                        log("WARN","Stand Farm restart after failed teleport is waiting: "..tostring(startReason))
                    end
                end
                task.wait(1)
            end
        end)
    end

    local connected,connection=pcall(function()
        return teleportService.TeleportInitFailed:Connect(function(who,result,placeId,options)
            if who~=player or runToken~=token then return end
            transferFailed=true
            awaitingTransfer=false
            if failureConnection then
                pcall(function() failureConnection:Disconnect() end)
                failureConnection=nil
            end
            if transfer then transfer:Invalidate() end
            config:Set("StandFarmRestockPendingItem","")
            config:Set("StandFarmEnabled",true)
            stoppedOn=nil
            log("WARN","ServerHop teleport failed ("..tostring(result).."); Stand Farm remains ON and will retry from this server")
            if hopRequestAccepted then
                hopFailureRestartPending=true
                scheduleFailedHopRestart()
            end
        end)
    end)
    if not connected or not connection then
        local reason="Could not monitor TeleportInitFailed; remaining in current server"
        if os.clock()-lastHopFailureLogAt>=30 then
            lastHopFailureLogAt=os.clock()
            log("WARN",reason)
        end
        return false,reason
    end
    failureConnection=connection

    if not guarded() then
        clearTransfer()
        return false,"Restock transfer cancelled by ownership guard; Stand Farm remains active"
    end

    local function destination(id)
        if transferFailed then
            return false,"TeleportInitFailed was already reported for this attempt"
        end
        if not guarded() then
            return false,"Stand/skin/ownership guard no longer allows the restock transfer"
        end
        local visited={}
        for i,job in ipairs(baseVisited) do visited[i]=job end
        visited[#visited+1]=tostring(game.JobId)
        local issuedAt=os.time()
        -- The resume source must be one of the selected roll consumables.
        -- The item being collected can instead be Rokakaka, which is not a
        -- dropdown source; keep it in a separate field for destination recovery.
        local resumeSource = table.find(activeConsumables,name) and name
            or (table.find(activeConsumables,activeConsumable) and activeConsumable)
            or activeConsumables[1]
        issuedRecord={
            id=game:GetService("HttpService"):GenerateGUID(false),
            created=issuedAt,expires=issuedAt+900,
            place=game.PlaceId,origin=tostring(game.JobId),destination=id,
            hops=baseHops+1,maxHops=maxHops,visited=visited,
            mode="stand",source=resumeSource,restockItem=name,
            consumables=copyNames(activeConsumables),
            targets=copyNames(activeTargets),skins=copyNames(activeSkins),
            pityLimit=tonumber(config:Get("StandFarmPityLimit")) or 0,
            stand=standValue,pity=readPity(),metrics=metricSnapshot()
        }
        local issued,issueReason=transfer:Issue(issuedRecord)
        if not issued then
            return false,"StandTransfer refused the resume record: "..tostring(issueReason)
        end
        if not guarded() then
            local invalidated,clearOk=pcall(function() return transfer:Invalidate() end)
            local reason="Stand/skin/ownership guard changed while the resume record was issued"
            if not invalidated or clearOk~=true then
                reason=reason.."; unused transfer record could not be invalidated"
            end
            return false,reason
        end
        return true
    end

    config:Set("StandFarmRestockPendingItem",name)
    -- StandFarmEnabled is the user's persistent intent, not worker state.
    -- Keep it TRUE while hopping so an invalid/missing transfer record can
    -- fall back to ResumeSavedSession on the destination.
    config:Set("StandFarmEnabled",true)
    log("INFO","No confirmed "..name.." stock; invoking the shared ServerHop selector while Stand Farm remains active")
    if type(serverHop.Prepare)=="function" then pcall(serverHop.Prepare,serverHop) end
    hopInFlight=hopInFlight+1
    local callOk,requested,hopReason=pcall(function()
        return serverHop:Hop(guarded,destination)
    end)
    if callOk and requested then hopRequestAccepted=true end
    hopInFlight=math.max(0,hopInFlight-1)

    if runToken~=token then return false,"Stand Farm run replaced during ServerHop" end
    if transferFailed then
        config:Set("StandFarmRestockPendingItem","")
        if transfer then transfer:Invalidate() end
        if failureConnection then pcall(function() failureConnection:Disconnect() end); failureConnection=nil end
        stoppedOn=nil
        hopFailureRestartPending=false
        return false,"Teleport failed; Stand Farm will retry on the current server"
    end
    if callOk and requested then
        awaitingTransfer=true
        chain.hops=issuedRecord and issuedRecord.hops or (baseHops+1)
        if issuedRecord then chain.visited=issuedRecord.visited end
        freezeMetrics()
        running=false
        config:Set("StandFarmEnabled",true)
        stoppedOn="Server transfer accepted; one-use automatic resume queued; saved Stand Farm intent remains ON"
        log("INFO",stoppedOn)
        if transferFailed then
            awaitingTransfer=false
            config:Set("StandFarmEnabled",true)
            config:Set("StandFarmRestockPendingItem","")
            if transfer then transfer:Invalidate() end
            if failureConnection then pcall(function() failureConnection:Disconnect() end); failureConnection=nil end
            hopFailureRestartPending=true
            stoppedOn=nil
            scheduleFailedHopRestart()
            return false,"Teleport failed; Stand Farm remains active and will retry"
        end
        return true,"STAND_TRANSFER_REQUESTED"
    end

    config:Set("StandFarmRestockPendingItem","")
    if transfer then transfer:Invalidate() end
    if failureConnection then pcall(function() failureConnection:Disconnect() end); failureConnection=nil end
    local failure = (not callOk and tostring(requested))
        or tostring(hopReason or "ServerHop did not find/accept a different public server")
    if os.clock()-lastHopFailureLogAt>=30 then
        lastHopFailureLogAt=os.clock()
        log("WARN","Shared ServerHop did not transfer: "..failure.."; Stand Farm stays ON and will retry")
    end
    stoppedOn=nil
    return false,failure
end

local function ensureItem(token, name)
    if name=="Lucky Arrow" and config:Get("StandFarmUseLuckyArrow")~=true then
        return false,"Lucky Arrow use is not explicitly enabled"
    end
    if getTool(name) then return true,nil,false end
    if not itemFarm or type(itemFarm.Restock)~="function" then
        return false,"Item Farm shared restock API unavailable"
    end
    if pending or interactionBusy or callbackInFlight>0 or skillInFlight>0 or dialogueGui() then
        return false,"Restock blocked by unresolved interaction"
    end

    local function ownerActive()
        local pity=readPity()
        local limit=tonumber(config:Get("StandFarmPityLimit")) or 0
        return active(token) and not pending and not interactionBusy and not dialogueGui()
            and config:Get("StandFarmAutoRestock")==true and pity~=nil
            and (limit<=0 or pity<limit)
            and (name~="Lucky Arrow" or config:Get("StandFarmUseLuckyArrow")==true)
    end

    local function onDry(currentCount,required,elapsed)
        if not ownerActive() then return false,"Stand Farm owner inactive" end
        local confirmed=inventory:Count(name)
        if confirmed>=required then return "STOCK_CONFIRMED" end
        if storagePendingToken==token then
            -- The receiving server cannot revalidate this one-use approval.
            return "STAND_HOP_RETRY","Waiting for local stock during an approved slot swap"
        end
        log("WARN",("No %s stock progress after %.0fs (%d/%d); trying shared ServerHop")
            :format(name,elapsed,confirmed,required))
        local requested,reason=restockHop(token,name)
        if requested then return "STAND_TRANSFER_REQUESTED" end
        -- A failed/unavailable hop is a retry condition, not a reason to
        -- terminate the Stand Farm owner or its Item Farm collector.
        return "STAND_HOP_RETRY",reason
    end

    local nextStatusAt = os.clock() + 30
    local retries = 0
    while active(token) do
        if getTool(name) then return true,nil,false end
        if not config:Get("StandFarmAutoRestock") then
            if os.clock() >= nextStatusAt then
                nextStatusAt = os.clock() + 30
                log("INFO", "Waiting for " .. name .. " inventory or Auto Restock; Stand Farm remains active")
            end
            task.wait(1)
            continue
        end
        if pending or interactionBusy or callbackInFlight>0 or skillInFlight>0 or dialogueGui() then
            task.wait(0.5)
            continue
        end

        -- Restock must remain independent of the optional Stand toggle.
        local restockCharacter = player.Character
        restockInFlight,restockingItem=restockInFlight+1,name
        local ok,restored,reason=pcall(function()
            return itemFarm:Restock(name,ownerActive,"stand",1,onDry)
        end)
        restockInFlight,restockingItem=math.max(0,restockInFlight-1),nil

        if not active(token) then
            if awaitingTransfer then return false,"STAND_TRANSFER_REQUESTED" end
            return false,stoppedOn or "Stopped"
        end
        if awaitingTransfer then
            return false,"STAND_TRANSFER_REQUESTED"
        end

        local pityNow = readPity()
        local pityLimit = tonumber(config:Get("StandFarmPityLimit")) or 0
        if pityNow ~= nil and pityLimit > 0 and pityNow >= pityLimit then
            return false, "Pity limit"
        end
        if getTool(name) then
            metrics.restocks=(metrics.restocks or 0)+1
            return true,nil,true
        end

        local currentCharacter = player.Character
        local oldHumanoid = restockCharacter and restockCharacter:FindFirstChildWhichIsA("Humanoid")
        local characterChanged = currentCharacter ~= restockCharacter
            or not oldHumanoid or oldHumanoid.Health <= 0
            or reason=="CHARACTER_CHANGED" or reason=="CHARACTER_DEAD"
        if characterChanged then
            respawnFrom = restockCharacter or respawnFrom
            preparedCharacter, worthinessCharacter = nil, nil
            log("WARN", "Character changed during " .. name .. " restock; recovering and retrying without stopping Stand Farm")
            local ready,recoveryReason = prepareCharacter(token)
            if not active(token) then return false,"Stopped" end
            if not ready then
                log("WARN", "Respawn recovery remains pending: " .. tostring(recoveryReason))
                task.wait(1)
            else
                log("INFO", "Character recovered at Xenon safe spot; retrying " .. name .. " restock")
            end
        elseif reason=="ITEM_FARM_STOPPED" or reason=="FARM_MODE_CHANGED"
            or reason=="CONFLICTING_FARM_MODE" then
            return false, tostring(reason)
        else
            retries = retries + 1
            if os.clock() >= nextStatusAt then
                nextStatusAt = os.clock() + 30
                log("WARN", ("Stand Restock is still pending for %s (retry %d): %s")
                    :format(name,retries,tostring(reason or (ok and "pickup not confirmed" or "restock call failed"))))
            end
            task.wait(math.min(5,1 + retries % 5))
        end
    end
    return false,"Stopped"
end

local SPAWNED_STAND_CONSUMABLES = {
    "Mysterious Arrow",
    "Rib Cage of The Saint's Corpse",
    "Rokakaka",
    "Lucky Arrow",
}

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

local function loop(token, mode)
    log("INFO", "Stand Farm started; Stand targets="
        .. (#activeTargets > 0 and table.concat(activeTargets, ", ") or "Any")
        .. "; skin targets=" .. (#activeSkins > 0 and table.concat(activeSkins, ", ") or "Any")
        .. "; consumables=" .. table.concat(activeConsumables, ", "))
    log("INFO", "Keep Valuable Skin=" .. tostring(config:Get("StandFarmKeepValuableSkin"))
        .. "; Keep Any Shiny=" .. tostring(config:Get("StandFarmKeepAnyShiny")))
    log("INFO", "Auto-restock=" .. tostring(config:Get("StandFarmAutoRestock"))
        .. "; pity limit=" .. tostring(config:Get("StandFarmPityLimit")))
    local regularRollSources={}
    for _,name in ipairs(activeConsumables) do
        if name~="Lucky Arrow" then regularRollSources[#regularRollSources+1]=name end
    end
    log("INFO","Roll stock requirement: one selected regular source ("
        ..(#regularRollSources>0 and table.concat(regularRollSources," / ") or "none; Lucky Arrow excluded")
        ..") and one Rokakaka when replacing an equipped Stand; hop checks ignore Lucky Arrow")
    local nextStateStatusAt = os.clock() + 30
    local nextMIHRetryAt = 0
    local function deferMIHRetry(reason,delaySeconds)
        local delay=math.max(5,tonumber(delaySeconds) or 12)
        nextMIHRetryAt=os.clock()+delay
        stoppedOn=nil
        status="Auto MIH waiting; Stand Farm remains active"
        log("WARN","[AutoMIH] "..tostring(reason).."; keeping Stand Farm ON and retrying in "..tostring(delay).."s")
    end
    local outcome
    local authorizedDiscard=nil
    while active(token) do
        local ready, readyReason = prepareCharacter(token)
        if not active(token) then break end
        if not ready then
            task.wait(0.5)
            continue
        end
        local char = getCharacter()
        local stand = readStand()
        local pity = readPity()
        if not char or not stand or pity == nil then
            if os.clock() >= nextStateStatusAt then
                nextStateStatusAt = os.clock() + 30
                log("INFO", "Stand Farm remains active while Character/Stand/pity state replicates")
            end
            task.wait(0.5)
            continue
        end

        local limit = tonumber(config:Get("StandFarmPityLimit")) or 0
        if limit > 0 and pity >= limit then
            stoppedOn = "Pity limit"
            log("INFO", ("Pity protection reached: %d/%d"):format(pity, limit))
            break
        end

        local replace, reason, result
        local requiemTarget
        local authorizedSlotSwap = type(authorizedDiscard)=="table"
            and authorizedDiscard.storageSwap==true
        if authorizedSlotSwap then
            if authorizedDiscard.stand~=stand then
                stoppedOn="Approved slot swap no longer matches the equipped Stand; Rokakaka was not used"
                log("WARN",stoppedOn)
                break
            end
            local liveSwapSkin,liveSwapSkinReason=getSkin(char,token)
            if not active(token) then break end
            if not liveSwapSkin or liveSwapSkin~=authorizedDiscard.skin then
                stoppedOn="Approved slot swap skin could not be re-confirmed; Rokakaka was not used: "
                    ..tostring(liveSwapSkinReason or "skin mismatch")
                log("WARN",stoppedOn)
                break
            end
            replace=true
            log("INFO","Explicit swap approval authorizes one Rokakaka for swapped slot Stand "
                ..tostring(stand).." + "..tostring(liveSwapSkin))
        elseif config:Get("StandFarmAutoRequiem") == true
            and (REQUIEM_EVOLUTIONS[stand] or stand == "Crazy Diamond") then
            -- Use the same authoritative skin/target decision as the startup and reset guards.
            replace, reason, result = shouldReplace(stand, char, token)
            if not active(token) then break end
            if result and result.kind == "requiem_pending" then
                requiemTarget = result.target
            end
        end
        if requiemTarget == "Crazy Diamond Requiem" then
            stoppedOn = "Crazy Diamond Requiem uses Suno's separate four-stage quest (3,000 healing, 40 criminals, 25 villain-Stand players, then Yoshikage Kira). The quest is not auto-completed; no Requiem Arrow was used."
            log("WARN", stoppedOn)
            break
        end

        if requiemTarget then
            if inventory:Count("Requiem Arrow") < 1 then
                if not combatFarm or type(combatFarm.ExchangeRequiemArrow)~="function" then
                    pauseUnavailableRequiemPurchase("Arrowsmith purchase controller is unavailable")
                    continue
                end

                -- Do not restock a purchase-only Mysterious Arrow here. If the
                -- Arrow cannot be bought yet, return to the normal roll path:
                -- that path will collect its selected consumable and Rokakaka.
                local callOk,obtained,exchangeReason=pcall(function()
                    return combatFarm:ExchangeRequiemArrow()
                end)
                if not callOk then
                    exchangeReason=obtained
                    obtained=false
                end
                if not active(token) then break end
                if not obtained or inventory:Count("Requiem Arrow") < 1 then
                    pauseUnavailableRequiemPurchase(exchangeReason or "Arrowsmith did not grant a Requiem Arrow")
                    task.wait(0.15)
                    continue
                end
            end

            local skillReady, skillReason = prepareWorthiness(token)
            if not active(token) then break end
            if not skillReady then
                stoppedOn = "Requiem Arrow prerequisite: " .. tostring(skillReason)
                log("WARN", stoppedOn)
                break
            end

            local used, useReason, recheck = interact(token, "Requiem Arrow", stand, requiemTarget)
            if not active(token) then break end
            if not used then
                if recheck and not pending then
                    log("INFO", "[AutoRequiem] " .. tostring(useReason))
                    continue
                end
                if pending then
                    log("WARN", "Requiem Arrow result is unresolved; waiting without a second activation")
                    if not waitPendingResolution(token, useReason) then break end
                    if readStand() == requiemTarget then continue end
                end
                stoppedOn = "Requiem Arrow evolution was not confirmed; no retry sent: " .. tostring(useReason)
                log("WARN", stoppedOn)
                break
            end
            if readStand() ~= requiemTarget then
                stoppedOn = "Requiem Arrow was consumed but the expected Stand was not confirmed; item remains locked from retry"
                log("WARN", stoppedOn)
                break
            end
            log("INFO", "Requiem evolution confirmed: " .. stand .. " -> " .. requiemTarget)
            continue
        end

        if not authorizedSlotSwap and selectedMIHTarget() and stand == "Whitesnake" then
            if os.clock()<nextMIHRetryAt then
                task.wait(math.min(1,nextMIHRetryAt-os.clock()))
                continue
            end
            if not combatFarm or type(combatFarm.RunPucciGreenBabyQuest)~="function" then
                deferMIHRetry("shared Pucci quest controller is unavailable")
                continue
            end

            if inventory:Count("Green Baby")<1 then
                log("INFO","Auto MIH: opening Pucci Green Baby quest through Dialogue.Pucci RemoteEvent; preserving Whitesnake")
                local babyReady,babyReason=combatFarm:RunPucciGreenBabyQuest()
                if not active(token) then break end
                if not babyReady or inventory:Count("Green Baby")<1 then
                    local retryDelay=tostring(babyReason):find("Pucci turn-in dialogue",1,true) and 5 or 15
                    deferMIHRetry("Pucci Green Baby quest did not complete: "..tostring(babyReason),retryDelay)
                    continue
                end
            end

            log("INFO","Green Baby confirmed in inventory; preparing immediate Whitesnake -> C-Moon evolution")
            local skillReady,skillReason=prepareWorthiness(token)
            if not active(token) then break end
            if not skillReady then
                deferMIHRetry("Green Baby prerequisite: "..tostring(skillReason),15)
                continue
            end

            local evolved,evolveReason=interact(token,"Green Baby","Whitesnake","C-Moon")
            if not active(token) then break end
            if not evolved then
                if pending then
                    log("WARN","Green Baby result is unresolved; waiting for authoritative state without another activation")
                    if not waitPendingResolution(token,evolveReason) then
                        deferMIHRetry("Green Baby result remains unresolved: "..tostring(evolveReason),15)
                        continue
                    end
                    if readStand()=="C-Moon" then continue end
                end
                deferMIHRetry("Green Baby evolution was not confirmed: "..tostring(evolveReason),15)
                continue
            end
            if readStand()~="C-Moon" then
                deferMIHRetry("Green Baby result was not yet confirmed as C-Moon",15)
                continue
            end
            log("INFO","Green Baby evolution confirmed: Whitesnake -> C-Moon")
            nextMIHRetryAt=0
            continue
        end

        if not authorizedSlotSwap and selectedMIHTarget() and stand == "C-Moon" then
            if os.clock()<nextMIHRetryAt then
                task.wait(math.min(1,nextMIHRetryAt-os.clock()))
                continue
            end
            if not combatFarm or type(combatFarm.RunMIHFinal)~="function" then
                deferMIHRetry("Auto MIH final quest controller is unavailable")
                continue
            end

            local dpReady,dpReason=upgradeCmoonDestructivePower(token)
            if not active(token) then break end
            if not dpReady then
                log("WARN","C-Moon Destructive Power upgrade deferred without blocking MIH: "..tostring(dpReason))
            end

            log("INFO","Auto MIH: C-Moon preserved; the shared MIH shop/money stage will buy every missing Saint's Corpse part")
            log("INFO","Auto MIH: starting Heaven's Plan progression")
            local made,mihReason=combatFarm:RunMIHFinal()
            if not active(token) then break end
            if not made or readStand()~="Made in Heaven" then
                deferMIHRetry("Heaven's Plan did not confirm Made in Heaven: "..tostring(mihReason),15)
                continue
            end
            log("INFO","Made in Heaven confirmed; target achieved")
            continue
        end

        if replace == nil then
            if authorizedDiscard and authorizedDiscard.stand==stand then
                -- Carry the user's one-shot DISCARD authorization across a
                -- harmless stock/respawn wait; still revalidated inside interact().
                replace=true
            else
                authorizedDiscard=nil
                replace, reason, result = shouldReplace(stand, char, token)
            end
        end
        if not active(token) then break end
        if reason then
            if result and (result.kind=="target_found" or result.kind=="manual_storage_required") then
                -- A linked installation receives a private Discord decision alongside the in-game popup.
                notifyStorageWebhook("stand_found_pending", {
                    stand=result.stand or stand,
                    skin=result.skin,
                    any_shiny=result.any_shiny == true,
                    valuable=result.valuable == true,
                    desired_skin=result.desired_skin == true,
                    reason=result.kind=="target_found" and "Selected Stand/skin target found; waiting for KEEP/DISCARD"
                        or (result.any_shiny and "Keep Any Shiny matched; waiting for KEEP/DISCARD"
                        or "Keep Valuable Skin matched; waiting for KEEP/DISCARD"),
                })

                local modules=_G.WhiteHubModules
                local ui=modules and modules.UI
                local skinInfo=nil
                if catalog and type(catalog.GetSkinInfo)=="function" and result.skin and result.skin~="None" then
                    local infoOk,info=pcall(catalog.GetSkinInfo,catalog,result.skin,result.stand)
                    if infoOk then skinInfo=info end
                end
                local tier=skinInfo and skinInfo.tier or "Unranked"
                local points=skinInfo and tonumber(skinInfo.totalPoints) or nil
                local shownSkin=result.skin or "Unknown"
                local decision=nil
                local decisionSource=nil
                local remoteDecision=nil
                local remoteRunToken=nil

                if webhook and type(webhook.CreateRemoteDecision)=="function" then
                    local guidOk,generatedRunToken=pcall(function()
                        return game:GetService("HttpService"):GenerateGUID(false)
                    end)
                    if guidOk and type(generatedRunToken)=="string" then
                        remoteRunToken=generatedRunToken
                        local createOk,remote=pcall(webhook.CreateRemoteDecision,webhook,{
                            run_token=remoteRunToken,
                            stand_name=result.stand or stand,
                            skin_name=shownSkin,
                            tier=tier,
                            points=points,
                            -- Pass the local Roblox username explicitly with this decision.
                            reason=result.kind=="target_found" and "Selected target"
                                or (result.any_shiny and "Keep Any Shiny" or "Keep Valuable Skin"),
                        })
                        if createOk and type(remote)=="table" and type(remote.decision_id)=="string" then
                            remoteDecision=remote.decision_id
                        end
                    end
                end

                local promptOk=false
                if ui and type(ui.ShowStandDecision)=="function" then
                    promptOk=pcall(function()
                        ui:ShowStandDecision({
                            stand=result.stand or stand,
                            skin=shownSkin,
                            tier=tier,
                            points=points,
                            reason=result.kind=="target_found" and "Selected target" or
                                (result.any_shiny and "Keep Any Shiny" or "Keep Valuable Skin")
                        },function(choice)
                            if decision==nil and (choice=="keep" or choice=="keep_store" or choice=="discard") then
                                decision=choice
                                decisionSource="local"
                            end
                        end)
                    end)
                end

                if promptOk or remoteDecision then
                    status="Stand Farm waiting for KEEP, KEEP + STORE or DISCARD"
                    log("INFO",remoteDecision
                        and "Protected Stand/skin found; waiting for in-game or private Discord KEEP / KEEP + STORE / DISCARD"
                        or "Stand/skin matched a protected condition; waiting for in-game KEEP / KEEP + STORE / DISCARD")
                    local nextRemotePollAt,polling=0,false
                    local function pollDecision(sender,id,key)
                        local ok,action,state=pcall(sender.PollRemoteDecision,sender,id,key)
                        polling=false
                        -- A local click may have completed the choice while the
                        -- request was waiting. Never close or change a newer prompt.
                        if not active(token) or decision~=nil or remoteDecision~=id or not ok then return end
                        if action=="keep" or action=="keep_store" or action=="discard" then
                            decision,decisionSource=action,"discord"
                            if ui and type(ui.CloseStandDecision)=="function" then
                                pcall(ui.CloseStandDecision,ui)
                            end
                            log("INFO","Private Discord decision received: "..action:upper())
                        elseif state=="expired" or state=="unauthorized" or state=="missing" or state=="unlinked" then
                            remoteDecision=nil
                            log("WARN","Remote Discord decision is no longer available ("..tostring(state).."); the in-game choice remains active")
                        end
                    end
                    while active(token) and decision==nil do
                        task.wait(0.1)
                        if decision==nil and active(token) and not polling and remoteDecision and remoteRunToken
                            and webhook and type(webhook.PollRemoteDecision)=="function"
                            and os.clock()>=nextRemotePollAt then
                            nextRemotePollAt,polling=os.clock()+2,true
                            task.spawn(pollDecision,webhook,remoteDecision,remoteRunToken)
                        end
                    end
                end

                if remoteDecision and decisionSource~="discord" and webhook
                    and type(webhook.CancelRemoteDecision)=="function" then
                    -- The local choice has already won. Retiring the first DM
                    -- should not block the UI on a second HTTP round trip.
                    local sender,id,key=webhook,remoteDecision,remoteRunToken
                    task.spawn(function() pcall(sender.CancelRemoteDecision,sender,id,key) end)
                end

                if decision=="keep" then
                    outcome=result
                    stoppedOn="Stand kept by user: "..tostring(result.stand).." + "..tostring(result.skin)
                    log("INFO",stoppedOn)
                    break
                elseif decision=="keep_store" then
                    local storeResult={
                        stand=result.stand or stand,
                        skin=shownSkin,
                    }
                    local stored,storeReason,slotInfo,needsApproval=StandFarm:StoreProtectedStand(token,storeResult,nil)
                    if not stored and needsApproval and slotInfo then
                        do
                            local slotOptions=type(slotInfo[1])=="table"
                            local approvalSlotInfo=not slotOptions and slotInfo or nil
                            local approvalAction,localWon
                            local prompt=false
                            if ui and type(ui.ShowStandDecision)=="function" then
                                local ok,shown=pcall(ui.ShowStandDecision,ui,{
                                    stand=storeResult.stand,
                                    skin=storeResult.skin,
                                    swap=not slotOptions and slotInfo or nil,
                                    slot_options=slotOptions and slotInfo or nil,
                                },function(action,selectedSlot)
                                    if not active(token) or approvalAction then return end
                                    if action=="replace_slot" and slotOptions then
                                        local matched
                                        if type(selectedSlot)=="table" then
                                            for _,candidate in ipairs(slotInfo) do
                                                if candidate.slot==selectedSlot.slot
                                                    and candidate.display==selectedSlot.display
                                                    and candidate.stand==selectedSlot.stand
                                                    and candidate.skin==selectedSlot.skin
                                                    and candidate.text==selectedSlot.text
                                                    and candidate.tier==selectedSlot.tier
                                                    and candidate.points==selectedSlot.points then
                                                    matched=candidate
                                                    break
                                                end
                                            end
                                        end
                                        if matched then
                                            matched.explicit=true
                                            approvalSlotInfo=matched
                                            approvalAction,localWon=action,true
                                        else
                                            approvalAction,localWon="cancel_store",true
                                            storeReason="Selected slot did not match the verified storage snapshot; the protected Stand remains equipped"
                                        end
                                    elseif action=="replace_slot" or action=="cancel_store" then
                                        approvalAction,localWon=action,true
                                    end
                                end)
                                prompt=ok and shown==true
                            end
                            local guidOk,approvalRunToken=pcall(function()
                                return game:GetService("HttpService"):GenerateGUID(false)
                            end)
                            local approvalId=nil
                            if not approvalAction and guidOk and type(approvalRunToken)=="string"
                                and webhook and type(webhook.CreateRemoteDecision)=="function"
                                and type(webhook.PollRemoteDecision)=="function" then
                                local reason
                                if slotOptions then
                                    reason="No empty slot or verified safe slot is available. Select the exact stored Stand to replace. The selected slot must be confirmed before its current Stand is equipped and removed with one Rokakaka."
                                else
                                    reason="Approve swapping "..tostring(slotInfo.display).." (currently "..tostring(slotInfo.stand).." + "..tostring(slotInfo.skin)..") so "..tostring(storeResult.stand).." + "..tostring(storeResult.skin).." can be stored. The old slot Stand becomes equipped, then one Rokakaka removes it so Stand Farm can continue; this permanently removes the old Stand."
                                end
                                local createOk,approval=pcall(webhook.CreateRemoteDecision,webhook,{
                                    run_token=approvalRunToken,
                                    decision_type="overwrite",
                                    target_slot=not slotOptions and slotInfo.display or nil,
                                    occupied_stand=not slotOptions and slotInfo.stand or nil,
                                    occupied_skin=not slotOptions and slotInfo.skin or nil,
                                    slot_options=slotOptions and slotInfo or nil,
                                    stand_name=storeResult.stand,
                                    skin_name=storeResult.skin,
                                    tier=tier,
                                    points=points,
                                    reason=reason,
                                })
                                if createOk and type(approval)=="table"
                                    and type(approval.decision_id)=="string" and approval.decision_id~=""
                                    and approval.decision_id~=remoteDecision then
                                    approvalId=approval.decision_id
                                end
                            end

                            if approvalId or prompt then
                                log("INFO",slotOptions
                                    and "All occupied storage slots require an explicit choice; waiting for Discord slot selection and SWAP + ROKA approval"
                                    or (tostring(slotInfo.display).." is occupied; waiting for SWAP + ROKA approval (game="..tostring(prompt)..", Discord="..tostring(approvalId~=nil)..")"))
                                local nextApprovalPollAt=0
                                while active(token) and approvalAction==nil do
                                    task.wait(0.1)
                                    if approvalId and not approvalAction and os.clock()>=nextApprovalPollAt then
                                        nextApprovalPollAt=os.clock()+2
                                        local pollOk,action,remoteState,selectedSlot=pcall(
                                            webhook.PollRemoteDecision,
                                            webhook,
                                            approvalId,
                                            approvalRunToken
                                        )
                                        if approvalAction or not active(token) then break end
                                        if pollOk and action=="replace_slot" then
                                            if slotOptions then
                                                local matched
                                                if type(selectedSlot)=="table" then
                                                    for _,candidate in ipairs(slotInfo) do
                                                        if candidate.slot==selectedSlot.slot
                                                            and candidate.display==selectedSlot.display
                                                            and candidate.stand==selectedSlot.stand
                                                            and candidate.skin==selectedSlot.skin
                                                            and candidate.text==selectedSlot.text then
                                                            matched=candidate
                                                            break
                                                        end
                                                    end
                                                end
                                                if matched then
                                                    matched.explicit=true
                                                    approvalSlotInfo=matched
                                                    approvalAction=action
                                                else
                                                    approvalAction="cancel_store"
                                                    storeReason="Selected slot no longer matches the live slot snapshot; the protected Stand remains equipped"
                                                end
                                            else
                                                approvalAction=action
                                            end
                                            if approvalAction=="replace_slot" then
                                                log("INFO","Private Discord slot approval received: "..tostring(approvalSlotInfo.display))
                                            end
                                        elseif pollOk and action=="cancel_store" then
                                            approvalAction=action
                                        elseif pollOk and (remoteState=="expired" or remoteState=="unauthorized"
                                            or remoteState=="missing" or remoteState=="unlinked"
                                            or remoteState=="already_claimed") then
                                            approvalAction="cancel_store"
                                            storeReason="Slot swap approval is no longer available ("..tostring(remoteState).."); the protected Stand remains equipped"
                                        end
                                    end
                                end
                            else
                                storeReason="No swap confirmation available; the protected Stand remains equipped"
                            end

                            if prompt and active(token) and type(ui.CloseStandDecision)=="function" then
                                pcall(ui.CloseStandDecision,ui)
                            end
                            if localWon and approvalId and type(webhook.CancelRemoteDecision)=="function" then
                                task.spawn(function() pcall(webhook.CancelRemoteDecision,webhook,approvalId,approvalRunToken) end)
                            end
                            if approvalAction=="replace_slot" and active(token) then
                                log("INFO","[StoreUI] Revalidating explicitly approved slot "..tostring(approvalSlotInfo and approvalSlotInfo.display))
                                stored,storeReason,slotInfo=StandFarm:StoreProtectedStand(token,storeResult,approvalSlotInfo)
                                log("INFO",("[StoreUI] Approved storage result: stored=%s slot=%s occupied=%s stand=%s skin=%s reason=%s"):format(
                                    tostring(stored),tostring(slotInfo and slotInfo.display),
                                    tostring(slotInfo and slotInfo.occupied),tostring(slotInfo and slotInfo.stand),
                                    tostring(slotInfo and slotInfo.skin),tostring(storeReason)))
                            else
                                stored=false
                                if approvalAction=="cancel_store" then
                                    storeReason="Swap cancelled or expired; the protected Stand remains equipped"
                                end
                            end
                        end
                    end

                    if stored then
                        if slotInfo and slotInfo.occupied then
                            -- The second Discord action explicitly authorizes removing only
                            -- the low-value Stand that was just swapped out of this exact slot.
                            local swapChar=getCharacter()
                            local swappedStand=readStand()
                            if not swapChar or player.Character~=swapChar or swappedStand~=slotInfo.stand then
                                log("WARN","[StoreUI] Post-store Stand check failed: equipped="..tostring(swappedStand).." expected="..tostring(slotInfo.stand))
                                outcome=nil
                                stoppedOn="Protected Stand was stored, but swapped slot Stand could not be confirmed; Rokakaka was not used"
                                log("WARN",stoppedOn)
                                break
                            end
                            local swappedSkin,swappedSkinReason=getSkin(swapChar,token)
                            if not active(token) then break end
                            if not swappedSkin or swappedSkin~=slotInfo.skin then
                                log("WARN","[StoreUI] Post-store skin check failed: equipped skin="..tostring(swappedSkin).." expected="..tostring(slotInfo.skin).." reason="..tostring(swappedSkinReason))
                                outcome=nil
                                stoppedOn="Protected Stand was stored, but swapped slot skin could not be confirmed; Rokakaka was not used: "
                                    ..tostring(swappedSkinReason or "skin mismatch")
                                log("WARN",stoppedOn)
                                break
                            end
                            authorizedDiscard={
                                stand=swappedStand,
                                skin=swappedSkin,
                                storageSwap=true,
                                slot=slotInfo.slot,
                                display=slotInfo.display,
                                storage=manualStorageLastVerified,
                                checkPlainRow=slotInfo.checkPlainRow,
                            }
                            log("INFO","ALLOW SWAP + ROKA verified: protected Stand is stored; one Rokakaka is authorized for "
                                ..tostring(swappedStand).." + "..tostring(swappedSkin))
                        else
                            -- An empty slot needs no Rokakaka; just resume the next roll.
                            authorizedDiscard=nil
                        end
                        outcome=nil
                        reason=nil
                        stoppedOn=nil
                        manualStorageCheckpoint=nil
                        log("INFO","KEEP + STORE confirmed: "..tostring(storeResult.stand).." + "..tostring(storeResult.skin).." saved in "..tostring(slotInfo.display)
                            ..(slotInfo.occupied and "; verifying approved Rokakaka" or "; Stand Farm resumes"))
                        continue
                    end

                    outcome=result
                    stoppedOn="KEEP + STORE stopped: "..tostring(storeReason)
                    log("WARN",stoppedOn)
                    break
                elseif decision=="discard" then
                    -- Explicit DISCARD authorizes exactly one Rokakaka attempt
                    -- for the same equipped Stand/skin. It does not disable
                    -- A-tier+ protection for any future result.
                    authorizedDiscard={stand=result.stand or stand,skin=shownSkin}
                    manualStorageCheckpoint=nil
                    manualStorageLastVerified=nil
                    outcome=nil
                    reason=nil
                    replace=true
                    log("WARN","User chose DISCARD for "..tostring(authorizedDiscard.stand).." + "..tostring(authorizedDiscard.skin).."; one-use Rokakaka removal authorized")
                else
                    -- Missing UI, expired/failed remote prompt or a cancelled runtime must never discard a protected result.
                    outcome=result
                    stoppedOn="Stand decision was not received; preserving equipped result"
                    log("WARN",stoppedOn)
                    break
                end
            else
                outcome = result
                stoppedOn = reason
                log("INFO", reason)
                break
            end
        end

        if replace then
            if stand=="Made in Heaven" then
                log("INFO","Made in Heaven is not selected and has no protected skin; eligible for Rokakaka and reroll")
            end
            -- The empty-Stand branch drains all spawned consumables before the next roll.
            -- Avoid doing that full sweep twice per cycle; missing stock still uses ensureItem.
            local stocked, stockReason, changed
            if not authorizedSlotSwap then
                stocked, stockReason, changed = ensureSelectedConsumable(token)
                if not active(token) then break end
                if not stocked then stoppedOn = stockReason; log("WARN", stockReason); break end
                if changed then continue end
            end

            stocked, stockReason, changed = ensureItem(token, "Rokakaka")
            if not active(token) then break end
            if not stocked then stoppedOn = stockReason; log("WARN", stockReason); break end
            if changed then continue end

            local ok, err = interact(token, "Rokakaka", nil, nil, authorizedDiscard)
            if not active(token) then break end
            local authorizationLabel = type(authorizedDiscard)=="table" and authorizedDiscard.storageSwap==true
                and "ALLOW SWAP + ROKA" or "DISCARD"
            if not ok then
                if pending then
                    log("WARN", "Rokakaka action is still pending; waiting for authoritative result without duplicate use")
                    if not waitPendingResolution(token, err) then break end
                else
                    if authorizedDiscard then
                        stoppedOn=authorizationLabel.." could not be completed safely: "..tostring(err).."; preserving the Stand and stopping to prevent repeated prompts"
                        log("WARN",stoppedOn)
                        break
                    end
                    log("WARN", "Rokakaka preflight interrupted (" .. tostring(err) .. "); rechecking Stand/skin before retry")
                    task.wait(1)
                end
                if not active(token) then break end
                if not authorizedSlotSwap then
                    if authorizedDiscard then break end
                    continue
                end
            end
            if not awaitStand(token, "None", 12) then
                if not active(token) then break end
                if authorizedDiscard then
                    stoppedOn=authorizationLabel.." Rokakaka result was not confirmed; preserving state and stopping without another prompt"
                    log("WARN",stoppedOn)
                    break
                end
                continue
            end
            if authorizedSlotSwap then storagePendingToken=nil end
            authorizedDiscard=nil
            if player.Character == char then
                respawnFrom, preparedCharacter = char, nil
            else
                respawnFrom = nil -- interact/awaitStand already recovered the new Character.
            end
            worthinessCharacter = nil
            log("INFO", "Rokakaka result confirmed; waiting for respawn recovery if not already completed")
        else
            local beforeStand = readStand()
            if beforeStand ~= "None" then
                stoppedOn = "Unexpected Stand state"
                log("WARN", stoppedOn)
                break
            end
            local swept,sweepReason=collectSpawnedConsumables(token)
            if not active(token) then break end
            if not swept then
                stoppedOn="Auto Restock spawned-consumable sweep failed: "..tostring(sweepReason)
                log("WARN",stoppedOn)
                break
            end
            local stocked, stockReason, changed, consumable = ensureSelectedConsumable(token)
            if not active(token) then break end
            if not stocked then stoppedOn = stockReason; log("WARN", stockReason); break end
            if changed then continue end

            local skillReady, skillReason = true, nil
            if ALLOWED_CONSUMABLES[consumable] then
                skillReady, skillReason = prepareWorthiness(token)
            end
            if not active(token) then break end
            if not skillReady then
                stoppedOn = skillReason
                log("WARN", skillReason)
                break
            end

            local ok, err = interact(token, consumable)
            if not active(token) then break end
            if not ok then
                if pending then
                    log("WARN", consumable .. " action is still pending; waiting for server confirmation without duplicate use")
                    if not waitPendingResolution(token, err) then break end
                else
                    log("WARN", consumable .. " preflight interrupted (" .. tostring(err) .. "); rechecking state before retry")
                    task.wait(1)
                end
                if not active(token) then break end
                continue
            end
            local obtained = readStand()
            if not obtained or obtained == "None" then
                if not awaitStand(token, function(value) return value ~= nil and value ~= "None" end, 15) then
                    if not active(token) then break end
                    continue
                end
                obtained = readStand()
            end
            if not obtained or obtained == "None" then
                task.wait(0.5)
                continue
            end
            rolls = rolls + 1
            metrics.rolls = (metrics.rolls or 0) + 1
            metrics.lastStand = obtained
            local shortName = consumable == "Mysterious Arrow" and "Arrow"
                or (consumable == "Lucky Arrow" and "Lucky Arrow" or "Rib")
            log("INFO", ("%s result %d: %s | pity=%s"):format(
                shortName, rolls, tostring(obtained), tostring(readPity())))
            desummonAfterRoll(token,obtained)
            if not active(token) then break end
            -- The item and Stand result are already confirmed. Do not add a fixed post-roll sleep.
        end
    end
    if runToken == token then
        freezeMetrics()
        running = false
        if hopFailureRestartPending then
            config:Set("StandFarmEnabled", true)
            config:Set("StandFarmRestockPendingItem","")
            stoppedOn = nil
            log("INFO","ServerHop failed after request acceptance; Stand Farm remains ON and its worker will restart")
        elseif awaitingTransfer then
            config:Set("StandFarmEnabled", true)
            log("INFO","Stand Farm worker handed off to the queued rejoin; saved toggle remains ON")
        else
            local completed = storagePendingToken==token or stoppedOn=="Pity limit"
                or (outcome and (outcome.kind=="target_found" or outcome.kind=="manual_storage_required"))
            if completed then
                config:Set("StandFarmEnabled", false)
                if combatFarm and type(combatFarm.ReleaseStandFarmItemPause)=="function" then
                    pcall(function() combatFarm:ReleaseStandFarmItemPause() end)
                end
                if not stoppedOn then stoppedOn="Stand Farm requirement reached" end
                if storagePendingToken==token then
                    log("WARN","Storage or removal is unconfirmed; automatic retry disabled. Check the equipped Stand and slot")
                else
                    log("INFO","Stand Farm completed a configured requirement; toggle OFF")
                end
                notifyCompletion(token, outcome)
            elseif config:Get("StandFarmEnabled")==true then
                config:Set("StandFarmEnabled",true)
                stoppedOn=nil
                log("WARN","Stand Farm worker ended without user Stop or a completion requirement; saved toggle remains ON and guarded retry is scheduled")
                queueResume(5)
            end
        end
    end
end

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
