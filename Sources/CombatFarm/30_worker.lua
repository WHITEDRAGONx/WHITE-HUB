-- MAIN LOOP
-- =============================================
local function waitCancelable(seconds, token)
    local deadline = tick() + seconds
    while tick() < deadline do
        if not isTokenActive(token) then return false end
        task.wait(math.min(0.10, math.max(0, deadline - tick())))
    end
    return true
end

local function farmLoop(token)
    while isTokenActive(token) do
        if activeMode == "NPC" then
            local ok = runNPCFarm(token)
            if token ~= runId or stopRequested then break end
            if ok then
                moduleLog("INFO", "[CombatFarm] NPC killed. Looking for another alive spawn...")
                local selectedNPC = _config:Get("SelectedNPC")
                local nextAlive = selectedNPC and selectedNPC~="" and getClosestNPC(selectedNPC) or nil
                if not nextAlive then
                    goToSafeSpot("All selected NPC spawns are currently dead")
                else
                    moduleLog("INFO","[CombatFarm][NPCFarm] Switching immediately to another alive "..tostring(selectedNPC).." spawn.")
                end
                if not waitCancelable(0.02, token) then break end
            else
                goToSafeSpot("Waiting for selected NPC to respawn")
                moduleLog("INFO", "[CombatFarm] No alive NPC found. Retrying shortly...")
                if not waitCancelable(0.75, token) then break end
            end

        elseif activeMode == "Quest" then
            local ok = runQuestFarm(token)
            if token ~= runId or stopRequested then break end

            if ok then
                moduleLog("INFO", "[CombatFarm] Quest completed. Re-taking highest/selected quest...")
                questCompleted = false
                questOnCooldown = false
                if not waitCancelable(0.05, token) then break end
            else
                if questOnCooldown then
                    local remaining = math.max(1, math.ceil(cooldownUntil - tick()))
                    moduleLog("INFO", "[CombatFarm] Quest on cooldown, waiting " .. remaining .. " seconds...")
                    if not waitCancelable(remaining, token) then break end
                else
                    moduleLog("INFO", "[CombatFarm] Quest failed. Retrying in 5 seconds...")
                    if not waitCancelable(5, token) then break end
                end
            end
        else
            break
        end

        if not waitCancelable(0.25, token) then break end
    end

    if token == runId then
        isRunning = false
        activeMode = nil
    end
end

-- =============================================
