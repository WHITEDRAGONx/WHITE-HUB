do
-- BEGIN CommunityFeatures.lua; original module body retained.
-- WHITE HUB V5 SILVER - community features (opt-in / fail closed)
-- Independent of Inventory, Merchant Zero Delay, XenonLock and external diagnostic modules.
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local VirtualUser = game:GetService("VirtualUser")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Player = Players.LocalPlayer

local Community = {}
local modules, config, logger
local pilot, afkConnection = nil, nil
local connections = {}
local enabled = true
local function log(level, message)
    if logger then pcall(logger.Write, logger, level, "Community", tostring(message)) end
end
local function disconnect(connection)
    if connection then pcall(function() connection:Disconnect() end) end
end
local function activeWorkers()
    if not config then return true end
    for _, name in ipairs({"FarmEnabled", "EventItemsFarmEnabled", "StandFarmEnabled", "QuestFarmEnabled", "NPCFarmEnabled", "AutoPrestige"}) do
        if config:Get(name) == true then return true, name end
    end
    if modules and modules.Farm and modules.Farm.IsBusy and modules.Farm:IsBusy() then
        return true, "Farm busy"
    end
    if modules and modules.AutoPrestigeRuntime and modules.AutoPrestigeRuntime:IsBusy() then
        return true, "Prestige busy"
    end
    return false
end
local function charParts()
    local c = Player.Character
    local h = c and c:FindFirstChildOfClass("Humanoid")
    local hrp = c and c:FindFirstChild("HumanoidRootPart")
    return c, h, hrp
