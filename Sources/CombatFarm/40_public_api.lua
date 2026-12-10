-- PUBLIC API
-- =============================================
local function startMode(mode)
    local m=_G.WhiteHubModules
    if m and m.AutoPrestigeRuntime and m.AutoPrestigeRuntime:IsBusy() then return false,"Auto Prestige pending" end
    if isRunning and activeMode == mode then return end

    -- Invalidate any previous worker before starting a new one.
    runId = runId + 1
    stopRequested = false
    activeMode = mode
    isRunning = true

    local token = runId
    if mode == "Quest" then
        sessionQuestName = nil
        questCompleted = false
        questOnCooldown = false
    end

    pauseItemFarmForCombat()
    moduleLog("INFO", "[CombatFarm] Starting " .. mode .. " farming (single-worker mode).")
    task.spawn(function()
        -- Let an in-flight item pickup finish before owning HRP movement.
        if not waitToken(0.85, token, mode) then return end
        local ok, err = pcall(farmLoop, token)
        if not ok then
            moduleLog("ERROR", "[CombatFarm][Worker] " .. tostring(err))
        end
        if token == runId then
            isRunning = false
            activeMode = nil
            _movement:SetNoclip(false)
            _movement:ClearFocus()
            _movement:FixCamera()
            goToSafeSpot("Combat worker ended")
            resumeItemFarmAfterCombat()
        end
    end)
end


function CombatFarm:GetSkillCatalog()
    local standName, _, preset = getStandPreset()
    local source = "generic"
    local sourceSkills = preset

    if preset then
        source = "stand-preset"
    else
        local guiDetected = scanGuiSkillCatalog()
        if #guiDetected > 0 then
            source = "gui-detected"
            sourceSkills = guiDetected
        else
            sourceSkills = GENERIC_MOBILE_SKILLS
        end
    end

    local skills = {}
    for _, entry in ipairs(sourceSkills) do
        local profile = getSkillProfile(entry.key)
        skills[#skills + 1] = {
            key = entry.key,
            name = entry.name,
            closeCast = (entry.closeCast == true) or (profile and profile.closeCast == true) or false,
        }
    end
    return {
        stand = standName,
        source = source,
        skills = skills,
    }
end

function CombatFarm:StartNPC()
    startMode("NPC")
end

function CombatFarm:StartQuest()
    startMode("Quest")
end

-- One-shot PvP target mode. It reuses XenonLock's Stand positioning and attack
-- scheduler, but never moves the local player's character root toward the target.
-- `target` may be a Player, a UserId or an exact Player.Name (legacy API).
-- `onFinished(reason,level)` runs whenever the lock ends, including manual Stop().
local function resolvePlayerTarget(target)
    if typeof(target)=="Instance" then
        if target:IsA("Player") and target.Parent==Players then return target end
        return nil
    end
    if type(target)=="number" then return Players:GetPlayerByUserId(target) end
    if type(target)=="string" and target~="" then
        local found=Players:FindFirstChild(target)
        if found and found:IsA("Player") then return found end
    end
    return nil
end

-- Requires a live StandMorph with a root part; a saved Stand name alone is not enough.
local function waitForStandReady(character,token,timeout)
    local deadline=tick()+timeout
    while tick()<deadline do
        if not isTokenActive(token,"PlayerTarget") or Player.Character~=character then
            return false
        end
        local ready=summonedState(character)
        local morph=character:FindFirstChild("StandMorph")
        local part=morph and (morph:FindFirstChild("HumanoidRootPart") or morph.PrimaryPart)
        if ready and part and part.Parent then return true end
        ensureStandSummoned(character)
        task.wait(0.1)
    end
    return false
end

function CombatFarm:StartPlayerTarget(target,onFinished)
    local function refuse(reason)
        moduleLog("WARN","[CombatFarm][PlayerTarget] Start refused: "..reason)
        return false,reason
    end
    if target==nil or target=="" then return refuse("Select a player first") end
    local targetPlayer=resolvePlayerTarget(target)
    if not targetPlayer then return refuse("Selected player is no longer in this server") end
    if targetPlayer==Player then return refuse("Cannot target the local player") end

    local localCharacter=_movement and _movement:GetCharacter()
    local localHumanoid=localCharacter and localCharacter:FindFirstChildWhichIsA("Humanoid")
    if not localCharacter or not localHumanoid or localHumanoid.Health<=0
        or not localCharacter:FindFirstChild("HumanoidRootPart")
        or not localCharacter:FindFirstChild("RemoteFunction") then
        return refuse("Local character is not ready")
    end
    if not _inventory or not _inventory:HasStand() then
        return refuse("Player Target requires a Stand")
    end

    local targetCharacter=targetPlayer.Character
    local targetHumanoid=targetCharacter and targetCharacter:FindFirstChildWhichIsA("Humanoid")
    local targetRoot=targetCharacter and targetCharacter:FindFirstChild("HumanoidRootPart")
    if not targetCharacter or not targetHumanoid or targetHumanoid.Health<=0 or not targetRoot then
        return refuse("Selected player has no living character")
    end

    local modules=_G.WhiteHubModules
    if modules and modules.AutoPrestigeRuntime and modules.AutoPrestigeRuntime.IsBusy
        and modules.AutoPrestigeRuntime:IsBusy() then
        return refuse("Auto Prestige is active")
    end
    if modules and modules.StandFarm and type(modules.StandFarm.IsRunning)=="function"
        and modules.StandFarm:IsRunning() then
        return refuse("Stand Farm is running")
    end
    if modules and modules.CommunityFeatures and type(modules.CommunityFeatures.IsPiloting)=="function"
        and modules.CommunityFeatures:IsPiloting() then
        return refuse("Stand Pilot is active")
    end
    if _config and (_config:Get("NPCFarmEnabled")==true or _config:Get("QuestFarmEnabled")==true
        or _config:Get("EventItemsFarmEnabled")==true or _config:Get("AutoPrestige")==true) then
        return refuse("Disable NPC/Quest/Events Items Farm and Auto Prestige first")
    end
    if isRunning or activeMode~=nil or outstandingTasks>0 then
        return refuse(("CombatFarm busy (mode=%s)"):format(tostring(activeMode)))
    end

    runId=runId+1
    local token=runId
    stopRequested=false
    activeMode="PlayerTarget"
    isRunning=true
    pauseItemFarmForCombat()
    local targetName=targetPlayer.Name
    moduleLog("INFO",("[CombatFarm][PlayerTarget] Selected %s (UserId %s); character validated, Stand-only lock starting.")
        :format(targetName,tostring(targetPlayer.UserId)))

    task.spawn(function()
        local reason,level="Target lock finished","INFO"
        local ok,err=pcall(function()
            local function live() return isTokenActive(token,"PlayerTarget") end
            if not waitToken(0.35,token,"PlayerTarget") then reason="Cancelled before lock"; return end

            -- An Item Farm action that already started must finish before the lock.
            local farm=modules and modules.Farm
            if farm and type(farm.IsBusy)=="function" then
                local deadline=tick()+3
                while live() and farm:IsBusy() and tick()<deadline do task.wait(0.1) end
                if live() and farm:IsBusy() then
                    reason,level="Item Farm action is still finishing; try again","WARN"
                    return
                end
            end
            if not live() then reason="Cancelled before lock"; return end

            if not waitForStandReady(localCharacter,token,6) then
                if live() then
                    reason,level="Stand could not be confirmed (no live StandMorph)","WARN"
                else
                    reason="Cancelled while confirming Stand"
                end
                return
            end
            moduleLog("INFO","[CombatFarm][PlayerTarget] Stand confirmed: "..tostring(getCurrentStandName()))

            if targetPlayer.Parent~=Players then
                reason,level="Target left the server before lock","WARN"; return
            end
            local hum=targetCharacter and targetCharacter:FindFirstChildWhichIsA("Humanoid")
            if targetPlayer.Character~=targetCharacter or not hum or hum.Health<=0 then
                reason,level="Target changed character or died before lock","WARN"; return
            end

            local result=killTarget(targetName,token,nil,targetCharacter,"Player",targetPlayer)
            local ownerHum=Player.Character and Player.Character:FindFirstChildWhichIsA("Humanoid")
            if result==true then
                reason="Target eliminated: "..targetName
            elseif token~=runId or stopRequested then
                reason="Cancelled manually"
            elseif targetPlayer.Parent~=Players then
                reason,level="Target left the server: "..targetName,"WARN"
            elseif targetPlayer.Character~=targetCharacter then
                reason,level="Target respawned or changed Character; start again to re-target","WARN"
            elseif Player.Character~=localCharacter or not ownerHum or ownerHum.Health<=0 then
                reason,level="Local character died or respawned","WARN"
            else
                reason,level="Lock ended without confirmed elimination","WARN"
            end
        end)
        if not ok then reason,level="Execution failed: "..tostring(err),"ERROR" end
        moduleLog(level,"[CombatFarm][PlayerTarget] "..reason)
        if token==runId and activeMode=="PlayerTarget" then
            isRunning=false
            activeMode=nil
            _movement:SetNoclip(false)
            _movement:ClearFocus()
            _movement:FixCamera()
            resumeItemFarmAfterCombat()
            moduleLog("INFO","[CombatFarm][PlayerTarget] State restored; Item Farm resumed when permitted.")
        end
        -- Always report the end (manual Stop, another mode taking over, target gone...) so the UI toggle resets.
        if type(onFinished)=="function" then pcall(onFinished,reason,level) end
    end)
    return true,"Stand-only target lock started for "..targetName
end

