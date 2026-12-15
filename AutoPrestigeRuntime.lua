-- REVISION: ff28a453bb4a0c781fa33e39156d59191bde94b0ebed66334ff9596f003cfe59
-- Shared task facade; bind after dependency initialization, never override global task.
local rawTask=task
local taskScope=nil
local task=setmetatable({
    spawn=function(fn,...) if taskScope then return taskScope.spawn(fn,...) end;return rawTask.spawn(fn,...) end,
    delay=function(seconds,fn,...) if taskScope then return taskScope.delay(seconds,fn,...) end;return rawTask.delay(seconds,fn,...) end,
    defer=function(fn,...) if taskScope then return taskScope.defer(fn,...) end;return rawTask.defer(fn,...) end,
},{__index=rawTask})
-- BEGIN Dialogue
-- AP-STORY-20261201-R20-REDEEMED-CONSUMABLE-ALIASES
-- AP-STORY-20261208-R21-GANG-HANDOFF
-- AP-STORY-20261208-R22-LIVE-GANG-RESUME
-- AP-STORY-20261208-R23-NARRATIVE-RESUME
-- AP-STORY-20261208-R24-CREDITS-RESPAWN
-- AP-STORY-20261208-R26-FUGO-MISTA-POWER
-- AP-STORY-20261208-R27-REQUIEM-WORTHINESS
local Dialogue = (function()
-- Scoped reuse of WHITE HUB's verified Stand dialogue primitives; Merchant untouched.
local Driver={}
local player=game:GetService("Players").LocalPlayer
local VirtualInputManager=game:GetService("VirtualInputManager")
local ReplicatedStorage=game:GetService("ReplicatedStorage")
local hiddenDialogues,selectedCallbacks={},{}
local callbackInFlight=0
local cleanupDialogue,currentContext
local function active(ctx) return currentContext==ctx and ctx:Active() end
local function visible(object, gui)
    if not object or not object:IsDescendantOf(gui) then return false end
    local node = object
    while node do
        if node:IsA("GuiObject") and not node.Visible then return false end
        if node:IsA("ScreenGui") and not node.Enabled
            and hiddenDialogues[node] == nil then return false end
        if node == gui then return true end
        node = node.Parent
    end
    return false
end

local function dialogueGui()
    local gui = player and player:FindFirstChild("PlayerGui")
    return gui and gui:FindFirstChild("DialogueGui")
end

local function resolveButton(object, gui)
    if not object then return nil end
    local button = object:IsA("GuiButton") and object
        or object:FindFirstChildWhichIsA("GuiButton", true)
    if button and visible(button, gui) and button.AbsoluteSize.X > 0
        and button.AbsoluteSize.Y > 0 then return button end
    return nil
end

local function buttonText(object, gui)
    if not object then return "" end
    local parts = {}
    if (object:IsA("TextLabel") or object:IsA("TextButton")) and visible(object, gui) then
        parts[#parts + 1] = tostring(object.Text or "")
    end
    for _, child in ipairs(object:GetDescendants()) do
        if (child:IsA("TextLabel") or child:IsA("TextButton")) and visible(child, gui) then
            parts[#parts + 1] = tostring(child.Text or "")
        end
    end
    local normalized=table.concat(parts, " "):lower():gsub("’","'"):gsub("‘","'")
    return normalized:gsub("%s+", " ")
end

-- Read NPC body text only, not player response options. This is a navigation
-- hint, never a quest-credit predicate. Only recognize forward gang directions.
local GANG_DIRECTION_NAMES={
    [6]={"fugo"},[7]={"mista"},[8]={"narancia"},
    [9]={"abbacchio","abbachio","abacchio"},[10]={"bruno bucciarati","bruno","bucciarati"},
}
local GANG_DIRECTION_VERBS={
    "talk to ","talk with ","speak to ","speak with ","meet ","go see ",
    "go to ","head to ","visit ","find ","go find ","look for ",
}
local function gangDirection(gui,npc,label)
    local index=tonumber(tostring(npc or ""):match("^Storyline #(%d+)$"))
    local postFugo=index==11 and label=="Story Trish after Fugo"
    if not postFugo and (not index or index<5 or index>=10) then return nil,nil end
    local options=gui:FindFirstChild("Options",true)
    local parts={}
    for _,object in ipairs(gui:GetDescendants()) do
        if object:IsA("TextLabel") and visible(object,gui)
            and (not options or not object:IsDescendantOf(options)) then
            local value=tostring(object.Text or "")
            if #value>1 and value~=npc then parts[#parts+1]=value end
        end
    end
    local page=table.concat(parts," "):gsub("%s+"," "):sub(1,1600)
    local normalized=page:lower():gsub("<[^>]->",""):gsub("’","'"):gsub("‘","'")
    local candidate=nil
    for nextIndex=index+1,(postFugo and 12 or 10) do
        for _,name in ipairs(postFugo and {"mista"} or GANG_DIRECTION_NAMES[nextIndex] or {}) do
            local found=false
            for _,verb in ipairs(GANG_DIRECTION_VERBS) do
                local first,last=normalized:find(verb..name,1,true)
                if first then
                    local after=normalized:sub(last+1,last+1)
                    local before=normalized:sub(math.max(1,first-18),first-1)
                    if not after:match("%a") and not before:find("don't ",1,true)
                        and not before:find("do not ",1,true) and not before:find("never ",1,true) then
                        found=true
                    end
                end
            end
            if found then
                if candidate and candidate~=nextIndex then return nil,page end
                candidate=nextIndex
            end
        end
    end
    return candidate and ("Storyline #"..tostring(candidate)) or nil,page
end

local function visibleOptionButtons(options, gui)
    local buttons = {}
    for _, object in ipairs(options and options:GetDescendants() or {}) do
        if object:IsA("GuiButton") and visible(object, gui)
            and object.AbsoluteSize.X > 0 and object.AbsoluteSize.Y > 0 then
            buttons[#buttons + 1] = object
        end
    end
    table.sort(buttons, function(a, b)
        if a.AbsolutePosition.Y == b.AbsolutePosition.Y then
            return a.AbsolutePosition.X < b.AbsolutePosition.X
        end
        return a.AbsolutePosition.Y < b.AbsolutePosition.Y
    end)
    return buttons
end

local function dialogueButton(gui, npc, clicks, mistaTrapHandled)
    local options = gui:FindFirstChild("Options", true)

    -- Mista #7 has a lethal trap: Option1 ("It's four") shoots the player.
    -- The exact transcript has two normal choices before the math question.
    -- On the third choice page (five accepted inputs so far), choose the
    -- second visible option if the UI uses unexpected instance names.
    if npc == "Storyline #7" and options then
        local pageText = buttonText(gui, gui)
        local optionOneText = buttonText(options:FindFirstChild("Option1"), gui)
        local optionTwoText = buttonText(options:FindFirstChild("Option2"), gui)
        local asksTwoPlusTwo = pageText:find("two plus two", 1, true)
            or pageText:find("two and two", 1, true)
            or pageText:find("2 + 2", 1, true)
            or pageText:find("2+2", 1, true)
        local optionOneIsFour = optionOneText:find("four", 1, true) ~= nil
            or optionOneText:find("it's 4", 1, true) ~= nil
            or optionOneText:find("its 4", 1, true) ~= nil
            or optionOneText:match("%f[%w]4%f[%W]") ~= nil
        local optionTwoIsSafe = optionTwoText:find("don't know", 1, true) ~= nil
            or optionTwoText:find("dont know", 1, true) ~= nil
            or optionTwoText:find("do not know", 1, true) ~= nil
            or optionTwoText:find("not sure", 1, true) ~= nil
            or optionTwoText:find("idk", 1, true) ~= nil
        local transcriptQuestionStage = not mistaTrapHandled and clicks == 5

        if asksTwoPlusTwo or (optionOneIsFour and optionTwoIsSafe) or transcriptQuestionStage then
            local safe = resolveButton(options:FindFirstChild("Option2"), gui)
            if not safe then
                local visibleButtons = visibleOptionButtons(options, gui)
                if #visibleButtons == 2 then
                    safe = visibleButtons[2]
                end
            end
            if safe then return safe, "MistaSafeOption2" end
            return nil, "unsupported-options"
        end
        if optionOneIsFour then
            return nil, "unsupported-options"
        end
    end

    local first = options and resolveButton(options:FindFirstChild("Option1"), gui)
    if first then return first, "Option1" end
    -- An unsupported visible option page must not be skipped by Continue.
    if options and visible(options, gui) then
        for _, object in ipairs(options:GetDescendants()) do
            if object:IsA("GuiButton") and visible(object, gui) then
                return nil, "unsupported-options"
            end
        end
    end
    local continueButton = gui:FindFirstChild("ClickContinue", true)
    local ready = resolveButton(continueButton, gui)
    if ready then return ready, "ClickContinue" end
    -- The Quest fast path also advances a hidden Continue during text animation.
    -- Accept it only when its own signal already has an actual bound handler.
    if continueButton and continueButton:IsA("GuiButton") and type(getconnections) == "function" then
        local ok, connections = pcall(getconnections, continueButton.MouseButton1Click)
        if ok and type(connections) == "table" then
            for _, connection in pairs(connections) do
                local fire, fn
                pcall(function() fire, fn = connection.Fire, connection.Function end)
                if type(fire) == "function" or type(fn) == "function" then
                    return continueButton, "ClickContinue"
                end
            end
        end
    end
    return nil, "ClickContinue"
end

local function stageSignature(gui, kind)
    if kind == "ClickContinue" then
        -- Animated body text is not a new Continue page; do not wait for its
        -- typewriter to settle before using the already-bound fast callback.
        return kind .. "|" .. tostring(gui:FindFirstChild("ClickContinue", true))
    end
    -- Only the option controls describe a choice page. Scanning the whole GUI
    -- every poll adds work and makes body typewriter updates delay selection.
    local options = gui:FindFirstChild("Options", true)
    local parts = {kind}
    for _, object in ipairs(options and options:GetDescendants() or {}) do
        if (object:IsA("TextLabel") or object:IsA("TextButton")) and visible(object, gui) then
            parts[#parts + 1] = object.Name .. "=" .. tostring(object.Text):sub(1, 200)
        end
    end
    return table.concat(parts, "|")
end

local function clickButton(token, button, gui)
    if not active(token) or not visible(button, gui) then return false end
    -- Rendered input fallback when fast dialogue APIs are unavailable.
    local ok = pcall(function()
        local p, size = button.AbsolutePosition, button.AbsoluteSize
        local x, y = p.X + size.X / 2, p.Y + size.Y / 2
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, true, game, 0)
        -- Always release the input; no yield between press/release.
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, false, game, 0)
    end)
    return ok
end

-- Adapted from the current Quest fast-dialogue path, scoped to the owned
-- consumable GUI. No GC scans, constant patches or Merchant state sharing.
local function indexedUpvalue(reader, fn, index)
    local values = table.pack(pcall(reader, fn, index))
    if not values[1] then return false end
    if values.n >= 3 and type(values[2]) == "string" then
        return true, values[3] -- standard debug API: name, value
    end
    if values.n >= 2 then return true, values[2] end -- executor API: value
    return false
end

local function hideOwnedDialogue(gui)
    if not gui or dialogueGui() ~= gui or not gui:IsA("ScreenGui") then return end
    if hiddenDialogues[gui] == nil then hiddenDialogues[gui] = gui.Enabled end
    pcall(function() gui.Enabled = false end)
end

cleanupDialogue = function(restoreSelection)
    if restoreSelection then
        for fn, record in pairs(selectedCallbacks) do
            if dialogueGui() == record.gui then
                local okAnchor, anchor = indexedUpvalue(record.reader, fn, 2)
                local okValue, value = indexedUpvalue(record.reader, fn, 1)
                if okAnchor and anchor == record.anchor and okValue and value == "Option1" then
                    pcall(record.setter, fn, 1, record.original)
                end
            end
        end
    end
    selectedCallbacks = {}
    for gui, enabled in pairs(hiddenDialogues) do
        pcall(function() gui.Enabled = enabled end)
    end
    hiddenDialogues = {}
end

local function selectFastOption(token, button, gui)
    local reader, setter
    if type(getupvalue) == "function" and type(setupvalue) == "function" then
        reader, setter = getupvalue, setupvalue
    elseif debug and type(debug.getupvalue) == "function" and type(debug.setupvalue) == "function" then
        reader, setter = debug.getupvalue, debug.setupvalue
    end
    if type(getconnections) ~= "function" or not reader or not setter then
        return false, "fast-option-unsupported"
    end
    local ok, connections = pcall(getconnections, button.MouseButton1Click)
    if not ok or type(connections) ~= "table" then return false, "no-connections" end
    for _, connection in pairs(connections) do
        local fn
        pcall(function() fn = connection.Function end)
        if type(fn) == "function" then
            local okAnchor, anchor = indexedUpvalue(reader, fn, 2)
            local okValue, value = indexedUpvalue(reader, fn, 1)
            -- Require the proven U[2] option container binding BEFORE writing.
            if okAnchor and typeof(anchor) == "Instance"
                and anchor == button.Parent and anchor.Name == "Option1"
                and okValue and (value == nil or type(value) == "string") then
                if not active(token) or dialogueGui() ~= gui then return false, "Stopped" end
                if not selectedCallbacks[fn] then
                    selectedCallbacks[fn] = {gui = gui, anchor = anchor, reader = reader,
                        setter = setter, original = value}
                end
                local written = pcall(setter, fn, 1, "Option1")
                local verified, selected = indexedUpvalue(reader, fn, 1)
                if written and verified and selected == "Option1" then
                    if not active(token) then cleanupDialogue(true); return false, "Stopped" end
                    hideOwnedDialogue(gui)
                    return true, "fast-option"
                end
            end
        end
    end
    return false, "callback-mismatch"
end

local function dispatchBoundSignal(token, button, gui, kind)
    if callbackInFlight > 0 then return false, "callback-pending" end
    local signal = button.MouseButton1Click
    local call, method
    if type(getconnections) == "function" then
        local ok, connections = pcall(getconnections, signal)
        if ok and type(connections) == "table" then
            for _, connection in pairs(connections) do
                local fire, fn
                pcall(function() fire, fn = connection.Fire, connection.Function end)
                if type(fire) == "function" then
                    call, method = function() connection:Fire() end, "connection-fire"
                elseif type(fn) == "function" then
                    call, method = fn, "bound-callback"
                end
                if call then break end
            end
        end
    end
    if not call and type(firesignal) == "function" then
        call, method = function() firesignal(signal) end, "firesignal"
    end
    if not call then return false, "signal-unsupported" end
    if not active(token) or dialogueGui() ~= gui then return false, "Stopped" end
    -- Keep Continue pages mounted while their own handler runs. Hiding the
    -- ScreenGui before ClickContinue can prevent the dialogue controller from
    -- finishing its transition/close sequence. Option selections keep the
    -- existing hidden fast path.
    if kind ~= "ClickContinue" then hideOwnedDialogue(gui) end
    callbackInFlight = callbackInFlight + 1
    local requestContext=token
    requestContext.calls=requestContext.calls+1
    -- A game handler may yield. Stop must not wait for it, and a second
    -- handler must not overlap while it is still in flight.
    task.spawn(function()
        if active(token) and dialogueGui() == gui then pcall(call) end
        callbackInFlight = callbackInFlight - 1
        requestContext.calls=requestContext.calls-1
    end)
    return true, method
end

local function advanceDialogue(token, button, gui, kind, attempt, renderedReady)
    if not active(token) or dialogueGui() ~= gui then return false, "Stopped" end
    if not visible(button, gui) then
        if kind == "ClickContinue" then return dispatchBoundSignal(token, button, gui, kind) end
        return false, "hidden-option"
    end
    local reason = "continue"
    if kind == "Option1" and attempt == 0 then
        local ok
        ok, reason = selectFastOption(token, button, gui)
        if ok then return true, reason end
    end
    if callbackInFlight > 0 then return false, "callback-pending" end
    -- Quest TEST ALL route: if selection did not advance, dispatch ONLY
    -- this button's actual connected handler, not an unrelated game closure.
    local ok, method = dispatchBoundSignal(token, button, gui, kind)
    if ok then return true, method end
    if not active(token) or method == "callback-pending" then return false, method end
    -- Verified internal handlers need no rendered-page settling delay. Keep
    -- that delay for physical input, which depends on a stable visible button.
    if not renderedReady then return false, "render-wait" end
    cleanupDialogue(true) -- real input requires a rendered ScreenGui
    if clickButton(token, button, gui) then
        return true, "visible-fallback:" .. reason .. ":" .. method
    end
    return false, "input-unavailable:" .. reason .. ":" .. method
end


function Driver:Init() end
function Driver:Restore() cleanupDialogue(true) end
function Driver:Drive(ctx,confirmed,label,reopenOnClose)
    while currentContext and currentContext~=ctx and callbackInFlight>0 and ctx:Active() do
        ctx:Wait(0.05)
    end
    if not ctx:Active() then return false,"cancelled" end
    currentContext=ctx
    local clicks,signature,attempts,lastAt=0,nil,0,0
    local lastStatusAt=os.clock()+30
    local lastUnsupportedLogAt=0
    local ownedGui=nil
    local unsupportedReleasedGui=nil
    local mistaTrapHandled=false
    local dialogueSeen=false
    local confirmedWhileOpenLogged=false
    local closedSince=nil
    local driveStartedAt=os.clock()
    local closeGrace=label=="Requiem Arrow" and 15 or 6
    local openGrace=label=="Requiem Arrow" and 10 or 5

    -- AFK progression has no dialogue deadline or retry ceiling. Wait for the
    -- game to render the dialogue and keep checking the authoritative player
    -- state; retry one visible action at a controlled cadence until confirmed.
    while ctx:Active() do
        local gui=dialogueGui()
        local result=confirmed()
        if result and callbackInFlight==0 and (dialogueSeen or reopenOnClose) and not gui then
            cleanupDialogue(true)
            ctx:Log("INFO",label.." confirmed by game state after "..tostring(clicks).." dialogue input(s); dialogue GUI closed")
            return true
        end

        if reopenOnClose and not result and not gui then
            local pending=ctx.pending
            if dialogueSeen and callbackInFlight==0 and pending and pending.narrativeTarget then
                ctx.gangNarrativeNext=pending.narrativeTarget
                cleanupDialogue(true)
                ctx:Log("INFO","[Narrative] "..tostring(pending.npc).." -> "..pending.narrativeTarget.." (direction only, no quest credit)")
                return false,"gang-narrative-handoff"
            end
            if dialogueSeen then
                closedSince=closedSince or os.clock()
                if os.clock()-closedSince>=closeGrace and callbackInFlight==0 then
                    cleanupDialogue(true)
                    ctx:Log("WARN",label.." dialogue closed before expected quest replication; returning control to the Storyline retry handler")
                    return false,"dialogue-closed-unconfirmed"
                end
            elseif os.clock()-driveStartedAt>=openGrace and callbackInFlight==0 then
                cleanupDialogue(true)
                ctx:Log("WARN",label.." prompt fired but no DialogueGui appeared; returning control to the Storyline retry handler")
                return false,"dialogue-not-opened"
            end
        end

        if gui then
            closedSince=nil
            dialogueSeen=true
            if ctx.pending then ctx.pending.dialogueSeen=true end
            if ownedGui~=gui then
                ownedGui=gui
                signature=nil
                attempts=0
                lastAt=0
            end
        end

        if result and gui and not confirmedWhileOpenLogged then
            confirmedWhileOpenLogged=true
            ctx:Log("INFO",label.." quest state changed while dialogue remained open; finishing the visible dialogue before advancing")
        end

        if gui then
            local button,kind=dialogueButton(gui,ctx.pending and ctx.pending.npc,clicks,mistaTrapHandled)
            if kind=="unsupported-options" then
                -- dispatchBoundSignal hides the owned ScreenGui while handlers run.
                -- If an option page is still unreadable, restore it immediately
                -- so the player is never left with an invisible modal trapping input.
                if hiddenDialogues[gui] ~= nil and unsupportedReleasedGui ~= gui then
                    cleanupDialogue(true)
                    unsupportedReleasedGui=gui
                    ctx:Log("WARN",label.." option layout unreadable; DialogueGui restored for manual choice. Automation will resume after the quest state changes.")
                end
                if os.clock()>=lastUnsupportedLogAt then
                    lastUnsupportedLogAt=os.clock()+30
                    ctx:Log("WARN",label.." dialogue option layout is unsupported; refusing to guess a choice")
                end
            elseif button and callbackInFlight==0 then
                local stage=stageSignature(gui,kind)
                if stage~=signature then
                    signature=stage
                    attempts=0
                    lastAt=0
                end
                if attempts==0 or os.clock()-lastAt>=1.25 then
                    -- Pace retries instead of treating a slow/unresponsive
                    -- dialogue as a terminal failure. The game-state predicate
                    -- above prevents continuing after the step is credited.
                    local pending=ctx.pending
                    if pending then
                        local nextSource,page=gangDirection(gui,pending.npc,label)
                        if nextSource and pending.narrativeTarget~=nextSource then
                            ctx:Log("INFO","[Narrative] "..pending.npc.." direction: "..tostring(page):sub(1,500))
                            pending.narrativeTarget=nextSource
                        end
                    end
                    local ok,method=advanceDialogue(ctx,button,gui,kind,attempts,true)
                    attempts=attempts+1
                    lastAt=os.clock()
                    if ok then
                        clicks=clicks+1
                        unsupportedReleasedGui=nil
                        if kind=="MistaSafeOption2" then
                            mistaTrapHandled=true
                            ctx:Log("INFO",label.." selected safe second answer to the 2+2 question; fatal Option1 was not selected")
                        else
                            ctx:Log("INFO",label.." input "..kind.." via "..tostring(method).."; result pending")
                        end
                    elseif attempts%8==0 then
                        ctx:Log("WARN",label.." dialogue action still unconfirmed; retrying without a timeout")
                    end
                end
            end
        end

        if os.clock()>=lastStatusAt then
            lastStatusAt=os.clock()+30
            local objective, mappedSource = ctx:StoryObjective()
            local currentGui = dialogueGui()
            local guiState = currentGui and (currentGui.Enabled and "enabled" or "disabled") or "closed"
            local nextQuestState="n/a"
            if ctx.pending and ctx.pending.npc=="Storyline #11" then
                nextQuestState=ctx:HasQuestTitle("Defeat Pesci") and "Defeat Pesci visible" or "Defeat Pesci missing"
            end
            ctx:Log("INFO",label.." still waiting for game confirmation; dialogue inputs="..tostring(clicks)
                .."; GUI="..guiState.."; callback="..tostring(callbackInFlight)
                .."; objective="..tostring(objective or "none")
                .."; source="..tostring(mappedSource or "none")
                .."; nextQuest="..nextQuestState)
        end
        ctx:Wait(0.05)
    end

    cleanupDialogue(true)
    return false,"cancelled"
end
-- Diagnostic-only Giorno analyzer. It logs names/paths of likely NPC prompts
-- and dialogue definitions; it does not trigger or interact with any dialogue.
local function analyzeGiorno()
    local findings={}
    local function add(kind,path,detail)
        if #findings>=30 then return end
        findings[#findings+1]=kind.." "..path..(detail and (" ["..detail.."]") or "")
    end
    local roots={}
    local dialogues=workspace:FindFirstChild("Dialogues")
    if dialogues then roots[#roots+1]=dialogues end
    roots[#roots+1]=workspace
    for _,name in ipairs({"Dialogue","NewDialogue"}) do
        local root=ReplicatedStorage:FindFirstChild(name)
        if root then roots[#roots+1]=root end
    end
    local seen={}
    for _,root in ipairs(roots) do
        if not seen[root] then
            seen[root]=true
            for _,obj in ipairs(root:GetDescendants()) do
                local name=tostring(obj.Name or "")
                local objectText=""
                if obj:IsA("ProximityPrompt") then objectText=tostring(obj.ObjectText or "") end
                local haystack=(name.." "..objectText):lower()
                if haystack:find("giorno",1,true) or haystack:find("storyline",1,true) then
                    local path=obj:GetFullName()
                    add(obj.ClassName,path,objectText~="" and ("ObjectText="..objectText) or nil)
                end
            end
            local rootName=tostring(root.Name or "")
            if rootName:lower():find("giorno",1,true) or rootName:lower():find("storyline",1,true) then
                add(root.ClassName,root:GetFullName())
            end
        end
    end
    if #findings==0 then
        return "GiornoAnalyzer: no Giorno/Storyline names found in workspace or ReplicatedStorage"
    end
    return "GiornoAnalyzer: "..table.concat(findings," | ")
end

local promptCache={}
local NPC_DIALOGUE_ALIASES={
    ["William Zeppeli"]={"William Zeppeli","Zeppeli","Zeppelin","Will Anthonio Zeppeli","Anthonio Zeppeli"},
    ["Zeppeli"]={"Zeppeli","William Zeppeli","Zeppelin","Will Anthonio Zeppeli","Anthonio Zeppeli"},
    ["Zeppelin"]={"Zeppelin","Zeppeli","William Zeppeli","Will Anthonio Zeppeli","Anthonio Zeppeli"},
}
local function npcNameCandidates(npc)
    local names={}
    local seen={}
    local function add(value)
        if type(value)=="string" and value~="" and not seen[value] then
            seen[value]=true
            names[#names+1]=value
        end
    end
    add(npc)
    for _,alias in ipairs(NPC_DIALOGUE_ALIASES[npc] or {}) do add(alias) end
    local storyIndex=tostring(npc):match("^Storyline #(%d+)$")
    local storyAliases={["1"]="Giorno Giovanna",["2"]="Koichi"}
    if storyIndex then add(storyAliases[storyIndex]) end
    return names
end
local function findNamedDialogueDefinition(npc)
    local names=npcNameCandidates(npc)
    local searched={}
    for _,rootName in ipairs({"NewDialogue","Dialogue"}) do
        local root=ReplicatedStorage:FindFirstChild(rootName)
        if root then
            for _,candidateName in ipairs(names) do
                local target=root:FindFirstChild(candidateName)
                if target then return target,rootName,candidateName end
                searched[#searched+1]="ReplicatedStorage."..rootName.."."..candidateName
            end
        else
            searched[#searched+1]="ReplicatedStorage."..rootName.." (missing)"
        end
    end
    return nil,nil,nil,table.concat(searched,", ")
end
local function findPrompt(npc)
    if promptCache[npc] and promptCache[npc].Parent then return promptCache[npc] end
    local best=nil
    local roots={workspace:FindFirstChild("Dialogues") or workspace}

    -- Storyline keys are stable indices; live models can expose display names.
    local names=npcNameCandidates(npc)
    local storyIndex=tostring(npc):match("^Storyline #(%d+)$")
    local function matches(value)
        for _,name in ipairs(names) do
            if value==name then return true end
        end
        -- Live story NPC models use display names such as
        -- "Storyline #2 (Koichi)", while the quest key remains "Storyline #2".
        if storyIndex and type(value)=="string"
            and value:match("^Storyline #"..storyIndex.." %([^%)]+%)$") then
            return true
        end
        return false
    end

    for _,root in ipairs(roots) do
        for _,object in ipairs(root:GetDescendants()) do
            if object:IsA("ProximityPrompt") then
                local text=tostring(object.ObjectText or "")
                local parent=object.Parent
                local matched=matches(text)
                while parent and parent~=root do
                    if matches(parent.Name) then matched=true; break end
                    parent=parent.Parent
                end
                if matched then
                    if best and best~=object then return nil,"ambiguous NPC prompt" end
                    best=object
                end
            end
        end
        if best then break end
    end
    if best then promptCache[npc]=best end
    return best
end

local function findLiveStoryModel(npc)
    local index=tostring(npc):match("^Storyline #(%d+)$")
    if not index then return nil end
    local folder=workspace:FindFirstChild("Dialogues")
    if not folder then return nil end
    local exact=folder:FindFirstChild(npc)
    if exact then return exact end
    local pattern="^Storyline #"..index.." %([^%)]+%)$"
    for _,candidate in ipairs(folder:GetChildren()) do
        if candidate.Name:match(pattern) then return candidate end
    end
    return nil
end

function Driver:HasStoryDefinition(npc)
    local index=tostring(npc):match("^Storyline #(%d+)$")
    if not index then return false,"invalid Storyline index" end
    local root=ReplicatedStorage:FindFirstChild("Dialogue")
    local target=root and root:FindFirstChild(npc)
    return target~=nil,target and "exact ReplicatedStorage.Dialogue target found" or "exact Storyline definition is not replicated"
end

-- Read-only: reports which interaction Driver:Run would use for a Storyline key, in the same
-- order (ReplicatedStorage.Dialogue definition -> live Workspace.Dialogues model -> ProximityPrompt).
-- It fires nothing; Driver:Run refuses a blind fallback when no exact source can be resolved.
function Driver:ResolveStory(npc)
    local index=tostring(npc):match("^Storyline #(%d+)$")
    if not index then return nil,"invalid Storyline index" end
    local root=ReplicatedStorage:FindFirstChild("Dialogue")
    local definition=root and root:FindFirstChild(npc)
    local live=not definition and findLiveStoryModel(npc) or nil
    local summary={
        "ReplicatedStorage.Dialogue="..(definition and definition:GetFullName() or (root and "no exact child" or "root missing")),
        "Workspace.Dialogues="..(live and live:GetFullName() or "no matching model"),
    }
    if definition then return {kind="definition",instance=definition},table.concat(summary," | ") end
    if live then return {kind="live-model",instance=live},table.concat(summary," | ") end
    local prompt,reason=findPrompt(npc)
    summary[#summary+1]="ProximityPrompt="..(prompt and prompt:GetFullName() or tostring(reason or "none"))
    if prompt then return {kind="prompt",instance=prompt},table.concat(summary," | ") end
    if npc=="Storyline #1" and os.clock()-(Driver.lastGiornoAnalysisAt or -1e9)>=30 then
        Driver.lastGiornoAnalysisAt=os.clock()
        summary[#summary+1]=analyzeGiorno()
    end
    return nil,table.concat(summary," | ")
end

function Driver:Run(ctx,npc,options,confirmed,label,returnOnUnconfirmedClose)
    if dialogueGui() or callbackInFlight>0 then return false,"existing dialogue/callback" end
    if type(npc)~="string" or type(confirmed)~="function" then return false,"invalid dialogue request" end
    for _,option in ipairs(options or {"Option1"}) do
        if option~="Option1" then return false,"unknown option sequence" end
    end
    if confirmed() then return true,"already reflected in player state" end
    if npc=="Storyline #1" then
        ctx:Log("INFO",analyzeGiorno())
    end

    local storyIndex=npc:match("^Storyline #(%d+)$")
    local storyDefinitionRoot=ReplicatedStorage:FindFirstChild("Dialogue")
    local storyTarget=storyIndex and storyDefinitionRoot and storyDefinitionRoot:FindFirstChild(npc)
    local liveStoryTarget=storyIndex and not storyTarget and findLiveStoryModel(npc)
    local namedDialogueTarget,namedDialogueRootName,namedDialogueResolvedName,namedDialogueSearch=nil,nil,nil,nil
    if not storyIndex then
        namedDialogueTarget,namedDialogueRootName,namedDialogueResolvedName,namedDialogueSearch=
            findNamedDialogueDefinition(npc)
    end
    local prompt,reason=nil,nil
    if not storyTarget and not liveStoryTarget and not namedDialogueTarget then
        prompt,reason=findPrompt(npc)
        if reason then return false,reason end
    end

    currentContext=ctx; ctx:Check()
    ctx.pending={name=label or npc,npc=npc,confirmed=confirmed}
    local creditCharacter=player.Character
    ctx:BindGangQuestCredit(creditCharacter and creditCharacter:FindFirstChild("RemoteEvent"))

    -- Numbered YBA story NPCs use the exact RemoteEvent payload observed in
    -- RemoteSpy: PromptTriggered + ReplicatedStorage.Dialogue["Storyline #N"].
    if storyTarget then
        local char=player.Character
        local remote=char and char:FindFirstChild("RemoteEvent")
        if not remote then
            ctx.pending=nil
            return false,"Storyline "..npc.." found but Character.RemoteEvent is missing"
        end
        ctx:Log("INFO","Opening "..npc.." through Character.RemoteEvent PromptTriggered")
        ctx:Fire(remote,"PromptTriggered",storyTarget)
    elseif liveStoryTarget then
        local char=player.Character
        local remote=char and char:FindFirstChild("RemoteEvent")
        if not remote then
            ctx.pending=nil
            return false,"Live "..npc.." model found but Character.RemoteEvent is missing"
        end
        ctx:Log("INFO","Opening live "..npc.." model through Character.RemoteEvent PromptTriggered")
        ctx:Fire(remote,"PromptTriggered",liveStoryTarget)
    elseif namedDialogueTarget then
        local char=player.Character
        local remote=char and char:FindFirstChild("RemoteEvent")
        if not remote then
            ctx.pending=nil
            return false,"ReplicatedStorage."..tostring(namedDialogueRootName).."."..tostring(namedDialogueResolvedName)
                .." found but Character.RemoteEvent is missing"
        end
        ctx:Log("INFO","Opening "..npc.." through Character.RemoteEvent PromptTriggered using ReplicatedStorage."
            ..tostring(namedDialogueRootName).."."..tostring(namedDialogueResolvedName))
        ctx:Fire(remote,"PromptTriggered",namedDialogueTarget)
    elseif prompt and type(fireproximityprompt)=="function" then
        fireproximityprompt(prompt)
    elseif prompt and storyIndex then
        local char=player.Character
        local remote=char and char:FindFirstChild("RemoteEvent")
        local root=ReplicatedStorage:FindFirstChild("Dialogue")
        local target=root and root:FindFirstChild(npc)
        if not remote or not target then
            ctx.pending=nil
            return false,"Storyline prompt found but exact ReplicatedStorage.Dialogue target/RemoteEvent is missing"
        end
        ctx:Fire(remote,"PromptTriggered",target)
    elseif prompt then
        if type(fireproximityprompt)=="function" then
            fireproximityprompt(prompt)
        else
            local char=player.Character
            local remote=char and char:FindFirstChild("RemoteEvent")
            local root=ReplicatedStorage:FindFirstChild("Dialogue") or ReplicatedStorage:FindFirstChild("NewDialogue")
            local target=root and root:FindFirstChild(npc)
            if not remote or not target then
                ctx.pending=nil
                return false,"prompt found but PromptTriggered target/RemoteEvent is unavailable for "..npc
            end
            ctx:Fire(remote,"PromptTriggered",target)
        end
    elseif npc=="Storyline #1" then
        -- The blind EndDialogue compatibility request was removed: with no definition, live model or prompt
        -- there is nothing to interact with, and guessing a payload could skip the first page without
        -- accepting the quest. Refuse here (not only in callers) so a target that disappears after a
        -- caller's check cannot reach it either.
        ctx.pending=nil
        ctx:Log("WARN","Storyline #1 has no ReplicatedStorage.Dialogue definition, live Workspace.Dialogues model or ProximityPrompt; refusing the EndDialogue fallback")
        return false,"Storyline #1 source unavailable (EndDialogue fallback removed)"
    else
        ctx.pending=nil
        local detail=namedDialogueSearch and ("; checked "..namedDialogueSearch) or ""
        return false,"NPC prompt/definition not found: "..npc..detail
    end

    -- Return closed/unconfirmed dialogues to the Storyline router. Never
    -- monopolize the worker with repeated Trish requests while the goal changes.
    local ok,info=self:Drive(ctx,confirmed,label or npc,returnOnUnconfirmedClose==true)
    if ok then ctx.pending=nil end
    return ok,info
end
return Driver

end)()
-- END Dialogue

-- DEV compatibility scope. No scheduler/profiles; tracks only Auto Prestige work.
local Runtime={}
local modules, registered, current, serial, previous
local lastPatchDiagnostic=nil
local nativeTask=task
local CANCEL='AP_CANCELLED'
local function log(level,message)
    local logger=modules and modules.RuntimeLog
    if logger then pcall(logger.Write,logger,level,'AutoPrestige',message) end
end
local function player() return game:GetService('Players').LocalPlayer end
local function gui()
    local p=player(); local pg=p and p:FindFirstChild('PlayerGui')
    return pg and pg:FindFirstChild('DialogueGui')
end
local function stat(name)
    local p=player(); local stats=p and p:FindFirstChild('PlayerStats'); local value=stats and stats:FindFirstChild(name)
    return value and value.Value
end

local HttpService=game:GetService('HttpService')
local TeleportService=game:GetService('TeleportService')
local AP_TRANSFER_FILE='WHITE_AUTOPRESTIGE_TRANSFER.json'
local AP_TRANSFER_MARKER='WHITE_HUB_AUTOPRESTIGE_TRANSFER_V1'
local AP_TRANSFER_BASE='https://raw.githubusercontent.com/WHITEDRAGONx/WHITE-HUB/main/'

local function transferQueueFunction()
    local fn=queue_on_teleport or queueonteleport
    if type(fn)~='function' and type(syn)=='table' then fn=syn.queue_on_teleport end
    return fn
end

local function validTransferRecord(record)
    if type(record)~='table' or record.schema~='WHITE_HUB_AUTOPRESTIGE_TRANSFER_V1'
        or type(record.id)~='string' or #record.id~=36
        or type(record.created)~='number' or record.created%1~=0
        or type(record.place)~='number' or record.place~=game.PlaceId
        or type(record.origin)~='string' or #record.origin<1 or #record.origin>100
        or type(record.destination)~='string' or #record.destination<1 or #record.destination>100
        or record.origin==record.destination
        or (record.kind~='restock' and record.kind~='manual')
        or type(record.item)~='string' or #record.item<1 or #record.item>100
        or type(record.count)~='number' or record.count%1~=0 or record.count<0 or record.count>50
        or type(record.required)~='number' or record.required%1~=0
        or record.required<0 or record.required>50 then
        return false
    end
    if record.kind=='restock' and (record.required<1 or record.count>=record.required) then return false end
    if record.kind=='manual' and record.required~=0 then return false end
    return true
end

local function invalidateTransfer(id)
    if type(readfile)=='function' and type(writefile)=='function' then
        local ok,raw=pcall(readfile,AP_TRANSFER_FILE)
        if ok and type(raw)=='string' then
            local decoded,record=pcall(HttpService.JSONDecode,HttpService,raw)
            if id==nil or (decoded and type(record)=='table' and record.id==id) then
                pcall(writefile,AP_TRANSFER_FILE,'{}')
            end
        end
    end
    local ok,value=pcall(TeleportService.GetTeleportSetting,TeleportService,AP_TRANSFER_MARKER)
    if ok and (id==nil or value==id) then
        pcall(TeleportService.SetTeleportSetting,TeleportService,AP_TRANSFER_MARKER,'')
    end
end

local function readTransfer()
    if type(readfile)~='function' then return nil end
    local ok,raw=pcall(readfile,AP_TRANSFER_FILE)
    if not ok or type(raw)~='string' or #raw>5000 then return nil end
    local decoded,record=pcall(HttpService.JSONDecode,HttpService,raw)
    return decoded and validTransferRecord(record) and record or nil
end

local AP_RUNTIME_BUILD='AP-STORY-20261208-R27-REQUIEM-WORTHINESS'
local function buildQueuedTransferLoader(record)
    local q=string.format
    local lines={
        'local FILE='..q('%q',AP_TRANSFER_FILE),
        'local MARKER='..q('%q',AP_TRANSFER_MARKER),
        'local EXPECTED_ID='..q('%q',record.id),
        'local BASE='..q('%q',AP_TRANSFER_BASE),
        'local ok,raw=pcall(readfile,FILE); if not ok or type(raw)~="string" then return end',
        'local decoded,r=pcall(function() return game:GetService("HttpService"):JSONDecode(raw) end)',
        'if not decoded or type(r)~="table" or r.schema~="WHITE_HUB_AUTOPRESTIGE_TRANSFER_V1" or r.id~=EXPECTED_ID or r.destination~=game.JobId or r.place~=game.PlaceId or r.origin==game.JobId or (r.kind~="restock" and r.kind~="manual") then return end',
        'local service=game:GetService("TeleportService")',
        'local markerOk,marker=pcall(function() return service:GetTeleportSetting(MARKER) end); if not markerOk or marker~=EXPECTED_ID then return end',
        'local mainOk,main=pcall(function() return game:HttpGet(BASE.."Main.lua") end); if not mainOk or type(main)~="string" then return end',
        'local runtimeOk,runtime=pcall(function() return game:HttpGet(BASE.."AutoPrestigeRuntime.lua") end); if not runtimeOk or type(runtime)~="string" or not runtime:find('..q('%q',AP_RUNTIME_BUILD)..',1,true) then return end',
        'local farmOk,farm=pcall(function() return game:HttpGet(BASE.."Farm.lua") end); if not farmOk or not farm:find("WHITEHUB_AUTOPRESTIGE_NO_SPAWN_HOP_AFTER",1,true) then return end',
        'local oldBase='..q('%q','local BASE_URL = "https://raw.githubusercontent.com/WHITEDRAGONx/WHITE-HUB/main/"'),
        'local newBase='..q('%q','local BASE_URL = "'..AP_TRANSFER_BASE..'"'),
        'local at=main:find(oldBase,1,true); if not at then return end',
        'main=main:sub(1,at-1)..newBase..main:sub(at+#oldBase)',
        'local compiler=loadstring or load; if type(compiler)~="function" then return end',
        'local chunk,err=compiler(main,"@WHITE_HUB_AUTOPRESTIGE_AUTOHOP"); if not chunk then warn(err); return end',
        'chunk()'
    }
    return table.concat(lines,'\n')
end


local function issueTransfer(record)
    if type(writefile)~='function' or type(readfile)~='function'
        or type(transferQueueFunction())~='function'
        or type(TeleportService.SetTeleportSetting)~='function'
        or type(TeleportService.GetTeleportSetting)~='function'
        or not validTransferRecord(record) then
        return false,'AutoPrestige transfer persistence/queue API unavailable'
    end
    local encodedOk,raw=pcall(HttpService.JSONEncode,HttpService,record)
    if not encodedOk or type(raw)~='string' or #raw>5000 then
        return false,'AutoPrestige transfer record could not be encoded'
    end
    local writeOk=pcall(writefile,AP_TRANSFER_FILE,raw)
    local readOk,readBack=pcall(readfile,AP_TRANSFER_FILE)
    if not writeOk or not readOk or readBack~=raw then
        invalidateTransfer(record.id)
        return false,'AutoPrestige transfer record could not be persisted'
    end
    local markerOk=pcall(TeleportService.SetTeleportSetting,TeleportService,AP_TRANSFER_MARKER,record.id)
    local markerReadOk,marker=pcall(TeleportService.GetTeleportSetting,TeleportService,AP_TRANSFER_MARKER)
    if not markerOk or not markerReadOk or marker~=record.id then
        invalidateTransfer(record.id)
        return false,'AutoPrestige one-use teleport marker unavailable'
    end
    local queued,result=pcall(transferQueueFunction(),buildQueuedTransferLoader(record))
    if not queued or result==false then
        invalidateTransfer(record.id)
        return false,'AutoPrestige destination loader could not be queued'
    end
    return true
end

local function claimArrivalTransfer()
    local record=readTransfer()
    if not record or record.destination~=tostring(game.JobId) then return nil end
    local markerOk,marker=pcall(TeleportService.GetTeleportSetting,TeleportService,AP_TRANSFER_MARKER)
    if not markerOk or marker~=record.id then return nil end
    invalidateTransfer(record.id)
    return record
end

local Context={}; Context.__index=Context
function Context:Active()
    local env=getgenv and getgenv() or _G
    return current==self and self.running and env.__WhiteHubRuntimeId==self.runtime
        and env.AutoPrestigeEnabled==true and modules.Config:Get('AutoPrestige')==true
        and not modules.Config:Get('NPCFarmEnabled') and not modules.Config:Get('QuestFarmEnabled')
        and not modules.Config:Get('StandFarmEnabled')
        and (not modules.Config:Get('FarmEnabled') or self.selling==true)
end
function Context:Check()
    -- Auto Prestige is a long-running AFK progression worker. No task/dialogue/
    -- respawn wait expires due to elapsed time; only owner, toggle, runtime,
    -- character and mode cancellation guards can end the session.
    if not self:Active() then error(CANCEL,0) end
end
function Context:Wait(seconds)
    self:Check(); local endAt=os.clock()+(tonumber(seconds) or 0.03)
    repeat nativeTask.wait(math.min(0.1,math.max(0.01,endAt-os.clock()))); self:Check() until os.clock()>=endAt
end
function Context:Until(predicate,seconds,label)
    -- The seconds parameter is retained for compatibility with older callers,
    -- but AutoPrestige progression never expires a wait solely due to elapsed
    -- time. Keep waiting until the real game state changes or the user cancels.
    local lastStatusAt=os.clock()+30
    while true do
        self:Check()
        if predicate() then return true end
        if os.clock()>=lastStatusAt then
            lastStatusAt=os.clock()+30
            self:Log('INFO',tostring(label or 'Progress condition')..' still pending; no timeout, waiting for game state')
        end
        self:Wait(0.05)
    end
end
function Context:Invoke(remote,...)
    self:Check(); if not remote then error('AP_REMOTE_MISSING',0) end
    if remote.Name=='RemoteFunction' and remote.Parent~=player().Character then error('AP_STALE_CHARACTER_REMOTE',0) end
    self.calls=self.calls+1
    local audit=modules and modules.RemoteAudit
    local result
    if audit and type(audit.Invoke)=='function' then
        result=table.pack(pcall(audit.Invoke,audit,"AutoPrestige",remote,...))
    else
        result=table.pack(pcall(remote.InvokeServer,remote,...))
    end
    self.calls=self.calls-1
    self:Check(); if not result[1] then error('AP_REMOTE_FAILED',0) end
    return table.unpack(result,2,result.n)
end
function Context:Fire(remote,...)
    self:Check(); if not remote then error('AP_REMOTE_MISSING',0) end
    local audit=modules and modules.RemoteAudit
    if audit and type(audit.Fire)=='function' then
        return audit:Fire("AutoPrestige",remote,...)
    end
    remote:FireServer(...)
end
-- Observe only matching quest-credit messages on the current character, without
-- depending on WHITE SPY or installing a global hook. One listener per character.
local GANG_QUEST_CREDIT={
    ["Storyline #5"]="give giorno the lighter",
    ["Storyline #6"]="meet fugo",
    ["Storyline #7"]="meet mista",
    ["Storyline #8"]="meet narancia",
    ["Storyline #9"]="meet abbacchio",
}
function Context:BindGangQuestCredit(remote)
    local pending=self.pending
    if not pending or not GANG_QUEST_CREDIT[pending.npc] or not remote then return end
    if self.gangCreditRemote==remote and self.gangCreditConnection then return end
    if self.gangCreditConnection then
        pcall(function() self.gangCreditConnection:Disconnect() end)
        self.gangCreditConnection=nil
    end
    local ok,connection=pcall(function()
        return remote.OnClientEvent:Connect(function(kind,reward)
            if kind~="Quest Completed" or type(reward)~="table" then return end
            local activePending=self.pending
            local expected=activePending and GANG_QUEST_CREDIT[activePending.npc]
            if expected and type(reward.Quest)=="string" and reward.Quest:lower()==expected
                and self:Active() and player().Character==remote.Parent then
                activePending.gangQuestCredit=true
                self.storyObjectiveCache=nil
            end
        end)
    end)
    if ok and connection then
        self.gangCreditRemote=remote
        self.gangCreditConnection=connection
        self.connections[#self.connections+1]=connection
    end
end
function Context:Spawn(callback,...)
    if not self:Active() then return end
    self.tasks=self.tasks+1; local args=table.pack(...)
    return nativeTask.spawn(function()
        local ok,reason=pcall(function() self:Check(); callback(table.unpack(args,1,args.n)) end)
        self.tasks=self.tasks-1
        if not ok and reason~=CANCEL and self:Active() then self.reason=tostring(reason):sub(1,180); Runtime:Stop(self.reason) end
    end)
end
function Context:Connect(signal,callback)
    self:Check()
    local connection=signal:Connect(function(...) if self:Active() then self:Spawn(callback,...) end end)
    self.connections[#self.connections+1]=connection; return connection
end
function Context:Track(object) self.objects[#self.objects+1]=object; return object end
function Context:Fingerprint()
    local parts={tostring(stat('Level')),tostring(stat('Prestige')),tostring(stat('Stand')),
        tostring(stat('Spec')),tostring(stat('Money')),tostring(stat('QuestProgress')),tostring(stat('QuestMaxProgress'))}
    local p=player(); local pg=p and p:FindFirstChild('PlayerGui')
    local panel=pg and pg:FindFirstChild('Quests',true)
    for _,child in ipairs(panel and panel:GetChildren() or {}) do parts[#parts+1]=child.Name end
    table.sort(parts); return table.concat(parts,'|')
end
function Context:QuestFingerprint()
    local parts={tostring(stat('QuestProgress')),tostring(stat('QuestMaxProgress'))}
    local panel=player().PlayerGui:FindFirstChild('Quests',true)
    for _,q in ipairs(panel and panel:GetChildren() or {}) do
        parts[#parts+1]=q.Name
        for _,child in ipairs(q:GetDescendants()) do
            if child:IsA('TextLabel') then parts[#parts+1]=tostring(child.Text):sub(1,150) end
        end
    end
    table.sort(parts); return table.concat(parts,'|')
end
function Context:QuestEntries(panel)
    local entries = {}
    for _, child in ipairs(panel and panel:GetChildren() or {}) do
        if not child:IsA('UIListLayout') and not child:IsA('UIPadding') then
            entries[#entries + 1] = child
        end
    end
    if #entries == 1 and entries[1].Name:lower() == 'patch' then
        -- The quest label is external to this row on this YBA build. Do not
        -- scan descendants here; AutoPrestige resolves the first 5-step
        -- Giorno objective directly from the replicated counter.
        local progress=stat('QuestProgress')
        local maximum=stat('QuestMaxProgress')
        local signature=tostring(progress or 0)..'/'..tostring(maximum or 0)
        if signature~=lastPatchDiagnostic then
            lastPatchDiagnostic=signature
            self:Log('INFO','Generic Patch row; objective counter '..signature)
        end
    end
    return entries
end
function Context:HasQuestTitle(title)
    if type(title)~='string' or title=='' then return false end
    local p=player()
    local pg=p and p:FindFirstChild('PlayerGui')
    local panel=pg and pg:FindFirstChild('Quests',true)
    if not panel then return false end
    local wanted=tostring(title):lower():gsub("’","'"):gsub("‘","'")
        :gsub("[%c]+"," "):gsub("%s+"," "):gsub("^%s+",""):gsub("%s+$","")
    for _,object in ipairs(panel:GetDescendants()) do
        if object:IsA('TextLabel') or object:IsA('TextButton') then
            local value=tostring(object.Text or ''):lower():gsub("’","'"):gsub("‘","'")
                :gsub("[%c]+"," "):gsub("%s+"," "):gsub("^%s+",""):gsub("%s+$","")
            if value~='' and value:find(wanted,1,true) then return true end
        end
    end
    return false
end
local function normalizeStoryObjective(value)
    local text=tostring(value or ''):lower()
    text=text:gsub("’","'"):gsub("‘","'")
    return text:gsub("[%c]+"," "):gsub("%s+"," "):gsub("^%s+",""):gsub("%s+$","")
end

function Context:StoryObjective()
    local p=player()
    local pg=p and p:FindFirstChild('PlayerGui')
    if not pg then return nil,nil end
    local lastSource=tostring(self.storySource or "")
    local now=os.clock()
    local cached=self.storyObjectiveCache
    if cached and cached.pg==pg and cached.source==lastSource and now-cached.at<0.12 then
        return cached.objective,cached.mapped
    end
    local bestObjective,bestSource=nil,nil
    local bestIndex,bestPriority=-1,-1

    local function hasAny(value,terms)
        for _,term in ipairs(terms) do
            if value:find(term,1,true) then return true end
        end
        return false
    end
    local function hasTalkVerb(value)
        return hasAny(value,{"talk to","talk with","meet ","speak to","speak with","go see","visit "})
    end
    local function consider(objective,source,priority)
        local index=tonumber(tostring(source):match("^Storyline #(%d+)$")) or 0
        priority=tonumber(priority) or 0
        -- PlayerGui can retain old, still-visible objective labels. Select the
        -- furthest confirmed Storyline step instead of the first descendant.
        if index>bestIndex or (index==bestIndex and priority>bestPriority) then
            bestObjective,bestSource=objective,source
            bestIndex,bestPriority=index,priority
        end
    end

    -- Do not scan the hub's own console/log labels as if they were game quests.
    -- Inspect only game GUI roots, and do ancestor checks only for relevant text.
    for _,root in ipairs(pg:GetChildren()) do
        if not root.Name:lower():match("^whitehub") and root.Name~="DialogueGui" then
        for _,object in ipairs(root:GetDescendants()) do
        if object:IsA('TextLabel') or object:IsA('TextButton') then
            local value=normalizeStoryObjective(object.Text)
            if value~="" and (hasTalkVerb(value) or hasAny(value,{"defeat","suitcase","lighter","collect $5,000"})) then
                local node=object
                local isVisible=true
                while node and node~=pg do
                    if node:IsA('GuiObject') and not node.Visible then isVisible=false; break end
                    if node:IsA('ScreenGui') and not node.Enabled then isVisible=false; break end
                    node=node.Parent
                end
                if isVisible then
                    if value:find("return koichi's suitcase",1,true)
                        or (value:find("koichi's suitcase",1,true) and hasAny(value,{"return","deliver","give"})) then
                        consider("Return Koichi's Suitcase","Storyline #2",5)
                    end
                    if value:find("lighter",1,true) and value:find("giorno",1,true)
                        and hasAny(value,{"give","bring","take","deliver","return"}) then
                        consider("Deliver Lighter to Giorno","Storyline #5",5)
                    end

                    -- Quest titles may render outside the Quests/Patch row. Map
                    -- exact story phrases and retain all candidates until the
                    -- highest Storyline index has been selected.
                    if value:find("help giorno by defeating security guards",1,true) then
                        consider("Help Giorno by Defeating Security Guards","Storyline #1",4)
                    elseif value:find("defeat leaky eye luca",1,true) then
                        consider("Defeat Leaky Eye Luca","Storyline #3",4)
                    elseif value:find("defeat bucciarati",1,true) then
                        consider("Defeat Bucciarati","Storyline #4",4)
                    elseif value:find("collect $5,000",1,true)
                        and (value:find("popo",1,true) or value:find("fortune",1,true)) then
                        consider("Collect $5,000 To Cover For Popo's Real Fortune","Storyline #10",4)
                    elseif value:find("defeat fugo",1,true)
                        or (value:find("purple haze",1,true) and value:find("defeat",1,true)) then
                        consider("Defeat Fugo And His Purple Haze","Storyline #11",4)
                    elseif value:find("defeat pesci",1,true) then
                        consider("Defeat Pesci","Storyline #12",4)
                    elseif value:find("defeat ghiaccio",1,true) then
                        consider("Defeat Ghiaccio","Storyline #12",4)
                    elseif value:find("defeat diavolo",1,true) then
                        consider("Defeat Diavolo","Storyline #17",4)
                    end

                    if value:find("talk to the members of bucciarati's gang",1,true)
                        or value:find("meet the members of bucciarati's gang",1,true) then
                        consider("Meet Bucciarati's gang","Storyline #6",2)
                    end

                    if hasTalkVerb(value) then
                        if value:find("fugo",1,true) then
                            consider("Talk to Fugo","Storyline #6",2)
                        elseif value:find("narancia",1,true) then
                            consider("Talk to Narancia","Storyline #8",2)
                        elseif value:find("abbacchio",1,true) then
                            consider("Talk to Abbacchio","Storyline #9",2)
                        elseif value:find("mista",1,true) then
                            if value:find("ghiaccio",1,true) or lastSource=="Storyline #11"
                                or lastSource=="Storyline #12" then
                                consider("Talk to Mista about Ghiaccio","Storyline #12",2)
                            else
                                consider("Talk to Mista","Storyline #7",2)
                            end
                        elseif value:find("bruno",1,true)
                            or (value:find("bucciarati",1,true) and not value:find("gang",1,true)) then
                            if lastSource=="Storyline #15" or hasAny(value,{"castle","trish","diavolo","the boss"}) then
                                consider("Talk to Bruno at the castle","Storyline #16",2)
                            else
                                consider("Talk to Bruno","Storyline #10",2)
                            end
                        elseif value:find("trish",1,true) then
                            if value:find("after fugo",1,true) or lastSource=="Storyline #11" then
                                consider("Talk to Trish after Fugo","Storyline #11",2)
                            elseif value:find("after pesci",1,true) or lastSource=="Storyline #12" then
                                consider("Talk to Trish after Pesci","Storyline #13",2)
                            else
                                consider("Talk to Trish","Storyline #11",2)
                            end
                        elseif value:find("giorno",1,true) then
                            if lastSource=="Storyline #16" or value:find("diavolo",1,true) then
                                consider("Talk to Giorno about Diavolo","Storyline #17",2)
                            elseif lastSource=="Storyline #4" or value:find("lighter",1,true) then
                                consider("Deliver Lighter to Giorno","Storyline #5",3)
                            else
                                consider("Talk to Giorno","Storyline #3",2)
                            end
                        end
                    end
                end
            end
        end
    end

        end
    end
    self.storyObjectiveCache={pg=pg,source=lastSource,at=now,objective=bestObjective,mapped=bestSource}
    return bestObjective,bestSource
end

function Context:StorySource()
    local panel=player().PlayerGui:FindFirstChild('Quests',true)
    local candidates, questNames = {}, {}
    local hasQuestRow = false
    for _,quest in ipairs(self:QuestEntries(panel)) do
        questNames[#questNames+1] = quest.Name:sub(1,100)
        if quest.Name:lower() ~= 'sample' then hasQuestRow = true end
        for _,key in ipairs({'NPC','NPCName','QuestGiver','DialogueNPC','Source'}) do
            local attr=quest.GetAttribute and quest:GetAttribute(key)
            local object=quest:FindFirstChild(key,true); local stored
            if object then pcall(function() stored=object.Value end) end
            local value=attr or stored
            if type(value)=='string' and value~='' then candidates[value]=true end
        end
        local id=quest.Name:match('Storyline%s*(#%d+)')
        if id then candidates['Storyline '..id]=true end
    end
    local objective,mappedSource=self:StoryObjective()
    if mappedSource then
        if self.storyObjective~=objective then
            self:Log('INFO','Story objective "'..objective..'" mapped to '..mappedSource)
        end
        self.storyObjective=objective
        return mappedSource
    end
    self.storyObjective=nil
    local source=nil
    for name in pairs(candidates) do
        if source and source~=name then error('AP_STORY_SOURCE_AMBIGUOUS',0) end
        source=name
    end
    source = source or self.storySource
    -- An empty quest list can also mean the player is between missions.
    if #questNames == 0 or (not hasQuestRow and (not source or source == 'Storyline #1')) then
        error('AP_STORY_SOURCE_UNKNOWN: No active quest is visible. Check the quest panel before restarting Auto Prestige.',0)
    end
    if source then return source end

    local progress=stat('QuestProgress')
    local maximum=stat('QuestMaxProgress')
    if #questNames==1 and questNames[1]:lower()=='patch' and (tonumber(maximum) or 0)>0 then
        self:Log('WARN',('Generic Patch row has active objective counter %s/%s but no recognized objective title; refusing blind Storyline selection.')
            :format(tostring(progress or 0),tostring(maximum or 0)))
        error('AP_STORY_SOURCE_UNKNOWN: generic Patch objective title not readable; no blind Storyline fallback',0)
    end

    self:Log('WARN','Story quest source not identified; active quests: '..table.concat(questNames,' | '):sub(1,500))
    error('AP_STORY_SOURCE_UNKNOWN: export quest/NPC runtime log; no blind dialogue sweep',0)
end
function Context:TryStorySource()
    self:Check()
    local cycleOk,cycleError=pcall(function() return self:EnsureStoryCycle() end)
    if not cycleOk then
        local reason="Storyline cycle reconciliation failed: "..tostring(cycleError)
        self:Log("WARN","[SessionResume] "..reason)
        return nil,reason
    end
    local ok,source=pcall(self.StorySource,self)
    if ok and type(source)=="string" and source~="" then return source end
    local reason=ok and "story source is empty" or tostring(source)
    self:Log("WARN","No Storyline source inferred from current quest UI: "..reason)
    return nil,reason
end
function Context:HasStoryDefinition(npc)
    self:Check()
    return Dialogue:HasStoryDefinition(npc)
end
function Context:ResolveStorySource(npc)
    self:Check()
    return Dialogue:ResolveStory(npc)
end
-- ===== Storyline record, scoped to the CURRENT Prestige cycle =====
-- One active record per account in AutoPrestigeStoryProgress. It is only trusted when its prestige
-- equals the live Prestige (legacy records without the field count only at Prestige 0). Records of
-- earlier cycles are archived under previousCycles and are never read for routing.
-- Every writer goes through Context:SaveStoryRecord, so a finished cycle cannot be carried forward.
local STORY_RECORD_KEY='AutoPrestigeStoryProgress'
local STORY_CYCLE_FIELDS={
    'storyPreviouslyCompleted','storyDiavoloDefeated','storyFinalComplete','storySource',
    'storyHighWaterIndex','storyResumeSource','storyResumeAfterPrestige','storyPreviousPrestige',
    'storyObjective','lastIgnoredStoryObjective','storyDialogueRetryAfter','storyDialogueCooldownLogged',
    'vampireQuestQuestConfirmed','lastVampireQuestAttemptAt','lastPostDiavoloRecoveryAt',
    'lastPostGhiaccioRecoveryAt','lastRemoteAuditStoryState','lastMoneyQuestStaleLog','storyStart',
    'storyCompletedRemoteAt','creditsConfirmedAt','creditsCompletionCharacter','creditsResetDone','gangConfirmedSource','storyObjectiveCache','lastGangResumeWait','gangNarrativeNext','gangRecoveryProbes',
    'lucaDefeated','lucaTurnedIn','bucciaratiDefeated','bucciaratiTurnedIn',
    'pesciDefeated','pesciTurnedIn','fugoDefeated','fugoTurnedIn','postFugoNextMista','requiemAttemptedPrestige',
}
local function readStoryPrestige()
    return tonumber(stat('Prestige')) -- nil until PlayerStats.Prestige replicates; never defaulted to 0
end
local function freshStoryRecord(prestige,archive)
    return {source=nil,index=0,prestige=prestige,highestIndex=0,highestSource=nil,
        completed=false,diavoloDefeated=false,previousCycles=archive or {}}
end
local function normalizeStoryRecord(record,prestige)
    if type(record)~='table' then return nil,'none' end
    local recorded=tonumber(record.prestige)
    if recorded==nil then
        if prestige==0 then return record,'legacy-current' end
        return nil,'legacy-stale'
    end
    if recorded==prestige then return record,'current' end
    return nil,'stale'
end
local function archiveStoryRecord(record)
    return {
        completed=record.completed==true,
        diavoloDefeated=record.diavoloDefeated==true,
        highestIndex=tonumber(record.highestIndex) or tonumber(record.index) or 0,
        source=record.source,
        lucaDefeated=record.lucaDefeated==true,
        lucaTurnedIn=record.lucaTurnedIn==true,
        bucciaratiDefeated=record.bucciaratiDefeated==true,
        bucciaratiTurnedIn=record.bucciaratiTurnedIn==true,
        pesciDefeated=record.pesciDefeated==true,
        pesciTurnedIn=record.pesciTurnedIn==true,
        fugoDefeated=record.fugoDefeated==true,
        fugoTurnedIn=record.fugoTurnedIn==true,
    }
end
-- Returns record, why, store, key, archive. The record is never a previous cycle's record.
function Context:LoadStoryRecord(prestige)
    local key=tostring(player().UserId)
    local store=modules.Config:Get(STORY_RECORD_KEY)
    if type(store)~='table' then store={} end
    local stored=store[key]
    local record,why=normalizeStoryRecord(stored,prestige)
    local archive=(type(stored)=='table' and type(stored.previousCycles)=='table') and stored.previousCycles or {}
    if not record then
        if type(stored)=='table' and (why=='stale' or why=='legacy-stale') then
            archive[tostring(tonumber(stored.prestige) or 'legacy')]=archiveStoryRecord(stored)
        end
        record=freshStoryRecord(prestige,archive)
    end
    return record,why,store,key,archive
end
-- mutate(record) edits a copy of THIS cycle's record. Returns ok, error, record.
function Context:SaveStoryRecord(mutate)
    local prestige=readStoryPrestige()
    if prestige==nil then return false,'Prestige is not readable yet' end
    local record,_,store,key,archive=self:LoadStoryRecord(prestige)
    local working={}
    for field,value in pairs(record) do working[field]=value end
    working.previousCycles=archive
    if type(mutate)=='function' then mutate(working) end
    working.prestige=prestige -- a mutator cannot re-stamp another cycle
    store[key]=working
    local persisted,persistErr=pcall(function() modules.Config:Set(STORY_RECORD_KEY,store) end)
    if not persisted then return false,tostring(persistErr),working end
    return true,nil,working
end
function Context:ResetStoryFields()
    for _,field in ipairs(STORY_CYCLE_FIELDS) do self[field]=nil end
end
-- Called from Start and when a new Prestige runtime starts. A cycle change discards routing state.
function Context:EnsureStoryCycle()
    local prestige=readStoryPrestige()
    if prestige==nil then return false end
    local tracked=self.storyCyclePrestige
    if tracked==prestige then return true end
    local record,why=self:LoadStoryRecord(prestige)
    self:ResetStoryFields()
    self.storyCyclePrestige=prestige
    self.storyResumeAfterPrestige=false
    if why=='current' or why=='legacy-current' then
        -- Persist early boss milestones independently from the Storyline NPC index.
        self.lucaDefeated=record.lucaDefeated==true
        self.lucaTurnedIn=record.lucaTurnedIn==true
        self.bucciaratiDefeated=record.bucciaratiDefeated==true
        self.bucciaratiTurnedIn=record.bucciaratiTurnedIn==true
        self.pesciDefeated=record.pesciDefeated==true
        self.pesciTurnedIn=record.pesciTurnedIn==true
        self.fugoDefeated=record.fugoDefeated==true
        self.fugoTurnedIn=record.fugoTurnedIn==true
        self.postFugoNextMista=record.postFugoNextMista==true and not self.fugoTurnedIn

        local savedIndex=tonumber(record.index)
        local restoreSource=record.source

        -- One-time migration for the observed R12 Prestige 1 checkpoint: R12 saved #3
        -- after the first Luca return dialogue, but did not persist which boss came next.
        if record.lucaDefeated==nil and record.lucaTurnedIn==nil
            and tonumber(record.index)==3 and record.source=='Storyline #3'
            and (tonumber(stat('Level')) or 0)>=7 then
            local objective=self:StoryObjective()
            local progress=tonumber(stat('QuestProgress')) or 0
            local maximum=tonumber(stat('QuestMaxProgress')) or 0
            if objective=="Defeat Leaky Eye Luca" and maximum==1 then
                if progress>=maximum then
                    self.lucaDefeated=true
                    local saved,saveErr=self:SaveStoryRecord(function(r) r.lucaDefeated=true end)
                    log(saved and 'INFO' or 'WARN',saved
                        and '[SessionResume] Migrated R12 #3 checkpoint: Luca defeated; retrying Giorno handoff'
                        or '[SessionResume] Could not persist migrated Luca defeat: '..tostring(saveErr))
                elseif progress==0 then
                    self.lucaDefeated=true
                    self.lucaTurnedIn=true
                    local saved,saveErr=self:SaveStoryRecord(function(r)
                        r.lucaDefeated=true; r.lucaTurnedIn=true
                    end)
                    log(saved and 'INFO' or 'WARN',saved
                        and '[SessionResume] Migrated R12 #3 checkpoint: Luca handoff already credited; next objective is Bruno'
                        or '[SessionResume] Could not persist migrated Luca handoff: '..tostring(saveErr))
                end
            end
        end
        if restoreSource=='Storyline #17' and record.completed~=true then restoreSource='Storyline #14' end
        if savedIndex and savedIndex>=4 and savedIndex<=17
            and type(restoreSource)=='string' and restoreSource:match('^Storyline #(%d+)$') then
            self.storySource=restoreSource
            self.storyHighWaterIndex=tonumber(record.highestIndex) or savedIndex
            self.storyResumeSource=restoreSource
            self.storyPreviouslyCompleted=record.completed==true
            self.storyDiavoloDefeated=record.diavoloDefeated==true
            log('INFO','[SessionResume] Restored story progress '..restoreSource
                ..' for this player at Prestige '..tostring(prestige)..' (same Prestige cycle)')
        else
            log('INFO','[SessionResume] Prestige '..tostring(prestige)..' cycle has no Storyline checkpoint to restore; starting from live state')
        end
        return true
    end
    if why=='stale' or why=='legacy-stale' then
        local saved,err=self:SaveStoryRecord(nil)
        local message=tracked~=nil
            and ('[SessionResume] Live Prestige change '..tostring(tracked)..' -> '..tostring(prestige)..'; Storyline cycle reset')
            or ('[SessionResume] Saved Storyline record belongs to '..(why=='legacy-stale' and 'an untagged legacy cycle' or 'an earlier Prestige')
                ..'; Prestige '..tostring(prestige)..' starts a clean Storyline cycle')
        log('INFO',message..' (old checkpoint archived, completed/diavoloDefeated/highestIndex NOT restored)')
        if not saved then log('WARN','[SessionResume] Could not persist the clean Storyline cycle record: '..tostring(err)) end
    end
    return true
end
function Context:Dialogue(npc,options,confirm,label,returnOnUnconfirmedClose)
    self:Check(); if self.pending then error('AP_RESULT_PENDING',0) end
    self:QuestEntries(player().PlayerGui:FindFirstChild('Quests',true))
    local audit=modules and modules.RemoteAudit
    if audit then audit:Stage("AutoPrestige","DIALOGUE_BEGIN",{npc=npc,label=label}) end
    local ok,reason=Dialogue:Run(self,npc,options,confirm,label,returnOnUnconfirmedClose)
    if not ok then
        self.pending=nil
        if reason=="gang-narrative-handoff" then
            if audit then audit:Stage("AutoPrestige","DIALOGUE_DIRECTION",{npc=npc,nextSource=self.gangNarrativeNext}) end
            return false,reason
        end
        if audit then audit:Stage("AutoPrestige","DIALOGUE_UNCONFIRMED",{npc=npc,reason=reason}) end
        error('AP_DIALOGUE:'..tostring(reason),0)
    end
    if audit then audit:Stage("AutoPrestige","DIALOGUE_CONFIRMED",{npc=npc,label=label}) end
    if label and label:sub(1,6)=='Story ' then
        self.storySource=npc
        local storyIndex=tonumber(tostring(npc):match("^Storyline #(%d+)$"))
        if storyIndex then
            local saved,persistErr,record=self:SaveStoryRecord(function(r)
                local previousHigh=tonumber(r.highestIndex) or 0
                r.source=npc; r.index=storyIndex
                if storyIndex>=previousHigh then r.highestIndex=storyIndex; r.highestSource=npc end
                r.highestSource=r.highestSource or npc
            end)
            if record then
                self.storyHighWaterIndex=record.highestIndex
                self.storyResumeSource=record.highestSource
                self.storyPreviouslyCompleted=record.completed==true
            else
                self.storyHighWaterIndex=math.max(tonumber(self.storyHighWaterIndex) or 0,storyIndex)
                self.storyResumeSource=npc
            end
            if saved then
                log('INFO','[SessionResume] Saved Storyline checkpoint '..npc..'; highest confirmed stage='
                    ..tostring(record.highestIndex)..' (Prestige '..tostring(record.prestige)..' cycle only)')
            else
                log('WARN','[SessionResume] Could not persist Storyline progress: '..tostring(persistErr))
            end
        end
    end
    log('INFO',(label or npc)..' confirmed by player state')
    return true
end
function Context:MarkDiavoloDefeated()
    self:Check()
    local persisted,persistErr,record=self:SaveStoryRecord(function(r)
        r.source='Storyline #14'; r.index=14
        r.highestIndex=math.max(tonumber(r.highestIndex) or 0,14)
        r.highestSource='Storyline #14'
        r.diavoloDefeated=true
    end)
    self.storySource='Storyline #14'
    self.storyHighWaterIndex=record and record.highestIndex or math.max(tonumber(self.storyHighWaterIndex) or 0,14)
    self.storyResumeSource='Storyline #14'
    self.storyDiavoloDefeated=true
    if not persisted then
        log('ERROR','[SessionResume] Diavolo defeat was confirmed, but recovery state could not be saved: '..tostring(persistErr))
        local audit=modules and modules.RemoteAudit
        if audit then audit:Stage("AutoPrestige","DIAVOLO_DEFEATED_SAVE_FAILED",{source="Storyline #14",error=tostring(persistErr)}) end
        return false
    end
    log('INFO','[SessionResume] Diavolo defeat saved; next recovery step is the final Storyline #14 dialogue.')
    local audit=modules and modules.RemoteAudit
    if audit then audit:Stage("AutoPrestige","DIAVOLO_DEFEATED",{source="Storyline #14",prestige=record.prestige}) end
    return true
end
function Context:WatchStoryCompletion()
    local audit=modules and modules.RemoteAudit
    if not audit or type(audit.Subscribe)~="function" then
        self:Log("WARN","[CreditsSkip] RemoteAudit subscription unavailable; using confirmed final dialogue fallback")
        return false
    end
    local localPlayer=player()
    local remotePath="Workspace.Living."..tostring(localPlayer and localPlayer.Name or "")..".RemoteEvent"
    local connection=audit:Subscribe(function(record)
        if not self:Active() or self.storyCompletedRemoteAt then return end
        if type(record)~="table" or record.Kind~="STAGE" or record.Module~="GameFlow" then return end
        local detail=tostring(record.Detail or "")
        if not detail:find("INBOUND_DIALOGUE_QUEST_REMOTE_EVENT",1,true)
            or not detail:find(remotePath,1,true)
            or not detail:find("Storyline Completed",1,true) then
            return
        end
        local finalDialogueActive=self.pending and self.pending.npc=="Storyline #14"
        if self.storyDiavoloDefeated~=true and not finalDialogueActive then return end
        self.storyCompletedRemoteAt=os.clock()
        self:Log("INFO","[CreditsSkip] Inbound Storyline Completed event detected on the local Character.RemoteEvent; 10-second reset timer started")
    end)
    if not connection then
        self:Log("WARN","[CreditsSkip] Could not subscribe to Storyline completion events; using confirmed final dialogue fallback")
        return false
    end
    self.connections[#self.connections+1]=connection
    return true
end

function Context:WaitForReadyCharacter(label,previousCharacter)
    self:Until(function()
        local p=player()
        local character=p and p.Character
        local humanoid=character and character:FindFirstChildOfClass("Humanoid")
        return character and character.Parent and character~=previousCharacter
            and humanoid and humanoid.Health>0
            and character:FindFirstChild("HumanoidRootPart")
            and character:FindFirstChild("RemoteEvent")
            and character:FindFirstChild("RemoteFunction")
            and p:FindFirstChildOfClass("Backpack")
    end,nil,label or "ready Character after respawn")
end

function Context:SkipStoryCreditsReset()
    self:Check()
    local eventAt=tonumber(self.storyCompletedRemoteAt)
    local confirmedAt=tonumber(self.creditsConfirmedAt)
    local startedAt=eventAt or confirmedAt
    if not startedAt or self.creditsResetDone then return false end

    local localPlayer=player()
    local oldCharacter=self.creditsCompletionCharacter
    local remaining=10-(os.clock()-startedAt)
    if not eventAt then
        self:Log("INFO","[CreditsSkip] Server completion event not captured; using newly confirmed and persisted final dialogue")
    end
    if remaining>0 then
        self:Log("INFO","[CreditsSkip] Waiting "..string.format("%.1f",remaining).."s before one reset")
        self:Wait(remaining)
    end
    self:Check()
    if self.storyFinalComplete~=true or self.storyPreviouslyCompleted~=true then
        self:Log("WARN","[CreditsSkip] Reset canceled because the final Storyline completion was not persisted")
        return false
    end

    local humanoid=oldCharacter and oldCharacter:FindFirstChildOfClass("Humanoid")
    if not oldCharacter or localPlayer.Character~=oldCharacter or not humanoid or humanoid.Health<=0 then
        self.creditsResetDone=true
        self:Log("INFO","[CreditsSkip] Character already changed or died; waiting for ready respawn without another reset")
        self:WaitForReadyCharacter("credits respawn",oldCharacter)
        self:Log("INFO","[CreditsSkip] Respawn confirmed; continuing progression")
        return true
    end

    self.creditsResetDone=true
    self:Log("INFO","[CreditsSkip] Ten seconds elapsed; requesting one character reset to skip the credits")
    local resetOk,resetErr=pcall(function()
        oldCharacter:BreakJoints()
    end)
    if not resetOk then
        resetOk,resetErr=pcall(function()
            humanoid.Health=0
            humanoid:ChangeState(Enum.HumanoidStateType.Dead)
        end)
    end
    if not resetOk then
        self.creditsResetDone=false
        self:Log("WARN","[CreditsSkip] Character reset request failed: "..tostring(resetErr))
        return false
    end

    local deadline=os.clock()+25
    local respawned=false
    while self:Active() and os.clock()<deadline do
        local newCharacter=localPlayer.Character
        local newHumanoid=newCharacter and newCharacter:FindFirstChildOfClass("Humanoid")
        if newCharacter and newCharacter~=oldCharacter and newCharacter.Parent
            and newHumanoid and newHumanoid.Health>0
            and newCharacter:FindFirstChild("HumanoidRootPart")
            and newCharacter:FindFirstChild("RemoteEvent")
            and newCharacter:FindFirstChild("RemoteFunction")
            and localPlayer:FindFirstChildOfClass("Backpack") then
            respawned=true
            break
        end
        self:Wait(0.1)
    end
    self:Check()
    if not respawned then
        self:Log("WARN","[CreditsSkip] Respawn not confirmed within 25s; no second reset will be attempted")
        local c=localPlayer.Character
        local h=c and c:FindFirstChildOfClass("Humanoid")
        if c~=oldCharacter or not h or h.Health<=0 then
            self:WaitForReadyCharacter("credits respawn",oldCharacter)
            self:Log("INFO","[CreditsSkip] Delayed respawn confirmed; continuing progression")
            return true
        end
        return false
    end

    self:Wait(0.5)
    self:Log("INFO","[CreditsSkip] Respawn confirmed; continuing the Vampire prestige route in the same server")
    return true
end

function Context:MarkStoryCompleted()
    self:Check()
    -- Do not reset when merely restoring or inferring completion from an old save.
    local freshFinal=self.storyFinalComplete==true and self.storyDiavoloDefeated==true
        and self.storyPreviouslyCompleted~=true
    local completionCharacter=player().Character
    local persisted,persistErr,record=self:SaveStoryRecord(function(r)
        r.source='Storyline #14'; r.index=14
        r.highestIndex=math.max(tonumber(r.highestIndex) or 0,14)
        r.highestSource='Storyline #14'
        r.completed=true; r.diavoloDefeated=true
    end)
    if not persisted then
        log('ERROR','[SessionResume] Final Storyline #14 dialogue closed, but story completion could not be saved: '..tostring(persistErr))
        return false
    end
    self.storySource='Storyline #14'
    self.storyHighWaterIndex=record.highestIndex
    self.storyResumeSource='Storyline #14'
    self.storyDiavoloDefeated=true
    self.storyPreviouslyCompleted=true
    self.storyFinalComplete=true
    log('INFO','[SessionResume] Storyline #14 completion confirmed and persisted for Prestige '..tostring(record.prestige)..'; main-story recovery is disabled for this cycle only.')
    local audit=modules and modules.RemoteAudit
    if audit then audit:Stage("AutoPrestige","STORY_COMPLETED",{source="Storyline #14",prestige=record.prestige}) end
    if freshFinal then
        self.creditsConfirmedAt=os.clock()
        self.creditsCompletionCharacter=completionCharacter
        self:SkipStoryCreditsReset()
    end
    return true
end

function Context:Consume(name)
    self:Check(); if self.pending or gui() then error('AP_RESULT_OR_DIALOGUE_PENDING',0) end
    if name~='Mysterious Arrow' and name~='Rokakaka' and name~='Requiem Arrow' then error('AP_ITEM_UNSUPPORTED',0) end
    local p=player(); local oldChar=p.Character; local before=stat('Stand')
    if before==nil then error('AP_STAND_UNAVAILABLE',0) end
    if name=='Mysterious Arrow' and before~='None' then error('AP_ARROW_REQUIRES_NONE',0) end
    local requiemExpected=name=='Requiem Arrow' and ({
        ['Star Platinum']='Star Platinum: The World',
        ['King Crimson']='King Crimson Requiem',
    })[before] or nil
    if name=='Requiem Arrow' and not requiemExpected then return false,'unsupported Requiem base Stand' end
    if name~='Mysterious Arrow' then
        local skin=self:Invoke(oldChar and oldChar:FindFirstChild('RemoteFunction'),'ReturnStandSkin','Stand')
        if skin~='None' then
            if requiemExpected then return false,'protected or unknown Stand skin' end
            error('AP_SKIN_PROTECTED_OR_UNKNOWN',0)
        end
        if p.Character~=oldChar or stat('Stand')~=before then error('AP_STATE_CHANGED',0) end
    end
    local limit=tonumber(modules.Config:Get('StandFarmPityLimit')) or 0
    local pity=tonumber(stat('PityCount'))
    if not pity or (limit>0 and pity>=limit) then
        if requiemExpected then return false,'protected or unknown pity state' end
        error('AP_PITY_PROTECTED_OR_UNKNOWN',0)
    end
    local tool,actualToolName=modules.Inventory:FindConsumableTool(name)
    if not tool then error('AP_ITEM_MISSING:'..name,0) end
    if requiemExpected or (name=='Mysterious Arrow' and self.worthy~=oldChar) then
        log('INFO','[Worthiness] Preparing Character skill before '..name)
        local learned=self:Invoke(oldChar:FindFirstChild('RemoteFunction'),'LearnSkill',{Skill='Worthiness',SkillTreeType='Character'})
        log('INFO','[Worthiness] LearnSkill returned: '..tostring(learned)..'; item result still requires confirmation')
        if learned==false then
            if requiemExpected then return false,'Worthiness request rejected; arrow not activated' end
            error('AP_WORTHINESS_REJECTED',0)
        end
        if p.Character~=oldChar or stat('Stand')~=before then
            if requiemExpected then return false,'Character or Stand changed during Worthiness' end
            error('AP_STATE_CHANGED',0)
        end
        self.worthy=oldChar
    end
    log('INFO','Using '..tostring(actualToolName or name)..' as '..name..' (normal/Redeemed alias)')
    self:Check()
    local hum=oldChar and oldChar:FindFirstChildOfClass('Humanoid')
    if not hum or hum.Health<=0 then error('AP_CHARACTER_NOT_READY',0) end
    hum:EquipTool(tool)
    if requiemExpected then
        local equipDeadline=os.clock()+3
        while tool.Parent~=oldChar and p.Character==oldChar and os.clock()<equipDeadline do self:Wait(0.1) end
        if tool.Parent~=oldChar or p.Character~=oldChar then return false,'Requiem equip not confirmed' end
    else
        self:Until(function() return tool.Parent==oldChar end,2,'equip '..name)
    end
    if name~='Mysterious Arrow' then
        local skin=self:Invoke(oldChar:FindFirstChild('RemoteFunction'),'ReturnStandSkin','Stand')
        if skin~='None' or p.Character~=oldChar or stat('Stand')~=before then
            if requiemExpected then return false,'skin or Stand state changed before activation' end
            error('AP_SKIN_OR_STATE_CHANGED',0)
        end
    end
    local function confirmed()
        local stand=stat('Stand')
        if requiemExpected then return stand==requiemExpected end
        if name=='Rokakaka' then return stand=='None' end
        return stand~=nil and stand~='None' and stand~=before
    end
    local latest=tonumber(stat('PityCount'))
    if not latest or (limit>0 and latest>=limit) then
        if requiemExpected then return false,'pity protected before activation' end
        error('AP_PITY_CHANGED_BEFORE_ACTIVATION',0)
    end
    if requiemExpected and (p.Character~=oldChar or tool.Parent~=oldChar or hum.Health<=0) then
        return false,'Requiem item or character no longer ready'
    end
    self.pending={name=name,confirmed=confirmed}
    self:Check(); tool:Activate() -- exactly once; never activate in a detection loop.
    local ok,reason=Dialogue:Drive(self,confirmed,name,requiemExpected~=nil)
    if not ok then
        self:Check()
        if requiemExpected then
            self.pending=nil
            log('WARN','[AutoRequiem] Expected '..requiemExpected..' not confirmed: '..tostring(reason)..'; no second activation')
            return false,reason
        end
        error('AP_CONSUME:'..tostring(reason),0)
    end
    self.pending=nil
    log('INFO',name..' confirmed by PlayerStats.Stand')
    if name=='Rokakaka' then
        self.pending={name='Rokakaka respawn',confirmed=function()
            local c=p.Character; local h=c and c:FindFirstChildOfClass('Humanoid')
            return c~=oldChar and c and c.Parent and h and h.Health>0
                and c:FindFirstChild('HumanoidRootPart') and c:FindFirstChild('RemoteFunction')
        end}
        self:Until(self.pending.confirmed,20,'NEW Character after Rokakaka')
        self:Wait(1); self.pending=nil; self.worthy=nil
        modules.Movement:TweenToSurface(CFrame.new(978,-42,-49), nil, 3.25)
    end
    return true
end
function Context:Collect(name,amount,sellableOnly)
    local inventory=modules.Inventory
    if (tonumber(inventory:GetMax(name)) or 0)<=0 then error('AP_ITEM_NAME_UNSUPPORTED:'..name,0) end
    amount=math.min(amount or 1,inventory:GetMax(name))
    local function count()
        if sellableOnly==true then return inventory:CountSellable(name) end
        return inventory:Count(name)
    end
    local completedCalls=0
    while completedCalls<amount do
        self:Check(); if count()>=amount then return true end
        self:WaitForReadyCharacter("restock character readiness")
        local ok,reason=modules.Farm:Restock(name,function() return self:Active() end,
            'prestige',amount,nil,sellableOnly==true and 'sellable' or nil)
        if ok then
            completedCalls=completedCalls+1
        else
            if reason=='AP_TRANSFER_REQUESTED' then error(CANCEL,0) end
            self:Check()
            if reason=='CHARACTER_DEAD' or reason=='CHARACTER_CHANGED' then
                self:Log("INFO","[RestockResume] "..tostring(reason).."; waiting for respawn before retrying "..name)
                self:WaitForReadyCharacter("restock respawn")
                self:Wait(0.5)
                self:Log("INFO","[RestockResume] Character ready; resuming "..name)
            else
                error('AP_RESTOCK:'..tostring(reason),0)
            end
        end
    end
    return count()>=amount
end
function Context:Sell()
    self:Check()
    if modules.Config:Get('AutoSell')~=true then error('AP_AUTOSELL_DISABLED',0) end
    local beforeMoney=modules.Inventory:GetMoney()
    self.selling=true
    local ok,reason=modules.Farm:PrestigeSell(function() return self:Active() end,function()
        return modules.Inventory:SellAll()
    end)
    self.selling=false
    self:Check(); if not ok then error('AP_SELL:'..tostring(reason),0) end
    self:Until(function() return modules.Inventory:GetMoney()>beforeMoney end,3,'Merchant money confirmation')
end
function Context:Log(level,message) log(level,message) end
function Runtime:CancelTransfer(ctx,id,reason)
    if ctx~=current or not ctx.transferPending then return false end
    ctx.transferPending=false
    ctx.preserveAutoPrestige=false
    ctx.pending=nil
    invalidateTransfer(id or ctx.transferId)
    for _,connection in ipairs(ctx.transferConnections or {}) do
        pcall(function() connection:Disconnect() end)
    end
    ctx.transferConnections={}
    local env=getgenv and getgenv() or _G
    if modules and modules.Config:Get('AutoPrestige')==true then env.AutoPrestigeEnabled=true end
    log('WARN','AutoPrestige server transfer failed; saved toggle retained and current runtime will retry: '..tostring(reason or 'teleport failed'))
    return true
end

function Runtime:HopAndResume(kind,item,count,required,ownerActive)
    return false, "Auto Prestige server transfers are disabled during safety maintenance"
    local ctx=current
    if not ctx or not ctx:Active() then return false,'AutoPrestige is not active' end
    if ctx.transferPending then return false,'AutoPrestige transfer already pending' end
    if modules.Config:Get('StayInPrivateServer')==true then
        return false,'Stay in Private Server is enabled'
    end
    if type(ownerActive)=='function' and not ownerActive() then
        return false,'Restock owner is no longer active'
    end
    if kind~='restock' and kind~='manual' then return false,'Invalid AutoPrestige transfer type' end

    local record={
        schema='WHITE_HUB_AUTOPRESTIGE_TRANSFER_V1',
        id=HttpService:GenerateGUID(false),
        created=os.time(),
        place=game.PlaceId,
        origin=tostring(game.JobId),
        destination='pending',
        kind=kind,
        item=tostring(item or (kind=='manual' and 'manual' or 'unknown')),
        count=math.floor(tonumber(count) or 0),
        required=math.floor(tonumber(required) or 0),
    }
    local failureReason=nil
    local transferConnections={}
    local localPlayer=player()
    local function disconnectLocal()
        for _,connection in ipairs(transferConnections) do
            pcall(function() connection:Disconnect() end)
        end
        table.clear(transferConnections)
    end
    local function onFailed(message)
        failureReason=tostring(message or 'Teleport failed')
        if ctx.transferPending then
            self:CancelTransfer(ctx,record.id,failureReason)
        end
    end
    pcall(function()
        local connection=localPlayer.OnTeleport:Connect(function(state)
            if state==Enum.TeleportState.Failed then
                onFailed('Player.OnTeleport reported Failed')
            elseif state==Enum.TeleportState.InProgress then
                log('INFO','AutoPrestige transfer entered Teleport InProgress; destination loader is queued')
                disconnectLocal()
                ctx.transferConnections={}
            end
        end)
        transferConnections[#transferConnections+1]=connection
    end)
    pcall(function()
        local connection=TeleportService.TeleportInitFailed:Connect(function(failedPlayer,result,description)
            if failedPlayer==localPlayer then
                onFailed(tostring(result)..': '..tostring(description))
            end
        end)
        transferConnections[#transferConnections+1]=connection
    end)

    local persisted=false
    local requested=modules.ServerHop:Hop(
        function()
            return ctx:Active() and not ctx.transferPending
                and (type(ownerActive)~='function' or ownerActive())
        end,
        function(destination)
            if failureReason or not ctx:Active()
                or (type(ownerActive)=='function' and not ownerActive()) then
                return false
            end
            record.destination=tostring(destination)
            local saved=modules.Config:SetMany({
                AutoPrestige=true,FarmEnabled=false,EventItemsFarmEnabled=false,
                QuestFarmEnabled=false,NPCFarmEnabled=false
            })
            if not saved then
                failureReason='AutoPrestige config could not be saved before teleport'
                return false
            end
            local ok,reason=issueTransfer(record)
            if not ok then failureReason=reason; return false end
            persisted=true
            return true
        end
    )

    if not requested or not persisted or failureReason then
        if persisted then invalidateTransfer(record.id) end
        disconnectLocal()
        return false,failureReason or 'No eligible different public server was found'
    end

    ctx.transferPending=true
    ctx.preserveAutoPrestige=true
    ctx.transferId=record.id
    ctx.transferConnections=transferConnections
    ctx.pending={
        name='server transfer for '..tostring(record.item),
        confirmed=function() return tostring(game.JobId)~=record.origin end
    }
    self:Stop('AutoPrestige transfer requested; resuming on destination server',true)
    return true,'AutoPrestige transfer requested'
end

function Context:Hop()
    self:Check()
    local ok,reason=Runtime:HopAndResume('manual','manual',0,0,function() return self:Active() end)
    if not ok then error('AP_TRANSFER_NOT_REQUESTED:'..tostring(reason),0) end
    error(CANCEL,0)
end
function Runtime:Watch()
    local env=getgenv and getgenv() or _G
    local runtime=env.__WhiteHubRuntimeId
    local nextStartAttemptAt=0
    local nextStartStatusAt=os.clock()+30
    local lastStartReason=nil
    while env.__WhiteHubRuntimeId==runtime do
        local enabled=env.AutoPrestigeEnabled==true and modules.Config:Get('AutoPrestige')==true
        if enabled and not (current and (current.running or current.transferPending))
            and os.clock()>=nextStartAttemptAt then
            local ok,reason=self:Start()
            if not ok then
                lastStartReason=tostring(reason)
                nextStartAttemptAt=os.clock()+1
                if os.clock()>=nextStartStatusAt then
                    nextStartStatusAt=os.clock()+30
                    log('INFO','AutoPrestige startup still waiting: '..lastStartReason..'; retrying without a timeout')
                end
            else
                lastStartReason=nil
                nextStartAttemptAt=0
                nextStartStatusAt=os.clock()+30
            end
        elseif not enabled and current and current.running
            and modules.Config:Get('AutoPrestige')~=true then
            self:Stop('Stopped by user')
        end
        nativeTask.wait(0.1)
    end
end
Runtime.Dialogue=Dialogue
function Runtime:Init(all)
    if all.TaskManager and type(all.TaskManager.Scope)=="function" then taskScope=all.TaskManager:Scope("AutoPrestigeRuntime") end
    Dialogue:Init()
    modules=all; registered=nil; current=nil; serial=0; lastPatchDiagnostic=nil
    local env=getgenv and getgenv() or _G
    local scope=env.__WhiteHubAPScope
    previous=type(scope)=="table" and scope.job==game.JobId and scope.place==game.PlaceId and scope or nil
    local arrival=claimArrivalTransfer()
    if arrival then
        local saved=modules.Config:SetMany({
            AutoPrestige=true,FarmEnabled=false,EventItemsFarmEnabled=false,
            QuestFarmEnabled=false,NPCFarmEnabled=false
        })
        if saved then
            log('INFO',('[SessionResume] Claimed one-use AutoPrestige transfer from %s; restock item=%s, inventory=%d/%d. Saved Auto Prestige ON.')
                :format(tostring(arrival.origin),tostring(arrival.item),tonumber(arrival.count) or 0,tonumber(arrival.required) or 0))
        else
            log('WARN','[SessionResume] Transfer arrived but Config could not be saved; AutoPrestige remains dependent on the existing config file.')
        end
    end
    log('INFO','Build AP-COMPAT-20261201-R20-REDEEMED-CONSUMABLE-ALIASES; redeemed Rokakaka/Arrow variants are usable')
    log('INFO','Build '..AP_RUNTIME_BUILD..'; Storyline checkpoint is scoped to the current Prestige cycle and restarts at every Prestige')
end
function Runtime:Register(callback) registered=callback end
function Runtime:Start()
    return false, "Auto Prestige automation is held during safety maintenance; use normal in-game progression"
    if modules and modules.AutoPrestigeUnavailable then return false,tostring(modules.AutoPrestigeUnavailable) end
    if not registered then return false,'Auto Prestige not registered yet' end
    if self:IsBusy() then return false,'Previous Auto Prestige work/result unresolved' end
    local s=modules.StandFarm:GetStatus()
    if modules.StandFarm:HasPendingWork() or s.running or s.pending_item or s.hopping or s.recovering or s.awaiting_transfer or gui() then return false,'Stand/dialogue pending' end
    if modules.Config:Get('StandFarmEnabled') or modules.Config:Get('NPCFarmEnabled') or modules.Config:Get('QuestFarmEnabled') then return false,'Disable other farms first' end
    if modules.Farm:IsBusy() or modules.CombatFarm:IsBusy() then return false,'Other farm operation pending; retry after it finishes' end
    serial=serial+1
    local env=getgenv and getgenv() or _G
    modules.Config:SetMany({AutoPrestige=true,FarmEnabled=false,QuestFarmEnabled=false,NPCFarmEnabled=false})
    env.AutoPrestigeEnabled=true
    current=setmetatable({id=serial,runtime=env.__WhiteHubRuntimeId,job=game.JobId,place=game.PlaceId,running=true,tasks=0,calls=0,
        connections={},objects={},reason='running'},Context)
    env.__WhiteHubAPScope=current
    local ctx=current
    ctx.Task={wait=function(seconds) return ctx:Wait(seconds) end,
        spawn=function(fn,...) return ctx:Spawn(fn,...) end}
    ctx:WatchStoryCompletion()
    -- Story state is scoped to the CURRENT Prestige cycle. If Prestige is not
    -- replicated yet this returns false and the story worker retries on its next tick.
    local cycleOk,cycleErr=pcall(function() return ctx:EnsureStoryCycle() end)
    if not cycleOk then log('WARN','[SessionResume] Could not load the Storyline cycle at Start: '..tostring(cycleErr)) end
    ctx:Spawn(function()
        registered(ctx)
        if ctx:Active() then self:Stop('completed') end
    end)
    return true
end
function Runtime:Stop(reason,preserveSavedToggle)
    local ctx=current
    local keepEnabled=preserveSavedToggle==true
    local keepTransfer=keepEnabled and ctx and ctx.transferPending==true and ctx.preserveAutoPrestige==true
    local wasActive=ctx and (ctx.running or ctx.tasks>0 or ctx.calls>0 or ctx.pending~=nil or ctx.transferPending==true)
    if wasActive then ctx.running=false; ctx.reason=reason or 'Stopped by user' end
    local env=getgenv and getgenv() or _G

    if not keepEnabled then
        if ctx and ctx.transferPending then
            self:CancelTransfer(ctx,ctx.transferId,'AutoPrestige stopped before transfer completed')
        else
            invalidateTransfer()
        end
        if not ctx or ctx.runtime==env.__WhiteHubRuntimeId then
            env.AutoPrestigeEnabled=false
            if modules then modules.Config:Set('AutoPrestige',false) end
        end
    else
        if keepTransfer then
            log('INFO','[SessionResume] Preserving Auto Prestige ON and one-use transfer intent for the destination server.')
        else
            invalidateTransfer()
            log('INFO','[SessionResume] Preserving saved Auto Prestige ON across runtime reload.')
        end
    end

    if wasActive then
        for _,c in ipairs(ctx.connections) do pcall(function() c:Disconnect() end) end; ctx.connections={}
        for _,o in ipairs(ctx.objects) do pcall(function() o:Destroy() end) end; ctx.objects={}
        if not keepTransfer then
            for _,connection in ipairs(ctx.transferConnections or {}) do
                pcall(function() connection:Disconnect() end)
            end
            ctx.transferConnections={}
        end
        -- CombatFarm may intentionally retain the Stand camera and keep Item Farm
        -- paused between credited Vampire kills. Always stop it when this AutoPrestige
        -- session ends, even if no target is active at this exact moment.
        local combat = modules and modules.CombatFarm
        if combat and type(combat.Stop) == "function" then
            local stopOk, stopErr = pcall(function()
                combat:Stop()
            end)
            if not stopOk then
                log('WARN','CombatFarm cleanup during AutoPrestige stop failed: '..tostring(stopErr))
            end
        end
        Dialogue:Restore()
        pcall(function()
            modules.Movement:SetNoclip(false)
            modules.Movement:ClearFocus()
            modules.Movement:FixCamera()
        end)
        log('INFO','Stopped: '..ctx.reason..'; pending tasks/results remain fenced')
    end
end
local function busy(ctx)
    if not ctx then return false end
    if ctx.pending and ctx.pending.confirmed then
        local ok,result=pcall(ctx.pending.confirmed)
        if ok and result and not gui() then ctx.pending=nil end
    end
    return ctx.running or ctx.tasks>0 or ctx.calls>0 or ctx.pending~=nil
end
function Runtime:IsBusy()
    if previous==current then previous=nil end
    if previous and busy(previous) then return true end
    previous=nil
    return busy(current)
end
function Runtime:GetStatus()
    return {running=current and (current.running or current.transferPending) or false,busy=self:IsBusy(),
        reason=current and current.reason or 'idle',pending=current and current.pending and current.pending.name,
        tasks=current and current.tasks or 0}
end
function Runtime:BuildStatus(parent,UI)
    local label=UI:AddLabel(parent,'Auto Prestige: idle')
    label.TextWrapped=true; label.Size=UDim2.new(1,-4,0,55)
    nativeTask.spawn(function()
        while label.Parent do
            local state=self:GetStatus()
            label.Text='Auto Prestige: '..tostring(state.reason)..' | pending: '..tostring(state.pending or 'none')
            UI:SetToggleValue('Auto Prestige',state.running)
            nativeTask.wait(1)
        end
    end)
end
function Runtime:Destroy()
    local preserve=modules and modules.Config and modules.Config:Get('AutoPrestige')==true
    self:Stop('runtime replaced',preserve)
    Dialogue:Restore()
end
return Runtime
