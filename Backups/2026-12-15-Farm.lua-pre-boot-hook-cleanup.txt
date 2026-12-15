-- REVISION: 0b666401281fc534c437ea5c3edb4c7d912900716cf3305509b829c8a0524d18
-- Shared task facade; bind after dependency initialization, never override global task.
local rawTask=task
local taskScope=nil
local task=setmetatable({
    spawn=function(fn,...) if taskScope then return taskScope.spawn(fn,...) end;return rawTask.spawn(fn,...) end,
    delay=function(seconds,fn,...) if taskScope then return taskScope.delay(seconds,fn,...) end;return rawTask.delay(seconds,fn,...) end,
    defer=function(fn,...) if taskScope then return taskScope.defer(fn,...) end;return rawTask.defer(fn,...) end,
},{__index=rawTask})
-- =====================
-- Farm.lua
-- Main farm controller.
-- PICKUP-TUNE-20261201-R5-MIH-MONEY-FARM
-- =====================

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace         = game:GetService("Workspace")
local RunService        = game:GetService("RunService")

local Player = Players.LocalPlayer
local Farm   = {}

local _config    = nil
local _inventory = nil
local _movement  = nil
local _serverHop = nil
local _webhook   = nil
local _halloween = nil
local _ui = nil
local _modules = nil

local SpawnedItems    = {}
local ItemSpawnFolder = nil
local NO_ITEM_TIMEOUT = 20 -- Seconds without a confirmed item before a dry-server hop (README: 20s).
local STAND_NO_SPAWN_HOP_AFTER = 7 -- Stand Auto Restock changes server quickly when a required roll item is absent.
local STAND_NO_PROGRESS_HOP_AFTER = 12 -- Also hop if the required spawn exists but cannot produce confirmed inventory progress.
local STAND_HOP_RETRY_INTERVAL = 12 -- On failed/unavailable transfer, stay here and retry at this interval.
local WHITEHUB_AUTOPRESTIGE_NO_SPAWN_HOP_AFTER = 120 -- Auto Prestige keeps its separate two-minute no-spawn policy.
local detectionEpoch = 0
local lastItemTime    = tick()

local lastSellItemsSnapshot = nil
local isRunning = false
local stopRequested = false
local runtimeSetup = false
local runtimeConnections = {}
local restockBusy, cycleBusy, startupBusy = false, false, false
local prestigeSaleBusy=false
-- One manual sale at a time; park normal collection while a sale runs.
local manualSellBusy, sellBusy, collectBusy = false, false, false
local halloweenTradeBusy=false
local lastHalloweenAttemptAt=0
local runAutoHalloween -- Defined below; called only at serialized worker checkpoints.
local restockFreeze, restockEpoch = nil, 0
local prestigeRestockModeLogged=false

local function prestigePending()
    local m=_G.WhiteHubModules
    return m and m.AutoPrestigeRuntime and m.AutoPrestigeRuntime:IsBusy()
end
local _runtimeLog = nil
local _rawPrint, _rawWarn = print, warn
local function moduleLog(level, ...)
    if _runtimeLog and type(_runtimeLog.Write) == "function" then
        pcall(_runtimeLog.Write, _runtimeLog, level, "Farm", ...)
    end
    if level == "WARN" or level == "ERROR" then
        _rawWarn(...)
    else
        _rawPrint(...)
    end
end

-- DEV-ONLY diagnostics: observe sale frame times without changing Inventory.lua.
-- This is intentionally read-only. One Heartbeat connection exists only during SellAll.
local sellPerfSerial = 0
local function SellAllWithDiagnostics(source, manualRequest, onlyNames)
    if sellBusy then return false, 0, 0, "Another Merchant sale is already running" end
    sellBusy = true

    -- Preserve the original automatic behavior if its toggles are disabled.
    -- Explicit manual sales still receive the standard SellPerf measurements.
    if not manualRequest and not (_config and _config:Get("FarmEnabled") and _config:Get("AutoSell")) then
        local ok, sold, types, failed, reason = pcall(function() return _inventory:SellAll(false) end)
        sellBusy = false
        if not ok then error(sold, 0) end
        return sold, types, failed, reason
    end

    sellPerfSerial = sellPerfSerial + 1
    local id = sellPerfSerial
    local sampleCount, over50ms, over100ms = 0, 0, 0
    local maxFrameSeconds, totalFrameSeconds = 0, 0
    local listening = true
    local heartbeatConnection = nil

    -- The sampler is best-effort and must never prevent a sale.
    pcall(function()
        heartbeatConnection = RunService.Heartbeat:Connect(function(dt)
            if not listening or type(dt) ~= "number" or dt < 0 then return end
            sampleCount = sampleCount + 1
            totalFrameSeconds = totalFrameSeconds + dt
            if dt > maxFrameSeconds then maxFrameSeconds = dt end
            if dt >= 0.05 then over50ms = over50ms + 1 end
            if dt >= 0.10 then over100ms = over100ms + 1 end
        end)
    end)

    moduleLog("INFO", ("[Farm][SellPerf] BEGIN id=%d source=%s"):format(id, tostring(source)))
    local startedAt = tick()
    local ok, sold, types, failed, reason = pcall(function()
        return _inventory:SellAll(manualRequest == true, onlyNames)
    end)
    local elapsedSeconds = math.max(0, tick() - startedAt)

    listening = false
    if heartbeatConnection then
        pcall(function() heartbeatConnection:Disconnect() end)
    end

    local avgFrameMs = sampleCount > 0 and (totalFrameSeconds * 1000 / sampleCount) or 0
    local message = ("[Farm][SellPerf] END id=%d source=%s ok=%s duration=%.3fs frames=%d avgFrame=%.1fms maxFrame=%.1fms slow50ms=%d slow100ms=%d"):format(
        id, tostring(source), tostring(ok), elapsedSeconds, sampleCount, avgFrameMs,
        maxFrameSeconds * 1000, over50ms, over100ms
    )
    -- Slow frames are correlation evidence, not proof that SellAll caused them.
    moduleLog((not ok or over100ms > 0) and "WARN" or "INFO", message)
    sellBusy = false
    if not ok then error(sold, 0) end
    return sold, types, failed, reason
end

-- Halloween item allowlist comes from observed live YBA spawn labels, never a generic "event" substring.
local EVENT_CANDY = {
    ["Yellow Candy"] = true, ["Blue Candy"] = true,
    ["Green Candy"] = true, ["Red Candy"] = true,
}
local fastPickupFailed=0
local lastPromptAt=0
local pickupDiagLastLogAt=0
local pickupDiagFirstLog=true
-- One shared pickup policy for normal Item Farm, Event Farm, Auto Prestige
-- restocks and Stand Farm restocks. Ownership guards and inventory confirmation
-- remain identical; only the validated fast timing preset is shared.
local function pickupFastEnabled(_restockGuard)
    return _config and _config:Get("FastPickupEnabled")==true
end
local function notePickupResult(fast,confirmed,name)
    if not fast then return end
    if confirmed then fastPickupFailed=0;return end
    fastPickupFailed=fastPickupFailed+1
    if fastPickupFailed>=3 then
        -- A prompt can fail because the item despawned, was taken by another
        -- player, or has not replicated. Preserve the owner's opt-in setting:
        -- only the UI toggle may disable Fast Pickup. Inventory confirmation,
        -- per-prompt dispatch gap and the normal cycle retry limits remain.
        moduleLog("WARN","[PickupTune] 3 unconfirmed pickups; Fast Pickup remains enabled (user-controlled). Last item="..tostring(name))
        fastPickupFailed=0
    end
end
local function eventModeEnabled()
    return _config and _config:Get("EventItemsFarmEnabled") == true
end
-- StandFarmEnabled is a persistent INTENT: StandFarm logs "remains ON while Item Farm owns
-- collection". Stand only owns the character when Item Farm is OFF, so Item Farm hops and
-- Jack checkpoints must not be blocked by the saved intent alone.
local function standOwnsCollection()
    return _config ~= nil and _config:Get("StandFarmEnabled") == true
        and _config:Get("FarmEnabled") ~= true
end
local function eventModeReady()
    return eventModeEnabled() and not stopRequested
        and _config:Get("FarmEnabled") ~= true
        and not _config:Get("AutoPrestige")
        and not _config:Get("StandFarmEnabled")
        and not _config:Get("QuestFarmEnabled")
        and not _config:Get("NPCFarmEnabled")
        and not restockBusy and not prestigeSaleBusy
        and not manualSellBusy and not sellBusy
        and not prestigePending()
end

function Farm:Init(Modules)
    if Modules.TaskManager and type(Modules.TaskManager.Scope)=="function" then taskScope=Modules.TaskManager:Scope("Farm") end
    _modules = Modules
    _runtimeLog = Modules.RuntimeLog
    _config    = Modules.Config
    _inventory = Modules.Inventory
    _movement  = Modules.Movement
    _serverHop = Modules.ServerHop
    _webhook   = Modules.Webhook
    _halloween = Modules.HalloweenExchange
    _ui = Modules.UI
    moduleLog("INFO", "[Farm] Build PICKUP-TUNE-20261201-R5-MIH-MONEY-FARM; shared Fast Pickup and guarded MIH cash collection")
