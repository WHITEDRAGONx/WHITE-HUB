-- HELPER FUNCTIONS
-- =============================================

local function useMove(move)
    local char = _movement:GetCharacter()
    if not char then return end
    if move == "m1" or move == "m2" then
        local remoteFunc = char:FindFirstChild("RemoteFunction")
        if remoteFunc then
            auditedInvoke(remoteFunc, "Attack", move)
        end
    elseif typeof(move) == "Enum" then
        local remoteEvent = char:FindFirstChild("RemoteEvent")
        if remoteEvent then
            auditedFire(remoteEvent, "InputBegan", { Input = move })
        end
    end
end

local function equipStand()
    local char = _movement:GetCharacter()
    if not char then return false end
    return ensureStandSummoned(char)
end

local function getNPCHealthState(npc)
    if not npc or not npc.Parent then
        return nil, "despawned"
    end

    -- YBA NPCs expose their authoritative combat health through a custom Health
    -- Value. Xenon V5 relied on this value instead of Humanoid.Health. The
    -- Humanoid may enter a death/ragdoll state before YBA has actually credited
    -- the kill, so prefer Health.Value whenever it exists.
    local healthValue = npc:FindFirstChild("Health")
    if healthValue then
        local hp = tonumber(healthValue.Value)
        if hp ~= nil then
            return hp, "HealthValue"
        end
    end

    local hum = npc:FindFirstChildWhichIsA("Humanoid")
    if hum then
        return tonumber(hum.Health), "Humanoid"
    end

    return nil, "unknown"
end

local function isNPCAlive(npc)
    if not npc or not npc.Parent then return false end
    local hp = getNPCHealthState(npc)
    if hp ~= nil then
        return hp > 0
    end
    return npc:FindFirstChild("HumanoidRootPart") ~= nil
end

local function getClosestNPC(npcName, excludeTarget)
    local closest = nil
    local closestDist = math.huge
    local hrp = _movement:GetCharacter("HumanoidRootPart")
    if not hrp then return nil end

    local living = workspace:FindFirstChild("Living")
    if not living then return nil end

    for _, npc in pairs(living:GetChildren()) do
        if npc ~= excludeTarget and npc.Name == npcName and isNPCAlive(npc) then
            local npcHRP = npc:FindFirstChild("HumanoidRootPart")
            if npcHRP then
                local dist = (hrp.Position - npcHRP.Position).Magnitude
                if dist < closestDist then
                    closestDist = dist
                    closest = npc
                end
            end
        end
    end
    return closest
end

local function normalizeCombatName(value)
    return tostring(value or ""):lower():gsub("%s*%[lvl%.?%s*%d+%+?%]%s*", "")
        :gsub("[^%w]", "")
end

local function getClosestNPCByAliases(names, excludeTarget)
    local wanted = {}
    if type(names) == "string" then names = {names} end
    for _, name in ipairs(names or {}) do
        local normalized=normalizeCombatName(name)
        if normalized~="" then wanted[normalized] = true end
    end

    local hrp = _movement and _movement:GetCharacter("HumanoidRootPart")
    if not hrp then return nil end

    local closest, closestDist, closestSource = nil, math.huge, nil
    local visited = {}
    local function consider(npc, source)
        if not npc or npc==excludeTarget or visited[npc] then return end
        visited[npc]=true
        if not npc:IsA("Model") or not wanted[normalizeCombatName(npc.Name)] then return end
        -- XenonLock requires the same live rig parts used by killTarget.
        local root=npc:FindFirstChild("HumanoidRootPart")
        local humanoid=npc:FindFirstChildWhichIsA("Humanoid")
        if not root or not humanoid or not isNPCAlive(npc) then return end
        local distance=(hrp.Position-root.Position).Magnitude
        if distance<closestDist then
            closest,closestDist,closestSource=npc,distance,source
        end
    end

    -- Keep the original fast path: most YBA enemies are direct children of Living.
    local living=workspace:FindFirstChild("Living")
    if living then
        for _,npc in ipairs(living:GetChildren()) do
            consider(npc,"Workspace.Living")
        end
        -- Some quest/boss models are nested beneath Living instead of being direct children.
        if not closest then
            local scanned=0
            for _,npc in ipairs(living:GetDescendants()) do
                scanned=scanned+1
                if scanned>2500 then break end
                consider(npc,"Workspace.Living descendants")
            end
        end
    end

    -- Quest NPCs can be parented under Dialogues rather than Living. Search only
    -- when the fast Living lookup failed, and accept exact normalized aliases only.
    if not closest then
        for _,folderName in ipairs({"Dialogues","NPCs"}) do
            local folder=workspace:FindFirstChild(folderName)
            if folder then
                local scanned=0
                for _,npc in ipairs(folder:GetDescendants()) do
                    scanned=scanned+1
                    if scanned>2500 then break end
                    consider(npc,"Workspace."..folderName)
                end
                if closest then break end
            end
        end
    end

    return closest,closestSource
