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