end

-- Config change detection
local function updateConfigSnapshot()
    lastSellItemsSnapshot = {}
    local sellItems = _config:GetSellItems()
    for k, v in pairs(sellItems) do
        lastSellItemsSnapshot[k] = v
    end
end

local function hasConfigChanged()
    if lastSellItemsSnapshot == nil then
        updateConfigSnapshot()
        return false
    end
    local current = _config:GetSellItems()
    for k, v in pairs(current) do
        if lastSellItemsSnapshot[k] ~= v then
            return true
        end
    end
    return false
end

-- Hooks & bypasses
local function ApplyHooks()
    local env = getgenv and getgenv() or _G
    local currentJob=tostring(game.JobId)
    local priorJob=tostring(env.__WhiteHubFarmDiagJobId or "none")
    local hookFlag=env.__WhiteHubFarmHooksApplied==true
    moduleLog("INFO",("[Farm][HopDiag] job=%s priorJob=%s hookFlagAtBoot=%s fastPickup=%s runtime=%s"):format(
        currentJob,priorJob,tostring(hookFlag),
        tostring(_config and _config:Get("FastPickupEnabled")==true),
        tostring(env.__WhiteHubRuntimeId or "unknown")))
    if priorJob~="none" and priorJob~=currentJob and hookFlag then
        moduleLog("WARN","[Farm][HopDiag] Hook marker survived a server change; hook validity is UNVERIFIED in this game instance")
    end
    env.__WhiteHubFarmDiagJobId=currentJob
    if env.__WhiteHubFarmHooksApplied then return end
    env.__WhiteHubFarmHooksApplied = true

    pcall(function()
        local oldMag
        oldMag = hookmetamethod(Vector3.new(), "__index", newcclosure(function(self, index)
            local src = tostring(getcallingscript())
            if not checkcaller() and index == "magnitude" and src == "ItemSpawn" then return 0 end
            return oldMag(self, index)
        end))
    end)
    pcall(function()
        local oldNc
        oldNc = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
            local args = {...}
            if not checkcaller() and rawequal(self.Name, "Returner") and rawequal(args[1], "idklolbrah2de") then
                return "  ___XP DE KEY"
            end
            return oldNc(self, ...)
        end))
    end)
end

local function ApplyCrashBypass()
    -- A/B diagnostic only. Set BEFORE the dev loader in a fresh client session.
    local env = getgenv and getgenv() or _G
    if env.WhiteHubDevSkipCrashBypass == true then
        moduleLog("WARN", "[Farm][ClientFXTest] FunctionLibrary.pcall hook skipped by DEV flag (fresh-session A/B test).")
        return
    end
    task.delay(3, function()
        pcall(function()
            local Modules = ReplicatedStorage:WaitForChild("Modules", 10)
            if not Modules then return end
            local FuncLib = require(Modules:WaitForChild("FunctionLibrary", 10))
            if not FuncLib or type(FuncLib) ~= "table" then return end
            local OldPcall = FuncLib.pcall
            if type(OldPcall) ~= "function" then return end
            FuncLib.pcall = function(...)
                local f = ...
                if type(f) == "function" and #getupvalues(f) == 11 then return end
                return OldPcall(...)
            end
        end)
    end)
end

local function ApplyAntiAfk()
    pcall(function()
        local connection = Player.Idled:Connect(function()
            game:GetService("VirtualUser"):ClickButton2(Vector2.new())
        end)
        table.insert(runtimeConnections, connection)
    end)
end

local function SkipLoadingScreen()
    task.wait(1)
    pcall(function()
        if not Player.PlayerGui:FindFirstChild("HUD") then
            local HUD = ReplicatedStorage.Objects.HUD:Clone()
            HUD.Parent = Player.PlayerGui
        end
    end)
    task.spawn(function()
        pcall(function() Player.PlayerGui:WaitForChild("LoadingScreen1", 5):Destroy() end)
        task.wait(.5)
        pcall(function() Player.PlayerGui:WaitForChild("LoadingScreen", 5):Destroy() end)
        pcall(function() Workspace.LoadingScreen.Song:Destroy() end)
    end)
end

-- Item detection
local function GetItemInfo(model)
    if not (model and model:IsA("Model") and model.Parent and model.Parent.Name == "Items") then return nil end
    local pp = model.PrimaryPart
    if not pp then return nil end
    local prompt
    for _, v in pairs(model:GetChildren()) do
        if v:IsA("ProximityPrompt") and v.MaxActivationDistance ~= 0 then prompt = v break end
    end
    if not prompt then return nil end
    return { Name = prompt.ObjectText, ProximityPrompt = prompt, Position = pp.Position, Model = model }
end

local function InitItemDetection()
    pcall(function()
        local spawns = Workspace:WaitForChild("Item_Spawns", 15)
        if spawns then ItemSpawnFolder = spawns:WaitForChild("Items", 15) end
    end)
    if not ItemSpawnFolder then
        pcall(function()
            local spawns = Workspace:FindFirstChild("Item_Spawns")
            if spawns then ItemSpawnFolder = spawns:FindFirstChild("Items") end
        end)
    end
    if not ItemSpawnFolder then
        moduleLog("WARN", "[Farm] ERROR: Item_Spawns/Items folder not found.")
        return
    end
    moduleLog("INFO", "[Farm] Item_Spawns/Items folder found.")
    detectionEpoch = detectionEpoch + 1
    local epoch = detectionEpoch
    local function detect(model, announce)
        if not model:IsA("Model") then return end
        -- Start listening earlier only in explicit fast mode; keep full prompt/inventory validation.
        if announce then task.wait(pickupFastEnabled() and 0.55 or 1) end
        local deadline = tick() + 2
        -- Initial items keep their original immediate scan; new spawns settle first.
        while epoch == detectionEpoch and model.Parent == ItemSpawnFolder do
            local info = GetItemInfo(model)
            if info then
                SpawnedItems[model] = info
                if announce then moduleLog("INFO", "[Farm] Item detected: " .. info.Name) end
                return
            end
            if tick() >= deadline then return end
            task.wait(0.03)
        end
    end
    for _, model in pairs(ItemSpawnFolder:GetChildren()) do
        pcall(function()
            if model:IsA("Model") then
                task.spawn(function() pcall(detect, model, false) end)
            end
        end)
    end
    local connection = ItemSpawnFolder.ChildAdded:Connect(function(model)
        task.spawn(function() pcall(detect, model, true) end)
    end)
    table.insert(runtimeConnections, connection)
end

function Farm:HasSpawn(name)
    if type(name)~="string" or name=="" or not ItemSpawnFolder then return false end
    -- Use the same live spawn + prompt validation as the real collector.
    for _,model in ipairs(ItemSpawnFolder:GetChildren()) do
        local info=GetItemInfo(model)
        if info and info.Name==name then
            SpawnedItems[model]=info
            return true
        end
    end
    for model,info in pairs(SpawnedItems) do
        if info and info.Name==name and model and model.Parent==ItemSpawnFolder then
            local refreshed=GetItemInfo(model)
            if refreshed and refreshed.Name==name then
                SpawnedItems[model]=refreshed
                return true
            end
        end
    end
    return false
end

local SAFE_SPOT = CFrame.new(978, -42, -49)

