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
    if true then return false, "Server list HTTP prefetch is disabled during safety maintenance" end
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
    if true then return false, "Automatic ServerHop/AutoRejoin is disabled during safety maintenance; use the Roblox server menu" end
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
    if true then return false, "Queued clean-hop runtime transfer is disabled; use Roblox server selection manually" end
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
    if true then return false, "Script-driven server hopping is disabled; use Roblox server selection manually" end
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
    if true then return false, "Automatic rejoin is disabled; rejoin through Roblox manually" end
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

