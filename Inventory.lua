-- REVISION: f360095d7890303865d94a0bfaebda53fcbea9e8ff4a403ec94bf30427ee2368
-- Shared task facade; bind after dependency initialization, never override global task.
local rawTask=task
local taskScope=nil
local task=setmetatable({
    spawn=function(fn,...) if taskScope then return taskScope.spawn(fn,...) end;return rawTask.spawn(fn,...) end,
    delay=function(seconds,fn,...) if taskScope then return taskScope.delay(seconds,fn,...) end;return rawTask.delay(seconds,fn,...) end,
    defer=function(fn,...) if taskScope then return taskScope.defer(fn,...) end;return rawTask.defer(fn,...) end,
},{__index=rawTask})
-- WH-RUNTIME-20261206-INVENTORY-R2
-- WH-RUNTIME-20261206-INVENTORY-R1
-- =====================
-- Inventory.lua
-- SALE-20261201-R7-SHARED-TOOL-EQUIP-AUTOMIH-DIARY-PROTECTION
-- BUILD: ZERO-DELAY-2026.09.14-R1
-- Handles item counting, selling, buying, and keep-item logic.
-- Updated for YBA's new dialogue system (v1.7974+).
-- ZERO-DELAY build: proven Merchant FINAL path (~0.70s) with safe restoration and fallbacks.
-- =====================

local Players             = game:GetService("Players")
local VirtualInputManager = game:GetService("VirtualInputManager")
local MarketplaceService  = game:GetService("MarketplaceService")
local ReplicatedStorage   = game:GetService("ReplicatedStorage")

local Player    = Players.LocalPlayer
local Inventory = {}

local _config   = nil
local _movement = nil

-- =====================
-- CONSTANTS
-- =====================
local LUCKY_STOP  = 9
local MONEY_STOP  = 1000000
local GAMEPASS_2X = 14597778
local _has2x      = false
local _capsDoubled = false
local inventoryEpoch=0
local inventoryCache=nil
local inventoryConnections={}
local bindInventoryIndex,clearInventoryIndex
local _capacityVerified = false
local CANDY_BASE_CAP = 45
local CANDY_NAMES = {["Yellow Candy"]=true,["Blue Candy"]=true,["Green Candy"]=true,["Red Candy"]=true}

-- Maximum item counts per item type (doubled if player owns 2x gamepass)
local MaxItemAmounts = {
    ["Gold Coin"]                      = 45,
    ["Rokakaka"]                       = 25,
    ["Pure Rokakaka"]                  = 10,
    ["Mysterious Arrow"]               = 25,
    ["Diamond"]                        = 30,
    ["Ancient Scroll"]                 = 10,
    ["Caesar's Headband"]              = 10,
    ["Stone Mask"]                     = 10,
    ["Rib Cage of The Saint's Corpse"] = 20,
    ["Quinton's Glove"]                = 10,
    ["Zeppeli's Hat"]                  = 10,
    ["Lucky Arrow"]                    = 10,
    ["Lucky Stone Mask"]               = 10,
    ["Clackers"]                       = 10,
    ["Steel Ball"]                     = 10,
    ["Dio's Diary"]                    = 10,
}

local _runtimeLog = nil
local _remoteAudit = nil
local standTogglePending = nil
local _rawPrint, _rawWarn = print, warn

local function auditedFire(remote,...)
    if _remoteAudit and type(_remoteAudit.Fire)=="function" then
        return _remoteAudit:Fire("Inventory",remote,...)
    end
    return remote:FireServer(...)
end

local function auditedInvoke(remote,...)
    if _remoteAudit and type(_remoteAudit.Invoke)=="function" then
        return _remoteAudit:Invoke("Inventory",remote,...)
    end
    return remote:InvokeServer(...)
end
local function moduleLog(level, ...)
    if _runtimeLog and type(_runtimeLog.Write) == "function" then
        pcall(_runtimeLog.Write, _runtimeLog, level, "Inventory", ...)
    end
    if level == "WARN" or level == "ERROR" then
        _rawWarn(...)
    else
        _rawPrint(...)
    end
end

-- =====================
-- INIT
-- =====================
function Inventory:Init(Modules)
    if Modules.TaskManager and type(Modules.TaskManager.Scope)=="function" then taskScope=Modules.TaskManager:Scope("Inventory") end
    inventoryEpoch=inventoryEpoch+1
    local epoch=inventoryEpoch
    if bindInventoryIndex then bindInventoryIndex() end
    _runtimeLog = Modules.RuntimeLog
    _remoteAudit = Modules.RemoteAudit
    _config   = Modules.Config
    _movement = Modules.Movement
    moduleLog("INFO", "[Inventory] Build SALE-20261201-R5-REDEEMED-ROKAKAKA-STOCK-ALIAS; redeemed Rokakaka counts as normal stock and is preferred; Merchant sellable counts remain exact")

    -- Pass ownership is a network request and can yield indefinitely on some
    -- Roblox sessions. Never let an optional capacity check block Main.lua boot.
    task.spawn(function()
        local ok, owns
        for attempt=1,3 do
            ok, owns = pcall(function()
                return MarketplaceService:UserOwnsGamePassAsync(Player.UserId, GAMEPASS_2X)
            end)
            if ok and type(owns)=="boolean" then break end
            if attempt<3 then task.wait(5) end
        end
        if not ok or type(owns)~="boolean" then
            moduleLog("WARN", "[Inventory] 2x gamepass check failed; candy cap remains unverified: " .. tostring(owns))
            return
        end

        if epoch~=inventoryEpoch then return end
        _has2x = owns == true
        if _has2x and not _capsDoubled then
            for k, v in pairs(MaxItemAmounts) do
                MaxItemAmounts[k] = v * 2
            end
            _capsDoubled = true
            moduleLog("INFO", "[Inventory] 2x gamepass detected — item caps doubled.")
        elseif not _has2x then
            moduleLog("INFO", "[Inventory] 2x gamepass not owned; default item caps retained.")
        end
        _capacityVerified = true
    end)

    moduleLog("INFO", "[Inventory] Initialized; 2x gamepass verification running asynchronously.")
end

-- =====================
-- ITEM COUNTING
-- =====================

-- Consumable names are canonicalized here so every farm sees normal,
-- Redeemed and Giorno-reward Stand Arrows as the same usable stock.
local function compactItemName(value)
    return tostring(value or ""):lower():gsub("[^%w]", "")
end

local function isRedeemedRokakakaName(value)
    local actual=compactItemName(value)
    if actual=="redeemedroka" or actual=="rokaredeemed" then return true end
    -- Support the full Redeemed Rokakaka name in either word order, including
    -- game suffixes, while never treating Pure Rokakaka as a normal Roka.
    return actual:find("redeemed",1,true)~=nil
        and actual:find("rokakaka",1,true)~=nil
        and actual:find("pure",1,true)==nil
end

local function matchesInventoryAlias(actualName, canonicalName)
    local actual, canonical = compactItemName(actualName), compactItemName(canonicalName)
    if actual == canonical then return true end
    if canonicalName=="Rokakaka" and isRedeemedRokakakaName(actualName) then return true end
    if actual == "redeemed" .. canonical or actual == canonical .. "redeemed" then return true end
    if canonicalName == "Mysterious Arrow"
        and (actual == "standarrow" or actual == "redeemedstandarrow" or actual == "standarrowredeemed") then
        return true
    end
    return false
