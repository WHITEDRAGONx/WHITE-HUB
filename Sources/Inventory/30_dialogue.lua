-- DIALOGUE CLICKING HELPERS
-- YBA 1.7974+ uses the newer client-side dialogue system.
-- The Merchant wording/options can change, so selling is intent-based
-- instead of depending on one exact sentence sequence.
-- =====================

local function normalizeText(text)
    text = tostring(text or ""):lower()
    text = text:gsub("[%c%p]", " ")
    text = text:gsub("%s+", " ")
    return text:match("^%s*(.-)%s*$") or ""
end

local function getButtonText(btn)
    if not btn then return "" end

    if btn:IsA("TextButton") then
        local direct = tostring(btn.Text or "")
        if direct ~= "" then
            return direct
        end
    end

    -- Some dialogue versions put the visible text in a child TextLabel.
    for _, child in ipairs(btn:GetDescendants()) do
        if child:IsA("TextLabel") and tostring(child.Text or "") ~= "" then
            return child.Text
        end
    end

    return ""
end

local function isActuallyVisible(guiObject)
    if not guiObject or not guiObject.Parent then return false end
    if guiObject:IsA("GuiObject") and guiObject.Visible == false then return false end

    local parent = guiObject.Parent
    while parent and parent ~= Player.PlayerGui do
        if parent:IsA("GuiObject") and parent.Visible == false then
            return false
        end
        parent = parent.Parent
    end

    return true
end

local function getDialogueGui()
    local direct = Player.PlayerGui:FindFirstChild("DialogueGui")
    if direct then return direct end

    -- Fallback for renamed/new dialogue containers.
    for _, obj in ipairs(Player.PlayerGui:GetChildren()) do
        local lowered = tostring(obj.Name):lower()
        if lowered:find("dialog", 1, true) then
            return obj
        end
    end

    return nil
end

local dialogueButtonIndex
local function clearDialogueButtonIndex()
    if not dialogueButtonIndex then return end
    for _, connection in ipairs(dialogueButtonIndex.connections) do
        pcall(function() connection:Disconnect() end)
    end
    dialogueButtonIndex = nil
end

local function dialogueCandidates(dlg)
    if dialogueButtonIndex and dialogueButtonIndex.gui ~= dlg then clearDialogueButtonIndex() end
    if not dialogueButtonIndex then
        local index = {gui=dlg, dirty=true, buttons={}, connections={}}
        -- If this client cannot observe tree changes, preserve the broad lookup.
        local ok = pcall(function()
            for _, signal in ipairs({dlg.DescendantAdded, dlg.DescendantRemoving}) do
                table.insert(index.connections, signal:Connect(function(object)
                    if object:IsA("GuiButton") then index.dirty=true end
                end))
            end
        end)
        if not ok or #index.connections ~= 2 then
            for _, connection in ipairs(index.connections) do pcall(function() connection:Disconnect() end) end
            return dlg:GetDescendants()
        end
        dialogueButtonIndex = index
    end
    if dialogueButtonIndex.dirty then
        local buttons = {}
        -- Scan the entire supported layout once, including options outside Options.
        for _, object in ipairs(dlg:GetDescendants()) do
            if object:IsA("GuiButton") then buttons[#buttons+1]=object end
        end
        dialogueButtonIndex.buttons, dialogueButtonIndex.dirty = buttons, false
    end
    return dialogueButtonIndex.buttons
end

local function getVisibleDialogueButtons()
    local dlg = getDialogueGui()
    if not dlg then clearDialogueButtonIndex(); return {} end

    local buttons = {}
    for _, obj in ipairs(dialogueCandidates(dlg)) do
        if obj:IsA("GuiButton") and isActuallyVisible(obj) then
            local text = getButtonText(obj)
            local normalized = normalizeText(text)
            if normalized ~= "" then
                table.insert(buttons, {
                    Button = obj,
                    Text = text,
                    Normalized = normalized,
                })
            end
        end
    end

    return buttons
end

local function describeButtons(buttons)
    local texts = {}
    for _, entry in ipairs(buttons) do
        table.insert(texts, tostring(entry.Text))
    end
    return table.concat(texts, " | ")
end

-- Internal click support lets Fast Sell drive dialogue without visibly clicking it.
local function hasInternalClickSupport()
    return type(firesignal) == "function" or type(getconnections) == "function"
end

local function fastClickButton(btn)
    if not btn or not btn.Parent then return false end

    -- Preferred path: directly fire the Roblox signal. This does not require
    -- the button to be visible on screen.
    if type(firesignal) == "function" then
        local ok = pcall(function()
            firesignal(btn.MouseButton1Click)
        end)
        if ok then return true end
    end

    -- Executor fallback: call MouseButton1Click connections directly.
    -- MouseButton1Click carries no arguments, so this is safer than trying
    -- to invoke Activated callbacks with fabricated InputObjects.
    if type(getconnections) == "function" then
        local ok, connections = pcall(function()
            return getconnections(btn.MouseButton1Click)
        end)
        if ok and type(connections) == "table" then
            local invoked = false
            for _, connection in ipairs(connections) do
                local enabled = true
                pcall(function()
                    if connection.Enabled ~= nil then
                        enabled = connection.Enabled
                    end
                end)

                if enabled then
                    local fn = nil
                    pcall(function() fn = connection.Function end)
                    if type(fn) == "function" then
                        if pcall(fn) then
                            invoked = true
                        end
                    end
                end
            end
            if invoked then return true end
        end
    end

    return false
end

-- Attempts an internal click first, then a physical-screen click as the
-- compatibility fallback used by the normal visible dialogue mode.
local function clickButton(btn)
    if fastClickButton(btn) then return true end
    if not btn or not btn.Parent then return false end

    local ok = pcall(function()
        local absPos  = btn.AbsolutePosition
        local absSize = btn.AbsoluteSize
        local x = absPos.X + absSize.X / 2
        local y = absPos.Y + absSize.Y / 2

        VirtualInputManager:SendMouseButtonEvent(x, y, 0, true, game, 1)
        task.wait(0.05)
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, false, game, 1)
    end)

    return ok
