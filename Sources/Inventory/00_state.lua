-- Shared task facade; bind after dependency initialization, never override global task.
local rawTask=task
local taskScope=nil
local task=setmetatable({
    spawn=function(fn,...) if taskScope then return taskScope.spawn(fn,...) end;return rawTask.spawn(fn,...) end,
    delay=function(seconds,fn,...) if taskScope then return taskScope.delay(seconds,fn,...) end;return rawTask.delay(seconds,fn,...) end,
    defer=function(fn,...) if taskScope then return taskScope.defer(fn,...) end;return rawTask.defer(fn,...) end,
},{__index=rawTask})
-- WH-RUNTIME-20261206-INVENTORY-R2
-- WH-RUNTIME-20261206-INVENTORY-R1
-- =====================
-- Inventory.lua
-- SALE-20261201-R7-SHARED-TOOL-EQUIP-AUTOMIH-DIARY-PROTECTION
-- BUILD: ZERO-DELAY-2026.09.14-R1
-- Handles item counting, selling, buying, and keep-item logic.
-- Updated for YBA's new dialogue system (v1.7974+).
-- ZERO-DELAY build: proven Merchant FINAL path (~0.70s) with safe restoration and fallbacks.
-- =====================

local Players             = game:GetService("Players")
local VirtualInputManager = game:GetService("VirtualInputManager")
local MarketplaceService  = game:GetService("MarketplaceService")
local ReplicatedStorage   = game:GetService("ReplicatedStorage")

local Player    = Players.LocalPlayer
local Inventory = {}

local _config   = nil
local _movement = nil

-- =====================
-- CONSTANTS
-- =====================
local LUCKY_STOP  = 9
local MONEY_STOP  = 1000000
local GAMEPASS_2X = 14597778
local _has2x      = false
local _capsDoubled = false
local inventoryEpoch=0
local inventoryCache=nil
local inventoryConnections={}
local bindInventoryIndex,clearInventoryIndex
local _capacityVerified = false
local CANDY_BASE_CAP = 45
local CANDY_NAMES = {["Yellow Candy"]=true,["Blue Candy"]=true,["Green Candy"]=true,["Red Candy"]=true}

-- Maximum item counts per item type (doubled if player owns 2x gamepass)
local MaxItemAmounts = {
    ["Gold Coin"]                      = 45,
    ["Rokakaka"]                       = 25,
    ["Pure Rokakaka"]                  = 10,
    ["Mysterious Arrow"]               = 25,
    ["Diamond"]                        = 30,
    ["Ancient Scroll"]                 = 10,
    ["Caesar's Headband"]              = 10,
    ["Stone Mask"]                     = 10,
    ["Rib Cage of The Saint's Corpse"] = 20,
    ["Quinton's Glove"]                = 10,
    ["Zeppeli's Hat"]                  = 10,
    ["Lucky Arrow"]                    = 10,
    ["Lucky Stone Mask"]               = 10,
    ["Clackers"]                       = 10,
    ["Steel Ball"]                     = 10,
    ["Dio's Diary"]                    = 10,
}

local _runtimeLog = nil
local _remoteAudit = nil
local standTogglePending = nil
local _rawPrint, _rawWarn = print, warn

local function auditedFire(remote,...)
    if _remoteAudit and type(_remoteAudit.Fire)=="function" then
        return _remoteAudit:Fire("Inventory",remote,...)
    end
    return remote:FireServer(...)
end

local function auditedInvoke(remote,...)
    if _remoteAudit and type(_remoteAudit.Invoke)=="function" then
        return _remoteAudit:Invoke("Inventory",remote,...)
    end
    return remote:InvokeServer(...)
end
local function moduleLog(level, ...)
    if _runtimeLog and type(_runtimeLog.Write) == "function" then
        pcall(_runtimeLog.Write, _runtimeLog, level, "Inventory", ...)
    end
    if level == "WARN" or level == "ERROR" then
        _rawWarn(...)
    else
        _rawPrint(...)
    end
end

-- =====================
-- INIT
-- =====================
function Inventory:Init(Modules)
    if Modules.TaskManager and type(Modules.TaskManager.Scope)=="function" then taskScope=Modules.TaskManager:Scope("Inventory") end
    inventoryEpoch=inventoryEpoch+1
    local epoch=inventoryEpoch
    if bindInventoryIndex then bindInventoryIndex() end
    _runtimeLog = Modules.RuntimeLog
    _remoteAudit = Modules.RemoteAudit
    _config   = Modules.Config
    _movement = Modules.Movement
    moduleLog("INFO", "[Inventory] Build SALE-20261201-R5-REDEEMED-ROKAKAKA-STOCK-ALIAS; redeemed Rokakaka counts as normal stock and is preferred; Merchant sellable counts remain exact")

    -- Pass ownership is a network request and can yield indefinitely on some
    -- Roblox sessions. Never let an optional capacity check block Main.lua boot.
    task.spawn(function()
        local ok, owns
        for attempt=1,3 do
            ok, owns = pcall(function()
                return MarketplaceService:UserOwnsGamePassAsync(Player.UserId, GAMEPASS_2X)
            end)
            if ok and type(owns)=="boolean" then break end
            if attempt<3 then task.wait(5) end
        end
        if not ok or type(owns)~="boolean" then
            moduleLog("WARN", "[Inventory] 2x gamepass check failed; candy cap remains unverified: " .. tostring(owns))
            return
        end

        if epoch~=inventoryEpoch then return end
        _has2x = owns == true
        if _has2x and not _capsDoubled then
            for k, v in pairs(MaxItemAmounts) do
                MaxItemAmounts[k] = v * 2
            end
            _capsDoubled = true
            moduleLog("INFO", "[Inventory] 2x gamepass detected — item caps doubled.")
        elseif not _has2x then
            moduleLog("INFO", "[Inventory] 2x gamepass not owned; default item caps retained.")
        end
        _capacityVerified = true
    end)

    moduleLog("INFO", "[Inventory] Initialized; 2x gamepass verification running asynchronously.")
end

-- =====================
