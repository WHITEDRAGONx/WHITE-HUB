-- Shared task facade; bind after dependency initialization, never override global task.
local rawTask=task
local taskScope=nil
local task=setmetatable({
    spawn=function(fn,...) if taskScope then return taskScope.spawn(fn,...) end;return rawTask.spawn(fn,...) end,
    delay=function(seconds,fn,...) if taskScope then return taskScope.delay(seconds,fn,...) end;return rawTask.delay(seconds,fn,...) end,
    defer=function(fn,...) if taskScope then return taskScope.defer(fn,...) end;return rawTask.defer(fn,...) end,
},{__index=rawTask})
-- =====================
-- CombatFarm.lua
-- COMBAT-STANDFARM-20261201-R46-MIH-LIVE-STAND-GUARD
-- Unified combat: NPC and Quest farming.
-- QUEST/COMBAT BUILD: R15-COMBAT-STABLE-LOCAL-DIALOGUE
-- PLAYER TARGET BUILD: PLAYER-TARGET-20261201-R3-NPC-STYLE-UNDERGROUND
-- NPC ATTACK BUILD: R9-BOUNDED-M1-BOOST (NPC only; PvP pacing unchanged)
-- AUTOPRESTIGE FIX: AutoPrestige-owned Stand summon, Stand camera and safe body hold.
-- AUTOPRESTIGE VAMPIRE FIX: require actual quest progress before accepting NPC despawn as a kill;
-- preserve Stand camera between vampire kills while the 3-kill objective remains active.
-- AUTOPRESTIGE HAMON FIX: restore the legacy repeated AssignSkillKey(L) + InputBegan(L) charge pulse.
-- Build COMBAT-AUTOPRESTIGE-20261129-R12-LEGACY-HAMON-CHARGE
-- COMBAT-STANDFARM-20261201-R27-GLOBAL-NPC-RETARGET
-- Hamon charging runs asynchronously during AutoPrestige NPC combat and never replaces Stand key G.
-- =====================

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local VirtualInputManager = game:GetService("VirtualInputManager")
local Player = Players.LocalPlayer

-- Observational task accounting; attack/movement/dialogue algorithms unchanged.
local nativeTask = task
local outstandingTasks = 0
local task = setmetatable({spawn = function(callback, ...)
    local args = table.pack(...)
    outstandingTasks = outstandingTasks + 1
    return nativeTask.spawn(function()
        local ok, failure = pcall(callback, table.unpack(args, 1, args.n))
        outstandingTasks = outstandingTasks - 1
        if not ok then error(failure, 0) end
    end)
end}, {__index = nativeTask})

local CombatFarm = {}

local _config    = nil
local _inventory = nil
local _movement  = nil
local _serverHop = nil
local _webhook   = nil
local _remoteAudit = nil

local function auditedInvoke(remote,...)
    if _remoteAudit and type(_remoteAudit.Invoke)=="function" then
        return _remoteAudit:Invoke("CombatFarm",remote,...)
    end
    return remote:InvokeServer(...)
end

local function auditedFire(remote,...)
    if _remoteAudit and type(_remoteAudit.Fire)=="function" then
        return _remoteAudit:Fire("CombatFarm",remote,...)
    end
    return remote:FireServer(...)
end

local activeMode = nil
local mihShopRetryAfter = {}
local mihDimensionEnteredRuntime = false
local isRunning = false
local stopRequested = false
local runId = 0
local questWatcherConnection = nil
local currentQuest = nil
-- Only a quest dialogue confirmed by this worker is eligible for the
-- shortcut/turn-in logic. Global QuestProgress cannot identify quest owner.
local sessionQuestName = nil
local questCompleted = false
local questOnCooldown = false
local cooldownUntil = 0

-- Only one movement controller can own the character at a time.
-- Pause Item Farm in memory while NPC/Quest Farm runs, without editing Farm.lua,
-- Inventory.lua or the saved configuration on disk.
local itemFarmPausedByCombat = false
local itemFarmWasEnabled = false

local SAFE_SPOT = CFrame.new(978, -42, -49)
local lastSafeTeleportAt = 0
local lastStandSummonLogAt = 0
-- R8: Vampire AutoPrestige uses the SAME owner/Stand positioning as NPC Farm (noclip, owner held
-- under the Stand, velocity zeroed each frame). The R7 stand-only branch is removed: it left the
-- owner free with collisions on while AutoPrestige's step callback also wrote the owner CFrame.