end

local function isTokenActive(token, expectedMode)
    if stopRequested or token ~= runId then return false end
    if expectedMode and activeMode ~= expectedMode then return false end

    -- Extra safety: even if a UI callback ever fails, the persisted toggle state
    -- can still stop an old worker on the next frame.
    if _config then
        if activeMode == "NPC" and _config:Get("NPCFarmEnabled") ~= true then
            return false
        end
        if activeMode == "Quest" and _config:Get("QuestFarmEnabled") ~= true then
            return false
        end
        if activeMode == "StandFarm" then
            if _config:Get("StandFarmEnabled")~=true
                or (_config:Get("StandFarmAutoRequiem")~=true and _config:Get("StandFarmAutoMIH")~=true)
                or _config:Get("FarmEnabled")==true
                or _config:Get("NPCFarmEnabled")==true
                or _config:Get("QuestFarmEnabled")==true
                or _config:Get("AutoPrestige")==true then
                return false
            end
        end
        if activeMode == "DioHeaven" then
            if _config:Get("DioHeavenFarmEnabled")~=true
                or _config:Get("FarmEnabled")==true
                or _config:Get("NPCFarmEnabled")==true
                or _config:Get("QuestFarmEnabled")==true
                or _config:Get("AutoPrestige")==true
                or _config:Get("StandFarmEnabled")==true then
                return false
            end
        end
        if activeMode == "PlayerTarget" then
            -- Another character-controlling worker was enabled: end the target lock.
            if _config:Get("NPCFarmEnabled")==true or _config:Get("QuestFarmEnabled")==true
                or _config:Get("AutoPrestige")==true then
                return false
            end
        end
        if activeMode == "AutoPrestige" then
            local env=getgenv and getgenv() or _G
            if _config:Get("AutoPrestige")~=true or env.AutoPrestigeEnabled~=true
                or _config:Get("FarmEnabled")==true
                or _config:Get("NPCFarmEnabled")==true
                or _config:Get("QuestFarmEnabled")==true
                or _config:Get("StandFarmEnabled")==true then
                return false
            end
        end
    end
    return true
end

-- Forward declaration: killTarget waits for QuestProgress credit before the
-- concrete readQuestState implementation later in this module.
local readQuestState
local runPromptDialogueFast

local function waitToken(seconds, token, expectedMode)
    local deadline = tick() + seconds
    while tick() < deadline do
        if not isTokenActive(token, expectedMode) then return false end
        task.wait(math.min(0.05, math.max(0, deadline - tick())))
    end
    return true
end

