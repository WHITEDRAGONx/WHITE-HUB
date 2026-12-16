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