local questInfo = {
    ["Officer Sam [Lvl. 1+]"] = { enemy = "Thug", autoChoose = true },
    ["Deputy Bertrude [Lvl. 10+]"] = { enemy = "Corrupt Police", autoChoose = true },

    -- The current game uses this no-dot level format. DialogueAnalyzer confirmed
    -- its updated quest dialogue is Option1 -> Option1 -> Option1.
    ["Abbacchio's Partner [Lvl 15+]"] = { enemy = "Alpha Thug", autoChoose = true },
    -- Alias retained in case YBA changes only the display punctuation.
    ["Abbacchio's Partner [Lvl. 15+]"] = { enemy = "Alpha Thug", autoChoose = true },

    -- Fetch/daily quest: selectable manually, but intentionally skipped by Auto Choose.
    ["Homeless Man Jill [Lvl. 15+]"] = { item = "Gold Coin", amount = 10, autoChoose = false },

    ["Dracula [Lvl. 20+]"] = { enemy = "Zombie Henchman", autoChoose = true },
    ["William Zeppeli [Lvl. 25+]"] = { enemy = "Vampire", autoChoose = true },
    ["Doppio [Lvl. 30+]"] = { enemy = "Dio", autoChoose = true },
    ["Dio [Lvl. 35+]"] = { enemy = "Jotaro", autoChoose = false },
    ["Heaven Ascension DIO"] = { special = "DIO_HEAVEN", autoChoose = false },

    -- Detected level quests which need their own objective/controller mapping.
    ["Darius, The Executioner [Lvl. 20+]"] = { special = "PVP_STAND", autoChoose = false },
    ["Kars [Lvl. 30+]"] = { special = "PVP_HAMON", autoChoose = false },
    ["Pucci [Lvl. 40+]"] = { special = "PUCCI_CHAIN", autoChoose = false },
}


-- =============================================
-- MOBILE SKILL CATALOG / CAST PROFILES
-- =============================================
-- Keys here are intentionally limited to offensive moves. Utility moves such as
-- Time Skip / Time Stop are not auto-enabled by the UI.
local function normalizeName(value)
    return tostring(value or ""):lower():gsub("[^%w]", "")
end

local STAND_ALIASES = {
    ["platinumsun"] = "starplatinum",
    ["platinumsuntheuniverse"] = "starplatinumtheworld",
    ["theuniverse"] = "theworld",
    ["theuniverseoverheaven"] = "theworldoverheaven",
    ["purplefume"] = "purplehaze",
    ["whiteice"] = "whitealbum",
    ["frighteningmonsters"] = "scarymonsters",
}

local STAND_SKILL_PRESETS = {
    starplatinum = {
        { key = "E", name = "Stand Barrage" },
        { key = "R", name = "Barrage Finisher" },
        { key = "T", name = "Star Finger" },
        { key = "Y", name = "Ora Kicks" },
        { key = "G", name = "Inhale" },
        { key = "C", name = "Platinum Slam", closeCast = true, hold = 0.28 },
    },
    starplatinumtheworld = {
        { key = "E", name = "Stand Barrage" },
        { key = "R", name = "Barrage Finisher" },
        { key = "T", name = "Bearing Shot" },
        { key = "Y", name = "Ora Kicks" },
        { key = "X", name = "Platinum Slam", closeCast = true, hold = 0.28 },
        { key = "C", name = "Skull Crusher" },
    },
    theworld = {
        { key = "E", name = "Stand Barrage" },
        { key = "R", name = "Barrage Finisher" },
        { key = "T", name = "Knife Throw" },
        { key = "Y", name = "Road Sign Slam", closeCast = true, hold = 0.30 },
        { key = "X", name = "Kick Barrage" },
        { key = "C", name = "SHINEI" },
    },
    theworldoverheaven = {
        { key = "E", name = "Stand Barrage" },
        { key = "R", name = "Barrage Finisher" },
        { key = "T", name = "Knife Throw" },
        { key = "Y", name = "Reality Overwriting Punch" },
        { key = "G", name = "Heaven Ascended Smite", closeCast = true, hold = 0.32 },
    },
    purplehaze = {
        { key = "E", name = "Stand Barrage" },
        { key = "R", name = "Barrage Finisher" },
        { key = "T", name = "Bulb Breaker Punch" },
        { key = "Y", name = "Bulb Breaker Ground Punch", closeCast = true, hold = 0.32 },
        { key = "Z", name = "Bulb Throw" },
    },
    whitealbum = {
        { key = "E", name = "Barrage" },
        { key = "R", name = "Barrage Finisher" },
        { key = "T", name = "Ice Punch" },
        { key = "Y", name = "Ice Sweeps" },
        { key = "X", name = "Flash Freeze", closeCast = true, hold = 0.30 },
        { key = "C", name = "Ice Swipe" },
    },
    cream = {
        { key = "E", name = "Stand Barrage" },
        { key = "R", name = "Barrage Finisher" },
        { key = "T", name = "Devastation" },
        { key = "Y", name = "Dark Space" },
        { key = "Z", name = "Void Surprise" },
        { key = "X", name = "Madness Sorrow", closeCast = true, hold = 0.34 },
    },
    scarymonsters = {
        { key = "E", name = "Claw Barrage" },
        { key = "R", name = "Finisher" },
        { key = "T", name = "Tail Whip" },
        { key = "Y", name = "Fossilization" },
        { key = "Z", name = "Dino Dash / Slam", closeCast = true, hold = 0.24 },
        { key = "X", name = "Dino Army" },
        { key = "C", name = "Dino Barrage" },
    },
    anubis = {
        { key = "E", name = "Slice Barrage" },
        { key = "R", name = "Finisher" },
        { key = "T", name = "Curse Imbued Slice", closeCast = true, hold = 0.24 },
        { key = "X", name = "Enraged Fury" },
    },
    silverchariot = {
        { key = "E", name = "Stand Barrage" },
        { key = "R", name = "Barrage Finisher" },
        { key = "Y", name = "Cycle Slash", closeCast = true, hold = 0.24 },
        { key = "Z", name = "Last Shot" },
    },
}

