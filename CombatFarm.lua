-- REVISION: d18957203e5647e44991db5b88a88ca50311cc58835a1738d627d7648bb6e5c0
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
-- HELPER FUNCTIONS
-- =============================================

local function useMove(move)
    local char = _movement:GetCharacter()
    if not char then return end
    if move == "m1" or move == "m2" then
        local remoteFunc = char:FindFirstChild("RemoteFunction")
        if remoteFunc then
            auditedInvoke(remoteFunc, "Attack", move)
        end
    elseif typeof(move) == "Enum" then
        local remoteEvent = char:FindFirstChild("RemoteEvent")
        if remoteEvent then
            auditedFire(remoteEvent, "InputBegan", { Input = move })
        end
    end
end

local function equipStand()
    local char = _movement:GetCharacter()
    if not char then return false end
    return ensureStandSummoned(char)
end

local function getNPCHealthState(npc)
    if not npc or not npc.Parent then
        return nil, "despawned"
    end

    -- YBA NPCs expose their authoritative combat health through a custom Health
    -- Value. Xenon V5 relied on this value instead of Humanoid.Health. The
    -- Humanoid may enter a death/ragdoll state before YBA has actually credited
    -- the kill, so prefer Health.Value whenever it exists.
    local healthValue = npc:FindFirstChild("Health")
    if healthValue then
        local hp = tonumber(healthValue.Value)
        if hp ~= nil then
            return hp, "HealthValue"
        end
    end

    local hum = npc:FindFirstChildWhichIsA("Humanoid")
    if hum then
        return tonumber(hum.Health), "Humanoid"
    end

    return nil, "unknown"
end

local function isNPCAlive(npc)
    if not npc or not npc.Parent then return false end
    local hp = getNPCHealthState(npc)
    if hp ~= nil then
        return hp > 0
    end
    return npc:FindFirstChild("HumanoidRootPart") ~= nil
end

local function getClosestNPC(npcName, excludeTarget)
    local closest = nil
    local closestDist = math.huge
    local hrp = _movement:GetCharacter("HumanoidRootPart")
    if not hrp then return nil end

    local living = workspace:FindFirstChild("Living")
    if not living then return nil end

    for _, npc in pairs(living:GetChildren()) do
        if npc ~= excludeTarget and npc.Name == npcName and isNPCAlive(npc) then
            local npcHRP = npc:FindFirstChild("HumanoidRootPart")
            if npcHRP then
                local dist = (hrp.Position - npcHRP.Position).Magnitude
                if dist < closestDist then
                    closestDist = dist
                    closest = npc
                end
            end
        end
    end
    return closest
end

local function normalizeCombatName(value)
    return tostring(value or ""):lower():gsub("%s*%[lvl%.?%s*%d+%+?%]%s*", "")
        :gsub("[^%w]", "")
end

local function getClosestNPCByAliases(names, excludeTarget)
    local wanted = {}
    if type(names) == "string" then names = {names} end
    for _, name in ipairs(names or {}) do
        local normalized=normalizeCombatName(name)
        if normalized~="" then wanted[normalized] = true end
    end

    local hrp = _movement and _movement:GetCharacter("HumanoidRootPart")
    if not hrp then return nil end

    local closest, closestDist, closestSource = nil, math.huge, nil
    local visited = {}
    local function consider(npc, source)
        if not npc or npc==excludeTarget or visited[npc] then return end
        visited[npc]=true
        if not npc:IsA("Model") or not wanted[normalizeCombatName(npc.Name)] then return end
        -- XenonLock requires the same live rig parts used by killTarget.
        local root=npc:FindFirstChild("HumanoidRootPart")
        local humanoid=npc:FindFirstChildWhichIsA("Humanoid")
        if not root or not humanoid or not isNPCAlive(npc) then return end
        local distance=(hrp.Position-root.Position).Magnitude
        if distance<closestDist then
            closest,closestDist,closestSource=npc,distance,source
        end
    end

    -- Keep the original fast path: most YBA enemies are direct children of Living.
    local living=workspace:FindFirstChild("Living")
    if living then
        for _,npc in ipairs(living:GetChildren()) do
            consider(npc,"Workspace.Living")
        end
        -- Some quest/boss models are nested beneath Living instead of being direct children.
        if not closest then
            local scanned=0
            for _,npc in ipairs(living:GetDescendants()) do
                scanned=scanned+1
                if scanned>2500 then break end
                consider(npc,"Workspace.Living descendants")
            end
        end
    end

    -- Quest NPCs can be parented under Dialogues rather than Living. Search only
    -- when the fast Living lookup failed, and accept exact normalized aliases only.
    if not closest then
        for _,folderName in ipairs({"Dialogues","NPCs"}) do
            local folder=workspace:FindFirstChild(folderName)
            if folder then
                local scanned=0
                for _,npc in ipairs(folder:GetDescendants()) do
                    scanned=scanned+1
                    if scanned>2500 then break end
                    consider(npc,"Workspace."..folderName)
                end
                if closest then break end
            end
        end
    end

    return closest,closestSource
end

local function isTokenActive(token, expectedMode)
    if stopRequested or token ~= runId then return false end
    if expectedMode and activeMode ~= expectedMode then return false end

    -- Extra safety: even if a UI callback ever fails, the persisted toggle state
    -- can still stop an old worker on the next frame.
    if _config then
        if activeMode == "NPC" and _config:Get("NPCFarmEnabled") ~= true then
            return false
        end
        if activeMode == "Quest" and _config:Get("QuestFarmEnabled") ~= true then
            return false
        end
        if activeMode == "StandFarm" then
            if _config:Get("StandFarmEnabled")~=true
                or (_config:Get("StandFarmAutoRequiem")~=true and _config:Get("StandFarmAutoMIH")~=true)
                or _config:Get("FarmEnabled")==true
                or _config:Get("NPCFarmEnabled")==true
                or _config:Get("QuestFarmEnabled")==true
                or _config:Get("AutoPrestige")==true then
                return false
            end
        end
        if activeMode == "PlayerTarget" then
            -- Another character-controlling worker was enabled: end the target lock.
            if _config:Get("NPCFarmEnabled")==true or _config:Get("QuestFarmEnabled")==true
                or _config:Get("AutoPrestige")==true then
                return false
            end
        end
        if activeMode == "AutoPrestige" then
            local env=getgenv and getgenv() or _G
            if _config:Get("AutoPrestige")~=true or env.AutoPrestigeEnabled~=true
                or _config:Get("FarmEnabled")==true
                or _config:Get("NPCFarmEnabled")==true
                or _config:Get("QuestFarmEnabled")==true
                or _config:Get("StandFarmEnabled")==true then
                return false
            end
        end
    end
    return true
end

-- Forward declaration: killTarget waits for QuestProgress credit before the
-- concrete readQuestState implementation later in this module.
local readQuestState
local runPromptDialogueFast

local function waitToken(seconds, token, expectedMode)
    local deadline = tick() + seconds
    while tick() < deadline do
        if not isTokenActive(token, expectedMode) then return false end
        task.wait(math.min(0.05, math.max(0, deadline - tick())))
    end
    return true
end

