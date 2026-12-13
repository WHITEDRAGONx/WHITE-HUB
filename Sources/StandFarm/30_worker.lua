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

