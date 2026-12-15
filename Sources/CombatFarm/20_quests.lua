-- QUEST FARM
-- =============================================
local function questLevelFromName(name)
    local n = tostring(name or "")
    return tonumber(n:match("%[Lvl%.?%s*(%d+)%+%]"))
        or tonumber(n:match("[Ll]vl%.?%s*(%d+)%+"))
end

local function getBestQuest()
    local stats = Player:FindFirstChild("PlayerStats")
    local levelObj = stats and stats:FindFirstChild("Level")
    local level = levelObj and tonumber(levelObj.Value) or 0
    -- User-selected Auto Choose policy: once level 25 is reached, keep
    -- choosing William Zeppeli's Vampire quest rather than Doppio/Dio.
    -- Do not touch the battle controller or change manually selected quests.
    local vampireQuest = "William Zeppeli [Lvl. 25+]"
    if level >= 25 then
        moduleLog("INFO", ("[CombatFarm][QuestChoice] Auto Choose priority: %s -> Vampire (level %d)")
            :format(vampireQuest, level))
        return vampireQuest
    end

    local best = nil
    local bestReq = -1

    for questName, data in pairs(questInfo) do
        if data.autoChoose == true and data.enemy and not data.special then
            local req = questLevelFromName(questName)
            if req and req <= level and req > bestReq then
                bestReq = req
                best = questName
            elseif req and req <= level and req == bestReq and best then
                local dialogues = workspace:FindFirstChild("Dialogues")
                if dialogues and dialogues:FindFirstChild(questName) and not dialogues:FindFirstChild(best) then
                    best = questName
                end
            end
        end
    end

    if best then
        moduleLog("INFO", ("[CombatFarm] Auto Choose selected highest normal quest: %s (player level %s)"):format(
            tostring(best), tostring(level)
        ))
    end
    return best
end

readQuestState = function()
    local stats = Player:FindFirstChild("PlayerStats")
    if not stats then return nil, nil end

    local progressObj = stats:FindFirstChild("QuestProgress")
    local maxProgressObj = stats:FindFirstChild("QuestMaxProgress")

    local progress = progressObj and tonumber(progressObj.Value) or 0
    local maxProgress = maxProgressObj and tonumber(maxProgressObj.Value) or 0
    return progress, maxProgress
end

local function clickDialogueButton(btn)
    if not btn or not btn:IsA("GuiButton") then return false end

    local signal = btn.MouseButton1Click
    -- TestAll proved connection:Fire() is often the only effective input
    -- for YBA's ClientFunctions dialogue callbacks.
    if type(getconnections) == "function" then
        local ok, connections = pcall(getconnections, signal)
        if ok and type(connections) == "table" then
            for _, connection in pairs(connections) do
                if connection then
                    local fire = nil
                    pcall(function() fire = connection.Fire end)
                    if type(fire) == "function" then
                        local fired = pcall(function() connection:Fire() end)
                        if fired then return true end
                    end
                    local fn = nil
                    pcall(function() fn = connection.Function end)
                    if type(fn) == "function" and pcall(fn) then
                        return true
                    end
                end
            end
        end
    end

    if type(firesignal) == "function" and pcall(firesignal, signal) then
        return true
    end

    -- VIM needs a visible GUI. Only use when internal input APIs are missing;
    -- caller restores the original ScreenGui state on failure/exit.
    local gui = btn:FindFirstAncestorWhichIsA("ScreenGui")
    if gui then
        pcall(function() gui.Enabled = true end)
    end
    local ok = pcall(function()
        local pos = btn.AbsolutePosition
        local size = btn.AbsoluteSize
        local x = pos.X + size.X * 0.5
        local y = pos.Y + size.Y * 0.5
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, true, game, 1)
        task.wait(0.03)
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, false, game, 1)
    end)
    return ok
end

local function findDialogueOption(optionName)
    local gui = Player.PlayerGui:FindFirstChild("DialogueGui")
    if not gui then return nil end
    local options = gui:FindFirstChild("Options", true)
    if not options then return nil end
    local option = options:FindFirstChild(optionName)
    if not option then return nil end
    return option:FindFirstChildWhichIsA("GuiButton", true)
end