-- Build: R11-NO-DAMAGE-MELEE-FALLBACK
-- =============================================
-- COMBAT CORE (Xenon V5 style)
-- =============================================
local function killTarget(targetName, token, onStep, fixedTarget, targetKind, targetPlayer)
    targetKind=targetKind or "NPC"
    local target = fixedTarget or getClosestNPC(targetName)
    if not target then
        moduleLog("INFO", "[CombatFarm] No alive target found: " .. targetName)
        return false
    end

    local character = _movement:GetCharacter()
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    local ownerHumanoid = character and character:FindFirstChildWhichIsA("Humanoid")
    local remoteFunc = character and character:FindFirstChild("RemoteFunction")
    if not character or not hrp or not remoteFunc then
        return false
    end

    local oldPos = hrp.CFrame
    local trackedTargetHumanoid = target:FindFirstChildWhichIsA("Humanoid")
    local questProgressBefore, questMaxBefore = nil, nil
    local isAutoPrestigeVampire = activeMode == "AutoPrestige" and targetName == "Vampire"
    local isAutoPrestigeNPCCombat = activeMode == "AutoPrestige" and targetKind ~= "Player"
    if activeMode == "Quest" or activeMode == "StandFarm" or isAutoPrestigeVampire then
        questProgressBefore, questMaxBefore = readQuestState()
    end

    local hasStand = _inventory:HasStand()
    if hasStand then
        ensureStandSummoned(character)
    end

    local standMorph = hasStand and character:FindFirstChild("StandMorph") or nil
    local standPart = standMorph and (standMorph:FindFirstChild("HumanoidRootPart") or standMorph.PrimaryPart) or nil
    local standCameraLogged = false
    local function focusStandCamera(cameraTarget)
        if activeMode ~= "AutoPrestige" then return end
        local subject = (isAutoPrestigeVampire and cameraTarget and cameraTarget.Parent)
            and cameraTarget or standPart
        if not subject or not subject.Parent then return end
        local camera = workspace.CurrentCamera
        if not camera then return end
        if camera.CameraSubject ~= subject or camera.CameraType ~= Enum.CameraType.Custom then
            local ok = pcall(function()
                camera.CameraType = Enum.CameraType.Custom
                camera.CameraSubject = subject
            end)
            if ok and not standCameraLogged then
                standCameraLogged = true
                moduleLog("INFO", isAutoPrestigeVampire
                    and "[CombatFarm][AutoPrestige] Camera locked to Vampire NPC root."
                    or "[CombatFarm][AutoPrestige] Camera locked to Stand root.")
            end
        end
    end

    local focusCam = character:FindFirstChild("FocusCam")
    local createdFocusCam = false
    local previousFocusValue = focusCam and focusCam.Value or nil
    if not focusCam then
        focusCam = Instance.new("ObjectValue")
        focusCam.Name = "FocusCam"
        focusCam.Parent = character
        createdFocusCam = true
    end

    -- Character positioning is visible and uses one bounded straight-line Tween at a time.
    -- The previous underground owner hold and Noclip are intentionally removed.
    local nextOwnerMoveAt = 0
    local ownerMoveBusy = false
    local function requestVisibleOwnerMove(destination, duration)
        if ownerMoveBusy or tick() < nextOwnerMoveAt then return end
        ownerMoveBusy = true
        nextOwnerMoveAt = tick() + 0.55
        task.spawn(function()
            local called, moved, moveReason = pcall(function()
                return _movement:TweenTo(destination, duration or 0.35)
            end)
            ownerMoveBusy = false
            if not called or not moved then
                moduleLog("WARN", "[CombatFarm][Tween] Visible combat reposition failed: " .. tostring(moveReason or moved))
            end
        end)
    end
    local lastStatusLogAt=tick()+30
    local killed = false
    local targetDisappeared = false
    local ownerCharacterLost = false
    local lastKnownHp, hpSource = getNPCHealthState(target)
    local lastDamageAt = tick()
    local previousHp = lastKnownHp
    local missingPartsSince = nil
    local attackCallsInFlight = 0
    -- One M1 request at a time for every target. NPC fights no longer overlap
    -- two InvokeServer calls while the client is still waiting on the first.
    local maxAttackCallsInFlight = 1
    local playerMeleeFallback = targetKind ~= "Player" and not hasStand
    local nextSkillAt = 0
    local skillIndex = 1
    local perSkillLastUse = {}
    local closeCastUntil = 0
    local closeCastKey = nil
    local nextM1At = 0
    local suppressM1Until = 0
    local lastSkillCastAt = -math.huge
    local closeCastWasActive = false
    local standGraceUntil = hasStand and (tick() + 1.25) or 0
    local meleeFallbackGraceUntil = 0
    local skillLogSeen = {}
    local onStepDone = false
    local nextOnStepAt = 0
    local hamonChargeActive = false
    local hamonMissingLogged = false
    local hamonPulseInFlight = false
    local nextHamonWarningLogAt = 0

    -- Match the original AutoPrestige HamonCharge routine: while Hamon is at or
    -- below getgenv().HamonCharge, repeatedly assign Hamon Breathing to L and
    -- send InputBegan(L). Keep the pulse asynchronous so it cannot stall XenonLock.
    -- L remains separate from the Stand skill key G.
    local function maintainAutoPrestigeHamonCharge()
        if not isAutoPrestigeNPCCombat or hamonPulseInFlight then return end

        local stats = Player:FindFirstChild("PlayerStats")
        local spec = stats and stats:FindFirstChild("Spec")
        if not spec or tostring(spec.Value) ~= "Hamon (William Zeppeli)" then return end

        local hamon = character:FindFirstChild("Hamon")
        local hamonValue = hamon and tonumber(hamon.Value)
        if hamonValue == nil then
            if not hamonMissingLogged then
                hamonMissingLogged = true
                moduleLog("WARN", "[CombatFarm][AutoPrestige][Hamon] Hamon meter is not replicated on Character; charging will retry when it appears.")
            end
            return
        end

        local env = getgenv and getgenv() or _G
        local threshold = tonumber(env.HamonCharge) or 90
        if hamonValue > threshold then
            if hamonChargeActive then
                hamonChargeActive = false
                moduleLog("INFO", ("[CombatFarm][AutoPrestige][Hamon] Charge threshold reached | Hamon=%s | threshold=%s")
                    :format(tostring(hamonValue), tostring(threshold)))
            end
            return
        end

        local remoteFunction = character:FindFirstChild("RemoteFunction") or remoteFunc
        local remoteEvent = character:FindFirstChild("RemoteEvent")
        if not remoteFunction or not remoteEvent then return end

        hamonPulseInFlight = true
        task.spawn(function()
            local bindOk, bindErr = pcall(function()
                auditedInvoke(remoteFunction, "AssignSkillKey", {
                    Type = "Spec",
                    Key = "Enum.KeyCode.L",
                    Skill = "Hamon Breathing",
                })
            end)
            if not bindOk then
                hamonPulseInFlight = false
                if tick() >= nextHamonWarningLogAt then
                    nextHamonWarningLogAt = tick() + 2
                    moduleLog("WARN", "[CombatFarm][AutoPrestige][Hamon] AssignSkillKey(L) failed; retrying: " .. tostring(bindErr))
                end
                return
            end

            local inputOk, inputErr = pcall(function()
                auditedFire(remoteEvent, "InputBegan", { Input = Enum.KeyCode.L })
            end)
            hamonPulseInFlight = false

            if inputOk then
                if not hamonChargeActive then
                    hamonChargeActive = true
                    moduleLog("INFO", ("[CombatFarm][AutoPrestige][Hamon] Legacy charge pulse active | key=L | Hamon=%s | threshold=%s")
                        :format(tostring(hamonValue), tostring(threshold)))
                end
            elseif tick() >= nextHamonWarningLogAt then
                nextHamonWarningLogAt = tick() + 2
                moduleLog("WARN", "[CombatFarm][AutoPrestige][Hamon] InputBegan(L) failed; retrying: " .. tostring(inputErr))
            end
        end)
    end

    moduleLog("INFO", ("[CombatFarm][XenonLock] Locked %s | hp=%s source=%s stand=%s"):format(
        tostring(targetName), tostring(lastKnownHp), tostring(hpSource), tostring(getCurrentStandName())
    ))
    if _remoteAudit then
        _remoteAudit:Stage("CombatFarm","TARGET_LOCKED",{
            target=tostring(targetName),
            kind=tostring(targetKind),
            hp=tostring(lastKnownHp),
            hpSource=tostring(hpSource),
            stand=tostring(getCurrentStandName())
        })
    end

    -- AutoPrestige combat has no elapsed-time kill deadline. Keep XenonLock
    -- attacking until death/despawn is confirmed or the user cancels the mode.
    while isTokenActive(token) do
        maintainAutoPrestigeHamonCharge()
        if targetKind == "Player" then
            local ownerHealthNow = ownerHumanoid and tonumber(ownerHumanoid.Health)
            if Player.Character ~= character or not character.Parent or not hrp.Parent
                or (ownerHealthNow ~= nil and ownerHealthNow <= 0) then
                ownerCharacterLost = true
                moduleLog("WARN", "[CombatFarm][PlayerTarget] Local character died/replaced; ending this lock.")
                break
            end
        end
        if isAutoPrestigeVampire then
            local currentCharacter = Player.Character
            local ownerHealth = ownerHumanoid and tonumber(ownerHumanoid.Health)
            if currentCharacter ~= character or not character.Parent or not hrp.Parent
                or (ownerHealth ~= nil and ownerHealth <= 0) then
                ownerCharacterLost = true
                moduleLog("WARN", "[CombatFarm][AutoPrestige] Local character died/respawned; ending this Vampire lock without counting a kill.")
                break
            end
        end

        if tick()>=lastStatusLogAt then
            lastStatusLogAt=tick()+30
            local currentHp,currentSource=getNPCHealthState(target)
            moduleLog("INFO",("[CombatFarm][AutoPrestige] Still fighting %s | hp=%s source=%s; no combat timeout.")
                :format(tostring(targetName),tostring(currentHp),tostring(currentSource)))
        end
        if targetKind == "Player" and targetPlayer and targetPlayer.Character ~= target then
            killed = trackedTargetHumanoid ~= nil and trackedTargetHumanoid.Health <= 0
            break
        end
        if not target or not target.Parent then
            if targetKind == "Player" then
                killed = trackedTargetHumanoid ~= nil and trackedTargetHumanoid.Health <= 0
            elseif isAutoPrestigeVampire then
                -- A removed NPC is not proof of a credited kill. Some YBA spawns
                -- disappear/stream out while their replicated Health.Value is > 0.
                targetDisappeared = true
            else
                killed = true
            end
            break
        end

        local hp, source = getNPCHealthState(target)
        if hp ~= nil then
            lastKnownHp = hp
            hpSource = source
            if previousHp ~= nil and hp < previousHp - 0.001 then
                lastDamageAt = tick()
            end
            previousHp = hp
            if hp <= 0 then
                task.wait(0.215)
                killed = true
                break
            end
        end

        local enemyHRP = target:FindFirstChild("HumanoidRootPart")
        local enemyHumanoid = target:FindFirstChildWhichIsA("Humanoid")
        if not enemyHRP or not enemyHumanoid then
            if not missingPartsSince then missingPartsSince = tick() end
            if tick() - missingPartsSince > 1.0 then
                local currentHp = getNPCHealthState(target)
                if currentHp ~= nil and currentHp <= 0 then
                    killed = true
                    break
                elseif not target.Parent then
                    if targetKind == "Player" then
                        killed = trackedTargetHumanoid ~= nil and trackedTargetHumanoid.Health <= 0
                    elseif isAutoPrestigeVampire then
                        targetDisappeared = true
                    else
                        killed = true
                    end
                    break
                end
                missingPartsSince = tick()
            end
            task.wait(0.03)
            continue
        end
        missingPartsSince = nil

        -- Vampire follows the same NPC Farm CFrame movement branch below.

        if focusCam and focusCam.Parent then
            focusCam.Value = enemyHRP
        end

        if hasStand then
            local _, summonRequested = ensureStandSummoned(character)
            if summonRequested then
                -- A manual desummon should be recovered immediately. Keep the
                -- player's current visible position while replication catches up; do not
                -- enter melee fallback just because the Stand was temporarily absent.
                playerMeleeFallback = false
                standGraceUntil = tick() + 1.35
            end
            if not standPart or not standPart.Parent then
                standMorph = character:FindFirstChild("StandMorph")
                standPart = standMorph and (standMorph:FindFirstChild("HumanoidRootPart") or standMorph.PrimaryPart) or nil
            end
        end

        local standCF = enemyHRP.CFrame - enemyHRP.CFrame.LookVector * 1.1
        if standPart and standPart.Parent then
            if _movement and _movement.TweenPart then
                _movement:TweenPart(standPart, standCF, 0.12)
            end
            if activeMode == "AutoPrestige" and focusCam and focusCam.Parent then
                focusCam.Value = standPart
            end
            focusStandCamera(standPart)
        end

        -- Keep the player visible. A Stand can work from its target position without
        -- parking the real character underneath the map.
        -- Only move the character for close-range skills or when melee fallback is needed.

        local closeCasting = tick() < closeCastUntil
        if closeCastWasActive and not closeCasting then
            -- CLOSE AOE is only a temporary visible reposition. It may re-enable later
            -- only after a fresh no-damage test.
            closeCastKey = nil
            playerMeleeFallback = not hasStand
            lastDamageAt = tick()
            meleeFallbackGraceUntil = tick() + 1.75
        end
        closeCastWasActive = closeCasting
        if closeCasting or playerMeleeFallback or targetKind == "Player" or (standPart and standPart.Parent) then
            -- Move the real character beside the target on the same visible level.
            -- Stand users stay near their Stand; no below-map owner offset is used.
            local nearCF
            if standPart and standPart.Parent and not closeCasting and not playerMeleeFallback then
                nearCF = standCF + standCF.LookVector * -2.5
            else
                nearCF = enemyHRP.CFrame - enemyHRP.CFrame.LookVector * 2.0
            end
            requestVisibleOwnerMove(CFrame.lookAt(nearCF.Position, enemyHRP.Position), 0.35)
        end

        -- Optional AutoPrestige-specific step hook, used only by progression
        -- branches that must service a quest giver while a target is alive.
        if type(onStep)=="function" and not onStepDone and tick()>=nextOnStepAt then
            nextOnStepAt=tick()+0.25
            local callbackOk,finished=pcall(onStep,target,character)
            if callbackOk and finished==true then
                onStepDone=true
            elseif not callbackOk then
                moduleLog("WARN","[CombatFarm][AutoPrestige] Step callback failed: "..tostring(finished))
            end
        end

        -- Auto Skills are checked before M1. If no skills are enabled, preserve
        -- the original full-speed M1 spam exactly. If skills are enabled, create
        -- tiny input windows so a skill is not starved by continuous M1 requests.
        local skills = _config:Get("AutoSkills")
        local hasAutoSkills = type(skills) == "table" and #skills > 0
        local castedSkillThisFrame = false

        if hasAutoSkills and tick() >= nextSkillAt then
            if skillIndex > #skills then skillIndex = 1 end
            local sk = tostring(skills[skillIndex])
            skillIndex = skillIndex + 1
            local keyCode = Enum.KeyCode[sk]
            local since = tick() - (perSkillLastUse[sk] or 0)
            if keyCode and since >= 2.0 then
                local profile = getSkillProfile(sk)
                perSkillLastUse[sk] = tick()
                lastSkillCastAt = tick()
                nextSkillAt = tick() + 0.28
                castedSkillThisFrame = true

                local skillWindow = 0.18
                if profile and profile.closeCast then
                    local hold = profile.hold or 0.28
                    closeCastKey = sk
                    closeCastUntil = tick() + hold
                    closeCastWasActive = true
                    skillWindow = math.max(skillWindow, hold)
                    -- Prevent the generic no-damage detector from converting this
                    -- temporary AOE reposition into permanent melee fallback.
                    lastDamageAt = tick()
                    playerMeleeFallback = not hasStand
                    meleeFallbackGraceUntil = closeCastUntil + 1.75
                    do
                        local nearCF = enemyHRP.CFrame - enemyHRP.CFrame.LookVector * 1.8
                        requestVisibleOwnerMove(CFrame.lookAt(nearCF.Position, enemyHRP.Position), 0.25)
                    end
                end

                if not skillLogSeen[sk] then
                    skillLogSeen[sk] = true
                    moduleLog("INFO", ("[CombatFarm][Skill] Casting %s%s"):format(
                        tostring(sk), (profile and profile.closeCast) and " [CLOSE AOE]" or ""
                    ))
                end
                suppressM1Until = tick() + skillWindow
                task.spawn(function() pcall(function() useMove(keyCode) end) end)
            else
                nextSkillAt = tick() + 0.08
            end
        end

        local standReadyForVampire = true
        if isAutoPrestigeVampire and hasStand then
            local stateReady = summonedState(character)
            standReadyForVampire = stateReady == true and standPart ~= nil and standPart.Parent ~= nil
        end
        local canM1 = not castedSkillThisFrame
            and tick() >= suppressM1Until
            and tick() >= nextM1At
            and standReadyForVampire
        if canM1 and attackCallsInFlight < maxAttackCallsInFlight then
            attackCallsInFlight = attackCallsInFlight + 1
            -- NPC M1 pacing is capped near 8.3 calls/sec; PvP keeps its
            -- previous 0.075s cadence. This also throttles the no-skill path.
            nextM1At = tick() + (targetKind == "Player" and 0.075 or 0.12)
            task.spawn(function()
                pcall(function() auditedInvoke(remoteFunc, "Attack", "m1") end)
                attackCallsInFlight = math.max(0, attackCallsInFlight - 1)
            end)
        end

        task.wait()
    end

    if isAutoPrestigeVampire and (killed or targetDisappeared) then
        -- Vampire progress is the authoritative proof for this AFK loop. Do not
        -- rotate to another spawn merely because the old NPC model vanished.
        local beforeProgress = tonumber(questProgressBefore)
        local beforeMax = tonumber(questMaxBefore)
        local credited = false
        if beforeProgress ~= nil and type(readQuestState) == "function" then
            local creditDeadline = tick() + 0.90
            repeat
                local progress, maxProgress = readQuestState()
                progress = tonumber(progress)
                maxProgress = tonumber(maxProgress)
                local sameQuest = maxProgress ~= nil and maxProgress > 0
                    and (beforeMax == nil or beforeMax <= 0 or maxProgress == beforeMax)
                if sameQuest and progress ~= nil and progress > beforeProgress then
                    credited = true
                    moduleLog("INFO", ("[CombatFarm][AutoPrestige] Vampire kill credit confirmed | progress=%s/%s")
                        :format(tostring(progress), tostring(maxProgress)))
                    break
                end
                task.wait(0.05)
            until tick() >= creditDeadline or not isTokenActive(token, "AutoPrestige")
        end
        if credited then
            killed = true
        else
            killed = false
            local currentProgress, currentMax = readQuestState()
            moduleLog("WARN", ("[CombatFarm][AutoPrestige] Vampire target ended without quest credit (before=%s/%s now=%s/%s); not counting it as a kill.")
                :format(tostring(questProgressBefore), tostring(questMaxBefore),
                    tostring(currentProgress), tostring(currentMax)))
        end
    end

    if killed and activeMode == "Quest" and isTokenActive(token, "Quest") then
        -- Confirm the server-side quest credit, but do NOT wait for an automatic
        -- DialogueGui here. DialogueAnalyzer/logs proved Dio/Jotaro's completion
        -- page is created only after interacting with the quest NPC again.
        local settleDeadline = tick() + 0.65
        while tick() < settleDeadline and isTokenActive(token, "Quest") do
            local progress, maxProgress = readQuestState()
            local credited = progress ~= questProgressBefore
                or maxProgress ~= questMaxBefore
                or ((maxProgress or 0) > 0 and (progress or 0) >= (maxProgress or 0))

            if credited then
                moduleLog("INFO", ("[CombatFarm][XenonLock] Kill credited | progress=%s/%s"):format(
                    tostring(progress), tostring(maxProgress)
                ))
                if (maxProgress or 0) > 0 and (progress or 0) >= (maxProgress or 0) then
                    -- The combat position is ~35 studs under the victim. Park on
                    -- the real safe spot immediately so gravity cannot drop the
                    -- character into the void while the quest is being turned in.
                    goToSafeSpot("Quest objective complete; preparing instant turn-in")
                end
                break
            end
            task.wait(0.005)
        end
    elseif killed then
        task.wait(0.15)
    end

    local chainedToNext = false
    local questFinishedNow = false
    if killed and (activeMode == "Quest" or activeMode == "StandFarm" or isAutoPrestigeVampire) then
        local progress, maxProgress = readQuestState()
        questFinishedNow = ((maxProgress or 0) > 0 and (progress or 0) >= (maxProgress or 0))
    end

    if killed and targetKind ~= "Player" and activeMode ~= "StandFarm"
        and token == runId and isTokenActive(token) and not questFinishedNow then
        local nextTarget = getClosestNPC(targetName, target)
        local nextHRP = nextTarget and nextTarget:FindFirstChild("HumanoidRootPart")
        if nextTarget and nextHRP and hrp and hrp.Parent then
            if focusCam and focusCam.Parent then
                focusCam.Value = nextHRP
            end

            if hasStand then
                local _, summonRequested = ensureStandSummoned(character)
                if summonRequested then
                    playerMeleeFallback = false
                    standGraceUntil = tick() + 1.35
                end
                standMorph = character:FindFirstChild("StandMorph")
                standPart = standMorph and (standMorph:FindFirstChild("HumanoidRootPart") or standMorph.PrimaryPart) or nil
            end

            local nextStandCF = nextHRP.CFrame - nextHRP.CFrame.LookVector * 1.1
            if standPart and standPart.Parent then
                if _movement and _movement.TweenPart then
                    _movement:TweenPart(standPart, nextStandCF, 0.12)
                end
                if activeMode == "AutoPrestige" and focusCam and focusCam.Parent then
                    focusCam.Value = standPart
                end
                focusStandCamera(standPart)
            end

            if playerMeleeFallback then
                local nearCF = nextHRP.CFrame - nextHRP.CFrame.LookVector * 2.0
                requestVisibleOwnerMove(CFrame.lookAt(nearCF.Position, nextHRP.Position), 0.35)
            elseif standPart and standPart.Parent then
                local nearCF = nextStandCF + nextStandCF.LookVector * -2.5
                requestVisibleOwnerMove(CFrame.lookAt(nearCF.Position, nextHRP.Position), 0.35)
            end
            chainedToNext = true
            moduleLog("INFO", ("[CombatFarm][XenonChain] Handoff %s -> next spawn"):format(tostring(targetName)))
        end
    end

    if not chainedToNext then
        local keepVampireFocusObject = false
        if isAutoPrestigeVampire and _config:Get("AutoPrestige") == true then
            local env = getgenv and getgenv() or _G
            local progress, maxProgress = readQuestState()
            keepVampireFocusObject = env.AutoPrestigeEnabled == true
                and standPart ~= nil and standPart.Parent ~= nil
                and (tonumber(maxProgress) or 0) > 0
                and (tonumber(progress) or 0) < (tonumber(maxProgress) or 0)
        end
        if focusCam and focusCam.Parent then
            pcall(function()
                if keepVampireFocusObject then
                    -- The defeated/streamed NPC may vanish immediately after credit.
                    -- Use the Stand as a stable camera subject between target locks.
                    focusCam.Value = standPart
                    focusStandCamera(standPart)
                elseif createdFocusCam then
                    focusCam:Destroy()
                else
                    focusCam.Value = previousFocusValue
                end
            end)
        end
        if token == runId and targetKind ~= "Player" then
            if not killed and not ownerCharacterLost and hrp and hrp.Parent then
                pcall(function() _movement:TweenToSurface(oldPos, nil, 3.25) end)
            end
        end
        if targetKind == "Player" then
            -- Also runs after Stop(): return visibly to the position where Player Target started.
            if not ownerCharacterLost and Player.Character == character and hrp and hrp.Parent then
                pcall(function() _movement:TweenToSurface(oldPos, nil, 3.25) end)
            end
        end
    end

    if killed then
        moduleLog("INFO", ("[CombatFarm][XenonLock] Confirmed death: %s | lastHp=%s source=%s"):format(
            tostring(targetName), tostring(lastKnownHp), tostring(hpSource)
        ))
        if _remoteAudit then
            _remoteAudit:Stage("CombatFarm","TARGET_DEFEATED",{
                target=tostring(targetName),
                lastHp=tostring(lastKnownHp),
                hpSource=tostring(hpSource)
            })
        end
    else
        moduleLog("WARN", ("[CombatFarm][XenonLock] Target lock ended without confirmed death: %s | lastHp=%s source=%s"):format(
            tostring(targetName), tostring(lastKnownHp), tostring(hpSource)
        ))
    end

    return killed
end

-- =============================================
-- NPC FARM
-- =============================================
-- Shared ordinary NPC Farm combat entry. MIH supplies the exact live
-- NPC selected from the same Workspace.Living/Spawn catalogue; the existing
-- NPC Farm and MIH therefore use the same XenonLock movement/attack routine.
local function runNPCFarmTarget(npcName,token,fixedTarget)
    if type(npcName)~="string" or npcName=="" then
        return false,"No NPC target name supplied"
    end
    return killTarget(npcName,token,nil,fixedTarget)
end

local function runNPCFarm(token)
    local npcName = _config:Get("SelectedNPC")
    if not npcName or npcName == "" then
        moduleLog("INFO", "[CombatFarm] No NPC selected.")
        return false
    end
    return runNPCFarmTarget(npcName,token)
end

-- =============================================
-- QUEST FARM
-- =============================================
local function questLevelFromName(name)
    local n = tostring(name or "")
    return tonumber(n:match("%[Lvl%.?%s*(%d+)%+%]"))
        or tonumber(n:match("[Ll]vl%.?%s*(%d+)%+"))
end

local function getBestQuest()
    local stats = Player:FindFirstChild("PlayerStats")
    local levelObj = stats and stats:FindFirstChild("Level")
    local level = levelObj and tonumber(levelObj.Value) or 0
    -- User-selected Auto Choose policy: once level 25 is reached, keep
    -- choosing William Zeppeli's Vampire quest rather than Doppio/Dio.
    -- Do not touch the battle controller or change manually selected quests.
    local vampireQuest = "William Zeppeli [Lvl. 25+]"
    if level >= 25 then
        moduleLog("INFO", ("[CombatFarm][QuestChoice] Auto Choose priority: %s -> Vampire (level %d)")
            :format(vampireQuest, level))
        return vampireQuest
    end

    local best = nil
    local bestReq = -1

    for questName, data in pairs(questInfo) do
        if data.autoChoose == true and data.enemy and not data.special then
            local req = questLevelFromName(questName)
            if req and req <= level and req > bestReq then
                bestReq = req
                best = questName
            elseif req and req <= level and req == bestReq and best then
                local dialogues = workspace:FindFirstChild("Dialogues")
                if dialogues and dialogues:FindFirstChild(questName) and not dialogues:FindFirstChild(best) then
                    best = questName
                end
            end
        end
    end

    if best then
        moduleLog("INFO", ("[CombatFarm] Auto Choose selected highest normal quest: %s (player level %s)"):format(
            tostring(best), tostring(level)
        ))
    end
    return best
end

readQuestState = function()
    local stats = Player:FindFirstChild("PlayerStats")
    if not stats then return nil, nil end

    local progressObj = stats:FindFirstChild("QuestProgress")
    local maxProgressObj = stats:FindFirstChild("QuestMaxProgress")

    local progress = progressObj and tonumber(progressObj.Value) or 0
    local maxProgress = maxProgressObj and tonumber(maxProgressObj.Value) or 0
    return progress, maxProgress
end

local function clickDialogueButton(btn)
    if not btn or not btn:IsA("GuiButton") then return false end

    local signal = btn.MouseButton1Click
    -- TestAll proved connection:Fire() is often the only effective input
    -- for YBA's ClientFunctions dialogue callbacks.
    if type(getconnections) == "function" then
        local ok, connections = pcall(getconnections, signal)
        if ok and type(connections) == "table" then
            for _, connection in pairs(connections) do
                if connection then
                    local fire = nil
                    pcall(function() fire = connection.Fire end)
                    if type(fire) == "function" then
                        local fired = pcall(function() connection:Fire() end)
                        if fired then return true end
                    end
                    local fn = nil
                    pcall(function() fn = connection.Function end)
                    if type(fn) == "function" and pcall(fn) then
                        return true
                    end
                end
            end
        end
    end

    if type(firesignal) == "function" and pcall(firesignal, signal) then
        return true
    end

    -- VIM needs a visible GUI. Only use when internal input APIs are missing;
    -- caller restores the original ScreenGui state on failure/exit.
    local gui = btn:FindFirstAncestorWhichIsA("ScreenGui")
    if gui then
        pcall(function() gui.Enabled = true end)
    end
    local ok = pcall(function()
        local pos = btn.AbsolutePosition
        local size = btn.AbsoluteSize
        local x = pos.X + size.X * 0.5
        local y = pos.Y + size.Y * 0.5
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, true, game, 1)
        task.wait(0.03)
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, false, game, 1)
    end)
    return ok
end

local function findDialogueOption(optionName)
    local gui = Player.PlayerGui:FindFirstChild("DialogueGui")
    if not gui then return nil end
    local options = gui:FindFirstChild("Options", true)
    if not options then return nil end
    local option = options:FindFirstChild(optionName)
    if not option then return nil end
    return option:FindFirstChildWhichIsA("GuiButton", true)
end


