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