-- New YBA dialogue callbacks (v1.7974+) store the selected option in callback U[1].
-- DialogueAnalyzer confirmed the quest NPC uses the same ClientFunctions callback shape
-- as Merchant: one MouseButton1Click callback, with U[2] pointing at the option ImageLabel.
local function injectDialogueOption(optionName)
    local btn = findDialogueOption(optionName)
    if not btn or not btn.Visible then return false, "not-ready" end

    local getCon = type(getconnections) == "function" and getconnections or nil
    local setUp = type(setupvalue) == "function" and setupvalue
        or (debug and type(debug.setupvalue) == "function" and debug.setupvalue)
    local getUp = type(getupvalue) == "function" and getupvalue
        or (debug and type(debug.getupvalue) == "function" and debug.getupvalue)

    if not getCon or not setUp then return false, "unsupported" end

    local okConnections, connections = pcall(getCon, btn.MouseButton1Click)
    if not okConnections or type(connections) ~= "table" then
        return false, "no-connections"
    end

    for _, connection in ipairs(connections) do
        local fn = connection and (connection.Function or connection["function"])
        if type(fn) == "function" then
            local structurallyValid = true
            if getUp then
                local okU2, u2 = pcall(getUp, fn, 2)
                -- On the mapped ClientFunctions:2063 callback U[2] is the option ImageLabel.
                -- If the executor exposes U[2], reject unrelated callbacks instead of writing U[1].
                if okU2 and u2 ~= nil then
                    structurallyValid = typeof(u2) == "Instance" and (u2 == btn.Parent or btn:IsDescendantOf(u2))
                end
            end

            if structurallyValid then
                local okSet = pcall(setUp, fn, 1, optionName)
                if okSet then
                    local selectedOk, selected = true, nil
                    if getUp then
                        selectedOk, selected = pcall(getUp, fn, 1)
                    end
                    if not selectedOk or (selected ~= nil and tostring(selected) ~= tostring(optionName)) then
                        continue
                    end

                    -- setupvalue only changes the callback's captured selection; it
                    -- does NOT invoke the callback. Fire the actual event now.
                    local invoked = false
                    local fire = nil
                    pcall(function() fire = connection.Fire end)
                    if type(fire) == "function" then
                        invoked = pcall(function() connection:Fire() end)
                    end
                    if not invoked then
                        invoked = pcall(fn)
                    end
                    if invoked then
                        return true, "selected+callback-fired"
                    end
                end
            end
        end
    end

    return false, "callback-mismatch-or-fire-failed"
end

