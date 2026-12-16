-- REVISION: d4b2e0d10af4588aa8bd8c6221148de95b8fb22e0c164edf536bbfe568b457a7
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
-- Read-only dialogue presence helper.
-- Scripted dialogue clicking, connection enumeration and hidden GUI manipulation
-- are intentionally unavailable during safety maintenance.
local function getDialogueGui()
    local player = Players and Players.LocalPlayer
    local playerGui = player and player:FindFirstChildOfClass("PlayerGui")
    return playerGui and playerGui:FindFirstChild("DialogueGui") or nil
end

local function clearDialogueButtonIndex()
    -- Compatibility no-op; no dialogue signal connections are installed.
end
-- Manual-only Merchant selling.
-- No executor introspection, callback mutation, prompt firing or synthetic clicks.
function Inventory:SellAll(_manualRequest, _onlyNames)
    return false, "Script-driven selling is disabled; use the in-game Merchant manually"
end
-- BUY LUCKY ARROWS
-- Scripted buying is held; all purchases must be made through YBA's own Merchant UI.
function Inventory:BuyLucky()
    return false, "Script-driven Lucky Arrow buying is disabled; use the in-game Merchant manually"
end

-- Read-only Stand state helpers.
function Inventory:GetCurrentStand()
    if Player and Player.PlayerStats and Player.PlayerStats:FindFirstChild("Stand") then
        return tostring(Player.PlayerStats.Stand.Value)
    end
    return "None"
end

function Inventory:HasStand()
    return self:GetCurrentStand() ~= "None"
end

local function readStandSummonedState(char)
    if not char then return false, false, "character missing" end
    local flag = char:FindFirstChild("SummonedStand")
    local morph = char:FindFirstChild("StandMorph")
    if flag then
        local ok, value = pcall(function() return flag.Value end)
        if ok and type(value) == "boolean" then
            return value, true, "SummonedStand=" .. tostring(value)
        end
    end
    if morph then return true, true, "StandMorph present; SummonedStand unknown" end
    return false, false, "SummonedStand unknown; StandMorph absent"
end

function Inventory:GetStandSummonedState(char)
    return readStandSummonedState(char or Player.Character)
end

-- Do not synthesize Q input. The player must use the game's normal keybind.
function Inventory:SetStandSummoned(desired, expectedCharacter, guard, _confirmationTimeout)
    desired = desired == true
    local char = expectedCharacter or Player.Character
    if not char or Player.Character ~= char then
        return false, "Character changed; no Stand input was sent"
    end
    if type(guard) == "function" then
        local ok, allowed = pcall(guard)
        if not ok or allowed ~= true then
            return false, "Stand action guard is not active; no input was sent"
        end
    end
    local current, known, details = readStandSummonedState(char)
    if not known then
        return false, "Stand state cannot be verified; use Q manually and retry (" .. tostring(details) .. ")"
    end
    if current == desired then
        return true, desired and "Stand is already summoned" or "Stand is already desummoned"
    end
    return false, "Manual action required: press Q in YBA, wait for the Stand state to update, then retry"
end

function Inventory:SummonStand()
    return self:SetStandSummoned(true)
end

function Inventory:DesummonStand()
    return self:SetStandSummoned(false)
end

function Inventory:Destroy()
    inventoryEpoch = inventoryEpoch + 1
    if clearInventoryIndex then clearInventoryIndex() end
    clearDialogueButtonIndex()
    standTogglePending = nil
end

return Inventory