-- New YBA dialogue callbacks (v1.7974+) store the selected option in callback U[1].
-- DialogueAnalyzer confirmed the quest NPC uses the same ClientFunctions callback shape
-- as Merchant: one MouseButton1Click callback, with U[2] pointing at the option ImageLabel.
local function injectDialogueOption(optionName)
    local btn = findDialogueOption(optionName)
    if not btn or not btn.Visible then return false, "not-ready" end

    local getCon = type(getconnections) == "function" and getconnections or nil
    local setUp = type(setupvalue) == "function" and setupvalue
        or (debug and type(debug.setupvalue) == "function" and debug.setupvalue)
    local getUp = type(getupvalue) == "function" and getupvalue
        or (debug and type(debug.getupvalue) == "function" and debug.getupvalue)

    if not getCon or not setUp then return false, "unsupported" end

    local okConnections, connections = pcall(getCon, btn.MouseButton1Click)
    if not okConnections or type(connections) ~= "table" then
        return false, "no-connections"
    end

    for _, connection in ipairs(connections) do
        local fn = connection and (connection.Function or connection["function"])
        if type(fn) == "function" then
            local structurallyValid = true
            if getUp then
                local okU2, u2 = pcall(getUp, fn, 2)
                -- On the mapped ClientFunctions:2063 callback U[2] is the option ImageLabel.
                -- If the executor exposes U[2], reject unrelated callbacks instead of writing U[1].
                if okU2 and u2 ~= nil then
                    structurallyValid = typeof(u2) == "Instance" and (u2 == btn.Parent or btn:IsDescendantOf(u2))
                end
            end

            if structurallyValid then
                local okSet = pcall(setUp, fn, 1, optionName)
                if okSet then
                    local selectedOk, selected = true, nil
                    if getUp then
                        selectedOk, selected = pcall(getUp, fn, 1)
                    end
                    if not selectedOk or (selected ~= nil and tostring(selected) ~= tostring(optionName)) then
                        continue
                    end

                    -- setupvalue only changes the callback's captured selection; it
                    -- does NOT invoke the callback. Fire the actual event now.
                    local invoked = false
                    local fire = nil
                    pcall(function() fire = connection.Fire end)
                    if type(fire) == "function" then
                        invoked = pcall(function() connection:Fire() end)
                    end
                    if not invoked then
                        invoked = pcall(fn)
                    end
                    if invoked then
                        return true, "selected+callback-fired"
                    end
                end
            end
        end
    end

    return false, "callback-mismatch-or-fire-failed"
end