end

-- Fast Sell suppresses ScreenGui rendering while leaving the dialogue tree
-- alive. This means signals/connections can still be invoked internally.
local suppressedDialogueGuis = {}

local function suppressDialogueRendering()
    local dlg = getDialogueGui()
    if not dlg then return false end

    if dlg:IsA("ScreenGui") then
        if suppressedDialogueGuis[dlg] == nil then
            local state = { Enabled = dlg.Enabled, Connection = nil }
            state.Connection = dlg:GetPropertyChangedSignal("Enabled"):Connect(function()
                -- YBA may try to re-enable the dialogue while opening the next
                -- page. Keep it hidden for the duration of Fast Sell.
                if suppressedDialogueGuis[dlg] and dlg.Enabled then
                    dlg.Enabled = false
                end
            end)
            suppressedDialogueGuis[dlg] = state
        end
        dlg.Enabled = false
        return true
    end

    -- If YBA changes DialogueGui into a non-ScreenGui container, do not hide
    -- it here because Visible=false would also make our option scanner ignore it.
    return false
end

local function restoreDialogueRendering()
    clearDialogueButtonIndex()
    for dlg, state in pairs(suppressedDialogueGuis) do
        if state and state.Connection then
            pcall(function() state.Connection:Disconnect() end)
        end
        if dlg and dlg.Parent and dlg:IsA("ScreenGui") then
            pcall(function() dlg.Enabled = state and state.Enabled ~= false end)
        end
        suppressedDialogueGuis[dlg] = nil
    end
end

local NEGATIVE_WORDS = {
    "buy", "leave", "cancel", "nevermind", "never mind",
    "no thanks", "no thank", "goodbye", "exit", "nothing",
}

local function containsAny(text, words)
    for _, word in ipairs(words) do
        if text:find(word, 1, true) then
            return true
        end
    end
    return false
end

-- Scores an option by SELL intent. This intentionally does not require
-- exact English sentences so wording/format changes are less likely to break it.
local function scoreSellOption(entry)
    local text = entry.Normalized
    if text == "" then return -math.huge end
    if containsAny(text, NEGATIVE_WORDS) then return -1000 end

    local score = 0
    local hasSell = text:find("sell", 1, true) ~= nil
    local hasAll = text:find("all", 1, true) ~= nil
    local hasEverything = text:find("everything", 1, true) ~= nil
    local hasMax = text:find("max", 1, true) ~= nil

    -- Quantity selection: strongly prefer ALL/MAX/EVERYTHING.
    if hasSell and (hasAll or hasEverything or hasMax) then score = score + 220 end
    if hasAll or hasEverything or hasMax then score = score + 150 end

    -- General sell route / currently equipped item route.
    if hasSell then score = score + 100 end
    if text:find("this", 1, true) and hasSell then score = score + 30 end
    if text:find("item", 1, true) and hasSell then score = score + 20 end

    -- Confirmation pages in the new dialogue system.
    if text:find("deal", 1, true) then score = score + 90 end
    if text:find("confirm", 1, true) then score = score + 80 end
    if text == "yes" or text:find("yes ", 1, true) == 1 then score = score + 70 end
    if text == "ok" or text == "okay" or text:find("sure", 1, true) then score = score + 55 end

    -- If quantity choices are numbers only, prefer the largest-looking option
    -- only as a weak fallback; explicit ALL/MAX always wins above.
    local quantity = tonumber(text:match("(%d+)%s*x")) or tonumber(text:match("sell%s+(%d+)"))
    if quantity then
        score = score + math.min(quantity, 50)
    end

    return score