local function CollectItem(itemInfo, index, restockGuard, collectionMode)
    local character = Player.Character
    local function allowed()
        if Player.Character ~= character then return false end
        if restockGuard then return restockGuard() end
        if collectionMode == "event" then
            return eventModeReady() and itemInfo and EVENT_CANDY[itemInfo.Name] == true
        end
        return _config:Get("FarmEnabled") and not eventModeEnabled() and not stopRequested
    end
    if not allowed() then return false end

    local hrp = _movement:GetCharacter("HumanoidRootPart")
    if not hrp or not itemInfo or not itemInfo.Model or not itemInfo.Model.Parent then
        SpawnedItems[index] = nil
        return false
    end
    if _inventory:HasMax(itemInfo.Name) then
        SpawnedItems[index] = nil
        return false
    end

    local fast=pickupFastEnabled(restockGuard)
    local beforeCount = _inventory:Count(itemInfo.Name)
    local model = itemInfo.Model or index
    local started, bv, requests = tick(), nil, 0
    -- Lightweight passive timings, only logged occasionally in Fast Pickup mode.
    local timing={setupMs=0,settleMs=0,gapMs=0,dispatchMs=0,verifyMs=0,
        cleanupMs=0,dispatchResult="not-attempted"}
    local ok, collected = pcall(function()
        local setupAt=tick()
        bv = _movement:Freeze()
        if restockGuard then restockFreeze = bv end
        _movement:SetNoclip(true)
        _movement:Teleport(CFrame.new(itemInfo.Position.X, itemInfo.Position.Y - 25, itemInfo.Position.Z))
        timing.setupMs=math.floor((tick()-setupAt)*1000+0.5)
        local settlingAt=tick()
        task.wait(fast and 0.26 or 0.35)
        timing.settleMs=math.floor((tick()-settlingAt)*1000+0.5)
        local function fire()
            if not allowed() or not model.Parent or not itemInfo.ProximityPrompt.Parent then return false end
            -- Never fire twice; even the fast preset has a minimum dispatch gap.
            if fast then
                local gapAt=tick()
                local remaining=0.75-(tick()-lastPromptAt)
                if remaining>0 then task.wait(remaining) end
                timing.gapMs=math.floor((tick()-gapAt)*1000+0.5)
                if not allowed() or not model.Parent then return false end
            end
            requests = requests + 1
            lastPromptAt=tick()
            local firedAt=tick()
            local fired, result = pcall(fireproximityprompt, itemInfo.ProximityPrompt)
            timing.dispatchMs=math.floor((tick()-firedAt)*1000+0.5)
            timing.dispatchResult=fired and (result~=false and "ok" or "false") or "exception"
            return fired and result ~= false
        end
        if not fire() then return false end
        local verifyAt=tick()
        local deadline, disappeared = tick() + 1.5, nil
        while tick() < deadline and allowed() do
            if _inventory:Count(itemInfo.Name) > beforeCount then
                timing.verifyMs=math.floor((tick()-verifyAt)*1000+0.5)
                return true
            end
            if not model.Parent then
                disappeared = disappeared or tick()
                -- Give a removed spawn a replication grace, but never call a
                -- competitor's pickup our own successful acquisition.
                if tick() - disappeared >= 0.35 then break end
            end
            task.wait(fast and 0.075 or 0.1)
        end
        timing.verifyMs=math.floor((tick()-verifyAt)*1000+0.5)
        return _inventory:Count(itemInfo.Name) > beforeCount
    end)
    local cleanupAt=tick()
    if bv then pcall(function() _movement:Unfreeze(bv) end) end
    if restockFreeze == bv then restockFreeze = nil end
    -- Event cancellation still restores the real character to the safe spot.
    -- Collection ownership remains serialized by collectBusy.
    if hrp.Parent and (allowed() or (not restockGuard and Player.Character == character and (collectionMode == "event" or eventModeEnabled()))) then
        pcall(function() _movement:Teleport(SAFE_SPOT) end)
    end
    if allowed() then task.wait(fast and 0.10 or 0.15) end
    pcall(function() _movement:SetNoclip(false) end)
    timing.cleanupMs=math.floor((tick()-cleanupAt)*1000+0.5)
    if fast and (pickupDiagFirstLog or tick()-pickupDiagLastLogAt>=12) then
        pickupDiagFirstLog=false
        pickupDiagLastLogAt=tick()
        moduleLog("INFO",("[Farm][PickupDiag] job=%s item=%s confirmed=%s fast=%s totalMs=%d setupMs=%d settleMs=%d gapMs=%d dispatchMs=%d dispatch=%s verifyMs=%d cleanupMs=%d prompts=%d"):format(
            tostring(game.JobId),tostring(itemInfo.Name),tostring(ok and collected),
            tostring(fast),math.floor((tick()-started)*1000+0.5),
            timing.setupMs,timing.settleMs,timing.gapMs,timing.dispatchMs,
            timing.dispatchResult,timing.verifyMs,timing.cleanupMs,requests))
    end
    if not allowed() then return false end
    if not ok then error("Item collection operation failed after cleanup", 0) end

    if ok and collected then
        notePickupResult(fast,true,itemInfo.Name)
        SpawnedItems[index] = nil
        lastItemTime = tick()
        moduleLog("INFO", "[Farm] Collected: " .. itemInfo.Name)
        moduleLog("INFO", ("[Farm][PickupPerf] %s confirmed in %.3fs | prompts=%d"):format(itemInfo.Name, tick()-started, requests))
        return true
    end

    -- Keep a live item in the queue so a transient prompt failure can retry.
    if model and model.Parent then
        local refreshed = GetItemInfo(model)
        if refreshed then
            SpawnedItems[index] = refreshed
        else
            SpawnedItems[index] = nil
        end
    else
        SpawnedItems[index] = nil
    end
    notePickupResult(fast,false,itemInfo.Name)
    moduleLog(model and model.Parent and "WARN" or "INFO", "[Farm] Collection was not confirmed: " .. tostring(itemInfo.Name))
    return false
end

-- Avoid racing a manual Merchant sale against an in-flight pickup.
-- The collection operation may yield while moving or waiting for a prompt.
local function CollectItemFromCycle(itemInfo, index)
    collectBusy = true
    local ok, result = pcall(CollectItem, itemInfo, index)
    collectBusy = false
    if not ok then error(result, 0) end
    return result
end

-- Helper to check if we should skip hopping (based solely on UI toggle)
local function shouldSkipHop()
    local stay = _config:Get("StayInPrivateServer")
    if stay then
        moduleLog("INFO", "[Farm] StayInPrivateServer is ON – skipping all hops.")
        return true
    end
    return false
end

local function DoHop()
    if not _config:Get("FarmEnabled") or eventModeEnabled() or manualSellBusy then return end

    if shouldSkipHop() then
        moduleLog("INFO", "[Farm] DoHop aborted – skipping hop.")
        return
    end

    moduleLog("INFO", "[Farm] Server dry — selling, buying, then hopping...")
    if type(_serverHop.Prepare) == "function" then pcall(_serverHop.Prepare, _serverHop) end
    SellAllWithDiagnostics("server-hop")
    if manualSellBusy or stopRequested or not _config:Get("FarmEnabled") then return end
    _inventory:BuyLucky()
    if manualSellBusy or stopRequested or not _config:Get("FarmEnabled") then return end
    -- Do not hop immediately after Jack: allow a later safe checkpoint to
    -- observe updated candy/point state and process a separately armed reward.
    if runAutoHalloween and runAutoHalloween("farm-checkpoint") then return end
    if manualSellBusy or stopRequested or not _config:Get("FarmEnabled") then return end
    local hopRequested, hopReason = _serverHop:Hop(function()
        return not stopRequested and not manualSellBusy and _config:Get("FarmEnabled")
            and not _config:Get("AutoPrestige") and not standOwnsCollection()
    end)
    -- A refused hop (API error, no eligible server) must not stall a full dry timeout;
    -- retry in ~5s. A hop already in flight keeps the normal wait.
    if hopRequested == false and not tostring(hopReason):find("already busy", 1, true) then
        lastItemTime = tick() - math.max(0, NO_ITEM_TIMEOUT - 5)
    else
        lastItemTime = tick()
    end
end

local function SetupWebhookListener()
    local connection = Player.Backpack.ChildAdded:Connect(function(tool)
        if tool.Name == "Lucky Arrow" and _inventory:ShouldStopPhase1() then
            _webhook:SendLuckyFound(
                _inventory:Count("Lucky Arrow"),
                _inventory:GetLuckyStop(),
                _inventory:GetMoney()
            )
        end
    end)
    table.insert(runtimeConnections, connection)
end

local function startupFarmActive()
    if eventModeEnabled() then return eventModeReady() end
    return _config:Get("FarmEnabled") == true and not stopRequested
        and not _config:Get("AutoPrestige") and not standOwnsCollection()
        and not _config:Get("QuestFarmEnabled") and not _config:Get("NPCFarmEnabled")
        and not prestigePending()
end

local function Startup()
    SkipLoadingScreen()

    local waitTime = 0
    repeat
        task.wait(0.5)
        waitTime = waitTime + 0.5
        if waitTime > 30 then
            moduleLog("WARN", "[Farm] Timeout waiting for RemoteEvent — continuing anyway.")
            break
        end
    until _movement:GetCharacter("RemoteEvent")

    moduleLog("INFO", "[Farm] Character loaded.")
    pcall(function()
        _movement:GetCharacter("RemoteEvent"):FireServer("PressedPlay")
    end)

    if not startupFarmActive() then
        moduleLog("INFO", "[Farm] Skipping startup movement while item collection is inactive.")
        return
    end
    moduleLog("INFO", "[Farm] Teleporting to safe spot...")
    _movement:Teleport(SAFE_SPOT)
    task.wait(1)
    if not startupFarmActive() then return end
    _movement:FixCamera()

    local hrp = _movement:GetCharacter("HumanoidRootPart")
    if hrp then moduleLog("INFO", "[Farm] Position: " .. tostring(hrp.Position))
    else moduleLog("WARN", "[Farm] HumanoidRootPart not found.") end

    moduleLog("INFO", "[Farm] Waiting 5 seconds before starting farm loop...")
    task.wait(5)
end

local function shouldPauseCycle()
    return stopRequested or restockBusy or prestigeSaleBusy or manualSellBusy or prestigePending()
        or eventModeEnabled() or not _config:Get("FarmEnabled") or _config:Get("AutoPrestige")
