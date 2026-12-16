-- WHITE HUB V5 PUBLIC BETA — owner-authorized release; Auto Prestige is experimental.
-- =====================
-- Main.lua (WHITE HUB V3 modular)
-- Safe re-execution + fail-fast boot diagnostics.
-- =====================

-- ============================================================
-- TEMPORARY GLOBAL MAINTENANCE KILL SWITCH
-- Keep the repository and all modules intact; prevent new loader boots.
-- Remove this guard to restore the normal loader.
-- ============================================================
do
    warn("[WHITE HUB] Temporarily disabled for maintenance. No modules were loaded.")
    return
end

-- Only the main YBA place is supported. Exit before UI, runtime setup or HTTP.
if game.PlaceId ~= 2809202155 then return end

repeat task.wait(0.25) until game:IsLoaded() and game:GetService("Players").LocalPlayer

local Players     = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local TextService = game:GetService("TextService")

local Player = Players.LocalPlayer
local env = getgenv and getgenv() or _G

-- ============================================================
-- BOOT LOGGER
-- ============================================================
local bootLog = {}
local bootStartedAt = tick()
local fatalShown = false

local function clockText()
    local ok, result = pcall(function()
        return os.date("%H:%M:%S")
    end)
    return ok and result or string.format("%.2f", tick() - bootStartedAt)
end

local RuntimeLog = {
    -- Two bounded rings share the same entry tables:
    --   _all: every entry (routine chatter included) for COPY FULL REPORT and the ALL view.
    --   _key: only entries that matter on screen; routine chatter can never evict them.
    _all = {cap = 4000, items = {}, first = 1, count = 0},
    _key = {cap = 600, items = {}, first = 1, count = 0},
    _listeners = {},
    _nextListenerId = 0,
    _seq = 0,
    _lost = 0,
    _chatter = {},
    _chatterKeys = 0,
    _counts = {INFO = 0, WARN = 0, ERROR = 0, Total = 0, Routine = 0,
        ["AUTO PRESTIGE"] = 0, SALES = 0, ["WHITE SPY"] = 0},
    RuntimeId = "pending",
}

