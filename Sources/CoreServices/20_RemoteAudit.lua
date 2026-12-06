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