local function dialogueStageSignature()
    local gui = Player.PlayerGui:FindFirstChild("DialogueGui")
    if not gui then return nil end
    local options = gui:FindFirstChild("Options", true)
    if not options then return nil end

    local parts = {}
    for i = 1, 8 do
        local option = options:FindFirstChild("Option" .. i)
        if option and option.Visible then
            local label = option:FindFirstChildWhichIsA("TextLabel", true)
            local button = option:FindFirstChildWhichIsA("TextButton", true)
            local text = (button and button.Text) or (label and label.Text) or ""
            parts[#parts + 1] = "Option" .. i .. "=" .. tostring(text)
        end
    end
    return #parts > 0 and table.concat(parts, " | ") or nil
end

local function findQuestPrompt(questName)
    local cleanName = tostring(questName):gsub("%s*%[Lvl%.?%s*%d+%+%]%s*$", "")
    -- Build a packed list: ipairs stops at the first nil root in a sparse list.
    local roots = {}
    for _, root in ipairs({
        workspace, ReplicatedStorage
    }) do
        for _, name in ipairs(root == workspace and {"Dialogues"} or {"Dialogue", "NewDialogue"}) do
            local found = root:FindFirstChild(name)
            if found then roots[#roots + 1] = found end
        end
    end

    local best, bestScore = nil, -1
    for _, root in ipairs(roots) do
        if root then
            for _, obj in ipairs(root:GetDescendants()) do
                if obj:IsA("ProximityPrompt") then
                    local score = 0
                    local ancestry = obj:GetFullName():lower()
                    local q = questName:lower()
                    local c = cleanName:lower()
                    if ancestry:find(q, 1, true) then score = score + 100 end
                    if c ~= "" and ancestry:find(c, 1, true) then score = score + 60 end
                    local objectText = tostring(obj.ObjectText or ""):lower()
                    if objectText == q or objectText == c then score = score + 80 end
                    if c ~= "" and objectText:find(c, 1, true) then score = score + 40 end
                    if score > bestScore then
                        best, bestScore = obj, score
                    end
                end
            end
        end
    end
    return bestScore > 0 and best or nil
end

local function acceptQuest(questName, token, expectedMode)
    if questOnCooldown and tick() < cooldownUntil then
        local remaining = math.ceil(cooldownUntil - tick())
        moduleLog("INFO", "[CombatFarm] Quest on cooldown, waiting " .. remaining .. " seconds.")
        return false
    end
    questOnCooldown = false

    local beforeProgress, beforeMax = readQuestState()
    local activeIncomplete = (beforeMax or 0) > 0 and (beforeProgress or 0) < (beforeMax or 0)
    local previousCompleted = (beforeMax or 0) > 0 and (beforeProgress or 0) >= (beforeMax or 0)

    local isQuestSwitch = sessionQuestName ~= questName
    if activeIncomplete and not isQuestSwitch then
        questCompleted = false
        return true
    end
    if isQuestSwitch then
        moduleLog("INFO", ("[CombatFarm][QuestSwitch] Requesting %s with previous global progress=%s/%s. Existing quests will not be completed or abandoned.")
            :format(tostring(questName), tostring(beforeProgress), tostring(beforeMax)))
    end

    local prompt = findQuestPrompt(questName)
    if not prompt then
        moduleLog("WARN", "[CombatFarm] New quest ProximityPrompt not found: " .. questName)
        return false
    end

    -- A completed quest must be turned in first. The Dio/Jotaro logs proved that
    -- the ClickContinue page does not spawn automatically after the kill: it is
    -- created only when Dio's prompt is fired again. Do the turn-in explicitly,
    -- invisibly, using the same line-2088 connection:Fire path proven by Analyzer.
    if previousCompleted and not isQuestSwitch then
        moduleLog("INFO", ("[CombatFarm] Previous quest finished (%s/%s). Instant turn-in: %s...")
            :format(tostring(beforeProgress), tostring(beforeMax), tostring(questName)))

        goToSafeSpot("Turning in completed quest")
        local hold = nil
        pcall(function() hold = _movement:Freeze() end)

        local okTurn, turnInfo = runPromptDialogueFast(prompt, token, nil, 4.00, "Quest turn-in", expectedMode or "Quest")

        if hold then
            pcall(function() _movement:Unfreeze(hold) end)
        end

        if not okTurn then
            moduleLog("WARN", "[CombatFarm][FastDialogue] Quest turn-in was not confirmed: " .. tostring(turnInfo or "unknown"))
            return false
        end

        -- Give PlayerStats a tiny settle window. If the same interaction already
        -- activated the repeat quest, avoid firing the prompt a second time.
        local settleUntil = tick() + 0.25
        repeat
            local p, m = readQuestState()
            if (m or 0) > 0 and (p or 0) < (m or 0) then
                questCompleted = false
                sessionQuestName = questName
                moduleLog("INFO", ("[CombatFarm][FastDialogue] Quest reactivated during turn-in: %s | %s/%s")
                    :format(tostring(questName), tostring(p), tostring(m)))
                return true
            end
            task.wait(0.005)
        until tick() >= settleUntil or not isTokenActive(token, expectedMode or "Quest")

        beforeProgress, beforeMax = readQuestState()
        previousCompleted = (beforeMax or 0) > 0 and (beforeProgress or 0) >= (beforeMax or 0)
    end

    moduleLog("INFO", "[CombatFarm] Opening updated quest dialogue: " .. questName)

    -- Use the already-proven existing-dialogue engine AFTER firing the prompt.
    -- Unlike the older quest fast path this handles both Option1 pages (2063)
    -- and option-less ClickContinue pages (2088), which fixes Officer Sam and
    -- other NPCs whose first page is text-only.
    if type(runPromptDialogueFast) == "function" then
        -- A global progress counter may already be 0/1 for a DIFFERENT quest.
        -- For a switch, confirm dialogue completion rather than treating
        -- the old nonzero QuestMaxProgress as an immediate success.
        local completionCheck = nil
        if not isQuestSwitch then
            completionCheck = function()
                local p, m = readQuestState()
                return (m or 0) > 0 and (p or 0) < (m or 0)
            end
        end
        local okFast, fastInfo = runPromptDialogueFast(
            prompt, token, completionCheck, 4.00, "Quest accept", expectedMode or "Quest")

        if okFast then
            local p, m = readQuestState()
            if (m or 0) > 0 and (p or 0) < (m or 0) then
                sessionQuestName = questName
                questCompleted = false
                moduleLog("INFO", ("[CombatFarm][QuestSwitch] Dialogue completed for %s | progress=%s/%s | %s. Kill credit will be verified independently.")
                    :format(tostring(questName), tostring(p), tostring(m), tostring(fastInfo or "fast")))
                return true
            end
            moduleLog("WARN", ("[CombatFarm][QuestSwitch] Dialogue finished for %s but quest progress is not active (%s/%s).")
                :format(tostring(questName), tostring(p), tostring(m)))
        end

        moduleLog("INFO", "[CombatFarm][FastDialogue] Automatic quest route not confirmed; using compatibility route. " .. tostring(fastInfo or ""))
    end

    -- Compatibility route retained for executors where connection/upvalue APIs
    -- are incomplete. This route may be visible/slower but keeps the farm usable.
    -- Do not fire a second prompt on top of an already-open dialogue.
    local existingDialogue = Player.PlayerGui:FindFirstChild("DialogueGui")
    local opened = existingDialogue ~= nil or pcall(function() fireproximityprompt(prompt) end)
    if not opened then
        moduleLog("WARN", "[CombatFarm] Could not trigger quest prompt: " .. questName)
        return false
    end

    local deadline = tick() + 8
    local lastStageSignature = nil
    local lastAdvanceAt = 0
    local internalStages = 0
    local fallbackClicks = 0

    while tick() < deadline and isTokenActive(token, expectedMode or "Quest") do
        local progress, maxProgress = readQuestState()
        local nowActive = (maxProgress or 0) > 0 and (progress or 0) < (maxProgress or 0)
        if nowActive and (not isQuestSwitch or internalStages > 0 or fallbackClicks > 0) then
            sessionQuestName = questName
            questCompleted = false
            moduleLog("INFO", ("[CombatFarm] Quest dialogue advanced: %s | progress=%s/%s internalStages=%d fallbackClicks=%d; kill credit pending")
                :format(questName, tostring(progress), tostring(maxProgress), internalStages, fallbackClicks))
            return true
        end

        local btn = findDialogueOption("Option1")
        local signature = dialogueStageSignature()
        if btn and btn.Visible and signature then
            local isNewStage = signature ~= lastStageSignature
            local retryExpired = (tick() - lastAdvanceAt) >= 0.45
            if isNewStage or retryExpired then
                local okInject = injectDialogueOption("Option1")
                if okInject then
                    internalStages = internalStages + 1
                    lastStageSignature = signature
                    lastAdvanceAt = tick()
                    task.wait(0.04)
                else
                    if clickDialogueButton(btn) then
                        fallbackClicks = fallbackClicks + 1
                        lastStageSignature = signature
                        lastAdvanceAt = tick()
                    end
                    task.wait(0.08)
                end
            else
                task.wait(0.03)
            end
        else
            -- Some quest pages have no options: advance the actual ClickContinue.
            local dlg = Player.PlayerGui:FindFirstChild("DialogueGui")
            local cont = dlg and dlg:FindFirstChild("ClickContinue", true)
            if cont and cont:IsA("GuiButton") then
                clickDialogueButton(cont)
            end
            task.wait(0.04)
        end
    end

    local progress, maxProgress = readQuestState()
    if (maxProgress or 0) > 0 and (progress or 0) < (maxProgress or 0)
        and (not isQuestSwitch or internalStages > 0 or fallbackClicks > 0) then
        sessionQuestName = questName
        questCompleted = false
        moduleLog("INFO", "[CombatFarm] Quest dialogue accepted after settle: " .. questName)
        return true
    end

    local data = questInfo[questName]
    local mappedCooldown = data and tonumber(data.cooldownSeconds) or 0
    if mappedCooldown and mappedCooldown > 0 then
        questOnCooldown = true
        cooldownUntil = tick() + mappedCooldown
        moduleLog("INFO", ("[CombatFarm] Quest appears unavailable; mapped cooldown %ss: %s")
            :format(tostring(mappedCooldown), tostring(questName)))
    else
        questOnCooldown = false
        moduleLog("WARN", "[CombatFarm] Quest acceptance failed; no cooldown is mapped for this normal quest, so it will retry.")
    end
    return false
end

local function collectItem(itemName, requiredAmount, token)
    local inventory = _inventory
    local movement  = _movement
    local startTime = tick()
    while isTokenActive(token, "Quest") and inventory:Count(itemName) < requiredAmount and (tick() - startTime) < 120 do
        local itemModel = nil
        local itemsFolder = workspace.Item_Spawns and workspace.Item_Spawns.Items
        if itemsFolder then
            for _, model in pairs(itemsFolder:GetChildren()) do
                if model:IsA("Model") then
                    local prompt = model:FindFirstChildWhichIsA("ProximityPrompt")
                    if prompt and prompt.ObjectText == itemName and prompt.MaxActivationDistance == 8 then
                        itemModel = model
                        break
                    end
                end
            end
        end
        if itemModel and itemModel.PrimaryPart then
            local hrp = movement:GetCharacter("HumanoidRootPart")
            if hrp then
                local oldCF = hrp.CFrame
                local itemApproach = itemModel.PrimaryPart.CFrame + Vector3.new(0, 3.25, 0)
                local moved = movement:TweenTo(itemApproach)
                if moved then
                    local bv = movement:Freeze()
                    task.wait(0.3)
                    local prompt = itemModel:FindFirstChildWhichIsA("ProximityPrompt")
                    if prompt then fireproximityprompt(prompt) end
                    task.wait(0.6)
                    movement:Unfreeze(bv)
                    movement:TweenToSurface(oldCF, nil, 3.25)
                end
            end
        end
        task.wait(1)
    end
    return inventory:Count(itemName) >= requiredAmount
end

-- Some normal leveling quests open an automatic final DialogueGui after the
-- objective is complete. DialogueAnalyzer mapped Dio/Jotaro's final page as
-- Option1 = "Very well." using the same ClientFunctions:2063 callback used by
-- Merchant and quest acceptance. Hide and clear it before re-taking the quest.
runPromptDialogueFast = function(prompt, token, isComplete, waitTimeout, label, expectedMode, intentTerms, triggerCallback, adoptExistingDialogue)
    if not prompt and type(triggerCallback)~="function" then
        return false, "missing ProximityPrompt/trigger callback"
    end

    waitTimeout = math.max(0.75, tonumber(waitTimeout) or 3.50)
    label = tostring(label or "Quest dialogue")
    local dialogueStartedAt = tick()

    local playerGui = Player:FindFirstChild("PlayerGui")
    if not playerGui then return false, "PlayerGui missing" end

    -- IMPORTANT: this fast quest driver is fully local to CombatFarm.
    -- It does NOT call Inventory dialogue helpers, so Merchant/Auto Sell remains isolated.
    local hiddenGuis = {}
    local function hideDialogue(gui)
        if gui and gui.Parent and gui:IsA("ScreenGui") then
            if hiddenGuis[gui] == nil then
                hiddenGuis[gui] = gui.Enabled
            end
            pcall(function() gui.Enabled = false end)
        end
    end

    -- Never leave a stuck invisible DialogueGui behind after a failed quest.
    -- Restoring the UI is especially important before a future Merchant sale.
    local function finishDialogue(ok, reason)
        for gui, originallyEnabled in pairs(hiddenGuis) do
            if gui and gui.Parent then
                pcall(function() gui.Enabled = originallyEnabled end)
            end
        end
        moduleLog("INFO", ("[CombatFarm][DialogueTiming] %s elapsed=%.3fs; confirmed=%s; %s")
            :format(label, tick() - dialogueStartedAt, tostring(ok), tostring(reason or "")))
        return ok, reason
    end

    local function dialogueGone(originalGui)
        local current = playerGui:FindFirstChild("DialogueGui")
        return current == nil or current ~= originalGui
    end

    local function fireContinueButton(gui)
        if not gui or not gui.Parent then return false, "no-gui" end
        local continueButton = gui:FindFirstChild("ClickContinue", true)
        if not continueButton or not continueButton:IsA("GuiButton") then
            return false, "continue-not-ready"
        end

        local signal = nil
        pcall(function() signal = continueButton.MouseButton1Click end)
        if not signal then
            pcall(function() signal = continueButton.Activated end)
        end
        if not signal then
            return false, "continue-signal-missing"
        end

        -- Same proven order as DialogueAnalyzer TEST ALL, but scoped only to Quest Farm.
        if type(getconnections) == "function" then
            local okConnections, connections = pcall(getconnections, signal)
            if okConnections and type(connections) == "table" then
                for _, connection in ipairs(connections) do
                    local fired = false
                    if connection then
                        if type(connection.Fire) == "function" then
                            fired = pcall(function() connection:Fire() end)
                        end
                        if not fired then
                            local fn = nil
                            pcall(function() fn = connection.Function end)
                            if type(fn) == "function" then
                                fired = pcall(fn)
                            end
                        end
                    end
                    if fired then
                        return true, "connection"
                    end
                end
            end
        end

        if type(firesignal) == "function" then
            local ok = pcall(function() firesignal(signal) end)
            if ok then
                return true, "firesignal"
            end
        end

        return false, "continue-fire-failed"
    end

    local function processExistingDialogue(gui, timeout)
        if not gui or not gui.Parent then return true, "already-closed" end
        hideDialogue(gui)

        local originalGui = gui
        local deadline = tick() + math.max(0.35, timeout or 1.50)
        local lastOptionAdvanceAt = 0
        local lastOptionSignature = nil
                local lastContinueAt = 0
        local optionAdvances = 0
        local continueAdvances = 0
        local intentConfirmed = intentTerms == nil
        local intentDeadline = tick() + 2.0

        local function dialogueMatchesIntent(currentGui)
            if intentTerms == nil then return true end
            if not currentGui then return false end
            local terms = type(intentTerms) == "table" and intentTerms or {intentTerms}
            local fragments = {}
            for _, object in ipairs(currentGui:GetDescendants()) do
                if (object:IsA("TextLabel") or object:IsA("TextButton")) then
                    local visible = false
                    pcall(function() visible = object.Visible end)
                    if visible then
                        local value = ""
                        pcall(function() value = tostring(object.Text or "") end)
                        if value ~= "" then fragments[#fragments + 1] = value:lower() end
                    end
                end
            end
            local combined = table.concat(fragments, " | ")
            for _, term in ipairs(terms) do
                local expected = tostring(term or ""):lower()
                if expected ~= "" and combined:find(expected, 1, true) then
                    return true
                end
            end
            return false
        end

        while tick() < deadline and isTokenActive(token, expectedMode or "Quest") do
            if type(isComplete) == "function" then
                local okDone, done = pcall(isComplete)
                if okDone and done == true then
                    return true, ("complete option=%d continue=%d"):format(optionAdvances, continueAdvances)
                end
            elseif dialogueGone(originalGui) then
                return true, ("closed option=%d continue=%d"):format(optionAdvances, continueAdvances)
            end

            if not intentConfirmed then
                if dialogueMatchesIntent(originalGui) then
                    intentConfirmed = true
                elseif tick() >= intentDeadline then
                    local expected = type(intentTerms) == "table" and table.concat(intentTerms, ", ") or tostring(intentTerms)
                    return false, "dialogue did not contain the required intent text: " .. expected
                else
                    task.wait(0.025)
                    continue
                end
            end

            local current = playerGui:FindFirstChild("DialogueGui")
            if current ~= originalGui then
                if type(isComplete) ~= "function" then
                    return true, ("closed option=%d continue=%d"):format(optionAdvances, continueAdvances)
                end
                originalGui = current
                if not originalGui then
                    task.wait(0.01)
                    continue
                end
            end

            if originalGui then
                hideDialogue(originalGui)

                local option = findDialogueOption("Option1")
                if option and option.Visible then
                    local stage = dialogueStageSignature()
                    local pageChanged = stage ~= lastOptionSignature
                    if pageChanged or tick() - lastOptionAdvanceAt >= 0.60 then
                        lastOptionSignature = stage
                        local advanced, route = injectDialogueOption("Option1")
                        if not advanced then
                            advanced = clickDialogueButton(option)
                            route = "button-event-fallback"
                        end

                        if advanced then
                            optionAdvances = optionAdvances + 1
                            lastOptionAdvanceAt = tick()
                            if optionAdvances <= 4 or optionAdvances % 10 == 0 then
                                moduleLog("INFO",("[CombatFarm][PucciDialogue] Option1 callback fired | count=%d | route=%s")
                                    :format(optionAdvances,tostring(route or "unknown")))
                            end
                            task.wait(0.08)
                        else
                            task.wait(0.05)
                        end
                    else
                        task.wait(0.025)
                    end
                else
                    -- ClickContinue is a page advance, not a held input. Throttle
                    -- it so one unchanged page cannot consume multiple choices.
                    if tick() - lastContinueAt >= 0.25 then
                        local okContinue, route = fireContinueButton(originalGui)
                        if okContinue then
                            continueAdvances = continueAdvances + 1
                            lastContinueAt = tick()
                            if continueAdvances <= 4 or continueAdvances % 10 == 0 then
                                moduleLog("INFO",("[CombatFarm][PucciDialogue] ClickContinue fired | count=%d | route=%s")
                                    :format(continueAdvances,tostring(route or "unknown")))
                            end
                            task.wait(0.08)
                        else
                            task.wait(0.05)
                        end
                    else
                        task.wait(0.025)
                    end
                end
            else
                task.wait(0.01)
            end
        end

        if type(isComplete) == "function" then
            local okDone, done = pcall(isComplete)
            if okDone and done == true then
                return true, ("complete option=%d continue=%d"):format(optionAdvances, continueAdvances)
            end
        elseif dialogueGone(originalGui) then
            return true, ("closed option=%d continue=%d"):format(optionAdvances, continueAdvances)
        end

        return false, ("timeout option=%d continue=%d"):format(optionAdvances, continueAdvances)
    end

    -- Resume an already-open MIH dialogue instead of firing another NPC remote.
    -- If it remains stuck, return without reopening the conversation on retries.
    local stale = playerGui:FindFirstChild("DialogueGui")
    if stale then
        hideDialogue(stale)
        local staleOk, staleInfo = processExistingDialogue(
            stale, adoptExistingDialogue and math.max(waitTimeout,6.0) or 1.25)
        if adoptExistingDialogue then
            if staleOk or not stale.Parent then
                return finishDialogue(true, "resumed existing DialogueGui: "..tostring(staleInfo or "closed"))
            end
            return finishDialogue(false, "existing DialogueGui could not be advanced: "..tostring(staleInfo))
        end
        if not staleOk and stale.Parent then
            return finishDialogue(false, "stale quest DialogueGui could not be cleared: "..tostring(staleInfo))
        end
        task.wait(0.01)
    end

    local gui = nil
    local childConnection = nil
    childConnection = playerGui.ChildAdded:Connect(function(child)
        if child.Name == "DialogueGui" then
            gui = child
            hideDialogue(child)
        end
    end)

    local fired, fireErr = pcall(function()
        if type(triggerCallback)=="function" then
            local result=triggerCallback()
            if result==false then error("custom dialogue trigger returned false") end
            return result
        end
        return fireproximityprompt(prompt)
    end)
    if not fired or fireErr==false then
        if childConnection then pcall(function() childConnection:Disconnect() end) end
        return finishDialogue(false, "prompt/remote trigger failed: " .. tostring(fireErr))
    end

    local appearDeadline = tick() + math.min(waitTimeout, 3.50)
    while not gui and tick() < appearDeadline and isTokenActive(token, expectedMode or "Quest") do
        if type(isComplete) == "function" then
            local okDone, done = pcall(isComplete)
            if okDone and done == true then
                if childConnection then
                    pcall(function() childConnection:Disconnect() end)
                end
                return finishDialogue(true, "quest state changed before DialogueGui")
            end
        end
        local existing = playerGui:FindFirstChild("DialogueGui")
        if existing then
            gui = existing
            hideDialogue(existing)
            break
        end
        task.wait(0.002)
    end

    if childConnection then
        pcall(function() childConnection:Disconnect() end)
    end

    if not gui then
        -- Some quests can update PlayerStats without ever rendering a dialogue.
        if type(isComplete) == "function" then
            local okDone, done = pcall(isComplete)
            if okDone and done == true then
                return finishDialogue(true, "state changed without DialogueGui")
            end
        end
        return finishDialogue(false, label .. " DialogueGui did not appear")
    end

    local okFast, info = processExistingDialogue(gui, waitTimeout)
    if okFast then
        moduleLog("INFO", ("[CombatFarm][LocalDialogue] %s cleared: %s"):format(label, tostring(info or "fast")))
        return finishDialogue(true, info)
    end

    return finishDialogue(false, tostring(info or (label .. " local route failed")))
end

local DIO_HEAVEN_NPC_ALIASES = {
    "Heaven Ascension DIO",
    "Heaven Ascended DIO",
    "DIO (Heaven Ascended)",
    "DIO Heaven Ascension",
}

local function runDioHeavenQuest(token)
    local dialogueRoot = ReplicatedStorage:FindFirstChild("Dialogue")
    local questDialogue = dialogueRoot and dialogueRoot:FindFirstChild("Heaven Ascension DIO Quest")
    local character = Player.Character
    local remote = character and character:FindFirstChild("RemoteEvent")

    if not questDialogue or not remote or not remote:IsA("RemoteEvent") then
        moduleLog("WARN", "[CombatFarm][Quest][DIO OH] Jotaro quest dialogue or Character RemoteEvent is unavailable.")
        return false
    end

    local fired, fireError = pcall(function()
        auditedFire(remote, "PromptTriggered", questDialogue)
    end)
    if not fired then
        moduleLog("WARN", "[CombatFarm][Quest][DIO OH] Jotaro quest remote failed: " .. tostring(fireError))
        return false
    end

    moduleLog("INFO", "[CombatFarm][Quest][DIO OH] Fired Heaven Ascension DIO quest remote; searching for the boss.")
    if not waitToken(0.45, token, "Quest") then return false end

    local deadline = tick() + 90
    local nextLog = tick() + 20
    local target, source = getClosestNPCByAliases(DIO_HEAVEN_NPC_ALIASES)
    while isTokenActive(token, "Quest") and not target and tick() < deadline do
        if tick() >= nextLog then
            nextLog = tick() + 20
            moduleLog("INFO", "[CombatFarm][Quest][DIO OH] Waiting for a live Heaven Ascension DIO model.")
        end
        task.wait(0.25)
        target, source = getClosestNPCByAliases(DIO_HEAVEN_NPC_ALIASES)
    end

    if not isTokenActive(token, "Quest") then return false end
    if not target then
        moduleLog("WARN", "[CombatFarm][Quest][DIO OH] No live Heaven Ascension DIO model matched the known aliases within 90 seconds.")
        return false
    end

    local targetName = tostring(target.Name)
    moduleLog("INFO", "[CombatFarm][Quest][DIO OH] Boss confirmed: " .. targetName .. " | source=" .. tostring(source or "unknown"))
    local ok, defeated = pcall(killTarget, targetName, token, nil, target)
    if not ok then
        moduleLog("ERROR", "[CombatFarm][Quest][DIO OH] Shared combat routine failed: " .. tostring(defeated))
        return false
    end
    if defeated == true then
        moduleLog("INFO", "[CombatFarm][Quest][DIO OH] Heaven Ascension DIO defeated.")
        return true
    end
    moduleLog("WARN", "[CombatFarm][Quest][DIO OH] Shared combat routine did not confirm the defeat.")
    return false
end

local function runQuestFarm(token)
    local autoChoose = _config:Get("AutoChooseQuest")
    if autoChoose then
        currentQuest = getBestQuest()
    else
        currentQuest = _config:Get("SelectedQuest")
    end

    if not currentQuest or currentQuest == "" then
        moduleLog("INFO", "[CombatFarm] No quest selected or found.")
        return false
    end

    local data = questInfo[currentQuest]
    if not data then
        moduleLog("WARN", "[CombatFarm] Quest was detected by the UI but its objective is not mapped yet: " .. tostring(currentQuest))
        return false
    end
    if data.special == "DIO_HEAVEN" then
        moduleLog("INFO", "[CombatFarm][Quest] Running Heaven Ascension DIO as a Quest Farm objective.")
        return runDioHeavenQuest(token)
    end
    if data.special then
        moduleLog("WARN", "[CombatFarm] Special quest is visible but not automated yet: " .. tostring(currentQuest) .. " (" .. tostring(data.special) .. ").")
        return false
    end

    local beforeProgress, beforeMax = readQuestState()
    moduleLog("INFO", ("[CombatFarm][QuestState] Starting %s quest=%s target=%s previous=%s/%s")
        :format(autoChoose and "AutoChoose" or "Manual", tostring(currentQuest),
            tostring(data.enemy or data.item or "unknown"), tostring(beforeProgress), tostring(beforeMax)))

    if not acceptQuest(currentQuest, token) then
        return false
    end
    -- PlayerStats can replicate one or two ticks after DialogueGui closes.
    -- Confirm an active quest before targeting any NPC.
    local progress, maxProgress = readQuestState()
    local syncDeadline = tick() + 1.25
    while (maxProgress or 0) <= 0 and tick() < syncDeadline do
        if not waitToken(0.05, token, "Quest") then return false end
        progress, maxProgress = readQuestState()
    end
    if (maxProgress or 0) <= 0 then
        moduleLog("WARN", "[CombatFarm] Quest dialogue ended but no active QuestMaxProgress replicated.")
        return false
    end

    if data.enemy then
        local consecutiveUncreditedKills = 0
        while isTokenActive(token, "Quest") do
            progress, maxProgress = readQuestState()
            if (maxProgress or 0) > 0 and (progress or 0) >= (maxProgress or 0) then
                questCompleted = true
                moduleLog("INFO", ("[CombatFarm] Quest objective complete: %s | %s/%s")
                    :format(tostring(currentQuest), tostring(progress), tostring(maxProgress)))
                goToSafeSpot("Quest objective complete; ready to turn in")
                return true
            end

            local progressBeforeKill, maxBeforeKill = progress, maxProgress
            local ok = killTarget(data.enemy, token)
            if not isTokenActive(token, "Quest") then return false end
            if ok then
                local afterProgress, afterMax = readQuestState()
                if afterProgress ~= progressBeforeKill or afterMax ~= maxBeforeKill then
                    consecutiveUncreditedKills = 0
                else
                    consecutiveUncreditedKills = consecutiveUncreditedKills + 1
                    moduleLog("WARN", ("[CombatFarm][QuestSwitch] %s spawn was not credited to %s (%d/5); skipping it and immediately searching another alive spawn.")
                        :format(tostring(data.enemy), tostring(currentQuest), consecutiveUncreditedKills))
                    if consecutiveUncreditedKills >= 5 then
                        sessionQuestName = nil
                        moduleLog("WARN", "[CombatFarm][QuestSwitch] Five uncredited spawns observed; revalidating the selected quest dialogue.")
                        return false
                    end
                end
                if not waitToken(0.02, token, "Quest") then return false end
            else
                if not waitToken(0.50, token, "Quest") then return false end
            end
        end
        return false
    elseif data.item then
        local ok = collectItem(data.item, data.amount, token)
        if ok then
            local p, m = readQuestState()
            if (m or 0) > 0 and (p or 0) >= (m or 0) then
                questCompleted = true
            end
        end
        return ok
    end
    return false
end

-- =============================================