-- AutoPrestige reuses XenonLock instead of maintaining a second NPC combat loop.
-- This synchronous, scoped entry point owns combat only for one progression step.
function CombatFarm:DefeatTarget(targetName,onStep)
    if type(targetName)~="string" or targetName=="" then
        return false,"Invalid NPC name"
    end
    local env=getgenv and getgenv() or _G
    if not _config or _config:Get("AutoPrestige")~=true or env.AutoPrestigeEnabled~=true then
        return false,"Auto Prestige is not active"
    end
    if isRunning or activeMode~=nil or outstandingTasks>0 then
        local reason=("CombatFarm busy (mode=%s running=%s tasks=%s)")
            :format(tostring(activeMode),tostring(isRunning),tostring(outstandingTasks))
        moduleLog("WARN","[CombatFarm][AutoPrestige] "..reason)
        return false,reason
    end

    runId=runId+1
    local token=runId
    stopRequested=false
    activeMode="AutoPrestige"
    isRunning=true
    pauseItemFarmForCombat()
    moduleLog("INFO","[CombatFarm][AutoPrestige] Shared XenonLock target request: "..targetName)

    local targetAvailable=nil
    local nextTargetStatusAt=tick()+30
    while isTokenActive(token) and not targetAvailable do
        targetAvailable=getClosestNPC(targetName)
        if not targetAvailable and tick()>=nextTargetStatusAt then
            nextTargetStatusAt=tick()+30
            local living=workspace:FindFirstChild("Living")
            local candidates={}
            for _,model in ipairs(living and living:GetChildren() or {}) do
                if tostring(model.Name):lower():find("security",1,true) then
                    candidates[#candidates+1]=tostring(model.Name)
                    if #candidates>=8 then break end
                end
            end
            moduleLog("INFO","[CombatFarm][AutoPrestige] Still waiting for '"..targetName
                .."' spawn; security-like models="
                ..(#candidates>0 and table.concat(candidates,", ") or "none")
                .."; no spawn timeout.")
        end
        if not targetAvailable then task.wait(0.25) end
    end

    if targetAvailable then
        moduleLog("INFO","[CombatFarm][AutoPrestige] Target found: "..tostring(targetAvailable.Name))
    end

    local ok,result=false,false
    if targetAvailable and isTokenActive(token) then
        -- Pass the exact spawn selected above; do not run a second nearest-target scan.
        ok,result=pcall(killTarget,targetName,token,onStep,targetAvailable)
    end
    if token==runId then
        local keepVampireStandCamera = false
        if targetName == "Vampire" and _config:Get("AutoPrestige") == true
            and env.AutoPrestigeEnabled == true then
            local progress, maxProgress = readQuestState()
            -- Only a credited kill (killTarget returned true) may keep the loop state; a failure,
            -- respawn or cancellation always takes the full cleanup path below.
            keepVampireStandCamera = ok and result == true
                and (tonumber(maxProgress) or 0) > 0
                and (tonumber(progress) or 0) < (tonumber(maxProgress) or 0)
        end

        isRunning=false
        activeMode=nil
        if not keepVampireStandCamera then
            _movement:SetNoclip(false)
            _movement:ClearFocus()
            _movement:FixCamera()
        else
            -- Credited kill with the objective still open: keep only the Stand camera.
            -- The owner is parked below (the 35-stud under-target hold would free-fall).
            _movement:SetNoclip(false)
            local characterNow = _movement:GetCharacter()
            local standNow = characterNow and characterNow:FindFirstChild("StandMorph")
            local standRootNow = standNow and (standNow:FindFirstChild("HumanoidRootPart") or standNow.PrimaryPart)
            if standRootNow then
                pcall(function()
                    local camera = workspace.CurrentCamera
                    if camera then
                        camera.CameraType = Enum.CameraType.Custom
                        camera.CameraSubject = standRootNow
                    end
                    _movement:SetFocusOnPart(standRootNow)
                end)
            end
            moduleLog("INFO", "[CombatFarm][AutoPrestige] Parking owner at the safe spot and keeping the Stand camera between Vampire kills.")
        end

        if targetName == "Vampire" and _config:Get("AutoPrestige") == true
            and env.AutoPrestigeEnabled == true then
            if keepVampireStandCamera then
                -- Existing routine: noclip on, teleport, zero velocity, noclip off; camera preserved.
                goToSafeSpot("Vampire kill credited; parked until the next spawn", true, true)
                _movement:SetNoclip(false)
            else
                -- Objective complete, failure, respawn or cancel: recover the owner from the
                -- under-target position with the same routine NPC Farm uses between targets.
                goToSafeSpot((ok and result==true) and "Auto Prestige Vampire objective complete"
                    or "Vampire lock ended without a credited kill", false, true)
                _movement:SetNoclip(false)
                _movement:ClearFocus()
                _movement:FixCamera()
                resumeItemFarmAfterCombat()
            end
        else
            if ok and result==true then
                goToSafeSpot("Auto Prestige target defeated")
            end
            resumeItemFarmAfterCombat()
        end
    end

    if not ok then
        moduleLog("ERROR","[CombatFarm][AutoPrestige] "..tostring(result))
        return false,tostring(result)
    end
    if result==true then
        return true
    end
    return false,"Target not defeated yet"
end


local function standFarmModeActive()
    return _config and _config:Get("StandFarmEnabled")==true
        and (_config:Get("StandFarmAutoRequiem")==true or _config:Get("StandFarmAutoMIH")==true)
end

local function startStandFarmCombat(label)
    if not standFarmModeActive() then return nil, "Stand Farm progression is disabled" end
    if isRunning or activeMode~=nil then
        return nil, ("CombatFarm busy (mode=%s running=%s tasks=%s)")
            :format(tostring(activeMode),tostring(isRunning),tostring(outstandingTasks))
    end
    if outstandingTasks>0 then
        -- These are auxiliary RemoteFunction/watch tasks, not movement owners.
        -- Stop invalidates the previous run token; they must not block a fresh
        -- Stand Farm progression attempt after reset/rejoin.
        moduleLog("INFO",("[CombatFarm][StandFarm][Recovery] Combat owner is free; resuming while %d background task(s) drain.")
            :format(outstandingTasks))
    end
    runId=runId+1
    local token=runId
    stopRequested=false
    activeMode="StandFarm"
    isRunning=true
    pauseItemFarmForCombat()
    moduleLog("INFO","[CombatFarm][StandFarm] "..tostring(label))
    return token
end

local function finishStandFarmCombat(token, reason)
    if token~=runId then return end
    isRunning=false
    activeMode=nil
    stopRequested=false
    if _movement then
        pcall(function() _movement:SetNoclip(false) end)
        pcall(function() _movement:ClearFocus() end)
        pcall(function() _movement:FixCamera() end)
    end
    resumeItemFarmAfterCombat()
    if reason and reason~="" then
        moduleLog("INFO","[CombatFarm][StandFarm] "..tostring(reason))
    end
end

local function startDioHeavenCombat()
    if not _config or _config:Get("DioHeavenFarmEnabled")~=true then
        return nil,"DIO Heaven Farm is disabled"
    end
    if isRunning or activeMode~=nil then
        return nil,("CombatFarm busy (mode=%s running=%s tasks=%s)")
            :format(tostring(activeMode),tostring(isRunning),tostring(outstandingTasks))
    end
    local modules=_G.WhiteHubModules
    if modules and modules.AutoPrestigeRuntime and modules.AutoPrestigeRuntime:IsBusy() then
        return nil,"Auto Prestige pending"
    end
    runId=runId+1
    local token=runId
    stopRequested=false
    activeMode="DioHeaven"
    isRunning=true
    pauseItemFarmForCombat()
    moduleLog("INFO","[CombatFarm][DIO Heaven Farm] Starting direct Jotaro quest-remote and DIO OH loop.")
    return token
end

local function finishDioHeavenCombat(token,reason)
    if token~=runId then return end
    isRunning=false
    activeMode=nil
    stopRequested=false
    if _movement then
        pcall(function() _movement:SetNoclip(false) end)
        pcall(function() _movement:ClearFocus() end)
        pcall(function() _movement:FixCamera() end)
    end
    resumeItemFarmAfterCombat()
    if reason and reason~="" then
        moduleLog("INFO","[CombatFarm][DIO Heaven Farm] "..tostring(reason))
    end
end

local function standFarmPrompt(promptName)
    local prompt=findQuestPrompt(promptName)
    if prompt then return prompt end
    -- Exact NPC-name fallback for models whose prompt ancestry omits the level suffix.
    local dialogues=workspace:FindFirstChild("Dialogues")
    if not dialogues then return nil end
    local wanted=normalizeCombatName(promptName)
    local best,bestScore=nil,-1
    for _,instance in ipairs(dialogues:GetDescendants()) do
        if instance:IsA("ProximityPrompt") then
            local ancestry=normalizeCombatName(instance:GetFullName())
            local objectText=normalizeCombatName(instance.ObjectText)
            local score=0
            if ancestry:find(wanted,1,true) then score=score+100 end
            if objectText==wanted then score=score+80 end
            if objectText~="" and wanted:find(objectText,1,true) then score=score+30 end
            if score>bestScore then best,bestScore=instance,score end
        end
    end
    return bestScore>0 and best or nil
end

local function runStandFarmDialogue(promptName,label)
    local token,reason=startStandFarmCombat(label)
    if not token then return false,reason end
    local ok,result=false,"NPC prompt not found: "..tostring(promptName)
    local prompt=standFarmPrompt(promptName)
    if prompt and isTokenActive(token,"StandFarm") then
        ok,result=runPromptDialogueFast(prompt,token,nil,5.0,label or promptName,"StandFarm")
    end
    if token==runId then finishStandFarmCombat(token,ok and "NPC dialogue completed" or tostring(result)) end
    return ok,result
end

local function readPucciObjectiveText()
    -- Quest trackers can live outside the legacy HUD container. Search every
    -- PlayerGui descendant, including hidden quest panels that retain text.
    local gui=Player:FindFirstChild("PlayerGui")
    local parts,seen={},{}
    local function add(value)
        local clean=tostring(value or ""):gsub("%s+"," ")
        if clean=="" or #clean>500 then return end
        local key=clean:lower()
        if seen[key] then return end
        seen[key]=true
        parts[#parts+1]=clean
    end

    if gui then
        for _,obj in ipairs(gui:GetDescendants()) do
            -- Never read WHITE HUB's own interface (its "QuestPage"/status text caused false Pucci matches).
            local ownRoot=obj:FindFirstAncestorOfClass("ScreenGui")
            local isHubGui=ownRoot~=nil and string.sub(ownRoot.Name,1,8)=="WhiteHub"
            -- QuestCompleted/QuestFailed are one-shot HUD popups that keep stale text ("Quest: Kill Dio").
            local isPopup=false
            do
                local okPath,fullName=pcall(function() return obj:GetFullName() end)
                local lowerName=okPath and tostring(fullName):lower() or ""
                isPopup=lowerName:find(".questcompleted",1,true)~=nil or lowerName:find(".questfailed",1,true)~=nil
            end
            if not isHubGui and not isPopup and (obj:IsA("TextLabel") or obj:IsA("TextButton") or obj:IsA("TextBox")) then
                local value=tostring(obj.Text or "")
                if value~="" and #value<500 then
                    local path=""
                    pcall(function() path=obj:GetFullName() end)
                    local lower=value:lower():gsub("’","'")
                    local pathLower=path:lower()
                    local questPath=pathLower:find("quest",1,true)
                        or pathLower:find("mission",1,true)
                        or pathLower:find("objective",1,true)
                    local relevant=questPath
                        or lower:find("pucci",1,true)
                        or lower:find("green baby",1,true)
                        or lower:find("sinner",1,true)
                        or lower:find("thug",1,true)
                        or lower:find("vampire",1,true)
                        or lower:find("corrupt police",1,true)
                        or lower:find("jotaro",1,true)
                        or lower:find("dio's bone",1,true)
                        or lower:find("dios bone",1,true)
                        or lower:find("path to heaven",1,true)
                        or lower:find("jotaro's disc",1,true)
                        or lower:find("zombie hench",1,true)
                        or lower:find("defeat",1,true)
                        or lower:find("kill",1,true)
                        or lower:find("progress",1,true)
                        or lower:match("%d+%s*/%s*%d+")
                    if relevant then
                        local visible=obj.Visible
                        local parent=obj.Parent
                        while parent and parent~=gui do
                            if parent:IsA("GuiObject") and not parent.Visible then visible=false end
                            if parent:IsA("ScreenGui") and not parent.Enabled then visible=false end
                            parent=parent.Parent
                        end
                        if visible or questPath then
                            add((questPath and (path..": ") or "")..value)
                        end
                    end
                end
            end
        end
    end

    local stats=Player:FindFirstChild("PlayerStats")
    if stats then
        for _,obj in ipairs(stats:GetDescendants()) do
            local name=tostring(obj.Name or ""):lower()
            if (obj:IsA("StringValue") or obj:IsA("IntValue") or obj:IsA("NumberValue"))
                and (name:find("quest",1,true) or name:find("mission",1,true)
                    or name:find("objective",1,true)) then
                add(obj.Name..": "..tostring(obj.Value))
            end
        end
    end
    return table.concat(parts," | ")
end

local function pucciTargetForState(progress,maxProgress)
    local fixed = {
        [30] = "Thug",
        [25] = "Alpha Thug",
        [20] = "Corrupt Police",
        [15] = "Zombie Henchman",
        [10] = "Vampire",
    }
    if fixed[maxProgress] then return fixed[maxProgress] end

    if maxProgress == 100 then
        if progress < 30 then return "Thug" end
        if progress < 55 then return "Alpha Thug" end
        if progress < 75 then return "Corrupt Police" end
        if progress < 90 then return "Zombie Henchman" end
        if progress < 100 then return "Vampire" end
    end

    -- HUD text is only a fallback for an unfamiliar server-side counter shape.
    local text = readPucciObjectiveText()
    local matches = {}
    for _, pair in ipairs({
        {"alpha thug", "Alpha Thug"},
        {"corrupt police", "Corrupt Police"},
        {"zombie henchman", "Zombie Henchman"},
        {"vampire", "Vampire"},
        {"thug", "Thug"},
    }) do
        if text:find(pair[1], 1, true) then
            matches[#matches + 1] = pair[2]
        end
    end
    if #matches == 1 then return matches[1] end
    return nil
end

local function identifyPucciGreenBabyQuest(progress,maxProgress,objectiveText)
    progress=tonumber(progress) or 0
    maxProgress=tonumber(maxProgress) or 0
    local text=tostring(objectiveText or readPucciObjectiveText()):lower():gsub("’","'")
    if text:find("pucci",1,true) or text:find("enrico",1,true)
        or text:find("green baby",1,true) or text:find("sinner",1,true) then
        return true,"quest tracker text explicitly identifies Pucci/Green Baby"
    end

    local target=pucciTargetForState(progress,maxProgress)
    if target then
        local targetText=target:lower()
        if text:find(targetText,1,true) then
            return true,"quest tracker objective matches "..target.." ("..progress.."/"..maxProgress..")"
        end
    end

    -- The five Green Baby stages use a distinct objective-size sequence.
    -- QuestProgress survives a rejoin, while sessionQuestName is runtime-only.
    local pucciStageCounts={[30]=true,[25]=true,[20]=true,[15]=true,[10]=true}
    local stats=Player:FindFirstChild("PlayerStats")
    local standValue=stats and stats:FindFirstChild("Stand")
    local levelValue=stats and stats:FindFirstChild("Level")
    local standName=tostring(standValue and standValue.Value or "")
    local level=tonumber(levelValue and levelValue.Value) or 0
    if pucciStageCounts[maxProgress] and standName=="Whitesnake" and level>=40 then
        return true,("Pucci stage signature recovered from objective size %d and Whitesnake at level %d")
            :format(maxProgress,level)
    end
    return false,"no Pucci quest signature found in visible quest text or PlayerStats"
end


function CombatFarm:RunPucciGreenBabyQuest()
    if not standFarmModeActive() or _config:Get("StandFarmAutoMIH")~=true then
        return false,"Auto MIH is disabled"
    end
    if _inventory:Count("Green Baby")>0 then return true,"Green Baby already in inventory" end

    -- Pucci's Green Baby chain requires the Heaven's Plan unlock item.
    -- Buy it through the same verified Shop remote used by the MIH corpse-part stage.
    local diaryName="Dio's Diary"
    local diaryPrice=20000
    if _inventory:Count(diaryName)<1 then
        moduleLog("INFO","[CombatFarm][StandFarm][MIH][Shop] Dio's Diary missing; checking shop purchase before opening Pucci")
        local money=_inventory:GetMoney()
        if money<diaryPrice then
            local modules=_G.WhiteHubModules
            local farm=modules and modules.Farm
            if not farm or type(farm.FarmMoney)~="function" then
                return false,("Dio's Diary is missing and the shop budget is unavailable: have $%d, need $%d")
                    :format(money,diaryPrice)
            end
            local function moneyOwnerActive()
                return standFarmModeActive()
                    and _config:Get("StandFarmAutoMIH")==true
                    and not _config:Get("FarmEnabled")
            end
            moduleLog("INFO",("[CombatFarm][StandFarm][MIH][Money] Funding Dio's Diary shop purchase: $%d / $%d")
                :format(money,diaryPrice))
            local funded,fundReason=farm:FarmMoney(moneyOwnerActive,diaryPrice)
            if not funded or _inventory:GetMoney()<diaryPrice then
                return false,"Could not fund Dio's Diary purchase: "..tostring(fundReason)
            end
        end

        local retryAt=mihShopRetryAfter[diaryName] or 0
        if tick()<retryAt then
            return false,"Waiting for the previous Dio's Diary shop request to resolve; no duplicate purchase sent"
        end
        local beforeCount=_inventory:Count(diaryName)
        local beforeMoney=_inventory:GetMoney()
        local character=Player.Character
        local remote=character and character:FindFirstChild("RemoteEvent")
        if not remote or not remote:IsA("RemoteEvent") then
            return false,"Character.RemoteEvent unavailable for Dio's Diary shop purchase"
        end
        mihShopRetryAfter[diaryName]=tick()+60
        local requestOk,requestErr=pcall(function()
            auditedFire(remote,"PurchaseShopItem",{ItemName="1x DIO's Diary"})
        end)
        if not requestOk then
            return false,"Dio's Diary PurchaseShopItem request failed: "..tostring(requestErr)
        end
        local deadline=tick()+6.0
        while tick()<deadline and Player.Character==character
            and _inventory:Count(diaryName)<=beforeCount do
            task.wait(0.1)
        end
        if _inventory:Count(diaryName)<=beforeCount then
            local afterMoney=_inventory:GetMoney()
            return false,("Dio's Diary shop result is unconfirmed (cash $%d -> $%d); holding a 60s duplicate-request guard")
                :format(beforeMoney,afterMoney)
        end
        mihShopRetryAfter[diaryName]=nil
        moduleLog("INFO","[CombatFarm][StandFarm][MIH][Shop] Dio's Diary purchased and confirmed in inventory")
    end

    local token,reason=startStandFarmCombat("Pucci Green Baby chain — shared Quest/NPC combat")
    if not token then return false,reason end
    local success=false
    local failure=nil
    local QUEST_NAME="Enrico Pucci (Diver Down)"
    local function triggerPucciDialogue()
        local character=Player.Character
        local remote=character and character:FindFirstChild("RemoteEvent")
        local dialogueRoot=ReplicatedStorage:FindFirstChild("Dialogue")
        local pucciDialogue=dialogueRoot and dialogueRoot:FindFirstChild("Pucci")
        if not remote or not remote:IsA("RemoteEvent") then return false end
        if not pucciDialogue then return false end
        auditedFire(remote,"PromptTriggered",pucciDialogue)
        return true
    end
    local function openPucciDialogue(label,isComplete,forceFresh)
        if forceFresh then
            -- A completed Pucci stage can leave an orphaned DialogueGui behind.
            -- Do not spend the full dialogue timeout advancing that stale page:
            -- clear the local GUI and request a fresh Pucci dialogue immediately.
            local playerGui=Player:FindFirstChild("PlayerGui")
            local stale=playerGui and playerGui:FindFirstChild("DialogueGui")
            if stale then
                pcall(function() stale:Destroy() end)
                moduleLog("INFO","[CombatFarm][PucciDialogue] Cleared stale DialogueGui; forcing a fresh Pucci turn-in prompt")
            end
        end
        moduleLog("INFO","[CombatFarm][PucciDialogue] Using Character.RemoteEvent:FireServer(\"PromptTriggered\", ReplicatedStorage.Dialogue.Pucci); advancing Option1/ClickContinue until the quest state is confirmed")
        return runPromptDialogueFast(nil,token,isComplete,6.0,label,"StandFarm",nil,triggerPucciDialogue,not forceFresh)
    end

    local progress,maxProgress=readQuestState()
        progress,maxProgress=tonumber(progress) or 0,tonumber(maxProgress) or 0
        local activeIncomplete=maxProgress>0 and progress<maxProgress
        local questText=readPucciObjectiveText()
        local pucciQuestIdentified,identityInfo=identifyPucciGreenBabyQuest(
            progress,maxProgress,questText)
        if sessionQuestName==QUEST_NAME then
            pucciQuestIdentified=true
            identityInfo="Pucci dialogue was confirmed during this runtime"
        end
        -- A different active quest (e.g. a stale 0/1) never blocks Auto MIH: the hub only reads
        -- the current state and asks Pucci for his quest, like Quest Farm's QuestSwitch. It does not
        -- complete or abandon the other quest; the switch must be confirmed by the new objective.
        local foreignQuest=activeIncomplete and not pucciQuestIdentified
        local foreignP,foreignM=progress,maxProgress
        if foreignQuest then
            moduleLog("INFO",("[CombatFarm][StandFarm][Pucci] Active quest %s/%s is not Pucci; requesting the Pucci quest. Tracker: %s")
                :format(tostring(foreignP),tostring(foreignM),string.sub(questText,1,160)))
        end
        do
            if activeIncomplete and not foreignQuest and sessionQuestName~=QUEST_NAME then
                moduleLog("INFO","[CombatFarm][StandFarm][Pucci] Recovered active Green Baby quest after session loss: "
                    ..tostring(identityInfo).." | progress="..tostring(progress).."/"..tostring(maxProgress))
            end
            if not activeIncomplete or foreignQuest then
                moduleLog("INFO","[CombatFarm][StandFarm][Pucci] Opening Enrico Pucci (Diver Down) Green Baby quest")
                local accepted,acceptInfo=openPucciDialogue("Pucci Green Baby quest accept",function()
                    local p,m=readQuestState()
                    p,m=tonumber(p) or 0,tonumber(m) or 0
                    if not (m>0 and p<m) then return false end
                    if foreignQuest then
                        -- Same 0/1 as before is still the old quest: require a changed objective or a Pucci signature.
                        if m==foreignM and p==foreignP then
                            return (identifyPucciGreenBabyQuest(p,m,readPucciObjectiveText()))==true
                        end
                    end
                    return true
                end)
                if not accepted then
                    failure=(foreignQuest and ("Pucci quest switch not confirmed while another quest (%s/%s) is active: %s")
                        :format(tostring(foreignP),tostring(foreignM),tostring(acceptInfo)))
                        or ("Pucci quest acceptance was not confirmed: "..tostring(acceptInfo))
                else
                    sessionQuestName=QUEST_NAME
                    questCompleted=false
                end
            else
                sessionQuestName=QUEST_NAME
            end

            local stageTurns=0
            while not failure and isTokenActive(token,"StandFarm") do
                if _inventory:Count("Green Baby")>0 then
                    success=true
                    break
                end
                local p,m=readQuestState()
                p,m=tonumber(p) or 0,tonumber(m) or 0
                if m<=0 then
                    failure="Pucci quest progress is not active; refusing to attack without an objective"
                    break
                end
                if p>=m then
                    stageTurns=stageTurns+1
                    if stageTurns>7 then
                        failure="Pucci progression did not advance after 7 verified turn-ins"
                        break
                    end
                    local beforeP,beforeM=p,m
                    moduleLog("INFO",("[CombatFarm][StandFarm][Pucci] Objective complete (%d/%d); returning to Pucci")
                        :format(p,m))
                    local turned,turnInfo=openPucciDialogue("Pucci objective turn-in",function()
                        if _inventory:Count("Green Baby")>0 then return true end
                        local nextP,nextM=readQuestState()
                        nextP,nextM=tonumber(nextP) or 0,tonumber(nextM) or 0
                        return nextP~=beforeP or nextM~=beforeM
                    end,true)
                    if not turned then
                        failure="Pucci turn-in dialogue did not confirm a new quest stage/Green Baby: "..tostring(turnInfo)
                        break
                    end
                    local changed=false
                    -- Pucci's turn-in can take longer to replicate than a normal
                    -- quest dialogue, especially when two clients share one server.
                    local deadline=tick()+12
                    repeat
                        if _inventory:Count("Green Baby")>0 then
                            success=true
                            break
                        end
                        local nextP,nextM=readQuestState()
                        nextP,nextM=tonumber(nextP) or 0,tonumber(nextM) or 0
                        if nextM~=beforeM or nextP~=beforeP then
                            changed=true
                            break
                        end
                        task.wait(0.1)
                    until tick()>=deadline or not isTokenActive(token,"StandFarm")
                    if success then break end
                    if not changed then
                        local afterP,afterM=readQuestState()
                        local tracker=string.sub(readPucciObjectiveText(),1,180)
                        failure=("Pucci dialogue closed but the next objective/Green Baby was not confirmed; before=%s/%s after=%s/%s; tracker=%s")
                            :format(tostring(beforeP),tostring(beforeM),tostring(afterP),tostring(afterM),tracker)
                        break
                    end
                    sessionQuestName=QUEST_NAME
                else
                    local targetName=pucciTargetForState(p,m)
                    if not targetName then
                        failure=("Unknown Pucci objective progress %d/%d; no NPC target was guessed"):format(p,m)
                        break
                    end
                    local target=getClosestNPCByAliases({targetName})
                    local spawnDeadline=tick()+90
                    local nextLog=tick()+20
                    while isTokenActive(token,"StandFarm") and not target and tick()<spawnDeadline do
                        if tick()>=nextLog then
                            nextLog=tick()+20
                            moduleLog("INFO","[CombatFarm][StandFarm][Pucci] Waiting for exact NPC spawn: "..targetName)
                        end
                        task.wait(0.25)
                        target=getClosestNPCByAliases({targetName})
                    end
                    if not isTokenActive(token,"StandFarm") then break end
                    if not target then
                        failure="Timed out waiting for Pucci objective NPC: "..targetName
                        break
                    end
                    moduleLog("INFO",("[CombatFarm][StandFarm][Pucci] XenonLock target=%s | progress=%d/%d")
                        :format(targetName,p,m))
                    local killedOk,killed=pcall(killTarget,targetName,token,nil,target)
                    if not killedOk or killed~=true then
                        failure="Shared NPC combat did not confirm "..targetName..": "..tostring(killed)
                        break
                    end
                    local credited=false
                    local creditDeadline=tick()+0.85
                    repeat
                        local nextP,nextM=readQuestState()
                        nextP,nextM=tonumber(nextP) or 0,tonumber(nextM) or 0
                        if nextP>p or nextM~=m or (nextM>0 and nextP>=nextM) then
                            credited=true
                            moduleLog("INFO",("[CombatFarm][StandFarm][Pucci] Kill credit confirmed | %s -> %s/%s")
                                :format(targetName,tostring(nextP),tostring(nextM)))
                            break
                        end
                        task.wait(0.04)
                    until tick()>=creditDeadline or not isTokenActive(token,"StandFarm")
                    if not credited then
                        local replacement=getClosestNPCByAliases({targetName},target)
                        moduleLog("WARN",replacement
                            and ("[CombatFarm][StandFarm][Pucci] %s was killed without quest credit; another live spawn exists, switching immediately.")
                                :format(targetName)
                            or ("[CombatFarm][StandFarm][Pucci] %s was killed without quest credit; skipping it and waiting for the next live spawn.")
                                :format(targetName))
                        task.wait(replacement and 0.01 or 0.10)
                        continue
                    end
                end
            end
            if not success and not failure then failure="Stopped while running the Pucci Green Baby quest" end
        end
    if token==runId then finishStandFarmCombat(token,success and "Green Baby obtained" or tostring(failure or "Stopped")) end
    return success,failure or (success and "Green Baby obtained" or "Pucci quest incomplete")
end

local function findNPCFarmListedTarget(aliases)
    local wanted={}
    for _,name in ipairs(aliases or {}) do
        local key=normalizeCombatName(name)
        if key~="" then wanted[key]=true end
    end
    local living=workspace:FindFirstChild("Living")
    if not living then return nil,nil,"Workspace.Living is missing",{} end
    -- Mirrors Interface.updateNPCList(): direct Living children with Spawn.
    local listedNames={}
    for _,npc in ipairs(living:GetChildren()) do
        local spawn=npc:FindFirstChild("Spawn")
        if spawn then
            listedNames[#listedNames+1]=tostring(npc.Name)
            if wanted[normalizeCombatName(npc.Name)] then
                -- Resolve using the exact same lookup as normal NPC Farm.
                local target=getClosestNPC(npc.Name)
                if target then
                    return npc.Name,target,"NPC Farm list / Workspace.Living",listedNames
                end
            end
        end
    end
    -- Fallback only after checking the exact NPC Farm list.
    local target,source=getClosestNPCByAliases(aliases)
    if target then
        return tostring(target.Name),target,source or "extended NPC resolver",listedNames
    end
    return nil,nil,"No live matching NPC Farm entry",listedNames
end

local function defeatNPCFarmListedTarget(token,aliases,label,timeout)
    local deadline=tick()+(tonumber(timeout) or 90)
    local nextLog=tick()+5
    local targetName,target,source,listedNames=findNPCFarmListedTarget(aliases)
    while isTokenActive(token,"StandFarm") and not target and tick()<deadline do
        if tick()>=nextLog then
            nextLog=tick()+5
            local names=table.concat(listedNames or {},", ")
            if #names>420 then names=names:sub(1,420).."..." end
            moduleLog("INFO","[CombatFarm][StandFarm][MIH][NPCFarm] Waiting for "..tostring(label)
                .." | NPC Farm entries="..(#(listedNames or {})>0 and names or "none"))
        end
        task.wait(0.25)
        targetName,target,source,listedNames=findNPCFarmListedTarget(aliases)
    end
    if not isTokenActive(token,"StandFarm") then return false,"Stand Farm owner was cancelled" end
    if not target then
        return false,"No live NPC Farm entry matched "..tostring(label)
            .." | listed="..table.concat(listedNames or {},", ")
    end
    local path="unknown"
    pcall(function() path=target:GetFullName() end)
    moduleLog("INFO","[CombatFarm][StandFarm][MIH][NPCFarm] Selected normal NPC Farm entry: "
        ..tostring(targetName).." | source="..tostring(source).." | path="..path)
    moduleLog("INFO","[CombatFarm][StandFarm][MIH][NPCFarm] Starting the same NPC Farm XenonLock attack routine.")
    local ok,result=pcall(runNPCFarmTarget,targetName,token,target)
    if not ok then return false,"NPC Farm combat error: "..tostring(result) end
    if result~=true then return false,"NPC Farm XenonLock did not confirm "..tostring(targetName)..": "..tostring(result) end
    return true,targetName
end

local function defeatOneStandFarmTarget(token,aliases,label,timeout,expectedMode)
    expectedMode=expectedMode or "StandFarm"
    local deadline=tick()+(tonumber(timeout) or 90)
    local nextLog=tick()+20
    local target,source=getClosestNPCByAliases(aliases)
    while isTokenActive(token,expectedMode) and not target and tick()<deadline do
        if tick()>=nextLog then
            nextLog=tick()+20
            moduleLog("INFO","[CombatFarm][StandFarm] Waiting for boss/NPC: "..tostring(label))
        end
        task.wait(0.25)
        target,source=getClosestNPCByAliases(aliases)
    end
    if not isTokenActive(token,expectedMode) then return false,"Stopped" end
    if not target then return false,"No live model matched the documented target: "..tostring(label) end
    local exactName=tostring(target.Name)
    local targetPath="unknown"
    pcall(function() targetPath=target:GetFullName() end)
    moduleLog("INFO","[CombatFarm][StandFarm] XenonLock boss target confirmed: "..exactName.." | source="..tostring(source or "Workspace.Living").." | path="..targetPath)
    local ok,result=pcall(killTarget,exactName,token,nil,target)
    if not ok then return false,tostring(result) end
    if result~=true then return false,"Shared XenonLock did not confirm the defeat of "..exactName end
    return true
end

function CombatFarm:DefeatStandFarmTarget(aliases,label)
    if type(aliases)=="string" then aliases={aliases} end
    if type(aliases)~="table" or #aliases==0 then return false,"No exact target aliases supplied" end
    local token,reason=startStandFarmCombat("One-target progression fight: "..tostring(label or aliases[1]))
    if not token then return false,reason end
    local ok,result=defeatOneStandFarmTarget(token,aliases,label or aliases[1],90)
    if token==runId then finishStandFarmCombat(token,ok and "Target defeated" or tostring(result)) end
    return ok,result
end

function CombatFarm:RunStandFarmDialogue(promptName,label)
    return runStandFarmDialogue(promptName,label or promptName)
end

function CombatFarm:StartDioHeavenFarm()
    local token,reason=startDioHeavenCombat()
    if not token then return false,reason end
    task.spawn(function()
        local finishReason="DIO Heaven Farm stopped"
        while isTokenActive(token,"DioHeaven") do
            local dialogueRoot=ReplicatedStorage:FindFirstChild("Dialogue")
            local dialogue=dialogueRoot and dialogueRoot:FindFirstChild("Heaven Ascension DIO Quest")
            local character=Player.Character
            local remote=character and character:FindFirstChild("RemoteEvent")
            if not dialogue or not remote or not remote:IsA("RemoteEvent") then
                moduleLog("WARN","[CombatFarm][DIO Heaven Farm] Jotaro quest dialogue or Character RemoteEvent is not available; retrying.")
                task.wait(1)
            else
                local fired,fireError=pcall(function()
                    auditedFire(remote,"PromptTriggered",dialogue)
                end)
                if not fired then
                    moduleLog("WARN","[CombatFarm][DIO Heaven Farm] Quest remote failed: "..tostring(fireError))
                    task.wait(1)
                else
                    moduleLog("INFO","[CombatFarm][DIO Heaven Farm] Fired Heaven Ascension DIO Quest remote.")
                    task.wait(0.45)
                    local defeated,defeatInfo=defeatOneStandFarmTarget(token,{
                        "Heaven Ascension DIO","Heaven Ascended DIO",
                        "DIO (Heaven Ascended)","DIO Heaven Ascension"
                    },"Heaven Ascension DIO",90,"DioHeaven")
                    if not isTokenActive(token,"DioHeaven") then break end
                    if defeated then
                        moduleLog("INFO","[CombatFarm][DIO Heaven Farm] Heaven Ascension DIO defeated; requesting the next quest.")
                        task.wait(0.65)
                    else
                        moduleLog("WARN","[CombatFarm][DIO Heaven Farm] DIO target was not confirmed: "..tostring(defeatInfo).."; retrying quest remote.")
                        task.wait(2)
                    end
                end
            end
        end
        if token==runId then finishDioHeavenCombat(token,finishReason) end
    end)
    return true,"DIO Heaven Farm started"
end

function CombatFarm:ExchangeRequiemArrow()
    if not standFarmModeActive() or _config:Get("StandFarmAutoRequiem")~=true then
        return false,"Auto Requiem is disabled"
    end
    local stats=Player:FindFirstChild("PlayerStats")
    local prestige=stats and stats:FindFirstChild("Prestige")
    local prestigeValue=prestige and tonumber(prestige.Value) or 0
    if prestigeValue<2 then
        return false,"Reach Prestige II, then speak with Prestige Master Rin inside Steel Ball Run to unlock the Requiem Arrow purchase."
    end
    if _inventory:Count("Requiem Arrow")>0 then return true,"Requiem Arrow already available" end
    if _inventory:Count("Mysterious Arrow")<1 then
        return false,"Arrowsmith requires one Mysterious Arrow. Stand Farm will continue with its normal Rokakaka/roll cycle."
    end
    if _inventory:GetMoney()<7500 then
        return false,"Arrowsmith requires $7,500. Stand Farm will continue with its normal Rokakaka/roll cycle."
    end

    local token,reason=startStandFarmCombat("Arrowsmith Requiem Arrow exchange")
    if not token then return false,reason end

    local beforeReq=_inventory:Count("Requiem Arrow")
    local character=Player.Character
    local remote=character and character:FindFirstChild("RemoteEvent")
    local dialogueRoot=ReplicatedStorage:FindFirstChild("Dialogue")
    local arrowsmith=dialogueRoot and dialogueRoot:FindFirstChild("Arrowsmith")

    if not remote or not remote:IsA("RemoteEvent") then
        if token==runId then finishStandFarmCombat(token,"Arrowsmith RemoteEvent unavailable") end
        return false,"Arrowsmith RemoteEvent is unavailable. Speak with Prestige Master Rin inside Steel Ball Run to complete the unlock; Stand Farm will continue normally."
    end
    if not arrowsmith then
        if token==runId then finishStandFarmCombat(token,"ReplicatedStorage Dialogue.Arrowsmith missing") end
        return false,"ReplicatedStorage.Dialogue.Arrowsmith is unavailable. Speak with Prestige Master Rin inside Steel Ball Run to complete the unlock; Stand Farm will continue normally."
    end

    moduleLog("INFO","[CombatFarm][StandFarm][Requiem] Triggering observed Arrowsmith dialogue through Character.RemoteEvent")
    local dialogueOk,dialogueInfo=runPromptDialogueFast(nil,token,function()
        return _inventory:Count("Requiem Arrow")>beforeReq
    end,6.0,"Arrowsmith Requiem Arrow purchase","StandFarm",nil,function()
        auditedFire(remote,"PromptTriggered",arrowsmith)
        return true
    end)

    local deadline=tick()+5
    while isTokenActive(token,"StandFarm") and tick()<deadline
        and _inventory:Count("Requiem Arrow")<=beforeReq do
        task.wait(0.1)
    end
    local obtained=_inventory:Count("Requiem Arrow")>beforeReq
    if token==runId then
        finishStandFarmCombat(token,obtained and "Arrowsmith Requiem Arrow purchase confirmed"
            or "Arrowsmith did not award a Requiem Arrow")
    end
    if obtained then
        moduleLog("INFO","[CombatFarm][StandFarm][Requiem] Arrowsmith purchase confirmed; inventory count increased")
        return true
    end

    local unavailableReason="Arrowsmith did not grant a Requiem Arrow. Talk to Prestige Master Rin inside Steel Ball Run and complete the Requiem Arrow purchase-unlock objective. Stand Farm remains active and will continue using Rokakaka plus its selected roll consumables. Dialogue="
        ..tostring(dialogueInfo or "not confirmed")
    moduleLog("WARN","[CombatFarm][StandFarm][Requiem] "..unavailableReason)
    return false,unavailableReason
end

function CombatFarm:RunMIHFinal()
    local function currentStandName()
        local stats=Player:FindFirstChild("PlayerStats")
        local value=stats and stats:FindFirstChild("Stand")
        return value and tostring(value.Value) or nil
    end
    local function resetHeavensPlanCheckpoints()
        _config:Set("StandFarmMIHHeavenStarted",false)
        _config:Set("StandFarmMIHGateAccepted",false)
        _config:Set("StandFarmMIHDiscStarted",false)
        _config:Set("StandFarmMIHBoneStarted",false)
        _config:Set("StandFarmMIHDioQuestAccepted",false)
        mihDimensionEnteredRuntime=false
    end
    if not standFarmModeActive() or _config:Get("StandFarmAutoMIH")~=true then
        return false,"Auto MIH is disabled"
    end
    if currentStandName()=="Made in Heaven" then
        resetHeavensPlanCheckpoints()
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] Made in Heaven already present in PlayerStats.Stand; skipping Heaven's Plan and all DIO OH farming")
        return true,"Made in Heaven already owned; Heaven's Plan skipped"
    end
    local statsFolder=Player:FindFirstChild("PlayerStats")
    local standValue=statsFolder and statsFolder:FindFirstChild("Stand")
    if not standValue or tostring(standValue.Value)~="C-Moon" then
        return false,"Equip C-Moon to start Heaven's Plan"
    end

    local modules=_G.WhiteHubModules
    local community=modules and modules.CommunityFeatures
    if not community or type(community.TeleportToPreset)~="function" then
        return false,"Community teleport service is unavailable"
    end

    local corpseShopParts={
        {name="Rib Cage of The Saint's Corpse",price=3500},
        {name="Left Arm of The Saint's Corpse",price=15000},
        {name="Heart of The Saint's Corpse",price=45000},
        {name="Pelvis of The Saint's Corpse",price=45000},
    }
    local function missingCorpseParts()
        local missing={}
        for _,part in ipairs(corpseShopParts) do
            if _inventory:Count(part.name)<1 then
                missing[#missing+1]=part.name
            end
        end
        return missing
    end

    local neededParts={}
    local neededMoney=0
    for _,part in ipairs(corpseShopParts) do
        if _inventory:Count(part.name)<1 then
            neededParts[#neededParts+1]=part
            neededMoney=neededMoney+part.price
        end
    end
    if #neededParts>0 then
        moduleLog("INFO",("[CombatFarm][StandFarm][MIH][Shop] Missing %d corpse part(s); purchase budget=$%d")
            :format(#neededParts,neededMoney))
        local currentMoney=_inventory:GetMoney()
        if currentMoney<neededMoney then
            local farm=modules and modules.Farm
            if not farm or type(farm.FarmMoney)~="function" then
                return false,("MIH requires $%d for missing corpse parts, but the shared Farm money stage is unavailable")
                    :format(neededMoney)
            end
            local function moneyOwnerActive()
                return standFarmModeActive()
                    and _config:Get("StandFarmAutoMIH")==true
                    and tostring(standValue.Value)=="C-Moon"
                    and not _config:Get("FarmEnabled")
            end
            moduleLog("INFO",("[CombatFarm][StandFarm][MIH][Money] Starting safe money stage: $%d / $%d")
                :format(currentMoney,neededMoney))
            local funded,fundReason=farm:FarmMoney(moneyOwnerActive,neededMoney)
            if not funded or _inventory:GetMoney()<neededMoney then
                return false,"MIH money stage did not reach the corpse-part budget: "..tostring(fundReason)
            end
        end

        for _,part in ipairs(neededParts) do
            if _inventory:Count(part.name)<1 then
                local retryAt=mihShopRetryAfter[part.name] or 0
                if tick()<retryAt then
                    return false,("Waiting for the previous %s shop request to resolve; no duplicate purchase sent")
                        :format(part.name)
                end
                local beforeCount=_inventory:Count(part.name)
                local beforeMoney=_inventory:GetMoney()
                if beforeMoney<part.price then
                    return false,("Not enough money for %s: have $%d, need $%d")
                        :format(part.name,beforeMoney,part.price)
                end
                local character=Player.Character
                local remote=character and character:FindFirstChild("RemoteEvent")
                if not remote or not remote:IsA("RemoteEvent") then
                    return false,"Character.RemoteEvent unavailable for shop purchase: "..part.name
                end
                mihShopRetryAfter[part.name]=tick()+60
                local requestOk,requestErr=pcall(function()
                    auditedFire(remote,"PurchaseShopItem",{ItemName="1x "..part.name})
                end)
                if not requestOk then
                    return false,"PurchaseShopItem request failed for "..part.name..": "..tostring(requestErr)
                end

                local deadline=tick()+4.0
                while tick()<deadline and Player.Character==character
                    and _inventory:Count(part.name)<=beforeCount do
                    task.wait(0.1)
                end
                if _inventory:Count(part.name)>beforeCount then
                    mihShopRetryAfter[part.name]=nil
                    moduleLog("INFO","[CombatFarm][StandFarm][MIH][Shop] Purchased and confirmed: "..part.name)
                else
                    local replicationDeadline=tick()+2.0
                    while tick()<replicationDeadline and _inventory:Count(part.name)<=beforeCount do
                        task.wait(0.1)
                    end
                    if _inventory:Count(part.name)<=beforeCount then
                        return false,("Shop result for %s is unconfirmed (cash $%d -> $%d); holding a 60s duplicate-request guard")
                            :format(part.name,beforeMoney,_inventory:GetMoney())
                    end
                    mihShopRetryAfter[part.name]=nil
                    moduleLog("INFO","[CombatFarm][StandFarm][MIH][Shop] Purchase confirmed after inventory replication: "..part.name)
                end
            end
        end
    end
    local stillMissing=missingCorpseParts()
    if #stillMissing>0 then
        return false,"Corpse shop stage incomplete: "..table.concat(stillMissing,", ")
    end
    if currentStandName()=="Made in Heaven" then
        resetHeavensPlanCheckpoints()
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] Made in Heaven replicated during the shop stage; cancelled Heaven's Plan before any DIO OH attempt")
        return true,"Made in Heaven already owned; Heaven's Plan skipped"
    end
    moduleLog("INFO","[CombatFarm][StandFarm][MIH][Shop] All four Saint's Corpse parts confirmed in inventory")

    local token,reason=startStandFarmCombat("Made in Heaven — Heaven's Plan progression")
    if not token then return false,reason end
    local success=false
    local failure=nil
    local pucciPrompt=nil
    local jotaroPrompt=nil
    local mihWatchActive=true

    local function confirmMIHComplete()
        if currentStandName()~="Made in Heaven" then return false end
        if not success then
            success=true
            failure=nil
            resetHeavensPlanCheckpoints()
            moduleLog("INFO","[CombatFarm][StandFarm][MIH] Made in Heaven confirmed live during Heaven's Plan; cancelling all remaining quest and DIO OH work")
            if token==runId and activeMode=="StandFarm" then
                finishStandFarmCombat(token,"Made in Heaven already confirmed; DIO OH farming cancelled")
            end
        end
        return true
    end

    -- PlayerStats.Stand may replicate after Pucci closes the final dialogue.
    -- Watch the authoritative value during every long boss/NPC operation; once
    -- MIH appears, releasing the Stand Farm combat owner makes XenonLock stop.
    task.spawn(function()
        while mihWatchActive and isTokenActive(token,"StandFarm") do
            if confirmMIHComplete() then return end
            task.wait(0.15)
        end
    end)

    -- Heaven's Plan needs one owned copy of each quest item. The item itself
    -- is authoritative across rejoins; a saved baseline captured AFTER pickup
    -- would incorrectly make an already-owned item look missing.
    local baselineBone,baselineDisc=0,0

    local function triggerPucciDialogue()
        local character=Player.Character
        local remote=character and character:FindFirstChild("RemoteEvent")
        local dialogueRoot=ReplicatedStorage:FindFirstChild("Dialogue")
        local pucciDialogue=dialogueRoot and dialogueRoot:FindFirstChild("Pucci")
        if not remote or not remote:IsA("RemoteEvent") then return false end
        if not pucciDialogue then return false end
        auditedFire(remote,"PromptTriggered",pucciDialogue)
        return true
    end

    local function triggerJotaroPathToHeaven()
        local character=Player.Character
        local remote=character and character:FindFirstChild("RemoteEvent")
        local dialogueRoot=ReplicatedStorage:FindFirstChild("Dialogue")
        local pathToHeaven=dialogueRoot and dialogueRoot:FindFirstChild("Path to Heaven")
        if not remote or not remote:IsA("RemoteEvent") then return false end
        if not pathToHeaven then return false end
        auditedFire(remote,"PromptTriggered",pathToHeaven)
        return true
    end

    local function talk(prompt,promptName,label)
        local lowered=tostring(promptName):lower()
        local isPucci=lowered:find("pucci",1,true)~=nil
        local isJotaro=lowered:find("jotaro",1,true)~=nil
        local triggerCallback=nil
        local moved,moveInfo=true,""
        if isPucci then
            prompt=nil
            triggerCallback=triggerPucciDialogue
        elseif isJotaro then
            moved,moveInfo=community:TeleportToPreset("Tallest Peak (JOE / Heaven)","StandFarmAutoMIH")
            if moved then
                task.wait(0.15)
                prompt=nil
                triggerCallback=triggerJotaroPathToHeaven
            end
        end
        if not moved then
            return false,"Could not reach "..tostring(promptName)..": "..tostring(moveInfo)
        end
        if not triggerCallback and (not prompt or not prompt.Parent) then
            return false,"Live "..tostring(promptName).." quest prompt is not streamed after reaching the NPC"
        end
        -- The remote identity identifies the NPC. Do not reject this dialogue
        -- based on visible English strings that can be blank/localized.
        return runPromptDialogueFast(prompt,token,nil,8.0,label,"StandFarm",nil,triggerCallback,false)
    end

    local function runMIHDialogueRemote(dialogueName,label)
        local dialogueRoot=ReplicatedStorage:FindFirstChild("Dialogue")
        local dialogue=dialogueRoot and dialogueRoot:FindFirstChild(dialogueName)
        if not dialogue then
            return false,"ReplicatedStorage.Dialogue."..tostring(dialogueName).." is unavailable"
        end
        moduleLog("INFO","[CombatFarm][StandFarm][MIH][Dialogue] Triggering Dialogue."..tostring(dialogueName))
        local ok,info=runPromptDialogueFast(nil,token,nil,8.0,label,"StandFarm",nil,function()
            local character=Player.Character
            local remote=character and character:FindFirstChild("RemoteEvent")
            if not remote or not remote:IsA("RemoteEvent") then return false end
            auditedFire(remote,"PromptTriggered",dialogue)
            return true
        end,false)
        if ok then
            moduleLog("INFO","[CombatFarm][StandFarm][MIH][Dialogue] "..tostring(dialogueName).." conversation completed: "..tostring(info))
        end
        return ok,info
    end

    local function enterHeavenDimension()
        if mihDimensionEnteredRuntime then
            return true,"Heaven Dimension entry already confirmed in this runtime"
        end
        local moved,moveInfo=community:TeleportToPreset("Tallest Peak (JOE / Heaven)","StandFarmAutoMIH")
        if not moved then
            return false,"Could not reach Jotaro at Tallest Peak: "..tostring(moveInfo)
        end
        local entered,entryInfo=runMIHDialogueRemote(
            "Path to Heaven","Jotaro Tallest Peak — enter Heaven Dimension")
        if not entered then
            return false,"Jotaro Tallest Peak Path to Heaven dialogue did not complete: "..tostring(entryInfo)
        end
        mihDimensionEnteredRuntime=true
        _config:Set("StandFarmMIHDioQuestAccepted",false)
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] Jotaro Tallest Peak handoff completed; session-only Heaven Dimension checkpoint saved")
        return true,entryInfo
    end

    local dioQuestAccepted=false
    local function acceptDioOHQuest(label)
        if dioQuestAccepted then return true,"DIO OH quest already accepted in this run" end
        local accepted,questInfo=runMIHDialogueRemote(
            "Heaven Ascension DIO Quest",label or "Jotaro inside Heaven Dimension — accept DIO OH quest")
        if not accepted then
            _config:Set("StandFarmMIHDioQuestAccepted",false)
            return false,"Jotaro inside Heaven Dimension did not grant the Heaven Ascension DIO quest: "..tostring(questInfo)
        end
        dioQuestAccepted=true
        _config:Set("StandFarmMIHDioQuestAccepted",true)
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] Heaven Ascension DIO quest accepted; DIO OH can now be targeted")
        return true,questInfo
    end

    local trackerBefore=readPucciObjectiveText()
    local trackerBeforeLower=trackerBefore:lower():gsub("’","'")
    local recoveredBoneObjective=trackerBeforeLower:find("dio's bone",1,true)
        or trackerBeforeLower:find("dios bone",1,true)
        or trackerBeforeLower:find("help jotaro",1,true)
        or (trackerBeforeLower:find("jotaro",1,true) and trackerBeforeLower:find("heaven",1,true))
    local recoveredDiscObjective=trackerBeforeLower:find("jotaro's disc",1,true)
        or trackerBeforeLower:find("jotaros disc",1,true)
        or trackerBeforeLower:find("jotaro kujo [6]",1,true)
    local recoveredDimensionObjective=trackerBeforeLower:find("path to heaven",1,true)
        or trackerBeforeLower:find("heaven ascension dio",1,true)
        or trackerBeforeLower:find("heaven ascended dio",1,true)
        or trackerBeforeLower:find("heaven dimension",1,true)
    local ownedBone=_inventory:Count("Dio's Bone")
    local ownedDisc=_inventory:Count("Jotaro's Disc")
    local recoveredHeavenCheckpoint=recoveredBoneObjective or recoveredDiscObjective
        or recoveredDimensionObjective or ownedBone>0 or ownedDisc>0

    if _config:Get("StandFarmMIHHeavenStarted")~=true then
        if recoveredHeavenCheckpoint then
            _config:Set("StandFarmMIHHeavenStarted",true)
            moduleLog("INFO",("[CombatFarm][StandFarm][MIH][SessionResume] Recovered existing Heaven's Plan checkpoint; skipping Pucci start dialogue | Dio's Bone=%d | Jotaro's Disc=%d | tracker=%s")
                :format(ownedBone,ownedDisc,string.sub(trackerBefore,1,180)))
        else
            local ok,info=talk(pucciPrompt,"Pucci (Heaven's Plan)","Pucci Heaven's Plan start")
            if not ok then
                failure="Pucci Heaven's Plan dialogue not confirmed: "..tostring(info)
            else
                _config:Set("StandFarmMIHHeavenStarted",true)
                _config:Set("StandFarmMIHGateAccepted",false)
                _config:Set("StandFarmMIHDiscStarted",false)
                _config:Set("StandFarmMIHBoneStarted",false)
                moduleLog("INFO","[CombatFarm][StandFarm][MIH] Pucci start dialogue completed; continuing to Jotaro's Path to Heaven")
            end
        end
    end

    local missing=missingCorpseParts()
    if not failure and #missing>0 then
        failure="Heaven Dimension is locked. Obtain these four Saint's Corpse parts before entering: "
            ..table.concat(missing,", ")
    end

    local function detectMIHObjective()
        local text=readPucciObjectiveText()
        local normalized=text:lower():gsub("’","'")
        local wantsBone=normalized:find("dio's bone",1,true)
            or normalized:find("dios bone",1,true)
            or normalized:find("heaven ascension dio",1,true)
            or normalized:find("heaven ascended dio",1,true)
        local wantsDisc=normalized:find("jotaro's disc",1,true)
            or normalized:find("jotaros disc",1,true)
            or normalized:find("jotaro kujo [6]",1,true)
        if wantsBone and not wantsDisc then return "bone",text end
        if wantsDisc and not wantsBone then return "disc",text end
        return nil,text
    end

    local function obtainBone()
        _config:Set("StandFarmMIHBoneStarted",true)
        local attempts=0
        while isTokenActive(token,"StandFarm") and not confirmMIHComplete()
            and _inventory:Count("Dio's Bone")<1 do
            attempts=attempts+1
            if attempts>100 then
                return false,"Stopped after 100 Heaven Ascension DIO attempts without a new DIO's Bone"
            end

            -- Tallest Peak is only the one-time dimension entrance. Inside the
            -- dimension, Jotaro's quest remote must be accepted before every
            -- DIO OH attempt, including after a kill without a Bone drop.
            local questReady,questInfo=acceptDioOHQuest(
                ("Accept DIO OH quest before attempt %d"):format(attempts))
            if not questReady then return false,questInfo end

            local beforeBone=_inventory:Count("Dio's Bone")
            if confirmMIHComplete() then
                return false,"Made in Heaven already confirmed; stopped DIO OH farming"
            end
            local defeated,defeatInfo=defeatOneStandFarmTarget(token,{
                "Heaven Ascension DIO","Heaven Ascended DIO","DIO (Heaven Ascended)","DIO Heaven Ascension"
            },"Heaven Ascension DIO",90)
            if confirmMIHComplete() then
                return false,"Made in Heaven confirmed during DIO OH combat; stopped further attempts"
            end
            if not defeated then return false,defeatInfo end

            dioQuestAccepted=false
            _config:Set("StandFarmMIHDioQuestAccepted",false)

            local dropDeadline=tick()+6
            while isTokenActive(token,"StandFarm") and not confirmMIHComplete()
                and tick()<dropDeadline and _inventory:Count("Dio's Bone")<=beforeBone do
                task.wait(0.1)
            end
            if _inventory:Count("Dio's Bone")<=beforeBone then
                moduleLog("INFO","[CombatFarm][StandFarm][MIH] DIO OH defeated without DIO's Bone; reacquiring the in-dimension Jotaro quest before the next attempt")
            end
        end
        if confirmMIHComplete() then
            return false,"Made in Heaven confirmed; no more DIO OH attempts are needed"
        end
        return _inventory:Count("Dio's Bone")>baselineBone,"DIO's Bone count was not increased"
    end

    local function obtainDisc()
        _config:Set("StandFarmMIHDiscStarted",true)
        local teleported,teleportInfo=community:TeleportToPreset("Jotaro Part 6","StandFarmAutoMIH")
        if not teleported then
            return false,"Could not reach Jotaro [6]'s documented spawn: "..tostring(teleportInfo)
        end
        local attempts=0
        while isTokenActive(token,"StandFarm") and not confirmMIHComplete()
            and _inventory:Count("Jotaro's Disc")<1 do
            attempts=attempts+1
            if attempts>100 then
                return false,"Stopped after 100 Jotaro Kujo [6] attempts without a new Jotaro's Disc"
            end

            local beforeDisc=_inventory:Count("Jotaro's Disc")
            if confirmMIHComplete() then
                return false,"Made in Heaven confirmed; stopped Jotaro Disc farming"
            end
            local defeated,defeatInfo=defeatNPCFarmListedTarget(token,{
                "Jotaro Kujo","Jotaro Kujo [6]","Jotaro Kujo (6)","Jotaro [6]","Jotaro Part 6"
            },"Jotaro Kujo [6]",90)
            if confirmMIHComplete() then
                return false,"Made in Heaven confirmed during Jotaro combat; stopped further attempts"
            end
            if not defeated then return false,defeatInfo end

            local dropDeadline=tick()+6
            while isTokenActive(token,"StandFarm") and not confirmMIHComplete()
                and tick()<dropDeadline and _inventory:Count("Jotaro's Disc")<=beforeDisc do
                task.wait(0.1)
            end
            if _inventory:Count("Jotaro's Disc")<=beforeDisc then
                moduleLog("INFO","[CombatFarm][StandFarm][MIH] Jotaro [6] defeated; Disc not received, waiting for the exact boss to respawn")
            end
        end
        if confirmMIHComplete() then
            return false,"Made in Heaven confirmed; no more Jotaro Disc attempts are needed"
        end
        return _inventory:Count("Jotaro's Disc")>baselineDisc,"Jotaro's Disc count was not increased"
    end

    -- The Disc is the final Heaven's Plan item before Pucci's completion dialogue.
    -- Refresh C-Moon at Tallest Peak: if already summoned, desummon first; then summon.
    local function refreshStandAtTallestPeak()
        if not isTokenActive(token,"StandFarm") then
            return false,"Stand Farm progression token is no longer active"
        end
        local moved,moveInfo=community:TeleportToPreset("Tallest Peak (JOE / Heaven)","StandFarmAutoMIH")
        if not moved then
            return false,"Could not reach Tallest Peak for the C-Moon summon refresh: "..tostring(moveInfo)
        end
        task.wait(0.2)
        local character=Player.Character
        if not character then return false,"Character unavailable at Tallest Peak" end
        local function stillActive()
            return isTokenActive(token,"StandFarm") and Player.Character==character
        end
        local off,offInfo=_inventory:SetStandSummoned(false,character,stillActive)
        if not off then
            return false,"Could not confirm C-Moon desummoned at Tallest Peak: "..tostring(offInfo)
        end
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] C-Moon desummon state confirmed at Tallest Peak")
        local on,onInfo=_inventory:SetStandSummoned(true,character,stillActive)
        if not on then
            return false,"Could not confirm C-Moon summoned at Tallest Peak: "..tostring(onInfo)
        end
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] C-Moon summon state confirmed at Tallest Peak")
        return true,"C-Moon refreshed at Tallest Peak"
    end

    local needBone=_inventory:Count("Dio's Bone")<1
    local needDisc=_inventory:Count("Jotaro's Disc")<1
    moduleLog("INFO",("[CombatFarm][StandFarm][MIH] Live item checkpoint | Dio's Bone=%d (%s) | Jotaro's Disc=%d (%s)")
        :format(_inventory:Count("Dio's Bone"),needBone and "missing" or "owned",
            _inventory:Count("Jotaro's Disc"),needDisc and "missing" or "owned"))

    -- 1) Jotaro outside at Tallest Peak -> Path to Heaven -> dimension entry.
    -- 2) Jotaro inside dimension -> Heaven Ascension DIO Quest.
    -- 3) After every DIO OH kill without a Bone, reacquire only step 2.
    if not failure and not success and needBone then
        local dimensionReady,dimensionInfo=enterHeavenDimension()
        if not dimensionReady then
            failure="Could not enter Heaven Dimension through Jotaro at Tallest Peak: "..tostring(dimensionInfo)
        else
            local questReady,questInfo=acceptDioOHQuest("Initial Heaven Ascension DIO quest")
            if not questReady then
                failure=questInfo
                -- Keep the successful Path to Heaven checkpoint. Retry the
                -- in-dimension Jotaro quest without sending the player back
                -- to Tallest Peak on a transient dialogue failure.
            end
        end
    end

    local objective,objectiveText=detectMIHObjective()
    if not failure and not success and needBone then
        -- This exact remote is the DIO OH quest giver, so it outranks stale
        -- HUD text left behind by Pucci or the prior Jotaro interaction.
        objective="bone"
        objectiveText="Heaven Ascension DIO Quest accepted from Jotaro inside Heaven Dimension"
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] Exact DIO OH quest remote is authoritative; targeting DIO OH regardless of stale HUD text")
    end
    if not failure and not success and (not objective or (not needBone and not needDisc)) then
        if needBone or needDisc then
            failure="The live Heaven's Plan objective did not identify exactly one required item after the Jotaro handoff. HUD: "
                ..tostring(objectiveText):sub(1,260)
        end
    end

    local stage=0
    while not failure and not success and isTokenActive(token,"StandFarm")
        and (needBone or needDisc) and stage<2 do
        stage=stage+1
        if objective=="bone" and needBone then
            moduleLog("INFO","[CombatFarm][StandFarm][MIH] HUD objective requests DIO's Bone; targeting Heaven Ascension DIO")
            local obtained,obtainInfo=obtainBone()
            if not obtained and not success then failure=obtainInfo
            elseif not success then
                needBone=false
                moduleLog("INFO","[CombatFarm][StandFarm][MIH] New DIO's Bone confirmed")
            end
        elseif objective=="disc" and needDisc then
            moduleLog("INFO","[CombatFarm][StandFarm][MIH] HUD objective requests Jotaro's Disc; targeting Jotaro Kujo [6]")
            local obtained,obtainInfo=obtainDisc()
            if not obtained and not success then failure=obtainInfo
            elseif not success then
                needDisc=false
                moduleLog("INFO","[CombatFarm][StandFarm][MIH] New Jotaro's Disc confirmed")
            end
        elseif (objective=="bone" and not needBone) or (objective=="disc" and not needDisc) then
            moduleLog("INFO","[CombatFarm][StandFarm][MIH] Objective item already increased during this quest; handing the stage back to Pucci")
        else
            failure=("The HUD objective (%s) does not match the remaining post-quest item requirements")
                :format(tostring(objective or "unknown"))
        end

        if not failure and not success and (needBone or needDisc) then
            local turned,turnInfo=talk(pucciPrompt,"Pucci (Heaven's Plan)","Pucci next Heaven's Plan objective")
            if not turned then
                failure="Pucci did not advance to the next Heaven's Plan objective: "..tostring(turnInfo)
            else
                local previousObjective=objective
                local expectedObjective=needBone and "bone" or (needDisc and "disc" or nil)
                local objectiveDeadline=tick()+18
                local nextObjectiveLog=tick()+3
                objective=nil
                repeat
                    local candidate,candidateText=detectMIHObjective()
                    objectiveText=candidateText
                    if candidate==expectedObjective and candidate~=previousObjective then
                        objective=candidate
                        break
                    end
                    if tick()>=nextObjectiveLog then
                        nextObjectiveLog=tick()+3
                        moduleLog("INFO",("[CombatFarm][StandFarm][MIH] Pucci conversation completed; waiting for objective replication (%s) | detected=%s")
                            :format(tostring(expectedObjective),tostring(candidate or "not visible yet")))
                    end
                    task.wait(0.25)
                until tick()>=objectiveDeadline or not isTokenActive(token,"StandFarm") or success

                if not objective then
                    failure=("Pucci conversation completed, but the new %s objective was not replicated within 18s. Previous=%s | HUD: %s")
                        :format(tostring(expectedObjective or "Bone/Disc"),tostring(previousObjective or "unknown"),
                            tostring(objectiveText):sub(1,260))
                else
                    moduleLog("INFO","[CombatFarm][StandFarm][MIH] Pucci next objective confirmed by HUD: "..tostring(objective))
                end
            end
        end
    end

    if not failure and not success and (needBone or needDisc) then
        failure="Heaven's Plan did not confirm both post-quest items within two detected objective stages"
    end


    if not failure and not success and isTokenActive(token,"StandFarm") then
        local refreshed,refreshInfo=refreshStandAtTallestPeak()
        if not refreshed then
            failure="Tallest Peak C-Moon summon refresh failed: "..tostring(refreshInfo)
        end
    end

    if not failure and not success and isTokenActive(token,"StandFarm") then
        local pucciFinal,finalInfo=talk(pucciPrompt,"Pucci (Heaven's Plan)","Pucci final Made in Heaven dialogue")
        if not pucciFinal then
            failure="Pucci final dialogue did not complete: "..tostring(finalInfo)
        else
            local confirmDeadline=tick()+25
            repeat
                if confirmMIHComplete() then break end
                task.wait(0.2)
            until tick()>=confirmDeadline or not isTokenActive(token,"StandFarm")
        end
    end

    if not success and not failure and isTokenActive(token,"StandFarm") then
        failure="Pucci dialogue completed, but the server did not confirm Made in Heaven in PlayerStats.Stand within the 25-second replication window"
    end

    mihWatchActive=false
    if currentStandName()=="Made in Heaven" then
        confirmMIHComplete()
    end
    if success then failure=nil end

    if success then
        resetHeavensPlanCheckpoints()
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] Made in Heaven confirmed")
    end

    if token==runId and activeMode=="StandFarm" then
        finishStandFarmCombat(token,success and "Made in Heaven obtained" or tostring(failure or "Stopped"))
    end
    return success,failure or (success and "Made in Heaven obtained" or "Stopped")