local function joinArgs(...)
    local out = {}
    for i = 1, select("#", ...) do
        out[#out + 1] = tostring(select(i, ...))
    end
    return table.concat(out, " ")
end

-- Ring helpers (O(1) append; items stay in chronological order from `first`).
local function ringPush(ring, entry)
    local evicted = nil
    if ring.count < ring.cap then
        ring.count = ring.count + 1
        ring.items[(ring.first + ring.count - 2) % ring.cap + 1] = entry
    else
        evicted = ring.items[ring.first]
        ring.items[ring.first] = entry
        ring.first = ring.first % ring.cap + 1
    end
    return evicted
end

local function ringList(ring, limit)
    local out = {}
    local total = ring.count
    local startAt = 1
    if limit and limit < total then startAt = total - limit + 1 end
    for index = startAt, total do
        out[#out + 1] = ring.items[(ring.first + index - 2) % ring.cap + 1]
    end
    return out
end

local function ringLast(ring)
    if ring.count == 0 then return nil end
    return ring.items[(ring.first + ring.count - 2) % ring.cap + 1]
end

local function ringClear(ring)
    ring.items = {}
    ring.first = 1
    ring.count = 0
end

local function classifyRuntimeEntry(level, moduleName, message)
    local tags = {}
    local moduleText = tostring(moduleName or "General"):lower()
    local messageText = tostring(message or ""):lower()

    if level == "WARN" then tags[#tags + 1] = "WARN" end
    if level == "ERROR" then tags[#tags + 1] = "ERROR" end

    if moduleText:find("autoprestige", 1, true)
        or messageText:find("auto prestige", 1, true)
        or messageText:find("[autoprestige]", 1, true) then
        tags[#tags + 1] = "AUTO PRESTIGE"
    end

    local saleMessage = messageText:find("sell", 1, true)
        or messageText:find("sold", 1, true)
        or messageText:find("merchant", 1, true)
    if messageText:find("[sellperf]", 1, true)
        or (moduleText == "inventory" and saleMessage)
        or (moduleText == "farm" and saleMessage and messageText:find("sell", 1, true)) then
        tags[#tags + 1] = "SALES"
    end

    local spyCaptureMessage = messageText:find("[white spy] call", 1, true)
        or messageText:find("[white spy] stage", 1, true)
    if moduleText == "remoteaudit"
        or messageText:find("[remoteaudit]", 1, true)
        or spyCaptureMessage then
        tags[#tags + 1] = "WHITE SPY"
    end

    if #tags == 0 then tags[1] = "GENERAL" end
    return tags
end

local function entryHasTag(entry, tag)
    for _, value in ipairs(entry.Categories or {}) do
        if value == tag then return true end
    end
    return false
end

-- Low-value, high-frequency lines. They are still stored (ALL view and COPY FULL REPORT);
-- they are only kept out of the default KEY console view.
local ROUTINE_PATTERNS = {
    "item detected:", "collected:", "[pickupperf]", "[pickupdiag]", "[sellperf]", "[hopdiag]",
    "[latency]", "[pacing]", "[dialoguetiming]", "[localdialogue]", "[inventory][dialogue] step",
    "fast-clicking", "clicking:", "[skill] casting", "still fighting",
    "item_spawns/items folder found", "position:", "waiting 5 seconds",
    "skipping startup movement", "teleporting to safe spot", "character loaded",
    "[xenonlock] locked", "[xenonchain] handoff", "[movementlock]", "[safespot]",
    "confirmed after pickup", "[white spy] call", "[white spy] stage", "[remoteaudit]",
}

-- Never demoted by the repeat detector even when a template repeats quickly.
local KEEP_KEYWORDS = {
    "confirmed", "credited", "prestige", "completed", "accepted", "failed", "blocked",
    "hop", "transfer", "restock", "stopped", "started", "error", "cancel",
}

function RuntimeLog:_isChatter(moduleName, messageLower)
    if self._chatterKeys > 600 then
        self._chatter = {}
        self._chatterKeys = 0
    end
    for _, keyword in ipairs(KEEP_KEYWORDS) do
        if messageLower:find(keyword, 1, true) then return false end
    end
    local template = tostring(moduleName) .. "|" .. (messageLower:sub(1, 120):gsub("%d+", "#"))
    local now = os.clock()
    local record = self._chatter[template]
    if not record or now - record.at > 30 then
        if not record then self._chatterKeys = self._chatterKeys + 1 end
        record = {at = now, n = 0}
        self._chatter[template] = record
    end
    record.n = record.n + 1
    return record.n > 4
end

function RuntimeLog:_isImportant(level, moduleName, message)
    if level == "WARN" or level == "ERROR" then return true end
    local messageLower = tostring(message or ""):lower()
    for _, pattern in ipairs(ROUTINE_PATTERNS) do
        if messageLower:find(pattern, 1, true) then return false end
    end
    if self:_isChatter(moduleName, messageLower) then return false end
    return true
end

local function findKeyGroup(self, groupSeq)
    if not groupSeq then return nil end
    local key = self._key
    for index = 1, key.count do
        local entry = key.items[(key.first + index - 2) % key.cap + 1]
        if entry and entry.Seq == groupSeq then return entry end
    end
    return nil
end

local function missingGroupEntries(entry)
    local total = tonumber(entry and entry.Repeat) or 1
    local inAll = tonumber(entry and entry.InAll) or 0
    return math.max(0, total - inAll)
end

function RuntimeLog:Write(level, moduleName, ...)
    level = tostring(level or "INFO"):upper()
    moduleName = tostring(moduleName or "General")
    local message = joinArgs(...)
    self._seq = self._seq + 1
    local entry = {
        Seq = self._seq,
        Time = clockText(),
        Level = level,
        Module = moduleName,
        Message = message,
        Categories = classifyRuntimeEntry(level, moduleName, message),
    }
    entry.Important = self:_isImportant(level, moduleName, message)

    if level == "WARN" or level == "ERROR" then
        local traceOk, trace = pcall(function()
            if debug and type(debug.traceback) == "function" then
                return debug.traceback("", 3)
            end
            return nil
        end)
        if traceOk and type(trace) == "string" and trace ~= "" then
            entry.Trace = trace:sub(1, 2400)
        end
    end

    local counts = self._counts
    counts.Total = counts.Total + 1
    if counts[level] ~= nil then counts[level] = counts[level] + 1 end
    for _, category in ipairs(entry.Categories) do
        if category ~= level and counts[category] ~= nil then counts[category] = counts[category] + 1 end
    end
    if not entry.Important then counts.Routine = counts.Routine + 1 end

    -- The KEY ring stores one summary per run of identical important messages.
    -- GroupSeq links each individual ALL-ring occurrence back to that summary.
    local groupedSummary = nil
    if entry.Important then
        local last = ringLast(self._key)
        if last and last.Level == level and last.Module == moduleName and last.Message == message then
            groupedSummary = last
            entry.GroupSeq = last.Seq
            last.Repeat = (last.Repeat or 1) + 1
            last.RepeatTime = entry.Time
        else
            entry.GroupSeq = entry.Seq
            entry.Repeat = 1
        end
    end

    local evictedAll = ringPush(self._all, entry)
    if evictedAll then
        local groupSeq = evictedAll.GroupSeq
        local summary = groupSeq and findKeyGroup(self, groupSeq) or nil
        if summary then
            summary.InAll = math.max(0, (tonumber(summary.InAll) or 0) - 1)
        else
            -- The entry has now left every retained buffer.
            self._lost = self._lost + 1
        end
    end

    if entry.Important then
        if groupedSummary then
            groupedSummary.InAll = (tonumber(groupedSummary.InAll) or 0) + 1
        else
            entry.InAll = 1
            local evictedKey = ringPush(self._key, entry)
            if evictedKey then
                -- Some occurrences may already have aged out of ALL while the summary
                -- was protecting them in KEY. Count only those no longer in either ring.
                self._lost = self._lost + missingGroupEntries(evictedKey)
            end
        end
    end

    for id, callback in pairs(self._listeners) do
        local ok = pcall(callback, entry)
        if not ok then
            self._listeners[id] = nil
        end
    end
end

function RuntimeLog:Info(moduleName, ...) self:Write("INFO", moduleName, ...) end
function RuntimeLog:Warn(moduleName, ...) self:Write("WARN", moduleName, ...) end
function RuntimeLog:Error(moduleName, ...) self:Write("ERROR", moduleName, ...) end

-- Retained entries in sequence order. ALL keeps individual occurrences; KEY summaries
-- contribute only the occurrences that have already aged out of ALL.
function RuntimeLog:GetFullEntries()
    local all = ringList(self._all)
    local out = {}
    for _, entry in ipairs(ringList(self._key)) do
        local missing = missingGroupEntries(entry)
        if missing > 0 then
            local summary = {}
            for key, value in pairs(entry) do summary[key] = value end
            summary.Repeat = missing
            summary.RepeatTime = nil -- the exact last missing occurrence is not retained
            summary.InAll = 0
            summary.Summary = true
            out[#out + 1] = summary
        end
    end
    for _, entry in ipairs(all) do out[#out + 1] = entry end
    table.sort(out, function(a, b)
        return (tonumber(a.Seq) or 0) < (tonumber(b.Seq) or 0)
    end)
    return out
end

-- view "KEY" -> default console view; anything else -> ALL. Optional limit = newest N entries.
function RuntimeLog:GetEntryRefs(view, limit)
    if tostring(view or "ALL"):upper() == "KEY" then
        return ringList(self._key, limit)
    end
    return ringList(self._all, limit)
end

-- Legacy-compatible copies. Repeated occurrences that aged out of ALL are represented
-- as summary rows carrying Repeat, rather than being silently discarded.
function RuntimeLog:GetEntries()
    local copy = {}
    for i, entry in ipairs(self:GetFullEntries()) do
        local categories = {}
        for index, category in ipairs(entry.Categories or {}) do
            categories[index] = category
        end
        copy[i] = {
            Seq = entry.Seq,
            GroupSeq = entry.GroupSeq,
            Time = entry.Time,
            Level = entry.Level,
            Module = entry.Module,
            Message = entry.Message,
            Categories = categories,
            Trace = entry.Trace,
            Important = entry.Important,
            Repeat = entry.Repeat,
            RepeatTime = entry.RepeatTime,
            Summary = entry.Summary,
        }
    end
    return copy
end

function RuntimeLog:GetStats()
    local stats = {
        INFO = 0, WARN = 0, ERROR = 0, Total = 0,
        Stored = self._all.count,
        Key = self._key.count,
        Routine = 0,
        Lost = self._lost,
        Written = self._counts.Total, -- cumulative since the last full CLEAR
        ["AUTO PRESTIGE"] = 0,
        SALES = 0,
        ["WHITE SPY"] = 0,
    }
    local function addEntry(entry, occurrences)
        occurrences = math.max(1, tonumber(occurrences) or 1)
        stats.Total = stats.Total + occurrences
        if stats[entry.Level] ~= nil then
            stats[entry.Level] = stats[entry.Level] + occurrences
        end
        if not entry.Important then stats.Routine = stats.Routine + occurrences end
        for _, category in ipairs(entry.Categories or {}) do
            if category ~= entry.Level and stats[category] ~= nil then
                stats[category] = stats[category] + occurrences
            end
        end
    end
    -- ALL contains every occurrence still in the main ring. KEY contributes only
    -- occurrences that have already aged out of ALL but remain protected by summaries.
    local all = self._all
    for index = 1, all.count do
        local entry = all.items[(all.first + index - 2) % all.cap + 1]
        if entry then addEntry(entry, 1) end
    end
    local key = self._key
    for index = 1, key.count do
        local entry = key.items[(key.first + index - 2) % key.cap + 1]
        if entry then
            local missing = missingGroupEntries(entry)
            if missing > 0 then addEntry(entry, missing) end
        end
    end
    return stats
end

function RuntimeLog:GetLastError()
    local best = nil
    local all = self._all
    for index = all.count, 1, -1 do
        local entry = all.items[(all.first + index - 2) % all.cap + 1]
        if entry and (entry.Level == "ERROR" or entry.Level == "WARN") then
            best = entry
            break
        end
    end
    local key = self._key
    for index = key.count, 1, -1 do
        local entry = key.items[(key.first + index - 2) % key.cap + 1]
        if entry and (entry.Level == "ERROR" or entry.Level == "WARN") then
            if not best or entry.Seq > best.Seq then best = entry end
            break
        end
    end
    return best
end

function RuntimeLog:FormatEntry(entry, options)
    options = options or {}
    local prefix = ""
    if options.marker and not entry.Important then prefix = "~ " end
    local line = ("%s[%s] [%s] [%s] %s"):format(
        prefix,
        tostring(entry.Time or "?"),
        tostring(entry.Level or "INFO"),
        tostring(entry.Module or "General"),
        tostring(entry.Message or "")
    )
    if options.showRepeat and (entry.Repeat or 1) > 1 then
        if entry.Summary then
            line = line .. ("  (x%d older occurrence(s) retained by KEY)"):format(entry.Repeat)
        else
            line = line .. ("  (x%d, last %s)"):format(entry.Repeat, tostring(entry.RepeatTime or "?"))
        end
    end
    if entry.Trace and not options.noTrace then
        line = line .. "\n    TRACE: " .. tostring(entry.Trace):gsub("\n", "\n    ")
    end
    return line
end

-- Complete log section for COPY FULL REPORT. Ignores every visual filter. Over maxChars, the oldest
-- routine lines are dropped first and the omission is stated in the text (never silent).
function RuntimeLog:GetLogSection(maxChars)
    maxChars = tonumber(maxChars) or 700000
    local entries = self:GetFullEntries()
    local lines, routineFlags, occurrenceCounts, total = {}, {}, {}, 0
    local retainedOccurrences = 0
    for index, entry in ipairs(entries) do
        local occurrences = math.max(1, tonumber(entry.Repeat) or 1)
        local line = self:FormatEntry(entry, {marker = true, showRepeat = true})
        lines[index] = line
        routineFlags[index] = not entry.Important
        occurrenceCounts[index] = occurrences
        retainedOccurrences = retainedOccurrences + occurrences
        total = total + #line + 1
    end
    local omitted = 0
    if total > maxChars then
        for index = 1, #lines do
            if total <= maxChars then break end
            if routineFlags[index] and lines[index] then
                total = total - #lines[index] - 1
                lines[index] = false
                omitted = omitted + (occurrenceCounts[index] or 1)
            end
        end
        for index = 1, #lines do
            if total <= maxChars then break end
            if lines[index] then
                total = total - #lines[index] - 1
                lines[index] = false
                omitted = omitted + (occurrenceCounts[index] or 1)
            end
        end
    end
    local out = {}
    for _, line in ipairs(lines) do
        if line then out[#out + 1] = line end
    end
    return table.concat(out, "\n"), retainedOccurrences, omitted
end

-- Legacy text export, kept for compatibility. filter: ALL, KEY, WARN, ERROR or a category tag.
function RuntimeLog:GetText(filter)
    local stats = self:GetStats()
    local normalized = tostring(filter or "ALL"):upper()
    local exec = "Unknown"
    pcall(function()
        if type(identifyexecutor) == "function" then
            local a, b = identifyexecutor()
            exec = b ~= nil and (tostring(a) .. " " .. tostring(b)) or tostring(a)
        end
    end)

    local lines = {
        "WHITE HUB V5 - RUNTIME CONSOLE",
        "========================================",
        "Runtime ID: " .. tostring(self.RuntimeId or "unknown"),
        "PlaceId: " .. tostring(game.PlaceId),
        "JobId: " .. tostring(game.JobId),
        "Player: " .. tostring(Player and Player.Name or "unknown"),
        "Executor: " .. tostring(exec),
        ("Written: %d | Retained: %d | INFO: %d | WARN: %d | ERROR: %d"):format(stats.Written, stats.Total, stats.INFO, stats.WARN, stats.ERROR),
        ("Stored: %d | Key: %d | Routine (hidden in KEY view): %d | Lost: %d"):format(
            stats.Stored, stats.Key, stats.Routine, stats.Lost),
        ("Auto Prestige: %d | Sales: %d | WHITE SPY: %d"):format(
            stats["AUTO PRESTIGE"], stats.SALES, stats["WHITE SPY"]
        ),
        "",
        normalized .. " EVENTS",
        "----------------------------------------",
    }

    local count = 0
    for _, entry in ipairs(self:GetFullEntries()) do
        local include = normalized == "ALL"
        if normalized == "KEY" then
            include = entry.Important == true
        elseif normalized == "WARN" or normalized == "ERROR" then
            include = entry.Level == normalized
        elseif normalized ~= "ALL" then
            include = entryHasTag(entry, normalized)
        end
        if include then
            count = count + math.max(1, tonumber(entry.Repeat) or 1)
            lines[#lines + 1] = self:FormatEntry(entry, {marker = true, showRepeat = true})
        end
    end

    if count == 0 then
        lines[#lines + 1] = "No entries recorded for " .. normalized .. "."
    end
    table.insert(lines, 11, "Matching entries: " .. tostring(count))
    return table.concat(lines, "\n")
end

function RuntimeLog:ClearKey()
    -- Remove KEY summaries only. Occurrences not still present in ALL become explicitly lost.
    for _, entry in ipairs(ringList(self._key)) do
        self._lost = self._lost + missingGroupEntries(entry)
    end
    ringClear(self._key)
end

function RuntimeLog:Clear()
    ringClear(self._all)
    ringClear(self._key)
    self._lost = 0
    self._chatter = {}
    self._chatterKeys = 0
    self._counts = {INFO = 0, WARN = 0, ERROR = 0, Total = 0, Routine = 0,
        ["AUTO PRESTIGE"] = 0, SALES = 0, ["WHITE SPY"] = 0}
    self:Write("INFO", "Console", "Runtime log cleared by user.")
end

function RuntimeLog:Subscribe(callback)
    if type(callback) ~= "function" then return nil end
    self._nextListenerId = self._nextListenerId + 1
    local id = self._nextListenerId
    self._listeners[id] = callback

    local disconnected = false
    return {
        Disconnect = function()
            if disconnected then return end
            disconnected = true
            self._listeners[id] = nil
        end
    }
end

local function pushLog(level, tag, msg)
    local line = ("[%s] [%s] [%s] %s"):format(clockText(), tostring(level), tostring(tag), tostring(msg))
    table.insert(bootLog, line)
    RuntimeLog:Write(level, tag, msg)

    if level == "ERROR" or level == "WARN" then
        warn("[WHITE HUB V3] " .. line)
    else
        print("[WHITE HUB V3] " .. line)
    end
end

local function LOG(tag, msg)
    pushLog("INFO", tag, msg)
end

local function ERR(tag, msg)
    pushLog("ERROR", tag, msg)
end

local function tracebackFor(err)
    local message = tostring(err)
    local ok, trace = pcall(function()
        if debug and type(debug.traceback) == "function" then
            return debug.traceback(message, 2)
        end
        return message
    end)
    return ok and tostring(trace) or message
end

local function executorName()
    local ok, name = pcall(function()
        if type(identifyexecutor) == "function" then
            local a, b = identifyexecutor()
            if b ~= nil then
                return tostring(a) .. " " .. tostring(b)
            end
            return tostring(a)
        end
        return "Unknown / identifyexecutor unavailable"
    end)
    return ok and name or "Unknown"
end

-- ============================================================
-- STANDALONE BOOT ERROR UI
-- This intentionally does NOT depend on UI.lua. If UI.lua itself fails,
-- the bootstrap can still explain the error and expose the full log.
-- ============================================================
local function destroyOldBootErrorUI()
    local locations = {}

    local okGui, playerGui = pcall(function()
        return Player:FindFirstChildOfClass("PlayerGui") or Player:WaitForChild("PlayerGui", 2)
    end)
    if okGui and playerGui then table.insert(locations, playerGui) end

    if type(gethui) == "function" then
        local ok, hui = pcall(gethui)
        if ok and hui then table.insert(locations, hui) end
    end

    for _, parent in ipairs(locations) do
        local old = parent:FindFirstChild("WhiteHubBootErrorUI")
        if old then pcall(function() old:Destroy() end) end
    end
end

destroyOldBootErrorUI()

local function copyText(text)
    local candidates = {}
    if type(setclipboard) == "function" then table.insert(candidates, setclipboard) end
    if type(toclipboard) == "function" then table.insert(candidates, toclipboard) end
    if type(setrbxclipboard) == "function" then table.insert(candidates, setrbxclipboard) end

    for _, fn in ipairs(candidates) do
        local ok = pcall(fn, text)
        if ok then return true end
    end

    if type(clipboard) == "table" and type(clipboard.set) == "function" then
        local ok = pcall(function() clipboard.set(text) end)
        if ok then return true end
    end

    return false
end

local function buildDetailedLog(failure)
    local lines = {
        "WHITE HUB V3 - BOOT DIAGNOSTIC",
        "========================================",
        "Runtime ID: " .. tostring(failure.runtimeId or "N/A"),
        "Failed module: " .. tostring(failure.module or "Unknown"),
        "Stage: " .. tostring(failure.stage or "Unknown"),
        "Reason: " .. tostring(failure.reason or "Unknown"),
        "PlaceId: " .. tostring(game.PlaceId),
        "JobId: " .. tostring(game.JobId),
        "Player: " .. tostring(Player and Player.Name or "Unknown"),
        "Executor: " .. executorName(),
        "Elapsed before failure: " .. string.format("%.2fs", tick() - bootStartedAt),
        "",
        "TRACEBACK / DETAILS",
        "----------------------------------------",
        tostring(failure.trace or failure.reason or "No traceback available."),
        "",
        "BOOT LOG",
        "----------------------------------------",
        table.concat(bootLog, "\n"),
    }
    return table.concat(lines, "\n")
end

local function showBootErrorUI(failure)
    local detailedLog = buildDetailedLog(failure)

    local ok, uiErr = pcall(function()
        destroyOldBootErrorUI()

        local parent
        if type(gethui) == "function" then
            local okHui, hui = pcall(gethui)
            if okHui and hui then parent = hui end
        end
        if not parent then
            parent = Player:FindFirstChildOfClass("PlayerGui") or Player:WaitForChild("PlayerGui", 5)
        end
        if not parent then error("Could not resolve a GUI parent for diagnostic UI") end

        local ScreenGui = Instance.new("ScreenGui")
        ScreenGui.Name = "WhiteHubBootErrorUI"
        ScreenGui.ResetOnSpawn = false
        ScreenGui.IgnoreGuiInset = false
        ScreenGui.DisplayOrder = 999999
        ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
        ScreenGui.Parent = parent

        local Shade = Instance.new("Frame")
        Shade.Name = "Shade"
        Shade.Size = UDim2.new(1, 0, 1, 0)
        Shade.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
        -- Keep the diagnostic readable without covering the entire mobile screen.
        Shade.BackgroundTransparency = 0.65
        Shade.BorderSizePixel = 0
        Shade.Parent = ScreenGui

        local Main = Instance.new("Frame")
        Main.Name = "ErrorWindow"
        Main.AnchorPoint = Vector2.new(0.5, 0.5)
        Main.Position = UDim2.new(0.5, 0, 0.5, 0)
        local viewport = (workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize) or Vector2.new(800, 600)
        local compactWidth = math.clamp(viewport.X - 28, 300, 430)
        local compactHeight = math.clamp(viewport.Y - 90, 260, 340)
        Main.Size = UDim2.fromOffset(compactWidth, compactHeight)
        Main.BackgroundColor3 = Color3.fromRGB(16, 16, 22)
        Main.BorderSizePixel = 0
        Main.Parent = Shade
        Instance.new("UICorner", Main).CornerRadius = UDim.new(0, 12)
        local mainStroke = Instance.new("UIStroke", Main)
        mainStroke.Color = Color3.fromRGB(210, 72, 72)
        mainStroke.Thickness = 1.5

        local sizeConstraint = Instance.new("UISizeConstraint", Main)
        sizeConstraint.MinSize = Vector2.new(300, 260)
        sizeConstraint.MaxSize = Vector2.new(430, 340)

        local Top = Instance.new("Frame")
        Top.Size = UDim2.new(1, 0, 0, 40)
        Top.BackgroundColor3 = Color3.fromRGB(34, 20, 24)
        Top.BorderSizePixel = 0
        Top.Parent = Main
        Instance.new("UICorner", Top).CornerRadius = UDim.new(0, 12)

        local topFix = Instance.new("Frame")
        topFix.Size = UDim2.new(1, 0, 0, 12)
        topFix.Position = UDim2.new(0, 0, 1, -12)
        topFix.BackgroundColor3 = Top.BackgroundColor3
        topFix.BorderSizePixel = 0
        topFix.Parent = Top

        local Title = Instance.new("TextLabel")
        Title.Position = UDim2.new(0, 12, 0, 0)
        Title.Size = UDim2.new(1, -58, 1, 0)
        Title.BackgroundTransparency = 1
        Title.Text = "WHITE HUB — BOOT FAILED"
        Title.TextColor3 = Color3.fromRGB(255, 225, 225)
        Title.TextSize = 15
        Title.Font = Enum.Font.GothamBold
        Title.TextXAlignment = Enum.TextXAlignment.Left
        Title.Parent = Top

        local Close = Instance.new("TextButton")
        Close.AnchorPoint = Vector2.new(1, 0.5)
        Close.Position = UDim2.new(1, -8, 0.5, 0)
        Close.Size = UDim2.new(0, 26, 0, 26)
        Close.BackgroundColor3 = Color3.fromRGB(130, 45, 52)
        Close.BorderSizePixel = 0
        Close.Text = "×"
        Close.TextColor3 = Color3.fromRGB(255,255,255)
        Close.TextSize = 18
        Close.Font = Enum.Font.GothamBold
        Close.Parent = Top
        Instance.new("UICorner", Close).CornerRadius = UDim.new(0, 7)

        local Summary = Instance.new("Frame")
        Summary.Position = UDim2.new(0, 10, 0, 48)
        Summary.Size = UDim2.new(1, -20, 0, 78)
        Summary.BackgroundColor3 = Color3.fromRGB(25, 25, 34)
        Summary.BorderSizePixel = 0
        Summary.Parent = Main
        Instance.new("UICorner", Summary).CornerRadius = UDim.new(0, 8)
        local summaryStroke = Instance.new("UIStroke", Summary)
        summaryStroke.Color = Color3.fromRGB(74, 58, 68)

        local ModuleLabel = Instance.new("TextLabel")
        ModuleLabel.Position = UDim2.new(0, 9, 0, 5)
        ModuleLabel.Size = UDim2.new(1, -18, 0, 19)
        ModuleLabel.BackgroundTransparency = 1
        ModuleLabel.Text = "Module: " .. tostring(failure.module or "Unknown")
        ModuleLabel.TextColor3 = Color3.fromRGB(255, 205, 205)
        ModuleLabel.TextSize = 13
        ModuleLabel.Font = Enum.Font.GothamBold
        ModuleLabel.TextXAlignment = Enum.TextXAlignment.Left
        ModuleLabel.Parent = Summary

        local StageLabel = Instance.new("TextLabel")
        StageLabel.Position = UDim2.new(0, 9, 0, 24)
        StageLabel.Size = UDim2.new(1, -18, 0, 17)
        StageLabel.BackgroundTransparency = 1
        StageLabel.Text = "Stage: " .. tostring(failure.stage or "Unknown")
        StageLabel.TextColor3 = Color3.fromRGB(220, 190, 190)
        StageLabel.TextSize = 11
        StageLabel.Font = Enum.Font.Gotham
        StageLabel.TextXAlignment = Enum.TextXAlignment.Left
        StageLabel.Parent = Summary

        local ReasonLabel = Instance.new("TextLabel")
        ReasonLabel.Position = UDim2.new(0, 9, 0, 42)
        ReasonLabel.Size = UDim2.new(1, -18, 0, 31)
        ReasonLabel.BackgroundTransparency = 1
        ReasonLabel.Text = "Reason: " .. tostring(failure.reason or "Unknown")
        ReasonLabel.TextColor3 = Color3.fromRGB(235, 235, 240)
        ReasonLabel.TextSize = 10
        ReasonLabel.Font = Enum.Font.Code
        ReasonLabel.TextWrapped = true
        ReasonLabel.TextXAlignment = Enum.TextXAlignment.Left
        ReasonLabel.TextYAlignment = Enum.TextYAlignment.Top
        ReasonLabel.Parent = Summary

        local LogTitle = Instance.new("TextLabel")
        LogTitle.Position = UDim2.new(0, 12, 0, 132)
        LogTitle.Size = UDim2.new(1, -24, 0, 16)
        LogTitle.BackgroundTransparency = 1
        LogTitle.Text = "Diagnostic log"
        LogTitle.TextColor3 = Color3.fromRGB(190, 190, 205)
        LogTitle.TextSize = 10
        LogTitle.Font = Enum.Font.GothamBold
        LogTitle.TextXAlignment = Enum.TextXAlignment.Left
        LogTitle.Parent = Main

        local LogBox = Instance.new("ScrollingFrame")
        LogBox.Position = UDim2.new(0, 10, 0, 151)
        LogBox.Size = UDim2.new(1, -20, 1, -198)
        LogBox.BackgroundColor3 = Color3.fromRGB(10, 10, 15)
        LogBox.BorderSizePixel = 0
        LogBox.ScrollBarThickness = 4
        LogBox.ScrollBarImageColor3 = Color3.fromRGB(130, 80, 95)
        LogBox.CanvasSize = UDim2.new(0, 0, 0, 0)
        LogBox.Parent = Main
        Instance.new("UICorner", LogBox).CornerRadius = UDim.new(0, 8)

        local LogText = Instance.new("TextLabel")
        LogText.Position = UDim2.new(0, 7, 0, 6)
        LogText.Size = UDim2.new(1, -14, 0, 10)
        LogText.BackgroundTransparency = 1
        LogText.Text = detailedLog
        LogText.TextColor3 = Color3.fromRGB(215, 215, 225)
        LogText.TextSize = 9
        LogText.Font = Enum.Font.Code
        LogText.TextWrapped = true
        LogText.TextXAlignment = Enum.TextXAlignment.Left
        LogText.TextYAlignment = Enum.TextYAlignment.Top
        LogText.Parent = LogBox

        local function resizeLog()
            local width = math.max(240, LogBox.AbsoluteSize.X - 22)
            local bounds = TextService:GetTextSize(detailedLog, LogText.TextSize, LogText.Font, Vector2.new(width, 100000))
            LogText.Size = UDim2.new(1, -14, 0, bounds.Y + 10)
            LogBox.CanvasSize = UDim2.new(0, 0, 0, bounds.Y + 20)
        end
        task.defer(resizeLog)
        LogBox:GetPropertyChangedSignal("AbsoluteSize"):Connect(resizeLog)

        local Copy = Instance.new("TextButton")
        Copy.Position = UDim2.new(0, 10, 1, -39)
        Copy.Size = UDim2.new(0.66, -14, 0, 30)
        Copy.BackgroundColor3 = Color3.fromRGB(115, 72, 190)
        Copy.BorderSizePixel = 0
        Copy.Text = "Copy Log"
        Copy.TextColor3 = Color3.fromRGB(255,255,255)
        Copy.TextSize = 11
        Copy.Font = Enum.Font.GothamBold
        Copy.Parent = Main
        Instance.new("UICorner", Copy).CornerRadius = UDim.new(0, 8)

        local AbortLabel = Instance.new("TextLabel")
        AbortLabel.AnchorPoint = Vector2.new(1, 0)
        AbortLabel.Position = UDim2.new(1, -10, 1, -39)
        AbortLabel.Size = UDim2.new(0.34, -2, 0, 30)
        AbortLabel.BackgroundColor3 = Color3.fromRGB(42, 42, 52)
        AbortLabel.BorderSizePixel = 0
        AbortLabel.Text = "Aborted safely"
        AbortLabel.TextColor3 = Color3.fromRGB(190, 190, 200)
        AbortLabel.TextSize = 9
        AbortLabel.Font = Enum.Font.Gotham
        AbortLabel.Parent = Main
        Instance.new("UICorner", AbortLabel).CornerRadius = UDim.new(0, 8)

        Copy.MouseButton1Click:Connect(function()
            if copyText(detailedLog) then
                local oldText = Copy.Text
                Copy.Text = "Copied!"
                Copy.BackgroundColor3 = Color3.fromRGB(50, 145, 82)
                task.delay(2, function()
                    if Copy and Copy.Parent then
                        Copy.Text = oldText
                        Copy.BackgroundColor3 = Color3.fromRGB(115, 72, 190)
                    end
                end)
            else
                Copy.Text = "No clipboard API"
                Copy.BackgroundColor3 = Color3.fromRGB(120, 72, 72)
                task.delay(3, function()
                    if Copy and Copy.Parent then
                        Copy.Text = "Copy Log"
                        Copy.BackgroundColor3 = Color3.fromRGB(115, 72, 190)
                    end
                end)
            end
        end)

        Close.MouseButton1Click:Connect(function()
            ScreenGui:Destroy()
        end)

        -- Basic dragging so the diagnostic window does not block a fixed area.
        local UIS = game:GetService("UserInputService")
        local dragging, dragStart, startPos = false, nil, nil
        Top.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                dragging = true
                dragStart = input.Position
                startPos = Main.Position
                input.Changed:Connect(function()
                    if input.UserInputState == Enum.UserInputState.End then dragging = false end
                end)
            end
        end)
        UIS.InputChanged:Connect(function(input)
            if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
                local delta = input.Position - dragStart
                Main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
            end
        end)
    end)

    if not ok then
        warn("[WHITE HUB V3][BOOT ERROR UI FAILED] " .. tostring(uiErr))
        warn(detailedLog)
    end
end

-- ============================================================
-- PREVIOUS RUNTIME CLEANUP
-- ============================================================
local runtimeId=HttpService:GenerateGUID(false)
env.__WhiteHubRuntimeId=runtimeId
env.AutoPrestigeEnabled=false
local function destroyRuntimeModules(all)
    if not all then return end
    for _,name in ipairs({"TaskManager","UI","AutoPrestigeRuntime","StandFarm","CombatFarm","Farm",
        "HalloweenExchange","CommunityFeatures","Settings","GameCatalog","UIComponents",
        "ServerHop","Movement","Inventory","Webhook","RemoteAudit","StateManager","Config"}) do
        local module=all[name]
        if module then
            local destroy=module.Destroy or module.Stop
            if type(destroy)=="function" then pcall(destroy,module) end
        end
    end
end
local previous=_G.WhiteHubModules
destroyRuntimeModules(previous)
if env.__WhiteHubRuntimeId~=runtimeId then return end
if _G.WhiteHubModules==previous then _G.WhiteHubModules=nil end
task.wait(0.25)
if env.__WhiteHubRuntimeId~=runtimeId then return end
RuntimeLog.RuntimeId = runtimeId

LOG("BOOT", "Starting runtime " .. runtimeId)
LOG("BOOT", "Main loader build MAIN-20261206-R111-SNAPSHOT-BOOT")

local REPOSITORY_URL = "https://raw.githubusercontent.com/WHITEDRAGONx/WHITE-HUB/"
local BASE_URL = REPOSITORY_URL .. "main/"
local STRICT_BOOT = false
local DEBUG_SHA256 = false
local release, snapshotURL
local Modules = { RuntimeLog = RuntimeLog }

local function cleanupLoadedModules()
    env.AutoPrestigeEnabled=false
    destroyRuntimeModules(Modules)
    if _G.WhiteHubModules==Modules then _G.WhiteHubModules=nil end
end

local function abortBoot(moduleName, stage, reason, trace)
    -- A superseded loader must never display a fatal panel over the newer runtime.
    -- This is expected during rapid re-execution while an earlier download is yielding.
    if env.__WhiteHubRuntimeId ~= runtimeId then
        LOG("BOOT", ("Ignoring stale boot failure from replaced runtime %s (%s / %s): %s")
            :format(tostring(runtimeId), tostring(moduleName), tostring(stage), tostring(reason)))
        return false
    end
    if fatalShown then return false end
    fatalShown = true

    ERR("ABORT", ("%s failed during %s: %s"):format(tostring(moduleName), tostring(stage), tostring(reason)))

    if env.__WhiteHubRuntimeId == runtimeId then
        env.__WhiteHubRuntimeId = nil
    end
    cleanupLoadedModules()

    showBootErrorUI({
        runtimeId = runtimeId,
        module = moduleName,
        stage = stage,
        reason = reason,
        trace = trace or reason,
    })

    return false
end

local function runtimeFatal(moduleName, stage, err)
    if env.__WhiteHubRuntimeId ~= runtimeId then return end
    local trace = tostring(err)
    local reason = trace:match("^[^\n]+") or trace
    abortBoot(moduleName, stage, reason, trace)
end

-- ============================================================
-- MODULE DOWNLOAD / COMPILE / EXECUTE / VALIDATE
-- ============================================================
local CACHE_DIRECTORY = "WhiteHub/cache/"

local releaseFiles = {
    "CoreServices.lua", "Interface.lua", "Inventory.lua", "CombatFarm.lua",
    "StandFarm.lua", "GameFeatures.lua", "AutoPrestigeRuntime.lua", "Farm.lua",
    "AutoPrestige.lua",
}

-- Optional debug integrity check only; normal boot uses immutable snapshot URLs.
local function sha256Pure(message)
    local bit=bit32
    if not bit then return nil end
    local bx,ba,bn,rr,rs,ls=bit.bxor,bit.band,bit.bnot,bit.rrotate,bit.rshift,bit.lshift
    local mod=4294967296
    local K={
        0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
        0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
        0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
        0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
        0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
        0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
        0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
        0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2,
    }
    local H={0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19}
    local function word(n)
        return string.char(ba(rs(n,24),255),ba(rs(n,16),255),ba(rs(n,8),255),ba(n,255))
    end
    local bits=#message*8
    message=message..string.char(128)..string.rep("\0",(55-#message)%64)
        ..word(math.floor(bits/mod))..word(bits%mod)
    local W={}
    for offset=1,#message,64 do
        for j=1,16 do
            local a,b,c,d=string.byte(message,offset+(j-1)*4,offset+(j-1)*4+3)
            W[j]=ls(a,24)+ls(b,16)+ls(c,8)+d
        end
        for j=17,64 do
            local x,y=W[j-15],W[j-2]
            W[j]=(W[j-16]+bx(rr(x,7),rr(x,18),rs(x,3))+W[j-7]+bx(rr(y,17),rr(y,19),rs(y,10)))%mod
        end
        local a,b,c,d,e,f,g,h=table.unpack(H)
        for j=1,64 do
            local t1=(h+bx(rr(e,6),rr(e,11),rr(e,25))+bx(ba(e,f),ba(bn(e),g))+K[j]+W[j])%mod
            local t2=(bx(rr(a,2),rr(a,13),rr(a,22))+bx(ba(a,b),ba(a,c),ba(b,c)))%mod
            a,b,c,d,e,f,g,h=(t1+t2)%mod,a,b,c,(d+t1)%mod,e,f,g
        end
        H[1]=(H[1]+a)%mod;H[2]=(H[2]+b)%mod;H[3]=(H[3]+c)%mod;H[4]=(H[4]+d)%mod
        H[5]=(H[5]+e)%mod;H[6]=(H[6]+f)%mod;H[7]=(H[7]+g)%mod;H[8]=(H[8]+h)%mod
        if offset%16384==1 and offset>1 then
            if env.__WhiteHubRuntimeId~=runtimeId then return nil end
            task.wait()
        end
    end
    local out={}
    for i=1,8 do out[i]=string.format("%08x",H[i]) end
    return table.concat(out)
end
local hashProvider
local hashReady=false
local function sourceHash(source)
    if not hashReady then
        local expected="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        local candidate=type(crypt)=="table" and crypt.hash
        if type(candidate)=="function" then
            local ok,value=pcall(candidate,"abc","sha256")
            if ok and type(value)=="string" and value:lower()==expected then
                hashProvider=function(value) return candidate(value,"sha256"):lower() end
            end
        end
        if not hashProvider then
            local ok,value=pcall(sha256Pure,"abc")
            if ok and value==expected then hashProvider=sha256Pure end
        end
        hashReady=true
    end
    if not hashProvider then return nil end
    local ok,value=pcall(hashProvider,source)
    if not ok or type(value)~="string" then return nil end
    return value
end
local function validHex(value, size)
    return type(value)=="string" and #value==size and value:match("^[0-9a-f]+$")~=nil
end

local function validateManifest(value)
    if type(value)~="table" or value.schema~=1 or not validHex(value.commit,40)
        or value.revision~=value.commit:sub(1,12) or type(value.modules)~="table" then
        return false,"Invalid latest.json schema/commit/revision"
    end
    for _,file in ipairs(releaseFiles) do
        if not validHex(value.modules[file],64) then
            return false,"Missing or invalid revision for "..file
        end
    end
    return true
end

local function verifiedSource(file,source)
    if type(source)~="string" or source=="" then return false,"Empty source" end
    local expected=release and release.modules[file]
    local actual,bodyStart=source:match("^%-%- REVISION: ([0-9a-f]+)\n()")
    if not expected or actual~=expected then
        return false,("%s revision expected=%s received=%s"):format(file,tostring(expected),tostring(actual or "missing"))
    end
    if DEBUG_SHA256 then
        local digest=sourceHash(source:sub(bodyStart))
        if digest~=expected then
            return false,("%s debug SHA-256 expected=%s received=%s"):format(file,expected,tostring(digest))
        end
    end
    return true
end

local function cacheFunctionsAvailable()
    return type(isfile) == "function"
        and type(readfile) == "function"
        and type(writefile) == "function"
end

local function ensureCacheDirectory()
    if not cacheFunctionsAvailable() then return false end
    if type(makefolder) == "function" then
        local function ensureFolder(path)
            local exists = false
            if type(isfolder) == "function" then
                local checkOk, checkResult = pcall(isfolder, path)
                exists = checkOk and checkResult == true
            end
            if not exists then
                pcall(makefolder, path)
            end
        end
        ensureFolder("WhiteHub")
        ensureFolder("WhiteHub/cache")
        if release then ensureFolder("WhiteHub/cache/"..release.commit) end
    end
    return true
end

local function readCachedSource(file)
    if not release or not cacheFunctionsAvailable() then return nil end
    local path = CACHE_DIRECTORY .. file
    local ok, source = pcall(function()
        if not isfile(path) then return nil end
        return readfile(path)
    end)
    if not ok or type(source) ~= "string" or source == "" then return nil end
    local valid=verifiedSource(file,source)
    if not valid then return nil end
    local prefix = source:sub(1, 512):lower()
    if prefix:find("<!doctype html", 1, true) or prefix:find("<html", 1, true) then
        return nil
    end
    return source
end

local function saveValidatedSource(file, source)
    if type(source) ~= "string" or source == "" or not cacheFunctionsAvailable() then return false end
    ensureCacheDirectory()
    local path = CACHE_DIRECTORY .. file
    local ok = pcall(function()
        writefile(path, source)
    end)
    return ok
end

local function fetchSource(file, attempt, base)
    local cacheKey = tostring(runtimeId) .. "-" .. tostring(attempt)
    local url = (base or snapshotURL) .. file .. "?whv3=" .. cacheKey
    LOG("DOWNLOAD", ("Attempt %d/2: fetching %s"):format(attempt, file))

    local response, fetchError, done = nil, nil, false
    task.spawn(function()
        local ok, res = pcall(function()
            return game:HttpGet(url, true)
        end)
        if ok and type(res) == "string" and res ~= "" then
            response = res
        elseif ok then
            fetchError = "HTTP request returned an empty/non-string response"
        else
            fetchError = tostring(res)
        end
        done = true
    end)

    local deadline = tick() + 15
    while not done and tick() < deadline and env.__WhiteHubRuntimeId == runtimeId do
        task.wait(0.1)
    end

    if env.__WhiteHubRuntimeId ~= runtimeId then
        return nil, "Runtime was replaced while downloading the module"
    end
    if not done then
        return nil, "Download timed out after 15 seconds\nURL: " .. url
    end
    if not response then
        return nil, (fetchError or "Download failed") .. "\nURL: " .. url
    end

    local prefix = response:sub(1, 512):lower()
    if prefix:find("<!doctype html", 1, true)
        or prefix:find("<html", 1, true)
        or prefix:find("<head", 1, true)
        or prefix:find("404: not found", 1, true)
        or response:sub(1, 3) == "404" then
        return nil, "Remote file was not found or returned an HTML/404 response\nURL: " .. url
    end

    LOG("DOWNLOAD", ("%s downloaded (%d bytes) on attempt %d/2"):format(file, #response, attempt))
    return response
end

local function fetchManifest()
    local last="Manifest download failed"
    for attempt=1,2 do
        local source,err=fetchSource("latest.json",attempt,BASE_URL)
        if source then
            local ok,value=pcall(function() return HttpService:JSONDecode(source) end)
            if ok then
                local valid,reason=validateManifest(value)
                if valid then return value end
                last=reason
            else last="Invalid latest.json JSON: "..tostring(value) end
        else last=tostring(err) end
        LOG("DOWNLOAD","latest.json: "..last)
        if attempt==1 then task.wait(0.5) end
    end
    return nil,last
end

local manifest,manifestError=fetchManifest()
if not manifest then
    abortBoot("latest.json","RELEASE MANIFEST",manifestError,manifestError)
    return
end
release=manifest
snapshotURL=REPOSITORY_URL..release.commit.."/"
CACHE_DIRECTORY="WhiteHub/cache/"..release.commit.."/"
LOG("BOOT","Release revision "..release.revision.." | snapshot "..release.commit)

local function fetchSourceWithRetry(file, startAttempt)
    local lastError,lastStage="Download failed","DOWNLOAD"
    for attempt=startAttempt or 1,2 do
        if env.__WhiteHubRuntimeId~=runtimeId then
            return nil,{stage="DOWNLOAD",reason="Runtime replaced",trace="Runtime replaced"}
        end
        if attempt>1 then task.wait(0.5) end
        local source,err=fetchSource(file,attempt)
        if source then
            local valid,reason=verifiedSource(file,source)
            if valid then return source,nil,attempt end
            lastStage,lastError="VERSION CHECK",reason
        else
            lastStage,lastError="DOWNLOAD",tostring(err)
        end
        LOG("DOWNLOAD",file..": "..lastError)
    end
    -- Never read an older release's cache.
    if env.__WhiteHubRuntimeId==runtimeId and not startAttempt then
        local cached=readCachedSource(file)
        if cached then
            LOG("DOWNLOAD","Using same-snapshot cached source: "..file)
            return cached,nil,2
        end
    end
    return nil,{stage=lastStage,reason=lastError,trace=lastError}
end

local moduleRequirements = {
    Config     = {"Load", "Get", "Set"},
    StateManager = {"Init", "StandConflict", "GetSnapshot", "Destroy"},
    TaskManager = {"Init", "Spawn", "Delay", "Defer", "Scope", "GetStats", "Destroy"},
    RemoteAudit = {"Init", "Destroy", "Scan", "Fire", "Invoke", "Stage", "GetReport", "GetConsoleText", "GetFlowRecords", "Subscribe"},
    Webhook    = {"Init"},
    Movement   = {"Init"},
    ServerHop  = {"Init"},
    Inventory  = {"Init", "Destroy", "Count", "CountExact", "GetCandyCap", "GetMax", "FindConsumableTool", "EquipTool", "CountSellable", "GetMoney"},
    CombatFarm = {"Init", "DefeatTarget", "StartPlayerTarget", "IsRunning", "RunPucciGreenBabyQuest",
        "DefeatStandFarmTarget", "RunStandFarmDialogue", "ExchangeRequiemArrow", "RunMIHFinal"},
    StandFarm  = {"Init", "Start", "Stop", "Pause", "IsRunning", "GetStatus", "ConfirmManualStorage", "RecoverTransfer", "ResumeSavedSession", "GetResumeSupport", "ResetStatistics"},
    StandTransfer = {"Init", "Issue", "Claim", "Invalidate"},
    GameCatalog = {"Init", "Names", "GetSkins", "GetQuests", "GetStandForSkin", "GetSkinInfo", "CanonicalSkinTargets", "SkinMatches", "IsInfo", "Destroy"},
    UIComponents = {"Init", "Destroy"},
    Settings = {"Init", "SetOption", "GetStatus", "Build", "Destroy"},
    AutoPrestigeRuntime = {"Init", "Start", "Stop", "IsBusy", "Register", "Watch", "GetStatus", "BuildStatus"},
    CommunityFeatures = {"Init", "Build", "ScanEvent", "StartPilot", "StopPilot", "Destroy", "TeleportToPreset", "TeleportToNPC"},
    HalloweenExchange = {"Init", "TurnInCandy", "BuySelectedReward", "GetCandyTotal", "GetCandyCap", "GetPoints", "IsBusy", "Destroy"},
    Farm       = {"Init", "Start", "Restock", "HasSpawn"},
    UI         = {"Init", "Create"},
}

local function validateModule(moduleName, result)
    if type(result) ~= "table" then
        return false, ("Module returned %s instead of a table. It must end with 'return %s' (or its module table)."):format(type(result), moduleName)
    end

    for _, methodName in ipairs(moduleRequirements[moduleName] or {}) do
        if type(result[methodName]) ~= "function" then
            return false, ("Required method '%s:%s()' is missing or is not a function."):format(moduleName, methodName)
        end
    end

    return true
end

local function compileModule(entry, source)
    local valid,reason=verifiedSource(entry.file,source)
    if not valid then return nil,{stage="VERSION CHECK",reason=reason,trace=reason} end

    local compiler = loadstring or load
    if type(compiler) ~= "function" then
        return nil, {
            stage = "COMPILE",
            reason = "Neither loadstring nor load is available in this executor.",
            trace = "The executor cannot compile downloaded Lua source because loadstring/load is unavailable.",
        }
    end

    local func, compileErr = compiler(source, "@" .. entry.file)
    if not func then
        return nil, {
            stage = "COMPILE",
            reason = tostring(compileErr),
            trace = tostring(compileErr),
        }
    end
    LOG("COMPILE", entry.file .. " compiled successfully | revision=" .. release.modules[entry.file])

    return func
end

local function executeModule(entry, func, source)
    local ok, result = xpcall(func, tracebackFor)
    if not ok then
        return nil, {
            stage = "MODULE RUNTIME",
            reason = tostring(result):match("^[^\n]+") or tostring(result),
            trace = tostring(result),
        }
    end

    local valid, validationErr
    if entry.exports then
        if type(result) ~= "table" then
            valid = false
            validationErr = ("Bundle %s returned %s instead of a table."):format(entry.file, type(result))
        else
            valid = true
            for _, exportName in ipairs(entry.exports) do
                local exportedModule = result[exportName]
                if type(exportedModule) ~= "table" then
                    valid = false
                    validationErr = ("Bundle %s is missing module export '%s'."):format(entry.file, exportName)
                    break
                end
                local exportValid, exportError = validateModule(exportName, exportedModule)
                if not exportValid then
                    valid = false
                    validationErr = exportError
                    break
                end
            end
        end
    else
        valid, validationErr = validateModule(entry.key, result)
    end
    if not valid then
        return nil, {
            stage = "VALIDATION",
            reason = validationErr,
            trace = validationErr,
        }
    end

    -- Cache only after revision, compilation, execution and export validation pass.
    saveValidatedSource(entry.file, source)
    LOG("LOAD", entry.key .. " loaded and validated")
    return result
end

local function loadModule(entry,prefetched)
    local source,failure,attempt
    if prefetched then source,failure,attempt=prefetched.source,prefetched.failure,prefetched.attempt
    else source,failure,attempt=fetchSourceWithRetry(entry.file) end
    if not source then return nil,failure end
    local func
    func,failure=compileModule(entry,source)
    if not func and attempt==1 then
        LOG("DOWNLOAD",entry.file.." "..failure.stage..": "..failure.reason.."; retrying")
        source,failure=fetchSourceWithRetry(entry.file,2)
        if not source then return nil,failure end
        func,failure=compileModule(entry,source)
    end
    if not func then return nil,failure end
    -- Do not execute a module twice after partial runtime side effects.
    return executeModule(entry,func,source)
end

local moduleFiles = {
    {
        key = "CoreServices",
        file = "CoreServices.lua",
        exports = {"Config", "RemoteAudit", "Webhook", "Movement", "ServerHop", "StandTransfer", "StateManager", "TaskManager"},
    },
    -- Load Interface immediately after CoreServices so the lightweight Settings
    -- module can apply Low GFX before the remaining feature modules are fetched.
    {
        key = "Interface",
        file = "Interface.lua",
        exports = {"UIComponents", "Settings", "UI"},
    },
    {
        key = "Inventory",
        file = "Inventory.lua",
    },
    {
        key = "CombatFarm",
        file = "CombatFarm.lua",
    },
    {
        key = "StandFarm",
        file = "StandFarm.lua",
    },
    {
        key = "GameFeatures",
        file = "GameFeatures.lua",
        exports = {"GameCatalog", "CommunityFeatures", "HalloweenExchange"},
    },
    { key = "AutoPrestigeRuntime", file = "AutoPrestigeRuntime.lua",
    },
    {
        key = "Farm",
        file = "Farm.lua",
    },
}

local earlySettingsInitialized = false
local prefetch={}
local function beginPrefetch()
    local nextIndex=3
    for worker=1,3 do
        task.spawn(function()
            while env.__WhiteHubRuntimeId==runtimeId do
                local i=nextIndex;nextIndex=nextIndex+1
                local entry=moduleFiles[i]
                if not entry then break end
                local ok,source,failure,attempt=pcall(fetchSourceWithRetry,entry.file)
                prefetch[i]={source=ok and source or nil,failure=ok and failure or {stage="DOWNLOAD",reason=tostring(source),trace=tostring(source)},attempt=attempt}
            end
        end)
    end
end
for index, entry in ipairs(moduleFiles) do
    if index>2 then
        while not prefetch[index] and env.__WhiteHubRuntimeId==runtimeId do task.wait(0.05) end
        if env.__WhiteHubRuntimeId~=runtimeId then return end
    end
    local mod, failure = loadModule(entry,prefetch[index])
    if not mod then
        -- Required exports are interdependent: skipping them would create unsafe partial state.
        abortBoot(entry.key, failure.stage, failure.reason, failure.trace)
        return
    end
    if entry.exports then
        for _, exportName in ipairs(entry.exports) do
            Modules[exportName] = mod[exportName]
        end
    else
        Modules[entry.key] = mod
    end

    if entry.key=="CoreServices" then
        local okTask,taskError=xpcall(function() Modules.TaskManager:Init(Modules) end,tracebackFor)
        if not okTask then abortBoot("TaskManager","EARLY INIT",tostring(taskError),tostring(taskError));return end
    end

    if entry.key == "Interface" then
        local okConfig, configResult = xpcall(function()
            Modules.Config:Load()
        end, tracebackFor)
        if not okConfig then
            abortBoot("Config", "CONFIG LOAD", tostring(configResult):match("^[^\n]+") or tostring(configResult), tostring(configResult))
            return
        end
        LOG("CONFIG", "Config loaded")

        local okSettings, settingsResult = xpcall(function()
            Modules.Settings:Init(Modules)
        end, tracebackFor)
        if not okSettings then
            abortBoot("Settings", "EARLY INIT", tostring(settingsResult):match("^[^\n]+") or tostring(settingsResult), tostring(settingsResult))
            return
        end
        earlySettingsInitialized = true
        LOG("INIT", "Settings initialized first (Low GFX priority)")
        beginPrefetch()
    end
end

if not earlySettingsInitialized then
    abortBoot("Settings", "EARLY INIT", "Settings module was not initialized before feature modules.", "Interface export missing.")
    return
end

-- Optional worker: compile and verify it independently; a failure does not stop UI.
local autoPrestigeFunc,autoPrestigeUnavailable
do
    local entry={file="AutoPrestige.lua",key="AutoPrestige"}
    local source,failure,attempt=fetchSourceWithRetry(entry.file)
    if source then
        autoPrestigeFunc,failure=compileModule(entry,source)
        if not autoPrestigeFunc and attempt==1 then
            source,failure=fetchSourceWithRetry(entry.file,2)
            if source then autoPrestigeFunc,failure=compileModule(entry,source) end
        end
    end
    if autoPrestigeFunc then saveValidatedSource(entry.file,source)
    else autoPrestigeUnavailable=failure and failure.reason or "Worker unavailable" end
    if autoPrestigeUnavailable then
        if STRICT_BOOT then abortBoot("AutoPrestige","OPTIONAL WORKER",autoPrestigeUnavailable,autoPrestigeUnavailable);return end
        Modules.AutoPrestigeUnavailable=autoPrestigeUnavailable
        Modules.Config:Set("AutoPrestige",false)
        ERR("AutoPrestige","Optional worker unavailable: "..autoPrestigeUnavailable)
    end
end

-- ============================================================
-- CONFIG + INIT
-- ============================================================
local initOrder = {"StateManager", "RemoteAudit", "Webhook", "Movement", "ServerHop", "Inventory", "CombatFarm", "StandTransfer", "StandFarm", "Farm", "AutoPrestigeRuntime", "GameCatalog", "UIComponents", "CommunityFeatures", "HalloweenExchange", "UI"}
for _, name in ipairs(initOrder) do
    local module = Modules[name]
    local ok, initResult = xpcall(function()
        module:Init(Modules)
    end, tracebackFor)

    if not ok then
        abortBoot(name, "INIT", tostring(initResult):match("^[^\n]+") or tostring(initResult), tostring(initResult))
        return
    end
    LOG("INIT", name .. " initialized")
end

_G.WhiteHubModules = Modules

-- ============================================================
-- UI CREATE
-- ============================================================
local okUI, uiResult = xpcall(function()
    Modules.UI:Create()
end, tracebackFor)
if not okUI then
    abortBoot("UI", "CREATE", tostring(uiResult):match("^[^\n]+") or tostring(uiResult), tostring(uiResult))
    return
end
LOG("UI", "Main UI created")

-- ============================================================
-- LONG-RUNNING WORKERS
-- ============================================================
-- Item farm controller remains alive and pauses itself for Auto Prestige.
Modules.TaskManager:Spawn("Farm.Worker",function()
    local ok, result = xpcall(function()
        Modules.Farm:Start()
    end, tracebackFor)

    if not ok and env.__WhiteHubRuntimeId == runtimeId then
        runtimeFatal("Farm", "START / RUNTIME", result)
    end
end)

-- Auto Prestige remains a standalone worker, but its source was already fetched
-- and compiled above. Runtime errors are promoted to the same diagnostic UI.
env.AutoPrestigeEnabled = autoPrestigeFunc~=nil and Modules.Config:Get("AutoPrestige") == true
if not autoPrestigeFunc then
    Modules.AutoPrestigeUnavailable=autoPrestigeUnavailable or "Worker unavailable"
    Modules.Config:Set("AutoPrestige",false)
else
Modules.TaskManager:Spawn("AutoPrestige.Worker",function()
    local ok, result = xpcall(autoPrestigeFunc, tracebackFor)
    if not ok and env.__WhiteHubRuntimeId == runtimeId then
        -- A crash in an optional worker should not cover a healthy UI unless strict mode was requested.
        if STRICT_BOOT then runtimeFatal("AutoPrestige","WORKER RUNTIME",result);return end
        env.AutoPrestigeEnabled=false
        Modules.AutoPrestigeUnavailable="Worker failed; see runtime log"
        pcall(function() Modules.AutoPrestigeRuntime:Stop("Worker failed") end)
        pcall(function() Modules.Config:Set("AutoPrestige",false) end)
        ERR("AutoPrestige","Optional worker stopped: "..tostring(result))
    end
end)
end

LOG("BOOT", "WHITE HUB V5 PUBLIC BETA running. All critical modules passed boot validation.")
-- Preserve an owned restock transfer first; otherwise honor the saved Stand Farm switch.
local recoveredOwnedTransfer = Modules.StandFarm:RecoverTransfer()
if not recoveredOwnedTransfer then
    Modules.StandFarm:ResumeSavedSession()
end