local GENERIC_MOBILE_SKILLS = {
    { key = "E", name = "Primary Skill" },
    { key = "R", name = "Heavy Skill" },
    { key = "T", name = "Skill T" },
    { key = "Y", name = "Skill Y" },
    { key = "G", name = "Skill G" },
    { key = "X", name = "Skill X" },
    { key = "C", name = "Skill C" },
}

local function getCurrentStandName()
    local stats = Player:FindFirstChild("PlayerStats")
    local stand = stats and stats:FindFirstChild("Stand")
    return stand and tostring(stand.Value) or "None"
end

local function getStandPreset()
    local rawName = getCurrentStandName()
    local key = normalizeName(rawName)
    key = STAND_ALIASES[key] or key
    return rawName, key, STAND_SKILL_PRESETS[key]
end

local function getSkillProfile(keyName)
    local _, _, preset = getStandPreset()
    if not preset then return nil end
    for _, entry in ipairs(preset) do
        if entry.key == keyName then
            return entry
        end
    end
    return nil
end


local GUI_SKILL_KEYS = {
    E=true, R=true, T=true, Y=true, U=true, G=true, H=true,
    Z=true, X=true, C=true, V=true, B=true, N=true, J=true,
}

local function scanGuiSkillCatalog()
    local found = {}
    local playerGui = Player:FindFirstChild("PlayerGui")
    if not playerGui then return {} end

    for _, obj in ipairs(playerGui:GetDescendants()) do
        if obj:IsA("TextLabel") or obj:IsA("TextButton") then
            local text = tostring(obj.Text or ""):gsub("\n", " ")
            local key, name = text:match("^%s*([A-Z])%s*[-:%|•]%s*(.+)")
            if key and GUI_SKILL_KEYS[key] and name and #name <= 80 then
                name = name:gsub("^%s+", ""):gsub("%s+$", "")
                if name ~= "" and not found[key] then
                    found[key] = { key = key, name = name }
                end
            end
        end
    end

    local ordered = {}
    local order = {"E","R","T","Y","U","G","H","Z","X","C","V","B","N","J"}
    for _, key in ipairs(order) do
        if found[key] then ordered[#ordered + 1] = found[key] end
    end
    return ordered
end

-- Stand invocation adapter; XenonLock movement/attack/death logic below is unchanged.
local lastStandSummonAt = -math.huge
local summonPending, summonCharacter, summonRun, summonAttempts, summonLimitLogged = nil, nil, nil, 0, false
local function summonLog(level,message)
    local all=_G.WhiteHubModules
    if all and all.RuntimeLog then pcall(all.RuntimeLog.Write,all.RuntimeLog,level,"CombatFarm","[StandSummon] "..message) end
end
local function summonedState(character)
    local flag=character:FindFirstChild("SummonedStand")
    local morph=character:FindFirstChild("StandMorph")
    if flag then
        local ok,value=pcall(function() return flag.Value end)
        if ok and type(value)=="boolean" then
            -- A live StandMorph is stronger evidence than a stale false BoolValue.
            return value or morph~=nil,true
        end
        if morph then return true,true end
        return false,false -- Unknown state must never cause repeated blind toggles.
    end
    if morph then return true,true end
    return false,false
end
local function ensureStandSummoned(character)
    if not character then return false,false end
    local function allowed(token)
        local env=getgenv and getgenv() or _G
        return isRunning and not stopRequested and token==runId and Player.Character==character
            and (not _config or (activeMode=="NPC" and _config:Get("NPCFarmEnabled")==true)
                or (activeMode=="Quest" and _config:Get("QuestFarmEnabled")==true)
                or (activeMode=="StandFarm" and _config:Get("StandFarmEnabled")==true
                    and (_config:Get("StandFarmAutoRequiem")==true or _config:Get("StandFarmAutoMIH")==true))
                or (activeMode=="AutoPrestige" and _config:Get("AutoPrestige")==true
                    and env.AutoPrestigeEnabled==true)
                or activeMode=="PlayerTarget")
    end
    if not allowed(runId) then return false,false end
    if summonCharacter~=character or summonRun~=runId then
        if summonCharacter~=character and summonPending and summonPending.character~=character then
            -- The old RemoteFunction belongs to a replaced Character. It can no
            -- longer summon/desummon the new Character, so release its stale gate.
            summonPending=nil
            summonLog("INFO","Discarded pending Stand invocation from replaced Character")
        end
        summonCharacter,summonRun,summonAttempts,summonLimitLogged=character,runId,0,false
        lastStandSummonAt=-math.huge
    end
    local ready,known=summonedState(character)
    if ready then summonAttempts=0; return true,false end
    if not known then
        if not summonLimitLogged then summonLimitLogged=true; summonLog("WARN","Unknown SummonedStand state; no toggle requested") end
        return false,false
    end
    if summonPending or tick()-lastStandSummonAt<1 then return false,false end
    if summonAttempts>=3 then
        if not summonLimitLogged then summonLimitLogged=true; summonLog("WARN","Invocation not confirmed after 3 attempts; toggle retries paused") end
        return false,false
    end
    local remote=character:FindFirstChild("RemoteFunction")
    if not remote then
        if not summonLimitLogged then summonLimitLogged=true; summonLog("WARN","Character RemoteFunction missing; waiting for readiness") end
        return false,false
    end
    summonAttempts=summonAttempts+1; lastStandSummonAt=tick(); lastStandSummonLogAt=tick()
    local record={character=character,token=runId,deadline=tick()+4}
    summonPending=record
    local currentState,currentKnown=summonedState(character)
    local stateText=currentKnown and tostring(currentState) or "unknown"
    summonLog("INFO","Request "..tostring(summonAttempts).."/3 | mode="..tostring(activeMode)
        .." | SummonedStand.Value="..stateText
        .." | StandMorph="..tostring(character:FindFirstChild("StandMorph")~=nil))
    task.delay(4,function()
        if summonPending==record and allowed(record.token) and not summonedState(character) then
            summonLog("WARN","Result still pending; duplicate ToggleStand blocked")
        end
    end)
    task.spawn(function()
        if not allowed(record.token) or character:FindFirstChild("RemoteFunction")~=remote then
            if summonPending==record then summonPending=nil end
            return
        end
        local ok,result=pcall(function() return auditedInvoke(remote,"ToggleStand","Toggle") end)
        while ok and allowed(record.token) and tick()<record.deadline and not summonedState(character) do task.wait(0.05) end
        if summonPending==record then summonPending=nil end
        if not allowed(record.token) then return end
        if summonedState(character) then
            summonAttempts=0; summonLimitLogged=false
            summonLog("INFO","Stand invocation confirmed by character state")
        else
            local responseText=ok and ("response="..tostring(result)) or ("error="..tostring(result))
            summonLog("WARN",(ok and "Stand invocation unconfirmed; bounded retry available" or "ToggleStand request failed; bounded retry available")
                .." | "..responseText)
        end
    end)
    return false,true
end

local _runtimeLog = nil
local _rawPrint, _rawWarn = print, warn
local function moduleLog(level, ...)
    if _runtimeLog and type(_runtimeLog.Write) == "function" then
        pcall(_runtimeLog.Write, _runtimeLog, level, "CombatFarm", ...)
    end
    if level == "WARN" or level == "ERROR" then
        _rawWarn(...)
    else
        _rawPrint(...)
    end
end

local function pauseItemFarmForCombat()
    if not _config or itemFarmPausedByCombat then return end
    itemFarmWasEnabled = _config:Get("FarmEnabled") == true
    itemFarmPausedByCombat = true
    if itemFarmWasEnabled then
        _config:Set("FarmEnabled", false, true)
        moduleLog("INFO", "[CombatFarm][MovementLock] Item Farm temporarily paused; Merchant code unchanged.")
    end
end

local function resumeItemFarmAfterCombat(force)
    if not itemFarmPausedByCombat then return true end
    local shouldResume = itemFarmWasEnabled
    local standFarmOwnsMovement = _config and _config:Get("StandFarmEnabled") == true
    if shouldResume and standFarmOwnsMovement and force ~= true then
        moduleLog("INFO", "[CombatFarm][MovementLock] Item Farm remains paused; Stand Farm still owns Auto MIH progression.")
        return false, "Stand Farm still owns movement"
    end
    itemFarmPausedByCombat = false
    itemFarmWasEnabled = false
    if shouldResume and _config and _config:Get("FarmEnabled") == false then
        _config:Set("FarmEnabled", true, true)
        moduleLog("INFO", "[CombatFarm][MovementLock] Item Farm resumed.")
    end
    return true
end

local function goToSafeSpot(reason, preserveCamera, forceTeleport)
    if not _movement then return false end
    local hrp = _movement:GetCharacter("HumanoidRootPart")
    if not hrp then return false end
    local surfaceSpot, surfaceReason = _movement:GetSurfaceCFrame(SAFE_SPOT, 3.25)
    if not surfaceSpot then
        moduleLog("WARN", "[CombatFarm][Tween] Safe surface unavailable: " .. tostring(surfaceReason))
        return false
    end
    local distance = (hrp.Position - surfaceSpot.Position).Magnitude
    if distance <= 6 then return true end
    if not forceTeleport and tick() - lastSafeTeleportAt < 0.75 then return true end
    lastSafeTeleportAt = tick()
    if not preserveCamera then _movement:ClearFocus() end
    local moved, moveReason = _movement:TweenTo(surfaceSpot)
    if not moved then
        moduleLog("WARN", "[CombatFarm][Tween] Safe-spot move failed: " .. tostring(moveReason))
        return false
    end
    pcall(function()
        hrp.AssemblyLinearVelocity = Vector3.zero
        hrp.AssemblyAngularVelocity = Vector3.zero
    end)
    if not preserveCamera then _movement:FixCamera() end
    moduleLog("INFO", "[CombatFarm][Tween] Reached visible surface safe spot: " .. tostring(reason or "No active target") .. ".")
    return true
end

function CombatFarm:Init(Modules)
    if Modules.TaskManager and type(Modules.TaskManager.Scope)=="function" then taskScope=Modules.TaskManager:Scope("CombatFarm") end
    mihDimensionEnteredRuntime=false
    _runtimeLog = Modules.RuntimeLog
    moduleLog("INFO", "[CombatFarm] COMBAT-STANDFARM-20261201-R46-MIH-LIVE-STAND-GUARD; NPC M1 attacks are single-flight and rate-limited")
    _config    = Modules.Config
    _inventory = Modules.Inventory
    _movement  = Modules.Movement
    _serverHop = Modules.ServerHop
    _webhook   = Modules.Webhook
    _remoteAudit = Modules.RemoteAudit

    if questWatcherConnection then
        pcall(function() questWatcherConnection:Disconnect() end)
        questWatcherConnection = nil
    end

    -- Event-driven quest completion watcher instead of a permanent 0.5s polling loop.
    local function hookHUD()
        local hud = Player.PlayerGui:FindFirstChild("HUD")
        if not hud then return end
        local completedFrame = hud:FindFirstChild("QuestCompleted")
        if completedFrame and completedFrame:IsA("GuiObject") then
            questWatcherConnection = completedFrame:GetPropertyChangedSignal("Visible"):Connect(function()
                if completedFrame.Visible then
                    moduleLog("INFO", "[CombatFarm] Quest completion UI pulse detected; waiting for PlayerStats confirmation.")
                end
            end)
        end
    end

    hookHUD()
    if not questWatcherConnection then
        task.spawn(function()
            for _ = 1, 20 do
                task.wait(0.5)
                if questWatcherConnection then return end
                hookHUD()
            end
        end)
    end
end

-- =============================================