end

-- Synchronous handoff from StandFarm. It never enables the normal phases,
-- sells/buys, changes persistent item filters, or hops with a result in flight.
function Farm:Restock(name, ownerActive, ownerKind, required, onDry, countMode, batchNames)
    local allowedNames = { ["Rokakaka"]=true, ["Mysterious Arrow"]=true,
        ["Rib Cage of The Saint's Corpse"]=true }
    if ownerKind=="stand" then allowedNames["Lucky Arrow"]=true end
    if ownerKind=="stand" and onDry~=nil and type(onDry)~="function" then
        return false,"Invalid Stand Farm dry-server callback"
    end
    local prestige=ownerKind=="prestige"
    local spawnedBatch=ownerKind=="stand" and countMode=="spawned-batch"
    if spawnedBatch then
        if type(batchNames)~="table" or #batchNames<1 or #batchNames>4 then
            return false,"Invalid Stand Farm spawned-consumable snapshot"
        end
        local seen,count={},0
        for index,itemName in pairs(batchNames) do
            count=count+1
            if type(index)~="number" or index%1~=0 or index<1 or index>#batchNames
                or not allowedNames[itemName] or seen[itemName] then
                return false,"Invalid Stand Farm spawned-consumable snapshot"
            end
            seen[itemName]=true
        end
        if count~=#batchNames then
            return false,"Invalid Stand Farm spawned-consumable snapshot"
        end
    end
    local sellableOnly = prestige and countMode == "sellable"
    local function itemCount()
        if sellableOnly and type(_inventory.CountSellable) == "function" then
            return _inventory:CountSellable(name)
        end
        return _inventory:Count(name)
    end
    if prestige then allowedNames[name]=(_inventory:GetMax(name) or 0)>0 and name~="Lucky Arrow" and name~="Lucky Stone Mask" end
    required=prestige and math.min(tonumber(required) or 1,_inventory:GetMax(name) or 1) or 1
    if required<1 or required>50 or required%1~=0 then return false,"Invalid restock amount" end
    if not allowedNames[name] or type(ownerActive) ~= "function" then return false, "Invalid restock request" end
    if restockBusy or manualSellBusy or sellBusy or prestigeSaleBusy or halloweenTradeBusy or stopRequested then return false, "Item Farm unavailable/busy" end
    restockBusy = true
    if prestige and not prestigeRestockModeLogged then
        prestigeRestockModeLogged=true
        moduleLog("INFO","[Farm][PrestigeRestock] Using the shared CollectItem path and Fast Pickup policy.")
    end
    local epoch, char, movementUsed = restockEpoch, Player.Character, false
    local function permitted()
        local humanoid = char and char:FindFirstChildWhichIsA("Humanoid")
        return epoch == restockEpoch and not stopRequested and ownerActive()
            and humanoid and humanoid.Health > 0
            and Player.Character == char and not _config:Get("FarmEnabled") and not eventModeEnabled()
            and ((prestige and _config:Get("AutoPrestige")==true and not _config:Get("StandFarmEnabled"))
                or (not prestige and _config:Get("StandFarmEnabled")==true and not _config:Get("AutoPrestige")))
            and not _config:Get("QuestFarmEnabled") and not _config:Get("NPCFarmEnabled")
    end
    local ok, success, reason = pcall(function()
        -- AutoPrestige restock has no wall-clock or attempt ceiling. It remains
        -- the single owner of collection until the requested inventory amount
        -- is confirmed, or the owner/character/mode is explicitly cancelled.
        local startedAt=tick()
        local lastProgressAt=startedAt
        local restockLogTag=prestige and "PrestigeRestock" or (ownerKind=="stand" and "StandRestock" or "Restock")
        local attempts,nextScan,nextStatusAt=0,0,startedAt+30
        local retryAfter={}
        local lastFailureLogAt=0
        local lastMatchingSpawnAt=startedAt
        local nextHopAttemptAt=startedAt+WHITEHUB_AUTOPRESTIGE_NO_SPAWN_HOP_AFTER
        local nextStandHopAttemptAt=startedAt+STAND_NO_SPAWN_HOP_AFTER

        if spawnedBatch then
            if not permitted() then return false,"Restock owner state changed" end
            if cycleBusy or startupBusy then return false,"Item Farm cycle is still busy" end
            local wanted={}
            for _,itemName in ipairs(batchNames) do wanted[itemName]=true end
            local snapshot={}
            if ItemSpawnFolder then
                -- Capture exactly the currently spawned recognized Stand Farm
                -- consumables before the next Stand roll; later spawns are for
                -- the next snapshot, not silently skipped by the stock threshold.
                for _,model in ipairs(ItemSpawnFolder:GetChildren()) do
                    local info=GetItemInfo(model)
                    if info and wanted[info.Name] then
                        SpawnedItems[model]=info
                        snapshot[#snapshot+1]={Index=model,ItemInfo=info}
                    end
                end
            end

            moduleLog("INFO",("[Farm][StandRestock] Spawned-consumable snapshot: %d live item(s)")
                :format(#snapshot))
            local confirmed,skipped,failed=0,0,0
            for _,entry in ipairs(snapshot) do
                if not permitted() then return false,"Restock owner state changed during spawned-consumable sweep" end
                local info,model=entry.ItemInfo,entry.Index
                if not model or not model.Parent or _inventory:HasMax(info.Name) then
                    skipped=skipped+1
                    SpawnedItems[model]=nil
                else
                    local acquired=false
                    for attempt=1,2 do
                        if not permitted() then return false,"Restock owner state changed during spawned-consumable sweep" end
                        if not model.Parent then break end
                        movementUsed=true
                        local before=_inventory:Count(info.Name)
                        local callOk,result=pcall(CollectItem,info,model,permitted)
                        local after=_inventory:Count(info.Name)
                        if after>before or (callOk and result==true) then
                            acquired=true
                            confirmed=confirmed+1
                            break
                        end
                        if not model.Parent then break end
                        if attempt<2 then task.wait(0.35) end
                    end
                    if not acquired and model.Parent then
                        failed=failed+1
                        moduleLog("WARN","[Farm][StandRestock] Snapshot pickup remains unconfirmed: "..tostring(info.Name))
                    end
                end
            end

            moduleLog(failed>0 and "WARN" or "INFO",
                ("[Farm][StandRestock] Snapshot sweep complete: confirmed=%d skipped=%d stillSpawned=%d")
                    :format(confirmed,skipped,failed))
            if failed>0 then
                return false,("%d spawned consumable(s) remain uncollected"):format(failed)
            end
            return true,("Spawned snapshot complete: %d collected, %d skipped"):format(confirmed,skipped)
        end

        local function requestStandHop(trigger,now)
            if ownerKind~="stand" or now<nextStandHopAttemptAt then return nil end
            local finalCount=itemCount()
            if finalCount>=required then return "STOCK_CONFIRMED" end
            nextStandHopAttemptAt=now+STAND_HOP_RETRY_INTERVAL
            if type(onDry)~="function" then
                moduleLog("WARN","[Farm][StandRestock] "..tostring(trigger).."; ServerHop callback unavailable. Staying here and retrying.")
                lastProgressAt=now
                return "STAND_HOP_RETRY"
            end
            moduleLog("WARN",("[Farm][StandRestock] %s for %s (%d/%d); requesting an early shared ServerHop.")
                :format(tostring(trigger),tostring(name),finalCount,required))
            local callbackOk,callbackResult,callbackReason=pcall(onDry,finalCount,required,now-startedAt)
            if callbackOk and callbackResult=="STOCK_CONFIRMED" then return "STOCK_CONFIRMED" end
            if callbackOk and callbackResult=="STAND_TRANSFER_REQUESTED" then return "STAND_TRANSFER_REQUESTED" end
            -- No destination, queue support, private-server guard or callback
            -- failure must not stop the owner. Continue using this server and
            -- retry the shared ServerHop on the next interval.
            lastProgressAt=now
            if not callbackOk then
                moduleLog("WARN","[Farm][StandRestock] ServerHop callback failed; staying in this server: "..tostring(callbackResult))
            else
                moduleLog("WARN","[Farm][StandRestock] ServerHop not accepted; staying in this server: "..tostring(callbackReason or callbackResult or "unknown reason"))
            end
            return "STAND_HOP_RETRY"
        end

        while permitted() do
            local currentCount=itemCount()
            if currentCount>=required then
                moduleLog("INFO",("[Farm][%s] Stock confirmed: %s %d/%d after %d attempt(s), %.1fs")
                    :format(restockLogTag,tostring(name),currentCount,required,attempts,tick()-startedAt))
                return true,"Stock confirmed"
            end

            local now=tick()
            if not cycleBusy and not startupBusy then
                -- Refresh from the existing detection source: phase filters may
                -- have removed previously cached items which are still alive.
                if ItemSpawnFolder and now>=nextScan then
                    nextScan=now+1
                    local matchingSpawnCount=0
                    for _,model in ipairs(ItemSpawnFolder:GetChildren()) do
                        local info=GetItemInfo(model)
                        if info and info.Name==name then
                            matchingSpawnCount=matchingSpawnCount+1
                            SpawnedItems[model]=info
                        elseif SpawnedItems[model] and SpawnedItems[model].Name==name then
                            -- Drop stale entries whose prompt/primary part vanished.
                            SpawnedItems[model]=nil
                            retryAfter[model]=nil
                        end
                    end
                    if matchingSpawnCount>0 then lastMatchingSpawnAt=now end
                end

                local candidate,index
                for key,info in pairs(SpawnedItems) do
                    if info and info.Name==name and info.Model and info.Model.Parent then
                        local refreshed=GetItemInfo(info.Model)
                        if refreshed and refreshed.Name==name then
                            SpawnedItems[key]=refreshed
                            if (retryAfter[key] or 0)<=now then
                                candidate,index=refreshed,key
                                break
                            end
                        else
                            SpawnedItems[key]=nil
                            retryAfter[key]=nil
                        end
                    elseif info and info.Name==name then
                        SpawnedItems[key]=nil
                        retryAfter[key]=nil
                    end
                end

                if candidate then
                    attempts=attempts+1
                    movementUsed=true
                    local beforeCount=itemCount()
                    local callOk,collectResult=pcall(CollectItem,candidate,index,permitted)
                    local afterCount=itemCount()
                    if afterCount>=required then
                        moduleLog("INFO",("[Farm][%s] %s confirmed after pickup %d/%d")
                            :format(restockLogTag,tostring(name),afterCount,required))
                        return true,"Stock confirmed"
                    elseif afterCount>beforeCount then
                        lastProgressAt=tick()
                        retryAfter[index]=nil
                        local restockTag=prestige and "PrestigeRestock" or "StandRestock"
                        moduleLog("INFO",("[Farm][%s] Partial stock: %s %d/%d")
                            :format(restockTag,tostring(name),afterCount,required))
                    else
                        -- Keep trying indefinitely, but cool down this exact
                        -- spawn so a bad/contested prompt is never hammered.
                        retryAfter[index]=tick()+3
                        if not callOk and tick()-lastFailureLogAt>=15 then
                            lastFailureLogAt=tick()
                            moduleLog("WARN","[Farm]["..restockLogTag.."] Pickup attempt failed; will retry after cooldown: "..tostring(collectResult))
                        end
                    end
                end
            end

            if ownerKind=="stand" and ItemSpawnFolder
                and now-lastMatchingSpawnAt>=STAND_NO_SPAWN_HOP_AFTER
                and now>=nextStandHopAttemptAt then
                local action=requestStandHop(
                    ("no valid %s spawn for %.0fs"):format(tostring(name),now-lastMatchingSpawnAt),now)
                if action=="STOCK_CONFIRMED" then return true,"Stock confirmed" end
                if action=="STAND_TRANSFER_REQUESTED" then return false,"STAND_TRANSFER_REQUESTED" end
            end

            if ownerKind=="stand" and now-lastProgressAt>=STAND_NO_PROGRESS_HOP_AFTER
                and now>=nextStandHopAttemptAt then
                local action=requestStandHop(
                    ("no confirmed inventory progress for %.0fs"):format(now-lastProgressAt),now)
                if action=="STOCK_CONFIRMED" then return true,"Stock confirmed" end
                if action=="STAND_TRANSFER_REQUESTED" then return false,"STAND_TRANSFER_REQUESTED" end
            end

            if prestige and now-lastMatchingSpawnAt>=WHITEHUB_AUTOPRESTIGE_NO_SPAWN_HOP_AFTER
                and now>=nextHopAttemptAt then
                nextHopAttemptAt=now+WHITEHUB_AUTOPRESTIGE_NO_SPAWN_HOP_AFTER
                local currentCount=itemCount()
                local runtime=_modules and _modules.AutoPrestigeRuntime
                moduleLog("WARN",("[Farm][PrestigeRestock] No valid %s spawn for %.0fs; requesting a different server (%d/%d stock).")
                    :format(tostring(name),now-lastMatchingSpawnAt,currentCount,required))
                if runtime and type(runtime.HopAndResume)=="function" then
                    local hopped,hopReason=runtime:HopAndResume("restock",name,currentCount,required,permitted)
                    if hopped then
                        moduleLog("INFO","[Farm][PrestigeRestock] Owned hop queued; Auto Prestige and restock will resume on arrival.")
                        return false,"AP_TRANSFER_REQUESTED"
                    end
                    moduleLog("WARN","[Farm][PrestigeRestock] Server hop unavailable; continuing to wait here: "..tostring(hopReason))
                else
                    moduleLog("WARN","[Farm][PrestigeRestock] AutoPrestige transfer runtime API is unavailable; continuing to wait.")
                end
            end

            if tick()>=nextStatusAt then
                nextStatusAt=tick()+30
                local noSpawnFor=math.max(0,tick()-lastMatchingSpawnAt)
                moduleLog("INFO",("[Farm][PrestigeRestock] Still waiting for %s: %d/%d stock, %d attempt(s), %.0fs elapsed; no valid spawn %.0fs; server hop at %.0fs without a spawn.")
                    :format(tostring(name),itemCount(),required,attempts,tick()-startedAt,
                        noSpawnFor,math.max(0,WHITEHUB_AUTOPRESTIGE_NO_SPAWN_HOP_AFTER-noSpawnFor)))
            end
            task.wait(0.25)
        end

        return false,"Restock owner state changed"
    end)
    if restockFreeze then pcall(function() _movement:Unfreeze(restockFreeze) end) end
    if movementUsed then pcall(function() _movement:SetNoclip(false) end) end
    restockFreeze, restockBusy = nil, false
    if not ok then return false, "Restock collection failed; nothing consumed" end
    if success then return true, reason end
    if spawnedBatch then return false, reason or "Spawned-consumable sweep did not complete" end

    -- Preserve the actual cancellation cause. Stand Farm can safely recover a
    -- death/respawn, while mode changes and explicit user cancellation remain
    -- real owner-stop conditions.
    if Player.Character ~= char then return false, "CHARACTER_CHANGED" end
    local humanoid = char and char:FindFirstChildWhichIsA("Humanoid")
    if not humanoid or humanoid.Health <= 0 then return false, "CHARACTER_DEAD" end
    if epoch ~= restockEpoch then return false, "RESTOCK_INVALIDATED" end
    if stopRequested then return false, "ITEM_FARM_STOPPED" end
    local ownerOk, ownerStillActive = pcall(ownerActive)
    if not ownerOk or not ownerStillActive then return false, "RESTOCK_OWNER_INACTIVE" end
    if _config:Get("FarmEnabled") or eventModeEnabled() then return false, "CONFLICTING_FARM_MODE" end
    if _config:Get("StandFarmEnabled") ~= true or _config:Get("AutoPrestige")
        or _config:Get("QuestFarmEnabled") or _config:Get("NPCFarmEnabled") then
        return false, "FARM_MODE_CHANGED"
    end
    return false, "RESTOCK_CANCELLED"
end

-- Jack exchange toggles are independent of which item-collection mode is
-- active. Turn-in is remote-only; purchases retain their guarded movement path.
-- Keep transactions serialized with the Farm worker.
runAutoHalloween=function(source)
    if not (_halloween and _config) or halloweenTradeBusy or collectBusy or manualSellBusy
        or sellBusy or restockBusy or prestigeSaleBusy or startupBusy or stopRequested
        or prestigePending() then return false end
    if standOwnsCollection() or _config:Get("QuestFarmEnabled")
        or _config:Get("NPCFarmEnabled") or _config:Get("AutoPrestige") then return false end
    if source=="event-farm" and not eventModeReady() then return false end
    if source=="farm-checkpoint" and
        (_config:Get("FarmEnabled")~=true or eventModeEnabled()) then return false end
    if source=="auto-idle" and
        (_config:Get("FarmEnabled")==true or eventModeEnabled()) then return false end
    local turnIn=_config:Get("HalloweenAutoTurnIn")==true
        and (_halloween:GetCandyTotal() or 0)>0
        and type(_halloween.TurnInPlan)=="function" and _halloween:TurnInPlan()==true
    local canBuyLucky=false
    if not turnIn and _config:Get("HalloweenAutoBuyLucky")==true
        and type(_halloween.LuckyBuyReadiness)=="function"
        and type(_halloween.BuyLuckyArrow)=="function" then
        canBuyLucky=_halloween:LuckyBuyReadiness()==true
    end
    local canBuy=false
    if not turnIn and not canBuyLucky and _config:Get("HalloweenAutoBuy")==true
        and type(_halloween.AutoBuyReadiness)=="function" then
        canBuy=_halloween:AutoBuyReadiness()==true
    end
    if not turnIn and not canBuyLucky and not canBuy then return false end
    -- Event points vanish on departure: never hop during the cooldown if an
    -- authorized, affordable purchase (or a full candy delivery) is ready.
    if tick()-lastHalloweenAttemptAt<35 then
        lastItemTime=tick()
        return true
    end

    halloweenTradeBusy=true
    lastHalloweenAttemptAt=tick()
    moduleLog("INFO","[JackAuto] Starting guarded "..(turnIn and "candy turn-in" or (canBuyLucky and "Lucky Arrow purchase" or "one-shot reward")).." from "..source)
    local ok,success,message
    if turnIn then
        ok,success,message=pcall(_halloween.TurnInCandy,_halloween,source)
        moduleLog(ok and success and "INFO" or "WARN",
            "[JackAuto][TurnIn] "..tostring(ok and message or "Trade exception; inspect Halloween Console"))
        -- If a reward was explicitly armed, permit the NEXT checkpoint to
        -- attempt it after a 10s cooldown instead of hopping while armed.
        -- Do not click the next shop page in the same dialogue transaction.
        if ok and success and (_config:Get("HalloweenAutoBuy")==true
            or _config:Get("HalloweenAutoBuyLucky")==true) then
            lastHalloweenAttemptAt=tick()-25
        end
    elseif canBuyLucky then
        -- Lucky Arrow auto-buy is a persistent opt-in; each purchase is verified by Jack's
        -- balance or the received Tool, and any unverified result locks buying until reload.
        ok,success,message=pcall(_halloween.BuyLuckyArrow,_halloween,source)
        moduleLog(ok and success and "INFO" or "WARN",
            "[JackAuto][BuyLucky] "..tostring(ok and message or "Purchase exception; no retry"))
        if ok and success then lastHalloweenAttemptAt=tick()-25 end
    else
        -- Consume exactly one buy authorization BEFORE any network/UI action.
        -- An uncertain purchase must never be retried automatically.
        _config:Set("HalloweenAutoBuy",false)
        if _ui and _ui.SetToggleValue then
            _ui:SetToggleValue("Auto Buy Selected Reward (once)",false)
        end
        ok,success,message=pcall(_halloween.BuySelectedReward,_halloween,source)
        moduleLog(ok and success and "INFO" or "WARN",
            "[JackAuto][Buy] "..tostring(ok and message or "Purchase exception; no retry"))
    end
    halloweenTradeBusy=false
    lastItemTime=tick()
    return true
end

-- An independent MODE of this worker, not a second competing movement loop.
-- Reuses the original pickup path, inventory confirmation, and SAFE_SPOT cleanup.
-- Never calls SellAll, BuyLucky, the Merchant, or normal phase completion.
local function runEventCycle()
    moduleLog("INFO", "[EventFarm] Candy-only collection started: Yellow/Blue/Green/Red Candy.")
    lastItemTime = tick()
    local nextScan, nextAttempt = 0, {}
    local lastWaiting = false
    while eventModeReady() do
        local now = tick()
        if ItemSpawnFolder and now >= nextScan then
            nextScan = now + 1
            -- Normal phases can discard their cached items; rescan actual live spawns.
            for _, model in ipairs(ItemSpawnFolder:GetChildren()) do
                local info = GetItemInfo(model)
                if info and EVENT_CANDY[info.Name] then
                    SpawnedItems[model] = info
                end
            end
        end
        local snapshot = {}
        for model, info in pairs(SpawnedItems) do
            if EVENT_CANDY[info.Name] and info.Model and info.Model.Parent
                and (nextAttempt[model] or 0) <= now then
                snapshot[#snapshot + 1] = {Index=model, ItemInfo=info}
            end
        end
        for _, entry in ipairs(snapshot) do
            if not eventModeReady() then break end
            local item = entry.ItemInfo
            -- Unknown candy caps must never be fabricated; confirmation is inventory-only.
            if not _inventory:HasMax(item.Name) then
                local ok, confirmed = pcall(CollectItem, item, entry.Index, nil, "event")
                if not ok then
                    moduleLog("WARN", "[EventFarm] Pickup failed: "..tostring(item.Name))
                end
                if not ok or not confirmed then
                    -- Prevent spamming a failing prompt or full unknown-cap inventory.
                    nextAttempt[entry.Index] = tick() + 8
                else
                    nextAttempt[entry.Index] = nil
                    lastWaiting = false
                end
            end
        end
        if not eventModeReady() then break end
        -- Check immediately after the pickup batch, not just when the server is dry.
        -- A full inventory can be delivered remotely, then spent before a hop.
        local jackTradeAttempted=false
        if _halloween and eventModeReady() then
            jackTradeAttempted=runAutoHalloween("event-farm")
        end
        if not eventModeReady() then break end
        if not jackTradeAttempted and tick() - lastItemTime > NO_ITEM_TIMEOUT then
            if shouldSkipHop() then
                if not lastWaiting then
                    moduleLog("INFO", "[EventFarm] No confirmed candy for 20s; staying in private server.")
                    lastWaiting = true
                end
                lastItemTime = tick()
            else
                moduleLog("INFO", "[EventFarm] Server dry; hopping without selling or buying.")
                local hopRequested, hopReason = _serverHop:Hop(function() return eventModeReady() end)
                if hopRequested == false and not tostring(hopReason):find("already busy", 1, true) then
                    lastItemTime = tick() - math.max(0, NO_ITEM_TIMEOUT - 5)
                else
                    lastItemTime = tick()
                end
            end
        end
        task.wait(0.7)
    end
    moduleLog("INFO", "[EventFarm] Candy-only collection paused/stopped.")
end

local function runCycle()
    lastItemTime = tick()
    _config:SetMany({ Phase1Notified = false, Phase3Notified = false })
    local lastWaitMessage
    local function logWait(message)
        if message ~= lastWaitMessage then moduleLog("INFO", message); lastWaitMessage=message end
    end

    -- ===== PHASE 1 =====
    moduleLog("INFO", "[Farm] >>> Phase 1 started — farming normally.")
    while not stopRequested and _config:Get("FarmEnabled") and not _config:Get("AutoPrestige")
      and not _inventory:ShouldStopPhase1() do
        local snapshot = {}
        for idx, info in pairs(SpawnedItems) do
            table.insert(snapshot, {Index=idx, ItemInfo=info})
        end

        for _, entry in ipairs(snapshot) do
            if shouldPauseCycle() or _inventory:ShouldStopPhase1() then break end
            CollectItemFromCycle(entry.ItemInfo, entry.Index)
        end

        if shouldPauseCycle() then return end
        -- Normal Item Farm can turn in candy or buy a selected reward at a
        -- safe point between completed pickups, without Event Items Farm.
        runAutoHalloween("farm-checkpoint")
        if shouldPauseCycle() then return end

        local elapsed = tick() - lastItemTime
        if elapsed > NO_ITEM_TIMEOUT then
            if not _inventory:ShouldStopPhase1() then DoHop() end
        elseif #snapshot == 0 then
            logWait("[Farm] Waiting for items... (" .. math.max(0, math.floor(NO_ITEM_TIMEOUT - elapsed)) .. "s until hop)")
        end
        task.wait(1)
    end

    -- A pause/prestige transition is not a completed phase.
    if shouldPauseCycle() then return end

    SellAllWithDiagnostics("phase-1")
    if shouldPauseCycle() then return end
    _inventory:BuyLucky()
    if shouldPauseCycle() then return end
    moduleLog("INFO", "[Farm] >>> Phase 1 complete.")

    -- ===== PHASE 2 =====
    local keepItems = _inventory:GetKeepItems()
    if #keepItems > 0 then
        if not _config:Get("Phase1Notified") then
            _webhook:SendPhase1Complete(_inventory:Count("Lucky Arrow"), _inventory:GetLuckyStop(), _inventory:GetMoney())
            _config:Set("Phase1Notified", true)
        end

        moduleLog("INFO", "[Farm] >>> Phase 2 started — farming keep-items: " .. table.concat(keepItems, ", "))
        while not stopRequested and _config:Get("FarmEnabled") and not _config:Get("AutoPrestige")
          and not _inventory:AllKeepItemsFull() do
            local snapshot = {}
            for idx, info in pairs(SpawnedItems) do
                local isKeep = _config:GetSellItem(info.Name) == false
                if isKeep and not _inventory:HasMax(info.Name) then
                    table.insert(snapshot, {Index=idx, ItemInfo=info})
                elseif not isKeep then
                    SpawnedItems[idx] = nil
                end
            end

            for _, entry in ipairs(snapshot) do
                if shouldPauseCycle() or _inventory:AllKeepItemsFull() then break end
                CollectItemFromCycle(entry.ItemInfo, entry.Index)
            end

            if shouldPauseCycle() then return end
            runAutoHalloween("farm-checkpoint")
            if shouldPauseCycle() then return end

            local elapsed = tick() - lastItemTime
            if elapsed > NO_ITEM_TIMEOUT then
                if not _inventory:AllKeepItemsFull() then
                    moduleLog("INFO", "[Farm] Phase 2 — server dry, hopping...")
                    DoHop()
                end
            elseif #snapshot == 0 then
                logWait("[Farm] Waiting for keep-items... (" .. math.max(0, math.floor(NO_ITEM_TIMEOUT - elapsed)) .. "s until hop)")
            end
            task.wait(1)
        end

        if shouldPauseCycle() then return end
        moduleLog("INFO", "[Farm] >>> Phase 2 complete — all keep-items maxed.")
    else
        moduleLog("INFO", "[Farm] >>> No keep-items configured — skipping Phase 2.")
    end

    if shouldPauseCycle() then return end

    -- ===== PHASE 3 =====
    if not _config:Get("Phase3Notified") then
        moduleLog("INFO", "[Farm] Sending 'All farming complete' webhook...")
        _webhook:SendAllComplete(_inventory:Count("Lucky Arrow"), _inventory:GetLuckyStop(), _inventory:GetMoney())
        _config:Set("Phase3Notified", true)
    end

    moduleLog("INFO", "[Farm] >>> Phase 3 — idle; collecting Lucky Arrow / Lucky Stone Mask only.")
    updateConfigSnapshot()

    while not stopRequested and _config:Get("FarmEnabled") and not _config:Get("AutoPrestige") do
        if not _inventory:ShouldStopPhase1() then
            moduleLog("INFO", "[Farm] >>> Lucky count or money dropped below minimum — returning to Phase 1.")
            _config:SetMany({ Phase1Notified = false, Phase3Notified = false })
            lastItemTime = tick()
            return
        end

        if hasConfigChanged() then
            moduleLog("INFO", "[Farm] >>> Item configuration changed — returning to Phase 1.")
            updateConfigSnapshot()
            _config:SetMany({ Phase1Notified = false, Phase3Notified = false })
            lastItemTime = tick()
            return
        end

        local snapshot = {}
        for idx, info in pairs(SpawnedItems) do
            if info.Name == "Lucky Arrow" or info.Name == "Lucky Stone Mask" then
                table.insert(snapshot, {Index=idx, ItemInfo=info})
            else
                SpawnedItems[idx] = nil
            end
        end
        for _, entry in ipairs(snapshot) do
            if shouldPauseCycle() then return end
            CollectItemFromCycle(entry.ItemInfo, entry.Index)
        end
        if shouldPauseCycle() then return end
        runAutoHalloween("farm-checkpoint")
        if shouldPauseCycle() then return end
        task.wait(1)
    end
end

function Farm:Start()
    if isRunning then
        moduleLog("INFO", "[Farm] Start ignored — already running.")
        return
    end

    isRunning = true
    stopRequested = false

    if not runtimeSetup then
        runtimeSetup = true
        ApplyHooks()
        ApplyCrashBypass()
        ApplyAntiAfk()
        InitItemDetection()
        SetupWebhookListener()
        startupBusy = true
        local startupOk, startupError = pcall(Startup)
        startupBusy = false
        if not startupOk then isRunning = false; error(startupError) end
    end

    moduleLog("INFO", "[Farm] Farm loop started.")

    while not stopRequested do
        while not stopRequested and (restockBusy or prestigeSaleBusy or manualSellBusy
            or halloweenTradeBusy or prestigePending()
            or (not _config:Get("FarmEnabled") and not eventModeEnabled()
                and _config:Get("HalloweenAutoTurnIn")~=true
                and _config:Get("HalloweenAutoBuy")~=true
                and _config:Get("HalloweenAutoBuyLucky")~=true)
            or (eventModeEnabled() and not eventModeReady())) do
            task.wait(0.5)
        end
        while not stopRequested and _config:Get("AutoPrestige") do
            task.wait(0.5)
        end
        if stopRequested then break end

        if not _config:Get("FarmEnabled") and not eventModeEnabled() then
            -- Idle Jack automation: allows Turn-In/Buy without either farm on.
            local ok,err=pcall(runAutoHalloween,"auto-idle")
            if not ok then moduleLog("WARN","[JackAuto] Idle check failed: "..tostring(err)) end
            task.wait(2)
        else
            cycleBusy = true
            local ok, err = pcall(eventModeEnabled() and runEventCycle or runCycle)
            cycleBusy = false
            if not ok then
                moduleLog("WARN", "[Farm] Cycle error: " .. tostring(err))
                task.wait(2)
            end
        end
    end

    isRunning = false
    _movement:SetNoclip(false)
    moduleLog("INFO", "[Farm] Farm loop stopped.")
end

function Farm:Stop()
    restockEpoch = restockEpoch + 1
    stopRequested = true
    _movement:SetNoclip(false)
    moduleLog("INFO", "[Farm] Stop requested.")
end


-- Stand Farm's MIH prerequisite phase: reuse Item_Spawns + CollectItem and the
-- proven Merchant sale driver, but never enable the normal Farm or server-hop.
local STAND_MONEY_SAFE_ITEMS = {
    ["Gold Coin"]=true, ["Diamond"]=true, ["Mysterious Arrow"]=true,
    ["Rokakaka"]=true, ["Pure Rokakaka"]=true, ["Ancient Scroll"]=true,
    ["Caesar's Headband"]=true, ["Stone Mask"]=true, ["Quinton's Glove"]=true,
    ["Clackers"]=true, ["Steel Ball"]=true, ["Zeppeli's Hat"]=true,
}
function Farm:FarmMoney(ownerActive, targetMoney)
    if type(ownerActive)~="function" then return false,"Invalid money-farm owner guard" end
    targetMoney=math.floor(tonumber(targetMoney) or 0)
    if targetMoney<=0 then return true,"Money target already satisfied" end
    if not _config or not _inventory then return false,"Farm modules are not initialized" end
    if _inventory:GetMoney()>=targetMoney then return true,"Money target already satisfied" end
    if _config:Get("FarmEnabled") or eventModeEnabled()
        or not _config:Get("StandFarmEnabled") or _config:Get("AutoPrestige")
        or _config:Get("QuestFarmEnabled") or _config:Get("NPCFarmEnabled") then
        return false,"Money Farm requires Stand Farm to own movement; disable other farm modes"
    end
    if restockBusy or cycleBusy or startupBusy or collectBusy or manualSellBusy
        or sellBusy or prestigeSaleBusy or halloweenTradeBusy or stopRequested then
        return false,"Item Farm is busy; money collection was not started"
    end

    local sellSettings=_config:GetSellItems()
    local sellNames={}
    for name,enabled in pairs(sellSettings) do
        if enabled==true and STAND_MONEY_SAFE_ITEMS[name] then
            sellNames[name]=true
        end
    end
    if next(sellNames)==nil then
        return false,"No safe money-farm items are enabled in Sell Items"
    end

    if not ItemSpawnFolder then
        local spawns=Workspace:FindFirstChild("Item_Spawns")
        ItemSpawnFolder=spawns and spawns:FindFirstChild("Items") or nil
    end
    local folderDeadline=tick()+12
    while not ItemSpawnFolder and tick()<folderDeadline do
        if stopRequested then return false,"Item Farm was stopped" end
        local spawns=Workspace:FindFirstChild("Item_Spawns")
        ItemSpawnFolder=spawns and spawns:FindFirstChild("Items") or nil
        task.wait(0.25)
    end
    if not ItemSpawnFolder then return false,"Item_Spawns/Items folder is unavailable" end

    local character=Player.Character
    local function permitted()
        if Player.Character~=character or stopRequested
            or _config:Get("FarmEnabled") or eventModeEnabled()
            or not _config:Get("StandFarmEnabled") or _config:Get("AutoPrestige")
            or _config:Get("QuestFarmEnabled") or _config:Get("NPCFarmEnabled") then
            return false
        end
        local humanoid=character and character:FindFirstChildWhichIsA("Humanoid")
        if not humanoid or humanoid.Health<=0 then return false end
        local ok,owner=pcall(ownerActive)
        return ok and owner==true
    end
    if not permitted() then return false,"Money Farm owner guard is inactive" end

    restockBusy=true
    local runOk,runResult,runReason=pcall(function()
        local startedAt=tick()
        local lastScanAt=0
        local nextSaleAt=tick()
        local nextStatusAt=tick()+30
        local retryAfter={}
        local pickups=0
        local function sellableCount()
            local total=0
            for name in pairs(sellNames) do
                total=total+_inventory:CountSellable(name)
            end
            return total
        end
        local function sellBatch()
            if not permitted() then return false,"Money Farm owner changed before Merchant sale" end
            local count=sellableCount()
            if count<=0 then
                nextSaleAt=tick()+8
                return false,"No selected safe sellables in inventory"
            end
            local before=_inventory:GetMoney()
            local ok,sold,soldTypes,failedTypes,reason=pcall(
                SellAllWithDiagnostics,"standfarm-money",true,sellNames)
            local after=_inventory:GetMoney()
            nextSaleAt=tick()+10
            if not permitted() then return false,"Money Farm owner changed during Merchant sale" end
            if ok and after>before then
                moduleLog("INFO",("[Farm][MIHMoney] Merchant confirmed +$%d; balance=$%d; sold types=%d")
                    :format(after-before,after,tonumber(soldTypes) or 0))
                return true
            end
            moduleLog("WARN","[Farm][MIHMoney] Merchant sale made no confirmed cash progress: "
                ..tostring(ok and reason or sold))
            return false,tostring(reason or sold or "No sale confirmed")
        end

        moduleLog("INFO",("[Farm][MIHMoney] Started: cash=$%d / target=$%d; collecting configured safe sellables only")
            :format(_inventory:GetMoney(),targetMoney))
        while permitted() do
            local money=_inventory:GetMoney()
            if money>=targetMoney then
                if sellableCount()>0 then sellBatch() end
                money=_inventory:GetMoney()
                if money>=targetMoney then
                    return true,("Money target reached: $%d / $%d"):format(money,targetMoney)
                end
            end

            if sellableCount()>=6 or tick()>=nextSaleAt then
                sellBatch()
            end
            if not permitted() then break end

            local now=tick()
            if now-lastScanAt>=0.9 then
                lastScanAt=now
                for _,model in ipairs(ItemSpawnFolder:GetChildren()) do
                    local info=GetItemInfo(model)
                    if info and sellNames[info.Name]
                        and (_inventory:GetMax(info.Name)<=0
                            or _inventory:Count(info.Name)<_inventory:GetMax(info.Name)) then
                        SpawnedItems[model]=info
                    end
                end
            end

            local candidate,index
            for model,info in pairs(SpawnedItems) do
                if info and sellNames[info.Name] and model and model.Parent==ItemSpawnFolder
                    and (retryAfter[model] or 0)<=now then
                    local refreshed=GetItemInfo(model)
                    if refreshed and sellNames[refreshed.Name] then
                        local cap=_inventory:GetMax(refreshed.Name)
                        if cap<=0 or _inventory:Count(refreshed.Name)<cap then
                            candidate,index=refreshed,model
                            SpawnedItems[model]=refreshed
                            break
                        end
                    else
                        SpawnedItems[model]=nil
                        retryAfter[model]=nil
                    end
                elseif info and model and model.Parent~=ItemSpawnFolder then
                    SpawnedItems[model]=nil
                    retryAfter[model]=nil
                end
            end

            if candidate then
                local before=_inventory:Count(candidate.Name)
                collectBusy=true
                local pickupOk,picked=pcall(CollectItem,candidate,index,permitted)
                collectBusy=false
                local after=_inventory:Count(candidate.Name)
                if not permitted() then break end
                if after>before then
                    pickups=pickups+1
                    retryAfter[index]=nil
                else
                    retryAfter[index]=tick()+3
                    if not pickupOk then
                        moduleLog("WARN","[Farm][MIHMoney] Pickup retry scheduled for "
                            ..tostring(candidate.Name)..": "..tostring(picked))
                    end
                end
            else
                task.wait(0.2)
            end

            if tick()>=nextStatusAt then
                nextStatusAt=tick()+30
                moduleLog("INFO",("[Farm][MIHMoney] Waiting: cash=$%d / target=$%d; safe sellables=%d; pickups=%d; elapsed=%.0fs")
                    :format(_inventory:GetMoney(),targetMoney,sellableCount(),pickups,tick()-startedAt))
            end
        end

        collectBusy=false
        local finalMoney=_inventory:GetMoney()
        if finalMoney>=targetMoney then
            if sellableCount()>0 then sellBatch() end
            finalMoney=_inventory:GetMoney()
        end
        return false,("Money Farm stopped before target: $%d / $%d; owner/character changed")
            :format(finalMoney,targetMoney)
    end)

    collectBusy=false
    if restockFreeze then
        pcall(function() _movement:Unfreeze(restockFreeze) end)
        restockFreeze=nil
    end
    pcall(function() _movement:SetNoclip(false) end)
    restockBusy=false
    if not runOk then
        moduleLog("WARN","[Farm][MIHMoney] Worker failed safely: "..tostring(runResult))
        return false,"Money Farm worker failed; inspect Console"
    end
    if runResult==true then
        moduleLog("INFO","[Farm][MIHMoney] "..tostring(runReason))
        return true,runReason
    end
    moduleLog("WARN","[Farm][MIHMoney] "..tostring(runReason or runResult))
    return false,runReason or runResult
end

-- Manual sale from the Items tab. Never hops, buys, or permanently changes
-- FarmEnabled/AutoSell. Preserve item filter selection and use the same Merchant.
function Farm:SellNow()
    if not (_config and _inventory) then return false, "Farm modules not initialized" end
    if eventModeEnabled() then return false, "Disable Events Items Farm before using SELL NOW" end
    if halloweenTradeBusy then return false,"Jack transaction in progress; wait before SELL NOW" end
    if manualSellBusy or sellBusy then return false, "A Merchant sale is already running" end
    if stopRequested or restockBusy or startupBusy or prestigeSaleBusy or prestigePending()
        or _config:Get("AutoPrestige") or _config:Get("StandFarmEnabled")
        or _config:Get("QuestFarmEnabled") or _config:Get("NPCFarmEnabled") then
        return false, "Another farm or prestige operation is active; stop it first"
    end

    -- Set the flag before yielding, so the regular worker stops starting new
    -- pickups. Wait for an already-started pickup to release its movement.
    manualSellBusy = true
    moduleLog("INFO", "[Farm][SellNow] Manual sale requested from Items tab.")
    local deadline = tick() + 8
    while collectBusy and tick() < deadline do task.wait(0.05) end
    if collectBusy then
        manualSellBusy = false
        moduleLog("WARN", "[Farm][SellNow] Pickup still active; sale safely skipped.")
        return false, "Wait for item collection to finish and try again"
    end

    -- Other modes can change while waiting for collection.
    if restockBusy or prestigeSaleBusy or prestigePending()
        or _config:Get("AutoPrestige") or _config:Get("StandFarmEnabled")
        or _config:Get("QuestFarmEnabled") or _config:Get("NPCFarmEnabled") then
        manualSellBusy = false
        return false, "Another operation started; manual sale cancelled"
    end

    local ok, sold, soldTypes, failedTypes, reason = pcall(SellAllWithDiagnostics, "manual", true)
    lastItemTime = tick() -- A completed manual sale should not immediately trigger a server hop.
    manualSellBusy = false

    if not ok then
        moduleLog("WARN", "[Farm][SellNow] Merchant failed: " .. tostring(sold))
        return false, "Merchant error; inspect Console"
    end
    if sold then
        moduleLog("INFO", ("[Farm][SellNow] Completed: %d type(s) sold, %d failed."):format(soldTypes or 0, failedTypes or 0))
        return true, ("Sold %d item type(s)%s. No server hop."):format(
            soldTypes or 0, (failedTypes or 0) > 0 and (", " .. tostring(failedTypes) .. " failed") or "")
    end
    moduleLog("INFO", "[Farm][SellNow] No sale confirmed: " .. tostring(reason or "nothing to sell"))
    return false, reason or "No sale confirmed"
end

-- Exclusive delegation to existing Merchant; normal Item Farm remains paused.
function Farm:PrestigeSell(ownerActive,sell)
    if restockBusy or cycleBusy or startupBusy or prestigeSaleBusy or manualSellBusy or sellBusy or halloweenTradeBusy or stopRequested
        or type(ownerActive)~="function" or not ownerActive() or type(sell)~="function"
        or not _config:Get("AutoPrestige") or _config:Get("StandFarmEnabled")
        or _config:Get("QuestFarmEnabled") or _config:Get("NPCFarmEnabled") then return false,"Sale ownership unavailable" end
    prestigeSaleBusy=true
    local before=_config:Get("FarmEnabled")
    _config:Set("FarmEnabled",true,true)
    local ok,result=pcall(sell)
    _config:Set("FarmEnabled",before,true)
    prestigeSaleBusy=false
    return ok and result~=false,ok and "Merchant returned" or "Merchant failed"
end
function Farm:CanEnableEvent()
    return not (restockBusy or sellBusy or prestigeSaleBusy or manualSellBusy or halloweenTradeBusy)
end
function Farm:IsHalloweenTradeActive() return halloweenTradeBusy end
-- Before Quest/NPC takeover, allow a cancelled event pickup to finish cleanup.
function Farm:WaitForCollection(maxSeconds)
    local deadline=tick()+math.clamp(tonumber(maxSeconds) or 3,0,5)
    while collectBusy and tick()<deadline do task.wait(0.05) end
    return not collectBusy
end
function Farm:IsBusy() return restockBusy or cycleBusy or startupBusy or prestigeSaleBusy or manualSellBusy or sellBusy or halloweenTradeBusy end

function Farm:IsRunning()
    return isRunning
end

function Farm:Destroy()
    detectionEpoch = detectionEpoch + 1
    self:Stop()
    for _, connection in ipairs(runtimeConnections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(runtimeConnections)
    runtimeSetup = false
    table.clear(SpawnedItems)
end

return Farm
