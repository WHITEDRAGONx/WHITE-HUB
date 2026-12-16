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
    return false, "Scripted Q input is disabled; use the normal in-game Q key to summon or desummon your Stand"
    return false, "Scripted Q input is disabled; use the normal in-game Q key to summon or desummon your Stand"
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