end



function CombatFarm:Stop()
    local previousMode = activeMode
    runId = runId + 1
    stopRequested = true
    isRunning = false
    activeMode = nil
    sessionQuestName = nil
    questCompleted = false
    _movement:SetNoclip(false)
    _movement:ClearFocus()
    _movement:FixCamera()
    if previousMode == "NPC" or previousMode == "Quest" then
        goToSafeSpot(tostring(previousMode) .. " Farm disabled")
    elseif previousMode == "StandFarm" then
        goToSafeSpot("Stand Farm progression combat stopped")
    elseif previousMode == "DioHeaven" then
        goToSafeSpot("DIO Heaven Farm stopped")
    elseif previousMode == "AutoPrestige" then
        -- Stop invalidates runId, so DefeatTarget's own cleanup is skipped. Recover the owner from
        -- the under-target position; forced so the 0.75s throttle cannot skip it. NPC/Quest unchanged.
        goToSafeSpot("Auto Prestige combat stopped", false, true)
    end
    if previousMode == "PlayerTarget" then
        moduleLog("INFO", "[CombatFarm][PlayerTarget] Cancelled manually; focus, camera and movement restored.")
    end
    resumeItemFarmAfterCombat()
    moduleLog("INFO", "[CombatFarm] Stopped immediately and cleaned combat state.")
