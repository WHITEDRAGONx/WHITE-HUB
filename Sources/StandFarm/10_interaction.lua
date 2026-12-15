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

