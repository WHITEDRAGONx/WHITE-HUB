-- REVISION: b40b1ccf48d51bea3b51718a9c0f6d20a33eb145f6c8a30e78b35a5190d7c4e2
-- Shared task facade; bind after dependency initialization, never override global task.
local rawTask=task
local taskScope=nil
local task=setmetatable({
    spawn=function(fn,...) if taskScope then return taskScope.spawn(fn,...) end;return rawTask.spawn(fn,...) end,
    delay=function(seconds,fn,...) if taskScope then return taskScope.delay(seconds,fn,...) end;return rawTask.delay(seconds,fn,...) end,
    defer=function(fn,...) if taskScope then return taskScope.defer(fn,...) end;return rawTask.defer(fn,...) end,
},{__index=rawTask})
-- WH-RUNTIME-20261206-CORE-R2
-- WH-RUNTIME-20261206-CORE-R1
-- WHITE HUB bundled modules. Each module has a private lexical scope.
-- CORE-SERVICES-20261201-R11-ACCOUNT-PROFILE-CHECKPOINT-ISOLATION
local Bundle = {}

do
-- BEGIN Config.lua; original module body retained.
-- =====================
-- Config.lua (WHITE HUB V3)
-- Safer config loading/saving + batch updates.
-- =====================

local HttpService = game:GetService("HttpService")
local LocalPlayer = game:GetService("Players").LocalPlayer
local LEGACY_CONFIG_FILE = "WhiteHubConfig.json"
local function userScopedJsonFile(prefix, fallback)
    local userId = LocalPlayer and tonumber(LocalPlayer.UserId)
    if userId and userId > 0 then
        return prefix .. "_" .. string.format("%.0f", userId) .. ".json"
    end
    return fallback
end
local CONFIG_FILE = userScopedJsonFile("WhiteHubConfig", LEGACY_CONFIG_FILE)

local Config = {}
local _data = nil
local lastSavedConfig=nil
local saveTicket=0
local saveDirty=false
local presentationKeys={
    SettingsUISounds=true,SettingsBlackScreen=true,SettingsLowGraphics=true,SettingsCapFPS30=true,
    SettingsUncapFPS=true,ConsoleFollow=true,
}
local function schedulePreferenceSave()
    saveDirty=true
    saveTicket=saveTicket+1
    local ticket=saveTicket
    rawTask.delay(0.35,function()
        if ticket==saveTicket and saveDirty then Config:Save() end
    end)
end

local Defaults = {
    BuyLucky = true,
    AutoSell = true,
    ConsoleFollow = true, -- Keep Console follow preference across server hops via WhiteHubConfig.json.
    FastSellHidden = true,
    FastPickupEnabled = true, -- default ON for new/unset configs; saved user choice (true/false) is preserved. Toggle stays in Farm tab.
    HalloweenFastDialogue = false, -- opt-in client-rendering suppression.
    WebhookURL = "",
    Phase1Notified = false,
    Phase3Notified = false,
    FarmEnabled = false,
    EventItemsFarmEnabled = false, -- Exclusive candy-only collection; separate from normal Item Farm.
    HalloweenAutoTurnIn = false, -- Opt-in: remote turn-in only when all four candy colors are at cap.
    HalloweenAutoBuy = false, -- Explicit opt-in per runtime, never resumed after hop.
    HalloweenAutoBuyLucky = false, -- Farm tab: repeatable Lucky Arrow purchase (100 pts); persisted, every buy verified.
    HalloweenRewardCategory = "2026 Halloween Event Items",
    HalloweenRewardTarget = "", -- Saved wishlist only; purchases are not enabled.
    AutoPrestige = false,
    PrestigeMaxNotified = false,
    StayInPrivateServer = false,
    SettingsCapFPS30 = false,
    SettingsUncapFPS = false,
    SettingsLowGraphics = false,
    SettingsUISounds = true,
    SettingsBlackScreen = false,
    CommunityAntiAFK = false, -- Explicit opt-in; no kick/ban immunity claimed.
    -- Stand Farm starts OFF; an explicitly saved ON choice resumes through guarded startup.
    StandFarmEnabled = false,
    StandFarmAutoRequiem = false,
    StandFarmAutoMIH = false,
    StandFarmConsumables = {"Mysterious Arrow", "Rib Cage of The Saint's Corpse"},
    StandFarmUseLuckyArrow = false, -- Explicit opt-in; selected Lucky Arrows cannot be consumed without authorization.
    StandFarmKeepValuableSkin = true, -- Preserve A-tier+ community value skins; unknown names fail safe.
    StandFarmKeepAnyShiny = false, -- Optional protection for every non-plain skin.
    StandFarmTargets = {}, -- Optional multi-select Stand targets; empty means any Stand.
    StandFarmSkinTargets = {}, -- Optional multi-select skin targets; empty means any skin.
    StandFarmAutoRestock = false, -- Uses Item Farm collection and the shared ServerHop pipeline.
    StandFarmMaxHops = 3, -- Internal safety ceiling for one-use Stand Farm transfers.
    StandFarmRestockPendingItem = "", -- Non-secret restart notice, never a resume command.
    StandFarmPityLimit = 20,

    NPCFarmEnabled = false,
    QuestFarmEnabled = false,
    AutoChooseQuest = false,
    SelectedQuest = "",
    SelectedNPC = "",
    AutoSkills = {},

    SellItems = {
        ["Gold Coin"] = true,
        ["Rokakaka"] = true,
        ["Pure Rokakaka"] = true,
        ["Mysterious Arrow"] = true,
        ["Diamond"] = true,
        ["Ancient Scroll"] = true,
        ["Caesar's Headband"] = true,
        ["Stone Mask"] = true,
        ["Rib Cage of The Saint's Corpse"] = true,
        ["Quinton's Glove"] = true,
        ["Zeppeli's Hat"] = true,
        ["Lucky Arrow"] = false,
        ["Lucky Stone Mask"] = false,
        ["Clackers"] = true,
        ["Steel Ball"] = true,
        ["Dio's Diary"] = true,
    }
}

local function cloneTable(tbl)
    local out = {}
    for k, v in pairs(tbl) do
        out[k] = type(v) == "table" and cloneTable(v) or v
    end
    return out
end

