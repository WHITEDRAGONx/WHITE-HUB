do
-- BEGIN Webhook.lua; original module body retained.
-- =====================
-- Webhook.lua
-- Handles all Discord webhook communication.
-- =====================

local HttpService = game:GetService("HttpService")
local Players     = game:GetService("Players")
local Player      = Players.LocalPlayer

local Webhook = {}
local startPresence, rejected
local generation = 0
local _config = nil
local _runtimeLog = nil
local _skinCatalog = nil
local _candyInventory = nil

local startCandyWatch, stopCandyWatch -- assigned below (need Send/log)

function Webhook:Init(Modules)
    _config = Modules.Config
    _runtimeLog = Modules.RuntimeLog
    _skinCatalog = Modules.GameCatalog
    _candyInventory = Modules.Inventory
    -- Safety maintenance: do not start executor HTTP heartbeat/polling or
    -- background candy notifications automatically during module initialization.
end

function Webhook:Destroy()
    generation = generation + 1
    if stopCandyWatch then pcall(stopCandyWatch) end
    _skinCatalog = nil
    _candyInventory = nil
end

local function log(level, message)
    if _runtimeLog and type(_runtimeLog.Write) == "function" then
        pcall(_runtimeLog.Write, _runtimeLog, level, "Webhook", message)
    end
end

local function Send(message, safeResult)
    local url = _config:Get("WebhookURL")
    if not url or url == "" then
        log("INFO", "Webhook URL is empty; notification skipped.")
        return
    end
    local responseCode
    local ok, err = pcall(function()
        local body = HttpService:JSONEncode({
            content = nil,
            allowed_mentions = {parse = {}},
            embeds = {{
                title       = "WHITE HUB — Notification",
                description = message,
                color       = 7864319,
                footer      = { text = "WHITE HUB by WHITE DRAGON" },
                timestamp   = os.date("!%Y-%m-%dT%H:%M:%SZ"),
            }}
        })
        local req = http_request or request or (syn and syn.request)
        if not req then
            error("No supported HTTP request function is available in this executor.")
        end
        local response = req({ Url = url, Method = "POST", Headers = { ["Content-Type"] = "application/json" }, Body = body })
        responseCode = type(response) == "table" and tonumber(response.StatusCode or response.Status) or nil
        if not responseCode or responseCode < 200 or responseCode >= 300 then
            error("Webhook response was not confirmed successful")
        end
    end)
    if ok then
        log("INFO", "Discord webhook request sent.")
    else
        -- Never expose private webhook URLs or raw executor response bodies.
        log("WARN","Discord webhook failed"..(responseCode and (" (HTTP "..responseCode..")") or " (request unavailable or unconfirmed)").."; no retry")
    end
    return ok
end

-- ===== Event candy cap notification =====
-- One Discord message when ALL four candy colors reach their inventory cap.
-- Only transitions seen during this session notify: candy already at the cap when the
-- hub loads is recorded silently, so reloads/Clean Hops do not repeat the message.
local CANDY_NAMES = { "Yellow Candy", "Blue Candy", "Green Candy", "Red Candy" }
-- Shared verified cap: 45 normally, 90 for the 2x Inventory pass.
local function candyCap()
    if _candyInventory and type(_candyInventory.GetCandyCap)=="function" then
        return _candyInventory:GetCandyCap()
    end
    return nil
end
local candyConns, candyCharConn = {}, nil
local candyEpoch, candyAllFull, candyCheckQueued = 0, false, false

local function countCandy(name)
    if _candyInventory and type(_candyInventory.CountExact)=="function" then return _candyInventory:CountExact(name) end
    local n = 0
    local function scan(container)
        if not container then return end
        for _, tool in ipairs(container:GetChildren()) do
            if tool:IsA("Tool") and tool.Name == name then n = n + 1 end
        end
    end
    scan(Player:FindFirstChild("Backpack"))
    scan(Player.Character)
    return n
end