local function dialogueStageSignature()
    local gui = Player.PlayerGui:FindFirstChild("DialogueGui")
    if not gui then return nil end
    local options = gui:FindFirstChild("Options", true)
    if not options then return nil end

    local parts = {}
    for i = 1, 8 do
        local option = options:FindFirstChild("Option" .. i)
        if option and option.Visible then
            local label = option:FindFirstChildWhichIsA("TextLabel", true)
            local button = option:FindFirstChildWhichIsA("TextButton", true)
            local text = (button and button.Text) or (label and label.Text) or ""
            parts[#parts + 1] = "Option" .. i .. "=" .. tostring(text)
        end
    end
    return #parts > 0 and table.concat(parts, " | ") or nil
end

local function findQuestPrompt(questName)
    local cleanName = tostring(questName):gsub("%s*%[Lvl%.?%s*%d+%+%]%s*$", "")
    -- Build a packed list: ipairs stops at the first nil root in a sparse list.
    local roots = {}
    for _, root in ipairs({
        workspace, ReplicatedStorage
    }) do
        for _, name in ipairs(root == workspace and {"Dialogues"} or {"Dialogue", "NewDialogue"}) do
            local found = root:FindFirstChild(name)
            if found then roots[#roots + 1] = found end
        end
    end

    local best, bestScore = nil, -1
    for _, root in ipairs(roots) do
        if root then
            for _, obj in ipairs(root:GetDescendants()) do
                if obj:IsA("ProximityPrompt") then
                    local score = 0
                    local ancestry = obj:GetFullName():lower()
                    local q = questName:lower()
                    local c = cleanName:lower()
                    if ancestry:find(q, 1, true) then score = score + 100 end
                    if c ~= "" and ancestry:find(c, 1, true) then score = score + 60 end
                    local objectText = tostring(obj.ObjectText or ""):lower()
                    if objectText == q or objectText == c then score = score + 80 end
                    if c ~= "" and objectText:find(c, 1, true) then score = score + 40 end
                    if score > bestScore then
                        best, bestScore = obj, score
                    end
                end
            end
        end
    end
    return bestScore > 0 and best or nil
end

local function acceptQuest(questName, token, expectedMode)
    if questOnCooldown and tick() < cooldownUntil then
        local remaining = math.ceil(cooldownUntil - tick())
        moduleLog("INFO", "[CombatFarm] Quest on cooldown, waiting " .. remaining .. " seconds.")
        return false
    end
    questOnCooldown = false

    local beforeProgress, beforeMax = readQuestState()
    local activeIncomplete = (beforeMax or 0) > 0 and (beforeProgress or 0) < (beforeMax or 0)
    local previousCompleted = (beforeMax or 0) > 0 and (beforeProgress or 0) >= (beforeMax or 0)

    local isQuestSwitch = sessionQuestName ~= questName
    if activeIncomplete and not isQuestSwitch then
        questCompleted = false
        return true
    end
    if isQuestSwitch then
        moduleLog("INFO", ("[CombatFarm][QuestSwitch] Requesting %s with previous global progress=%s/%s. Existing quests will not be completed or abandoned.")
            :format(tostring(questName), tostring(beforeProgress), tostring(beforeMax)))
    end

    local prompt = findQuestPrompt(questName)
    if not prompt then
        moduleLog("WARN", "[CombatFarm] New quest ProximityPrompt not found: " .. questName)
        return false
    end

    -- A completed quest must be turned in first. The Dio/Jotaro logs proved that
    -- the ClickContinue page does not spawn automatically after the kill: it is
    -- created only when Dio's prompt is fired again. Do the turn-in explicitly,
    -- invisibly, using the same line-2088 connection:Fire path proven by Analyzer.
    if previousCompleted and not isQuestSwitch then
        moduleLog("INFO", ("[CombatFarm] Previous quest finished (%s/%s). Instant turn-in: %s...")
            :format(tostring(beforeProgress), tostring(beforeMax), tostring(questName)))

        goToSafeSpot("Turning in completed quest")
        local hold = nil
        pcall(function() hold = _movement:Freeze() end)

        local okTurn, turnInfo = runPromptDialogueFast(prompt, token, nil, 4.00, "Quest turn-in", expectedMode or "Quest")

        if hold then
            pcall(function() _movement:Unfreeze(hold) end)
        end

        if not okTurn then
            moduleLog("WARN", "[CombatFarm][FastDialogue] Quest turn-in was not confirmed: " .. tostring(turnInfo or "unknown"))
            return false
        end

        -- Give PlayerStats a tiny settle window. If the same interaction already
        -- activated the repeat quest, avoid firing the prompt a second time.
        local settleUntil = tick() + 0.25
        repeat
            local p, m = readQuestState()
            if (m or 0) > 0 and (p or 0) < (m or 0) then
                questCompleted = false
                sessionQuestName = questName
                moduleLog("INFO", ("[CombatFarm][FastDialogue] Quest reactivated during turn-in: %s | %s/%s")
                    :format(tostring(questName), tostring(p), tostring(m)))
                return true
            end
            task.wait(0.005)
        until tick() >= settleUntil or not isTokenActive(token, expectedMode or "Quest")

        beforeProgress, beforeMax = readQuestState()
        previousCompleted = (beforeMax or 0) > 0 and (beforeProgress or 0) >= (beforeMax or 0)
    end

    moduleLog("INFO", "[CombatFarm] Opening updated quest dialogue: " .. questName)

    -- Use the already-proven existing-dialogue engine AFTER firing the prompt.
    -- Unlike the older quest fast path this handles both Option1 pages (2063)
    -- and option-less ClickContinue pages (2088), which fixes Officer Sam and
    -- other NPCs whose first page is text-only.
    if type(runPromptDialogueFast) == "function" then
        -- A global progress counter may already be 0/1 for a DIFFERENT quest.
        -- For a switch, confirm dialogue completion rather than treating
        -- the old nonzero QuestMaxProgress as an immediate success.
        local completionCheck = nil
        if not isQuestSwitch then
            completionCheck = function()
                local p, m = readQuestState()
                return (m or 0) > 0 and (p or 0) < (m or 0)
            end
        end
        local okFast, fastInfo = runPromptDialogueFast(
            prompt, token, completionCheck, 4.00, "Quest accept", expectedMode or "Quest")

        if okFast then
            local p, m = readQuestState()
            if (m or 0) > 0 and (p or 0) < (m or 0) then
                sessionQuestName = questName
                questCompleted = false
                moduleLog("INFO", ("[CombatFarm][QuestSwitch] Dialogue completed for %s | progress=%s/%s | %s. Kill credit will be verified independently.")
                    :format(tostring(questName), tostring(p), tostring(m), tostring(fastInfo or "fast")))
                return true
            end
            moduleLog("WARN", ("[CombatFarm][QuestSwitch] Dialogue finished for %s but quest progress is not active (%s/%s).")
                :format(tostring(questName), tostring(p), tostring(m)))
        end

        moduleLog("INFO", "[CombatFarm][FastDialogue] Automatic quest route not confirmed; using compatibility route. " .. tostring(fastInfo or ""))
    end

    -- Compatibility route retained for executors where connection/upvalue APIs
    -- are incomplete. This route may be visible/slower but keeps the farm usable.
    -- Do not fire a second prompt on top of an already-open dialogue.
    local existingDialogue = Player.PlayerGui:FindFirstChild("DialogueGui")
    local opened = existingDialogue ~= nil or pcall(function() fireproximityprompt(prompt) end)
    if not opened then
        moduleLog("WARN", "[CombatFarm] Could not trigger quest prompt: " .. questName)
        return false
    end

    local deadline = tick() + 8
    local lastStageSignature = nil
    local lastAdvanceAt = 0
    local internalStages = 0
    local fallbackClicks = 0

    while tick() < deadline and isTokenActive(token, expectedMode or "Quest") do
        local progress, maxProgress = readQuestState()
        local nowActive = (maxProgress or 0) > 0 and (progress or 0) < (maxProgress or 0)
        if nowActive and (not isQuestSwitch or internalStages > 0 or fallbackClicks > 0) then
            sessionQuestName = questName
            questCompleted = false
            moduleLog("INFO", ("[CombatFarm] Quest dialogue advanced: %s | progress=%s/%s internalStages=%d fallbackClicks=%d; kill credit pending")
                :format(questName, tostring(progress), tostring(maxProgress), internalStages, fallbackClicks))
            return true
        end

        local btn = findDialogueOption("Option1")
        local signature = dialogueStageSignature()
        if btn and btn.Visible and signature then
            local isNewStage = signature ~= lastStageSignature
            local retryExpired = (tick() - lastAdvanceAt) >= 0.45
            if isNewStage or retryExpired then
                local okInject = injectDialogueOption("Option1")
                if okInject then
                    internalStages = internalStages + 1
                    lastStageSignature = signature
                    lastAdvanceAt = tick()
                    task.wait(0.04)
                else
                    if clickDialogueButton(btn) then
                        fallbackClicks = fallbackClicks + 1
                        lastStageSignature = signature
                        lastAdvanceAt = tick()
                    end
                    task.wait(0.08)
                end
            else
                task.wait(0.03)
            end
        else
            -- Some quest pages have no options: advance the actual ClickContinue.
            local dlg = Player.PlayerGui:FindFirstChild("DialogueGui")
            local cont = dlg and dlg:FindFirstChild("ClickContinue", true)
            if cont and cont:IsA("GuiButton") then
                clickDialogueButton(cont)
            end
            task.wait(0.04)
        end
    end

    local progress, maxProgress = readQuestState()
    if (maxProgress or 0) > 0 and (progress or 0) < (maxProgress or 0)
        and (not isQuestSwitch or internalStages > 0 or fallbackClicks > 0) then
        sessionQuestName = questName
        questCompleted = false
        moduleLog("INFO", "[CombatFarm] Quest dialogue accepted after settle: " .. questName)
        return true
    end

    local data = questInfo[questName]
    local mappedCooldown = data and tonumber(data.cooldownSeconds) or 0
    if mappedCooldown and mappedCooldown > 0 then
        questOnCooldown = true
        cooldownUntil = tick() + mappedCooldown
        moduleLog("INFO", ("[CombatFarm] Quest appears unavailable; mapped cooldown %ss: %s")
            :format(tostring(mappedCooldown), tostring(questName)))
    else
        questOnCooldown = false
        moduleLog("WARN", "[CombatFarm] Quest acceptance failed; no cooldown is mapped for this normal quest, so it will retry.")
    end
    return false
end

local function collectItem(itemName, requiredAmount, token)
    local inventory = _inventory
    local movement  = _movement
    local startTime = tick()
    while isTokenActive(token, "Quest") and inventory:Count(itemName) < requiredAmount and (tick() - startTime) < 120 do
        local itemModel = nil
        local itemsFolder = workspace.Item_Spawns and workspace.Item_Spawns.Items
        if itemsFolder then
            for _, model in pairs(itemsFolder:GetChildren()) do
                if model:IsA("Model") then
                    local prompt = model:FindFirstChildWhichIsA("ProximityPrompt")
                    if prompt and prompt.ObjectText == itemName and prompt.MaxActivationDistance == 8 then
                        itemModel = model
                        break
                    end
                end
            end
        end
        if itemModel and itemModel.PrimaryPart then
            local hrp = movement:GetCharacter("HumanoidRootPart")
            if hrp then
                local oldCF = hrp.CFrame
                local itemApproach = itemModel.PrimaryPart.CFrame + Vector3.new(0, 3.25, 0)
                local moved = movement:TweenTo(itemApproach)
                if moved then
                    local bv = movement:Freeze()
                    task.wait(0.3)
                    local prompt = itemModel:FindFirstChildWhichIsA("ProximityPrompt")
                    if prompt then fireproximityprompt(prompt) end
                    task.wait(0.6)
                    movement:Unfreeze(bv)
                    movement:TweenToSurface(oldCF, nil, 3.25)
                end
            end
        end
        task.wait(1)
    end
    return inventory:Count(itemName) >= requiredAmount
end

-- Some normal leveling quests open an automatic final DialogueGui after the
-- objective is complete. DialogueAnalyzer mapped Dio/Jotaro's final page as
-- Option1 = "Very well." using the same ClientFunctions:2063 callback used by
-- Merchant and quest acceptance. Hide and clear it before re-taking the quest.
runPromptDialogueFast = function(prompt, token, isComplete, waitTimeout, label, expectedMode, intentTerms, triggerCallback, adoptExistingDialogue)
    if not prompt and type(triggerCallback)~="function" then
        return false, "missing ProximityPrompt/trigger callback"
    end

    waitTimeout = math.max(0.75, tonumber(waitTimeout) or 3.50)
    label = tostring(label or "Quest dialogue")
    local dialogueStartedAt = tick()

    local playerGui = Player:FindFirstChild("PlayerGui")
    if not playerGui then return false, "PlayerGui missing" end

    -- IMPORTANT: this fast quest driver is fully local to CombatFarm.
    -- It does NOT call Inventory dialogue helpers, so Merchant/Auto Sell remains isolated.
    local hiddenGuis = {}
    local function hideDialogue(gui)
        if gui and gui.Parent and gui:IsA("ScreenGui") then
            if hiddenGuis[gui] == nil then
                hiddenGuis[gui] = gui.Enabled
            end
            pcall(function() gui.Enabled = false end)
        end
    end

    -- Never leave a stuck invisible DialogueGui behind after a failed quest.
    -- Restoring the UI is especially important before a future Merchant sale.
    local function finishDialogue(ok, reason)
        for gui, originallyEnabled in pairs(hiddenGuis) do
            if gui and gui.Parent then
                pcall(function() gui.Enabled = originallyEnabled end)
            end
        end
        moduleLog("INFO", ("[CombatFarm][DialogueTiming] %s elapsed=%.3fs; confirmed=%s; %s")
            :format(label, tick() - dialogueStartedAt, tostring(ok), tostring(reason or "")))
        return ok, reason
    end

    local function dialogueGone(originalGui)
        local current = playerGui:FindFirstChild("DialogueGui")
        return current == nil or current ~= originalGui
    end

    local function fireContinueButton(gui)
        if not gui or not gui.Parent then return false, "no-gui" end
        local continueButton = gui:FindFirstChild("ClickContinue", true)
        if not continueButton or not continueButton:IsA("GuiButton") then
            return false, "continue-not-ready"
        end

        local signal = nil
        pcall(function() signal = continueButton.MouseButton1Click end)
        if not signal then
            pcall(function() signal = continueButton.Activated end)
        end
        if not signal then
            return false, "continue-signal-missing"
        end

        -- Same proven order as DialogueAnalyzer TEST ALL, but scoped only to Quest Farm.
        if type(getconnections) == "function" then
            local okConnections, connections = pcall(getconnections, signal)
            if okConnections and type(connections) == "table" then
                for _, connection in ipairs(connections) do
                    local fired = false
                    if connection then
                        if type(connection.Fire) == "function" then
                            fired = pcall(function() connection:Fire() end)
                        end
                        if not fired then
                            local fn = nil
                            pcall(function() fn = connection.Function end)
                            if type(fn) == "function" then
                                fired = pcall(fn)
                            end
                        end
                    end
                    if fired then
                        return true, "connection"
                    end
                end
            end
        end

        if type(firesignal) == "function" then
            local ok = pcall(function() firesignal(signal) end)
            if ok then
                return true, "firesignal"
            end
        end

        return false, "continue-fire-failed"
    end

    local function processExistingDialogue(gui, timeout)
        if not gui or not gui.Parent then return true, "already-closed" end
        hideDialogue(gui)

        local originalGui = gui
        local deadline = tick() + math.max(0.35, timeout or 1.50)
        local lastOptionAdvanceAt = 0
        local lastOptionSignature = nil
                local lastContinueAt = 0
        local optionAdvances = 0
        local continueAdvances = 0
        local intentConfirmed = intentTerms == nil
        local intentDeadline = tick() + 2.0

        local function dialogueMatchesIntent(currentGui)
            if intentTerms == nil then return true end
            if not currentGui then return false end
            local terms = type(intentTerms) == "table" and intentTerms or {intentTerms}
            local fragments = {}
            for _, object in ipairs(currentGui:GetDescendants()) do
                if (object:IsA("TextLabel") or object:IsA("TextButton")) then
                    local visible = false
                    pcall(function() visible = object.Visible end)
                    if visible then
                        local value = ""
                        pcall(function() value = tostring(object.Text or "") end)
                        if value ~= "" then fragments[#fragments + 1] = value:lower() end
                    end
                end
            end
            local combined = table.concat(fragments, " | ")
            for _, term in ipairs(terms) do
                local expected = tostring(term or ""):lower()
                if expected ~= "" and combined:find(expected, 1, true) then
                    return true
                end
            end
            return false
        end

        while tick() < deadline and isTokenActive(token, expectedMode or "Quest") do
            if type(isComplete) == "function" then
                local okDone, done = pcall(isComplete)
                if okDone and done == true then
                    return true, ("complete option=%d continue=%d"):format(optionAdvances, continueAdvances)
                end
            elseif dialogueGone(originalGui) then
                return true, ("closed option=%d continue=%d"):format(optionAdvances, continueAdvances)
            end

            if not intentConfirmed then
                if dialogueMatchesIntent(originalGui) then
                    intentConfirmed = true
                elseif tick() >= intentDeadline then
                    local expected = type(intentTerms) == "table" and table.concat(intentTerms, ", ") or tostring(intentTerms)
                    return false, "dialogue did not contain the required intent text: " .. expected
                else
                    task.wait(0.025)
                    continue
                end
            end

            local current = playerGui:FindFirstChild("DialogueGui")
            if current ~= originalGui then
                if type(isComplete) ~= "function" then
                    return true, ("closed option=%d continue=%d"):format(optionAdvances, continueAdvances)
                end
                originalGui = current
                if not originalGui then
                    task.wait(0.01)
                    continue
                end
            end

            if originalGui then
                hideDialogue(originalGui)

                local option = findDialogueOption("Option1")
                if option and option.Visible then
                    local stage = dialogueStageSignature()
                    local pageChanged = stage ~= lastOptionSignature
                    if pageChanged or tick() - lastOptionAdvanceAt >= 0.60 then
                        lastOptionSignature = stage
                        local advanced, route = injectDialogueOption("Option1")
                        if not advanced then
                            advanced = clickDialogueButton(option)
                            route = "button-event-fallback"
                        end

                        if advanced then
                            optionAdvances = optionAdvances + 1
                            lastOptionAdvanceAt = tick()
                            if optionAdvances <= 4 or optionAdvances % 10 == 0 then
                                moduleLog("INFO",("[CombatFarm][PucciDialogue] Option1 callback fired | count=%d | route=%s")
                                    :format(optionAdvances,tostring(route or "unknown")))
                            end
                            task.wait(0.08)
                        else
                            task.wait(0.05)
                        end
                    else
                        task.wait(0.025)
                    end
                else
                    -- ClickContinue is a page advance, not a held input. Throttle
                    -- it so one unchanged page cannot consume multiple choices.
                    if tick() - lastContinueAt >= 0.25 then
                        local okContinue, route = fireContinueButton(originalGui)
                        if okContinue then
                            continueAdvances = continueAdvances + 1
                            lastContinueAt = tick()
                            if continueAdvances <= 4 or continueAdvances % 10 == 0 then
                                moduleLog("INFO",("[CombatFarm][PucciDialogue] ClickContinue fired | count=%d | route=%s")
                                    :format(continueAdvances,tostring(route or "unknown")))
                            end
                            task.wait(0.08)
                        else
                            task.wait(0.05)
                        end
                    else
                        task.wait(0.025)
                    end
                end
            else
                task.wait(0.01)
            end
        end

        if type(isComplete) == "function" then
            local okDone, done = pcall(isComplete)
            if okDone and done == true then
                return true, ("complete option=%d continue=%d"):format(optionAdvances, continueAdvances)
            end
        elseif dialogueGone(originalGui) then
            return true, ("closed option=%d continue=%d"):format(optionAdvances, continueAdvances)
        end

        return false, ("timeout option=%d continue=%d"):format(optionAdvances, continueAdvances)
    end

    -- Resume an already-open MIH dialogue instead of firing another NPC remote.
    -- If it remains stuck, return without reopening the conversation on retries.
    local stale = playerGui:FindFirstChild("DialogueGui")
    if stale then
        hideDialogue(stale)
        local staleOk, staleInfo = processExistingDialogue(
            stale, adoptExistingDialogue and math.max(waitTimeout,6.0) or 1.25)
        if adoptExistingDialogue then
            if staleOk or not stale.Parent then
                return finishDialogue(true, "resumed existing DialogueGui: "..tostring(staleInfo or "closed"))
            end
            return finishDialogue(false, "existing DialogueGui could not be advanced: "..tostring(staleInfo))
        end
        if not staleOk and stale.Parent then
            return finishDialogue(false, "stale quest DialogueGui could not be cleared: "..tostring(staleInfo))
        end
        task.wait(0.01)
    end

    local gui = nil
    local childConnection = nil
    childConnection = playerGui.ChildAdded:Connect(function(child)
        if child.Name == "DialogueGui" then
            gui = child
            hideDialogue(child)
        end
    end)

    local fired, fireErr = pcall(function()
        if type(triggerCallback)=="function" then
            local result=triggerCallback()
            if result==false then error("custom dialogue trigger returned false") end
            return result
        end
        return fireproximityprompt(prompt)
    end)
    if not fired or fireErr==false then
        if childConnection then pcall(function() childConnection:Disconnect() end) end
        return finishDialogue(false, "prompt/remote trigger failed: " .. tostring(fireErr))
    end

    local appearDeadline = tick() + math.min(waitTimeout, 3.50)
    while not gui and tick() < appearDeadline and isTokenActive(token, expectedMode or "Quest") do
        if type(isComplete) == "function" then
            local okDone, done = pcall(isComplete)
            if okDone and done == true then
                if childConnection then
                    pcall(function() childConnection:Disconnect() end)
                end
                return finishDialogue(true, "quest state changed before DialogueGui")
            end
        end
        local existing = playerGui:FindFirstChild("DialogueGui")
        if existing then
            gui = existing
            hideDialogue(existing)
            break
        end
        task.wait(0.002)
    end

    if childConnection then
        pcall(function() childConnection:Disconnect() end)
    end

    if not gui then
        -- Some quests can update PlayerStats without ever rendering a dialogue.
        if type(isComplete) == "function" then
            local okDone, done = pcall(isComplete)
            if okDone and done == true then
                return finishDialogue(true, "state changed without DialogueGui")
            end
        end
        return finishDialogue(false, label .. " DialogueGui did not appear")
    end

    local okFast, info = processExistingDialogue(gui, waitTimeout)
    if okFast then
        moduleLog("INFO", ("[CombatFarm][LocalDialogue] %s cleared: %s"):format(label, tostring(info or "fast")))
        return finishDialogue(true, info)
    end

    return finishDialogue(false, tostring(info or (label .. " local route failed")))
end

local DIO_HEAVEN_NPC_ALIASES = {
    "Heaven Ascension DIO",
    "Heaven Ascended DIO",
    "DIO (Heaven Ascended)",
    "DIO Heaven Ascension",
}

local function runDioHeavenQuest(token)
    local dialogueRoot = ReplicatedStorage:FindFirstChild("Dialogue")
    local questDialogue = dialogueRoot and dialogueRoot:FindFirstChild("Heaven Ascension DIO Quest")
    local character = Player.Character
    local remote = character and character:FindFirstChild("RemoteEvent")

    if not questDialogue or not remote or not remote:IsA("RemoteEvent") then
        moduleLog("WARN", "[CombatFarm][Quest][DIO OH] Jotaro quest dialogue or Character RemoteEvent is unavailable.")
        return false
    end

    local fired, fireError = pcall(function()
        auditedFire(remote, "PromptTriggered", questDialogue)
    end)
    if not fired then
        moduleLog("WARN", "[CombatFarm][Quest][DIO OH] Jotaro quest remote failed: " .. tostring(fireError))
        return false
    end

    moduleLog("INFO", "[CombatFarm][Quest][DIO OH] Fired Heaven Ascension DIO quest remote; searching for the boss.")
    if not waitToken(0.45, token, "Quest") then return false end

    local deadline = tick() + 90
    local nextLog = tick() + 20
    local target, source = getClosestNPCByAliases(DIO_HEAVEN_NPC_ALIASES)
    while isTokenActive(token, "Quest") and not target and tick() < deadline do
        if tick() >= nextLog then
            nextLog = tick() + 20
            moduleLog("INFO", "[CombatFarm][Quest][DIO OH] Waiting for a live Heaven Ascension DIO model.")
        end
        task.wait(0.25)
        target, source = getClosestNPCByAliases(DIO_HEAVEN_NPC_ALIASES)
    end

    if not isTokenActive(token, "Quest") then return false end
    if not target then
        moduleLog("WARN", "[CombatFarm][Quest][DIO OH] No live Heaven Ascension DIO model matched the known aliases within 90 seconds.")
        return false
    end

    local targetName = tostring(target.Name)
    moduleLog("INFO", "[CombatFarm][Quest][DIO OH] Boss confirmed: " .. targetName .. " | source=" .. tostring(source or "unknown"))
    local ok, defeated = pcall(killTarget, targetName, token, nil, target)
    if not ok then
        moduleLog("ERROR", "[CombatFarm][Quest][DIO OH] Shared combat routine failed: " .. tostring(defeated))
        return false
    end
    if defeated == true then
        moduleLog("INFO", "[CombatFarm][Quest][DIO OH] Heaven Ascension DIO defeated.")
        return true
    end
    moduleLog("WARN", "[CombatFarm][Quest][DIO OH] Shared combat routine did not confirm the defeat.")
    return false
end

local function runQuestFarm(token)
    local autoChoose = _config:Get("AutoChooseQuest")
    if autoChoose then
        currentQuest = getBestQuest()
    else
        currentQuest = _config:Get("SelectedQuest")
    end

    if not currentQuest or currentQuest == "" then
        moduleLog("INFO", "[CombatFarm] No quest selected or found.")
        return false
    end

    local data = questInfo[currentQuest]
    if not data then
        moduleLog("WARN", "[CombatFarm] Quest was detected by the UI but its objective is not mapped yet: " .. tostring(currentQuest))
        return false
    end
    if data.special == "DIO_HEAVEN" then
        moduleLog("INFO", "[CombatFarm][Quest] Running Heaven Ascension DIO as a Quest Farm objective.")
        return runDioHeavenQuest(token)
    end
    if data.special then
        moduleLog("WARN", "[CombatFarm] Special quest is visible but not automated yet: " .. tostring(currentQuest) .. " (" .. tostring(data.special) .. ").")
        return false
    end

    local beforeProgress, beforeMax = readQuestState()
    moduleLog("INFO", ("[CombatFarm][QuestState] Starting %s quest=%s target=%s previous=%s/%s")
        :format(autoChoose and "AutoChoose" or "Manual", tostring(currentQuest),
            tostring(data.enemy or data.item or "unknown"), tostring(beforeProgress), tostring(beforeMax)))

    if not acceptQuest(currentQuest, token) then
        return false
    end
    -- PlayerStats can replicate one or two ticks after DialogueGui closes.
    -- Confirm an active quest before targeting any NPC.
    local progress, maxProgress = readQuestState()
    local syncDeadline = tick() + 1.25
    while (maxProgress or 0) <= 0 and tick() < syncDeadline do
        if not waitToken(0.05, token, "Quest") then return false end
        progress, maxProgress = readQuestState()
    end
    if (maxProgress or 0) <= 0 then
        moduleLog("WARN", "[CombatFarm] Quest dialogue ended but no active QuestMaxProgress replicated.")
        return false
    end

    if data.enemy then
        local consecutiveUncreditedKills = 0
        while isTokenActive(token, "Quest") do
            progress, maxProgress = readQuestState()
            if (maxProgress or 0) > 0 and (progress or 0) >= (maxProgress or 0) then
                questCompleted = true
                moduleLog("INFO", ("[CombatFarm] Quest objective complete: %s | %s/%s")
                    :format(tostring(currentQuest), tostring(progress), tostring(maxProgress)))
                goToSafeSpot("Quest objective complete; ready to turn in")
                return true
            end

            local progressBeforeKill, maxBeforeKill = progress, maxProgress
            local ok = killTarget(data.enemy, token)
            if not isTokenActive(token, "Quest") then return false end
            if ok then
                local afterProgress, afterMax = readQuestState()
                if afterProgress ~= progressBeforeKill or afterMax ~= maxBeforeKill then
                    consecutiveUncreditedKills = 0
                else
                    consecutiveUncreditedKills = consecutiveUncreditedKills + 1
                    moduleLog("WARN", ("[CombatFarm][QuestSwitch] %s spawn was not credited to %s (%d/5); skipping it and immediately searching another alive spawn.")
                        :format(tostring(data.enemy), tostring(currentQuest), consecutiveUncreditedKills))
                    if consecutiveUncreditedKills >= 5 then
                        sessionQuestName = nil
                        moduleLog("WARN", "[CombatFarm][QuestSwitch] Five uncredited spawns observed; revalidating the selected quest dialogue.")
                        return false
                    end
                end
                if not waitToken(0.02, token, "Quest") then return false end
            else
                if not waitToken(0.50, token, "Quest") then return false end
            end
        end
        return false
    elseif data.item then
        local ok = collectItem(data.item, data.amount, token)
        if ok then
            local p, m = readQuestState()
            if (m or 0) > 0 and (p or 0) >= (m or 0) then
                questCompleted = true
            end
        end
        return ok
    end
    return false
end

-- =============================================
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
-- PUBLIC API
-- =============================================
local function startMode(mode)
    if true then return false, "[SafetyReview] Automated combat/quest workers are disabled; play through the normal game controls" end
    local m=_G.WhiteHubModules
    if m and m.AutoPrestigeRuntime and m.AutoPrestigeRuntime:IsBusy() then return false,"Auto Prestige pending" end
    if isRunning and activeMode == mode then return end

    -- Invalidate any previous worker before starting a new one.
    runId = runId + 1
    stopRequested = false
    activeMode = mode
    isRunning = true

    local token = runId
    if mode == "Quest" then
        sessionQuestName = nil
        questCompleted = false
        questOnCooldown = false
    end

    pauseItemFarmForCombat()
    moduleLog("INFO", "[CombatFarm] Starting " .. mode .. " farming (single-worker mode).")
    task.spawn(function()
        -- Let an in-flight item pickup finish before owning HRP movement.
        if not waitToken(0.85, token, mode) then return end
        local ok, err = pcall(farmLoop, token)
        if not ok then
            moduleLog("ERROR", "[CombatFarm][Worker] " .. tostring(err))
        end
        if token == runId then
            isRunning = false
            activeMode = nil
            _movement:SetNoclip(false)
            _movement:ClearFocus()
            _movement:FixCamera()
            goToSafeSpot("Combat worker ended")
            resumeItemFarmAfterCombat()
        end
    end)
end



function CombatFarm:GetRemoteTargetCatalog()
    local quests = {}
    local questOptions = {
        "Officer Sam [Lvl. 1+]",
        "Deputy Bertrude [Lvl. 10+]",
        "Abbacchio's Partner [Lvl 15+]",
        "Homeless Man Jill [Lvl. 15+]",
        "Dracula [Lvl. 20+]",
        "William Zeppeli [Lvl. 25+]",
        "Doppio [Lvl. 30+]",
        "Dio [Lvl. 35+]",
        "Heaven Ascension DIO",
    }
    for _, name in ipairs(questOptions) do
        local data = questInfo and questInfo[name]
        if data and (data.special == nil or data.special == "DIO_HEAVEN") then
            quests[#quests + 1] = name
        end
    end

    -- Match the in-game NPC dropdown: only direct Living children with a Spawn marker.
    local unique, npcs = {}, {}
    local living = workspace:FindFirstChild("Living")
    if living then
        for _, object in ipairs(living:GetChildren()) do
            local name = tostring(object.Name or "")
            if object:FindFirstChild("Spawn") and name ~= "" and #name <= 80
                and not name:find("[%c]") and not unique[name] then
                unique[name] = true
                npcs[#npcs + 1] = name
            end
        end
    end
    table.sort(npcs)
    while #npcs > 25 do table.remove(npcs) end
    return { quests = quests, npcs = npcs }
end

function CombatFarm:GetItemFarmIntent()
    if itemFarmPausedByCombat then
        return itemFarmWasEnabled == true
    end
    return _config ~= nil and _config:Get("FarmEnabled") == true or false
end

function CombatFarm:SetItemFarmIntent(enabled)
    if not _config then return false, "CombatFarm configuration is unavailable" end
    enabled = enabled == true
    if itemFarmPausedByCombat then
        itemFarmWasEnabled = enabled
        _config:Set("FarmEnabled", false, true)
        return true
    end
    return _config:Set("FarmEnabled", enabled)
end

function CombatFarm:GetSkillCatalog()
    local standName, _, preset = getStandPreset()
    local source = "generic"
    local sourceSkills = preset

    if preset then
        source = "stand-preset"
    else
        local guiDetected = scanGuiSkillCatalog()
        if #guiDetected > 0 then
            source = "gui-detected"
            sourceSkills = guiDetected
        else
            sourceSkills = GENERIC_MOBILE_SKILLS
        end
    end

    local skills = {}
    for _, entry in ipairs(sourceSkills) do
        local profile = getSkillProfile(entry.key)
        skills[#skills + 1] = {
            key = entry.key,
            name = entry.name,
            closeCast = (entry.closeCast == true) or (profile and profile.closeCast == true) or false,
        }
    end
    return {
        stand = standName,
        source = source,
        skills = skills,
    }
end

function CombatFarm:StartNPC()
    startMode("NPC")
end

function CombatFarm:StartQuest()
    startMode("Quest")
end

-- One-shot PvP target mode. It reuses XenonLock's Stand positioning and attack
-- scheduler, but never moves the local player's character root toward the target.
-- `target` may be a Player, a UserId or an exact Player.Name (legacy API).
-- `onFinished(reason,level)` runs whenever the lock ends, including manual Stop().
local function resolvePlayerTarget(target)
    if typeof(target)=="Instance" then
        if target:IsA("Player") and target.Parent==Players then return target end
        return nil
    end
    if type(target)=="number" then return Players:GetPlayerByUserId(target) end
    if type(target)=="string" and target~="" then
        local found=Players:FindFirstChild(target)
        if found and found:IsA("Player") then return found end
    end
    return nil
end

-- Requires a live StandMorph with a root part; a saved Stand name alone is not enough.
local function waitForStandReady(character,token,timeout)
    local deadline=tick()+timeout
    while tick()<deadline do
        if not isTokenActive(token,"PlayerTarget") or Player.Character~=character then
            return false
        end
        local ready=summonedState(character)
        local morph=character:FindFirstChild("StandMorph")
        local part=morph and (morph:FindFirstChild("HumanoidRootPart") or morph.PrimaryPart)
        if ready and part and part.Parent then return true end
        ensureStandSummoned(character)
        task.wait(0.1)
    end
    return false
end

function CombatFarm:StartPlayerTarget(target,onFinished)
    if true then return false, "[SafetyReview] Script-driven player targeting is disabled" end
    local function refuse(reason)
        moduleLog("WARN","[CombatFarm][PlayerTarget] Start refused: "..reason)
        return false,reason
    end
    if target==nil or target=="" then return refuse("Select a player first") end
    local targetPlayer=resolvePlayerTarget(target)
    if not targetPlayer then return refuse("Selected player is no longer in this server") end
    if targetPlayer==Player then return refuse("Cannot target the local player") end

    local localCharacter=_movement and _movement:GetCharacter()
    local localHumanoid=localCharacter and localCharacter:FindFirstChildWhichIsA("Humanoid")
    if not localCharacter or not localHumanoid or localHumanoid.Health<=0
        or not localCharacter:FindFirstChild("HumanoidRootPart")
        or not localCharacter:FindFirstChild("RemoteFunction") then
        return refuse("Local character is not ready")
    end
    if not _inventory or not _inventory:HasStand() then
        return refuse("Player Target requires a Stand")
    end

    local targetCharacter=targetPlayer.Character
    local targetHumanoid=targetCharacter and targetCharacter:FindFirstChildWhichIsA("Humanoid")
    local targetRoot=targetCharacter and targetCharacter:FindFirstChild("HumanoidRootPart")
    if not targetCharacter or not targetHumanoid or targetHumanoid.Health<=0 or not targetRoot then
        return refuse("Selected player has no living character")
    end

    local modules=_G.WhiteHubModules
    if modules and modules.AutoPrestigeRuntime and modules.AutoPrestigeRuntime.IsBusy
        and modules.AutoPrestigeRuntime:IsBusy() then
        return refuse("Auto Prestige is active")
    end
    if modules and modules.StandFarm and type(modules.StandFarm.IsRunning)=="function"
        and modules.StandFarm:IsRunning() then
        return refuse("Stand Farm is running")
    end
    if modules and modules.CommunityFeatures and type(modules.CommunityFeatures.IsPiloting)=="function"
        and modules.CommunityFeatures:IsPiloting() then
        return refuse("Stand Pilot is active")
    end
    if _config and (_config:Get("NPCFarmEnabled")==true or _config:Get("QuestFarmEnabled")==true
        or _config:Get("EventItemsFarmEnabled")==true or _config:Get("AutoPrestige")==true) then
        return refuse("Disable NPC/Quest/Events Items Farm and Auto Prestige first")
    end
    if isRunning or activeMode~=nil or outstandingTasks>0 then
        return refuse(("CombatFarm busy (mode=%s)"):format(tostring(activeMode)))
    end

    runId=runId+1
    local token=runId
    stopRequested=false
    activeMode="PlayerTarget"
    isRunning=true
    pauseItemFarmForCombat()
    local targetName=targetPlayer.Name
    moduleLog("INFO",("[CombatFarm][PlayerTarget] Selected %s (UserId %s); character validated, Stand-only lock starting.")
        :format(targetName,tostring(targetPlayer.UserId)))

    task.spawn(function()
        local reason,level="Target lock finished","INFO"
        local ok,err=pcall(function()
            local function live() return isTokenActive(token,"PlayerTarget") end
            if not waitToken(0.35,token,"PlayerTarget") then reason="Cancelled before lock"; return end

            -- An Item Farm action that already started must finish before the lock.
            local farm=modules and modules.Farm
            if farm and type(farm.IsBusy)=="function" then
                local deadline=tick()+3
                while live() and farm:IsBusy() and tick()<deadline do task.wait(0.1) end
                if live() and farm:IsBusy() then
                    reason,level="Item Farm action is still finishing; try again","WARN"
                    return
                end
            end
            if not live() then reason="Cancelled before lock"; return end

            if not waitForStandReady(localCharacter,token,6) then
                if live() then
                    reason,level="Stand could not be confirmed (no live StandMorph)","WARN"
                else
                    reason="Cancelled while confirming Stand"
                end
                return
            end
            moduleLog("INFO","[CombatFarm][PlayerTarget] Stand confirmed: "..tostring(getCurrentStandName()))

            if targetPlayer.Parent~=Players then
                reason,level="Target left the server before lock","WARN"; return
            end
            local hum=targetCharacter and targetCharacter:FindFirstChildWhichIsA("Humanoid")
            if targetPlayer.Character~=targetCharacter or not hum or hum.Health<=0 then
                reason,level="Target changed character or died before lock","WARN"; return
            end

            local result=killTarget(targetName,token,nil,targetCharacter,"Player",targetPlayer)
            local ownerHum=Player.Character and Player.Character:FindFirstChildWhichIsA("Humanoid")
            if result==true then
                reason="Target eliminated: "..targetName
            elseif token~=runId or stopRequested then
                reason="Cancelled manually"
            elseif targetPlayer.Parent~=Players then
                reason,level="Target left the server: "..targetName,"WARN"
            elseif targetPlayer.Character~=targetCharacter then
                reason,level="Target respawned or changed Character; start again to re-target","WARN"
            elseif Player.Character~=localCharacter or not ownerHum or ownerHum.Health<=0 then
                reason,level="Local character died or respawned","WARN"
            else
                reason,level="Lock ended without confirmed elimination","WARN"
            end
        end)
        if not ok then reason,level="Execution failed: "..tostring(err),"ERROR" end
        moduleLog(level,"[CombatFarm][PlayerTarget] "..reason)
        if token==runId and activeMode=="PlayerTarget" then
            isRunning=false
            activeMode=nil
            _movement:SetNoclip(false)
            _movement:ClearFocus()
            _movement:FixCamera()
            resumeItemFarmAfterCombat()
            moduleLog("INFO","[CombatFarm][PlayerTarget] State restored; Item Farm resumed when permitted.")
        end
        -- Always report the end (manual Stop, another mode taking over, target gone...) so the UI toggle resets.
        if type(onFinished)=="function" then pcall(onFinished,reason,level) end
    end)
    return true,"Stand-only target lock started for "..targetName
end

-- AutoPrestige reuses XenonLock instead of maintaining a second NPC combat loop.
-- This synchronous, scoped entry point owns combat only for one progression step.
function CombatFarm:DefeatTarget(targetName,onStep)
    if true then return false, "[SafetyReview] Auto Prestige combat is held; defeat NPCs through normal in-game controls" end
    if type(targetName)~="string" or targetName=="" then
        return false,"Invalid NPC name"
    end
    local env=getgenv and getgenv() or _G
    if not _config or _config:Get("AutoPrestige")~=true or env.AutoPrestigeEnabled~=true then
        return false,"Auto Prestige is not active"
    end
    if isRunning or activeMode~=nil or outstandingTasks>0 then
        local reason=("CombatFarm busy (mode=%s running=%s tasks=%s)")
            :format(tostring(activeMode),tostring(isRunning),tostring(outstandingTasks))
        moduleLog("WARN","[CombatFarm][AutoPrestige] "..reason)
        return false,reason
    end

    runId=runId+1
    local token=runId
    stopRequested=false
    activeMode="AutoPrestige"
    isRunning=true
    pauseItemFarmForCombat()
    moduleLog("INFO","[CombatFarm][AutoPrestige] Shared XenonLock target request: "..targetName)

    local targetAvailable=nil
    local nextTargetStatusAt=tick()+30
    while isTokenActive(token) and not targetAvailable do
        targetAvailable=getClosestNPC(targetName)
        if not targetAvailable and tick()>=nextTargetStatusAt then
            nextTargetStatusAt=tick()+30
            local living=workspace:FindFirstChild("Living")
            local candidates={}
            for _,model in ipairs(living and living:GetChildren() or {}) do
                if tostring(model.Name):lower():find("security",1,true) then
                    candidates[#candidates+1]=tostring(model.Name)
                    if #candidates>=8 then break end
                end
            end
            moduleLog("INFO","[CombatFarm][AutoPrestige] Still waiting for '"..targetName
                .."' spawn; security-like models="
                ..(#candidates>0 and table.concat(candidates,", ") or "none")
                .."; no spawn timeout.")
        end
        if not targetAvailable then task.wait(0.25) end
    end

    if targetAvailable then
        moduleLog("INFO","[CombatFarm][AutoPrestige] Target found: "..tostring(targetAvailable.Name))
    end

    local ok,result=false,false
    if targetAvailable and isTokenActive(token) then
        -- Pass the exact spawn selected above; do not run a second nearest-target scan.
        ok,result=pcall(killTarget,targetName,token,onStep,targetAvailable)
    end
    if token==runId then
        local keepVampireStandCamera = false
        if targetName == "Vampire" and _config:Get("AutoPrestige") == true
            and env.AutoPrestigeEnabled == true then
            local progress, maxProgress = readQuestState()
            -- Only a credited kill (killTarget returned true) may keep the loop state; a failure,
            -- respawn or cancellation always takes the full cleanup path below.
            keepVampireStandCamera = ok and result == true
                and (tonumber(maxProgress) or 0) > 0
                and (tonumber(progress) or 0) < (tonumber(maxProgress) or 0)
        end

        isRunning=false
        activeMode=nil
        if not keepVampireStandCamera then
            _movement:SetNoclip(false)
            _movement:ClearFocus()
            _movement:FixCamera()
        else
            -- Credited kill with the objective still open: keep only the Stand camera.
            -- The owner is parked below (the 35-stud under-target hold would free-fall).
            _movement:SetNoclip(false)
            local characterNow = _movement:GetCharacter()
            local standNow = characterNow and characterNow:FindFirstChild("StandMorph")
            local standRootNow = standNow and (standNow:FindFirstChild("HumanoidRootPart") or standNow.PrimaryPart)
            if standRootNow then
                pcall(function()
                    local camera = workspace.CurrentCamera
                    if camera then
                        camera.CameraType = Enum.CameraType.Custom
                        camera.CameraSubject = standRootNow
                    end
                    _movement:SetFocusOnPart(standRootNow)
                end)
            end
            moduleLog("INFO", "[CombatFarm][AutoPrestige] Parking owner at the safe spot and keeping the Stand camera between Vampire kills.")
        end

        if targetName == "Vampire" and _config:Get("AutoPrestige") == true
            and env.AutoPrestigeEnabled == true then
            if keepVampireStandCamera then
                -- Existing routine: noclip on, teleport, zero velocity, noclip off; camera preserved.
                goToSafeSpot("Vampire kill credited; parked until the next spawn", true, true)
                _movement:SetNoclip(false)
            else
                -- Objective complete, failure, respawn or cancel: recover the owner from the
                -- under-target position with the same routine NPC Farm uses between targets.
                goToSafeSpot((ok and result==true) and "Auto Prestige Vampire objective complete"
                    or "Vampire lock ended without a credited kill", false, true)
                _movement:SetNoclip(false)
                _movement:ClearFocus()
                _movement:FixCamera()
                resumeItemFarmAfterCombat()
            end
        else
            if ok and result==true then
                goToSafeSpot("Auto Prestige target defeated")
            end
            resumeItemFarmAfterCombat()
        end
    end

    if not ok then
        moduleLog("ERROR","[CombatFarm][AutoPrestige] "..tostring(result))
        return false,tostring(result)
    end
    if result==true then
        return true
    end
    return false,"Target not defeated yet"
end


local function standFarmModeActive()
    return _config and _config:Get("StandFarmEnabled")==true
        and (_config:Get("StandFarmAutoRequiem")==true or _config:Get("StandFarmAutoMIH")==true)
end

local function startStandFarmCombat(label)
    if true then return nil, "[SafetyReview] Stand Farm combat progression is held; use normal in-game combat" end
    if not standFarmModeActive() then return nil, "Stand Farm progression is disabled" end
    if isRunning or activeMode~=nil then
        return nil, ("CombatFarm busy (mode=%s running=%s tasks=%s)")
            :format(tostring(activeMode),tostring(isRunning),tostring(outstandingTasks))
    end
    if outstandingTasks>0 then
        -- These are auxiliary RemoteFunction/watch tasks, not movement owners.
        -- Stop invalidates the previous run token; they must not block a fresh
        -- Stand Farm progression attempt after reset/rejoin.
        moduleLog("INFO",("[CombatFarm][StandFarm][Recovery] Combat owner is free; resuming while %d background task(s) drain.")
            :format(outstandingTasks))
    end
    runId=runId+1
    local token=runId
    stopRequested=false
    activeMode="StandFarm"
    isRunning=true
    pauseItemFarmForCombat()
    moduleLog("INFO","[CombatFarm][StandFarm] "..tostring(label))
    return token
end

local function finishStandFarmCombat(token, reason)
    if token~=runId then return end
    isRunning=false
    activeMode=nil
    stopRequested=false
    if _movement then
        pcall(function() _movement:SetNoclip(false) end)
        pcall(function() _movement:ClearFocus() end)
        pcall(function() _movement:FixCamera() end)
    end
    resumeItemFarmAfterCombat()
    if reason and reason~="" then
        moduleLog("INFO","[CombatFarm][StandFarm] "..tostring(reason))
    end
end

local function standFarmPrompt(promptName)
    local prompt=findQuestPrompt(promptName)
    if prompt then return prompt end
    -- Exact NPC-name fallback for models whose prompt ancestry omits the level suffix.
    local dialogues=workspace:FindFirstChild("Dialogues")
    if not dialogues then return nil end
    local wanted=normalizeCombatName(promptName)
    local best,bestScore=nil,-1
    for _,instance in ipairs(dialogues:GetDescendants()) do
        if instance:IsA("ProximityPrompt") then
            local ancestry=normalizeCombatName(instance:GetFullName())
            local objectText=normalizeCombatName(instance.ObjectText)
            local score=0
            if ancestry:find(wanted,1,true) then score=score+100 end
            if objectText==wanted then score=score+80 end
            if objectText~="" and wanted:find(objectText,1,true) then score=score+30 end
            if score>bestScore then best,bestScore=instance,score end
        end
    end
    return bestScore>0 and best or nil
end

local function runStandFarmDialogue(promptName,label)
    local token,reason=startStandFarmCombat(label)
    if not token then return false,reason end
    local ok,result=false,"NPC prompt not found: "..tostring(promptName)
    local prompt=standFarmPrompt(promptName)
    if prompt and isTokenActive(token,"StandFarm") then
        ok,result=runPromptDialogueFast(prompt,token,nil,5.0,label or promptName,"StandFarm")
    end
    if token==runId then finishStandFarmCombat(token,ok and "NPC dialogue completed" or tostring(result)) end
    return ok,result
end

local function readPucciObjectiveText()
    -- Quest trackers can live outside the legacy HUD container. Search every
    -- PlayerGui descendant, including hidden quest panels that retain text.
    local gui=Player:FindFirstChild("PlayerGui")
    local parts,seen={},{}
    local function add(value)
        local clean=tostring(value or ""):gsub("%s+"," ")
        if clean=="" or #clean>500 then return end
        local key=clean:lower()
        if seen[key] then return end
        seen[key]=true
        parts[#parts+1]=clean
    end

    if gui then
        for _,obj in ipairs(gui:GetDescendants()) do
            -- Never read WHITE HUB's own interface (its "QuestPage"/status text caused false Pucci matches).
            local ownRoot=obj:FindFirstAncestorOfClass("ScreenGui")
            local isHubGui=ownRoot~=nil and string.sub(ownRoot.Name,1,8)=="WhiteHub"
            -- QuestCompleted/QuestFailed are one-shot HUD popups that keep stale text ("Quest: Kill Dio").
            local isPopup=false
            do
                local okPath,fullName=pcall(function() return obj:GetFullName() end)
                local lowerName=okPath and tostring(fullName):lower() or ""
                isPopup=lowerName:find(".questcompleted",1,true)~=nil or lowerName:find(".questfailed",1,true)~=nil
            end
            if not isHubGui and not isPopup and (obj:IsA("TextLabel") or obj:IsA("TextButton") or obj:IsA("TextBox")) then
                local value=tostring(obj.Text or "")
                if value~="" and #value<500 then
                    local path=""
                    pcall(function() path=obj:GetFullName() end)
                    local lower=value:lower():gsub("’","'")
                    local pathLower=path:lower()
                    local questPath=pathLower:find("quest",1,true)
                        or pathLower:find("mission",1,true)
                        or pathLower:find("objective",1,true)
                    local relevant=questPath
                        or lower:find("pucci",1,true)
                        or lower:find("green baby",1,true)
                        or lower:find("sinner",1,true)
                        or lower:find("thug",1,true)
                        or lower:find("vampire",1,true)
                        or lower:find("corrupt police",1,true)
                        or lower:find("jotaro",1,true)
                        or lower:find("dio's bone",1,true)
                        or lower:find("dios bone",1,true)
                        or lower:find("path to heaven",1,true)
                        or lower:find("jotaro's disc",1,true)
                        or lower:find("zombie hench",1,true)
                        or lower:find("defeat",1,true)
                        or lower:find("kill",1,true)
                        or lower:find("progress",1,true)
                        or lower:match("%d+%s*/%s*%d+")
                    if relevant then
                        local visible=obj.Visible
                        local parent=obj.Parent
                        while parent and parent~=gui do
                            if parent:IsA("GuiObject") and not parent.Visible then visible=false end
                            if parent:IsA("ScreenGui") and not parent.Enabled then visible=false end
                            parent=parent.Parent
                        end
                        if visible or questPath then
                            add((questPath and (path..": ") or "")..value)
                        end
                    end
                end
            end
        end
    end

    local stats=Player:FindFirstChild("PlayerStats")
    if stats then
        for _,obj in ipairs(stats:GetDescendants()) do
            local name=tostring(obj.Name or ""):lower()
            if (obj:IsA("StringValue") or obj:IsA("IntValue") or obj:IsA("NumberValue"))
                and (name:find("quest",1,true) or name:find("mission",1,true)
                    or name:find("objective",1,true)) then
                add(obj.Name..": "..tostring(obj.Value))
            end
        end
    end
    return table.concat(parts," | ")
end

local function pucciTargetForState(progress,maxProgress)
    local fixed = {
        [30] = "Thug",
        [25] = "Alpha Thug",
        [20] = "Corrupt Police",
        [15] = "Zombie Henchman",
        [10] = "Vampire",
    }
    if fixed[maxProgress] then return fixed[maxProgress] end

    if maxProgress == 100 then
        if progress < 30 then return "Thug" end
        if progress < 55 then return "Alpha Thug" end
        if progress < 75 then return "Corrupt Police" end
        if progress < 90 then return "Zombie Henchman" end
        if progress < 100 then return "Vampire" end
    end

    -- HUD text is only a fallback for an unfamiliar server-side counter shape.
    local text = readPucciObjectiveText()
    local matches = {}
    for _, pair in ipairs({
        {"alpha thug", "Alpha Thug"},
        {"corrupt police", "Corrupt Police"},
        {"zombie henchman", "Zombie Henchman"},
        {"vampire", "Vampire"},
        {"thug", "Thug"},
    }) do
        if text:find(pair[1], 1, true) then
            matches[#matches + 1] = pair[2]
        end
    end
    if #matches == 1 then return matches[1] end
    return nil
end

local function identifyPucciGreenBabyQuest(progress,maxProgress,objectiveText)
    progress=tonumber(progress) or 0
    maxProgress=tonumber(maxProgress) or 0
    local text=tostring(objectiveText or readPucciObjectiveText()):lower():gsub("’","'")
    if text:find("pucci",1,true) or text:find("enrico",1,true)
        or text:find("green baby",1,true) or text:find("sinner",1,true) then
        return true,"quest tracker text explicitly identifies Pucci/Green Baby"
    end

    local target=pucciTargetForState(progress,maxProgress)
    if target then
        local targetText=target:lower()
        if text:find(targetText,1,true) then
            return true,"quest tracker objective matches "..target.." ("..progress.."/"..maxProgress..")"
        end
    end

    -- The five Green Baby stages use a distinct objective-size sequence.
    -- QuestProgress survives a rejoin, while sessionQuestName is runtime-only.
    local pucciStageCounts={[30]=true,[25]=true,[20]=true,[15]=true,[10]=true}
    local stats=Player:FindFirstChild("PlayerStats")
    local standValue=stats and stats:FindFirstChild("Stand")
    local levelValue=stats and stats:FindFirstChild("Level")
    local standName=tostring(standValue and standValue.Value or "")
    local level=tonumber(levelValue and levelValue.Value) or 0
    if pucciStageCounts[maxProgress] and standName=="Whitesnake" and level>=40 then
        return true,("Pucci stage signature recovered from objective size %d and Whitesnake at level %d")
            :format(maxProgress,level)
    end
    return false,"no Pucci quest signature found in visible quest text or PlayerStats"
end


function CombatFarm:RunPucciGreenBabyQuest()
    if true then return false, "[SafetyReview] Script-driven quest/dialogue actions are disabled; interact in-game manually" end
    if not standFarmModeActive() or _config:Get("StandFarmAutoMIH")~=true then
        return false,"Auto MIH is disabled"
    end
    if _inventory:Count("Green Baby")>0 then return true,"Green Baby already in inventory" end

    -- Pucci's Green Baby chain requires the Heaven's Plan unlock item.
    -- Buy it through the same verified Shop remote used by the MIH corpse-part stage.
    local diaryName="Dio's Diary"
    local diaryPrice=20000
    if _inventory:Count(diaryName)<1 then
        moduleLog("INFO","[CombatFarm][StandFarm][MIH][Shop] Dio's Diary missing; checking shop purchase before opening Pucci")
        local money=_inventory:GetMoney()
        if money<diaryPrice then
            local modules=_G.WhiteHubModules
            local farm=modules and modules.Farm
            if not farm or type(farm.FarmMoney)~="function" then
                return false,("Dio's Diary is missing and the shop budget is unavailable: have $%d, need $%d")
                    :format(money,diaryPrice)
            end
            local function moneyOwnerActive()
                return standFarmModeActive()
                    and _config:Get("StandFarmAutoMIH")==true
                    and not _config:Get("FarmEnabled")
            end
            moduleLog("INFO",("[CombatFarm][StandFarm][MIH][Money] Funding Dio's Diary shop purchase: $%d / $%d")
                :format(money,diaryPrice))
            local funded,fundReason=farm:FarmMoney(moneyOwnerActive,diaryPrice)
            if not funded or _inventory:GetMoney()<diaryPrice then
                return false,"Could not fund Dio's Diary purchase: "..tostring(fundReason)
            end
        end

        local retryAt=mihShopRetryAfter[diaryName] or 0
        if tick()<retryAt then
            return false,"Waiting for the previous Dio's Diary shop request to resolve; no duplicate purchase sent"
        end
        local beforeCount=_inventory:Count(diaryName)
        local beforeMoney=_inventory:GetMoney()
        local character=Player.Character
        local remote=character and character:FindFirstChild("RemoteEvent")
        if not remote or not remote:IsA("RemoteEvent") then
            return false,"Character.RemoteEvent unavailable for Dio's Diary shop purchase"
        end
        mihShopRetryAfter[diaryName]=tick()+60
        local requestOk,requestErr=pcall(function()
            auditedFire(remote,"PurchaseShopItem",{ItemName="1x DIO's Diary"})
        end)
        if not requestOk then
            return false,"Dio's Diary PurchaseShopItem request failed: "..tostring(requestErr)
        end
        local deadline=tick()+6.0
        while tick()<deadline and Player.Character==character
            and _inventory:Count(diaryName)<=beforeCount do
            task.wait(0.1)
        end
        if _inventory:Count(diaryName)<=beforeCount then
            local afterMoney=_inventory:GetMoney()
            return false,("Dio's Diary shop result is unconfirmed (cash $%d -> $%d); holding a 60s duplicate-request guard")
                :format(beforeMoney,afterMoney)
        end
        mihShopRetryAfter[diaryName]=nil
        moduleLog("INFO","[CombatFarm][StandFarm][MIH][Shop] Dio's Diary purchased and confirmed in inventory")
    end

    local token,reason=startStandFarmCombat("Pucci Green Baby chain — shared Quest/NPC combat")
    if not token then return false,reason end
    local success=false
    local failure=nil
    local QUEST_NAME="Enrico Pucci (Diver Down)"
    local function triggerPucciDialogue()
        local character=Player.Character
        local remote=character and character:FindFirstChild("RemoteEvent")
        local dialogueRoot=ReplicatedStorage:FindFirstChild("Dialogue")
        local pucciDialogue=dialogueRoot and dialogueRoot:FindFirstChild("Pucci")
        if not remote or not remote:IsA("RemoteEvent") then return false end
        if not pucciDialogue then return false end
        auditedFire(remote,"PromptTriggered",pucciDialogue)
        return true
    end
    local function openPucciDialogue(label,isComplete,forceFresh)
        if forceFresh then
            -- A completed Pucci stage can leave an orphaned DialogueGui behind.
            -- Do not spend the full dialogue timeout advancing that stale page:
            -- clear the local GUI and request a fresh Pucci dialogue immediately.
            local playerGui=Player:FindFirstChild("PlayerGui")
            local stale=playerGui and playerGui:FindFirstChild("DialogueGui")
            if stale then
                pcall(function() stale:Destroy() end)
                moduleLog("INFO","[CombatFarm][PucciDialogue] Cleared stale DialogueGui; forcing a fresh Pucci turn-in prompt")
            end
        end
        moduleLog("INFO","[CombatFarm][PucciDialogue] Using Character.RemoteEvent:FireServer(\"PromptTriggered\", ReplicatedStorage.Dialogue.Pucci); advancing Option1/ClickContinue until the quest state is confirmed")
        return runPromptDialogueFast(nil,token,isComplete,6.0,label,"StandFarm",nil,triggerPucciDialogue,not forceFresh)
    end

    local progress,maxProgress=readQuestState()
        progress,maxProgress=tonumber(progress) or 0,tonumber(maxProgress) or 0
        local activeIncomplete=maxProgress>0 and progress<maxProgress
        local questText=readPucciObjectiveText()
        local pucciQuestIdentified,identityInfo=identifyPucciGreenBabyQuest(
            progress,maxProgress,questText)
        if sessionQuestName==QUEST_NAME then
            pucciQuestIdentified=true
            identityInfo="Pucci dialogue was confirmed during this runtime"
        end
        -- A different active quest (e.g. a stale 0/1) never blocks Auto MIH: the hub only reads
        -- the current state and asks Pucci for his quest, like Quest Farm's QuestSwitch. It does not
        -- complete or abandon the other quest; the switch must be confirmed by the new objective.
        local foreignQuest=activeIncomplete and not pucciQuestIdentified
        local foreignP,foreignM=progress,maxProgress
        if foreignQuest then
            moduleLog("INFO",("[CombatFarm][StandFarm][Pucci] Active quest %s/%s is not Pucci; requesting the Pucci quest. Tracker: %s")
                :format(tostring(foreignP),tostring(foreignM),string.sub(questText,1,160)))
        end
        do
            if activeIncomplete and not foreignQuest and sessionQuestName~=QUEST_NAME then
                moduleLog("INFO","[CombatFarm][StandFarm][Pucci] Recovered active Green Baby quest after session loss: "
                    ..tostring(identityInfo).." | progress="..tostring(progress).."/"..tostring(maxProgress))
            end
            if not activeIncomplete or foreignQuest then
                moduleLog("INFO","[CombatFarm][StandFarm][Pucci] Opening Enrico Pucci (Diver Down) Green Baby quest")
                local accepted,acceptInfo=openPucciDialogue("Pucci Green Baby quest accept",function()
                    local p,m=readQuestState()
                    p,m=tonumber(p) or 0,tonumber(m) or 0
                    if not (m>0 and p<m) then return false end
                    if foreignQuest then
                        -- Same 0/1 as before is still the old quest: require a changed objective or a Pucci signature.
                        if m==foreignM and p==foreignP then
                            return (identifyPucciGreenBabyQuest(p,m,readPucciObjectiveText()))==true
                        end
                    end
                    return true
                end)
                if not accepted then
                    failure=(foreignQuest and ("Pucci quest switch not confirmed while another quest (%s/%s) is active: %s")
                        :format(tostring(foreignP),tostring(foreignM),tostring(acceptInfo)))
                        or ("Pucci quest acceptance was not confirmed: "..tostring(acceptInfo))
                else
                    sessionQuestName=QUEST_NAME
                    questCompleted=false
                end
            else
                sessionQuestName=QUEST_NAME
            end

            local stageTurns=0
            while not failure and isTokenActive(token,"StandFarm") do
                if _inventory:Count("Green Baby")>0 then
                    success=true
                    break
                end
                local p,m=readQuestState()
                p,m=tonumber(p) or 0,tonumber(m) or 0
                if m<=0 then
                    failure="Pucci quest progress is not active; refusing to attack without an objective"
                    break
                end
                if p>=m then
                    stageTurns=stageTurns+1
                    if stageTurns>7 then
                        failure="Pucci progression did not advance after 7 verified turn-ins"
                        break
                    end
                    local beforeP,beforeM=p,m
                    moduleLog("INFO",("[CombatFarm][StandFarm][Pucci] Objective complete (%d/%d); returning to Pucci")
                        :format(p,m))
                    local turned,turnInfo=openPucciDialogue("Pucci objective turn-in",function()
                        if _inventory:Count("Green Baby")>0 then return true end
                        local nextP,nextM=readQuestState()
                        nextP,nextM=tonumber(nextP) or 0,tonumber(nextM) or 0
                        return nextP~=beforeP or nextM~=beforeM
                    end,true)
                    if not turned then
                        failure="Pucci turn-in dialogue did not confirm a new quest stage/Green Baby: "..tostring(turnInfo)
                        break
                    end
                    local changed=false
                    -- Pucci's turn-in can take longer to replicate than a normal
                    -- quest dialogue, especially when two clients share one server.
                    local deadline=tick()+12
                    repeat
                        if _inventory:Count("Green Baby")>0 then
                            success=true
                            break
                        end
                        local nextP,nextM=readQuestState()
                        nextP,nextM=tonumber(nextP) or 0,tonumber(nextM) or 0
                        if nextM~=beforeM or nextP~=beforeP then
                            changed=true
                            break
                        end
                        task.wait(0.1)
                    until tick()>=deadline or not isTokenActive(token,"StandFarm")
                    if success then break end
                    if not changed then
                        local afterP,afterM=readQuestState()
                        local tracker=string.sub(readPucciObjectiveText(),1,180)
                        failure=("Pucci dialogue closed but the next objective/Green Baby was not confirmed; before=%s/%s after=%s/%s; tracker=%s")
                            :format(tostring(beforeP),tostring(beforeM),tostring(afterP),tostring(afterM),tracker)
                        break
                    end
                    sessionQuestName=QUEST_NAME
                else
                    local targetName=pucciTargetForState(p,m)
                    if not targetName then
                        failure=("Unknown Pucci objective progress %d/%d; no NPC target was guessed"):format(p,m)
                        break
                    end
                    local target=getClosestNPCByAliases({targetName})
                    local spawnDeadline=tick()+90
                    local nextLog=tick()+20
                    while isTokenActive(token,"StandFarm") and not target and tick()<spawnDeadline do
                        if tick()>=nextLog then
                            nextLog=tick()+20
                            moduleLog("INFO","[CombatFarm][StandFarm][Pucci] Waiting for exact NPC spawn: "..targetName)
                        end
                        task.wait(0.25)
                        target=getClosestNPCByAliases({targetName})
                    end
                    if not isTokenActive(token,"StandFarm") then break end
                    if not target then
                        failure="Timed out waiting for Pucci objective NPC: "..targetName
                        break
                    end
                    moduleLog("INFO",("[CombatFarm][StandFarm][Pucci] XenonLock target=%s | progress=%d/%d")
                        :format(targetName,p,m))
                    local killedOk,killed=pcall(killTarget,targetName,token,nil,target)
                    if not killedOk or killed~=true then
                        failure="Shared NPC combat did not confirm "..targetName..": "..tostring(killed)
                        break
                    end
                    local credited=false
                    local creditDeadline=tick()+0.85
                    repeat
                        local nextP,nextM=readQuestState()
                        nextP,nextM=tonumber(nextP) or 0,tonumber(nextM) or 0
                        if nextP>p or nextM~=m or (nextM>0 and nextP>=nextM) then
                            credited=true
                            moduleLog("INFO",("[CombatFarm][StandFarm][Pucci] Kill credit confirmed | %s -> %s/%s")
                                :format(targetName,tostring(nextP),tostring(nextM)))
                            break
                        end
                        task.wait(0.04)
                    until tick()>=creditDeadline or not isTokenActive(token,"StandFarm")
                    if not credited then
                        local replacement=getClosestNPCByAliases({targetName},target)
                        moduleLog("WARN",replacement
                            and ("[CombatFarm][StandFarm][Pucci] %s was killed without quest credit; another live spawn exists, switching immediately.")
                                :format(targetName)
                            or ("[CombatFarm][StandFarm][Pucci] %s was killed without quest credit; skipping it and waiting for the next live spawn.")
                                :format(targetName))
                        task.wait(replacement and 0.01 or 0.10)
                        continue
                    end
                end
            end
            if not success and not failure then failure="Stopped while running the Pucci Green Baby quest" end
        end
    if token==runId then finishStandFarmCombat(token,success and "Green Baby obtained" or tostring(failure or "Stopped")) end
    return success,failure or (success and "Green Baby obtained" or "Pucci quest incomplete")
end

local function findNPCFarmListedTarget(aliases)
    local wanted={}
    for _,name in ipairs(aliases or {}) do
        local key=normalizeCombatName(name)
        if key~="" then wanted[key]=true end
    end
    local living=workspace:FindFirstChild("Living")
    if not living then return nil,nil,"Workspace.Living is missing",{} end
    -- Mirrors Interface.updateNPCList(): direct Living children with Spawn.
    local listedNames={}
    for _,npc in ipairs(living:GetChildren()) do
        local spawn=npc:FindFirstChild("Spawn")
        if spawn then
            listedNames[#listedNames+1]=tostring(npc.Name)
            if wanted[normalizeCombatName(npc.Name)] then
                -- Resolve using the exact same lookup as normal NPC Farm.
                local target=getClosestNPC(npc.Name)
                if target then
                    return npc.Name,target,"NPC Farm list / Workspace.Living",listedNames
                end
            end
        end
    end
    -- Fallback only after checking the exact NPC Farm list.
    local target,source=getClosestNPCByAliases(aliases)
    if target then
        return tostring(target.Name),target,source or "extended NPC resolver",listedNames
    end
    return nil,nil,"No live matching NPC Farm entry",listedNames
end

local function defeatNPCFarmListedTarget(token,aliases,label,timeout)
    local deadline=tick()+(tonumber(timeout) or 90)
    local nextLog=tick()+5
    local targetName,target,source,listedNames=findNPCFarmListedTarget(aliases)
    while isTokenActive(token,"StandFarm") and not target and tick()<deadline do
        if tick()>=nextLog then
            nextLog=tick()+5
            local names=table.concat(listedNames or {},", ")
            if #names>420 then names=names:sub(1,420).."..." end
            moduleLog("INFO","[CombatFarm][StandFarm][MIH][NPCFarm] Waiting for "..tostring(label)
                .." | NPC Farm entries="..(#(listedNames or {})>0 and names or "none"))
        end
        task.wait(0.25)
        targetName,target,source,listedNames=findNPCFarmListedTarget(aliases)
    end
    if not isTokenActive(token,"StandFarm") then return false,"Stand Farm owner was cancelled" end
    if not target then
        return false,"No live NPC Farm entry matched "..tostring(label)
            .." | listed="..table.concat(listedNames or {},", ")
    end
    local path="unknown"
    pcall(function() path=target:GetFullName() end)
    moduleLog("INFO","[CombatFarm][StandFarm][MIH][NPCFarm] Selected normal NPC Farm entry: "
        ..tostring(targetName).." | source="..tostring(source).." | path="..path)
    moduleLog("INFO","[CombatFarm][StandFarm][MIH][NPCFarm] Starting the same NPC Farm XenonLock attack routine.")
    local ok,result=pcall(runNPCFarmTarget,targetName,token,target)
    if not ok then return false,"NPC Farm combat error: "..tostring(result) end
    if result~=true then return false,"NPC Farm XenonLock did not confirm "..tostring(targetName)..": "..tostring(result) end
    return true,targetName
end

local function defeatOneStandFarmTarget(token,aliases,label,timeout,expectedMode)
    expectedMode=expectedMode or "StandFarm"
    local deadline=tick()+(tonumber(timeout) or 90)
    local nextLog=tick()+20
    local target,source=getClosestNPCByAliases(aliases)
    while isTokenActive(token,expectedMode) and not target and tick()<deadline do
        if tick()>=nextLog then
            nextLog=tick()+20
            moduleLog("INFO","[CombatFarm][StandFarm] Waiting for boss/NPC: "..tostring(label))
        end
        task.wait(0.25)
        target,source=getClosestNPCByAliases(aliases)
    end
    if not isTokenActive(token,expectedMode) then return false,"Stopped" end
    if not target then return false,"No live model matched the documented target: "..tostring(label) end
    local exactName=tostring(target.Name)
    local targetPath="unknown"
    pcall(function() targetPath=target:GetFullName() end)
    moduleLog("INFO","[CombatFarm][StandFarm] XenonLock boss target confirmed: "..exactName.." | source="..tostring(source or "Workspace.Living").." | path="..targetPath)
    local ok,result=pcall(killTarget,exactName,token,nil,target)
    if not ok then return false,tostring(result) end
    if result~=true then return false,"Shared XenonLock did not confirm the defeat of "..exactName end
    return true
end

function CombatFarm:DefeatStandFarmTarget(aliases,label)
    if true then return false, "[SafetyReview] Script-driven Stand Farm boss combat is disabled; fight manually in-game" end
    if type(aliases)=="string" then aliases={aliases} end
    if type(aliases)~="table" or #aliases==0 then return false,"No exact target aliases supplied" end
    local token,reason=startStandFarmCombat("One-target progression fight: "..tostring(label or aliases[1]))
    if not token then return false,reason end
    local ok,result=defeatOneStandFarmTarget(token,aliases,label or aliases[1],90)
    if token==runId then finishStandFarmCombat(token,ok and "Target defeated" or tostring(result)) end
    return ok,result
end

function CombatFarm:RunStandFarmDialogue(promptName,label)
    if true then return false, "[SafetyReview] Script-driven quest/dialogue actions are disabled; interact in-game manually" end
    return runStandFarmDialogue(promptName,label or promptName)
end

function CombatFarm:ExchangeRequiemArrow()
    if true then return false, "[SafetyReview] Automated Requiem exchange is held; complete the NPC interaction manually" end
    if not standFarmModeActive() or _config:Get("StandFarmAutoRequiem")~=true then
        return false,"Auto Requiem is disabled"
    end
    local stats=Player:FindFirstChild("PlayerStats")
    local prestige=stats and stats:FindFirstChild("Prestige")
    local prestigeValue=prestige and tonumber(prestige.Value) or 0
    if prestigeValue<2 then
        return false,"Reach Prestige II, then speak with Prestige Master Rin inside Steel Ball Run to unlock the Requiem Arrow purchase."
    end
    if _inventory:Count("Requiem Arrow")>0 then return true,"Requiem Arrow already available" end
    if _inventory:Count("Mysterious Arrow")<1 then
        return false,"Arrowsmith requires one Mysterious Arrow. Stand Farm will continue with its normal Rokakaka/roll cycle."
    end
    if _inventory:GetMoney()<7500 then
        return false,"Arrowsmith requires $7,500. Stand Farm will continue with its normal Rokakaka/roll cycle."
    end

    local token,reason=startStandFarmCombat("Arrowsmith Requiem Arrow exchange")
    if not token then return false,reason end

    local beforeReq=_inventory:Count("Requiem Arrow")
    local character=Player.Character
    local remote=character and character:FindFirstChild("RemoteEvent")
    local dialogueRoot=ReplicatedStorage:FindFirstChild("Dialogue")
    local arrowsmith=dialogueRoot and dialogueRoot:FindFirstChild("Arrowsmith")

    if not remote or not remote:IsA("RemoteEvent") then
        if token==runId then finishStandFarmCombat(token,"Arrowsmith RemoteEvent unavailable") end
        return false,"Arrowsmith RemoteEvent is unavailable. Speak with Prestige Master Rin inside Steel Ball Run to complete the unlock; Stand Farm will continue normally."
    end
    if not arrowsmith then
        if token==runId then finishStandFarmCombat(token,"ReplicatedStorage Dialogue.Arrowsmith missing") end
        return false,"ReplicatedStorage.Dialogue.Arrowsmith is unavailable. Speak with Prestige Master Rin inside Steel Ball Run to complete the unlock; Stand Farm will continue normally."
    end

    moduleLog("INFO","[CombatFarm][StandFarm][Requiem] Triggering observed Arrowsmith dialogue through Character.RemoteEvent")
    local dialogueOk,dialogueInfo=runPromptDialogueFast(nil,token,function()
        return _inventory:Count("Requiem Arrow")>beforeReq
    end,6.0,"Arrowsmith Requiem Arrow purchase","StandFarm",nil,function()
        auditedFire(remote,"PromptTriggered",arrowsmith)
        return true
    end)

    local deadline=tick()+5
    while isTokenActive(token,"StandFarm") and tick()<deadline
        and _inventory:Count("Requiem Arrow")<=beforeReq do
        task.wait(0.1)
    end
    local obtained=_inventory:Count("Requiem Arrow")>beforeReq
    if token==runId then
        finishStandFarmCombat(token,obtained and "Arrowsmith Requiem Arrow purchase confirmed"
            or "Arrowsmith did not award a Requiem Arrow")
    end
    if obtained then
        moduleLog("INFO","[CombatFarm][StandFarm][Requiem] Arrowsmith purchase confirmed; inventory count increased")
        return true
    end

    local unavailableReason="Arrowsmith did not grant a Requiem Arrow. Talk to Prestige Master Rin inside Steel Ball Run and complete the Requiem Arrow purchase-unlock objective. Stand Farm remains active and will continue using Rokakaka plus its selected roll consumables. Dialogue="
        ..tostring(dialogueInfo or "not confirmed")
    moduleLog("WARN","[CombatFarm][StandFarm][Requiem] "..unavailableReason)
    return false,unavailableReason
end

function CombatFarm:RunMIHFinal()
    if true then return false, "[SafetyReview] Script-driven quest/dialogue actions are disabled; interact in-game manually" end
    local function currentStandName()
        local stats=Player:FindFirstChild("PlayerStats")
        local value=stats and stats:FindFirstChild("Stand")
        return value and tostring(value.Value) or nil
    end
    local function resetHeavensPlanCheckpoints()
        _config:Set("StandFarmMIHHeavenStarted",false)
        _config:Set("StandFarmMIHGateAccepted",false)
        _config:Set("StandFarmMIHDiscStarted",false)
        _config:Set("StandFarmMIHBoneStarted",false)
        _config:Set("StandFarmMIHDioQuestAccepted",false)
        mihDimensionEnteredRuntime=false
    end
    if not standFarmModeActive() or _config:Get("StandFarmAutoMIH")~=true then
        return false,"Auto MIH is disabled"
    end
    if currentStandName()=="Made in Heaven" then
        resetHeavensPlanCheckpoints()
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] Made in Heaven already present in PlayerStats.Stand; skipping Heaven's Plan and all DIO OH farming")
        return true,"Made in Heaven already owned; Heaven's Plan skipped"
    end
    local statsFolder=Player:FindFirstChild("PlayerStats")
    local standValue=statsFolder and statsFolder:FindFirstChild("Stand")
    if not standValue or tostring(standValue.Value)~="C-Moon" then
        return false,"Equip C-Moon to start Heaven's Plan"
    end

    local modules=_G.WhiteHubModules
    local community=modules and modules.CommunityFeatures
    if not community or type(community.TeleportToPreset)~="function" then
        return false,"Community teleport service is unavailable"
    end

    local corpseShopParts={
        {name="Rib Cage of The Saint's Corpse",price=3500},
        {name="Left Arm of The Saint's Corpse",price=15000},
        {name="Heart of The Saint's Corpse",price=45000},
        {name="Pelvis of The Saint's Corpse",price=45000},
    }
    local function missingCorpseParts()
        local missing={}
        for _,part in ipairs(corpseShopParts) do
            if _inventory:Count(part.name)<1 then
                missing[#missing+1]=part.name
            end
        end
        return missing
    end

    local neededParts={}
    local neededMoney=0
    for _,part in ipairs(corpseShopParts) do
        if _inventory:Count(part.name)<1 then
            neededParts[#neededParts+1]=part
            neededMoney=neededMoney+part.price
        end
    end
    if #neededParts>0 then
        moduleLog("INFO",("[CombatFarm][StandFarm][MIH][Shop] Missing %d corpse part(s); purchase budget=$%d")
            :format(#neededParts,neededMoney))
        local currentMoney=_inventory:GetMoney()
        if currentMoney<neededMoney then
            local farm=modules and modules.Farm
            if not farm or type(farm.FarmMoney)~="function" then
                return false,("MIH requires $%d for missing corpse parts, but the shared Farm money stage is unavailable")
                    :format(neededMoney)
            end
            local function moneyOwnerActive()
                return standFarmModeActive()
                    and _config:Get("StandFarmAutoMIH")==true
                    and tostring(standValue.Value)=="C-Moon"
                    and not _config:Get("FarmEnabled")
            end
            moduleLog("INFO",("[CombatFarm][StandFarm][MIH][Money] Starting safe money stage: $%d / $%d")
                :format(currentMoney,neededMoney))
            local funded,fundReason=farm:FarmMoney(moneyOwnerActive,neededMoney)
            if not funded or _inventory:GetMoney()<neededMoney then
                return false,"MIH money stage did not reach the corpse-part budget: "..tostring(fundReason)
            end
        end

        for _,part in ipairs(neededParts) do
            if _inventory:Count(part.name)<1 then
                local retryAt=mihShopRetryAfter[part.name] or 0
                if tick()<retryAt then
                    return false,("Waiting for the previous %s shop request to resolve; no duplicate purchase sent")
                        :format(part.name)
                end
                local beforeCount=_inventory:Count(part.name)
                local beforeMoney=_inventory:GetMoney()
                if beforeMoney<part.price then
                    return false,("Not enough money for %s: have $%d, need $%d")
                        :format(part.name,beforeMoney,part.price)
                end
                local character=Player.Character
                local remote=character and character:FindFirstChild("RemoteEvent")
                if not remote or not remote:IsA("RemoteEvent") then
                    return false,"Character.RemoteEvent unavailable for shop purchase: "..part.name
                end
                mihShopRetryAfter[part.name]=tick()+60
                local requestOk,requestErr=pcall(function()
                    auditedFire(remote,"PurchaseShopItem",{ItemName="1x "..part.name})
                end)
                if not requestOk then
                    return false,"PurchaseShopItem request failed for "..part.name..": "..tostring(requestErr)
                end

                local deadline=tick()+4.0
                while tick()<deadline and Player.Character==character
                    and _inventory:Count(part.name)<=beforeCount do
                    task.wait(0.1)
                end
                if _inventory:Count(part.name)>beforeCount then
                    mihShopRetryAfter[part.name]=nil
                    moduleLog("INFO","[CombatFarm][StandFarm][MIH][Shop] Purchased and confirmed: "..part.name)
                else
                    local replicationDeadline=tick()+2.0
                    while tick()<replicationDeadline and _inventory:Count(part.name)<=beforeCount do
                        task.wait(0.1)
                    end
                    if _inventory:Count(part.name)<=beforeCount then
                        return false,("Shop result for %s is unconfirmed (cash $%d -> $%d); holding a 60s duplicate-request guard")
                            :format(part.name,beforeMoney,_inventory:GetMoney())
                    end
                    mihShopRetryAfter[part.name]=nil
                    moduleLog("INFO","[CombatFarm][StandFarm][MIH][Shop] Purchase confirmed after inventory replication: "..part.name)
                end
            end
        end
    end
    local stillMissing=missingCorpseParts()
    if #stillMissing>0 then
        return false,"Corpse shop stage incomplete: "..table.concat(stillMissing,", ")
    end
    if currentStandName()=="Made in Heaven" then
        resetHeavensPlanCheckpoints()
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] Made in Heaven replicated during the shop stage; cancelled Heaven's Plan before any DIO OH attempt")
        return true,"Made in Heaven already owned; Heaven's Plan skipped"
    end
    moduleLog("INFO","[CombatFarm][StandFarm][MIH][Shop] All four Saint's Corpse parts confirmed in inventory")

    local token,reason=startStandFarmCombat("Made in Heaven — Heaven's Plan progression")
    if not token then return false,reason end
    local success=false
    local failure=nil
    local pucciPrompt=nil
    local jotaroPrompt=nil
    local mihWatchActive=true

    local function confirmMIHComplete()
        if currentStandName()~="Made in Heaven" then return false end
        if not success then
            success=true
            failure=nil
            resetHeavensPlanCheckpoints()
            moduleLog("INFO","[CombatFarm][StandFarm][MIH] Made in Heaven confirmed live during Heaven's Plan; cancelling all remaining quest and DIO OH work")
            if token==runId and activeMode=="StandFarm" then
                finishStandFarmCombat(token,"Made in Heaven already confirmed; DIO OH farming cancelled")
            end
        end
        return true
    end

    -- PlayerStats.Stand may replicate after Pucci closes the final dialogue.
    -- Watch the authoritative value during every long boss/NPC operation; once
    -- MIH appears, releasing the Stand Farm combat owner makes XenonLock stop.
    task.spawn(function()
        while mihWatchActive and isTokenActive(token,"StandFarm") do
            if confirmMIHComplete() then return end
            task.wait(0.15)
        end
    end)

    -- Heaven's Plan needs one owned copy of each quest item. The item itself
    -- is authoritative across rejoins; a saved baseline captured AFTER pickup
    -- would incorrectly make an already-owned item look missing.
    local baselineBone,baselineDisc=0,0

    local function triggerPucciDialogue()
        local character=Player.Character
        local remote=character and character:FindFirstChild("RemoteEvent")
        local dialogueRoot=ReplicatedStorage:FindFirstChild("Dialogue")
        local pucciDialogue=dialogueRoot and dialogueRoot:FindFirstChild("Pucci")
        if not remote or not remote:IsA("RemoteEvent") then return false end
        if not pucciDialogue then return false end
        auditedFire(remote,"PromptTriggered",pucciDialogue)
        return true
    end

    local function triggerJotaroPathToHeaven()
        local character=Player.Character
        local remote=character and character:FindFirstChild("RemoteEvent")
        local dialogueRoot=ReplicatedStorage:FindFirstChild("Dialogue")
        local pathToHeaven=dialogueRoot and dialogueRoot:FindFirstChild("Path to Heaven")
        if not remote or not remote:IsA("RemoteEvent") then return false end
        if not pathToHeaven then return false end
        auditedFire(remote,"PromptTriggered",pathToHeaven)
        return true
    end

    local function talk(prompt,promptName,label)
        local lowered=tostring(promptName):lower()
        local isPucci=lowered:find("pucci",1,true)~=nil
        local isJotaro=lowered:find("jotaro",1,true)~=nil
        local triggerCallback=nil
        local moved,moveInfo=true,""
        if isPucci then
            prompt=nil
            triggerCallback=triggerPucciDialogue
        elseif isJotaro then
            moved,moveInfo=community:TeleportToPreset("Tallest Peak (JOE / Heaven)","StandFarmAutoMIH")
            if moved then
                task.wait(0.15)
                prompt=nil
                triggerCallback=triggerJotaroPathToHeaven
            end
        end
        if not moved then
            return false,"Could not reach "..tostring(promptName)..": "..tostring(moveInfo)
        end
        if not triggerCallback and (not prompt or not prompt.Parent) then
            return false,"Live "..tostring(promptName).." quest prompt is not streamed after reaching the NPC"
        end
        -- The remote identity identifies the NPC. Do not reject this dialogue
        -- based on visible English strings that can be blank/localized.
        return runPromptDialogueFast(prompt,token,nil,8.0,label,"StandFarm",nil,triggerCallback,false)
    end

    local function runMIHDialogueRemote(dialogueName,label)
        local dialogueRoot=ReplicatedStorage:FindFirstChild("Dialogue")
        local dialogue=dialogueRoot and dialogueRoot:FindFirstChild(dialogueName)
        if not dialogue then
            return false,"ReplicatedStorage.Dialogue."..tostring(dialogueName).." is unavailable"
        end
        moduleLog("INFO","[CombatFarm][StandFarm][MIH][Dialogue] Triggering Dialogue."..tostring(dialogueName))
        local ok,info=runPromptDialogueFast(nil,token,nil,8.0,label,"StandFarm",nil,function()
            local character=Player.Character
            local remote=character and character:FindFirstChild("RemoteEvent")
            if not remote or not remote:IsA("RemoteEvent") then return false end
            auditedFire(remote,"PromptTriggered",dialogue)
            return true
        end,false)
        if ok then
            moduleLog("INFO","[CombatFarm][StandFarm][MIH][Dialogue] "..tostring(dialogueName).." conversation completed: "..tostring(info))
        end
        return ok,info
    end

    local function enterHeavenDimension()
        if mihDimensionEnteredRuntime then
            return true,"Heaven Dimension entry already confirmed in this runtime"
        end
        local moved,moveInfo=community:TeleportToPreset("Tallest Peak (JOE / Heaven)","StandFarmAutoMIH")
        if not moved then
            return false,"Could not reach Jotaro at Tallest Peak: "..tostring(moveInfo)
        end
        local entered,entryInfo=runMIHDialogueRemote(
            "Path to Heaven","Jotaro Tallest Peak — enter Heaven Dimension")
        if not entered then
            return false,"Jotaro Tallest Peak Path to Heaven dialogue did not complete: "..tostring(entryInfo)
        end
        mihDimensionEnteredRuntime=true
        _config:Set("StandFarmMIHDioQuestAccepted",false)
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] Jotaro Tallest Peak handoff completed; session-only Heaven Dimension checkpoint saved")
        return true,entryInfo
    end

    local dioQuestAccepted=false
    local function acceptDioOHQuest(label)
        if dioQuestAccepted then return true,"DIO OH quest already accepted in this run" end
        local accepted,questInfo=runMIHDialogueRemote(
            "Heaven Ascension DIO Quest",label or "Jotaro inside Heaven Dimension — accept DIO OH quest")
        if not accepted then
            _config:Set("StandFarmMIHDioQuestAccepted",false)
            return false,"Jotaro inside Heaven Dimension did not grant the Heaven Ascension DIO quest: "..tostring(questInfo)
        end
        dioQuestAccepted=true
        _config:Set("StandFarmMIHDioQuestAccepted",true)
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] Heaven Ascension DIO quest accepted; DIO OH can now be targeted")
        return true,questInfo
    end

    local trackerBefore=readPucciObjectiveText()
    local trackerBeforeLower=trackerBefore:lower():gsub("’","'")
    local recoveredBoneObjective=trackerBeforeLower:find("dio's bone",1,true)
        or trackerBeforeLower:find("dios bone",1,true)
        or trackerBeforeLower:find("help jotaro",1,true)
        or (trackerBeforeLower:find("jotaro",1,true) and trackerBeforeLower:find("heaven",1,true))
    local recoveredDiscObjective=trackerBeforeLower:find("jotaro's disc",1,true)
        or trackerBeforeLower:find("jotaros disc",1,true)
        or trackerBeforeLower:find("jotaro kujo [6]",1,true)
    local recoveredDimensionObjective=trackerBeforeLower:find("path to heaven",1,true)
        or trackerBeforeLower:find("heaven ascension dio",1,true)
        or trackerBeforeLower:find("heaven ascended dio",1,true)
        or trackerBeforeLower:find("heaven dimension",1,true)
    local ownedBone=_inventory:Count("Dio's Bone")
    local ownedDisc=_inventory:Count("Jotaro's Disc")
    local recoveredHeavenCheckpoint=recoveredBoneObjective or recoveredDiscObjective
        or recoveredDimensionObjective or ownedBone>0 or ownedDisc>0

    if _config:Get("StandFarmMIHHeavenStarted")~=true then
        if recoveredHeavenCheckpoint then
            _config:Set("StandFarmMIHHeavenStarted",true)
            moduleLog("INFO",("[CombatFarm][StandFarm][MIH][SessionResume] Recovered existing Heaven's Plan checkpoint; skipping Pucci start dialogue | Dio's Bone=%d | Jotaro's Disc=%d | tracker=%s")
                :format(ownedBone,ownedDisc,string.sub(trackerBefore,1,180)))
        else
            local ok,info=talk(pucciPrompt,"Pucci (Heaven's Plan)","Pucci Heaven's Plan start")
            if not ok then
                failure="Pucci Heaven's Plan dialogue not confirmed: "..tostring(info)
            else
                _config:Set("StandFarmMIHHeavenStarted",true)
                _config:Set("StandFarmMIHGateAccepted",false)
                _config:Set("StandFarmMIHDiscStarted",false)
                _config:Set("StandFarmMIHBoneStarted",false)
                moduleLog("INFO","[CombatFarm][StandFarm][MIH] Pucci start dialogue completed; continuing to Jotaro's Path to Heaven")
            end
        end
    end

    local missing=missingCorpseParts()
    if not failure and #missing>0 then
        failure="Heaven Dimension is locked. Obtain these four Saint's Corpse parts before entering: "
            ..table.concat(missing,", ")
    end

    local function detectMIHObjective()
        local text=readPucciObjectiveText()
        local normalized=text:lower():gsub("’","'")
        local wantsBone=normalized:find("dio's bone",1,true)
            or normalized:find("dios bone",1,true)
            or normalized:find("heaven ascension dio",1,true)
            or normalized:find("heaven ascended dio",1,true)
        local wantsDisc=normalized:find("jotaro's disc",1,true)
            or normalized:find("jotaros disc",1,true)
            or normalized:find("jotaro kujo [6]",1,true)
        if wantsBone and not wantsDisc then return "bone",text end
        if wantsDisc and not wantsBone then return "disc",text end
        return nil,text
    end

    local function obtainBone()
        _config:Set("StandFarmMIHBoneStarted",true)
        local attempts=0
        while isTokenActive(token,"StandFarm") and not confirmMIHComplete()
            and _inventory:Count("Dio's Bone")<1 do
            attempts=attempts+1
            if attempts>100 then
                return false,"Stopped after 100 Heaven Ascension DIO attempts without a new DIO's Bone"
            end

            -- Tallest Peak is only the one-time dimension entrance. Inside the
            -- dimension, Jotaro's quest remote must be accepted before every
            -- DIO OH attempt, including after a kill without a Bone drop.
            local questReady,questInfo=acceptDioOHQuest(
                ("Accept DIO OH quest before attempt %d"):format(attempts))
            if not questReady then return false,questInfo end

            local beforeBone=_inventory:Count("Dio's Bone")
            if confirmMIHComplete() then
                return false,"Made in Heaven already confirmed; stopped DIO OH farming"
            end
            local defeated,defeatInfo=defeatOneStandFarmTarget(token,{
                "Heaven Ascension DIO","Heaven Ascended DIO","DIO (Heaven Ascended)","DIO Heaven Ascension"
            },"Heaven Ascension DIO",90)
            if confirmMIHComplete() then
                return false,"Made in Heaven confirmed during DIO OH combat; stopped further attempts"
            end
            if not defeated then return false,defeatInfo end

            dioQuestAccepted=false
            _config:Set("StandFarmMIHDioQuestAccepted",false)

            local dropDeadline=tick()+6
            while isTokenActive(token,"StandFarm") and not confirmMIHComplete()
                and tick()<dropDeadline and _inventory:Count("Dio's Bone")<=beforeBone do
                task.wait(0.1)
            end
            if _inventory:Count("Dio's Bone")<=beforeBone then
                moduleLog("INFO","[CombatFarm][StandFarm][MIH] DIO OH defeated without DIO's Bone; reacquiring the in-dimension Jotaro quest before the next attempt")
            end
        end
        if confirmMIHComplete() then
            return false,"Made in Heaven confirmed; no more DIO OH attempts are needed"
        end
        return _inventory:Count("Dio's Bone")>baselineBone,"DIO's Bone count was not increased"
    end

    local function obtainDisc()
        _config:Set("StandFarmMIHDiscStarted",true)
        local teleported,teleportInfo=community:TeleportToPreset("Jotaro Part 6","StandFarmAutoMIH")
        if not teleported then
            return false,"Could not reach Jotaro [6]'s documented spawn: "..tostring(teleportInfo)
        end
        local attempts=0
        while isTokenActive(token,"StandFarm") and not confirmMIHComplete()
            and _inventory:Count("Jotaro's Disc")<1 do
            attempts=attempts+1
            if attempts>100 then
                return false,"Stopped after 100 Jotaro Kujo [6] attempts without a new Jotaro's Disc"
            end

            local beforeDisc=_inventory:Count("Jotaro's Disc")
            if confirmMIHComplete() then
                return false,"Made in Heaven confirmed; stopped Jotaro Disc farming"
            end
            local defeated,defeatInfo=defeatNPCFarmListedTarget(token,{
                "Jotaro Kujo","Jotaro Kujo [6]","Jotaro Kujo (6)","Jotaro [6]","Jotaro Part 6"
            },"Jotaro Kujo [6]",90)
            if confirmMIHComplete() then
                return false,"Made in Heaven confirmed during Jotaro combat; stopped further attempts"
            end
            if not defeated then return false,defeatInfo end

            local dropDeadline=tick()+6
            while isTokenActive(token,"StandFarm") and not confirmMIHComplete()
                and tick()<dropDeadline and _inventory:Count("Jotaro's Disc")<=beforeDisc do
                task.wait(0.1)
            end
            if _inventory:Count("Jotaro's Disc")<=beforeDisc then
                moduleLog("INFO","[CombatFarm][StandFarm][MIH] Jotaro [6] defeated; Disc not received, waiting for the exact boss to respawn")
            end
        end
        if confirmMIHComplete() then
            return false,"Made in Heaven confirmed; no more Jotaro Disc attempts are needed"
        end
        return _inventory:Count("Jotaro's Disc")>baselineDisc,"Jotaro's Disc count was not increased"
    end

    -- The Disc is the final Heaven's Plan item before Pucci's completion dialogue.
    -- Refresh C-Moon at Tallest Peak: if already summoned, desummon first; then summon.
    local function refreshStandAtTallestPeak()
        if not isTokenActive(token,"StandFarm") then
            return false,"Stand Farm progression token is no longer active"
        end
        local moved,moveInfo=community:TeleportToPreset("Tallest Peak (JOE / Heaven)","StandFarmAutoMIH")
        if not moved then
            return false,"Could not reach Tallest Peak for the C-Moon summon refresh: "..tostring(moveInfo)
        end
        task.wait(0.2)
        local character=Player.Character
        if not character then return false,"Character unavailable at Tallest Peak" end
        local function stillActive()
            return isTokenActive(token,"StandFarm") and Player.Character==character
        end
        local off,offInfo=_inventory:SetStandSummoned(false,character,stillActive)
        if not off then
            return false,"Could not confirm C-Moon desummoned at Tallest Peak: "..tostring(offInfo)
        end
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] C-Moon desummon state confirmed at Tallest Peak")
        local on,onInfo=_inventory:SetStandSummoned(true,character,stillActive)
        if not on then
            return false,"Could not confirm C-Moon summoned at Tallest Peak: "..tostring(onInfo)
        end
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] C-Moon summon state confirmed at Tallest Peak")
        return true,"C-Moon refreshed at Tallest Peak"
    end

    local needBone=_inventory:Count("Dio's Bone")<1
    local needDisc=_inventory:Count("Jotaro's Disc")<1
    moduleLog("INFO",("[CombatFarm][StandFarm][MIH] Live item checkpoint | Dio's Bone=%d (%s) | Jotaro's Disc=%d (%s)")
        :format(_inventory:Count("Dio's Bone"),needBone and "missing" or "owned",
            _inventory:Count("Jotaro's Disc"),needDisc and "missing" or "owned"))

    -- 1) Jotaro outside at Tallest Peak -> Path to Heaven -> dimension entry.
    -- 2) Jotaro inside dimension -> Heaven Ascension DIO Quest.
    -- 3) After every DIO OH kill without a Bone, reacquire only step 2.
    if not failure and not success and needBone then
        local dimensionReady,dimensionInfo=enterHeavenDimension()
        if not dimensionReady then
            failure="Could not enter Heaven Dimension through Jotaro at Tallest Peak: "..tostring(dimensionInfo)
        else
            local questReady,questInfo=acceptDioOHQuest("Initial Heaven Ascension DIO quest")
            if not questReady then
                failure=questInfo
                -- Keep the successful Path to Heaven checkpoint. Retry the
                -- in-dimension Jotaro quest without sending the player back
                -- to Tallest Peak on a transient dialogue failure.
            end
        end
    end

    local objective,objectiveText=detectMIHObjective()
    if not failure and not success and needBone then
        -- This exact remote is the DIO OH quest giver, so it outranks stale
        -- HUD text left behind by Pucci or the prior Jotaro interaction.
        objective="bone"
        objectiveText="Heaven Ascension DIO Quest accepted from Jotaro inside Heaven Dimension"
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] Exact DIO OH quest remote is authoritative; targeting DIO OH regardless of stale HUD text")
    end
    if not failure and not success and (not objective or (not needBone and not needDisc)) then
        if needBone or needDisc then
            failure="The live Heaven's Plan objective did not identify exactly one required item after the Jotaro handoff. HUD: "
                ..tostring(objectiveText):sub(1,260)
        end
    end

    local stage=0
    while not failure and not success and isTokenActive(token,"StandFarm")
        and (needBone or needDisc) and stage<2 do
        stage=stage+1
        if objective=="bone" and needBone then
            moduleLog("INFO","[CombatFarm][StandFarm][MIH] HUD objective requests DIO's Bone; targeting Heaven Ascension DIO")
            local obtained,obtainInfo=obtainBone()
            if not obtained and not success then failure=obtainInfo
            elseif not success then
                needBone=false
                moduleLog("INFO","[CombatFarm][StandFarm][MIH] New DIO's Bone confirmed")
            end
        elseif objective=="disc" and needDisc then
            moduleLog("INFO","[CombatFarm][StandFarm][MIH] HUD objective requests Jotaro's Disc; targeting Jotaro Kujo [6]")
            local obtained,obtainInfo=obtainDisc()
            if not obtained and not success then failure=obtainInfo
            elseif not success then
                needDisc=false
                moduleLog("INFO","[CombatFarm][StandFarm][MIH] New Jotaro's Disc confirmed")
            end
        elseif (objective=="bone" and not needBone) or (objective=="disc" and not needDisc) then
            moduleLog("INFO","[CombatFarm][StandFarm][MIH] Objective item already increased during this quest; handing the stage back to Pucci")
        else
            failure=("The HUD objective (%s) does not match the remaining post-quest item requirements")
                :format(tostring(objective or "unknown"))
        end

        if not failure and not success and (needBone or needDisc) then
            local turned,turnInfo=talk(pucciPrompt,"Pucci (Heaven's Plan)","Pucci next Heaven's Plan objective")
            if not turned then
                failure="Pucci did not advance to the next Heaven's Plan objective: "..tostring(turnInfo)
            else
                local previousObjective=objective
                local expectedObjective=needBone and "bone" or (needDisc and "disc" or nil)
                local objectiveDeadline=tick()+18
                local nextObjectiveLog=tick()+3
                objective=nil
                repeat
                    local candidate,candidateText=detectMIHObjective()
                    objectiveText=candidateText
                    if candidate==expectedObjective and candidate~=previousObjective then
                        objective=candidate
                        break
                    end
                    if tick()>=nextObjectiveLog then
                        nextObjectiveLog=tick()+3
                        moduleLog("INFO",("[CombatFarm][StandFarm][MIH] Pucci conversation completed; waiting for objective replication (%s) | detected=%s")
                            :format(tostring(expectedObjective),tostring(candidate or "not visible yet")))
                    end
                    task.wait(0.25)
                until tick()>=objectiveDeadline or not isTokenActive(token,"StandFarm") or success

                if not objective then
                    failure=("Pucci conversation completed, but the new %s objective was not replicated within 18s. Previous=%s | HUD: %s")
                        :format(tostring(expectedObjective or "Bone/Disc"),tostring(previousObjective or "unknown"),
                            tostring(objectiveText):sub(1,260))
                else
                    moduleLog("INFO","[CombatFarm][StandFarm][MIH] Pucci next objective confirmed by HUD: "..tostring(objective))
                end
            end
        end
    end

    if not failure and not success and (needBone or needDisc) then
        failure="Heaven's Plan did not confirm both post-quest items within two detected objective stages"
    end


    if not failure and not success and isTokenActive(token,"StandFarm") then
        local refreshed,refreshInfo=refreshStandAtTallestPeak()
        if not refreshed then
            failure="Tallest Peak C-Moon summon refresh failed: "..tostring(refreshInfo)
        end
    end

    if not failure and not success and isTokenActive(token,"StandFarm") then
        local pucciFinal,finalInfo=talk(pucciPrompt,"Pucci (Heaven's Plan)","Pucci final Made in Heaven dialogue")
        if not pucciFinal then
            failure="Pucci final dialogue did not complete: "..tostring(finalInfo)
        else
            local confirmDeadline=tick()+25
            repeat
                if confirmMIHComplete() then break end
                task.wait(0.2)
            until tick()>=confirmDeadline or not isTokenActive(token,"StandFarm")
        end
    end

    if not success and not failure and isTokenActive(token,"StandFarm") then
        failure="Pucci dialogue completed, but the server did not confirm Made in Heaven in PlayerStats.Stand within the 25-second replication window"
    end

    mihWatchActive=false
    if currentStandName()=="Made in Heaven" then
        confirmMIHComplete()
    end
    if success then failure=nil end

    if success then
        resetHeavensPlanCheckpoints()
        moduleLog("INFO","[CombatFarm][StandFarm][MIH] Made in Heaven confirmed")
    end

    if token==runId and activeMode=="StandFarm" then
        finishStandFarmCombat(token,success and "Made in Heaven obtained" or tostring(failure or "Stopped"))
    end
    return success,failure or (success and "Made in Heaven obtained" or "Stopped")
end



function CombatFarm:Stop()
    local previousMode = activeMode
    runId = runId + 1
    stopRequested = true
    isRunning = false
    activeMode = nil
    sessionQuestName = nil
    questCompleted = false
    _movement:SetNoclip(false)
    _movement:ClearFocus()
    _movement:FixCamera()
    if previousMode == "NPC" or previousMode == "Quest" then
        goToSafeSpot(tostring(previousMode) .. " Farm disabled")
    elseif previousMode == "StandFarm" then
        goToSafeSpot("Stand Farm progression combat stopped")
    elseif previousMode == "AutoPrestige" then
        -- Stop invalidates runId, so DefeatTarget's own cleanup is skipped. Recover the owner from
        -- the under-target position; forced so the 0.75s throttle cannot skip it. NPC/Quest unchanged.
        goToSafeSpot("Auto Prestige combat stopped", false, true)
    end
    if previousMode == "PlayerTarget" then
        moduleLog("INFO", "[CombatFarm][PlayerTarget] Cancelled manually; focus, camera and movement restored.")
    end
    resumeItemFarmAfterCombat()
    moduleLog("INFO", "[CombatFarm] Stopped immediately and cleaned combat state.")
end

function CombatFarm:ReleaseStandFarmItemPause()
    if _config and _config:Get("StandFarmEnabled")==true then
        return false,"Stand Farm still owns the worker"
    end
    return resumeItemFarmAfterCombat(true)
end

function CombatFarm:IsBusy() return isRunning or outstandingTasks > 0 end

function CombatFarm:IsRunning()
    return isRunning, activeMode
end

function CombatFarm:Destroy()
    self:Stop()
    resumeItemFarmAfterCombat()
    if questWatcherConnection then
        pcall(function() questWatcherConnection:Disconnect() end)
        questWatcherConnection = nil
    end
end

-- Export contract guard: fail during module load instead of later inside UI.Create.
assert(type(CombatFarm.Init) == "function", "CombatFarm export missing Init")
assert(type(CombatFarm.StartNPC) == "function", "CombatFarm export missing StartNPC")
assert(type(CombatFarm.StartQuest) == "function", "CombatFarm export missing StartQuest")
assert(type(CombatFarm.DefeatTarget) == "function", "CombatFarm export missing DefeatTarget")
assert(type(CombatFarm.StartPlayerTarget) == "function", "CombatFarm export missing StartPlayerTarget")
assert(type(CombatFarm.RunPucciGreenBabyQuest) == "function", "CombatFarm export missing RunPucciGreenBabyQuest")
assert(type(CombatFarm.DefeatStandFarmTarget) == "function", "CombatFarm export missing DefeatStandFarmTarget")
assert(type(CombatFarm.RunStandFarmDialogue) == "function", "CombatFarm export missing RunStandFarmDialogue")
assert(type(CombatFarm.ExchangeRequiemArrow) == "function", "CombatFarm export missing ExchangeRequiemArrow")
assert(type(CombatFarm.RunMIHFinal) == "function", "CombatFarm export missing RunMIHFinal")
assert(type(CombatFarm.Stop) == "function", "CombatFarm export missing Stop")
assert(type(CombatFarm.IsRunning) == "function", "CombatFarm export missing IsRunning")
assert(type(CombatFarm.GetItemFarmIntent) == "function", "CombatFarm export missing GetItemFarmIntent")
assert(type(CombatFarm.SetItemFarmIntent) == "function", "CombatFarm export missing SetItemFarmIntent")

return CombatFarm
