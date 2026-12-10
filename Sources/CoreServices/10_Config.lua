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
    DioHeavenFarmEnabled = false,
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
        or data.DioHeavenFarmEnabled == true then
        data.EventItemsFarmEnabled = false
    end
    if type(data.HalloweenRewardCategory) ~= "string" then data.HalloweenRewardCategory = Defaults.HalloweenRewardCategory end
    if type(data.HalloweenRewardTarget) ~= "string" then data.HalloweenRewardTarget = "" end
    if type(data.AutoSkills) ~= "table" then data.AutoSkills = {} end
    if type(data.SellItems) ~= "table" then data.SellItems = {} end
    if type(data.StandFarmAutoRequiem) ~= "boolean" then data.StandFarmAutoRequiem = false end
    if type(data.StandFarmAutoMIH) ~= "boolean" then data.StandFarmAutoMIH = false end
    if type(data.DioHeavenFarmEnabled) ~= "boolean" then data.DioHeavenFarmEnabled = false end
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