end

local function waitForDialogueButtons(timeout, fastMode)
    timeout = timeout or 3
    local started = tick()

    while tick() - started < timeout do
        local buttons = getVisibleDialogueButtons()
        if #buttons > 0 then
            return buttons
        end
        task.wait(fastMode and 0.02 or 0.1)
    end

    return {}
end

local function chooseBestSellButton(buttons)
    local bestEntry = nil
    local bestScore = -math.huge

    for _, entry in ipairs(buttons) do
        local score = scoreSellOption(entry)
        if score > bestScore then
            bestScore = score
            bestEntry = entry
        end
    end

    if bestScore <= 0 then
        return nil, bestScore
    end

    return bestEntry, bestScore
end

local function findMerchantPrompt()
    -- Known/new dialogue storage path first.
    local dlgFolder = ReplicatedStorage:FindFirstChild("Dialogue")
    if dlgFolder then
        local merchant = dlgFolder:FindFirstChild("Merchant", true)
        if merchant then
            local prompt = merchant:FindFirstChildWhichIsA("ProximityPrompt", true)
            if prompt then return prompt end
        end
    end

    -- Search models/folders whose ancestry identifies the Merchant.
    for _, obj in ipairs(workspace:GetDescendants()) do
        if obj:IsA("ProximityPrompt") then
            local parent = obj.Parent
            local matchedMerchant = false
            local depth = 0
            while parent and parent ~= workspace and depth < 6 do
                if tostring(parent.Name):lower():find("merchant", 1, true) then
                    matchedMerchant = true
                    break
                end
                parent = parent.Parent
                depth = depth + 1
            end

            local objectText = normalizeText(obj.ObjectText)
            local actionText = normalizeText(obj.ActionText)
            if matchedMerchant or objectText:find("merchant", 1, true) or actionText:find("merchant", 1, true) then
                return obj
            end
        end
    end

    return nil
end

local function closeDialogueIfOpen()
    local dlg = getDialogueGui()
    if not dlg then return end

    -- Prefer a harmless close/cancel button after a failed attempt.
    local buttons = getVisibleDialogueButtons()
    for _, entry in ipairs(buttons) do
        local t = entry.Normalized
        if t:find("leave", 1, true) or t:find("cancel", 1, true)
            or t:find("nevermind", 1, true) or t:find("never mind", 1, true)
            or t:find("goodbye", 1, true) or t:find("exit", 1, true) then
            clickButton(entry.Button)
            task.wait(0.2)
            return
        end
    end
end

-- Drives the current Merchant dialogue dynamically until the item count drops.
-- Returns true if at least one item was sold.
local function runMerchantSellDialogue(itemName, beforeCount, fastMode)
    local lastOptions = ""
    local repeatedSameState = 0
    local stepDelay = fastMode and 0.06 or 0.5

    for step = 1, 7 do
        if Inventory:CountSellable(itemName) < beforeCount then
            return true
        end

        local timeout
        if fastMode then
            timeout = step == 1 and 0.9 or 0.65
        else
            timeout = step == 1 and 3 or 2
        end

        local buttons = waitForDialogueButtons(timeout, fastMode)
        if #buttons == 0 then
            task.wait(fastMode and 0.08 or 0.35)
            if Inventory:CountSellable(itemName) < beforeCount then
                return true
            end
            moduleLog("WARN", "[Inventory][Dialogue] No visible dialogue options at step " .. tostring(step) .. ".")
            return false
        end

        if fastMode then
            suppressDialogueRendering()
        end

        local description = describeButtons(buttons)
        moduleLog("INFO", "[Inventory][Dialogue] Step " .. tostring(step) .. " options: " .. description)

        if description == lastOptions then
            repeatedSameState = repeatedSameState + 1
        else
            repeatedSameState = 0
            lastOptions = description
        end

        if repeatedSameState >= 2 then
            moduleLog("WARN", "[Inventory][Dialogue] Dialogue did not advance. Options: " .. description)
            return false
        end

        local chosen, score = chooseBestSellButton(buttons)
        if not chosen then
            moduleLog("WARN", "[Inventory][Dialogue] Could not identify a sell option. Options: " .. description)
            return false
        end

        moduleLog("INFO", "[Inventory][Dialogue] " .. (fastMode and "Fast-clicking: " or "Clicking: ")
            .. tostring(chosen.Text) .. " (score " .. tostring(score) .. ")")

        local clicked
        if fastMode then
            clicked = fastClickButton(chosen.Button)
        else
            clicked = clickButton(chosen.Button)
        end

        if not clicked then
            moduleLog("WARN", "[Inventory][Dialogue] Failed to activate option: " .. tostring(chosen.Text))
            return false
        end

        task.wait(stepDelay)
    end

    return Inventory:CountSellable(itemName) < beforeCount
end

local equipSellTool

-- =====================