-- Build: R11-NO-DAMAGE-MELEE-FALLBACK
-- =============================================
-- COMBAT CORE (Xenon V5 style)
-- =============================================
local function killTarget(targetName, token, onStep, fixedTarget, targetKind, targetPlayer)
    targetKind=targetKind or "NPC"
    local target = fixedTarget or getClosestNPC(targetName)
    if not target then
        moduleLog("INFO", "[CombatFarm] No alive target found: " .. targetName)
        return false
    end

    local character = _movement:GetCharacter()
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    local ownerHumanoid = character and character:FindFirstChildWhichIsA("Humanoid")
    local remoteFunc = character and character:FindFirstChild("RemoteFunction")
    if not character or not hrp or not remoteFunc then
        return false
    end

    local oldPos = hrp.CFrame
    local trackedTargetHumanoid = target:FindFirstChildWhichIsA("Humanoid")
    local questProgressBefore, questMaxBefore = nil, nil
    local isAutoPrestigeVampire = activeMode == "AutoPrestige" and targetName == "Vampire"
    local isAutoPrestigeNPCCombat = activeMode == "AutoPrestige" and targetKind ~= "Player"
    if activeMode == "Quest" or activeMode == "StandFarm" or isAutoPrestigeVampire then
        questProgressBefore, questMaxBefore = readQuestState()
    end

    local hasStand = _inventory:HasStand()
    if hasStand then
        ensureStandSummoned(character)
    end

    local standMorph = hasStand and character:FindFirstChild("StandMorph") or nil
    local standPart = standMorph and (standMorph:FindFirstChild("HumanoidRootPart") or standMorph.PrimaryPart) or nil
    local standCameraLogged = false
    local function focusStandCamera(cameraTarget)
        if activeMode ~= "AutoPrestige" then return end
        local subject = (isAutoPrestigeVampire and cameraTarget and cameraTarget.Parent)
            and cameraTarget or standPart
        if not subject or not subject.Parent then return end
        local camera = workspace.CurrentCamera
        if not camera then return end
        if camera.CameraSubject ~= subject or camera.CameraType ~= Enum.CameraType.Custom then
            local ok = pcall(function()
                camera.CameraType = Enum.CameraType.Custom
                camera.CameraSubject = subject
            end)
            if ok and not standCameraLogged then
                standCameraLogged = true
                moduleLog("INFO", isAutoPrestigeVampire
                    and "[CombatFarm][AutoPrestige] Camera locked to Vampire NPC root."
                    or "[CombatFarm][AutoPrestige] Camera locked to Stand root.")
            end
        end
    end

    local focusCam = character:FindFirstChild("FocusCam")
    local createdFocusCam = false
    local previousFocusValue = focusCam and focusCam.Value or nil
    if not focusCam then
        focusCam = Instance.new("ObjectValue")
        focusCam.Name = "FocusCam"
        focusCam.Parent = character
        createdFocusCam = true
    end

    -- Player targets use the same underground owner hold as NPC Farm: the Stand stays at
    -- the target and the real body hovers 35 studs below it, so the Stand is never too far from its owner.
    _movement:SetNoclip(true)
    local safeYOffset = (targetName == "The Idol") and 35 or -35
    local lastStatusLogAt=tick()+30
    local killed = false
    local targetDisappeared = false
    local ownerCharacterLost = false
    local lastKnownHp, hpSource = getNPCHealthState(target)
    local lastDamageAt = tick()
    local previousHp = lastKnownHp
    local missingPartsSince = nil
    local attackCallsInFlight = 0
    -- One M1 request at a time for every target. NPC fights no longer overlap
    -- two InvokeServer calls while the client is still waiting on the first.
    local maxAttackCallsInFlight = 1
    local playerMeleeFallback = targetKind ~= "Player" and not hasStand
    local nextSkillAt = 0
    local skillIndex = 1
    local perSkillLastUse = {}
    local closeCastUntil = 0
    local closeCastKey = nil
    local nextM1At = 0
    local suppressM1Until = 0
    local lastSkillCastAt = -math.huge
    local closeCastWasActive = false
    local standGraceUntil = hasStand and (tick() + 1.25) or 0
    local meleeFallbackGraceUntil = 0
    local skillLogSeen = {}
    local onStepDone = false
    local nextOnStepAt = 0
    local hamonChargeActive = false
    local hamonMissingLogged = false
    local hamonPulseInFlight = false
    local nextHamonWarningLogAt = 0

    -- Match the original AutoPrestige HamonCharge routine: while Hamon is at or
    -- below getgenv().HamonCharge, repeatedly assign Hamon Breathing to L and
    -- send InputBegan(L). Keep the pulse asynchronous so it cannot stall XenonLock.
    -- L remains separate from the Stand skill key G.
    local function maintainAutoPrestigeHamonCharge()
        if not isAutoPrestigeNPCCombat or hamonPulseInFlight then return end

        local stats = Player:FindFirstChild("PlayerStats")
        local spec = stats and stats:FindFirstChild("Spec")
        if not spec or tostring(spec.Value) ~= "Hamon (William Zeppeli)" then return end

        local hamon = character:FindFirstChild("Hamon")
        local hamonValue = hamon and tonumber(hamon.Value)
        if hamonValue == nil then
            if not hamonMissingLogged then
                hamonMissingLogged = true
                moduleLog("WARN", "[CombatFarm][AutoPrestige][Hamon] Hamon meter is not replicated on Character; charging will retry when it appears.")
            end
            return
        end

        local env = getgenv and getgenv() or _G
        local threshold = tonumber(env.HamonCharge) or 90
        if hamonValue > threshold then
            if hamonChargeActive then
                hamonChargeActive = false
                moduleLog("INFO", ("[CombatFarm][AutoPrestige][Hamon] Charge threshold reached | Hamon=%s | threshold=%s")
                    :format(tostring(hamonValue), tostring(threshold)))
            end
            return
        end

        local remoteFunction = character:FindFirstChild("RemoteFunction") or remoteFunc
        local remoteEvent = character:FindFirstChild("RemoteEvent")
        if not remoteFunction or not remoteEvent then return end

        hamonPulseInFlight = true
        task.spawn(function()
            local bindOk, bindErr = pcall(function()
                auditedInvoke(remoteFunction, "AssignSkillKey", {
                    Type = "Spec",
                    Key = "Enum.KeyCode.L",
                    Skill = "Hamon Breathing",
                })
            end)
            if not bindOk then
                hamonPulseInFlight = false
                if tick() >= nextHamonWarningLogAt then
                    nextHamonWarningLogAt = tick() + 2
                    moduleLog("WARN", "[CombatFarm][AutoPrestige][Hamon] AssignSkillKey(L) failed; retrying: " .. tostring(bindErr))
                end
                return
            end

            local inputOk, inputErr = pcall(function()
                auditedFire(remoteEvent, "InputBegan", { Input = Enum.KeyCode.L })
            end)
            hamonPulseInFlight = false

            if inputOk then
                if not hamonChargeActive then
                    hamonChargeActive = true
                    moduleLog("INFO", ("[CombatFarm][AutoPrestige][Hamon] Legacy charge pulse active | key=L | Hamon=%s | threshold=%s")
                        :format(tostring(hamonValue), tostring(threshold)))
                end
            elseif tick() >= nextHamonWarningLogAt then
                nextHamonWarningLogAt = tick() + 2
                moduleLog("WARN", "[CombatFarm][AutoPrestige][Hamon] InputBegan(L) failed; retrying: " .. tostring(inputErr))
            end
        end)
    end

    moduleLog("INFO", ("[CombatFarm][XenonLock] Locked %s | hp=%s source=%s stand=%s"):format(
        tostring(targetName), tostring(lastKnownHp), tostring(hpSource), tostring(getCurrentStandName())
    ))
    if _remoteAudit then
        _remoteAudit:Stage("CombatFarm","TARGET_LOCKED",{
            target=tostring(targetName),
            kind=tostring(targetKind),
            hp=tostring(lastKnownHp),
            hpSource=tostring(hpSource),
            stand=tostring(getCurrentStandName())
        })
    end

    -- AutoPrestige combat has no elapsed-time kill deadline. Keep XenonLock
    -- attacking until death/despawn is confirmed or the user cancels the mode.
    while isTokenActive(token) do
        maintainAutoPrestigeHamonCharge()
        if targetKind == "Player" then
            local ownerHealthNow = ownerHumanoid and tonumber(ownerHumanoid.Health)
            if Player.Character ~= character or not character.Parent or not hrp.Parent
                or (ownerHealthNow ~= nil and ownerHealthNow <= 0) then
                ownerCharacterLost = true
                moduleLog("WARN", "[CombatFarm][PlayerTarget] Local character died/replaced; ending this lock.")
                break
            end
        end
        if isAutoPrestigeVampire then
            local currentCharacter = Player.Character
            local ownerHealth = ownerHumanoid and tonumber(ownerHumanoid.Health)
            if currentCharacter ~= character or not character.Parent or not hrp.Parent
                or (ownerHealth ~= nil and ownerHealth <= 0) then
                ownerCharacterLost = true
                moduleLog("WARN", "[CombatFarm][AutoPrestige] Local character died/respawned; ending this Vampire lock without counting a kill.")
                break
            end
        end

        if tick()>=lastStatusLogAt then
            lastStatusLogAt=tick()+30
            local currentHp,currentSource=getNPCHealthState(target)
            moduleLog("INFO",("[CombatFarm][AutoPrestige] Still fighting %s | hp=%s source=%s; no combat timeout.")
                :format(tostring(targetName),tostring(currentHp),tostring(currentSource)))
        end
        if targetKind == "Player" and targetPlayer and targetPlayer.Character ~= target then
            killed = trackedTargetHumanoid ~= nil and trackedTargetHumanoid.Health <= 0
            break
        end
        if not target or not target.Parent then
            if targetKind == "Player" then
                killed = trackedTargetHumanoid ~= nil and trackedTargetHumanoid.Health <= 0
            elseif isAutoPrestigeVampire then
                -- A removed NPC is not proof of a credited kill. Some YBA spawns
                -- disappear/stream out while their replicated Health.Value is > 0.
                targetDisappeared = true
            else
                killed = true
            end
            break
        end

        local hp, source = getNPCHealthState(target)
        if hp ~= nil then
            lastKnownHp = hp
            hpSource = source
            if previousHp ~= nil and hp < previousHp - 0.001 then
                lastDamageAt = tick()
            end
            previousHp = hp
            if hp <= 0 then
                task.wait(0.215)
                killed = true
                break
            end
        end

        local enemyHRP = target:FindFirstChild("HumanoidRootPart")
        local enemyHumanoid = target:FindFirstChildWhichIsA("Humanoid")
        if not enemyHRP or not enemyHumanoid then
            if not missingPartsSince then missingPartsSince = tick() end
            if tick() - missingPartsSince > 1.0 then
                local currentHp = getNPCHealthState(target)
                if currentHp ~= nil and currentHp <= 0 then
                    killed = true
                    break
                elseif not target.Parent then
                    if targetKind == "Player" then
                        killed = trackedTargetHumanoid ~= nil and trackedTargetHumanoid.Health <= 0
                    elseif isAutoPrestigeVampire then
                        targetDisappeared = true
                    else
                        killed = true
                    end
                    break
                end
                missingPartsSince = tick()
            end
            task.wait(0.03)
            continue
        end
        missingPartsSince = nil

        -- Vampire follows the same NPC Farm CFrame movement branch below.

        if focusCam and focusCam.Parent then
            focusCam.Value = enemyHRP
        end

        if hasStand then
            local _, summonRequested = ensureStandSummoned(character)
            if summonRequested then
                -- A manual desummon should be recovered immediately. Keep the
                -- player underground while replication catches up; do not enter
                -- melee fallback just because the Stand was temporarily absent.
                playerMeleeFallback = false
                standGraceUntil = tick() + 1.35
            end
            if not standPart or not standPart.Parent then
                standMorph = character:FindFirstChild("StandMorph")
                standPart = standMorph and (standMorph:FindFirstChild("HumanoidRootPart") or standMorph.PrimaryPart) or nil
            end
        end

        local standCF = enemyHRP.CFrame - enemyHRP.CFrame.LookVector * 1.1
        if standPart and standPart.Parent then
            standPart.CFrame = standCF
            if activeMode == "AutoPrestige" and focusCam and focusCam.Parent then
                focusCam.Value = standPart
            end
            focusStandCamera(standPart)
        end

        -- IMPORTANT: do NOT move the player into melee range just because the
        -- Stand has not dealt damage recently. Time-stop, invulnerability,
        -- ragdoll and other YBA states can legitimately pause damage and made
        -- the old detector pull the player out of the safe underground position.
        -- Player melee positioning is now used only when the account has no Stand
        -- (plus temporary CLOSE AOE casts below).

        local closeCasting = tick() < closeCastUntil
        if closeCastWasActive and not closeCasting then
            -- CLOSE AOE is only a temporary hitbox reposition. Always return
            -- underground after the cast even if melee fallback had previously
            -- activated; it may re-enable later only after a fresh no-damage test.
            closeCastKey = nil
            playerMeleeFallback = not hasStand
            lastDamageAt = tick()
            meleeFallbackGraceUntil = tick() + 1.75
        end
        closeCastWasActive = closeCasting
        do
            if closeCasting or playerMeleeFallback then
                -- Player-centered hitboxes/AOE need the character itself close to an NPC.
                local nearCF = enemyHRP.CFrame - enemyHRP.CFrame.LookVector * 2.0
                hrp.CFrame = CFrame.lookAt(nearCF.Position, enemyHRP.Position)
            elseif standPart and standPart.Parent then
                hrp.CFrame = standCF + standCF.LookVector * -2.5 + Vector3.new(0, safeYOffset, 0)
            elseif hasStand then
                -- Hold the real body at its saved safe position while Stand summon/replication is pending.
                hrp.CFrame = oldPos
            else
                hrp.CFrame = enemyHRP.CFrame - enemyHRP.CFrame.LookVector * 2.3 + Vector3.new(0, safeYOffset, 0)
            end
            pcall(function()
                hrp.AssemblyLinearVelocity = Vector3.zero
                hrp.AssemblyAngularVelocity = Vector3.zero
            end)
        end

        -- Optional AutoPrestige-specific step hook, used only by progression
        -- branches that must service a quest giver while a target is alive.
        if type(onStep)=="function" and not onStepDone and tick()>=nextOnStepAt then
            nextOnStepAt=tick()+0.25
            local callbackOk,finished=pcall(onStep,target,character)
            if callbackOk and finished==true then
                onStepDone=true
            elseif not callbackOk then
                moduleLog("WARN","[CombatFarm][AutoPrestige] Step callback failed: "..tostring(finished))
            end
        end

        -- Auto Skills are checked before M1. If no skills are enabled, preserve
        -- the original full-speed M1 spam exactly. If skills are enabled, create
        -- tiny input windows so a skill is not starved by continuous M1 requests.
        local skills = _config:Get("AutoSkills")
        local hasAutoSkills = type(skills) == "table" and #skills > 0
        local castedSkillThisFrame = false

        if hasAutoSkills and tick() >= nextSkillAt then
            if skillIndex > #skills then skillIndex = 1 end
            local sk = tostring(skills[skillIndex])
            skillIndex = skillIndex + 1
            local keyCode = Enum.KeyCode[sk]
            local since = tick() - (perSkillLastUse[sk] or 0)
            if keyCode and since >= 2.0 then
                local profile = getSkillProfile(sk)
                perSkillLastUse[sk] = tick()
                lastSkillCastAt = tick()
                nextSkillAt = tick() + 0.28
                castedSkillThisFrame = true

                local skillWindow = 0.18
                if profile and profile.closeCast then
                    local hold = profile.hold or 0.28
                    closeCastKey = sk
                    closeCastUntil = tick() + hold
                    closeCastWasActive = true
                    skillWindow = math.max(skillWindow, hold)
                    -- Prevent the generic no-damage detector from converting this
                    -- temporary AOE reposition into permanent melee fallback.
                    lastDamageAt = tick()
                    playerMeleeFallback = not hasStand
                    meleeFallbackGraceUntil = closeCastUntil + 1.75
                    do
                        local nearCF = enemyHRP.CFrame - enemyHRP.CFrame.LookVector * 1.8
                        hrp.CFrame = CFrame.lookAt(nearCF.Position, enemyHRP.Position)
                        pcall(function()
                            hrp.AssemblyLinearVelocity = Vector3.zero
                            hrp.AssemblyAngularVelocity = Vector3.zero
                        end)
                    end
                end

                if not skillLogSeen[sk] then
                    skillLogSeen[sk] = true
                    moduleLog("INFO", ("[CombatFarm][Skill] Casting %s%s"):format(
                        tostring(sk), (profile and profile.closeCast) and " [CLOSE AOE]" or ""
                    ))
                end
                suppressM1Until = tick() + skillWindow
                task.spawn(function() pcall(function() useMove(keyCode) end) end)
            else
                nextSkillAt = tick() + 0.08
            end
        end

        local standReadyForVampire = true
        if isAutoPrestigeVampire and hasStand then
            local stateReady = summonedState(character)
            standReadyForVampire = stateReady == true and standPart ~= nil and standPart.Parent ~= nil
        end
        local canM1 = not castedSkillThisFrame
            and tick() >= suppressM1Until
            and tick() >= nextM1At
            and standReadyForVampire
        if canM1 and attackCallsInFlight < maxAttackCallsInFlight then
            attackCallsInFlight = attackCallsInFlight + 1
            -- NPC M1 pacing is capped near 8.3 calls/sec; PvP keeps its
            -- previous 0.075s cadence. This also throttles the no-skill path.
            nextM1At = tick() + (targetKind == "Player" and 0.075 or 0.12)
            task.spawn(function()
                pcall(function() auditedInvoke(remoteFunc, "Attack", "m1") end)
                attackCallsInFlight = math.max(0, attackCallsInFlight - 1)
            end)
        end

        task.wait()
    end

    if isAutoPrestigeVampire and (killed or targetDisappeared) then
        -- Vampire progress is the authoritative proof for this AFK loop. Do not
        -- rotate to another spawn merely because the old NPC model vanished.
        local beforeProgress = tonumber(questProgressBefore)
        local beforeMax = tonumber(questMaxBefore)
        local credited = false
        if beforeProgress ~= nil and type(readQuestState) == "function" then
            local creditDeadline = tick() + 0.90
            repeat
                local progress, maxProgress = readQuestState()
                progress = tonumber(progress)
                maxProgress = tonumber(maxProgress)
                local sameQuest = maxProgress ~= nil and maxProgress > 0
                    and (beforeMax == nil or beforeMax <= 0 or maxProgress == beforeMax)
                if sameQuest and progress ~= nil and progress > beforeProgress then
                    credited = true
                    moduleLog("INFO", ("[CombatFarm][AutoPrestige] Vampire kill credit confirmed | progress=%s/%s")
                        :format(tostring(progress), tostring(maxProgress)))
                    break
                end
                task.wait(0.05)
            until tick() >= creditDeadline or not isTokenActive(token, "AutoPrestige")
        end
        if credited then
            killed = true
        else
            killed = false
            local currentProgress, currentMax = readQuestState()
            moduleLog("WARN", ("[CombatFarm][AutoPrestige] Vampire target ended without quest credit (before=%s/%s now=%s/%s); not counting it as a kill.")
                :format(tostring(questProgressBefore), tostring(questMaxBefore),
                    tostring(currentProgress), tostring(currentMax)))
        end
    end

    if killed and activeMode == "Quest" and isTokenActive(token, "Quest") then
        -- Confirm the server-side quest credit, but do NOT wait for an automatic
        -- DialogueGui here. DialogueAnalyzer/logs proved Dio/Jotaro's completion
        -- page is created only after interacting with the quest NPC again.
        local settleDeadline = tick() + 0.65
        while tick() < settleDeadline and isTokenActive(token, "Quest") do
            local progress, maxProgress = readQuestState()
            local credited = progress ~= questProgressBefore
                or maxProgress ~= questMaxBefore
                or ((maxProgress or 0) > 0 and (progress or 0) >= (maxProgress or 0))

            if credited then
                moduleLog("INFO", ("[CombatFarm][XenonLock] Kill credited | progress=%s/%s"):format(
                    tostring(progress), tostring(maxProgress)
                ))
                if (maxProgress or 0) > 0 and (progress or 0) >= (maxProgress or 0) then
                    -- The combat position is ~35 studs under the victim. Park on
                    -- the real safe spot immediately so gravity cannot drop the
                    -- character into the void while the quest is being turned in.
                    goToSafeSpot("Quest objective complete; preparing instant turn-in")
                end
                break
            end
            task.wait(0.005)
        end
    elseif killed then
        task.wait(0.15)
    end

    local chainedToNext = false
    local questFinishedNow = false
    if killed and (activeMode == "Quest" or activeMode == "StandFarm" or isAutoPrestigeVampire) then
        local progress, maxProgress = readQuestState()
        questFinishedNow = ((maxProgress or 0) > 0 and (progress or 0) >= (maxProgress or 0))
    end

    if killed and targetKind ~= "Player" and activeMode ~= "StandFarm" and activeMode ~= "DioHeaven"
        and token == runId and isTokenActive(token) and not questFinishedNow then
        local nextTarget = getClosestNPC(targetName, target)
        local nextHRP = nextTarget and nextTarget:FindFirstChild("HumanoidRootPart")
        if nextTarget and nextHRP and hrp and hrp.Parent then
            if focusCam and focusCam.Parent then
                focusCam.Value = nextHRP
            end

            if hasStand then
                local _, summonRequested = ensureStandSummoned(character)
                if summonRequested then
                    playerMeleeFallback = false
                    standGraceUntil = tick() + 1.35
                end
                standMorph = character:FindFirstChild("StandMorph")
                standPart = standMorph and (standMorph:FindFirstChild("HumanoidRootPart") or standMorph.PrimaryPart) or nil
            end

            local nextStandCF = nextHRP.CFrame - nextHRP.CFrame.LookVector * 1.1
            if standPart and standPart.Parent then
                standPart.CFrame = nextStandCF
                if activeMode == "AutoPrestige" and focusCam and focusCam.Parent then
                    focusCam.Value = standPart
                end
                focusStandCamera(standPart)
            end

            if playerMeleeFallback then
                local nearCF = nextHRP.CFrame - nextHRP.CFrame.LookVector * 2.0
                hrp.CFrame = CFrame.lookAt(nearCF.Position, nextHRP.Position)
            elseif standPart and standPart.Parent then
                hrp.CFrame = nextStandCF + nextStandCF.LookVector * -2.5 + Vector3.new(0, safeYOffset, 0)
            elseif hasStand then
                hrp.CFrame = oldPos
            else
                hrp.CFrame = nextHRP.CFrame - nextHRP.CFrame.LookVector * 2.3 + Vector3.new(0, safeYOffset, 0)
            end

            pcall(function()
                hrp.AssemblyLinearVelocity = Vector3.zero
                hrp.AssemblyAngularVelocity = Vector3.zero
            end)
            chainedToNext = true
            moduleLog("INFO", ("[CombatFarm][XenonChain] Handoff %s -> next spawn"):format(tostring(targetName)))
        end
    end

    if not chainedToNext then
        local keepVampireFocusObject = false
        if isAutoPrestigeVampire and _config:Get("AutoPrestige") == true then
            local env = getgenv and getgenv() or _G
            local progress, maxProgress = readQuestState()
            keepVampireFocusObject = env.AutoPrestigeEnabled == true
                and standPart ~= nil and standPart.Parent ~= nil
                and (tonumber(maxProgress) or 0) > 0
                and (tonumber(progress) or 0) < (tonumber(maxProgress) or 0)
        end
        if focusCam and focusCam.Parent then
            pcall(function()
                if keepVampireFocusObject then
                    -- The defeated/streamed NPC may vanish immediately after credit.
                    -- Use the Stand as a stable camera subject between target locks.
                    focusCam.Value = standPart
                    focusStandCamera(standPart)
                elseif createdFocusCam then
                    focusCam:Destroy()
                else
                    focusCam.Value = previousFocusValue
                end
            end)
        end
        if token == runId and targetKind ~= "Player" then
            _movement:SetNoclip(false)
            if not killed and not ownerCharacterLost and hrp and hrp.Parent then
                pcall(function() hrp.CFrame = oldPos end)
            end
        end
        if targetKind == "Player" then
            -- Also runs after Stop(): bring the body back from underground to where Player Target started.
            _movement:SetNoclip(false)
            if not ownerCharacterLost and Player.Character == character and hrp and hrp.Parent then
                pcall(function()
                    hrp.CFrame = oldPos
                    hrp.AssemblyLinearVelocity = Vector3.zero
                    hrp.AssemblyAngularVelocity = Vector3.zero
                end)
            end
        end
    end

    if killed then
        moduleLog("INFO", ("[CombatFarm][XenonLock] Confirmed death: %s | lastHp=%s source=%s"):format(
            tostring(targetName), tostring(lastKnownHp), tostring(hpSource)
        ))
        if _remoteAudit then
            _remoteAudit:Stage("CombatFarm","TARGET_DEFEATED",{
                target=tostring(targetName),
                lastHp=tostring(lastKnownHp),
                hpSource=tostring(hpSource)
            })
        end
    else
        moduleLog("WARN", ("[CombatFarm][XenonLock] Target lock ended without confirmed death: %s | lastHp=%s source=%s"):format(
            tostring(targetName), tostring(lastKnownHp), tostring(hpSource)
        ))
    end

    return killed
end

-- =============================================
-- NPC FARM
-- =============================================
-- Shared ordinary NPC Farm combat entry. MIH supplies the exact live
-- NPC selected from the same Workspace.Living/Spawn catalogue; the existing
-- NPC Farm and MIH therefore use the same XenonLock movement/attack routine.
local function runNPCFarmTarget(npcName,token,fixedTarget)
    if type(npcName)~="string" or npcName=="" then
        return false,"No NPC target name supplied"
    end
    return killTarget(npcName,token,nil,fixedTarget)
end

local function runNPCFarm(token)
    local npcName = _config:Get("SelectedNPC")
    if not npcName or npcName == "" then
        moduleLog("INFO", "[CombatFarm] No NPC selected.")
        return false
    end
    return runNPCFarmTarget(npcName,token)
end

-- =============================================