function Webhook:SendCandyMax(counts, total, cap)
    cap=cap or candyCap()
    if not cap then return false end
    local lines = {}
    for _, name in ipairs(CANDY_NAMES) do
        lines[#lines + 1] = name .. ": `" .. tostring(counts[name]) .. "/" .. cap .. "`"
    end
    Send(
        "🏁 **All Halloween candy at maximum!**\nPlayer: `" .. Player.Name .. "`\n"
        .. table.concat(lines, "\n")
        .. "\nTotal: `" .. tostring(total) .. "/" .. (cap * #CANDY_NAMES) .. "`"
    )
end

local function checkCandyCaps(silent)
    local cap=candyCap()
    if not cap then return false end
    local counts, total, atCap = {}, 0, 0
    for _, name in ipairs(CANDY_NAMES) do
        local n = countCandy(name)
        counts[name] = n
        total = total + n
        if n >= cap then atCap = atCap + 1 end
    end
    local allFull = atCap == #CANDY_NAMES
    local shouldSend = allFull and not candyAllFull -- only on the transition to full
    candyAllFull = allFull -- re-arms once any color drops below the cap
    if silent or not shouldSend then return end
    log("INFO", "All candy colors at cap (" .. total .. "/" .. (cap * #CANDY_NAMES) .. ")")
    task.spawn(function() pcall(Webhook.SendCandyMax, Webhook, counts, total, cap) end)
end

local function queueCandyCheck()
    if candyCheckQueued then return end
    candyCheckQueued = true
    local epoch = candyEpoch
    task.delay(0.6, function()
        candyCheckQueued = false
        if epoch == candyEpoch then pcall(checkCandyCaps, false) end
    end)
end

local function disconnectCandyContainers()
    for _, connection in ipairs(candyConns) do pcall(function() connection:Disconnect() end) end
    table.clear(candyConns)
end

local function connectCandyContainers()
    disconnectCandyContainers()
    for _, container in ipairs({ Player:FindFirstChild("Backpack"), Player.Character }) do
        if container then
            table.insert(candyConns, container.ChildAdded:Connect(queueCandyCheck))
            table.insert(candyConns, container.ChildRemoved:Connect(queueCandyCheck))
        end
    end
end

startCandyWatch = function()
    candyEpoch = candyEpoch + 1
    local epoch = candyEpoch
    candyAllFull = false
    -- Wait for asynchronous gamepass verification before establishing the baseline.
    task.spawn(function()
        while epoch==candyEpoch and not candyCap() do task.wait(0.5) end
        if epoch==candyEpoch then pcall(checkCandyCaps, true) end
    end)
    connectCandyContainers()
    if candyCharConn then pcall(function() candyCharConn:Disconnect() end) end
    candyCharConn = Player.CharacterAdded:Connect(function()
        -- Respawn moves tools out and back in: rewire and re-baseline silently.
        task.wait(1)
        if epoch ~= candyEpoch then return end
        connectCandyContainers()
        task.delay(3, function()
            if epoch == candyEpoch then pcall(checkCandyCaps, true) end
        end)
    end)
end

stopCandyWatch = function()
    candyEpoch = candyEpoch + 1
    disconnectCandyContainers()
    if candyCharConn then pcall(function() candyCharConn:Disconnect() end); candyCharConn = nil end
end

local function resultText(value, limit)
    if value == nil then return "Unknown / not checked" end
    return tostring(value):gsub("https?://%S+", "[redacted URL]"):gsub("[%c`@]", " "):sub(1, limit or 100)
end

-- Called asynchronously for a newly found protected result or a confirmed terminal result.
-- Never infer a skin from an earlier run or send every roll.
function Webhook:SendStandFarmResult(result)
    if type(result) ~= "table" then return false end
    local title = "Stand Farm stopped"
    if result.kind == "stand_found_pending" then
        title = "STAND FOUND — KEEP or DISCARD required"
    elseif result.kind == "target" or result.kind == "target_found" then
        title = result.skin and result.skin ~= "None" and result.skin ~= "" and "Target Stand / skin found" or "Target Stand found"
    elseif result.kind == "skin" then
        title = result.desired_skin and "Target skin found — preserved" or "Skin found — preserved"
    elseif result.kind == "manual_storage_required" then
        title = "Skin found — manual storage required"
    elseif result.kind == "manual_storage_verified" then
        title = "Manual skin storage verified"
    end
    local rawSkin = result.skin
    local skinName = rawSkin
    local tierText, pointsText, rarityText = "Unknown", "Unknown", "Unknown"
    local referenceText = ""
    if rawSkin == "None" then
        tierText, pointsText, rarityText = "N/A (no skin)", "N/A", "N/A"
    elseif type(rawSkin) == "string" and rawSkin ~= "" then
        local ok, info = false, nil
        if _skinCatalog and type(_skinCatalog.GetSkinInfo) == "function" then
            ok, info = pcall(_skinCatalog.GetSkinInfo, _skinCatalog, rawSkin, result.stand)
        end
        if ok and type(info) == "table" then
            skinName = info.name or rawSkin
            tierText = info.tier or "Unranked variant"
            pointsText = info.totalPoints ~= nil and tostring(info.totalPoints) or "Not listed"
            rarityText = info.rarity and info.rarity ~= "" and info.rarity or "Not listed"
            if info.variant and info.referenceTier then
                referenceText = "\nOriginal Stand: `" .. resultText(info.originalStand) .. "` | PDF reference: `" .. resultText(info.referenceTier) .. " / " .. resultText(info.referencePoints) .. " pts`"
            end
        else
            tierText, pointsText, rarityText = "Unranked / not in v1.81", "Not listed", "Not listed"
        end
    end
    local rawText = type(rawSkin) == "string" and rawSkin ~= skinName and ("\nServer skin: `" .. resultText(rawSkin) .. "`") or ""
    return Send(
        "**" .. title .. "**\n"
        .. "Player: `" .. resultText(Player.Name, 80) .. "`\n"
        .. "Mode: `" .. (result.mode == "shiny" and "Shiny" or "Stand") .. "`\n"
        .. "Consumable: `" .. resultText(result.consumable) .. "`\n"
        .. "Stand: `" .. resultText(result.stand) .. "`\n"
        .. "Skin: `" .. resultText(skinName) .. "`" .. rawText .. "\n"
        .. "Tier: `" .. resultText(tierText) .. "` | Points: `" .. resultText(pointsText) .. "`\n"
        .. "Rarity: `" .. resultText(rarityText) .. "`" .. referenceText .. "\n"
        .. "Pity: `" .. resultText(result.pity, 20) .. "` | Confirmed rolls: `" .. resultText(result.rolls, 20) .. "`\n"
        .. "Elapsed: `" .. math.floor(tonumber(result.elapsed) or 0) .. "s`\n"
        .. "Reason: `" .. resultText(result.reason, 240) .. "`"
        .. (result.decision_pending and "\n**ACTION REQUIRED:** Open the game and confirm **KEEP** or **DISCARD** in the WHITE HUB popup. The result is waiting for your choice." or "")
        .. (result.manual_storage_required and "\n**Action required:** store this Stand manually in Slot 1, 2 or 3, then verify the selected slot in WHITE HUB." or "")
        .. (result.manual_storage_verified and ("\n**Storage check passed:** equipped Stand is empty and " .. resultText(result.manual_storage_slot, 20) .. " reports the same skin.") or "")
        .. (result.pending and "\n**Item result unresolved — verify manually before restarting.**" or ""), true
    )
end

function Webhook:Send(message)
    Send(message)
end

function Webhook:SendPhase1Complete(luckyCount, luckyStop, money)
    Send(
        "🎯 **Phase 1 complete — switching to keep-item farm!**\n"
        .. "Player: `" .. Player.Name .. "`\n"
        .. "Lucky Arrows: `" .. luckyCount .. "/" .. luckyStop .. "`\n"
        .. "Money: `$" .. tostring(money) .. "`"
    )
end

function Webhook:SendAllComplete(luckyCount, luckyStop, money)
    Send(
        "✅ **All farming complete!**\n"
        .. "Player: `" .. Player.Name .. "`\n"
        .. "Lucky Arrows: `" .. luckyCount .. "/" .. luckyStop .. "`\n"
        .. "Money: `$" .. tostring(money) .. "`\n"
        .. "All keep-items are maxed. Script is now idling."
    )
end

function Webhook:SendFarmDisabled()
    Send(
        "🛑 **Farm manually disabled**\n"
        .. "Player: `" .. Player.Name .. "`\n"
        .. "Farming has been paused by the user.\n"
        .. "Use the UI toggle to resume."
    )
end

function Webhook:SendFarmResumed()
    Send(
        "🟢 **Farm manually re-enabled**\n"
        .. "Player: `" .. Player.Name .. "`\n"
        .. "Farming has been resumed by the user."
    )
end

function Webhook:SendLuckyFound(luckyCount, luckyStop, money)
    Send(
        "✅ **Phase 1 conditions met!**\n"
        .. "Player: `" .. Player.Name .. "`\n"
        .. "Lucky Arrows: `" .. luckyCount .. "/" .. luckyStop .. "`\n"
        .. "Money: `$" .. tostring(money) .. "`"
    )
end

function Webhook:SendError(context)
    Send(
        "⚠️ **Error / Warning**\n"
        .. "Player: `" .. Player.Name .. "`\n"
        .. "Context: `" .. tostring(context) .. "`"
    )
end

-- Called when Auto Prestige reaches Prestige 3, Level 50
function Webhook:SendPrestigeComplete()
    Send(
        "🏆 **Prestige maxed out!**\n"
        .. "Player: `" .. Player.Name .. "`\n"
        .. "Reached **Prestige 3, Level 50**.\n"
        .. "Auto Prestige has been disabled automatically.\n"
        .. "The script will now return to normal item farming."
    )
end



-- ===== WHITE HUB Remote Control (per-installation Discord link) =====
local REMOTE_CONTROL_BASE = "https://white-hub-remote.romeugomesmoreira.workers.dev"
local accountId = tostring(Player.UserId)
local REMOTE_DEVICE_FILE = "WHITE_HUB_REMOTE_DEVICE_" .. accountId .. ".json"
local function belongs(d)
    return type(d) == "table" and tostring(d.roblox_id) == accountId
        and type(d.device_id) == "string" and d.device_id ~= rejected
end

local function remoteEnvironment()
    local ok, value = pcall(function()
        if type(getgenv) == "function" then return getgenv() end
        return _G
    end)
    if ok and type(value) == "table" then return value end
    return _G
end

local function remoteDeviceFromStorage()
    local env = remoteEnvironment()
    local cached = rawget(env, "__WhiteHubRemoteDevice_" .. accountId)
    if belongs(cached) and type(cached.access_token) == "string"
        and #cached.access_token >= 32 then
        return cached
    end

    if type(isfile) == "function" and type(readfile) == "function" then
        local existsOk, exists = pcall(isfile, REMOTE_DEVICE_FILE)
        if existsOk and exists then
            local readOk, storedText = pcall(readfile, REMOTE_DEVICE_FILE)
            if readOk and type(storedText) == "string" and storedText ~= "" then
                local decodeOk, device = pcall(function()
                    return HttpService:JSONDecode(storedText)
                end)
                if decodeOk and belongs(device)
                    and type(device.access_token) == "string"
                    and #device.access_token >= 32 then
                    rawset(env, "__WhiteHubRemoteDevice_" .. accountId, device)
                    rawset(env, "__WhiteHubRemoteDevicePersistent_" .. accountId, true)
                    return device
                end
            end
        end
    end
    return nil
end

local function saveRemoteDevice(device)
    local env = remoteEnvironment()
    rawset(env, "__WhiteHubRemoteDevice_" .. accountId, device)
    rawset(env, "__WhiteHubRemoteDevicePersistent_" .. accountId, false)

    if type(writefile) == "function" then
        local encodeOk, encoded = pcall(function()
            return HttpService:JSONEncode(device)
        end)
        if encodeOk and type(encoded) == "string" then
            local writeOk = pcall(writefile, REMOTE_DEVICE_FILE, encoded)
            if writeOk then
                rawset(env, "__WhiteHubRemoteDevicePersistent_" .. accountId, true)
                return true
            end
        end
    end
    return false
end

local function remoteApiRequest(method, path, accessToken, payload)
    local req = http_request or request or (syn and syn.request)
    if type(req) ~= "function" then
        return nil, nil, "Executor HTTP request is unavailable"
    end

    local headers = {["Accept"] = "application/json"}
    if accessToken and accessToken ~= "" then
        headers["Authorization"] = "Bearer " .. accessToken
    end

    local requestOptions = {
        Url = REMOTE_CONTROL_BASE .. path,
        Method = method,
        Headers = headers,
    }

    if payload ~= nil then
        local encodeOk, body = pcall(function()
            return HttpService:JSONEncode(payload)
        end)
        if not encodeOk then return nil, nil, "Could not encode request" end
        headers["Content-Type"] = "application/json"
        requestOptions.Body = body
    end

    local requestOk, response = pcall(req, requestOptions)
    if not requestOk or type(response) ~= "table" then
        return nil, nil, "HTTP request failed"
    end

    local statusCode = tonumber(response.StatusCode or response.Status or response.status)
    local rawBody = response.Body or response.body or ""
    local decoded = nil
    if type(rawBody) == "string" and rawBody ~= "" then
        local decodeOk, value = pcall(function()
            return HttpService:JSONDecode(rawBody)
        end)
        if decodeOk and type(value) == "table" then decoded = value end
    end

    return statusCode, decoded, nil
end


local remoteApplyBusy = false
local remoteApplyErrorRevision, remoteApplyErrorText

local function applyRemoteControl(modules, payload, device)
    if type(payload) ~= "table" or type(device) ~= "table" then
        return false, "Invalid remote-control response"
    end
    local revision = tonumber(payload.revision)
    if not revision or revision < 0 or revision % 1 ~= 0 then
        return false, "Invalid remote-control revision"
    end
    if revision <= (tonumber(device.remote_revision) or 0) then
        return true, "Already applied"
    end

    local states = payload.states
    if type(states) ~= "table" then return false, "Remote-control states are missing" end
    local anyRemoteStart = false
    for _, key in ipairs({"item", "stand", "prestige", "quest", "npc"}) do
        if type(states[key]) ~= "boolean" then
            return false, "Invalid remote-control value for " .. key
        end
        if states[key] then anyRemoteStart = true end
    end
    -- Safety maintenance: remote control may stop existing modes, but it may
    -- not start or restore any farm/automation while the release is under audit.
    if anyRemoteStart then
        return false, "Remote starts are disabled during safety maintenance; turn every farm mode OFF"
    end

    local targetSettings
    if payload.targets ~= nil then
        local raw = payload.targets
        if type(raw) ~= "table"
            or (raw.quest_mode ~= "auto" and raw.quest_mode ~= "manual")
            or type(raw.quest_name) ~= "string"
            or type(raw.npc_name) ~= "string"
            or #raw.quest_name > 100 or #raw.npc_name > 80
            or raw.quest_name:find("[%c]") or raw.npc_name:find("[%c]") then
            return false, "Invalid Quest/NPC target settings"
        end
        local catalogOk, catalog = pcall(
            modules.CombatFarm.GetRemoteTargetCatalog,
            modules.CombatFarm
        )
        if not catalogOk or type(catalog) ~= "table" then
            return false, "Quest/NPC target catalog is unavailable"
        end
        if raw.quest_mode == "manual" then
            if raw.quest_name == "" or not table.find(catalog.quests or {}, raw.quest_name) then
                return false, "The selected Quest is not in the supported Quest catalog"
            end
        end
        if states.npc and (raw.npc_name == "" or not table.find(catalog.npcs or {}, raw.npc_name)) then
            return false, "The selected NPC is not currently available in this installation's server"
        end
        targetSettings = {
            quest_mode = raw.quest_mode,
            quest_name = raw.quest_mode == "manual" and raw.quest_name or "",
            npc_name = raw.npc_name,
        }
    end

    if states.quest or states.npc then
        local catalogOk, catalog = pcall(
            modules.CombatFarm.GetRemoteTargetCatalog,
            modules.CombatFarm
        )
        if not catalogOk or type(catalog) ~= "table" then
            return false, "Quest/NPC target catalog is unavailable"
        end
        if states.quest then
            local questMode = targetSettings and targetSettings.quest_mode
                or (modules.Config:Get("AutoChooseQuest") == true and "auto" or "manual")
            local questName = targetSettings and targetSettings.quest_name
                or tostring(modules.Config:Get("SelectedQuest") or "")
            if questMode ~= "auto" and (questName == "" or not table.find(catalog.quests or {}, questName)) then
                return false, "Quest Farm has no valid target. Choose a supported Quest in Discord or in the game UI"
            end
        end
        if states.npc then
            local npcName = targetSettings and targetSettings.npc_name
                or tostring(modules.Config:Get("SelectedNPC") or "")
            if npcName == "" or not table.find(catalog.npcs or {}, npcName) then
                return false, "NPC Farm has no valid target in this installation's current server. Choose an NPC in Discord or in the game UI"
            end
        end
    end

    -- These are persisted toggle intents, not all simultaneously active workers.
    -- Stand Farm remains ON while conflicting modes run; its own supervisor pauses
    -- and resumes it. Item Farm can coexist with Quest or NPC through CombatFarm's
    -- pause/resume mechanism. Auto Prestige requires the other modes to be OFF.
    if states.quest and states.npc then
        return false, "Quest Farm and NPC Farm cannot run together"
    end
    if states.prestige and (states.item or states.stand or states.quest or states.npc) then
        return false, "Auto Prestige requires the other farm modes to be OFF"
    end
    if remoteApplyBusy then return false, "A remote-control update is already being applied" end
    remoteApplyBusy = true

    local callOk, applied, reason = pcall(function()
        local config = modules.Config
        local combat = modules.CombatFarm
        local stand = modules.StandFarm
        local prestige = modules.AutoPrestigeRuntime

        local combatRunning, combatMode = combat:IsRunning()
        local needsMovementMode = states.stand or states.prestige or states.quest or states.npc
        if combatRunning and combatMode == "PlayerTarget" and needsMovementMode then
            return false, "Player Target is active; remote farm switching was deferred"
        end

        local questTargetChanged = targetSettings ~= nil and (
            (config:Get("AutoChooseQuest") == true) ~= (targetSettings.quest_mode == "auto")
            or (targetSettings.quest_mode == "manual"
                and tostring(config:Get("SelectedQuest") or "") ~= targetSettings.quest_name)
        )
        local npcTargetChanged = targetSettings ~= nil
            and tostring(config:Get("SelectedNPC") or "") ~= targetSettings.npc_name
        if combatRunning and states.quest and combatMode == "Quest" and questTargetChanged then
            combat:Stop()
            combatRunning, combatMode = combat:IsRunning()
        elseif combatRunning and states.npc and combatMode == "NPC" and npcTargetChanged then
            combat:Stop()
            combatRunning, combatMode = combat:IsRunning()
        end

        local prestigeStatus = prestige:GetStatus()
        local keepPrestige = states.prestige and prestigeStatus.running == true
        local keepQuest = states.quest and combatRunning and combatMode == "Quest"
        local keepNPC = states.npc and combatRunning and combatMode == "NPC"

        if states.prestige and not keepPrestige and prestige:IsBusy() then
            return false, "Auto Prestige has unresolved work; remote start was deferred"
        end

        if not states.prestige
            and (config:Get("AutoPrestige") == true or prestigeStatus.running == true or prestige:IsBusy()) then
            prestige:Stop("Stopped by Discord remote control")
        end

        if not states.stand
            and (config:Get("StandFarmEnabled") == true or stand:IsRunning() == true) then
            stand:Stop()
        elseif states.stand and (states.item or states.quest or states.npc) and stand:IsRunning() then
            -- Match the in-game toggles: keep the Stand Farm intent ON, but pause
            -- its worker while Item/Quest/NPC owns the current collection/movement.
            stand:Pause("another user-selected mode/settings change")
            if config:Get("StandFarmEnabled") ~= true then
                return false, "Stand Farm could not retain its saved ON intent; remote change was deferred"
            end
        end

        combatRunning, combatMode = combat:IsRunning()
        if combatRunning then
            local shouldStopCombat =
                (combatMode == "Quest" and not states.quest)
                or (combatMode == "NPC" and not states.npc)
                or (combatMode == "StandFarm" and not states.stand)
                or (combatMode == "AutoPrestige" and not states.prestige)
            if shouldStopCombat then combat:Stop() end
        end

        local anyManagedMode = states.item or states.stand or states.prestige or states.quest or states.npc
        local eventItemsEnabled = config:Get("EventItemsFarmEnabled") == true
        if anyManagedMode then eventItemsEnabled = false end
        local configUpdates = {
            StandFarmEnabled = states.stand,
            AutoPrestige = states.prestige and keepPrestige or false,
            QuestFarmEnabled = states.quest,
            NPCFarmEnabled = states.npc,
            EventItemsFarmEnabled = eventItemsEnabled,
        }
        if targetSettings then
            configUpdates.AutoChooseQuest = targetSettings.quest_mode == "auto"
            if targetSettings.quest_mode == "manual" then
                configUpdates.SelectedQuest = targetSettings.quest_name
            end
            configUpdates.SelectedNPC = targetSettings.npc_name
        end
        config:SetMany(configUpdates)

        local itemSet, itemReason = combat:SetItemFarmIntent(states.item)
        if itemSet ~= true then
            return false, itemReason or "Could not update Item Farm intent"
        end

        if states.prestige and not keepPrestige then
            local started, startReason = prestige:Start()
            if started ~= true then
                return false, startReason or "Auto Prestige refused the remote start"
            end
        elseif states.quest and not keepQuest then
            combat:StartQuest()
            local running, mode = combat:IsRunning()
            if running ~= true or mode ~= "Quest" then
                config:Set("QuestFarmEnabled", false)
                return false, "Quest Farm did not enter the running state"
            end
        elseif states.npc and not keepNPC then
            combat:StartNPC()
            local running, mode = combat:IsRunning()
            if running ~= true or mode ~= "NPC" then
                config:Set("NPCFarmEnabled", false)
                return false, "NPC Farm did not enter the running state"
            end
        end

        -- StartQuest/StartNPC temporarily pause Config.FarmEnabled. Keep the
        -- separately saved Item Farm intent accurate while combat is active.
        itemSet, itemReason = combat:SetItemFarmIntent(states.item)
        if itemSet ~= true then
            return false, itemReason or "Could not synchronize Item Farm intent"
        end

        if states.stand then
            local otherModes = states.item or states.prestige or states.quest or states.npc
            if otherModes then
                -- Preserve the ON intent and let StandFarm's guarded supervisor
                -- wait until the other mode releases the character.
                if not stand:IsRunning() then
                    stand:ResumeSavedSession()
                end
            elseif not stand:IsRunning() then
                local started, startReason = stand:Start()
                if started ~= true then
                    if config:Get("StandFarmEnabled") == true then
                        stand:ResumeSavedSession()
                    else
                        return false, startReason or "Stand Farm refused the remote start"
                    end
                end
            end
        end

        return true
    end)

    remoteApplyBusy = false
    if not callOk then return false, tostring(applied) end
    if applied ~= true then return false, tostring(reason or "Remote setting was not accepted") end

    device.remote_revision = revision
    device.remote_error = nil
    saveRemoteDevice(device)
    log("INFO", "Discord remote settings applied (revision " .. tostring(revision) .. ").")
    return true
end

startPresence = function(modules)
    generation = generation + 1
    local epoch = generation
    local runtime = tostring((_runtimeLog and _runtimeLog.RuntimeId) or HttpService:GenerateGUID(false))
    local function snapshot()
        local config = modules.Config
        local itemIntent = config:Get("FarmEnabled") == true
        if modules.CombatFarm and type(modules.CombatFarm.GetItemFarmIntent) == "function" then
            local ok, value = pcall(modules.CombatFarm.GetItemFarmIntent, modules.CombatFarm)
            if ok then itemIntent = value == true end
        end
        local targets = {
            quest_mode = config:Get("AutoChooseQuest") == true and "auto" or "manual",
            quest_name = tostring(config:Get("SelectedQuest") or ""),
            npc_name = tostring(config:Get("SelectedNPC") or ""),
        }
        local catalog = {quests = {}, npcs = {}}
        if modules.CombatFarm and type(modules.CombatFarm.GetRemoteTargetCatalog) == "function" then
            local ok, value = pcall(modules.CombatFarm.GetRemoteTargetCatalog, modules.CombatFarm)
            if ok and type(value) == "table" then catalog = value end
        end
        return {
            item = itemIntent,
            stand = config:Get("StandFarmEnabled") == true,
            prestige = config:Get("AutoPrestige") == true,
            quest = config:Get("QuestFarmEnabled") == true,
            npc = config:Get("NPCFarmEnabled") == true,
        }, targets, catalog
    end
    task.spawn(function()
        local delay = 5
        local readyDeadline = os.clock() + 45
        while generation == epoch and _G.WhiteHubModules ~= modules and os.clock() < readyDeadline do
            task.wait(0.25)
        end
        if generation ~= epoch or _G.WhiteHubModules ~= modules then
            log("WARN", "Remote heartbeat did not start because module initialization was not completed.")
            return
        end
        while generation == epoch do
            local ok, interval = pcall(function()
                local d = remoteDeviceFromStorage()
                if not d then return 10 end
                -- Reapply the account's desired remote settings once per runtime.
                -- This lets a new executor session restore the Discord-selected
                -- toggles, and causes the Worker to show a pending sync until ack.
                if d.remote_revision_runtime ~= runtime then
                    d.remote_revision = 0
                    d.remote_revision_runtime = runtime
                end
                local stateSnapshot, targetSnapshot, targetCatalog = snapshot()
                local code, data = remoteApiRequest("POST", "/api/devices/heartbeat", d.access_token, {
                    device_id=d.device_id, roblox_id=accountId, username=Player.Name,
                    runtime=runtime, place=tostring(game.PlaceId), job=tostring(game.JobId),
                    label=d.label, timestamp=os.time(), connected=true,
                    states=stateSnapshot, targets=targetSnapshot, target_catalog=targetCatalog,
                    applied_revision=tonumber(d.remote_revision) or 0
                })
                if generation ~= epoch then return 60 end
                if code == 401 or code == 409 then
                    rejected = d.device_id
                    log("WARN","Discord installation inactive. Use /link to reconnect.")
                    return 10
                end
                if code == 200 and data and data.ok then
                    if type(data.remote_control) == "table" then
                        local appliedOk, applyReason = applyRemoteControl(modules, data.remote_control, d)
                        if not appliedOk then
                            local revision = tonumber(data.remote_control.revision) or -1
                            local message = tostring(applyReason or "Remote settings were not applied"):sub(1, 180)
                            if remoteApplyErrorRevision ~= revision or remoteApplyErrorText ~= message then
                                remoteApplyErrorRevision, remoteApplyErrorText = revision, message
                                log("WARN", "Discord remote update is pending: " .. message)
                            end
                        else
                            remoteApplyErrorRevision, remoteApplyErrorText = nil, nil
                        end
                    end
                    return math.clamp(tonumber(data.interval) or 5, 5, 120)
                end
                return nil
            end)
            delay = ok and interval or math.min(120, delay * 2)
            task.wait(delay)
        end
    end)
end

-- Legacy credentials require explicit consent for one account and device.
-- Never submit them to the registry or copy them to a new identity.
local function decisionDevice()
    local current = remoteDeviceFromStorage()
    if current or rejected then return current end
    local consent = rawget(remoteEnvironment(), "WhiteHubLegacyDecision")
    if type(consent) ~= "table" or tostring(consent.userId) ~= accountId
        or type(consent.deviceId) ~= "string" or consent.deviceId == "" then return nil end
    local ok, old = pcall(function()
        return HttpService:JSONDecode(readfile("WHITE_HUB_REMOTE_DEVICE.json"))
    end)
    if ok and type(old) == "table" and old.device_id == consent.deviceId
        and (not old.roblox_id or tostring(old.roblox_id) == accountId)
        and type(old.access_token) == "string" and #old.access_token >= 32 then
        return old
    end
end

function Webhook:GetRemoteDeviceStatus()
    local device = decisionDevice()
    if not device then return {linked = false} end
    local env = remoteEnvironment()
    return {
        linked = true,
        device_id = tostring(device.device_id or ""),
        label = tostring(device.label or "WHITE HUB device"),
        persistent = rawget(env, "__WhiteHubRemoteDevicePersistent_" .. accountId) == true,
    }
end

function Webhook:LinkRemoteDevice(code, label)
    code = tostring(code or ""):upper():gsub("%s+", "")
    if #code ~= 12 or code:find("[^A-HJ-NP-Z2-9]") then
        return false, "Enter the 12-character code generated by Discord /link."
    end

    local statusCode, data, requestError = remoteApiRequest(
        "POST",
        "/api/link/claim",
        nil,
        {
            code = code, roblox_id = accountId, username = Player.Name,
            label = tostring(label or ("WHITE HUB / " .. Player.Name)):sub(1, 80),
        }
    )

    if statusCode ~= 201 or type(data) ~= "table"
        or data.ok ~= true or type(data.access_token) ~= "string"
        or #data.access_token < 32 or type(data.device_id) ~= "string" then
        if requestError then return false, requestError end
        local message = type(data) == "table" and tostring(data.error or "") or ""
        if message == "" then message = "The code was rejected or expired. Run Discord /link again." end
        return false, message
    end

    local device = {
        device_id = data.device_id, roblox_id = accountId,
        access_token = data.access_token,
        label = tostring(label or "WHITE HUB device"):sub(1, 80),
        linked_at = os.time(),
    }
    local persistent = saveRemoteDevice(device)
    if persistent then
        log("INFO", "This WHITE HUB installation was linked to Discord; device token saved locally.")
        return true, "Discord linked successfully. This installation can now receive private decisions."
    end

    log("WARN", "Discord link succeeded, but executor file storage is unavailable; the link token lasts only for this executor session.")
    return true, "Discord linked for this executor session. File storage is unavailable, so avoid closing/restarting the executor."
end

function Webhook:CreateRemoteDecision(info)
    if type(info) ~= "table" then return nil, "Invalid decision data" end
    local device = decisionDevice()
    if not device then return nil, "No Discord account linked to this installation" end

    local runToken = tostring(info.run_token or "")
    if runToken == "" then
        local guidOk, guid = pcall(function() return HttpService:GenerateGUID(false) end)
        if not guidOk then return nil, "Could not create a session identifier" end
        runToken = guid
    end

    -- Resolve the username from the live LocalPlayer at decision time.
    -- Do not let a stale placeholder from another module shadow this value.
    local robloxUsername = ""
    local playerOk, currentPlayer = pcall(function()
        return Players.LocalPlayer
    end)
    if playerOk and currentPlayer then
        local nameOk, currentName = pcall(function() return currentPlayer.Name end)
        if nameOk and type(currentName) == "string" then
            robloxUsername = currentName:match("^%s*(.-)%s*$") or ""
        end
    end
    if robloxUsername == "" then
        local supplied = tostring(info.roblox_username or ""):match("^%s*(.-)%s*$") or ""
        if supplied ~= "" and supplied:lower() ~= "not provided"
            and supplied:lower() ~= "unknown" then
            robloxUsername = supplied
        end
    end
    if robloxUsername == "" then robloxUsername = "Unknown" end
    robloxUsername = robloxUsername:gsub("[%c]", ""):sub(1, 20)
    if robloxUsername == "" then robloxUsername = "Unknown" end
    log(robloxUsername == "Unknown" and "WARN" or "INFO",
        "Discord decision Roblox account: " .. robloxUsername)

    local slotOptions
    if type(info.slot_options) == "table" then
        slotOptions = {}
        for index = 1, math.min(#info.slot_options, 3) do
            local slot = info.slot_options[index]
            if type(slot) == "table" then
                table.insert(slotOptions, {
                    slot = tostring(slot.slot or ""):sub(1, 8),
                    display = tostring(slot.display or ""):sub(1, 24),
                    stand = tostring(slot.stand or ""):sub(1, 100),
                    skin = tostring(slot.skin or "None"):sub(1, 100),
                    text = tostring(slot.text or ""):sub(1, 160),
                    tier = tostring(slot.tier or ""):sub(1, 30),
                    points = tonumber(slot.points),
                })
            end
        end
        if #slotOptions == 0 then slotOptions = nil end
    end

    local statusCode, data, requestError = remoteApiRequest(
        "POST",
        "/api/decisions",
        device.access_token,
        {
            run_token = runToken,
            stand_name = tostring(info.stand_name or ""),
            skin_name = tostring(info.skin_name or ""),
            tier = tostring(info.tier or ""),
            points = tonumber(info.points),
            reason = tostring(info.reason or ""),
            roblox_username = robloxUsername,
            decision_type = info.decision_type == "overwrite" and "overwrite" or "result",
            target_slot = tostring(info.target_slot or ""):sub(1, 24),
            occupied_stand = tostring(info.occupied_stand or ""):sub(1, 100),
            occupied_skin = tostring(info.occupied_skin or ""):sub(1, 100),
            slot_options = slotOptions,
        }
    )

    if statusCode ~= 201 or type(data) ~= "table"
        or data.ok ~= true or type(data.decision_id) ~= "string" then
        local message = requestError or (type(data) == "table" and tostring(data.error or "") or "")
        if message == "" then message = "Remote decision request was not accepted" end
        log("WARN", "Discord remote decision could not be created: " .. message:sub(1, 150))
        return nil, message
    end

    log("INFO", "Private Discord Stand decision request sent for the protected result.")
    return {decision_id = data.decision_id, run_token = runToken}
end

function Webhook:PollRemoteDecision(decisionId, runToken)
    local device = decisionDevice()
    if not device then return nil, "unlinked" end
    decisionId = tostring(decisionId or "")
    runToken = tostring(runToken or "")
    if decisionId == "" or runToken == "" then return nil, "invalid" end

    local statusCode, data, requestError = remoteApiRequest(
        "GET",
        "/api/decisions/" .. decisionId .. "?run_token=" .. runToken,
        device.access_token,
        nil
    )
    if statusCode ~= 200 or type(data) ~= "table" or data.ok ~= true then
        if statusCode == 401 then return nil, "unauthorized" end
        if statusCode == 404 then return nil, "missing" end
        return nil, requestError or ("http_" .. tostring(statusCode or "unknown"))
    end

    if data.status == "expired" then return nil, "expired" end
    local acceptedActions={
        keep=true,keep_store=true,discard=true,
        replace_slot=true,cancel_store=true,
    }
    if not acceptedActions[data.action] then
        return nil, tostring(data.status or "pending")
    end

    local claimStatus, claimData, claimError = remoteApiRequest(
        "POST",
        "/api/decisions/" .. decisionId .. "/claim",
        device.access_token,
        {run_token = runToken}
    )
    if claimStatus == 200 and type(claimData) == "table"
        and claimData.ok == true
        and acceptedActions[claimData.action] then
        return claimData.action, "claimed", claimData.slot
    end

    if claimStatus == 409 then return nil, "already_claimed" end
    return nil, claimError or ("claim_http_" .. tostring(claimStatus or "unknown"))
end

function Webhook:CancelRemoteDecision(decisionId, runToken)
    local device = decisionDevice()
    if not device then return false, "unlinked" end
    decisionId = tostring(decisionId or "")
    runToken = tostring(runToken or "")
    if decisionId == "" or runToken == "" then return false, "invalid" end

    local statusCode, data, requestError = remoteApiRequest(
        "POST",
        "/api/decisions/" .. decisionId .. "/cancel",
        device.access_token,
        {run_token = runToken}
    )
    if statusCode == 200 and type(data) == "table" and data.ok == true then
        return true
    end
    return false, requestError or ("cancel_http_" .. tostring(statusCode or "unknown"))
end

Bundle.Webhook = Webhook

end