end

-- Shared short-lived inventory index. Child changes invalidate immediately;
-- a short TTL reconciles unusual name/replication changes and missing events.
clearInventoryIndex=function()
    for _,connection in ipairs(inventoryConnections) do pcall(function() connection:Disconnect() end) end
    table.clear(inventoryConnections)
    inventoryCache=nil
end
bindInventoryIndex=function()
    clearInventoryIndex()
    local function dirty() inventoryCache=nil end
    local function rebind() bindInventoryIndex() end
    local backpack=Player:FindFirstChildOfClass("Backpack")
    local character=Player.Character
    for _,container in ipairs({backpack or false,character or false}) do
        if container then
            inventoryConnections[#inventoryConnections+1]=container.ChildAdded:Connect(dirty)
            inventoryConnections[#inventoryConnections+1]=container.ChildRemoved:Connect(dirty)
        end
    end
    inventoryConnections[#inventoryConnections+1]=Player.CharacterAdded:Connect(rebind)
    inventoryConnections[#inventoryConnections+1]=Player.ChildAdded:Connect(function(child)
        if child:IsA("Backpack") then rebind() end
    end)
    inventoryConnections[#inventoryConnections+1]=Player.ChildRemoved:Connect(function(child)
        if child:IsA("Backpack") then rebind() end
    end)
end
local function inventoryTools()
    local backpack=Player and Player:FindFirstChildOfClass("Backpack")
    local character=Player and Player.Character
    local cached=inventoryCache
    if cached and cached.backpack==backpack and cached.character==character and os.clock()-cached.at<0.1 then
        return cached.tools
    end
    local out={}
    for _,container in ipairs({backpack or false,character or false}) do
        if container then
            for _,object in ipairs(container:GetChildren()) do
                if object:IsA("Tool") then out[#out+1]=object end
            end
        end
    end
    inventoryCache={backpack=backpack,character=character,tools=out,at=os.clock()}
    return out
end

function Inventory:CountExact(name)
    local n=0
    for _,tool in ipairs(inventoryTools()) do
        if tool.Name==name and tool.Parent then n=n+1 end
    end
    return n
end

-- Returns the real Tool instance and its actual in-game name. Exact canonical
-- names are preferred; redeemed variants are equivalent, never renamed.
-- Shared, verified Tool equip path used by Merchant sales and Stand consumables.
-- exactOnly=true preserves Merchant's exact ordinary-item sale behavior.
function Inventory:EquipTool(name, expectedCharacter, timeout, guard, exactOnly)
    local char=expectedCharacter or Player.Character
    local backpack=Player and Player:FindFirstChildOfClass("Backpack")
    local humanoid=char and char:FindFirstChildWhichIsA("Humanoid")
    if not char or Player.Character~=char or not backpack or not humanoid then
        return nil,"Character/Backpack/Humanoid is not ready"
    end
    local function canContinue()
        if Player.Character~=char then return false end
        if type(guard)=="function" then
            local ok,value=pcall(guard)
            return ok and value==true
        end
        return true
    end
    if not canContinue() then return nil,"Tool equip guard is inactive" end

    local tool=nil
    if exactOnly then
        tool=backpack:FindFirstChild(tostring(name))
        if not tool then tool=char:FindFirstChild(tostring(name)) end
    else
        local found=self:FindConsumableTool(name)
        tool=found
        if not tool then
            tool=backpack:FindFirstChild(tostring(name))
            if not tool then tool=char:FindFirstChild(tostring(name)) end
        end
    end
    if not tool or not tool:IsA("Tool") then
        return nil,"Tool not found in Backpack/Character: "..tostring(name)
    end

    if tool.Parent~=char then
        local ok,reason=pcall(function() humanoid:EquipTool(tool) end)
        if not ok then return nil,"Humanoid:EquipTool failed: "..tostring(reason) end
        task.wait(0.08)
    end

    local deadline=tick()+math.max(0.1,tonumber(timeout) or 0.35)
    while canContinue() and tool.Parent~=char and tick()<deadline do
        task.wait()
    end
    if not canContinue() then return nil,"Tool equip cancelled or Character changed" end
    if tool.Parent~=char then
        return nil,tostring(name).." did not reach Character after Humanoid:EquipTool"
    end
    return tool
end

function Inventory:FindConsumableTool(name)
    local tools = inventoryTools()
    -- Prefer the redeemed reset item when either kind is available. Both are
    -- one unit of Rokakaka stock, so Auto Restock must not seek an ordinary one.
    if name=="Rokakaka" then
        for _,tool in ipairs(tools) do
            if isRedeemedRokakakaName(tool.Name) then return tool,tool.Name end
        end
    end
    for _, tool in ipairs(tools) do
        if tool.Name == name then return tool, tool.Name end
    end
    for _, tool in ipairs(tools) do
        if matchesInventoryAlias(tool.Name, name) then return tool, tool.Name end
    end
    return nil, nil
end

function Inventory:IsRedeemedRokakakaName(name)
    return isRedeemedRokakakaName(name)
end

function Inventory:CountRedeemedRokakaka()
    local count=0
    for _,tool in ipairs(inventoryTools()) do
        if isRedeemedRokakakaName(tool.Name) then count=count+1 end
    end
    return count
end

-- Counts normal + Redeemed variants, including redeemed Roka name variants.
-- Stand Arrow is a Mysterious Arrow alias.
function Inventory:Count(name)
    local count = 0
    for _, tool in ipairs(inventoryTools()) do
        if tool.Parent and matchesInventoryAlias(tool.Name, name) then count = count + 1 end
    end
    return count
end

-- Auto MIH must retain Dio's Diary for the Pucci Green Baby chain.
-- This is a hard sale guard: it overrides SellItems config and manual Sell All.
local function isAutoMIHProtectedSellItem(name)
    if not _config or _config:Get("StandFarmAutoMIH")~=true then return false end
    local normalized=tostring(name or ""):lower():gsub("’","'"):gsub("%s+"," ")
    return normalized=="dio's diary" or normalized=="1x dio's diary"
end

-- Merchant selling intentionally counts only exact ordinary item names.
-- Redeemed items, Stand Arrow, and the Auto MIH Diary are never sellable.
function Inventory:CountSellable(name)
    if isAutoMIHProtectedSellItem(name) then return 0 end
    local count = 0
    for _, tool in ipairs(inventoryTools()) do
        if tool.Name == name and not isAutoMIHProtectedSellItem(tool.Name) then
            count = count + 1
        end
    end
    return count
end

-- Returns true if the player has reached the max cap for the item
function Inventory:GetCandyCap()
    if not _capacityVerified then return nil end
    return CANDY_BASE_CAP * (_has2x and 2 or 1)
end

function Inventory:HasMax(name)
    local cap = self:GetMax(name)
    if not cap or cap<=0 then return false end
    return self:Count(name) >= cap
end

-- Returns the max cap for the given item (or 0 if unknown)
function Inventory:GetMax(name)
    if CANDY_NAMES[name] then return self:GetCandyCap() or 0 end
    return MaxItemAmounts[name] or 0
end

-- =====================
-- PLAYER STATS HELPERS
-- =====================

-- Returns the player's current money (from PlayerStats)
function Inventory:GetMoney()
    local ok, val = pcall(function()
        return Player.PlayerStats.Money.Value
    end)
    return ok and val or 0
end

-- Phase 1 thresholds
function Inventory:GetLuckyStop()     return LUCKY_STOP end
function Inventory:GetMoneyStop()     return MONEY_STOP end
function Inventory:HasEnoughLucky()   return self:Count("Lucky Arrow") >= LUCKY_STOP end
function Inventory:IsMoneyMaxed()     return self:GetMoney() >= MONEY_STOP end
function Inventory:ShouldStopPhase1() return self:HasEnoughLucky() and self:IsMoneyMaxed() end

-- =====================
-- KEEP ITEMS LOGIC
-- =====================

-- Returns a list of items the user wants to keep (sell = false)
-- Lucky Arrow and Lucky Stone Mask are always excluded
function Inventory:GetKeepItems()
    local sellItems = _config:GetSellItems()
    local list = {}
    for name, sell in pairs(sellItems) do
        if not sell and name ~= "Lucky Arrow" and name ~= "Lucky Stone Mask" then
            table.insert(list, name)
        end
    end
    return list
end

-- Returns true if ALL keep-items are at max capacity
function Inventory:AllKeepItemsFull()
    local keepItems = self:GetKeepItems()
    if #keepItems == 0 then return true end
    for _, name in ipairs(keepItems) do
        if not self:HasMax(name) then
            return false
        end
    end
    return true
end

-- =====================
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
-- INTERNAL / FALLBACK SELLING
-- YBA 1.7974+ Merchant option callbacks (ClientFunctions:2063) only write
-- the selected option name into callback upvalue #1.  Writing that upvalue
-- directly advances the dialogue without firesignal/VIM clicks.
-- =====================

local _env = (getgenv and getgenv()) or _G
local _rawGetConnections = rawget(_env, "getconnections") or getconnections
local _rawSetupvalue = rawget(_env, "setupvalue") or setupvalue
local _rawGetUpvalue = rawget(_env, "getupvalue") or getupvalue
local _rawGetGC = rawget(_env, "getgc") or getgc
local _rawGetConstants = rawget(_env, "getconstants") or getconstants
local _rawSetConstant = rawget(_env, "setconstant") or setconstant
local _rawFireSignal = rawget(_env, "firesignal") or firesignal

if debug then
    if type(_rawSetupvalue) ~= "function" then _rawSetupvalue = debug.setupvalue end
    if type(_rawGetUpvalue) ~= "function" then _rawGetUpvalue = debug.getupvalue end
    if type(_rawGetConstants) ~= "function" then _rawGetConstants = debug.getconstants end
    if type(_rawSetConstant) ~= "function" then _rawSetConstant = debug.setconstant end
end

local _cachedDialogueType = nil
-- Negative-cache failed GC discoveries across Merchant items. Successful
-- closures still follow the original fast path and are never suppressed.
local _dialogueTypeMissRetryAt = 0
local _line1982MissRetryAt = 0
local FINAL_SMALL_CONSTANT_MAX = 2.0
-- Performance guardrails for Delta/mobile. The FINAL route stays fast, but avoids
-- full getgc scans and deep patch work every rendered frame.
-- The FINAL force loop yields one scheduler frame instead of a fixed delay.
local FINAL_GC_RESCAN_INTERVAL = 0.035
local FINAL_GC_MISS_RETRY_INTERVAL = 6.0 -- Back off after a full miss; stalled stages can still use compatibility fallbacks.
local FINAL_DEEP_SCAN_AFTER = 0.24 -- Prefer normal dialogue signals before an expensive GC search.

local function getIndexedUpvalue(fn, index)
    if type(_rawGetUpvalue) ~= "function" or type(fn) ~= "function" then
        return false, nil, nil
    end

    local packed = table.pack(pcall(_rawGetUpvalue, fn, index))
    if not packed[1] then return false, nil, nil end

    local returned = packed.n - 1
    if returned >= 2 and type(packed[2]) == "string" then
        return packed[2] ~= nil, packed[3], packed[2]
    elseif returned >= 1 then
        return packed[2] ~= nil, packed[2], nil
    end
    return false, nil, nil
end

local function functionSourceLine(fn)
    local source, line = nil, nil
    if debug and type(debug.info) == "function" and type(fn) == "function" then
        pcall(function()
            source = debug.info(fn, "s")
            line = debug.info(fn, "l")
        end)
    end
    return source, tonumber(line)
end

local function isClientFunctionsLine(fn, wantedLine)
    local source, line = functionSourceLine(fn)
    return line == wantedLine and type(source) == "string" and source:find("ClientFunctions", 1, true) ~= nil
end

local function findLiveDialogueType()
    if _cachedDialogueType and isClientFunctionsLine(_cachedDialogueType, 2035) then
        return _cachedDialogueType
    end
    -- isClientFunctionsLine relies on debug.info; without it a GC scan
    -- cannot identify the target and only causes unnecessary client stalls.
    if type(_rawGetGC) ~= "function"
        or not (debug and type(debug.info) == "function") then return nil end
    if tick() < _dialogueTypeMissRetryAt then return nil end

    local ok, objects = pcall(_rawGetGC, true)
    if not ok or type(objects) ~= "table" then
        _dialogueTypeMissRetryAt = tick() + FINAL_GC_MISS_RETRY_INTERVAL
        return nil
    end

    local fallback = nil
    for _, obj in pairs(objects) do
        if type(obj) == "function" and isClientFunctionsLine(obj, 2035) then
            fallback = fallback or obj
            local exists, functionTable = getIndexedUpvalue(obj, 1)
            if exists and type(functionTable) == "table" and functionTable.DialogueType == obj then
                _cachedDialogueType = obj
                return obj
            end
        end
    end

    _cachedDialogueType = fallback
    if not fallback then
        _dialogueTypeMissRetryAt = tick() + FINAL_GC_MISS_RETRY_INTERVAL
    end
    return fallback
end

local function hasInternalDialogueStateSupport()
    return type(_rawGetConnections) == "function" and type(_rawSetupvalue) == "function"
end

local function hasFinalZeroDelaySupport()
    return hasInternalDialogueStateSupport()
        and type(_rawGetUpvalue) == "function"
        and type(_rawGetGC) == "function"
end

local function optionNameForButton(btn)
    local node = btn
    for _ = 1, 5 do
        if not node then break end
        local name = tostring(node.Name or "")
        if name:match("^Option%d+$") then
            return name
        end
        node = node.Parent
    end
    return nil
end

local function getDialogueStateSignature()
    local buttons = getVisibleDialogueButtons()
    if #buttons == 0 then return "", buttons end

    local parts = {}
    for _, entry in ipairs(buttons) do
        local name = optionNameForButton(entry.Button) or "?"
        table.insert(parts, name .. "=" .. tostring(entry.Text))
    end
    table.sort(parts)
    return table.concat(parts, " | "), buttons
end

local function findDialogueButtonByOptionName(wantedName, readyButtons)
    for _, entry in ipairs(readyButtons or getVisibleDialogueButtons()) do
        if entry.Button.Parent and isActuallyVisible(entry.Button)
            and optionNameForButton(entry.Button) == wantedName then
            return entry.Button, entry
        end
    end
    return nil, nil
end

local function getMouseClickCallback(btn)
    if not btn or type(_rawGetConnections) ~= "function" then return nil end
    local ok, conns = pcall(_rawGetConnections, btn.MouseButton1Click)
    if not ok or type(conns) ~= "table" then return nil end

    for _, conn in pairs(conns) do
        local enabled = true
        pcall(function()
            if conn.Enabled ~= nil then enabled = conn.Enabled end
        end)
        if enabled then
            local fn = nil
            pcall(function() fn = conn.Function end)
            if type(fn) == "function" then return fn end
        end
    end
    return nil
end

local function injectDialogueOption(wantedName, readyButtons)
    local btn = findDialogueButtonByOptionName(wantedName, readyButtons)
    if not btn then
        return false, "option " .. tostring(wantedName) .. " not found"
    end

    local fn = getMouseClickCallback(btn)
    if type(fn) ~= "function" then
        return false, "MouseButton1Click callback unavailable"
    end

    local ok, err = pcall(_rawSetupvalue, fn, 1, wantedName)
    if not ok then return false, tostring(err) end
    task.wait()
    return true
end

local function waitForDialogueGuiHidden(timeout)
    local deadline = tick() + (timeout or 1.5)
    while tick() < deadline do
        local dlg = getDialogueGui()
        if dlg then
            suppressDialogueRendering()
            return dlg
        end
        task.wait()
    end
    return nil
end

-- ---------------------
-- FINAL ZERO-DELAY PATH
-- Proven in MerchantAnalyzer_FINAL at ~0.70s after Merchant opens.
-- ---------------------
local FINAL_DELAY_KEYS = {
    AnimateStepTime = true,
    AnimateYield = true,
    AnimateDelay = true,
    StepTime = true,
    TextDelay = true,
    CharacterDelay = true,
    TypeDelay = true,
}

local function newFinalState()
    return {
        fieldPatches = {}, fieldSeen = setmetatable({}, {__mode = "k"}),
        animatePatches = {}, animateSeen = setmetatable({}, {__mode = "k"}),
        upvaluePatches = {}, upvalueSeen = setmetatable({}, {__mode = "k"}),
        constantPatches = {}, constantSeen = setmetatable({}, {__mode = "k"}),
        richSeen = setmetatable({}, {__mode = "k"}),
        constantScanned = setmetatable({}, {__mode = "k"}),
        waitPatch = nil,
        active1982 = nil,
        lastGCScan = 0,
        clickContinue = nil,
        continueAttempts = 0,
        signalFires = 0,
        direct1982Calls = 0,
        richObjects = 0,
        constantsZeroed = 0,
        gcScans = 0,
        gcMissSkips = 0,
    }
end

local function rememberField(state, tbl, key, originalValue)
    if type(tbl) ~= "table" then return end
    state.fieldSeen[tbl] = state.fieldSeen[tbl] or {}
    if state.fieldSeen[tbl][key] then return end
    state.fieldSeen[tbl][key] = true
    table.insert(state.fieldPatches, {tbl = tbl, key = key, value = originalValue})
end

local function rememberUpvalue(state, fn, index, originalValue)
    state.upvalueSeen[fn] = state.upvalueSeen[fn] or {}
    if state.upvalueSeen[fn][index] then return end
    state.upvalueSeen[fn][index] = true
    table.insert(state.upvaluePatches, {fn = fn, index = index, value = originalValue})
end

local function rememberConstant(state, fn, index, originalValue)
    state.constantSeen[fn] = state.constantSeen[fn] or {}
    if state.constantSeen[fn][index] then return end
    state.constantSeen[fn][index] = true
    table.insert(state.constantPatches, {fn = fn, index = index, value = originalValue})
end

local function zeroDelayFields(state, tbl, depth, seen)
    if type(tbl) ~= "table" then return end
    depth = depth or 0
    if depth > 2 then return end
    seen = seen or {}
    if seen[tbl] then return end
    seen[tbl] = true

    for key, value in pairs(tbl) do
        if FINAL_DELAY_KEYS[tostring(key)] and type(value) == "number" then
            rememberField(state, tbl, key, value)
            pcall(function() tbl[key] = 0 end)
        elseif type(value) == "table" then
            zeroDelayFields(state, value, depth + 1, seen)
        end
    end
end

local function patchRichObject(state, richObject)
    if type(richObject) ~= "table" then return end
    -- A RichText result is immutable enough for this dialogue stage. Re-walking
    -- the same nested table every force tick wastes CPU and causes mobile FPS drops.
    if state.richSeen[richObject] then return end
    state.richSeen[richObject] = true
    state.richObjects = state.richObjects + 1

    zeroDelayFields(state, richObject, 0, {})

    if richObject.Overflown ~= nil then
        rememberField(state, richObject, "Overflown", richObject.Overflown)
        pcall(function() richObject.Overflown = true end)
    end

    if richObject.OverflowPickupIndex ~= nil then
        local old = richObject.OverflowPickupIndex
        rememberField(state, richObject, "OverflowPickupIndex", old)
        local len = 9999
        pcall(function() len = math.max(9999, #(tostring(richObject.Text or "")) + 8) end)
        pcall(function() richObject.OverflowPickupIndex = len end)
    end

    if type(richObject.Animate) == "function" and not state.animateSeen[richObject] then
        state.animateSeen[richObject] = true
        table.insert(state.animatePatches, {tbl = richObject, value = richObject.Animate})
        pcall(function()
            richObject.Animate = function(...) return true end
        end)
    end
end

local function patchSmallConstants(state, fn)
    if type(_rawSetConstant) ~= "function" or type(_rawGetConstants) ~= "function" then return end
    if state.constantScanned[fn] then return end
    state.constantScanned[fn] = true
    local ok, constants = pcall(_rawGetConstants, fn)
    if not ok or type(constants) ~= "table" then return end

    for index, value in pairs(constants) do
        if type(index) == "number" and type(value) == "number"
            and value > 0 and value <= FINAL_SMALL_CONSTANT_MAX then
            rememberConstant(state, fn, index, value)
            if pcall(_rawSetConstant, fn, index, 0) then
                state.constantsZeroed = state.constantsZeroed + 1
            end
        end
    end
end

local function installFastDialogueWait(state)
    local fn = findLiveDialogueType()
    if type(fn) ~= "function" then return false end

    local exists, originalWait = getIndexedUpvalue(fn, 2)
    if not exists or type(originalWait) ~= "function" then return false end

    local fastWait = function(_)
        return task.wait()
    end
    local ok = pcall(_rawSetupvalue, fn, 2, fastWait)
    if not ok then return false end

    state.waitPatch = {fn = fn, value = originalWait}
    return true
end

local function findClickContinue(dialogueGui)
    if not dialogueGui then return nil end
    local frame = dialogueGui:FindFirstChild("Frame") or dialogueGui:FindFirstChildWhichIsA("Frame")
    if not frame then return nil end

    local direct = frame:FindFirstChild("ClickContinue", true)
    if direct and direct:IsA("GuiButton") then return direct end

    for _, obj in ipairs(frame:GetDescendants()) do
        if obj:IsA("GuiButton") then
            local lowered = tostring(obj.Name):lower()
            if lowered:find("continue", 1, true) then return obj end
        end
    end
    return nil
end

local function fireButtonSignal(button, state)
    if not button then return false end
    local signal = nil
    pcall(function() signal = button.MouseButton1Click end)
    if not signal then pcall(function() signal = button.Activated end) end
    if not signal then return false end

    if type(_rawFireSignal) == "function" and pcall(_rawFireSignal, signal) then
        state.signalFires = state.signalFires + 1
        return true
    end

    if type(_rawGetConnections) == "function" then
        local ok, conns = pcall(_rawGetConnections, signal)
        if ok and type(conns) == "table" then
            for _, conn in pairs(conns) do
                local fn = nil
                pcall(function() fn = conn.Function end)
                if type(fn) == "function" and pcall(fn) then return true end
            end
        end
    end
    return false
end

local function findFresh1982Closure(state)
    if type(_rawGetGC) ~= "function"
        or not (debug and type(debug.info) == "function") then return nil end

    -- Reuse the current stage closure. getgc(true) is one of the most expensive
    -- executor operations here, so only scan again after the stage changes or
    -- when no usable closure has been discovered yet.
    if state and type(state.active1982) == "function" then
        return state.active1982
    end

    local now = tick()
    -- On Delta, line 1982 is frequently unavailable even though the real
    -- dialogue signals work. Do not rescan the entire GC every force tick
    -- after a confirmed miss. Recheck after a short cooldown for compatibility
    -- with later dialogue stages and game updates.
    if now < _line1982MissRetryAt then
        if state then state.gcMissSkips = (state.gcMissSkips or 0) + 1 end
        return nil
    end
    if state and (now - (state.lastGCScan or 0)) < FINAL_GC_RESCAN_INTERVAL then
        return nil
    end
    if state then
        state.lastGCScan = now
        state.gcScans = (state.gcScans or 0) + 1
    end

    local ok, objects = pcall(_rawGetGC, true)
    if not ok or type(objects) ~= "table" then
        _line1982MissRetryAt = tick() + FINAL_GC_MISS_RETRY_INTERVAL
        return nil
    end

    local best, fallback = nil, nil
    local bestTimestamp = -math.huge

    for _, obj in pairs(objects) do
        if type(obj) == "function" and isClientFunctionsLine(obj, 1982) then
            fallback = fallback or obj
            local exists, timestamp = getIndexedUpvalue(obj, 1)
            if exists and type(timestamp) == "number" and timestamp > bestTimestamp then
                bestTimestamp = timestamp
                best = obj
            end
        end
    end

    local found = best or fallback
    if state then state.active1982 = found end
    if not found then
        _line1982MissRetryAt = tick() + FINAL_GC_MISS_RETRY_INTERVAL
    end
    return found
end

local function patchAndInvoke1982(state)
    local fn = findFresh1982Closure(state)
    if type(fn) ~= "function" then return false end

    local hasTimestamp, timestamp = getIndexedUpvalue(fn, 1)
    if hasTimestamp and type(timestamp) == "number" then
        rememberUpvalue(state, fn, 1, timestamp)
        pcall(_rawSetupvalue, fn, 1, -1e9)
    end

    local hasRich, richObject = getIndexedUpvalue(fn, 4)
    if hasRich and type(richObject) == "table" then
        patchRichObject(state, richObject)
    end

    patchSmallConstants(state, fn)
    pcall(fn)
    state.direct1982Calls = state.direct1982Calls + 1
    return true
end

local function forceDialogueAdvance(dialogueGui, state, deepScanAllowed)
    if not dialogueGui then return end
    suppressDialogueRendering()

    local clickContinue = state.clickContinue
    if not clickContinue or not clickContinue.Parent or not clickContinue:IsDescendantOf(dialogueGui) then
        clickContinue = findClickContinue(dialogueGui)
        state.clickContinue = clickContinue
    end
    if clickContinue then
        -- Always use the original validated Zero Delay callback cadence.
        state.continueAttempts=(state.continueAttempts or 0)+1
        fireButtonSignal(clickContinue,state)
    end
    -- In the observed Delta sessions the signals complete sales, while
    -- line-1982 cannot be found. Search the GC only when the stage stalls.
    if deepScanAllowed then patchAndInvoke1982(state) end
end

local function waitForFinalStage(previousSignature, timeout, state)
    local startedAt = tick()
    local deadline = startedAt + (timeout or 1.35)
    local loops = 0

    while tick() < deadline do
        loops = loops + 1
        local gui = getDialogueGui()
        if gui then
            suppressDialogueRendering()
            local sig, buttons = getDialogueStateSignature()
            if sig ~= "" and sig ~= previousSignature then
                return gui, sig, loops, buttons
            end
            forceDialogueAdvance(gui, state, tick() - startedAt >= FINAL_DEEP_SCAN_AFTER)
        end
        task.wait()
    end
    return nil, nil, loops
end

local function restoreFinalState(state)
    for i = #state.animatePatches, 1, -1 do
        local patch = state.animatePatches[i]
        pcall(function() patch.tbl.Animate = patch.value end)
    end
    for i = #state.fieldPatches, 1, -1 do
        local patch = state.fieldPatches[i]
        pcall(function() patch.tbl[patch.key] = patch.value end)
    end
    if type(_rawSetConstant) == "function" then
        for i = #state.constantPatches, 1, -1 do
            local patch = state.constantPatches[i]
            pcall(_rawSetConstant, patch.fn, patch.index, patch.value)
        end
    end
    for i = #state.upvaluePatches, 1, -1 do
        local patch = state.upvaluePatches[i]
        pcall(_rawSetupvalue, patch.fn, patch.index, patch.value)
    end
    if state.waitPatch then
        pcall(_rawSetupvalue, state.waitPatch.fn, 2, state.waitPatch.value)
    end
end

-- Proven current route:
--   Merchant prompt -> force ClickContinue/1982 -> Option1 -> Option1 -> Option6.
-- The visible GUI stays hidden. On Delta this completed in ~0.70s in testing.
local function tryFinalMerchantSell(itemName, merchantPrompt)
    if not hasFinalZeroDelaySupport() then
        return false, 0, "FINAL APIs unsupported"
    end

    local before = Inventory:CountSellable(itemName)
    if before <= 0 then return true, 0 end
    local itemStartedAt=tick()

    local tool = equipSellTool(itemName)
    if not tool then return false, 0, "could not equip item" end

    -- Important: the Merchant validates that the Tool is actually held.
    local char = Player.Character
    local equipDeadline = tick() + 0.35
    while tick() < equipDeadline and tool.Parent ~= char do
        task.wait()
    end
    if tool.Parent ~= char then
        return false, 0, "item was not held by character"
    end
    -- equipSellTool already waits for the tool to appear in Character.
    -- Keep a small replication window; avoid paying a second 80 ms delay.
    task.wait(0.02)

    closeDialogueIfOpen()
    restoreDialogueRendering()

    local state = newFinalState()
    local startedAt = tick()
    -- Passive measurements only: proven Merchant callback logic stays identical.
    local equipAndPreparationMs=math.floor((startedAt-itemStartedAt)*1000+0.5)
    local openWaitMs=0
    local verifyWaitMs=0
    local cleanupMs=0
    local selectionMs={}
    local stageWaitMs = {}
    local stageLoops = {}
    local stageSignals = {}
    installFastDialogueWait(state)

    local okRun, soldAmount, reason = xpcall(function()
        local openedAt=tick()
        local opened = pcall(function() fireproximityprompt(merchantPrompt) end)
        if not opened then return 0, "Merchant prompt failed" end

        if not waitForDialogueGuiHidden(1.0) then
            openWaitMs=math.floor((tick()-openedAt)*1000+0.5)
            return 0, "DialogueGui did not appear"
        end
        openWaitMs=math.floor((tick()-openedAt)*1000+0.5)

        local desired = {"Option1", "Option1", "Option6"}
        local previousSignature = nil

        for stage, optionName in ipairs(desired) do
            local stageStartedAt = tick()
            local _, signature, loops, buttons = waitForFinalStage(previousSignature, 1.35, state)
            stageWaitMs[#stageWaitMs + 1] = math.floor((tick() - stageStartedAt) * 1000 + 0.5)
            stageLoops[#stageLoops + 1] = loops
            stageSignals[#stageSignals + 1] = state.signalFires
            if not signature then
                return 0, "stage " .. tostring(stage) .. " timed out"
            end

            local selectStartedAt=tick()
            local selected, selectReason = injectDialogueOption(optionName, buttons)
            selectionMs[#selectionMs+1]=math.floor((tick()-selectStartedAt)*1000+0.5)
            if not selected then
                return 0, "stage " .. tostring(stage) .. " injection failed: " .. tostring(selectReason)
            end
            previousSignature = signature

            -- The next dialogue page creates a new line-1982 closure. Drop only
            -- this tiny cache so the next stage performs one fresh GC discovery.
            state.active1982 = nil
            state.lastGCScan = 0
        end

        local verifyStartedAt=tick()
        local verifyDeadline = verifyStartedAt + 0.55
        while tick() < verifyDeadline do
            local now = Inventory:CountSellable(itemName)
            if now < before then
                task.wait(0.03)
                verifyWaitMs=math.floor((tick()-verifyStartedAt)*1000+0.5)
                return before - Inventory:CountSellable(itemName), nil
            end
            task.wait(0.02)
        end
        verifyWaitMs=math.floor((tick()-verifyStartedAt)*1000+0.5)
        return 0, "dialogue completed but inventory did not change"
    end, function(err)
        return tostring(err)
    end)

    local cleanupStartedAt=tick()
    restoreFinalState(state)
    closeDialogueIfOpen()
    restoreDialogueRendering()
    cleanupMs=math.floor((tick()-cleanupStartedAt)*1000+0.5)

    moduleLog("INFO",("[Inventory][Latency] name=%s totalMs=%d equipMs=%d openingMs=%d stageWaitMs=%s injectMs=%s confirmMs=%d cleanupMs=%d"):format(
        tostring(itemName),math.floor((tick()-itemStartedAt)*1000+0.5),
        equipAndPreparationMs,openWaitMs,table.concat(stageWaitMs,","),
        table.concat(selectionMs,","),verifyWaitMs,cleanupMs))

    if not okRun then
        return false, 0, soldAmount
    end

    if soldAmount and soldAmount > 0 then
        moduleLog("INFO", string.format(
            "[Inventory][ZeroDelay] ✅ Sold %dx %s in %.3fs | signals=%d direct1982=%d rich=%d constants=%d gcScans=%d gcMissSkips=%d stageWaitMs=%s",
            soldAmount, itemName, tick() - startedAt, state.signalFires, state.direct1982Calls,
            state.richObjects, state.constantsZeroed, state.gcScans or 0, state.gcMissSkips or 0,
            table.concat(stageWaitMs, ",")
        ))
        return true, soldAmount
    end

    return false, 0, reason or "no progress"
end

-- Original internal state route retained as the first compatibility fallback.
local function tryInternalMerchantSell(itemName, merchantPrompt)
    if not hasInternalDialogueStateSupport() then
        return false, 0, "setupvalue/getconnections unsupported"
    end

    local before = Inventory:CountSellable(itemName)
    if before <= 0 then return true, 0 end

    local tool = equipSellTool(itemName)
    if not tool then return false, 0, "could not equip item" end

    closeDialogueIfOpen()
    restoreDialogueRendering()

    local opened = pcall(function() fireproximityprompt(merchantPrompt) end)
    if not opened then return false, 0, "Merchant prompt failed" end

    if not waitForDialogueGuiHidden(1.8) then
        return false, 0, "DialogueGui did not appear"
    end

    local desired = {"Option1", "Option1", "Option6"}
    local previousSignature = nil

    for stage, optionName in ipairs(desired) do
        local deadline = tick() + (stage == 1 and 3.0 or 1.2)
        local sig = nil
        while tick() < deadline do
            suppressDialogueRendering()
            local current = select(1, getDialogueStateSignature())
            if current ~= "" and current ~= previousSignature then
                sig = current
                break
            end
            task.wait(0.01)
        end

        if not sig then
            restoreDialogueRendering()
            return false, 0, "stage " .. tostring(stage) .. " timed out"
        end

        local ok, reason = injectDialogueOption(optionName)
        if not ok then
            restoreDialogueRendering()
            return false, 0, "stage " .. tostring(stage) .. " injection failed: " .. tostring(reason)
        end
        previousSignature = sig
    end

    local deadline = tick() + 0.8
    while tick() < deadline do
        local now = Inventory:CountSellable(itemName)
        if now < before then
            task.wait(0.05)
            local final = Inventory:CountSellable(itemName)
            closeDialogueIfOpen()
            restoreDialogueRendering()
            return true, before - final
        end
        task.wait(0.02)
    end

    closeDialogueIfOpen()
    restoreDialogueRendering()
    return false, 0, "dialogue advanced but inventory did not change"
end

local DIRECT_SELL_ARGS = {
    NPC = "Merchant",
    Dialogue = "Dialogue5",
    Option = "Option1",
}

local function getCharacterRemoteEvent()
    local char = Player.Character
    return char and char:FindFirstChild("RemoteEvent") or nil
end

equipSellTool = function(itemName)
    -- Merchant uses the same shared equip code as Green Baby, but exact-only
    -- so redeemed/alias tools are never accidentally sold as ordinary stock.
    local tool=Inventory:EquipTool(itemName,nil,0.35,nil,true)
    return tool
end

-- Attempts to sell the equipped item without ever opening Merchant UI.
-- Returns:
--   true, soldAmount   -> direct server call worked
--   false, 0           -> no inventory progress; caller should use UI fallback
local function tryDirectMerchantSell(itemName)
    local before = Inventory:CountSellable(itemName)
    if before <= 0 then return true, 0 end

    local tool = equipSellTool(itemName)
    if not tool then
        return false, 0
    end

    local remoteEvent = getCharacterRemoteEvent()
    if not remoteEvent then
        moduleLog("WARN", "[Inventory][DirectSell] Character RemoteEvent not found.")
        return false, 0
    end

    -- The pre-1.7974 Merchant used this exact action. Some current YBA systems
    -- still keep server compatibility even though the visible dialogue changed.
    -- Try twice only when the first packet makes no progress, then stop and let
    -- the new dialogue fallback handle it.
    for attempt = 1, 2 do
        local fired = pcall(function()
            auditedFire(remoteEvent, "EndDialogue", {
                NPC = DIRECT_SELL_ARGS.NPC,
                Dialogue = DIRECT_SELL_ARGS.Dialogue,
                Option = DIRECT_SELL_ARGS.Option,
            })
        end)

        if not fired then
            return false, 0
        end

        local deadline = tick() + 0.35
        while tick() < deadline do
            local now = Inventory:CountSellable(itemName)
            if now < before then
                -- Give the server one tiny replication window; on the old route
                -- a single call normally removes the whole stack immediately.
                task.wait(0.04)
                local final = Inventory:CountSellable(itemName)
                return true, before - final
            end
            task.wait(0.025)
        end
    end

    return false, 0
end

local function sellItemViaDialogueFallback(itemName, merchantPrompt, fastMode)
    local initialCount = Inventory:CountSellable(itemName)
    local currentCount = initialCount
    local attempts = 0

    while currentCount > 0 and attempts < 4 and not Inventory:IsMoneyMaxed() do
        attempts = attempts + 1

        local tool = equipSellTool(itemName)
        if not tool then break end

        closeDialogueIfOpen()
        restoreDialogueRendering()

        if fastMode then
            suppressDialogueRendering()
        end

        local opened = pcall(function()
            fireproximityprompt(merchantPrompt)
        end)
        if not opened then
            moduleLog("WARN", "[Inventory] Could not trigger Merchant prompt for " .. itemName)
            break
        end

        task.wait(fastMode and 0.06 or 0.45)

        local beforeAttempt = Inventory:CountSellable(itemName)
        local dialogueWorked = runMerchantSellDialogue(itemName, beforeAttempt, fastMode)
        task.wait(fastMode and 0.12 or 0.75)

        local afterAttempt = Inventory:CountSellable(itemName)

        if fastMode and afterAttempt >= beforeAttempt then
            moduleLog("WARN", "[Inventory] Hidden dialogue made no progress for " .. itemName
                .. " — retrying with visible dialogue fallback.")
            restoreDialogueRendering()
            closeDialogueIfOpen()
            task.wait(0.15)

            local reopened = pcall(function()
                fireproximityprompt(merchantPrompt)
            end)
            if reopened then
                task.wait(0.4)
                dialogueWorked = runMerchantSellDialogue(itemName, beforeAttempt, false)
                task.wait(0.65)
                afterAttempt = Inventory:CountSellable(itemName)
            end
        end

        if afterAttempt < beforeAttempt then
            moduleLog("INFO", "[Inventory] Sold " .. tostring(beforeAttempt - afterAttempt) .. "x " .. itemName
                .. " through dialogue fallback (remaining: " .. tostring(afterAttempt) .. ")")
        elseif dialogueWorked then
            local deadline = tick() + 1.5
            while tick() < deadline and Inventory:CountSellable(itemName) >= beforeAttempt do
                task.wait(0.1)
            end
            afterAttempt = Inventory:CountSellable(itemName)
        end

        currentCount = Inventory:CountSellable(itemName)
        if currentCount >= beforeAttempt then
            moduleLog("WARN", "[Inventory] Merchant dialogue made no inventory progress for: " .. itemName)
            closeDialogueIfOpen()
            restoreDialogueRendering()
            break
        end

        closeDialogueIfOpen()
        restoreDialogueRendering()
        task.wait(fastMode and 0.06 or 0.25)
    end

    return Inventory:CountSellable(itemName) < initialCount, initialCount - Inventory:CountSellable(itemName)
end

-- =====================
-- SELL ALL
-- 1) Internal Merchant state injection: hidden Option1 > Option1 > Option6.
-- 2) If unsupported/failed, use adaptive DialogueGui fallback.
-- =====================
-- Manual invocation uses the exact same Merchant routes, but does not require
-- the continuous Farm and Auto Sell toggles. All SellItems filters still apply.
function Inventory:SellAll(manualRequest, onlyNames)
    return false, "Script-driven selling is disabled; use the in-game Merchant manually"
    local isManual = manualRequest == true
    if not isManual and not _config:Get("FarmEnabled") then
        return false, 0, 0, "Farm disabled"
    end
    if self:IsMoneyMaxed() then
        moduleLog("INFO", "[Inventory] Money already maxed — skipping sell.")
        return false, 0, 0, "Money already maxed"
    end
    if not isManual and not _config:Get("AutoSell") then
        moduleLog("INFO", "[Inventory] AutoSell disabled — skipping sell.")
        return false, 0, 0, "Auto Sell disabled"
    end

    local sellItems = _config:GetSellItems()
    local toSell = {}
    local protectedDiaryPresent = _config:Get("StandFarmAutoMIH")==true
        and self:Count("Dio's Diary")>0

    for name, sell in pairs(sellItems) do
        if isAutoMIHProtectedSellItem(name) then
            -- Always exclude even when the saved SellItems config says true.
        elseif sell and (type(onlyNames) ~= "table" or onlyNames[name] == true)
            and self:CountSellable(name) > 0 then
            table.insert(toSell, name)
        end
    end
    if protectedDiaryPresent then
        moduleLog("INFO","[Inventory][AutoMIH] Dio's Diary protected from Merchant sale; reserved for Pucci Green Baby.")
    end

    if #toSell == 0 then
        moduleLog("INFO", "[Inventory] No items to sell.")
        return false, 0, 0, "No selected items to sell"
    end

    table.sort(toSell)
    moduleLog("INFO", "[Inventory] Selling " .. #toSell .. " item type(s)...")

    local soldTypes = 0
    local failedTypes = 0
    local merchantPrompt = findMerchantPrompt()
    local zeroDelaySupported = hasFinalZeroDelaySupport()
    local internalSupported = hasInternalDialogueStateSupport()
    local fallbackFastMode = hasInternalClickSupport()

    if zeroDelaySupported then
        moduleLog("INFO", "[Inventory][ZeroDelay] FINAL Merchant route available — target is sub-1s hidden selling.")
    elseif internalSupported then
        moduleLog("WARN", "[Inventory][ZeroDelay] FINAL APIs unavailable — using proven hidden internal Option1 > Option1 > Option6 fallback.")
    else
        moduleLog("WARN", "[Inventory][ZeroDelay] Internal APIs unavailable — using adaptive dialogue fallback.")
    end

    for _, itemName in ipairs(toSell) do
        if self:IsMoneyMaxed() then
            moduleLog("INFO", "[Inventory] Money reached max while selling — stopping.")
            break
        end

        local initialCount = self:CountSellable(itemName)
        local finalCount = initialCount

        -- 1) FINAL zero-delay route discovered by MerchantAnalyzer_FINAL.
        if zeroDelaySupported and merchantPrompt then
            local ok, sold, reason = tryFinalMerchantSell(itemName, merchantPrompt)
            finalCount = self:CountSellable(itemName)
            if ok and sold > 0 then
                moduleLog("INFO", "[Inventory][ZeroDelay] Sold " .. tostring(sold) .. "x " .. itemName
                    .. " with FINAL route (remaining: " .. tostring(finalCount) .. ").")
            else
                moduleLog("WARN", "[Inventory][ZeroDelay] FINAL route made no confirmed progress for " .. itemName
                    .. " — " .. tostring(reason or "unknown reason") .. ". Falling back.")
            end
        end

        -- 2) Proven internal Option1 -> Option1 -> Option6 route.
        if finalCount >= initialCount and internalSupported and merchantPrompt then
            local ok, sold, reason = tryInternalMerchantSell(itemName, merchantPrompt)
            finalCount = self:CountSellable(itemName)
            if ok and sold > 0 then
                moduleLog("INFO", "[Inventory][InternalSell] Sold " .. tostring(sold) .. "x " .. itemName
                    .. " through hidden internal state fallback.")
            else
                moduleLog("WARN", "[Inventory][InternalSell] Fallback made no progress for " .. itemName
                    .. " — " .. tostring(reason or "unknown reason") .. ".")
            end
        end

        -- 3) Adaptive DialogueGui driver as final compatibility fallback.
        if finalCount >= initialCount then
            if merchantPrompt then
                local ok, sold = sellItemViaDialogueFallback(itemName, merchantPrompt, fallbackFastMode)
                finalCount = self:CountSellable(itemName)
                if ok and sold > 0 then
                    moduleLog("INFO", "[Inventory] Dialogue fallback sold " .. tostring(sold) .. "x " .. itemName .. ".")
                end
            else
                moduleLog("WARN", "[Inventory] Merchant ProximityPrompt not found — cannot sell " .. itemName .. ".")
            end
        end

        finalCount = self:CountSellable(itemName)
        if finalCount < initialCount then
            soldTypes = soldTypes + 1
            moduleLog("INFO", "[Inventory] ✅ Sold " .. tostring(initialCount - finalCount) .. "/" .. tostring(initialCount)
                .. " of " .. itemName)
        else
            failedTypes = failedTypes + 1
            moduleLog("WARN", "[Inventory] ❌ Failed to sell: " .. itemName)
        end

        task.wait(0.03)
    end

    closeDialogueIfOpen()
    restoreDialogueRendering()
    moduleLog("INFO", "[Inventory] SellAll done — Types sold: " .. soldTypes .. " | Failed: " .. failedTypes)
    return soldTypes > 0, soldTypes, failedTypes, soldTypes > 0 and nil or "No sale confirmed"
end

-- =====================
-- BUY LUCKY ARROWS
-- =====================
function Inventory:BuyLucky()
    return false, "Script-driven Lucky Arrow buying is disabled; use the in-game Merchant manually"
    if not _config:Get("FarmEnabled") then return end
    if not _config:Get("BuyLucky")     then return end
    if self:Count("Lucky Arrow") >= LUCKY_STOP then return end

    local money = self:GetMoney()
    if money < 75000 then return end

    moduleLog("INFO", "[Inventory] Buying Lucky Arrows... ($" .. money .. ")")
    local attempts = 0

    while self:GetMoney() >= 75000 and attempts < 15 do
        pcall(function()
            local char = Player.Character
            if not char then return end
            local re = char:FindFirstChild("RemoteEvent")
            if not re then return end
            auditedFire(re, "PurchaseShopItem", { ItemName = "1x Lucky Arrow" })
        end)
        task.wait(1)
        attempts = attempts + 1

        local count = self:Count("Lucky Arrow")
        moduleLog("INFO", "[Inventory] Lucky Arrows: " .. count .. "/" .. LUCKY_STOP)

        if count >= LUCKY_STOP then
            moduleLog("INFO", "[Inventory] Reached " .. LUCKY_STOP .. " Lucky Arrows — stopping purchase (YBA bug).")
            break
        end
    end
end

-- =====================
-- STAND UTILITIES (used by CombatFarm)
-- =====================

-- Returns the name of the player's currently equipped stand
function Inventory:GetCurrentStand()
    if Player and Player.PlayerStats and Player.PlayerStats.Stand then
        return Player.PlayerStats.Stand.Value
    end
    return "None"
end

-- Returns true if the player has any stand equipped
function Inventory:HasStand()
    return self:GetCurrentStand() ~= "None"
end

-- The explicit Boolean state wins over model existence: a model may remain
-- attached to the character after a successful desummon.
local function readStandSummonedState(char)
    if not char then return false,false,"character missing" end
    local flag=char:FindFirstChild("SummonedStand")
    local morph=char:FindFirstChild("StandMorph")
    if flag then
        local ok,value=pcall(function() return flag.Value end)
        if ok and type(value)=="boolean" then
            return value,true,"SummonedStand="..tostring(value).."; StandMorph="..tostring(morph~=nil)
        end
    end
    if morph then return true,true,"SummonedStand unknown; StandMorph present" end
    return false,false,"SummonedStand unknown; StandMorph absent"
end
function Inventory:GetStandSummonedState(char)
    return readStandSummonedState(char or Player.Character)
end

-- Q is the normal in-game toggle. Never press it twice for an unresolved
-- request: verify SummonedStand/StandMorph before and after input.
function Inventory:SetStandSummoned(desired,expectedCharacter,guard,confirmationTimeout)
    desired=desired==true
    local timeout=math.clamp(tonumber(confirmationTimeout) or 3,0,3)
    local char=expectedCharacter or Player.Character
    local epoch=inventoryEpoch
    local function canContinue()
        if epoch~=inventoryEpoch or not char or Player.Character~=char then return false end
        if type(guard)=="function" then local ok,v=pcall(guard);return ok and v==true end
        return true
    end
    if not canContinue() then return false,"Character/feature guard changed" end
    local pending=standTogglePending
    if pending and (pending.character~=char or pending.stand~=self:GetCurrentStand()) then standTogglePending=nil;pending=nil end
    if pending then
        local current,known=readStandSummonedState(char)
        if known and current==pending.desired then standTogglePending=nil
        else return false,"Previous Q toggle unresolved; no duplicate key press" end
    end
    local current,known=readStandSummonedState(char)
    local deadline=os.clock()+timeout
    while canContinue() and not known and os.clock()<deadline do
        task.wait(0.05)
        current,known=readStandSummonedState(char)
    end
    if not canContinue() or not known then return false,"Stand state unavailable; no blind toggle" end
    if current==desired then return true,"Stand already in requested state" end
    local input=game:GetService("UserInputService")
    if input:GetFocusedTextBox() or getDialogueGui() then return false,"Text input/dialogue active; Q not sent" end
    local record={character=char,desired=desired,stand=self:GetCurrentStand()}
    standTogglePending=record
    local pressed,err=pcall(function() VirtualInputManager:SendKeyEvent(true,Enum.KeyCode.Q,false,game) end)
    if pressed then task.wait(0.15) end
    -- Always release, even if the owner or character changed during the press.
    local released,releaseError=pcall(function() VirtualInputManager:SendKeyEvent(false,Enum.KeyCode.Q,false,game) end)
    if not pressed or not released then
        return false,"Q input failed: "..tostring(err or releaseError)
    end
    deadline=os.clock()+timeout
    local matchedAt=nil
    while canContinue() and os.clock()<deadline do
        local value,confirmed=readStandSummonedState(char)
        if confirmed and value==desired then
            matchedAt=matchedAt or os.clock()
            if os.clock()-matchedAt>=0.12 then
                standTogglePending=nil
                return true,desired and "Stand summoned via Q" or "Stand desummoned via Q"
            end
        else matchedAt=nil end
        task.wait(0.05)
    end
    local _,_,details=readStandSummonedState(char)
    return false,"Q state change not confirmed; no second toggle sent ("..tostring(details)..")"
end

function Inventory:SummonStand()
    return self:SetStandSummoned(true)
end

function Inventory:DesummonStand()
    return self:SetStandSummoned(false)
end

function Inventory:Destroy()
    inventoryEpoch=inventoryEpoch+1
    if clearInventoryIndex then clearInventoryIndex() end
    clearDialogueButtonIndex()
    standTogglePending=nil
end

return Inventory