end
local function probe(text)
    local matches = {}
    for _, root in ipairs({workspace:FindFirstChild("Dialogues"),
        ReplicatedStorage:FindFirstChild("NewDialogue"), ReplicatedStorage:FindFirstChild("Dialogue")}) do
        if root then
            local count = 0
            for _, obj in ipairs(root:GetDescendants()) do
                local n = obj.Name:lower()
                if n:find(text, 1, true) or
                    (text == "halloween" and (n:find("candy",1,true) or n:find("jack",1,true))) then
                    local path = obj:GetFullName()
                    if #path > 180 then path = path:sub(1,180) end
                    matches[#matches+1] = path
                    if #matches >= 12 then return matches end
                end
                count = count + 1
                if count >= 1200 then break end
            end
        end
    end
    return matches
end
local function candyCounts()
    local counts = {["Yellow Candy"]=0, ["Blue Candy"]=0, ["Green Candy"]=0, ["Red Candy"]=0}
    local sources = {Player:FindFirstChild("Backpack"), Player.Character}
    for _,root in ipairs(sources) do
        if root then
            for _,entry in ipairs(root:GetChildren()) do
                if counts[entry.Name]~=nil and entry:IsA("Tool") then
                    counts[entry.Name]=counts[entry.Name]+1
                end
            end
        end
    end
    return counts
end
function Community:ScanCandy()
    local found=candyCounts()
    local messages={}
    for _,name in ipairs({"Yellow Candy","Blue Candy","Green Candy","Red Candy"}) do
        messages[#messages+1]=name..": "..tostring(found[name])
    end
    local summary=table.concat(messages," | ")
    log("INFO", "[Halloween][Inventory] "..summary)
    return true,summary.." (Backpack + equipped only)"
end
function Community:ScanEvent()
    local found=probe("halloween")
    local candy=candyCounts()
    if #found == 0 then
        log("WARN","[Halloween] No loaded Halloween/Jack dialogue found. Exchange will require actual Jack dialogue.")
    else
        log("INFO", "[Halloween] Candidate nodes: " .. table.concat(found, " | "))
    end
    log("INFO",("[Halloween] Candy tools: Yellow=%d Blue=%d Green=%d Red=%d"):format(
        candy["Yellow Candy"],candy["Blue Candy"],candy["Green Candy"],candy["Red Candy"]))
    return #found>0,
        ("Event nodes: %d. Candy found: %d. Interact with Jack, then INSPECT EVENT DIALOGUE."):format(
        #found,candy["Yellow Candy"]+candy["Blue Candy"]+candy["Green Candy"]+candy["Red Candy"])
end
-- Inspect only the currently open game dialogue. We do not press buttons,
-- buy rewards or reveal private arguments; this supplies verified labels for a later release.
function Community:InspectEventDialogue()
    local pg = Player:FindFirstChild("PlayerGui")
    local gui = pg and pg:FindFirstChild("DialogueGui")
    if not gui then return false, "Open Jack's dialogue first, then inspect it." end
    local names = {}
    for _, d in ipairs(gui:GetDescendants()) do
        if d:IsA("TextButton") or d:IsA("TextLabel") then
            local textValue = tostring(d.Text or ""):gsub("[\\r\\n]", " ")
            if #textValue>0 then names[#names+1] = d.Name .. ":" .. textValue:sub(1,110) end
            if #names>=35 then break end
        end
    end
    log("INFO", "[Halloween][Dialogue] "..table.concat(names, " | "))
    -- Option names / visible state are needed to reconstruct the current
    -- event quest dialog safely. No callbacks are invoked by this inspector.
    for _,obj in ipairs(gui:GetDescendants()) do
        if obj.Name:match("^Option%d+$") then
            local labelText={}
            for _,label in ipairs(obj:GetDescendants()) do
                if (label:IsA("TextButton") or label:IsA("TextLabel")) and label.Text~="" then
                    labelText[#labelText+1]=label.Text:sub(1,140)
                end
                if #labelText>=8 then break end
            end
            log("INFO",("[Halloween][Option] %s visible=%s text=%s"):format(
                obj.Name,tostring(obj:IsA("GuiObject") and obj.Visible),
                table.concat(labelText," / ")))
        end
    end
    return true, "Event dialogue inspected (labels logged); no options clicked."
end
-- Read-only Story/NPC analyzer for Auto Prestige diagnosis.
-- Captures streamed quest NPCs, prompts, dialogue definitions and live UI changes.
-- It never fires remotes, clicks options, or changes quest state.
function Community:WatchStoryAnalyzer(seconds)
    if self._storyWatchActive then return false, "Story Analyzer capture is already running." end
    self._storyWatchActive = true
    local duration = math.clamp(tonumber(seconds) or 30, 5, 60)
    local expires = tick() + duration
    local function safePath(obj)
        local ok, path = pcall(function() return obj:GetFullName() end)
        return (ok and path or tostring(obj.Name)):sub(1, 180)
    end
    local function logTree(root, tag, predicate, limit)
        if not root then
            log("INFO", "[StoryAnalyzer]["..tag.."] root missing")
            return
        end
        local count = 0
        for _, obj in ipairs(root:GetDescendants()) do
            if predicate(obj) then
                local detail = obj.ClassName.." "..safePath(obj)
                if obj:IsA("ProximityPrompt") then
                    detail = detail .. (" enabled=%s action=%s object=%s distance=%s"):format(
                        tostring(obj.Enabled), tostring(obj.ActionText), tostring(obj.ObjectText),
                        tostring(obj.MaxActivationDistance))
                end
                local attrs = {}
                for key, value in pairs(obj:GetAttributes()) do
                    attrs[#attrs+1] = tostring(key).."="..tostring(value):sub(1,100)
                    if #attrs >= 8 then break end
                end
                if #attrs > 0 then detail = detail.." attrs={"..table.concat(attrs,",").."}" end
                log("INFO", "[StoryAnalyzer]["..tag.."] "..detail)
                count = count + 1
                if count >= limit then break end
            end
        end
        log("INFO", "[StoryAnalyzer]["..tag.."] listed="..tostring(count))
    end
    log("INFO", "[StoryAnalyzer] Started "..tostring(duration).."s read-only capture. Walk near/interact with Giorno and click dialogue choices normally.")
    local worldDialogues = workspace:FindFirstChild("Dialogues")
    logTree(worldDialogues, "WorldNPC", function(obj)
        return obj:IsA("Model") or obj:IsA("ProximityPrompt") or obj:IsA("ClickDetector")
            or obj:IsA("RemoteEvent") or obj:IsA("RemoteFunction")
    end, 100)
    for _, rootName in ipairs({"NewDialogue", "Dialogue"}) do
        local root = ReplicatedStorage:FindFirstChild(rootName)
        logTree(root, "Definition", function(obj)
            local n = obj.Name:lower()
            return n:find("giorno",1,true) or n:find("storyline",1,true)
                or n:find("dialogue",1,true) or n:find("security",1,true)
                or obj:IsA("ProximityPrompt")
        end, 80)
    end
    local pg = Player:FindFirstChild("PlayerGui")
    local questPanel = pg and pg:FindFirstChild("Quests", true)
    logTree(questPanel, "QuestUI", function(obj)
        return obj:IsA("GuiObject") or obj:IsA("UIListLayout")
            or obj:IsA("StringValue") or obj:IsA("ObjectValue")
    end, 70)
    local lastSignature, captured = nil, 0
    while self._storyWatchActive and enabled and tick() < expires do
        pg = Player:FindFirstChild("PlayerGui")
        local gui = pg and pg:FindFirstChild("DialogueGui")
        local entries = {}
        if gui then
            entries[#entries+1] = "guiEnabled="..tostring(gui:IsA("ScreenGui") and gui.Enabled)
            for _, obj in ipairs(gui:GetDescendants()) do
                if obj:IsA("TextLabel") or obj:IsA("TextButton") or obj:IsA("TextBox") then
                    local textValue = tostring(obj.Text or ""):gsub("[%c]", " "):sub(1,180)
                    if textValue ~= "" then
                        entries[#entries+1] = obj.ClassName..":"..obj.Name
                            ..":visible="..tostring(obj:IsA("GuiObject") and obj.Visible)
                            ..":text="..textValue
                    end
                elseif obj.Name:match("^Option%d+$") and obj:IsA("GuiObject") then
                    entries[#entries+1] = "OPTION:"..obj.Name..":visible="..tostring(obj.Visible)
                end
                if #entries >= 45 then break end
            end
        else
            entries[1] = "DialogueGui closed"
        end
        local currentQuestPanel = pg and pg:FindFirstChild("Quests", true)
        for _, obj in ipairs(currentQuestPanel and currentQuestPanel:GetChildren() or {}) do
            if not obj:IsA("UIListLayout") and not obj:IsA("UIPadding") then
                entries[#entries+1] = "QuestEntry:"..obj.Name
                for _, child in ipairs(obj:GetDescendants()) do
                    if child:IsA("TextLabel") or child:IsA("TextButton") then
                        local t = tostring(child.Text or ""):gsub("[%c]", " "):sub(1,140)
                        if t ~= "" then entries[#entries+1] = "QuestText:"..child.Name.."="..t end
                        if #entries >= 60 then break end
                    end
                end
            end
            if #entries >= 60 then break end
        end
        local signature = table.concat(entries, " | ")
        if signature ~= lastSignature then
            captured = captured + 1
            log("INFO", "[StoryAnalyzer][State "..captured.."] "..signature:sub(1,5000))
            lastSignature = signature
        end
        task.wait(0.25)
    end
    self._storyWatchActive = false
    log("INFO", "[StoryAnalyzer] Finished. Distinct UI states captured="..tostring(captured).."; no remotes fired and no options clicked.")
    return true, "Story capture finished; copy [StoryAnalyzer] lines from Console."
end

-- Timed, read-only discovery recorder. The user clicks Jack's options
-- normally while this watches *only* YBA's DialogueGui; no remote arguments,
-- purchases, or callbacks are fired by this feature.
function Community:WatchEventDialogue(seconds)
    if self._eventWatchActive then return false, "Jack dialogue capture is already running." end
    self._eventWatchActive=true
    local duration=math.clamp(tonumber(seconds) or 30,5,45)
    local expires=tick()+duration
    local lastSignature=nil
    local captured=0
    log("INFO","[Halloween][Watch] Started "..tostring(duration).."s capture. Interact with Jack; open turn-in (Option2) and points shop (Option3) manually.")
    while self._eventWatchActive and enabled and tick()<expires do
        local pg=Player:FindFirstChild("PlayerGui")
        local gui=pg and pg:FindFirstChild("DialogueGui")
        local entries={}
        if gui then
            for _,obj in ipairs(gui:GetDescendants()) do
                if obj.Name:match("^Option%d+$") and obj:IsA("GuiObject") and obj.Visible then
                    local fragments={}
                    for _,d in ipairs(obj:GetDescendants()) do
                        if (d:IsA("TextButton") or d:IsA("TextLabel")) and d.Text~="" then
                            local t=tostring(d.Text):gsub("[%c]"," "):sub(1,145)
                            if not table.find(fragments,t) then
                                fragments[#fragments+1]=t
                            end
                        end
                        if #fragments>=3 then break end
                    end
                    if #fragments>0 then
                        entries[#entries+1]=obj.Name.."="..table.concat(fragments," / ")
                    end
                end
                if #entries>=14 then break end
            end
            -- Reward pages often expose point balances in labels, not options.
            local extra=0
            for _,obj in ipairs(gui:GetDescendants()) do
                if obj:IsA("TextLabel") and obj.Visible then
                    local t=tostring(obj.Text or ""):gsub("[%c]"," "):sub(1,115)
                    local lower=t:lower()
                    if #t>3 and (lower:find("candy",1,true) or lower:find("point",1,true)
                        or lower:find("redeem",1,true) or lower:find("cost",1,true)) then
                        local tag="Info="..t
                        if not table.find(entries,tag) then
                            entries[#entries+1]=tag
                            extra=extra+1
                        end
                    end
                end
                if extra>=7 or #entries>=20 then break end
            end
        end
        table.sort(entries)
        local snapshot=gui and (#entries>0 and table.concat(entries," | ") or "Dialogue open; no visible options yet") or "Dialogue closed"
        if snapshot~=lastSignature then
            captured=captured+1
            log("INFO","[Halloween][Watch] state="..captured.." "..snapshot:sub(1,1800))
            lastSignature=snapshot
        end
        task.wait(0.28)
    end
    self._eventWatchActive=false
    log("INFO","[Halloween][Watch] Finished: "..captured.." distinct dialogue states captured. No purchases or candy turn-ins triggered by scanner.")
    return true, "Captured "..captured.." event dialogue states; copy the Console log."
end

function Community:OpenHalloweenDialogue()
    return false, "Open Jack dialogue through normal in-game interaction; scripted PromptTriggered is disabled"
    local dlg = ReplicatedStorage:FindFirstChild("NewDialogue")
    local npc = dlg and dlg:FindFirstChild("Halloween Event")
    local c = Player.Character
    local remote = c and c:FindFirstChild("RemoteEvent")
    if not npc or not remote then return false,"Current Halloween event dialogue is not available." end
    local ok, err = pcall(function() remote:FireServer("PromptTriggered", npc) end)
    if not ok then log("WARN", "[Halloween] "..tostring(err)); return false,"Event dialogue request failed" end
    log("INFO","[Halloween] Opened NPC dialogue only; no candy or money spent.")
    return true,"Halloween dialogue requested. Select an option manually."
end
-- Physics-based Stand Pilot: camera-relative Stand input + a collision-aware body tether.
-- No root CFrame loop, no Anchored body, no CanCollide changes, and no noclip pass.
-- Physics-preserving Stand Pilot. Keep YBA's native StandAttach constraints active;
-- raise only its character-side target so the Stand stays 35 studs above the player.
function Community:StopPilot()
    local state=pilot
    if not state then
        if self._pilotStarting then
            self._pilotStartCancelled=true
            return true,"Pilot activation cancelled."
        end
        return false,"Pilot not running"
    end

    pilot=nil
    for _,key in ipairs({"move","jump","bodyJump","respawn","unsummon","standGone","animation","running","stateChanged"}) do
        disconnect(state[key])
    end

    -- Remove the suspension force before moving the player back to a safe spot.
    if state.bodyFollow and state.bodyFollow.Parent then
        pcall(function() state.bodyFollow:Destroy() end)
    end
    if state.bodyAttachment and state.bodyAttachment.Parent then
        pcall(function() state.bodyAttachment:Destroy() end)
    end

    local currentCharacter=Player.Character==state.char
    local characterAlive=currentCharacter and state.hum and state.hum.Parent and state.hum.Health>0
    if state.hrp and state.hrp.Parent then
        pcall(function()
            if currentCharacter then
                local destination=state.originalBodyCFrame
                local standFrame=characterAlive and state.lastSafeStandCFrame or nil
                if standFrame then
                    local candidate=standFrame+Vector3.new(0,3,0)
                    local distance=(candidate.Position-state.originalBodyCFrame.Position).Magnitude
                    if candidate.Position.Y>(state.safeFloorY or -math.huge) and distance<=5000 then
                        destination=candidate
                    end
                end
                state.hrp.Anchored=false
                local movement = modules and modules.Movement
                local moved,moveReason = movement and movement:TweenToSurface(destination, nil, 3.25)
                if not moved then
                    log("WARN","[Pilot][Tween] Could not restore the visible player position: "..tostring(moveReason or "Movement service unavailable"))
                end
                state.hrp.AssemblyLinearVelocity=Vector3.zero
                state.hrp.AssemblyAngularVelocity=Vector3.zero
            end
            state.hrp.Anchored=state.originalBodyAnchored
        end)
    end

    -- Restore player collision/touch and Stand contact/anchoring exactly as captured.
    for part,previous in pairs(state.playerParts or {}) do
        if part and part.Parent then
            pcall(function()
                part.CanCollide=previous.CanCollide
                part.CanTouch=previous.CanTouch
                part.CanQuery=previous.CanQuery
            end)
        end
    end
    for part,previous in pairs(state.standParts or {}) do
        if part and part.Parent then
            pcall(function()
                part.CanCollide=previous.CanCollide
                part.Anchored=previous.Anchored
            end)
        end
    end
    for object,previous in pairs(state.constraints or {}) do
        if object and object.Parent then
            pcall(function() object.Enabled=previous end)
        end
    end

    local standHumanoid=state.controller
    if standHumanoid and standHumanoid.Parent then
        pcall(function()
            standHumanoid.WalkSpeed=state.standWalkSpeed
            standHumanoid.JumpPower=state.standJumpPower
            standHumanoid.JumpHeight=state.standJumpHeight
            standHumanoid.AutoRotate=state.standAutoRotate
            standHumanoid.PlatformStand=state.standPlatformStand
        end)
    end

    if state.focus and state.focus.Parent then
        if state.createdFocus then
            pcall(function() state.focus:Destroy() end)
        else
            pcall(function() state.focus.Value=state.oldFocus end)
        end
    end

    local camera=workspace.CurrentCamera
    if camera and camera==state.camera then
        pcall(function()
            if characterAlive then
                camera.CameraType=state.originalCameraType
                camera.CameraSubject=state.originalSubject
            else
                local current=Player.Character
                local currentHumanoid=current and current:FindFirstChildOfClass("Humanoid")
                camera.CameraType=Enum.CameraType.Custom
                if currentHumanoid then camera.CameraSubject=currentHumanoid end
            end
        end)
    end

    if self._pilotUI and self._pilotUI.SetToggleValue then
        pcall(function() self._pilotUI:SetToggleValue("Stand Pilot",false) end)
    end
    log("INFO","[Pilot] Stopped; suspension tether removed and original player/Stand physics restored.")
    return true,"Stand Pilot OFF. Player and Stand physics restored."
end

function Community:IsPiloting()
    return pilot~=nil or self._pilotStarting==true
end

function Community:StartPilot()
    return false, "Stand Pilot changes character collision/physics and is disabled during safety maintenance"
    if pilot or self._pilotStarting then
        return false,"Stand Pilot is already starting or active"
    end
    local busy,name=activeWorkers()
    if busy then return false,"Disable other farms first: "..tostring(name) end

    local c,h,hrp=charParts()
    if not c or not h or not hrp or h.Health<=0 then
        return false,"Character not ready"
    end
    if hrp.Anchored then
        return false,"Player root is already anchored; Pilot will not take movement ownership."
    end

    self._pilotStarting=true
    self._pilotStartCancelled=false
    local function abort(reason)
        self._pilotStarting=false
        self._pilotStartCancelled=false
        return false,reason
    end

    local stand=c:FindFirstChild("StandMorph")
    if not stand then
        local inv=modules and modules.Inventory
        if not inv or type(inv.SetStandSummoned)~="function" then
            return abort("Shared verified Stand summon controller is unavailable.")
        end
        local requested,requestInfo=inv:SetStandSummoned(true,c,function()
            return Player.Character==c and not self._pilotStartCancelled
        end)
        if not requested then
            return abort("Could not confirm Stand summon: "..tostring(requestInfo))
        end
        local deadline=os.clock()+3
        repeat
            if Player.Character~=c then break end
            stand=c:FindFirstChild("StandMorph")
            if stand then break end
            task.wait(0.05)
        until os.clock()>=deadline
    end

    if self._pilotStartCancelled then return abort("Pilot activation cancelled.") end
    if Player.Character~=c then return abort("Character changed while summoning Stand.") end
    if not stand or not stand:IsDescendantOf(c) then
        return abort("Stand did not summon; no character movement was changed.")
    end

    local controller=stand:FindFirstChild("AnimationController")
        or stand:WaitForChild("AnimationController",2)
    if not controller or not controller:IsA("Humanoid") then
        return abort("StandMorph.AnimationController (Humanoid) was not found.")
    end

    local root=stand:FindFirstChild("HumanoidRootPart") or stand.PrimaryPart
    if not root then root=stand:WaitForChild("HumanoidRootPart",2) end
    if not root or not root:IsA("BasePart") or not root:IsDescendantOf(c) then
        return abort("Stand root unavailable; Pilot remains OFF.")
    end
    if root.Anchored then
        return abort("Stand root is already anchored; Pilot will not fight another movement owner.")
    end

    local attach=root:FindFirstChild("StandAttach") or root:WaitForChild("StandAttach",2)
    if not attach then return abort("StandAttach not found; Pilot remains OFF.") end

    local constraints={}
    local alignPositions={}
    local alignOrientations={}
    for _,child in ipairs(attach:GetDescendants()) do
        if child:IsA("AlignPosition") then
            constraints[child]=child.Enabled
            alignPositions[#alignPositions+1]=child
        elseif child:IsA("AlignOrientation") then
            constraints[child]=child.Enabled
            alignOrientations[#alignOrientations+1]=child
        end
    end
    if #alignPositions~=1 or #alignOrientations==0 then
        return abort("Expected native StandAttach AlignPosition and AlignOrientation; Pilot remains OFF.")
    end

    local camera=workspace.CurrentCamera
    if not camera then return abort("Camera not ready.") end

    local bodyOffset=35
    local safeFloorY=workspace.FallenPartsDestroyHeight+80
    if root.Position.Y-bodyOffset<=safeFloorY then
        return abort("Not enough safe vertical space for the 35-stud player tether; Pilot was not started.")
    end

    for _,name in ipairs({"WhiteHubPilotBodyAttachment","WhiteHubPilotBodyFollow"}) do
        if c:FindFirstChild(name,true) then
            return abort("A previous Pilot suspension object remains ("..name.."); reload before retrying.")
        end
    end

    local focus=c:FindFirstChild("FocusCam")
    local createdFocus=false
    local previousFocus=focus and focus.Value or nil
    if not focus then
        focus=Instance.new("ObjectValue")
        focus.Name="FocusCam"
        focus.Parent=c
        createdFocus=true
    end

    local animator=controller:FindFirstChildOfClass("Animator")
        or controller:WaitForChild("Animator",1)
    local animateDriver=stand:FindFirstChild("Animate",true)
    local animationCount=0
    for _,item in ipairs(stand:GetDescendants()) do
        if item:IsA("Animation") then animationCount=animationCount+1 end
    end

    local state={
        char=c,stand=stand,root=root,controller=controller,hrp=hrp,hum=h,
        focus=focus,createdFocus=createdFocus,oldFocus=previousFocus,
        constraints=constraints,playerParts={},standParts={},
        camera=camera,originalCameraType=camera.CameraType,
        originalSubject=camera.CameraSubject,
        originalBodyCFrame=hrp.CFrame,originalBodyAnchored=hrp.Anchored,
        standWalkSpeed=controller.WalkSpeed,
        standJumpPower=controller.JumpPower,
        standJumpHeight=controller.JumpHeight,
        standAutoRotate=controller.AutoRotate,
        standPlatformStand=controller.PlatformStand,
        bodyOffset=bodyOffset,safeFloorY=safeFloorY,
        lastSafeStandCFrame=root.CFrame,
        animator=animator,animateDriver=animateDriver,animationCount=animationCount,
        lastJumpAt=0,walkReported=false,
    }
    pilot=state
    self._pilotStarting=false
    self._pilotStartCancelled=false

    local setupOk,setupError=pcall(function()
        -- Detach the Stand spatially from the underground player. Keep the
        -- constraints' original states in state and restore them on every exit.
        for object in pairs(constraints) do object.Enabled=false end

        -- The player is suspended below the Stand by a strong physics constraint.
        -- It is not anchored or moved by CFrame while Pilot is active.
        for _,part in ipairs(c:GetDescendants()) do
            if part:IsA("BasePart") and not part:IsDescendantOf(stand) then
                state.playerParts[part]={
                    CanCollide=part.CanCollide,
                    CanTouch=part.CanTouch,
                    CanQuery=part.CanQuery,
                }
                part.CanCollide=false
                part.CanTouch=false
                part.CanQuery=false
            end
        end

        -- Make the Stand rig independently physical. Only its lower visible rig
        -- parts become floor-contact parts; root/effects/accessories are excluded.
        local boxCFrame,boxSize=stand:GetBoundingBox()
        local bottomY=boxCFrame.Position.Y-boxSize.Y/2
        local contactLimit=bottomY+math.max(1,boxSize.Y*0.38)
        local contactParts={}
        local lowestPart=nil
        local lowestBottom=math.huge

        local function insideAccessory(part)
            local node=part.Parent
            while node and node~=stand do
                if node:IsA("Accessory") then return true end
                node=node.Parent
            end
            return false
        end

        for _,part in ipairs(stand:GetDescendants()) do
            if part:IsA("BasePart") and not insideAccessory(part) then
                state.standParts[part]={
                    CanCollide=part.CanCollide,
                    Anchored=part.Anchored,
                }
                part.Anchored=false

                if part~=root and part.Transparency<0.95 and part.Size.Magnitude>0.6 then
                    local partBottom=part.Position.Y-part.Size.Y/2
                    if partBottom<lowestBottom then
                        lowestBottom=partBottom
                        lowestPart=part
                    end
                    if partBottom<=contactLimit then
                        contactParts[#contactParts+1]=part
                    end
                end
            end
        end

        if #contactParts==0 and lowestPart then
            contactParts[1]=lowestPart
        end
        if #contactParts==0 then
            error("No visible lower Stand body part was found for ground contact; Pilot refused to fake physical contact.")
        end

        local contactNames={}
        for _,part in ipairs(contactParts) do
            part.CanCollide=true
            contactNames[#contactNames+1]=part.Name.."@"..tostring(part.CollisionGroup)
        end
        for part in pairs(state.standParts) do
            if part~=root and not table.find(contactParts,part) then
                part.CanCollide=false
            elseif part==root then
                part.CanCollide=false
            end
        end

        -- Do not let the player Humanoid fight Stand movement. Its movement input
        -- is still read below and forwarded to the Stand Humanoid.
        controller.PlatformStand=false
        controller.AutoRotate=true
        if controller.WalkSpeed<=0 then
            controller.WalkSpeed=math.max(16,h.WalkSpeed or 16)
        end
        if controller.UseJumpPower then
            if controller.JumpPower<=0 then controller.JumpPower=50 end
        elseif controller.JumpHeight<=0 then
            controller.JumpHeight=7.2
        end

        local bodyAttachment=Instance.new("Attachment")
        bodyAttachment.Name="WhiteHubPilotBodyAttachment"
        bodyAttachment.Position=Vector3.zero
        bodyAttachment.Parent=hrp
        state.bodyAttachment=bodyAttachment

        local follow=Instance.new("AlignPosition")
        follow.Name="WhiteHubPilotBodyFollow"
        follow.Mode=Enum.PositionAlignmentMode.OneAttachment
        follow.Attachment0=bodyAttachment
        follow.ApplyAtCenterOfMass=true
        follow.ReactionForceEnabled=false
        follow.RigidityEnabled=false
        follow.MaxForce=10000000
        follow.MaxVelocity=500
        follow.Responsiveness=100
        pcall(function() follow.ForceLimitMode=Enum.ForceLimitMode.Magnitude end)
        follow.Position=root.Position-Vector3.new(0,bodyOffset,0)
        follow.Parent=hrp
        state.bodyFollow=follow

        focus.Value=controller
        pcall(function() controller:ChangeState(Enum.HumanoidStateType.Running) end)

        local function jumpStand()
            if pilot~=state or not controller.Parent then return end
            local now=os.clock()
            if now-state.lastJumpAt<0.28 then return end
            state.lastJumpAt=now
            pcall(function()
                controller.Jump=true
                controller:ChangeState(Enum.HumanoidStateType.Jumping)
            end)
        end

        state.jump=UIS.JumpRequest:Connect(jumpStand)
        state.bodyJump=h:GetPropertyChangedSignal("Jump"):Connect(function()
            if h.Jump then jumpStand() end
        end)
        state.respawn=Player.CharacterAdded:Connect(function()
            self:StopPilot()
        end)

        local summoned=c:FindFirstChild("SummonedStand")
        if summoned and summoned:IsA("BoolValue") then
            state.unsummon=summoned:GetPropertyChangedSignal("Value"):Connect(function()
                if not summoned.Value then self:StopPilot() end
            end)
        end
        state.standGone=stand.AncestryChanged:Connect(function()
            if pilot==state and not stand:IsDescendantOf(c) then self:StopPilot() end
        end)

        if animator then
            state.animation=animator.AnimationPlayed:Connect(function(track)
                local animation=track and track.Animation
                local animationName=animation and animation.Name or (track and track.Name) or "unknown"
                log("INFO","[Pilot][Animation] Started "..tostring(animationName)..
                    " | id="..tostring(animation and animation.AnimationId or "unknown"))
            end)
        end
        state.running=controller.Running:Connect(function(speed)
            if speed>0.5 and not state.walkReported then
                state.walkReported=true
                log("INFO","[Pilot] Stand controller reports movement speed="..string.format("%.1f",speed))
            elseif speed<=0.1 then
                state.walkReported=false
            end
        end)
        state.stateChanged=controller.StateChanged:Connect(function(_,newState)
            if newState==Enum.HumanoidStateType.Jumping or newState==Enum.HumanoidStateType.Landed then
                log("INFO","[Pilot] Stand state="..tostring(newState))
            end
        end)

        state.move=RunService.Heartbeat:Connect(function()
            if pilot~=state then return end
            if Player.Character~=c or not root:IsDescendantOf(c)
                or not controller:IsDescendantOf(stand)
                or h.Health<=0 or not hrp.Parent
                or not follow.Parent or not follow.Enabled
                or root.Anchored
                or (summoned and summoned:IsA("BoolValue") and not summoned.Value) then
                self:StopPilot()
                return
            end

            local workerBusy,workerName=activeWorkers()
            if workerBusy then
                log("WARN","[Pilot] Movement ownership changed ("..tostring(workerName).."); stopping safely.")
                self:StopPilot()
                return
            end

            local targetPosition=root.Position-Vector3.new(0,bodyOffset,0)
            if targetPosition.Y<=safeFloorY then
                log("WARN","[Pilot] Underground follower reached the safe height limit; stopping before void destruction.")
                self:StopPilot()
                return
            end

            local currentCamera=workspace.CurrentCamera
            if not currentCamera then
                self:StopPilot()
                return
            end

            local moved,moveError=pcall(function()
                local direction=h.MoveDirection
                if direction.Magnitude<0.05 and not UIS.TouchEnabled then
                    local f=Vector3.new(currentCamera.CFrame.LookVector.X,0,currentCamera.CFrame.LookVector.Z)
                    local r=Vector3.new(currentCamera.CFrame.RightVector.X,0,currentCamera.CFrame.RightVector.Z)
                    if f.Magnitude>0.05 and r.Magnitude>0.05 then
                        f=f.Unit
                        r=r.Unit
                        direction=(UIS:IsKeyDown(Enum.KeyCode.W) and f or Vector3.zero)
                            -(UIS:IsKeyDown(Enum.KeyCode.S) and f or Vector3.zero)
                            +(UIS:IsKeyDown(Enum.KeyCode.D) and r or Vector3.zero)
                            -(UIS:IsKeyDown(Enum.KeyCode.A) and r or Vector3.zero)
                    end
                end

                local cameraRelative=currentCamera.CFrame:VectorToObjectSpace(direction)
                controller:Move(cameraRelative,true)
                follow.Position=targetPosition
                state.lastSafeStandCFrame=root.CFrame
            end)
            if not moved and pilot==state then
                log("WARN","[Pilot] Stand movement/suspension update failed; restoring safely: "..tostring(moveError))
                self:StopPilot()
            end
        end)

        state.lastStandContactNames=contactNames
    end)

    if not setupOk then
        if pilot==state then self:StopPilot() end
        self._pilotStarting=false
        return false,"Pilot setup failed; player tether, Stand contacts and original physics were restored: "..tostring(setupError)
    end

    local collidableStandParts=0
    for part in pairs(state.standParts) do
        if part.CanCollide then collidableStandParts=collidableStandParts+1 end
    end
    log("INFO",("[Pilot] Stand ground physics active | floorContactParts=%d | contact=%s | StandRootAnchored=%s | playerSuspension=AlignPosition | playerOffset=%d below Stand | MaxForce=10000000"):format(
        #state.lastStandContactNames,table.concat(state.lastStandContactNames,","),
        tostring(root.Anchored),bodyOffset))
    log("INFO",("[Pilot] Player body floating via AlignPosition | CanCollide/CanTouch/CanQuery disabled on %d parts; Stand movement uses its Humanoid."):format(
        (function() local n=0;for _ in pairs(state.playerParts) do n=n+1 end;return n end)()))
    if not animator then
        log("WARN","[Pilot] Stand has no Animator; native walk/jump animations may not play.")
    elseif not animateDriver and animationCount==0 then
        log("WARN","[Pilot] No Stand Animate driver or Animation objects were found; custom locomotion animation cannot be inferred safely.")
    end
    return true,"Stand Pilot ON: Stand has physical lower-body ground contact; player floats 35 studs below on a strong physics tether."
end

function Community:SetAntiAFK(on)
    if config then config:Set("CommunityAntiAFK", false) end; disconnect(afkConnection); afkConnection=nil; return false, "Synthetic AFK input is disabled; use normal player activity"
    if config then config:Set("CommunityAntiAFK", on==true) end
    disconnect(afkConnection);afkConnection=nil
    if on then
        local ok, con=pcall(function()
            return Player.Idled:Connect(function()
                pcall(function()
                    VirtualUser:CaptureController()
                    VirtualUser:ClickButton2(Vector2.new())
                end)
                log("INFO","[Safety] AFK activity requested; kick protection not guaranteed.")
            end)
        end)
        if ok then afkConnection=con else return false,"Anti-AFK not supported by executor" end
    end
    return true,on and "Anti-AFK enabled" or "Anti-AFK disabled"
end
local function button(page, text, callback, UI, style, track)
    local b=Instance.new("TextButton")
    b.Name="CommunityAction"
    b.Size=UDim2.new(1,-4,0,34)
    b.Text=text
    b.Font=Enum.Font.GothamBold
    b.TextSize=12
    b.Parent=page
    style(b,false)
    local connection=b.MouseButton1Click:Connect(function()
        b.Text="WORKING..."
        task.spawn(function()
            local ok, success, message=pcall(callback)
            if not ok then
                log("WARN", "[Action] "..tostring(text)..": "..tostring(success))
            elseif success==false then
                log("WARN", "[Action] "..tostring(text).." refused: "..tostring(message))
            end
            local msg=ok and message or "Action failed; check Console."
            if UI and UI.ShowPopup then UI:ShowPopup(tostring(msg),5) end
            if b and b.Parent then b.Text=text end
        end)
    end)
    if track then track(connection) else table.insert(connections,connection) end
    return b
end
function Community:Build(standPage, questPage, eventsPage, settingsPage, UI, section, style, track)
    self._pilotUI=UI
    section(questPage, "STAND PILOT - BETA")
    self._pilotToggle=UI:AddLabel(questPage, "Stand uses physical lower-body ground contact. Player floats 35 studs below on an AlignPosition tether; Stop/unsummon restores original physics.")
    self._pilotToggle.TextWrapped=true
    UI._buildCommunityPilotToggle(questPage, "Stand Pilot", function(on)
        if on then
            local ok,reason=self:StartPilot()
            if not ok then
                if self._pilotUI then self._pilotUI:SetToggleValue("Stand Pilot", false) end
                UI:ShowPopup(reason,5)
            else
                UI:ShowPopup(reason,4)
            end
        else
            local ok,reason=self:StopPilot()
            UI:ShowPopup(reason,3)
        end
    end)
    section(settingsPage,"AFK / STABILITY")
    button(settingsPage,"TOGGLE ANTI-AFK",function()
        return self:SetAntiAFK(not (config:Get("CommunityAntiAFK")==true))
    end,UI,style,track)
end
-- Historical coordinates from Xenon are used as map presets only. Each
-- destination is validated with a raycast before moving the character.
local teleportPresets={
    {"Newbie Giorno (Spawn)",Vector3.new(1,0,-697)},
    {"Train Station - Front",Vector3.new(-214,0,18)},
    {"Train Station - Back",Vector3.new(-265,-30,-447)},
    {"Arcade",Vector3.new(255,5,-239)},
    {"Pizza Place",Vector3.new(113,6,71)},
    {"Boss Cafe",Vector3.new(-544,-25,-174)},
    {"Diavolo Castle",Vector3.new(1126,116,-129)},
    {"DIO Part 3",Vector3.new(-44,0,-973)},
    {"Jotaro Part 3",Vector3.new(182,-25,578)},
    {"Jotaro Part 6",Vector3.new(784,-42,144)},
    {"Tallest Peak (JOE / Heaven)",Vector3.new(-237,284,305)},
    {"Hamon Trainer",Vector3.new(421,8,-287)},
    {"Boxing Trainer",Vector3.new(281,0,101)},
    {"Pluck Trainer",Vector3.new(125,-27,438)},
    {"Arrowsmith",Vector3.new(-667,16,-299)},
    {"Cosmetics Merchants",Vector3.new(512,2,22)},
    {"Leaky Eye Luca",Vector3.new(-382,0,-711)},
    {"Dracula",Vector3.new(-420,-34,-75)},
    {"Kars",Vector3.new(264,-33,112)},
    {"Homeless Man Jill",Vector3.new(-142,-31,-577)},
    {"Vampire Room",Vector3.new(391,-31,-166)},
    {"Enrico Pucci",Vector3.new(917,34,-17)},
}
local function findWorldPart(inst)
    if not inst or not inst:IsDescendantOf(workspace) then return nil end
    if inst:IsA("BasePart") then return inst end
    -- Prefer the NPC's actual character root over model pivots/roof markers.
    local humanoidRoot=inst:FindFirstChild("HumanoidRootPart",true)
    if humanoidRoot and humanoidRoot:IsA("BasePart") then return humanoidRoot end
    if inst:IsA("Model") and inst.PrimaryPart then return inst.PrimaryPart end
    return inst:FindFirstChildWhichIsA("BasePart",true)
end
-- Resolve interaction landmarks from live NPCs first. No unverified Merchant
-- or seasonal Jack coordinates are embedded in the script.
local function normalizeNPCName(value)
    local normalized=tostring(value or ""):lower()
    normalized=normalized:gsub("%s*%[lvl%.?%s*%d+%+?%]%s*","")
    return normalized:gsub("[^%w]","")
end

local function landmarkMatches(name, landmark)
    local n=normalizeNPCName(name)
    if landmark=="jack" then
        return n=="jackthecauldronspecter" or n=="halloweenevent"
            or (n:find("jack",1,true) and n:find("cauldron",1,true))
    elseif landmark=="merchant" then
        return n=="merchant" or n=="itemmerchant" or n=="itemseller"
            or n=="merchantnpc" or n=="shiftplox"
            or n:find("shiftplox",1,true)~=nil
            or n:find("travelingmerchant",1,true)~=nil
            or n:find("travellingmerchant",1,true)~=nil
    elseif landmark=="arcade" then
        -- Narancia is physically inside the Arcade. Never use the roof pivot.
        return n=="naranciaghirga" or n=="narancia" or n=="thearcade" or n=="arcade" or n=="itemmachine"
    end
    return false
end

local function liveLandmarkPosition(landmark)
    local roots
    if landmark=="arcade" then
        roots={
            workspace:FindFirstChild("Dialogues"),
            workspace:FindFirstChild("Living"),
            workspace:FindFirstChild("NPCs"),
        }
    else
        roots={
            workspace:FindFirstChild("Dialogues"),
            workspace:FindFirstChild("Living"),
            workspace:FindFirstChild("NPCs"),
            workspace:FindFirstChild("Locations"),
            workspace:FindFirstChild("Map"),
        }
    end
    for _,root in ipairs(roots) do
        if root then
            local nodes={root}
            local total=0
            for _,desc in ipairs(root:GetDescendants()) do
                total=total+1
                if total>2200 then break end
                if landmarkMatches(desc.Name,landmark) then nodes[#nodes+1]=desc end
            end
            for _,node in ipairs(nodes) do
                if landmarkMatches(node.Name,landmark) then
                    local part=findWorldPart(node)
                    if not part and node:IsA("ProximityPrompt") then
                        part=findWorldPart(node.Parent)
                    end
                    if part then return part.Position,node:GetFullName() end
                end
            end
        end
    end
    return nil
end

function Community:TeleportToLandmark(landmark,allowEventTrade)
    local label=landmark=="jack" and "Jack, The Cauldron Specter"
        or (landmark=="merchant" and "ShiftPlox / Merchant's Keep"
        or (landmark=="arcade" and "Arcade / Narancia" or tostring(landmark)))
    local live,path=liveLandmarkPosition(landmark)
    if not live then
        log("WARN","[Teleport] No streamed live NPC anchor for "..label.."; no guessed coordinate was used.")
        if landmark=="merchant" then
            return false,"ShiftPlox is not currently streamed. Approach Merchant's Keep, then retry."
        elseif landmark=="arcade" then
            return false,"Narancia's Arcade position is not currently streamed. Approach the Arcade, then retry."
        end
        return false,label.." is not currently streamed."
    end
    log("INFO","[Teleport] Global live anchor for "..label..": "..tostring(path))
    if landmark=="merchant" or landmark=="arcade" then
        -- NPC HumanoidRootPart is at character-root height; TeleportTo raycasts
        -- and validates the floor directly below it (never the roof/model pivot).
        return self:TeleportTo(live,label,false,"floor")
    end
    return self:TeleportTo(live+Vector3.new(4,0,0),label,landmark=="jack" and allowEventTrade)
end
-- StreamingEnabled can leave only 2-3 physical quest NPCs in Workspace.
-- Include the known quest catalogue so the picker is not artificially tiny.
-- Teleporting still requires a real, currently visible NPC position.
local questNamesForTeleport={
    "Officer Sam [Lvl. 1+]",
    "Deputy Bertrude [Lvl. 10+]",
    "Abbacchio's Partner [Lvl 15+]",
    "Homeless Man Jill [Lvl. 15+]",
    "Dracula [Lvl. 20+]",
    "William Zeppeli [Lvl. 25+]",
    "Doppio [Lvl. 30+]",
    "Dio [Lvl. 35+]",
    "Darius, The Executioner [Lvl. 20+]",
    "Kars [Lvl. 30+]",
    "Pucci [Lvl. 40+]",
    "Jotaro (Tallest Peak)",
}
local function liveQuestNames()
    local results, seen={},{}
    local function add(name)
        if type(name)=="string" and name~="" and not seen[name] then
            seen[name]=true
            results[#results+1]=name
        end
    end
    for _,name in ipairs(questNamesForTeleport) do add(name) end
    for _, folder in ipairs({workspace:FindFirstChild("Dialogues"),
        ReplicatedStorage:FindFirstChild("NewDialogue")}) do
        if folder then
            for _,inst in ipairs(folder:GetChildren()) do
                local n=inst.Name
                if n:lower():find("lvl",1,true) or n:lower():find("jotaro",1,true)
                    or n:lower():find("quest",1,true) then add(n) end
            end
        end
    end
    table.sort(results)
    return results
end
local function liveNPCNames()
    local folder=workspace:FindFirstChild("Living")
    local results={}
    local seen={}
    if folder then
        for _, inst in ipairs(folder:GetChildren()) do
            if not Players:FindFirstChild(inst.Name) and inst.Name~=""
                and not seen[inst.Name] and inst:FindFirstChild("HumanoidRootPart") then
                results[#results+1]=inst.Name
                seen[inst.Name]=true
            end
        end
    end
    table.sort(results)
    return results
end
local NPC_TELEPORT_ALIASES={
    jotarotallestpeak={"Jotaro Kujo (6)","Jotaro (6)","Jotaro"},
    pucci={"Enrico Pucci"},
    enricopucci={"Enrico Pucci"},
    enricopuccidiverdown={"Enrico Pucci (Diver Down)","Enrico Pucci"},
    enricopucciheavensplan={"Enrico Pucci (Heaven's Plan)","Enrico Pucci"},
    williamzeppeli={"Zeppeli"},
    isabelle={"Isabelle","Prestige Master Isabelle"},
}
local function findNamedNPC(folder, requestedName)
    if not folder then return nil end
    local wanted=normalizeNPCName(requestedName)
    local candidates={requestedName}
    for _,alias in ipairs(NPC_TELEPORT_ALIASES[wanted] or {}) do
        candidates[#candidates+1]=alias
    end
    for _,candidate in ipairs(candidates) do
        local direct=folder:FindFirstChild(candidate)
        if direct then return direct end
    end
    local wantedSet={[wanted]=true}
    for _,candidate in ipairs(candidates) do
        wantedSet[normalizeNPCName(candidate)]=true
    end
    for _,inst in ipairs(folder:GetChildren()) do
        if wantedSet[normalizeNPCName(inst.Name)] then return inst end
    end
    local scanned=0
    for _,inst in ipairs(folder:GetDescendants()) do
        scanned=scanned+1
        if scanned>1800 then break end
        if wantedSet[normalizeNPCName(inst.Name)] then
            local model=inst:IsA("Model") and inst or inst:FindFirstAncestorOfClass("Model")
            if model then return model end
        end
    end
    return nil
end
local function getNearbyNPCPosition(name, quest)
    local dialogueFolder=workspace:FindFirstChild("Dialogues")
    local livingFolder=workspace:FindFirstChild("Living")
    local firstFolder=quest and dialogueFolder or livingFolder
    local secondFolder=quest and livingFolder or dialogueFolder
    local inst=findNamedNPC(firstFolder,name) or findNamedNPC(secondFolder,name)
    local part=findWorldPart(inst)
    if not part then return nil end
    return part.Position
end
local function standFarmTeleportAuthorized(owner)
    if owner~="StandFarmAutoRequiem" and owner~="StandFarmAutoMIH" then return false end
    if not config or config:Get("StandFarmEnabled")~=true then return false end
    if owner=="StandFarmAutoRequiem" and config:Get("StandFarmAutoRequiem")~=true then return false end
    if owner=="StandFarmAutoMIH" and config:Get("StandFarmAutoMIH")~=true then return false end
    if config:Get("FarmEnabled")==true
        or config:Get("EventItemsFarmEnabled")==true
        or config:Get("QuestFarmEnabled")==true
        or config:Get("NPCFarmEnabled")==true
        or config:Get("AutoPrestige")==true then
        return false
    end

    local standFarm=modules and modules.StandFarm
    if not standFarm or type(standFarm.IsRunning)~="function" then return false end
    local farmOk,farmRunning=pcall(function() return standFarm:IsRunning() end)
    if not farmOk or farmRunning~=true then return false end

    local combat=modules and modules.CombatFarm
    if not combat or type(combat.IsRunning)~="function" then return false end
    local combatOk,combatRunning,combatMode=pcall(function() return combat:IsRunning() end)
    return combatOk and combatRunning==true and combatMode=="StandFarm"
end

function Community:TeleportTo(position, label, allowEventTrade, groundMode, owner)
    if game.PlaceId~=2809202155 then return false,"Movement destinations are only configured for main YBA." end
    if self._pilotStarting or pilot then
        return false,"Turn off Stand Pilot first."
    end
    local busy,why=activeWorkers()
    local isOwnedStandFarm=standFarmTeleportAuthorized(owner)
    local isOwnedEventTrade=allowEventTrade==true and label=="Jack, The Cauldron Specter"
        and modules and modules.HalloweenExchange and modules.Farm
        and modules.HalloweenExchange:IsBusy()==true
        and modules.Farm.IsHalloweenTradeActive and modules.Farm:IsHalloweenTradeActive()
        and config and (why=="EventItemsFarmEnabled" or why=="FarmEnabled" or why=="Farm busy")
        and ((why=="EventItemsFarmEnabled" and config:Get("EventItemsFarmEnabled")==true
            and config:Get("FarmEnabled")~=true)
          or (why=="FarmEnabled" and config:Get("FarmEnabled")==true
            and config:Get("EventItemsFarmEnabled")~=true)
          or (why=="Farm busy" and config:Get("FarmEnabled")~=true
            and config:Get("EventItemsFarmEnabled")~=true))
        and config:Get("AutoPrestige")~=true
        and config:Get("StandFarmEnabled")~=true
        and config:Get("QuestFarmEnabled")~=true
        and config:Get("NPCFarmEnabled")~=true
    if busy and not isOwnedEventTrade and not isOwnedStandFarm then
        return false,"Stop running farms before teleporting: "..tostring(why)
    end
    local char,hum,hrp=charParts()
    if not char or not hum or not hrp or hum.Health<=0 then
        return false,"Character not ready for teleport."
    end
    if typeof(position)~="Vector3" then return false,"Invalid destination" end
    local params=RaycastParams.new()
    params.FilterType=Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances={char}
    params.IgnoreWater=false
    local floorMode=groundMode=="floor"
    local from=position+Vector3.new(0,floorMode and 1 or 18,0)
    local ray=workspace:Raycast(from,Vector3.new(0,floorMode and -9 or -65,0),params)
    if not ray or ray.Normal.Y<(floorMode and 0.7 or 0.5) or ray.Material==Enum.Material.Water then
        log("WARN","[Teleport] Unsafe or unverified surface: "..tostring(label))
        return false,"No safe ground at "..tostring(label)..". Destination may not be streamed."
    end
    local delta=position.Y-ray.Position.Y
    if floorMode then
        -- The saved point is a character root, usually ~3 studs above ground.
        -- Roofs or floors on a different level fail verification.
        if delta<1 or delta>6 then
            log("WARN","[Teleport] Saved floor mismatch at "..tostring(label)..": delta="..tostring(delta))
            return false,"Saved floor is not loaded or does not match; no teleport performed."
        end
    elseif math.abs(delta)>28 then
        return false,"Destination altitude changed too much; teleport skipped."
    end
    local safe=ray.Position+Vector3.new(0,floorMode and 3.25 or 4.5,0)
    self._lastTeleportPosition=hrp.Position
    local facing=hrp.CFrame.LookVector
    local horizontal=Vector3.new(facing.X,0,facing.Z)
    if horizontal.Magnitude<0.01 then horizontal=Vector3.new(0,0,-1) end
    local destination = CFrame.lookAt(safe,safe+horizontal.Unit)
    local moved,moveReason = modules and modules.Movement and modules.Movement:TweenTo(destination)
    if not moved then
        log("WARN","[Tween] "..tostring(moveReason or "Movement service unavailable"))
        return false,"Could not complete visible movement to "..tostring(label).."."
    end
    log("INFO","[Tween] Arrived near "..tostring(label))
    return true,"Moved to "..tostring(label)
end
function Community:TeleportToPreset(label, owner)
    -- Arcade is a multilevel building: never reuse the legacy map-preset raycast.
    if label=="Arcade" then return self:TeleportToLandmark("arcade") end
    for _, row in ipairs(teleportPresets) do
        if row[1]==label then return self:TeleportTo(row[2],label,false,nil,owner) end
    end
    return false,"Place not found"
end
function Community:TeleportToNPC(name, quest, owner)
    if not name or name=="" then return false,"Select an NPC first." end
    local position=getNearbyNPCPosition(name,quest)
    if not position then
        return false,"This NPC has no visible world position. Try the nearby place preset."
    end
    return self:TeleportTo(position+Vector3.new(4,0,0),name,false,nil,owner)
end
function Community:ReturnFromTeleport()
    local pos=self._lastTeleportPosition
    if not pos then return false,"No previous teleport position recorded" end
    return self:TeleportTo(pos,"Previous location")
end
function Community:BuildTeleports(page,UI,section,style,track,dropdown)
    section(page,"QUICK TRAVEL")
    UI:AddLabel(page,"Merchant and Arcade resolve from live NPC anchors; Quest/NPC movement uses live map models. No per-device coordinates are saved.").TextWrapped=true
    button(page,"MOVE TO MERCHANT",function()
        return self:TeleportToLandmark("merchant")
    end,UI,style,track)
    button(page,"MOVE TO ARCADE",function()
        return self:TeleportToLandmark("arcade")
    end,UI,style,track)
    button(page,"MOVE TO HALLOWEEN JACK",function()
        return self:TeleportToLandmark("jack")
    end,UI,style,track)
    section(page,"PLACES / LANDMARKS")
    UI:AddLabel(page,"Presets from older YBA map; destinations require verified ground.").TextWrapped=true
    local places={}
    for _,v in ipairs(teleportPresets) do places[#places+1]=v[1] end
    local selectedPlace=places[1]
    dropdown(page,"Destination",places,function(name) selectedPlace=name end)
    button(page,"MOVE TO PLACE",function()
        return self:TeleportToPreset(selectedPlace)
    end,UI,style,track)

    section(page,"QUEST NPCS")
    local quests=liveQuestNames()
    local selectedQuest=quests[1]
    local _,updateQuests=dropdown(page,"Quest NPC",quests,function(name) selectedQuest=name end)
    UI:AddLabel(page, "Quest labels are matched to live NPC names, including level suffixes. Remote NPCs must be streamed in.").TextWrapped=true
    button(page,"MOVE TO QUEST NPC",function()
        return self:TeleportToNPC(selectedQuest,true)
    end,UI,style,track)

    section(page,"NPCS / BOSSES")
    local npcNames=liveNPCNames()
    local selectedNPC=npcNames[1]
    local _,updateNPCs=dropdown(page,"Target NPC",npcNames,function(name) selectedNPC=name end)
    button(page,"MOVE TO NPC",function()
        return self:TeleportToNPC(selectedNPC,false)
    end,UI,style,track)
    button(page,"REFRESH NPC LISTS",function()
        quests=liveQuestNames()
        npcNames=liveNPCNames()
        selectedQuest=quests[1]
        selectedNPC=npcNames[1]
        updateQuests(quests)
        updateNPCs(npcNames)
        return true,("Found %d quest entries and %d NPCs."):format(#quests,#npcNames)
    end,UI,style,track)
    button(page,"RETURN TO LAST POSITION",function()
        return self:ReturnFromTeleport()
    end,UI,style,track)
end

function Community:Init(all)
    modules,config,logger=all,all.Config,all.RuntimeLog
    if config:Get("CommunityAntiAFK")==true then self:SetAntiAFK(true) end
    log("INFO","Community features opt-in (Stand Pilot / Halloween scanner / AFK). DIO:OH deferred until quest is verified.")
end
function Community:Destroy()
    enabled=false
    self._eventWatchActive=false
    self:StopPilot()
    disconnect(afkConnection);afkConnection=nil
    for _,con in ipairs(connections) do disconnect(con) end
    connections={}
end
Bundle.CommunityFeatures = Community

end