local function ApplyDefaults(data)
    data = type(data) == "table" and data or {}
    local hadConsumableList = type(data.StandFarmConsumables) == "table"
    local legacyConsumable = data.StandFarmConsumable
    local legacyStandTarget = data.StandFarmTarget
    local hadStandTargets = type(data.StandFarmTargets) == "table"
    local hadSkinTargets = type(data.StandFarmSkinTargets) == "table"

    for key, default in pairs(Defaults) do
        if key ~= "SellItems" then
            if data[key] == nil then
                data[key] = type(default) == "table" and cloneTable(default) or default
            end
        end
    end

    -- Purchases never resume silently after a server change.
    data.HalloweenAutoBuy = false
    data.DioHeavenFarmEnabled = nil -- DIO OH is now a manually selected Quest Farm entry.
    if type(data.SettingsUncapFPS) ~= "boolean" then data.SettingsUncapFPS = false end
    if type(data.SettingsUISounds) ~= "boolean" then data.SettingsUISounds = true end
    if data.SettingsUncapFPS == true and data.SettingsCapFPS30 == true then
        data.SettingsCapFPS30 = false
    end
    if type(data.HalloweenAutoTurnIn) ~= "boolean" then data.HalloweenAutoTurnIn = false end
    if type(data.HalloweenAutoBuyLucky) ~= "boolean" then data.HalloweenAutoBuyLucky = false end
    if type(data.FastPickupEnabled) ~= "boolean" then data.FastPickupEnabled = true end
    if type(data.HalloweenFastDialogue) ~= "boolean" then data.HalloweenFastDialogue = false end
    -- R55: quick-travel positions resolve from live map/NPC anchors.
    data.MerchantTeleportPosition = nil
    data.ArcadeTeleportPosition = nil
    data.CleanHopBeta = nil
    data.MerchantPacingBeta = nil
    -- Old or corrupt saves must never enable two item collection modes together.
    if type(data.FarmEnabled) ~= "boolean" then data.FarmEnabled = false end
    if type(data.EventItemsFarmEnabled) ~= "boolean" then data.EventItemsFarmEnabled = false end
    if data.FarmEnabled == true or data.AutoPrestige == true or data.StandFarmEnabled == true
        or data.QuestFarmEnabled == true or data.NPCFarmEnabled == true
        then
        data.EventItemsFarmEnabled = false
    end
    if type(data.HalloweenRewardCategory) ~= "string" then data.HalloweenRewardCategory = Defaults.HalloweenRewardCategory end
    if type(data.HalloweenRewardTarget) ~= "string" then data.HalloweenRewardTarget = "" end
    if type(data.AutoSkills) ~= "table" then data.AutoSkills = {} end
    if type(data.SellItems) ~= "table" then data.SellItems = {} end
    if type(data.StandFarmAutoRequiem) ~= "boolean" then data.StandFarmAutoRequiem = false end
    if type(data.StandFarmAutoMIH) ~= "boolean" then data.StandFarmAutoMIH = false end
    if type(data.StandFarmUseLuckyArrow) ~= "boolean" then data.StandFarmUseLuckyArrow = false end
    if type(data.StandFarmKeepValuableSkin) ~= "boolean" then data.StandFarmKeepValuableSkin = true end
    if type(data.StandFarmKeepAnyShiny) ~= "boolean" then data.StandFarmKeepAnyShiny = false end

    local function cleanNameList(value, limit)
        local out, seen = {}, {}
        if type(value) ~= "table" or #value > limit then return out end
        local count = 0
        for index, name in pairs(value) do
            count = count + 1
            if type(index) ~= "number" or index % 1 ~= 0 or index < 1 or index > #value
                or type(name) ~= "string" or name == "" or name == "None"
                or #name > 100 or name:find("%c") then
                return {}
            end
            if not seen[name] then out[#out + 1] = name; seen[name] = true end
        end
        if count ~= #value then return {} end
        table.sort(out)
        return out
    end

    if not hadStandTargets and type(legacyStandTarget) == "string"
        and legacyStandTarget ~= "" and legacyStandTarget ~= "None" then
        data.StandFarmTargets = {legacyStandTarget}
    else
        data.StandFarmTargets = cleanNameList(data.StandFarmTargets, 25)
    end
    data.StandFarmSkinTargets = hadSkinTargets
        and cleanNameList(data.StandFarmSkinTargets, 25) or {}

    local allowedStandConsumables = {
        ["Mysterious Arrow"] = true,
        ["Rib Cage of The Saint's Corpse"] = true,
        ["Lucky Arrow"] = true,
    }
    if not hadConsumableList then
        if allowedStandConsumables[legacyConsumable] then
            data.StandFarmConsumables = {legacyConsumable}
        else
            data.StandFarmConsumables = cloneTable(Defaults.StandFarmConsumables)
        end
    end
    local cleanConsumables, seenConsumables = {}, {}
    local rawConsumables = type(data.StandFarmConsumables) == "table" and data.StandFarmConsumables or {}
    local validConsumableList = #rawConsumables <= 3
    for index, value in pairs(rawConsumables) do
        if type(index) ~= "number" or index % 1 ~= 0 or index < 1 or index > #rawConsumables
            or not allowedStandConsumables[value] or seenConsumables[value] then
            validConsumableList = false
            break
        end
        if value ~= "Lucky Arrow" or data.StandFarmUseLuckyArrow then
            cleanConsumables[#cleanConsumables + 1] = value
        end
        seenConsumables[value] = true
    end
    if not validConsumableList then
        cleanConsumables = cloneTable(Defaults.StandFarmConsumables)
    end
    data.StandFarmConsumables = cleanConsumables
    data.StandFarmConsumable = nil
    data.StandFarmTarget = nil

    local standPityLimit=tonumber(data.StandFarmPityLimit)
    if not standPityLimit or standPityLimit~=standPityLimit or standPityLimit%1~=0
        or standPityLimit<0 or standPityLimit>10000 then
        data.StandFarmPityLimit=Defaults.StandFarmPityLimit
    else
        data.StandFarmPityLimit=standPityLimit
    end

    -- Retire old single-target and single-consumable Stand Farm controls.
    data.StandFarmMode = nil
    data.StandFarmRestockHop = nil
    data.StandFarmResumeAfterHop = nil

    for name, default in pairs(Defaults.SellItems) do
        if data.SellItems[name] == nil then
            data.SellItems[name] = default
        end
    end

    return data
end

local ACCOUNT_PROGRESS_CHECKPOINTS = {
    StandFarmMIHHeavenStarted = true,
    StandFarmMIHGateAccepted = true,
    StandFarmMIHDiscStarted = true,
    StandFarmMIHBoneStarted = true,
    StandFarmMIHDioQuestAccepted = true,
    StandFarmMIHBaseBoneCount = true,
    StandFarmMIHBaseDiscCount = true,
}

local function resetUnscopedProgressCheckpoints(data)
    for key in pairs(ACCOUNT_PROGRESS_CHECKPOINTS) do
        data[key] = nil
    end
    data.WhiteHubAccountProfileVersion = 1
end

function Config:Load()
    if _data then return true end

    local ok, result, importedLegacy = pcall(function()
        local function readConfig(path)
            if type(isfile) == "function" and type(readfile) == "function" and isfile(path) then
                return HttpService:JSONDecode(readfile(path))
            end
            return nil
        end

        local scoped = readConfig(CONFIG_FILE)
        if type(scoped) == "table" or CONFIG_FILE == LEGACY_CONFIG_FILE then
            return scoped, false
        end

        -- Import ordinary preferences once, but never copy progression
        -- checkpoints whose account ownership is unknown in the old shared file.
        local legacy = readConfig(LEGACY_CONFIG_FILE)
        return legacy, type(legacy) == "table"
    end)

    if ok and type(result) == "table" then
        local migrateStandFarm = result.StandFarmMode ~= nil
            or result.StandFarmRestockHop ~= nil
            or result.StandFarmResumeAfterHop ~= nil
            or result.StandFarmConsumable ~= nil
            or result.StandFarmConsumables == nil
            or result.StandFarmTarget ~= nil
            or result.StandFarmKeepValuableSkin == nil
            or result.StandFarmKeepAnyShiny == nil
            or result.StandFarmTargets == nil or result.StandFarmSkinTargets == nil
        local profileVersion = tonumber(result.WhiteHubAccountProfileVersion) or 0
        local resetProgress = importedLegacy == true or profileVersion < 1

        _data = ApplyDefaults(result)
        if resetProgress then
            resetUnscopedProgressCheckpoints(_data)
        end

        if importedLegacy or migrateStandFarm or resetProgress then self:Save() end
        if importedLegacy then
            print("[Config] Imported legacy preferences into this UserId profile; account progression checkpoints will be recovered from live inventory/objectives.")
        elseif resetProgress then
            print("[Config] Upgraded account profile; unscoped MIH progress checkpoints cleared for live-state recovery.")
        else
            print("[Config] Loaded account-scoped settings.")
        end
        return true
    end

    _data = ApplyDefaults({})
    resetUnscopedProgressCheckpoints(_data)
    if not ok then
        warn("[Config] Failed to read config: " .. tostring(result))
    else
        print("[Config] No existing config found — using defaults.")
    end
    return false
end

function Config:Save()
    saveTicket=saveTicket+1
    if not _data then return false end
    if type(writefile) ~= "function" then
        warn("[Config] writefile is unavailable; settings will not persist.")
        return false
    end

    local ok, err = pcall(function()
        local encoded=HttpService:JSONEncode(_data)
        if encoded~=lastSavedConfig then
            writefile(CONFIG_FILE,encoded)
            lastSavedConfig=encoded
        end
    end)
    if not ok then
        warn("[Config] Save failed: " .. tostring(err))
    else
        saveDirty=false
    end
    return ok
end

function Config:Get(key)
    if not _data then self:Load() end
    return _data[key]
end

function Config:Set(key, value, skipSave)
    if not _data then self:Load() end
    if _data[key]==value and type(value)~="table" then
        if saveDirty and not skipSave and not presentationKeys[key] then return self:Save() end
        return true
    end
    _data[key] = value
    saveDirty=true
    if not skipSave then
        if presentationKeys[key] then schedulePreferenceSave();return true end
        return self:Save()
    end
    return true
end

function Config:SetMany(values)
    if not _data then self:Load() end
    if type(values) ~= "table" then return false end
    local onlyPresentation=true
    for key,value in pairs(values) do
        _data[key]=value
        if not presentationKeys[key] then onlyPresentation=false end
    end
    saveDirty=true
    if onlyPresentation then schedulePreferenceSave();return true end
    return self:Save()
end

function Config:GetSellItem(name)
    if not _data then self:Load() end
    return _data.SellItems[name]
end

function Config:SetSellItem(name, value, skipSave)
    if not _data then self:Load() end
    _data.SellItems[name] = value
    saveDirty=true
    if not skipSave then return self:Save() end
    return true
end

function Config:GetSellItems()
    if not _data then self:Load() end
    return _data.SellItems
end

function Config:Destroy()
    saveTicket=saveTicket+1
    if saveDirty then self:Save() end
end

Bundle.Config = Config

end

do
-- BEGIN RemoteAudit.lua; original module body retained.
-- WHITE HUB RemoteAudit
-- Passive diagnostics for remotes used/discovered by WHITE HUB.
-- No __namecall hooks, hookfunction patches, remote blocking or code execution.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ProximityPromptService = game:GetService("ProximityPromptService")

local RemoteAudit = {}
RemoteAudit.Build = "WHITE-SPY-20261201-R4-OPT-IN-LAZY-SCAN"
RemoteAudit._records = {}
RemoteAudit._coalesced = {}
RemoteAudit._catalog = {}
RemoteAudit._connections = {}
RemoteAudit._runtimeLog = nil
RemoteAudit._listeners = {}
RemoteAudit._nextListenerId = 0
RemoteAudit._observedRemoteEvents = setmetatable({}, {__mode = "k"})
RemoteAudit._observedTextObjects = setmetatable({}, {__mode = "k"})
RemoteAudit._enabled = false
RemoteAudit._running = false
RemoteAudit._maxRecords = 180

local function clockText()
    local ok, value = pcall(function()
        return os.date("%H:%M:%S")
    end)
    return ok and tostring(value) or string.format("%.2f", os.clock())
end

local function safePath(instance)
    local ok, path = pcall(function()
        return instance:GetFullName()
    end)
    return ok and tostring(path) or tostring(instance)
end

local function safeToString(value)
    local ok, result = pcall(tostring, value)
    return ok and tostring(result) or "<tostring failed>"
end

local function summarizeValue(value, depth, seen)
    local valueType = typeof(value)
    if value == nil then return "nil" end

    if valueType == "Instance" then
        local className = "Instance"
        pcall(function() className = value.ClassName end)
        return "<" .. tostring(className) .. "> " .. safePath(value)
    end

    if type(value) == "string" then
        local text = value:gsub("[%c]", " ")
        if #text > 120 then text = text:sub(1, 117) .. "..." end
        return string.format("%q", text)
    end

    if type(value) == "number" or type(value) == "boolean" then
        return safeToString(value)
    end

    if type(value) == "table" then
        depth = depth or 0
        seen = seen or {}
        if seen[value] then return "{<cycle>}" end
        if depth >= 2 then return "{...}" end

        seen[value] = true
        local parts = {}
        local count = 0
        for key, item in pairs(value) do
            count = count + 1
            if count > 8 then
                parts[#parts + 1] = "..."
                break
            end
            local keyText = type(key) == "string" and key or safeToString(key)
            if #keyText > 40 then keyText = keyText:sub(1, 37) .. "..." end
            parts[#parts + 1] = tostring(keyText) .. "=" .. summarizeValue(item, depth + 1, seen)
        end
        seen[value] = nil
        return "{" .. table.concat(parts, ", ") .. "}"
    end

    return safeToString(valueType) .. "(" .. safeToString(value) .. ")"
end

local function summarizeArgs(args)
    local parts = {}
    local amount = math.min(tonumber(args.n) or #args, 10)
    for index = 1, amount do
        parts[#parts + 1] = "[" .. tostring(index) .. "]=" .. summarizeValue(args[index], 0, {})
    end
    if (tonumber(args.n) or #args) > amount then
        parts[#parts + 1] = "..."
    end
    return table.concat(parts, ", ")
end

function RemoteAudit:_write(level, moduleName, message)
    local logger = self._runtimeLog
    if logger and type(logger.Write) == "function" then
        pcall(logger.Write, logger, level or "INFO", moduleName or "RemoteAudit", message)
    end
end

function RemoteAudit:_notify(record)
    for id, callback in pairs(self._listeners or {}) do
        local ok = pcall(callback, record)
        if not ok then self._listeners[id] = nil end
    end
end

function RemoteAudit:Subscribe(callback)
    if type(callback) ~= "function" then return nil end
    self._nextListenerId = (self._nextListenerId or 0) + 1
    local id = self._nextListenerId
    self._listeners[id] = callback
    local disconnected = false
    return {
        Disconnect = function()
            if disconnected then return end
            disconnected = true
            if self._listeners then self._listeners[id] = nil end
        end,
    }
end

function RemoteAudit:_remember(instance)
    if not instance or typeof(instance) ~= "Instance" then return end
    local valid = false
    pcall(function()
        valid = instance:IsA("RemoteEvent") or instance:IsA("RemoteFunction")
    end)
    if not valid then return end

    local className = "Remote"
    pcall(function() className = instance.ClassName end)
    local path = safePath(instance)
    local existed = self._catalog[path] ~= nil
    self._catalog[path] = {
        Path = path,
        Class = tostring(className),
        Name = tostring(instance.Name),
    }
    -- ClientFX is a high-volume combat/cosmetic stream, not a dialogue/quest signal.
    -- Do not attach a per-packet observer to it; this avoids formatting every hit/sound.
    if instance:IsA("RemoteEvent") and instance.Name ~= "ClientFX" and self._enabled and not self._observedRemoteEvents[instance] then
        self._observedRemoteEvents[instance] = true
        local connection = instance.OnClientEvent:Connect(function(...)
            if not self._running or not self._enabled then return end
            local args = table.pack(...)
            local payload = summarizeArgs(args)
            -- Only retain explicit quest/dialogue terms. NPC names inside combat FX
            -- payloads are not evidence of story flow and caused false-positive spam.
            local searchable = (path .. " " .. payload):lower()
            local relevant = false
            for _, keyword in ipairs({
                "dialogue", "quest", "storyline", "prompttriggered",
                "enddialogue", "objective", "mission",
            }) do
                if searchable:find(keyword, 1, true) then
                    relevant = true
                    break
                end
            end
            if relevant then
                self:Stage("GameFlow", "INBOUND_DIALOGUE_QUEST_REMOTE_EVENT", {
                    remote = path,
                    args = payload:sub(1, 1200),
                })
            end
        end)
        self._connections[#self._connections + 1] = connection
    end

    if not existed then
        self._discovered = (self._discovered or 0) + 1
    end
end

function RemoteAudit:_watchRoot(root)
    if not root or typeof(root) ~= "Instance" then return end
    local ok, connection = pcall(function()
        return root.DescendantAdded:Connect(function(instance)
            if self._running then self:_remember(instance) end
        end)
    end)
    if ok and connection then
        self._connections[#self._connections + 1] = connection
    end
end

function RemoteAudit:Scan()
    if not self._running then return {Events = 0, Functions = 0, Total = 0} end

    self._catalog = {}
    local player = Players.LocalPlayer
    local roots = {ReplicatedStorage}
    local dialogueRoot = workspace:FindFirstChild("Dialogues")
    if dialogueRoot then roots[#roots + 1] = dialogueRoot end
    if player and player.Character then roots[#roots + 1] = player.Character end
    local scanned = 0
    for _, root in ipairs(roots) do
        if root then
            local descendants = {}
            local ok = pcall(function()
                descendants = root:GetDescendants()
            end)
            if ok then
                local limit = math.min(#descendants, 10000)
                for index = 1, limit do
                    scanned = scanned + 1
                    self:_remember(descendants[index])
                end
            end
            self:_remember(root)
        end
    end

    local stats = {Events = 0, Functions = 0, Total = 0, Scanned = scanned}
    for _, entry in pairs(self._catalog) do
        stats.Total = stats.Total + 1
        if entry.Class == "RemoteEvent" then
            stats.Events = stats.Events + 1
        elseif entry.Class == "RemoteFunction" then
            stats.Functions = stats.Functions + 1
        end
    end
    self._lastScanStats = stats
    self._lastScanAt = os.clock()
    return stats
end

function RemoteAudit:_append(record, signature, logToRuntime)
    local now = os.clock()
    local previous = self._coalesced[signature]
    if previous and now - (previous.LastAt or 0) <= 1.25 then
        previous.Count = (previous.Count or 1) + 1
        previous.LastAt = now
        previous.Status = record.Status or previous.Status
        previous.Return = record.Return or previous.Return
        previous.Error = record.Error or previous.Error

        if logToRuntime and previous.Count % 20 == 0 then
            self:_write("INFO", record.Module, "[WHITE SPY] " .. record.Kind
                .. " repeated " .. tostring(previous.Count) .. "x | " .. tostring(record.Detail))
        end
        self:_notify(previous)
        return previous
    end

    record.Time = clockText()
    record.FirstAt = now
    record.LastAt = now
    record.Count = 1
    record.Signature = signature
    self._coalesced[signature] = record
    table.insert(self._records, record)
    while #self._records > self._maxRecords do
        local removed=table.remove(self._records, 1)
        if removed and removed.Signature and self._coalesced[removed.Signature]==removed then
            self._coalesced[removed.Signature]=nil
        end
    end

    if logToRuntime then
        self:_write("INFO", record.Module, "[WHITE SPY] " .. record.Kind
            .. " | " .. tostring(record.Detail) .. " | status=" .. tostring(record.Status))
    end
    self:_notify(record)
    return record
end


local function classifyFlow(stageName, args)
    local stage = tostring(stageName or ""):upper()
    if stage:find("DIALOGUE", 1, true) or stage:find("PROMPT", 1, true)
        or stage:find("NPC", 1, true) then
        return "DIALOGUE / NPC"
    end
    if stage:find("QUEST", 1, true) or stage:find("STORY", 1, true)
        or stage:find("PRESTIGE", 1, true) then
        return "QUEST / STORY"
    end

    if type(args) == "table" then
        for index = 1, args.n or #args do
            local value = args[index]
            if value == "PromptTriggered" or value == "EndDialogue" then
                return "DIALOGUE / NPC"
            end
            if type(value) == "table" then
                for key in pairs(value) do
                    local keyText = tostring(key):lower()
                    if keyText == "npc" or keyText == "dialogue" or keyText == "option" then
                        return "DIALOGUE / NPC"
                    elseif keyText == "quest" or keyText == "objective" or keyText == "storyline" then
                        return "QUEST / STORY"
                    end
                end
            end
        end
        local text = summarizeArgs(args):lower()
        if text:find("prompttriggered", 1, true) or text:find("enddialogue", 1, true)
            or text:find("dialogue", 1, true) then
            return "DIALOGUE / NPC"
        end
        if text:find("quest", 1, true) or text:find("objective", 1, true)
            or text:find("storyline", 1, true) then
            return "QUEST / STORY"
        end
    end
    return nil
end

function RemoteAudit:Stage(moduleName, stageName, details)
    if not self._enabled then return false end
    moduleName = tostring(moduleName or "General")
    stageName = tostring(stageName or "STAGE")
    local detailText = type(details) == "table"
        and summarizeValue(details, 0, {})
        or tostring(details or "")
    local flow = classifyFlow(stageName)
    local signature = "STAGE|" .. moduleName .. "|" .. stageName .. "|" .. detailText
    self:_append({
        Kind = "STAGE",
        Module = moduleName,
        Method = "-",
        Remote = "-",
        Args = "-",
        Status = "OBSERVED",
        Flow = flow,
        Detail = stageName .. " " .. detailText,
    }, signature, true)
    return true
end

function RemoteAudit:_recordCall(moduleName, method, remote, args, status, returnText, errorText)
    if not self._enabled then return end
    local path = safePath(remote)
    local argText = summarizeArgs(args)
    local detail = tostring(method) .. " " .. path .. " args={" .. argText .. "}"
    local firstArg = args[1]
    local highVolume = moduleName == "CombatFarm"
        and ((firstArg == "Attack") or (firstArg == "InputBegan"))
    local flow = classifyFlow(nil, args)
    local signature = table.concat({moduleName, method, path, argText}, "|")
    self:_append({
        Kind = "CALL",
        Module = tostring(moduleName or "General"),
        Method = tostring(method),
        Remote = path,
        Args = argText,
        Status = tostring(status),
        Flow = flow,
        Return = returnText and tostring(returnText) or nil,
        Error = errorText and tostring(errorText) or nil,
        Detail = detail,
    }, signature, not highVolume or flow ~= nil)
end

function RemoteAudit:Fire(moduleName, remote, ...)
    if not remote then error("RemoteAudit received a nil RemoteEvent", 2) end
    if not self._enabled or typeof(remote) ~= "Instance" or not remote:IsA("RemoteEvent") then
        return remote:FireServer(...)
    end

    local args = table.pack(...)
    local result = table.pack(pcall(function()
        return remote:FireServer(table.unpack(args, 1, args.n))
    end))
    if result[1] then
        self:_recordCall(moduleName, "FireServer", remote, args, "LOCAL_CALL_OK")
    else
        self:_recordCall(moduleName, "FireServer", remote, args, "LOCAL_CALL_ERROR", nil, result[2])
        error(result[2], 0)
    end
    -- FireServer is one-way: LOCAL_CALL_OK means the local call returned
    -- without throwing; it is not proof that the server accepted the action.
    return nil
end

function RemoteAudit:Invoke(moduleName, remote, ...)
    if not remote then error("RemoteAudit received a nil RemoteFunction", 2) end
    if not self._enabled or typeof(remote) ~= "Instance" or not remote:IsA("RemoteFunction") then
        return remote:InvokeServer(...)
    end

    local args = table.pack(...)
    local result = table.pack(pcall(function()
        return remote:InvokeServer(table.unpack(args, 1, args.n))
    end))
    if result[1] then
        local returnText = summarizeArgs({n = result.n - 1, table.unpack(result, 2, result.n)})
        self:_recordCall(moduleName, "InvokeServer", remote, args, "RETURNED", returnText)
        return table.unpack(result, 2, result.n)
    end

    self:_recordCall(moduleName, "InvokeServer", remote, args, "INVOKE_ERROR", nil, result[2])
    error(result[2], 0)
end

function RemoteAudit:GetRecords(limit)
    local output = {}
    local startAt = math.max(1, #self._records - (tonumber(limit) or 100) + 1)
    for index = startAt, #self._records do
        local source = self._records[index]
        output[#output + 1] = {
            Time = source.Time,
            Kind = source.Kind,
            Module = source.Module,
            Method = source.Method,
            Remote = source.Remote,
            Args = source.Args,
            Status = source.Status,
            Return = source.Return,
            Error = source.Error,
            Detail = source.Detail,
            Flow = source.Flow,
            Count = source.Count,
            LastAt = source.LastAt,
        }
    end
    table.sort(output, function(a, b)
        return (a.LastAt or 0) < (b.LastAt or 0)
    end)
    return output
end


function RemoteAudit:GetFlowRecords(limit)
    local output = {}
    for _, source in ipairs(self._records) do
        if source.Flow then
            output[#output + 1] = {
                Time = source.Time,
                Kind = source.Kind,
                Module = source.Module,
                Method = source.Method,
                Remote = source.Remote,
                Args = source.Args,
                Status = source.Status,
                Return = source.Return,
                Error = source.Error,
                Detail = source.Detail,
                Flow = source.Flow,
                Count = source.Count,
                LastAt = source.LastAt,
            }
        end
    end
    table.sort(output, function(a, b)
        return (a.LastAt or 0) < (b.LastAt or 0)
    end)
    local maximum = math.max(1, tonumber(limit) or 100)
    while #output > maximum do table.remove(output, 1) end
    return output
end

function RemoteAudit:GetRemoteMapText()
    local entries = {}
    for _, entry in pairs(self._catalog) do
        entries[#entries + 1] = entry
    end
    table.sort(entries, function(a, b) return a.Path < b.Path end)

    local lines = {
        "REMOTE MAP",
        "----------------------------------------",
        "Discovered remotes: " .. tostring(#entries),
    }
    for index = 1, math.min(#entries, 120) do
        local entry = entries[index]
        lines[#lines + 1] = ("[%s] %s"):format(entry.Class, entry.Path)
    end
    if #entries > 120 then
        lines[#lines + 1] = "... " .. tostring(#entries - 120) .. " more omitted"
    end
    return table.concat(lines, "\n")
end

function RemoteAudit:GetConsoleText()
    local stats = self._lastScanStats or {Events = 0, Functions = 0, Total = 0, Scanned = 0}
    local mapEntries = {}
    for _, entry in pairs(self._catalog) do
        mapEntries[#mapEntries + 1] = entry
    end
    table.sort(mapEntries, function(a, b) return a.Path < b.Path end)

    local records = self:GetFlowRecords(50)
    local lines = {
        "WHITE HUB V5 - WHITE SPY",
        "========================================",
        "Build: " .. tostring(self.Build),
        "Capture: " .. (self._enabled and "ON — SCOPED GAME FLOW" or "OFF"),
        "Observed: WHITE HUB remote calls, NPC proximity prompts, quest/dialogue UI changes and matching inbound RemoteEvents.",
        "Not observed: outgoing calls made only by unrelated game LocalScripts; no global namecall hook is installed.",
        "M1 / jump / dash / block are excluded from the FLOW list.",
        ("Map: %d RemoteEvents | %d RemoteFunctions | %d total | scanned %d objects"):format(
            stats.Events or 0, stats.Functions or 0, stats.Total or 0, stats.Scanned or 0
        ),
        ("Stored records: %d | FLOW records: %d | Limit: %d"):format(#self._records, #records, self._maxRecords),
        "",
        "DISCOVERED REMOTES (cached map; use Scan Map to refresh)",
        "----------------------------------------",
    }

    for index = 1, math.min(#mapEntries, 30) do
        local entry = mapEntries[index]
        lines[#lines + 1] = ("[%s] %s"):format(entry.Class, entry.Path)
    end
    if #mapEntries == 0 then lines[#lines + 1] = "No remotes discovered yet." end
    if #mapEntries > 30 then
        lines[#lines + 1] = "... " .. tostring(#mapEntries - 30) .. " more omitted"
    end

    lines[#lines + 1] = ""
    lines[#lines + 1] = "GAME FLOW — DIALOGUE / QUEST / NPC"
    lines[#lines + 1] = "----------------------------------------"
    lines[#lines + 1] = "LOCAL_CALL_OK means only that FireServer returned locally; it is not server acceptance."

    for _, record in ipairs(records) do
        local repeatText = (record.Count or 1) > 1 and (" x" .. tostring(record.Count)) or ""
        lines[#lines + 1] = ("[%s] [%s] [%s] [%s] %s%s"):format(
            tostring(record.Time or "?"),
            tostring(record.Kind or "?"),
            tostring(record.Module or "?"),
            tostring(record.Status or "?"),
            tostring(record.Detail or record.Remote or ""),
            repeatText
        )
        if record.Return then lines[#lines + 1] = "    RETURN: " .. tostring(record.Return) end
        if record.Error then lines[#lines + 1] = "    ERROR: " .. tostring(record.Error) end
    end
    if #records == 0 then
        lines[#lines + 1] = "No dialogue / quest / NPC flow events captured yet."
        lines[#lines + 1] = "Trigger an NPC prompt or run a WHITE HUB dialogue / quest interaction to populate this view."
    end
    return table.concat(lines, "\n")
end

function RemoteAudit:GetReport()
    local stats = self:Scan()
    local records = self:GetFlowRecords(150)
    local lines = {
        "WHITE HUB V5 - WHITE SPY REPORT",
        "========================================",
        "Build: " .. tostring(self.Build),
        "Runtime ID: " .. tostring(self._runtimeLog and self._runtimeLog.RuntimeId or "unknown"),
        "PlaceId: " .. tostring(game.PlaceId),
        "JobId: " .. tostring(game.JobId),
        "Capture: " .. (self._enabled and "ON — SCOPED GAME FLOW" or "OFF"),
        "Observed: WHITE HUB remote calls, NPC prompts, quest/dialogue UI changes and matching inbound events.",
        "Not observed: outgoing calls made only by unrelated game LocalScripts; no global namecall hook is installed.",
        "M1 / jump / dash / block are excluded from the FLOW list.",
        ("Map: %d events | %d functions | %d total | %d objects scanned"):format(
            stats.Events or 0, stats.Functions or 0, stats.Total or 0, stats.Scanned or 0
        ),
        "",
        self:GetRemoteMapText(),
        "",
        "GAME FLOW — DIALOGUE / QUEST / NPC (last " .. tostring(#records) .. ")",
        "----------------------------------------",
        "LOCAL_CALL_OK confirms only that FireServer returned locally, not server acceptance.",
    }

    for _, record in ipairs(records) do
        local repeatText = (record.Count or 1) > 1 and (" x" .. tostring(record.Count)) or ""
        lines[#lines + 1] = ("[%s] [%s] [%s] [%s] %s%s"):format(
            tostring(record.Time or "?"),
            tostring(record.Kind or "?"),
            tostring(record.Module or "?"),
            tostring(record.Status or "?"),
            tostring(record.Detail or record.Remote or ""),
            repeatText
        )
        if record.Return then lines[#lines + 1] = "    RETURN: " .. tostring(record.Return) end
        if record.Error then lines[#lines + 1] = "    ERROR: " .. tostring(record.Error) end
    end
    return table.concat(lines, "\n")
end

function RemoteAudit:SetEnabled(value)
    local nextEnabled = value == true
    local changed = nextEnabled ~= self._enabled
    self._enabled = nextEnabled
    if self._enabled and changed then
        local ok, stats = pcall(self.Scan, self)
        if not ok then
            self._enabled = false
            self:_write("WARN", "RemoteAudit", "Capture enabled but remote scan failed: " .. tostring(stats))
            return false
        end
        self:_write("INFO", "RemoteAudit", "Capture enabled; map ready: "
            .. tostring(stats.Events or 0) .. " RemoteEvents, "
            .. tostring(stats.Functions or 0) .. " RemoteFunctions.")
    else
        self:_write("INFO", "RemoteAudit", "Capture " .. (self._enabled and "enabled" or "disabled"))
    end
    return self._enabled
end

function RemoteAudit:Init(Modules)
    self._runtimeLog = Modules and Modules.RuntimeLog
    self._records = {}
    self._coalesced = {}
    self._catalog = {}
    self._connections = {}
    self._listeners = {}
    self._nextListenerId = 0
    self._observedRemoteEvents = setmetatable({}, {__mode = "k"})
    self._observedTextObjects = setmetatable({}, {__mode = "k"})
    self._running = true
    self._enabled = false
    self.Build = "WHITE-SPY-20261201-R4-OPT-IN-LAZY-SCAN"
    self._lastScanStats = {Events = 0, Functions = 0, Total = 0, Scanned = 0}

    self:_watchRoot(ReplicatedStorage)
    local dialogueRoot = workspace:FindFirstChild("Dialogues")
    if dialogueRoot then self:_watchRoot(dialogueRoot) end

    local player = Players.LocalPlayer
    if player then
        local function watchCharacter(character)
            if character then
                -- DescendantAdded keeps the character map current. Do not launch
                -- a full ReplicatedStorage scan on every respawn.
                self:_watchRoot(character)
            end
        end
        if player.Character then watchCharacter(player.Character) end
        self._connections[#self._connections + 1] = player.CharacterAdded:Connect(watchCharacter)

        local function observeTextRoot(root, stageName)
            if not root or typeof(root) ~= "Instance" then return end
            local function observeTextObject(object)
                if not object or not (object:IsA("TextLabel") or object:IsA("TextButton")) then return end
                if self._observedTextObjects[object] then return end
                self._observedTextObjects[object] = true
                local previous = tostring(object.Text or "")
                local connection = object:GetPropertyChangedSignal("Text"):Connect(function()
                    if not self._running or not self._enabled then return end
                    local current = tostring(object.Text or "")
                    if current ~= previous and current ~= "" then
                        self:Stage("GameFlow", stageName, {
                            path = safePath(object),
                            before = previous:sub(1, 140),
                            after = current:sub(1, 140),
                        })
                    end
                    previous = current
                end)
                self._connections[#self._connections + 1] = connection
            end

            observeTextObject(root)
            for _, descendant in ipairs(root:GetDescendants()) do
                observeTextObject(descendant)
            end
            self._connections[#self._connections + 1] = root.DescendantAdded:Connect(observeTextObject)
        end

        local function observeGameGui()
            local gui = player:FindFirstChildOfClass("PlayerGui")
            if not gui then return end
            local quests = gui:FindFirstChild("Quests", true)
            local dialogue = gui:FindFirstChild("DialogueGui", true)
            if quests then observeTextRoot(quests, "QUEST_UI_CHANGED") end
            if dialogue then observeTextRoot(dialogue, "DIALOGUE_UI_CHANGED") end

            self._connections[#self._connections + 1] = gui.DescendantAdded:Connect(function(object)
                if object.Name == "Quests" then
                    observeTextRoot(object, "QUEST_UI_CHANGED")
                elseif object.Name == "DialogueGui" then
                    observeTextRoot(object, "DIALOGUE_UI_CHANGED")
                end
            end)
        end

        if player:FindFirstChildOfClass("PlayerGui") then
            observeGameGui()
        else
            self._connections[#self._connections + 1] = player.ChildAdded:Connect(function(child)
                if child:IsA("PlayerGui") then task.defer(observeGameGui) end
            end)
        end

        local function observeQuestStats(folder)
            if not folder then return end
            local function observeValue(value)
                if not value or not value:IsA("ValueBase") then return end
                if value.Name ~= "QuestProgress" and value.Name ~= "QuestMaxProgress" then return end
                self._connections[#self._connections + 1] = value.Changed:Connect(function(newValue)
                    if self._running and self._enabled then
                        self:Stage("GameFlow", "QUEST_STAT_CHANGED", {
                            stat = value.Name,
                            value = tostring(newValue),
                        })
                    end
                end)
            end
            for _, child in ipairs(folder:GetChildren()) do observeValue(child) end
            self._connections[#self._connections + 1] = folder.ChildAdded:Connect(observeValue)
        end

        local playerStats = player:FindFirstChild("PlayerStats")
        if playerStats then
            observeQuestStats(playerStats)
        else
            self._connections[#self._connections + 1] = player.ChildAdded:Connect(function(child)
                if child.Name == "PlayerStats" then observeQuestStats(child) end
            end)
        end
    end

    self._connections[#self._connections + 1] = ProximityPromptService.PromptTriggered:Connect(function(prompt, who)
        if not self._running or not self._enabled or not prompt then return end
        if who and player and who ~= player then return end
        local details = {path = safePath(prompt)}
        pcall(function()
            details.action = prompt.ActionText
            details.object = prompt.ObjectText
            details.hold = prompt.HoldDuration
        end)
        self:Stage("GameFlow", "NPC_PROMPT_TRIGGERED", details)
    end)

    self._connections[#self._connections + 1] = workspace.ChildAdded:Connect(function(child)
        if child.Name == "Dialogues" then
            self:_watchRoot(child)
            self:Scan()
        end
    end)

    self:_write("INFO", "RemoteAudit", self.Build
        .. " initialized with capture OFF; remote map and event observers are created only on explicit opt-in. Global hooks remain disabled.")
end

function RemoteAudit:Destroy()
    self._running = false
    for _, connection in ipairs(self._connections) do
        pcall(function() connection:Disconnect() end)
    end
    self._connections = {}
    self._listeners = {}
    self:_write("INFO", "RemoteAudit", "Stopped and disconnected.")
end

Bundle.RemoteAudit = RemoteAudit

end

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
    startPresence(Modules)
    if startCandyWatch then pcall(startCandyWatch) end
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
do
-- BEGIN Movement.lua; original module body retained.
-- =====================
-- Movement.lua (WHITE HUB V3)
-- Surface projection + native Humanoid movement only.
-- =====================

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local Player = Players.LocalPlayer
local Movement = {}

local _connections = {}
local _movementSequence = 0
local _activeHumanoid = nil

local function disconnectAll()
    for _, connection in ipairs(_connections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(_connections)
end

local function GetCharacterParts()
    local char = Player.Character
    if not char then return nil, nil, nil end
    return char,
        char:FindFirstChild("HumanoidRootPart"),
        char:FindFirstChildWhichIsA("Humanoid")
end

local function cancelMove()
    _movementSequence = _movementSequence + 1
    local humanoid = _activeHumanoid
    local _, root = GetCharacterParts()
    if humanoid and humanoid.Parent and root then
        pcall(function() humanoid:MoveTo(root.Position) end)
    end
    _activeHumanoid = nil
end

function Movement:Init()
    disconnectAll()
    table.insert(_connections, Player.CharacterAdded:Connect(function()
        cancelMove()
        task.wait(1)
        Movement:FixCamera()
    end))
end

-- Noclip is intentionally rejected. Collision remains controlled by YBA.
function Movement:SetNoclip(value)
    if value == true then
        return false, "Noclip is disabled; use normal character movement"
    end
    return true
end

-- Resolve legacy coordinates to a solid walkable surface. No underground targets.
function Movement:GetSurfaceCFrame(cf, clearance)
    if typeof(cf) ~= "CFrame" then
        return nil, "Invalid destination"
    end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = {Player.Character}
    params.IgnoreWater = false
    local origin = Vector3.new(cf.Position.X, math.max(cf.Position.Y + 256, 256), cf.Position.Z)
    local result = Workspace:Raycast(origin, Vector3.new(0, -2048, 0), params)
    if not result or result.Normal.Y < 0.55 or result.Material == Enum.Material.Water then
        return nil, "No safe walkable surface found below destination"
    end
    local position = result.Position + Vector3.new(0, math.max(2.5, tonumber(clearance) or 3.25), 0)
    return CFrame.new(position) * (cf - cf.Position)
end

-- Native Humanoid:MoveTo; the game controls acceleration, collisions and replication.
-- This replaces client-side TweenService/CFrame displacement. duration is ignored
-- for compatibility because WalkSpeed is owned by the game.
function Movement:MoveTo(cf)
    if typeof(cf) ~= "CFrame" then return false, "Invalid MoveTo destination" end
    local char, root, humanoid = GetCharacterParts()
    if not char or not root or not humanoid or humanoid.Health <= 0 then
        return false, "Live Character/Humanoid is unavailable"
    end

    cancelMove()
    local sequence = _movementSequence
    local destination = cf.Position
    local distance = (root.Position - destination).Magnitude
    if distance <= 3 then return true end

    local walkSpeed = math.max(4, tonumber(humanoid.WalkSpeed) or 16)
    local timeout = math.clamp(distance / walkSpeed * 2.5 + 3, 4, 60)
    local deadline = os.clock() + timeout
    _activeHumanoid = humanoid
    local called, moveError = pcall(function() humanoid:MoveTo(destination) end)
    if not called then
        _activeHumanoid = nil
        return false, tostring(moveError)
    end

    while sequence == _movementSequence and Player.Character == char
        and root.Parent == char and humanoid.Health > 0 and os.clock() < deadline do
        if (root.Position - destination).Magnitude <= 3 then
            _activeHumanoid = nil
            return true
        end
        task.wait(0.1)
    end

    if sequence == _movementSequence then
        pcall(function() humanoid:MoveTo(root.Position) end)
        _activeHumanoid = nil
    end
    if Player.Character ~= char or not root.Parent then
        return false, "Character changed during MoveTo"
    end
    if sequence ~= _movementSequence then
        return false, "MoveTo was cancelled"
    end
    return false, "Native Humanoid movement did not reach the destination"
end

-- Compatibility aliases used by older modules; all now use native walking.
function Movement:TweenTo(cf)
    return self:MoveTo(cf)
end

function Movement:MoveToSurface(cf, clearance)
    local surface, reason = self:GetSurfaceCFrame(cf, clearance)
    if not surface then return false, reason end
    return self:MoveTo(surface)
end

function Movement:TweenToSurface(cf, _duration, clearance)
    return self:MoveToSurface(cf, clearance or 3.25)
end

-- Legacy Teleport alias no longer teleports or changes CFrame.
function Movement:Teleport(cf)
    return self:MoveToSurface(cf, 3.25)
end

-- Physics forces are not used to immobilize the character.
function Movement:Freeze()
    return nil
end

function Movement:FreezeAtPosition(cf)
    if typeof(cf) == "CFrame" then
        local moved, reason = self:MoveToSurface(cf, 3.25)
        if not moved then return nil, reason end
    end
    return nil
end

function Movement:Unfreeze(_bodyVelocity)
    return true
end

function Movement:FixCamera()
    pcall(function()
        local camera = Workspace.CurrentCamera
        if not camera then return end
        camera.CameraType = Enum.CameraType.Custom
        local char, root, humanoid = GetCharacterParts()
        if humanoid then camera.CameraSubject = humanoid end
        if root then camera.CFrame = CFrame.new(root.Position + Vector3.new(0, 5, 10), root.Position) end
    end)
end

function Movement:GetCharacter(part)
    local char = Player.Character
    if not char then return nil end
    if not part then return char end
    return char:FindFirstChild(part)
end

function Movement:SetFocusOnPart(part)
    local char = Player.Character
    if not char or not part then return end
    local focus = char:FindFirstChild("FocusCam")
    if not focus then
        focus = Instance.new("ObjectValue")
        focus.Name = "FocusCam"
        focus.Parent = char
    end
    focus.Value = part
end

function Movement:ClearFocus()
    local char = Player.Character
    if not char then return end
    local focus = char:FindFirstChild("FocusCam")
    if focus then focus:Destroy() end
end

function Movement:Destroy()
    cancelMove()
    self:ClearFocus()
    disconnectAll()
end

Bundle.Movement = Movement

end

do
-- BEGIN ServerHop.lua; original module body retained.
-- =====================
-- ServerHop.lua (WHITE HUB V3)
-- Handles server hopping and auto rejoin.
-- =====================

local HttpService      = game:GetService("HttpService")
local TeleportService  = game:GetService("TeleportService")
local CoreGui          = game:GetService("CoreGui")
local Players          = game:GetService("Players")

local Player  = Players.LocalPlayer
local PlaceID = game.PlaceId
local LEGACY_SERVER_HISTORY_FILE = "NotSameServers.json"
local SERVER_HISTORY_FILE = (Player and tonumber(Player.UserId) and tonumber(Player.UserId) > 0)
    and ("NotSameServers_" .. string.format("%.0f", tonumber(Player.UserId)) .. ".json")
    or LEGACY_SERVER_HISTORY_FILE

local ServerHop = {}
local _movement = nil
local _config = nil
local _modules = nil
local _kickConnection = nil
local cleanHopConnections = {}
local cleanHopEpoch = 0
local cleanHopRequested = false
local hopBusy = false
local kickEpoch, rejoinBusy, autoRejoinAttempted = 0, false, false
local seenErrorPrompts = setmetatable({}, {__mode="k"})
local preparedSite, preparedURL, preparedAt = nil, nil, 0
local prepareBusy, prepareEpoch = false, 0

local AllIDs = {}
local foundAnything = ""
local actualHour = os.date("!*t").hour

local fileOk = pcall(function()
    if type(readfile) == "function" then
        local historyFile = SERVER_HISTORY_FILE
        if historyFile ~= LEGACY_SERVER_HISTORY_FILE
            and type(isfile) == "function" and not isfile(historyFile)
            and isfile(LEGACY_SERVER_HISTORY_FILE) then
            historyFile = LEGACY_SERVER_HISTORY_FILE
        end
        AllIDs = HttpService:JSONDecode(readfile(historyFile))
    end
end)
if not fileOk or type(AllIDs) ~= "table" then
    AllIDs = { actualHour }
    pcall(function()
        if type(writefile) == "function" then
            writefile(SERVER_HISTORY_FILE, HttpService:JSONEncode(AllIDs))
        end
    end)
end

local function saveIds()
    pcall(function()
        if type(writefile) == "function" then
            writefile(SERVER_HISTORY_FILE, HttpService:JSONEncode(AllIDs))
        end
    end)
end

-- A server id is recorded before the destination callback runs. If the callback or a
-- guard then refuses the transfer, the server was never visited: forget it again so
-- repeated failed attempts do not exhaust the hourly NotSameServers cache.
local function forgetServer(id)
    local changed=false
    for i=#AllIDs,2,-1 do
        if tostring(AllIDs[i])==id then table.remove(AllIDs,i); changed=true end
    end
    if changed then saveIds() end
end

local function resetHourlyCacheIfNeeded()
    actualHour = os.date("!*t").hour
    if tonumber(AllIDs[1]) ~= tonumber(actualHour) then
        AllIDs = { actualHour }
        pcall(function()
            if type(delfile) == "function" then delfile(SERVER_HISTORY_FILE) end
        end)
        saveIds()
    end
end

local searchOrder, orderRolled = "Asc", false
local function serverListURL()
    -- A cursor is tied to its sort order, so the order is rolled only when a new search
    -- starts (no cursor) and kept while paging; Prepare and TPReturner see the same value.
    if foundAnything == "" and not orderRolled then
        searchOrder = (math.random() < 0.5) and "Asc" or "Desc"
        orderRolled = true
    end
    local url = "https://games.roblox.com/v1/games/" .. PlaceID .. "/servers/Public?sortOrder=" .. searchOrder .. "&limit=100"
    if foundAnything ~= "" then url = url .. "&cursor=" .. foundAnything end
    return url
end

local lastHopFailureReason = nil
local moduleLog -- assigned below; forward-declared so selection helpers can log

-- ===== Destination filters (friends / avoid-list) =====
-- The public server list only exposes id/playing/maxPlayers/ping/playerTokens, so
-- other players' identities (friends, exploiters) cannot be read before joining.
-- Friends are excluded through Player:GetFriendsOnline() (GameId == JobId); known-bad
-- JobIds are kept in a local 24h avoid-list. Both are best-effort and never block a hop
-- when the API is unavailable.
local AVOID_SERVERS_FILE = (SERVER_HISTORY_FILE:gsub("NotSameServers", "AvoidServers"))
local AVOID_TTL = 24 * 3600
local avoidServers, avoidLoaded = {}, false
local friendCache, friendCacheAt, friendWarned = {}, 0, false

local function loadAvoidServers()
    if avoidLoaded then return avoidServers end
    avoidLoaded = true
    pcall(function()
        if type(isfile) == "function" and type(readfile) == "function" and isfile(AVOID_SERVERS_FILE) then
            local data = HttpService:JSONDecode(readfile(AVOID_SERVERS_FILE))
            if type(data) == "table" then
                local now = os.time()
                for id, expiry in pairs(data) do
                    if type(id) == "string" and tonumber(expiry) and tonumber(expiry) > now then
                        avoidServers[id] = tonumber(expiry)
                    end
                end
            end
        end
    end)
    return avoidServers
end

local function saveAvoidServers()
    pcall(function()
        if type(writefile) == "function" then
            writefile(AVOID_SERVERS_FILE, HttpService:JSONEncode(avoidServers))
        end
    end)
end

local function friendServerSet()
    if friendCacheAt > 0 and tick() - friendCacheAt <= 45 then return friendCache end
    local set = {}
    local ok, list = pcall(function() return Player:GetFriendsOnline(200) end)
    if ok and type(list) == "table" then
        for _, friend in ipairs(list) do
            local jobId = type(friend) == "table" and friend.GameId or nil
            if jobId ~= nil and tostring(jobId) ~= "" then set[tostring(jobId)] = true end
        end
        friendCache, friendCacheAt = set, tick()
    elseif not friendWarned then
        friendWarned = true
        if moduleLog then
            moduleLog("WARN", "[ServerHop] GetFriendsOnline unavailable; friend-server filter inactive")
        end
    end
    return set
end

-- Alts on the same device share the executor workspace, so a short-lived claims file
-- lets them avoid picking the same JobId at the same time (and API errors/429 from
-- several clients on one IP are retried with jitter instead of aborting the hop).
-- Pure random selection: no size preference. Extra server-list pages walked per fresh
-- search (0..N, each costs one API request); 0 disables the extra pages.
local MAX_EXTRA_PAGES = 2
local CLAIMS_FILE = "WhiteHubServerClaims.json"
local CLAIM_TTL = 180
local function myClaimId() return tostring(Player and Player.UserId or "0") end

local function readClaims()
    local claims = {}
    pcall(function()
        if type(isfile) == "function" and type(readfile) == "function" and isfile(CLAIMS_FILE) then
            local data = HttpService:JSONDecode(readfile(CLAIMS_FILE))
            if type(data) == "table" then
                local now = os.time()
                for id, c in pairs(data) do
                    if type(id) == "string" and type(c) == "table" and tonumber(c.t) and now - tonumber(c.t) <= CLAIM_TTL then
                        claims[id] = { u = tostring(c.u), t = tonumber(c.t) }
                    end
                end
            end
        end
    end)
    return claims
end

local function writeClaims(claims)
    pcall(function()
        if type(writefile) == "function" then writefile(CLAIMS_FILE, HttpService:JSONEncode(claims)) end
    end)
end

local function claimServer(id)
    if type(writefile) ~= "function" or type(readfile) ~= "function" then return true end
    local me = myClaimId()
    local claims = readClaims()
    if claims[id] and claims[id].u ~= me then return false end
    claims[id] = { u = me, t = os.time() }
    writeClaims(claims)
    task.wait(0.3 + math.random() * 0.2) -- let a simultaneous alt write, then verify who kept it
    local check = readClaims()[id]
    return check ~= nil and check.u == me
end

local function releaseClaim(id)
    pcall(function()
        local claims = readClaims()
        if claims[id] and claims[id].u == myClaimId() then
            claims[id] = nil
            writeClaims(claims)
        end
    end)
end

local function fetchServerPage(url, canContinue)
    local lastErr = "unknown"
    for attempt = 1, 3 do
        local ok, site = pcall(function() return HttpService:JSONDecode(game:HttpGet(url)) end)
        if ok and type(site) == "table" and type(site.data) == "table" then return site end
        if not ok then lastErr = tostring(site)
        elseif type(site) == "table" and site.errors then lastErr = "server list API returned errors (rate limit?)"
        else lastErr = "unexpected server list response" end
        if moduleLog then
            moduleLog("WARN", "[ServerHop] Server list attempt " .. attempt .. "/3 failed: " .. lastErr)
        end
        if attempt < 3 then
            task.wait(1.5 * attempt + math.random() * 1.5)
            if canContinue and not canContinue() then break end
        end
    end
    error("server list request failed: " .. lastErr, 0)
end

local function TPReturner(canContinue, onDestination)
    if canContinue and not canContinue() then
        lastHopFailureReason = "Owner/feature guard rejected the hop before server search"
        return false
    end
    resetHourlyCacheIfNeeded()

    local freshSearch = (foundAnything == "")
    local url = serverListURL()
    if freshSearch then orderRolled = false end -- next new search rolls a new order
    -- Never duplicate an in-flight API request, but do not expire an AFK
    -- AutoPrestige/Stand Farm hop merely because the prefetched server-list request is slow.
    while prepareBusy do
        if canContinue and not canContinue() then
            lastHopFailureReason = "Owner/feature guard changed while waiting for server-list preparation"
            return false
        end
        task.wait(0.05)
    end
    local Site
    if preparedSite and preparedURL == url and tick() - preparedAt <= 15 then
        Site = preparedSite
        preparedSite, preparedURL = nil, nil
    else
        Site = fetchServerPage(url, canContinue)
    end
    -- HttpGet can yield: a Stop during the request must prevent the teleport.
    if canContinue and not canContinue() then
        lastHopFailureReason = "Owner/feature guard changed during server-list request"
        return false
    end
    if Site.nextPageCursor and Site.nextPageCursor ~= "null" then
        foundAnything = Site.nextPageCursor
    else
        foundAnything = ""
    end

    -- Medium/large servers live on later pages (sortOrder=Asc). On a fresh search, walk a
    -- random 0..MAX_EXTRA_PAGES more pages and merge them so those servers can be picked too.
    local servers = {}
    for _, server in ipairs(Site.data or {}) do servers[#servers + 1] = server end
    if freshSearch and MAX_EXTRA_PAGES > 0 then
        local roll = math.random()
        local extra = roll < 0.45 and 0 or (roll < 0.80 and 1 or 2)
        extra = math.min(extra, MAX_EXTRA_PAGES)
        for _ = 1, extra do
            if foundAnything == "" then break end
            local okPage, page = pcall(fetchServerPage, serverListURL(), canContinue)
            if not okPage then break end -- keep what page 1 gave; do not abort the hop
            if canContinue and not canContinue() then
                lastHopFailureReason = "Owner/feature guard changed while reading extra server pages"
                return false
            end
            for _, server in ipairs(page.data) do servers[#servers + 1] = server end
            if page.nextPageCursor and page.nextPageCursor ~= "null" then
                foundAnything = page.nextPageCursor
            else
                foundAnything = ""
            end
        end
    end

    local currentJob = tostring(game.JobId)
    local friendJobs = friendServerSet() -- may yield
    if canContinue and not canContinue() then
        lastHopFailureReason = "Owner/feature guard changed during friend-server lookup"
        return false
    end
    local avoid = loadAvoidServers()
    local claims = readClaims()
    local me = myClaimId()
    local now = os.time()
    local visited = {}
    for i = 2, #AllIDs do visited[tostring(AllIDs[i])] = true end

    -- Candidates: any public server with a free slot that is not the current one, not
    -- visited this hour, not a friend's, not on the avoid-list and not claimed by an alt.
    local ranked = {}
    local skipped = { seen = 0, friends = 0, avoid = 0, full = 0, claimed = 0 }
    local listed = {}
    for _, server in ipairs(servers) do
        local id = tostring(server.id)
        local playing, maxPlayers = tonumber(server.playing), tonumber(server.maxPlayers)
        if playing and maxPlayers and id ~= currentJob and not listed[id] then
            listed[id] = true
            if maxPlayers <= playing then
                skipped.full = skipped.full + 1
            elseif visited[id] then
                skipped.seen = skipped.seen + 1
            elseif friendJobs[id] then
                skipped.friends = skipped.friends + 1
            elseif avoid[id] and avoid[id] > now then
                skipped.avoid = skipped.avoid + 1
            elseif claims[id] and claims[id].u ~= me then
                skipped.claimed = skipped.claimed + 1
            else
                ranked[#ranked + 1] = { id = id, playing = playing, maxPlayers = maxPlayers }
            end
        end
    end
    -- Uniform random order over every eligible server (any size, at least one free slot).
    for i = #ranked, 2, -1 do
        local j = math.random(1, i)
        ranked[i], ranked[j] = ranked[j], ranked[i]
    end
    local order = {}
    for _, c in ipairs(ranked) do
        if #order < 20 then order[#order + 1] = c end
    end

    for _, pick in ipairs(order) do
        local id = pick.id
        if canContinue and not canContinue() then
            lastHopFailureReason = "Owner/feature guard changed before destination selection"
            return false
        end
        if claimServer(id) then -- yields briefly; re-check guard afterwards
            if canContinue and not canContinue() then
                lastHopFailureReason = "Owner/feature guard changed during destination claim"
                releaseClaim(id)
                return false
            end
            table.insert(AllIDs, id)
            saveIds()
            lastHopFailureReason = nil
            if onDestination and not onDestination(id) then
                -- Keep the specific reason set by the destination callback, if any.
                lastHopFailureReason = lastHopFailureReason
                    or "Destination callback rejected the server (transfer queue/guard not ready)"
                forgetServer(id)
                releaseClaim(id)
                return false
            end
            if canContinue and not canContinue() then
                lastHopFailureReason = "Owner/feature guard changed before teleport submission"
                forgetServer(id)
                releaseClaim(id)
                return false
            end
            if moduleLog then
                moduleLog("INFO", string.format(
                    "[ServerHop] Selected %s (%d/%d players) of %d candidates; skipped seen=%d friends=%d avoid=%d claimed=%d full=%d",
                    id, pick.playing, pick.maxPlayers, #ranked, skipped.seen, skipped.friends, skipped.avoid, skipped.claimed, skipped.full))
            end
            TeleportService:TeleportToPlaceInstance(PlaceID, id, Player)
            lastHopFailureReason = "Teleport request submitted to " .. id
            return true
        else
            skipped.claimed = skipped.claimed + 1
        end
    end
    lastHopFailureReason = string.format(
        "No eligible server on this page (skipped: already-visited=%d, friends=%d, avoid-list=%d, claimed-by-alt=%d, full=%d)",
        skipped.seen, skipped.friends, skipped.avoid, skipped.claimed, skipped.full)
    return false
end

local _runtimeLog = nil
local _rawPrint, _rawWarn = print, warn
function moduleLog(level, ...)
    if _runtimeLog and type(_runtimeLog.Write) == "function" then
        pcall(_runtimeLog.Write, _runtimeLog, level, "ServerHop", ...)
    end
    if level == "WARN" or level == "ERROR" then
        _rawWarn(...)
    else
        _rawPrint(...)
    end
end

-- Fetch one read-only page while Merchant work is already running. A guarded
-- Hop still validates state/destination before teleport; no automatic transfer.
function ServerHop:Prepare()
    -- Both classic and clean hops now prefetch eligible public servers.
    if prepareBusy or hopBusy or (_config and _config:Get("StayInPrivateServer")) then return false end
    resetHourlyCacheIfNeeded()
    local url = serverListURL()
    if preparedSite and preparedURL == url and tick()-preparedAt <= 15 then return true end
    prepareBusy = true
    local epoch = prepareEpoch
    task.spawn(function()
        local ok, site = pcall(function() return HttpService:JSONDecode(game:HttpGet(url)) end)
        if epoch ~= prepareEpoch then return end
        prepareBusy = false
        if ok and type(site) == "table" and type(site.data) == "table" then
            preparedSite, preparedURL, preparedAt = site, url, tick()
            pcall(friendServerSet) -- warm the friend cache while Merchant work is running
        else
            moduleLog("WARN", "[ServerHop] Server list preparation failed; Hop will use its normal request")
        end
    end)
    return true
end

function ServerHop:Init(Modules)
    _runtimeLog = Modules.RuntimeLog
    _movement = Modules.Movement
    _config = Modules.Config
    _modules = Modules
    kickEpoch = kickEpoch + 1
    autoRejoinAttempted = false
    seenErrorPrompts = setmetatable({}, {__mode="k"})
    local epoch = kickEpoch

    if _kickConnection then
        pcall(function() _kickConnection:Disconnect() end)
    end

    local function readyErrorPrompt(child)
        if not child.Parent then return false end
        local grabError = child:FindFirstChild("ErrorMessage", true)
        local text = ""
        if grabError then pcall(function() text=tostring(grabError.Text or "") end) end
        if text == "" or text == "Label" then return false end
        local parent = child
        while parent and parent ~= CoreGui do
            if parent:IsA("GuiObject") and parent.Visible == false
                or parent:IsA("ScreenGui") and parent.Enabled == false then return false end
            parent = parent.Parent
        end
        return parent == CoreGui
    end
    local function observeErrorPrompt(child)
        if child.Name ~= "ErrorPrompt" or seenErrorPrompts[child] or autoRejoinAttempted then return end
        seenErrorPrompts[child] = true
        task.spawn(function()
            local deadline = tick() + 5
            while epoch == kickEpoch and child.Parent and not autoRejoinAttempted and tick() < deadline do
                if readyErrorPrompt(child) then
                    task.wait(1)
                    if epoch ~= kickEpoch or not readyErrorPrompt(child) or autoRejoinAttempted then return end
                    autoRejoinAttempted = true
                    moduleLog("INFO", "[ServerHop][AutoRejoin] Kick/disconnect detected; requesting ONE rejoin")
                    ServerHop:Rejoin()
                    return
                end
                task.wait(0.1)
            end
        end)
    end
    _kickConnection = CoreGui.DescendantAdded:Connect(observeErrorPrompt)
    -- Reload can occur after Roblox has already built the disconnect prompt.
    pcall(function()
        local existing = CoreGui:FindFirstChild("ErrorPrompt", true)
        if existing then observeErrorPrompt(existing) end
    end)
    moduleLog("INFO", "[ServerHop] Auto Rejoin enabled; one attempt per runtime, no automatic retry loop")
end

-- CLEAN HOP (opt-in): choose a DIFFERENT live JobId and request an explicit
-- instance transfer, then clean up only after Roblox confirms InProgress.
-- Fresh Place matchmaking was removed: it can route us back to the same JobId.
-- Unlike relaunching from Play, neither teleport resets the Roblox/Delta VM.
-- Do not destroy running modules until Roblox reports InProgress: a request
-- can fail or be refused, in which case the current Farm must remain usable.
local function disconnectCleanHopListeners()
    for _,connection in ipairs(cleanHopConnections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(cleanHopConnections)
end

local function cleanHopShutdown(epoch)
    if epoch~=cleanHopEpoch then return end
    moduleLog("INFO","[CleanHop] Teleport InProgress; releasing old-runtime connections and GUI")
    local modules=_modules
    if not modules then return end
    -- Leave installed native metamethod hooks alone. Unhooking them or blindly
    -- rehooking on destination can corrupt the Delta environment; the new
    -- Main will reload modules and check the retained hook marker.
    for _,name in ipairs({
        "Farm","HalloweenExchange","CommunityFeatures",
        "AutoPrestigeRuntime","StandFarm","GameCatalog","Settings",
        "UIComponents","UI","Movement"
    }) do
        local m=modules[name]
        if m then
            local method=type(m.Destroy)=="function" and "Destroy"
                or (type(m.Stop)=="function" and "Stop" or nil)
            if method then
                local ok,err=pcall(m[method],m)
                if not ok then
                    moduleLog("WARN","[CleanHop] Cleanup "..name.." failed: "..tostring(err))
                end
            end
        end
    end
    if _G.WhiteHubModules==modules then _G.WhiteHubModules=nil end
    moduleLog("INFO","[CleanHop] Old runtime released; destination loader should reinitialize modules")
end

function ServerHop:CleanHop(canContinue, onDestination)
    if canContinue~=nil and type(canContinue)~="function" then
        return false,"Invalid ServerHop continuation guard"
    end
    if onDestination~=nil and type(onDestination)~="function" then
        return false,"Invalid ServerHop destination callback"
    end
    if hopBusy or cleanHopRequested then return false,"Shared ServerHop is already busy" end
    if _config and _config:Get("StayInPrivateServer") then
        moduleLog("INFO","[CleanHop] StayInPrivateServer ON; clean hop skipped")
        return false,"StayInPrivateServer is enabled"
    end
    if canContinue and not canContinue() then return false,"ServerHop owner guard is inactive" end
    if onDestination==nil and _modules and _modules.AutoPrestigeRuntime and
        type(_modules.AutoPrestigeRuntime.IsBusy)=="function" and
        _modules.AutoPrestigeRuntime:IsBusy() then
        moduleLog("WARN","[CleanHop] AutoPrestige has work pending; unowned hop postponed")
        return false,"Auto Prestige has work pending"
    end

    lastHopFailureReason=nil
    hopBusy=true
    cleanHopRequested=true
    cleanHopEpoch=cleanHopEpoch+1
    local epoch=cleanHopEpoch
    local transitionStarted=false
    local cleanupPerformed=false
    local originJob=tostring(game.JobId)
    local targetJob=nil
    disconnectCleanHopListeners()

    local function fail(reason)
        if epoch~=cleanHopEpoch then return end
        lastHopFailureReason=tostring(reason)
        moduleLog("WARN","[CleanHop] Teleport request failed: "..tostring(reason)..
            "; existing runtime preserved")
        hopBusy=false
        cleanHopRequested=false
        disconnectCleanHopListeners()
    end

    local okSignal,signal=pcall(function()
        return Player.OnTeleport:Connect(function(state)
            if epoch~=cleanHopEpoch then return end
            if state==Enum.TeleportState.Failed then
                if not cleanupPerformed then fail("TeleportState.Failed") end
            elseif state==Enum.TeleportState.Started then
                transitionStarted=true
                moduleLog("INFO","[CleanHop] Teleport Started: source="..originJob..
                    " target="..tostring(targetJob).."; waiting for transfer confirmation")
            elseif state==Enum.TeleportState.InProgress then
                if cleanupPerformed then return end
                transitionStarted=true
                cleanupPerformed=true
                cleanHopShutdown(epoch)
                disconnectCleanHopListeners()
            end
        end)
    end)
    if okSignal and signal then table.insert(cleanHopConnections,signal)
    else
        fail("Cannot monitor OnTeleport; clean transfer refused for safety")
        return false,lastHopFailureReason
    end

    local okFailure,failureSignal=pcall(function()
        return TeleportService.TeleportInitFailed:Connect(function(targetPlayer,result,description)
            if epoch~=cleanHopEpoch or targetPlayer~=Player then return end
            if not cleanupPerformed then
                fail(tostring(result)..": "..tostring(description))
            else
                moduleLog("WARN","[CleanHop] TeleportInitFailed after transfer began; relaunch WHITE HUB if still in old server")
            end
        end)
    end)
    if okFailure and failureSignal then
        table.insert(cleanHopConnections,failureSignal)
    else
        fail("Cannot monitor TeleportInitFailed; clean transfer refused for safety")
        return false,lastHopFailureReason
    end

    local function permitted()
        return epoch==cleanHopEpoch and cleanHopRequested
            and (not canContinue or canContinue())
    end

    local callbackRejected=false
    local function selected(id)
        if not permitted() or tostring(id)==originJob then
            lastHopFailureReason="ServerHop owner guard rejected the selected destination"
            return false
        end
        targetJob=tostring(id)
        if onDestination then
            local callbackOk,callbackAccepted,callbackReason=pcall(onDestination,id)
            if not callbackOk or callbackAccepted==false then
                local detail
                if not callbackOk then detail="callback error: "..tostring(callbackAccepted)
                else detail=tostring(callbackReason or "no reason given") end
                lastHopFailureReason="Destination callback rejected transfer: "..detail
                callbackRejected=true
                moduleLog("WARN","[CleanHop] "..lastHopFailureReason)
                return false
            end
        end
        if not permitted() then
            lastHopFailureReason="ServerHop owner guard changed after destination preparation"
            return false
        end
        moduleLog("INFO","[CleanHop] Selected distinct destination: source="..
            originJob.." target="..targetJob)
        return true
    end

    moduleLog("INFO","[CleanHop] Searching for a different public JobId; source="..originJob)
    local ok,requested=pcall(function()
        if TPReturner(permitted,selected) then return true end
        if not permitted() then return false end
        -- A rejected callback is a state problem, not a server problem; another
        -- server-list page cannot fix it, so do not spend another API request.
        if callbackRejected then return false end
        if foundAnything~="" then
            if TPReturner(permitted,selected) then return true end
        end
        return false
    end)
    if not ok then
        fail("server selection/teleport error: "..tostring(requested))
        return false,lastHopFailureReason
    end
    if not requested then
        local reason=lastHopFailureReason or "No eligible different public JobId found in checked server-list pages"
        fail(reason)
        return false,reason
    end

    moduleLog("INFO","[CleanHop] Instance teleport requested: "..originJob..
        " -> "..tostring(targetJob).."; arrival NOT confirmed yet")
    task.delay(45,function()
        if epoch==cleanHopEpoch and cleanHopRequested and not cleanupPerformed then
            moduleLog("WARN","[CleanHop] Still awaiting teleport after 45s (started="..
                tostring(transitionStarted).."); no second teleport will be issued")
        end
    end)
    return true,"CleanHop transfer submitted"
end

function ServerHop:Hop(canContinue, onDestination)
    -- Mandatory CleanHop: no classic/dirty server-transfer path remains.
    return self:CleanHop(canContinue,onDestination)
end

-- Add a JobId (default: the current server) to the 24h avoid-list so no hop picks it again.
function ServerHop:MarkBad(jobId, reason)
    local id = tostring(jobId or game.JobId)
    if id == "" then return false end
    loadAvoidServers()
    avoidServers[id] = os.time() + AVOID_TTL
    saveAvoidServers()
    moduleLog("INFO", "[ServerHop] Avoid-list: " .. id .. " (" .. tostring(reason or "marked") .. ")")
    return true
end

function ServerHop:Rejoin()
    if rejoinBusy then return false end
    rejoinBusy = true
    moduleLog("INFO", "[ServerHop] Rejoining game...")
    local ok, err = pcall(function()
        TeleportService:Teleport(PlaceID, Player)
    end)
    rejoinBusy = false
    if not ok then moduleLog("WARN", "[ServerHop] Rejoin failed: " .. tostring(err)) end
    return ok
end

function ServerHop:Destroy()
    cleanHopEpoch=cleanHopEpoch+1
    cleanHopRequested=false
    disconnectCleanHopListeners()
    hopBusy=false
    kickEpoch = kickEpoch + 1
    prepareEpoch = prepareEpoch + 1
    prepareBusy, preparedSite, preparedURL = false, nil, nil
    if _kickConnection then
        pcall(function() _kickConnection:Disconnect() end)
        _kickConnection = nil
    end
end

Bundle.ServerHop = ServerHop

end

do
-- BEGIN StandTransfer.lua; original module body retained.
-- DEV ONLY: one-use, non-secret transfer intent. Not an authorization token.
local HttpService = game:GetService("HttpService")
local Transfer = {}
local transferPlayer = game:GetService("Players").LocalPlayer
local transferUserId = transferPlayer and tonumber(transferPlayer.UserId)
local FILE = (transferUserId and transferUserId > 0)
    and ("WHITE_STAND_TRANSFER_" .. string.format("%.0f", transferUserId) .. ".json")
    or "WHITE_STAND_TRANSFER.json"
local MARKER = "WHITE_HUB_STAND_TRANSFER_V1"
local FIELDS = {id=true,created=true,expires=true,place=true,origin=true,destination=true,
    hops=true,maxHops=true,visited=true,mode=true,source=true,consumables=true,targets=true,skins=true,
    pityLimit=true,stand=true,pity=true,metrics=true,restockItem=true}
-- requiems/greenBabies are counters created by StandFarm.newMetrics(); keep this
-- whitelist in sync with that table or every restock transfer is rejected.
local METRICS = {attempts=true,arrows=true,luckyArrows=true,ribs=true,rokas=true,rolls=true,restocks=true,
    elapsed=true,startPity=true,lastStand=true,lastSkin=true,requiems=true,greenBabies=true}

local function integer(n, low, high)
    return type(n)=="number" and n==n and n>=low and n<=high and n%1==0
end
local function name(s, maximum)
    return type(s)=="string" and #s>0 and #s<=maximum and not s:find("%c")
end
local function list(value, maximum)
    if type(value)~="table" then return false end
    local count, seen = 0, {}
    for k,v in pairs(value) do
        count=count+1
        if not integer(k,1,#value) or not name(v,100) or seen[v] then return false end
        seen[v]=true
    end
    return count==#value and count<=maximum
end
local function queueFunction()
    return queue_on_teleport or queueonteleport or (syn and syn.queue_on_teleport)
end
local function marker(value)
    local service=game:GetService("TeleportService")
    if not service or type(service.GetTeleportSetting)~="function" or type(service.SetTeleportSetting)~="function" then return false end
    if value~=nil and not pcall(service.SetTeleportSetting,service,MARKER,value) then return false end
    return pcall(service.GetTeleportSetting,service,MARKER)
end
function Transfer:Init() end
function Transfer:Available()
    local service=game:GetService("TeleportService")
    return type(readfile)=="function" and type(writefile)=="function" and type(queueFunction())=="function"
        and service~=nil and type(service.GetTeleportSetting)=="function" and type(service.SetTeleportSetting)=="function"
end
local function check(value)
    if type(value)~="table" then return false,"record is not a table" end
    for k in pairs(value) do
        if not FIELDS[k] then return false,"unknown field '"..tostring(k).."'" end
    end
    local now=os.time()
    if not name(value.id,36) or #value.id~=36 or not value.id:match("^[%x%-]+$") then
        return false,"invalid id"
    end
    if not integer(value.created,0,now+30) or not integer(value.expires,now+1,now+900)
        or value.expires-value.created>900 then return false,"invalid created/expires" end
    if not integer(value.place,1,1e15) then return false,"invalid place" end
    if not name(value.origin,100) or not name(value.destination,100) or value.origin==value.destination then
        return false,"invalid origin/destination"
    end
    if not integer(value.maxHops,1,5) or not integer(value.hops,1,value.maxHops) then
        return false,"invalid hops/maxHops"
    end
    if not list(value.visited,5) or #value.visited~=value.hops
        or value.visited[#value.visited]~=value.origin then return false,"invalid visited list" end
    for _,job in ipairs(value.visited) do
        if job==value.destination then return false,"destination already visited" end
    end
    if value.mode~="stand" and value.mode~="shiny" then return false,"invalid mode" end
    if value.source~="Mysterious Arrow" and value.source~="Rib Cage of The Saint's Corpse"
        and value.source~="Lucky Arrow" then return false,"invalid source" end
    -- Item being restocked (can be Rokakaka, which is not a roll source). Plain name only.
    if value.restockItem~=nil and not name(value.restockItem,100) then return false,"invalid restockItem" end
    local consumables = value.consumables or {value.source}
    if not list(consumables,3) or #consumables==0 or not table.find(consumables,value.source) then
        return false,"invalid consumables"
    end
    for _,item in ipairs(consumables) do
        if item~="Mysterious Arrow" and item~="Rib Cage of The Saint's Corpse" and item~="Lucky Arrow" then
            return false,"invalid consumable '"..tostring(item).."'"
        end
    end
    if not list(value.targets,25) or not list(value.skins,25) then return false,"invalid targets/skins" end
    if not integer(value.pityLimit,0,10000) or not name(value.stand,100)
        or not integer(value.pity,0,10000) or type(value.metrics)~="table" then
        return false,"invalid pityLimit/stand/pity/metrics"
    end
    for k,v in pairs(value.metrics) do
        if not METRICS[k] then return false,"unknown metric '"..tostring(k).."'" end
        if k=="lastStand" or k=="lastSkin" then
            if type(v)~="string" or #v>100 or v:find("%c") then return false,"invalid metric '"..k.."'" end
        elseif k=="elapsed" then
            if type(v)~="number" or v~=v or v<0 or v>1e9 then return false,"invalid metric 'elapsed'" end
        elseif not integer(v,0,1e9) then return false,"invalid metric '"..tostring(k).."'" end
    end
    for _,k in ipairs({"attempts","arrows","ribs","rokas","rolls","restocks","elapsed"}) do
        if type(value.metrics[k])~="number" then return false,"missing metric '"..k.."'" end
    end
    return true
end
function Transfer:Validate(value)
    local ok,reason=check(value)
    return ok==true,reason
end
function Transfer:Invalidate()
    local markerOk,value=marker("")
    if type(writefile)~="function" or type(readfile)~="function" then return false end
    local ok=pcall(writefile,FILE,"{}")
    local readOk,raw=pcall(readfile,FILE)
    return ok and readOk and raw=="{}" and markerOk and value==""
end
function Transfer:Read()
    if type(readfile)~="function" then return nil end
    local ok,raw=pcall(readfile,FILE)
    if not ok or type(raw)~="string" or #raw>10000 then return nil end
    local decoded,value=pcall(HttpService.JSONDecode,HttpService,raw)
    return decoded and self:Validate(value) and value or nil
end
function Transfer:Issue(record)
    if not self:Available() then
        return false,"readfile/writefile/queue_on_teleport/TeleportSetting API unavailable"
    end
    local valid,why=check(record)
    if not valid then return false,"record rejected: "..tostring(why) end
    local ok,raw=pcall(HttpService.JSONEncode,HttpService,record)
    if not ok or #raw>10000 then return false,"record could not be encoded or exceeds 10000 bytes" end
    if not pcall(writefile,FILE,raw) then return false,"writefile failed for the transfer record" end
    local persisted=self:Read()
    if not persisted or persisted.id~=record.id then
        self:Invalidate(); return false,"transfer record could not be read back after writefile"
    end
    local markerOk,value=marker(record.id)
    if not markerOk or value~=record.id then
        self:Invalidate(); return false,"TeleportService setting marker could not be set/read"
    end
    -- Only our public loader is queued. User strings/skin names are never code.
    local script=([[
local ok,s=pcall(readfile,%q); if not ok then return end
local d,r=pcall(function() return game:GetService('HttpService'):JSONDecode(s) end)
if not d or type(r)~='table' or r.id~=%q or r.destination~=game.JobId or r.place~=game.PlaceId or type(r.expires)~='number' or r.expires<=os.time() then return end
local markerOK,mark=pcall(function() return game:GetService('TeleportService'):GetTeleportSetting('WHITE_HUB_STAND_TRANSFER_V1') end); if not markerOK or mark~=r.id then return end
local source=game:HttpGet('https://raw.githubusercontent.com/WHITEDRAGONx/WHITE-HUB/main/Main.lua')
local freshOk,freshText=pcall(readfile,%q); if not freshOk then return end
local decoded,fresh=pcall(function() return game:GetService('HttpService'):JSONDecode(freshText) end)
if not decoded or type(fresh)~='table' or fresh.id~=%q or fresh.destination~=game.JobId or fresh.place~=game.PlaceId or type(fresh.expires)~='number' or fresh.expires<=os.time() then return end
local stillOK,stillMark=pcall(function() return game:GetService('TeleportService'):GetTeleportSetting('WHITE_HUB_STAND_TRANSFER_V1') end); if not stillOK or stillMark~=fresh.id then return end
loadstring(source)()
]]):format(FILE,record.id,FILE,record.id)
    local queued,result=pcall(queueFunction(),script)
    queued=queued and result~=false
    if not queued then self:Invalidate(); return false,"queue_on_teleport rejected the resume script" end
    return true
end
function Transfer:Claim(place,job)
    local record=self:Read()
    local markerOk,value=marker()
    if not self:Invalidate() then return nil,"Transfer cannot be claimed once" end
    if not record or not markerOk or value~=record.id or record.place~=place or record.destination~=job or record.origin==job then
        return nil,"No valid arrival transfer"
    end
    return record
end
Bundle.StandTransfer = Transfer

end

-- Runtime ownership/state projection. No feature is allowed to acquire another
-- feature's resources merely because a UI toggle is ON.
do
local StateManager={}
local owner
local standConflicts={
    {"FarmEnabled","Item Farm owns collection"},
    {"EventItemsFarmEnabled","Events Items Farm owns collection"},
    {"QuestFarmEnabled","Quest Farm owns movement"},
    {"NPCFarmEnabled","NPC Farm owns movement"},
    {"AutoPrestige","Auto Prestige owns progression"},
}
function StateManager:Init(all) owner=all end
function StateManager:StandConflict()
    local cfg=owner and owner.Config
    if not cfg then return "Runtime configuration unavailable" end
    for _,rule in ipairs(standConflicts) do
        if cfg:Get(rule[1])==true then return rule[2] end
    end
    return nil
end
function StateManager:GetSnapshot()
    local result={standConflict=self:StandConflict(),intent={},features={}}
    local cfg=owner and owner.Config
    for _,rule in ipairs(standConflicts) do result.intent[rule[1]]=cfg and cfg:Get(rule[1])==true or false end
    result.intent.StandFarmEnabled=cfg and cfg:Get("StandFarmEnabled")==true or false
    for _,name in ipairs({"StandFarm","Farm","CombatFarm","AutoPrestigeRuntime","HalloweenExchange"}) do
        local mod=owner and owner[name]
        if mod then
            local method=mod.GetStatus or mod.IsRunning or mod.IsBusy
            if type(method)=="function" then
                local ok,value=pcall(method,mod)
                if ok then result.features[name]=value else result.features[name]="unavailable" end
            end
        end
    end
    if owner and owner.TaskManager then result.tasks=owner.TaskManager:GetStats() end
    return result
end
function StateManager:Destroy() owner=nil end
Bundle.StateManager=StateManager
end

do
local TaskManager={}
local epoch,alive,serial=0,false,0
local records={}
local logger
function TaskManager:Init(all)
    epoch=epoch+1;alive=true;records={};logger=all.RuntimeLog
    taskScope=self:Scope("CoreServices")
end
local function schedule(name,mode,seconds,fn,...)
    if not alive then return nil end
    -- Preserve native coroutine semantics; all known feature workers pass functions.
    if type(fn)=="thread" then
        if mode=="delay" then return rawTask.delay(seconds,fn,...) end
        if mode=="defer" then return rawTask.defer(fn,...) end
        return rawTask.spawn(fn,...)
    end
    if type(fn)~="function" then error("TaskManager expected a function or thread",2) end
    serial=serial+1
    local id,token=serial,epoch
    local args=table.pack(...)
    records[id]={name=name,phase="QUEUED",started=os.clock()}
    local function execute()
        if token~=epoch or not alive then return end
        records[id].phase="RUNNING"
        local ok,err=xpcall(function() fn(table.unpack(args,1,args.n)) end,debug.traceback)
        if token==epoch then
            records[id]=nil
            if not ok and logger then pcall(logger.Write,logger,"ERROR","TaskManager",tostring(name)..": "..tostring(err)) end
        end
    end
    if mode=="delay" then return rawTask.delay(seconds,execute) end
    if mode=="defer" then return rawTask.defer(execute) end
    return rawTask.spawn(execute)
end
function TaskManager:Spawn(name,fn,...) return schedule(name,"spawn",0,fn,...) end
function TaskManager:Delay(name,seconds,fn,...) return schedule(name,"delay",math.max(0,tonumber(seconds) or 0),fn,...) end
function TaskManager:Defer(name,fn,...) return schedule(name,"defer",0,fn,...) end
function TaskManager:Scope(name)
    local token=epoch
    return {
        spawn=function(fn,...) if token==epoch then return self:Spawn(name,fn,...) end end,
        delay=function(seconds,fn,...) if token==epoch then return self:Delay(name,seconds,fn,...) end end,
        defer=function(fn,...) if token==epoch then return self:Defer(name,fn,...) end end,
    }
end
function TaskManager:GetStats()
    local queued,running=0,0
    local byModule={}
    for _,record in pairs(records) do
        if record.phase=="QUEUED" then queued=queued+1 else running=running+1 end
        local name=record.name or "Unknown"
        byModule[name]=(byModule[name] or 0)+1
    end
    return {queued=queued,running=running,total=queued+running,byModule=byModule}
end
function TaskManager:Destroy()
    -- Do not kill in-flight transactions; their module guards/Destroy own cleanup.
    alive=false;epoch=epoch+1;records={};logger=nil
end
Bundle.TaskManager=TaskManager
end

return Bundle