end

function CombatFarm:ReleaseStandFarmItemPause()
    if _config and _config:Get("StandFarmEnabled")==true then
        return false,"Stand Farm still owns the worker"
    end
    return resumeItemFarmAfterCombat(true)
end

function CombatFarm:IsBusy() return isRunning or outstandingTasks > 0 end

function CombatFarm:IsRunning()
    return isRunning, activeMode
end

function CombatFarm:Destroy()
    self:Stop()
    resumeItemFarmAfterCombat()
    if questWatcherConnection then
        pcall(function() questWatcherConnection:Disconnect() end)
        questWatcherConnection = nil
    end
end

-- Export contract guard: fail during module load instead of later inside UI.Create.
assert(type(CombatFarm.Init) == "function", "CombatFarm export missing Init")
assert(type(CombatFarm.StartNPC) == "function", "CombatFarm export missing StartNPC")
assert(type(CombatFarm.StartQuest) == "function", "CombatFarm export missing StartQuest")
assert(type(CombatFarm.DefeatTarget) == "function", "CombatFarm export missing DefeatTarget")
assert(type(CombatFarm.StartPlayerTarget) == "function", "CombatFarm export missing StartPlayerTarget")
assert(type(CombatFarm.RunPucciGreenBabyQuest) == "function", "CombatFarm export missing RunPucciGreenBabyQuest")
assert(type(CombatFarm.DefeatStandFarmTarget) == "function", "CombatFarm export missing DefeatStandFarmTarget")
assert(type(CombatFarm.RunStandFarmDialogue) == "function", "CombatFarm export missing RunStandFarmDialogue")
assert(type(CombatFarm.ExchangeRequiemArrow) == "function", "CombatFarm export missing ExchangeRequiemArrow")
assert(type(CombatFarm.RunMIHFinal) == "function", "CombatFarm export missing RunMIHFinal")
assert(type(CombatFarm.StartDioHeavenFarm) == "function", "CombatFarm export missing StartDioHeavenFarm")
assert(type(CombatFarm.Stop) == "function", "CombatFarm export missing Stop")
assert(type(CombatFarm.IsRunning) == "function", "CombatFarm export missing IsRunning")

return CombatFarm
