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
    if startCandyWatch then pcall(startCandyWatch) end
end

function Webhook:Destroy()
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

-- Called asynchronously by StandFarm only for a confirmed terminal result or
-- automatic stop. Never infer a skin from an earlier run or send every roll.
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

Bundle.Webhook = Webhook

end

