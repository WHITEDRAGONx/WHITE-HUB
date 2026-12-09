-- REVISION: 5b3e7bfc6c0391e4b592134e7d3fb20b6a5c2db48d3f9f49452928c899ec73b6
-- WHITE HUB AutoPrestige compatibility header
-- AP-STORY-20261129-R19-PESCI-STALE-OBJECTIVE-GUARD
-- Legacy compatibility marker for cached Main.lua builds that still validate R10.20:
-- Build AP-AFK-20261128-R10.20-NEWDIALOGUE-ZEPPELI-VAMPIRE
-- WHITE HUB Auto Prestige compatibility beta. Existing progression branches retained.
-- No EndDialogue, money-drop kill credit, detached item loops or recursive story workers.
local env=getgenv and getgenv() or _G
local modules=assert(_G.WhiteHubModules,"WHITE HUB modules missing")
local support=assert(modules.AutoPrestigeRuntime,"Auto Prestige runtime missing")
local function moduleLog(level,...)
    if modules.RuntimeLog then modules.RuntimeLog:Write(level,"AutoPrestige",...) end
end
local function auditStage(stage,details)
    local audit=modules.RemoteAudit
    if audit and type(audit.Stage)=="function" then
        pcall(audit.Stage,audit,"AutoPrestige",stage,details)
    end
end
support:Register(function(ctx)
    moduleLog("INFO","Build AP-AFK-20261129-R10.23-PRESTIGE-MASTER-PROMPT; open Prestige Master and confirm server Prestige increase")
    moduleLog("INFO","Build AP-STORY-20261129-R11-CYCLE-START; Storyline restarts at every Prestige and Giorno #1 starts the new cycle")
    moduleLog("INFO","Build AP-STORY-20261129-R12-LUCA-HANDOFF-FILTER; completed earlier quest rows cannot rewind the Storyline checkpoint")
    moduleLog("INFO","Build AP-STORY-20261129-R13-LUCA-BRUNO-STATE; confirmed boss defeats are checkpointed and never farmed again")
    moduleLog("INFO","Build AP-STORY-20261129-R19-PESCI-STALE-OBJECTIVE-GUARD; prevent refarming Pesci after defeat and Mista handoff")
    moduleLog("INFO","Build AP-STORY-20261208-R21-GANG-HANDOFF; confirmed dialogue transitions and shared quest text snapshot")
    moduleLog("INFO","Build AP-STORY-20261208-R22-LIVE-GANG-RESUME; live objectives take priority over restored gang checkpoints")
    moduleLog("INFO","Build AP-STORY-20261208-R23-NARRATIVE-RESUME; dialogue directions are separate from confirmed quest checkpoints")
    moduleLog("INFO","Build AP-STORY-20261208-R25-HAMON-SKILLS; bounded post-story Spec allocation before Vampire farming")
    moduleLog("INFO","Build AP-STORY-20261208-R26-FUGO-MISTA-POWER; bounded handoffs and Stand skill preparation")
    moduleLog("INFO","Build AP-STORY-20261208-R27-REQUIEM-WORTHINESS; prepare Worthiness and release unconfirmed optional evolution")
    moduleLog("INFO","Build AP-STORY-20261208-R28-LIVE-COMBAT-FIRST; prioritize current combat quests and confirmed handoffs over stale dialogue")
    local task=ctx.Task
    local function autoPrestigeActive() return ctx:Active() end
    ctx:Wait(0.25)
getgenv().standList = {
    ["The World"] = true,
    ["Star Platinum"] = true,
    ["Star Platinum: The World"] = true,
    ["Crazy Diamond"] = true,
    ["King Crimson"] = true,
    ["King Crimson Requiem"] = true,
}
getgenv().waitUntilCollect = 0.6
getgenv().sortOrder        = "Asc"
getgenv().lessPing         = false
getgenv().autoRequiem      = true
-- No AutoPrestige NPC deadline: XenonLock waits until defeat or user cancellation.
getgenv().HamonCharge      = 90

ctx:Until(function() return game:IsLoaded() and game.Players.LocalPlayer and game.Players.LocalPlayer.Character end,nil,"initial Character")

local LocalPlayer = game.Players.LocalPlayer
local Character = nil
local RemoteFunction, RemoteEvent = nil, nil
local HRP = nil
local part
local dontTPOnDeath = true

local function refreshCharacter(character)
    ctx:Until(function()
        Character=LocalPlayer.Character
        local hum=Character and Character:FindFirstChildOfClass("Humanoid")
        RemoteEvent=Character and Character:FindFirstChild("RemoteEvent")
        RemoteFunction=Character and Character:FindFirstChild("RemoteFunction")
        HRP=Character and Character:FindFirstChild("HumanoidRootPart")
        return Character and Character.Parent and hum and hum.Health>0 and HRP and RemoteEvent and RemoteFunction
    end,nil,"ready Character/root/remotes")
    return true
end

refreshCharacter(LocalPlayer.Character)

local function isMaxPrestige()
    local stats=LocalPlayer:FindFirstChild("PlayerStats")
    local prestige=stats and stats:FindFirstChild("Prestige")
    local level=stats and stats:FindFirstChild("Level")
    return tonumber(prestige and prestige.Value) ~= nil
        and tonumber(level and level.Value) ~= nil
        and tonumber(prestige.Value) >= 3
        and tonumber(level.Value) >= 50
end

local function disableAutoPrestige()
    if not isMaxPrestige() then
        moduleLog("WARN","[AutoPrestige] Refusing to disable: max condition not reached (requires Prestige 3 and Level 50).")
        return false
    end
    moduleLog("INFO","[AutoPrestige] Max condition confirmed: Prestige 3 / Level 50; disabling Auto Prestige.")
    support:Stop("completed")
    return true
end

if isMaxPrestige() then
    local config = _G.WhiteHubModules and _G.WhiteHubModules.Config
    if config and not config:Get("PrestigeMaxNotified") then
        local webhook = _G.WhiteHubModules and _G.WhiteHubModules.Webhook
        if webhook and webhook.SendPrestigeComplete then
            webhook:SendPrestigeComplete()
        end
        config:Set("PrestigeMaxNotified", true)
    end
    moduleLog("INFO", "[AutoPrestige] Already max prestige. Disabling.")
    disableAutoPrestige()
    return
end

local lastTick = tick()
-- Shared ServerHop: one guarded request, never the old repeated teleport loop.
local function Teleport()
    ctx:Hop()
    error("AP_TRANSFER_REQUESTED",0)
end

part = ctx:Track(Instance.new("Part"))
part.Parent   = workspace
part.Anchored = true
part.Size     = Vector3.new(25, 1, 25)
part.Position = Vector3.new(500, 2000, 500)

local function countItems(name) return modules.Inventory:Count(name) end

-- YBA may expose the Koichi delivery only as the quest Tool, while the Quests
-- panel shows a generic Patch row and a 0/1 counter. The Tool is direct evidence
-- that the suitcase handoff is still active, even when its title is not rendered.
local function hasKoichiSuitcaseItem()
    local backpack=LocalPlayer:FindFirstChildOfClass("Backpack")
    local character=LocalPlayer.Character
    for _,container in ipairs({backpack,character}) do
        if container then
            for _,item in ipairs(container:GetChildren()) do
                if item:IsA("Tool") then
                    local name=tostring(item.Name or ""):lower():gsub("’","'"):gsub("‘","'")
                    name=name:gsub("[%c]+"," "):gsub("%s+"," "):gsub("^%s+",""):gsub("%s+$","")
                    if name=="koichi's suitcase" or name=="koichi suitcase" then
                        return true,item.Name
                    end
                end
            end
        end
    end
    return false,nil
end

local function farmItem(name,amount,sellableOnly) return ctx:Collect(name,amount,sellableOnly) end
local function useItem(name,amount) return ctx:Consume(name) end
local function attemptStandFarm()
    local attempt=0
    while ctx:Active() do
        attempt=attempt+1
        ctx:Check()
        refreshCharacter()

        local stand=LocalPlayer.PlayerStats.Stand.Value
        if getgenv().standList[stand] then
            moduleLog("INFO","[AutoPrestige] Accepted Stand obtained after "..tostring(attempt-1).." roll(s): "..tostring(stand))
            return true
        end

        -- Keep rolling until an accepted Stand is actually confirmed. No
        -- attempt cap: AFK progression must not stop on an unlucky sequence.
        if stand~="None" then
            moduleLog("INFO",("[AutoPrestige] Stand roll %d: resetting %s with one Rokakaka")
                :format(attempt,tostring(stand)))
            farmItem("Rokakaka",1)
            ctx:Check()
            useItem("Rokakaka")
            refreshCharacter()
            ctx:Until(function()
                return LocalPlayer.PlayerStats.Stand.Value=="None"
            end,nil,"Rokakaka Stand reset")
        end

        moduleLog("INFO",("[AutoPrestige] Stand roll %d: collecting one Mysterious Arrow through stable Farm restock")
            :format(attempt))
        farmItem("Mysterious Arrow",1)
        ctx:Check()
        useItem("Mysterious Arrow")
        refreshCharacter()
    end
    ctx:Check()
    return false
end

local function endDialogue(NPC, Dialogue, Option)
    if NPC=="Merchant" then return ctx:Sell() end

    -- Prestige uses the real Prestige Master dialogue definition. RemoteSpy
    -- confirmed: Character.RemoteEvent:FireServer("PromptTriggered",
    -- ReplicatedStorage.Dialogue["Prestige Master"]). Let the shared Dialogue
    -- driver open and finish that dialogue, confirming the server Prestige value.
    if NPC=="Prestige" then
        local stats=LocalPlayer:FindFirstChild("PlayerStats")
        local prestigeValue=stats and stats:FindFirstChild("Prestige")
        if not prestigeValue then
            moduleLog("WARN","[AutoPrestige] Prestige Master waiting: PlayerStats.Prestige is unavailable")
            return false,"Prestige stat missing"
        end

        local beforePrestige=tonumber(prestigeValue.Value) or 0
        local ok,result=pcall(function()
            return ctx:Dialogue("Prestige Master",{"Option1"},function()
                return (tonumber(prestigeValue.Value) or 0)>beforePrestige
            end,"Prestige Master",true)
        end)
        if not ok then
            auditStage("PRESTIGE_DIALOGUE_UNCONFIRMED",{npc="Prestige Master",before=beforePrestige,error=tostring(result)})
            moduleLog("WARN","[AutoPrestige] Prestige Master dialogue did not confirm; retrying: "..tostring(result))
            return false,tostring(result)
        end

        if result==true then
            local afterPrestige=tonumber(prestigeValue.Value) or beforePrestige
            auditStage("PRESTIGE_CONFIRMED",{npc="Prestige Master",from=beforePrestige,to=afterPrestige})
            moduleLog("INFO","[AutoPrestige] Prestige Master confirmed server Prestige increase: "
                ..tostring(beforePrestige).." -> "..tostring(afterPrestige))
            return true
        end

        auditStage("PRESTIGE_DIALOGUE_UNCONFIRMED",{npc="Prestige Master",before=beforePrestige,reason=tostring(result)})
        return false,tostring(result or "Prestige Master did not confirm")
    end

    local before=ctx:QuestFingerprint()
    return ctx:Dialogue(NPC,{"Option1"},function()
        return ctx:QuestFingerprint()~=before
    end,"NPC "..NPC)
end

-- Giorno's first mission is accepted only by observed quest state: the Security Guards title is
-- visible, or PlayerStats reports the 5-step counter with progress remaining. A dialogue, a button
-- click or the generic "Patch" row alone is never acceptance.
local function storyStartAccepted()
    if ctx:HasQuestTitle("Help Giorno by Defeating Security Guards") then
        return true,"quest title visible"
    end
    local stats=LocalPlayer:FindFirstChild("PlayerStats")
    local progressValue=stats and stats:FindFirstChild("QuestProgress")
    local maximumValue=stats and stats:FindFirstChild("QuestMaxProgress")
    local progress,maximum=tonumber(progressValue and progressValue.Value),tonumber(maximumValue and maximumValue.Value)
    if maximum==5 and progress~=nil and progress<maximum then
        return true,"QuestMaxProgress=5, QuestProgress="..tostring(progress)
    end
    return false,"QuestProgress="..tostring(progress).." QuestMaxProgress="..tostring(maximum)
end

local function storyDialogue(sourceOverride,expectedQuest)
    local source=sourceOverride
    if not source then
        local reason
        source,reason=ctx:TryStorySource()
        if not source then
            moduleLog("WARN","[AutoPrestige] Story dialogue skipped: no confirmed Storyline source ("..tostring(reason)..")")
            return false,"story source unknown"
        end
    end
    if source=="Storyline #3" and not expectedQuest and ctx.storySource=="Storyline #2" and not ctx.lucaDefeated then
        expectedQuest="Defeat Leaky Eye Luca"
    end
    local before=ctx:QuestFingerprint()
    local stats=LocalPlayer.PlayerStats
    local beforeProgress=tonumber(stats.QuestProgress.Value) or 0
    local beforeMaximum=tonumber(stats.QuestMaxProgress.Value) or 0
    local beforeMoney=tonumber(stats.Money.Value) or 0
    local beforeLevel=tonumber(stats.Level.Value) or 0
    local koichiSuitcaseBefore=hasKoichiSuitcaseItem()
    local function liveTitle(title)
        local objective=ctx:StoryObjective()
        return objective==title or ctx:HasQuestTitle(title)
    end
    local function rememberMistaDirection()
        ctx.postFugoNextMista=true
        ctx:SaveStoryRecord(function(r) r.postFugoNextMista=true end)
        moduleLog("INFO","[SessionResume] Post-Fugo narrative handoff to Mista #12; no quest credit inferred")
    end
    local gangIndex=tonumber(source:match("^Storyline #(%d+)$"))
    local gangNext=gangIndex and gangIndex>=5 and gangIndex<=9 and ("Storyline #"..tostring(gangIndex+1)) or nil
    local function confirmed()
        local pending=ctx.pending
        if gangNext and pending and pending.npc==source then
            if pending.gangQuestCredit then return true end
            if pending.dialogueSeen then
                local _,nextSource=ctx:StoryObjective()
                if nextSource==gangNext then return true end
            end
        end
        -- Meet-NPC quests are confirmed by their exact credit or the next visible
        -- objective, not by an unrelated side quest changing the generic counter.
        if gangIndex and gangIndex>=6 and gangIndex<=9 then return false end
        if source=="Storyline #10" then
            if not (pending and pending.npc==source and pending.dialogueSeen) then return false end
            local objective,nextSource=ctx:StoryObjective()
            return objective=="Collect $5,000 To Cover For Popo's Real Fortune"
                or nextSource=="Storyline #11" or ctx:QuestFingerprint()~=before
        end
        if expectedQuest=="First Giorno mission" then
            return (storyStartAccepted())
        elseif expectedQuest=="Return Koichi's Suitcase" then
            local stillHasSuitcase=hasKoichiSuitcaseItem()
            if koichiSuitcaseBefore then
                -- The server removing the actual quest Tool is the strongest
                -- confirmation that Koichi accepted the delivery.
                return not stillHasSuitcase
            end
            -- If the Tool was already absent, require a visible quest-state change.
            return not stillHasSuitcase and ctx:QuestFingerprint()~=before
        elseif expectedQuest=="Defeat Leaky Eye Luca" then
            if liveTitle("Defeat Leaky Eye Luca") then return true end
            -- Koichi delivery (1/1) -> Giorno #3 (0/1). Only accept a fresh
            -- counter reset in the expected dialogue, not an unrelated Patch.
            return pending and pending.npc=="Storyline #3" and pending.dialogueSeen
                and ctx.storySource=="Storyline #2" and not hasKoichiSuitcaseItem()
                and not ctx.lucaDefeated and beforeMaximum==1 and beforeProgress>=beforeMaximum
                and tonumber(stats.QuestProgress.Value)==0 and tonumber(stats.QuestMaxProgress.Value)==1
        elseif expectedQuest=="Defeat Bucciarati" then
            if ctx:HasQuestTitle("Defeat Bucciarati") then return true end
            local stats=LocalPlayer:FindFirstChild("PlayerStats")
            local progress=tonumber(stats and stats:FindFirstChild("QuestProgress") and stats.QuestProgress.Value)
            local maximum=tonumber(stats and stats:FindFirstChild("QuestMaxProgress") and stats.QuestMaxProgress.Value)
            return maximum==1 and progress==0 and ctx:QuestFingerprint()~=before
        elseif expectedQuest=="Defeat Pesci" then
            return liveTitle("Defeat Pesci")
        elseif expectedQuest=="Post-Fugo Mista" then
            return liveTitle("Defeat Pesci") or liveTitle("Defeat Ghiaccio")
        elseif expectedQuest=="Defeat Ghiaccio" then
            return liveTitle("Defeat Ghiaccio")
        elseif expectedQuest=="Defeat Fugo" then
            if liveTitle("Defeat Fugo And His Purple Haze") or ctx:HasQuestTitle("Defeat Fugo") then return true end
            -- Payment, level advancement and a fresh objective together are
            -- evidence of the paid handoff even before its title replicates.
            return pending and pending.dialogueSeen
                and beforeMoney-(tonumber(stats.Money.Value) or beforeMoney)>=5000
                and (tonumber(stats.Level.Value) or 0)>beforeLevel
                and tonumber(stats.QuestProgress.Value)==0 and tonumber(stats.QuestMaxProgress.Value)==1
        elseif expectedQuest=="Defeat Diavolo" then
            return ctx:HasQuestTitle("Defeat Diavolo")
        elseif expectedQuest=="Talk to Bruno" then
            local objective=ctx:StoryObjective()
            return objective=="Talk to Bruno" or objective=="Meet Bruno"
        elseif expectedQuest=="Post-Ghiaccio handoff" then
            local objective=ctx:StoryObjective()
            return objective=="Talk to Bruno at the castle"
                or objective=="Talk to Giorno about Diavolo"
                or ctx:HasQuestTitle("Defeat Diavolo")
        elseif expectedQuest=="Post-Bruno handoff" then
            local objective=ctx:StoryObjective()
            return objective=="Talk to Giorno about Diavolo"
                or ctx:HasQuestTitle("Defeat Diavolo")
        elseif expectedQuest=="Final story reward" then
            return ctx.pending~=nil and ctx.pending.dialogueSeen==true
                and not ctx:HasQuestTitle("Defeat Diavolo")
        elseif source=="Storyline #4" then
            local backpack=LocalPlayer:FindFirstChildOfClass("Backpack")
            local character=LocalPlayer.Character
            local lighterPresent=(backpack and backpack:FindFirstChild("Lighter")~=nil)
                or (character and character:FindFirstChild("Lighter")~=nil)
            if lighterPresent then return true end
            local objective=ctx:StoryObjective()
            return objective=="Deliver Lighter to Giorno"
        end
        return ctx:QuestFingerprint()~=before
    end
    ctx.storyDialogueRetryAfter=ctx.storyDialogueRetryAfter or {}
    ctx.storyDialogueCooldownLogged=ctx.storyDialogueCooldownLogged or {}
    local retryAt=tonumber(ctx.storyDialogueRetryAfter[source]) or 0
    if os.clock()<retryAt then
        if not ctx.storyDialogueCooldownLogged[source] then
            ctx.storyDialogueCooldownLogged[source]=true
            moduleLog("INFO","[AutoPrestige] "..tostring(source).." retry paused briefly after an unconfirmed dialogue; next attempt in "
                ..string.format("%.1f",retryAt-os.clock()).."s")
        end
        return false,"retry cooldown"
    end

    if source=="Storyline #1" then
        -- Resolve first (read-only) and decline instead of reaching Driver:Run's old compatibility path.
        local resolved,summary=ctx:ResolveStorySource(source)
        if not resolved then
            ctx.storyDialogueRetryAfter[source]=os.clock()+10
            ctx.storyDialogueCooldownLogged[source]=nil
            auditStage("STORY_DIALOGUE_FAILED",{source=source,error="Giorno source unavailable",detail=summary})
            moduleLog("WARN","[AutoPrestige] Storyline #1 skipped; no Giorno interaction resolved: "..tostring(summary))
            return false,"story source unavailable"
        end
    end

    local label="Story "..source
    if source=="Storyline #11" and expectedQuest=="Defeat Pesci" then
        label="Story Trish after Fugo"
    elseif source=="Storyline #12" and expectedQuest=="Defeat Ghiaccio" then
        label="Story Mista after Pesci"
    end
    local retryOnClose=tostring(source):match("^Storyline #%d+$")~=nil
    auditStage("STORY_DIALOGUE_REQUEST",{source=source,expected=expectedQuest or "quest fingerprint"})
    local ok,result,dialogueReason=pcall(function()
        return ctx:Dialogue(source,{"Option1"},confirmed,label,retryOnClose)
    end)
    if not ok then
        if source=="Storyline #11" and expectedQuest=="Defeat Pesci"
            and tostring(result):find("dialogue-closed-unconfirmed",1,true) then
            local progress=tonumber(stats.QuestProgress.Value) or 0
            local maximum=tonumber(stats.QuestMaxProgress.Value) or 0
            local level=tonumber(stats.Level.Value) or 0
            if (ctx.fugoDefeated or (level>=16 and level<=17))
                and (maximum==0 or progress>=maximum) then
                rememberMistaDirection()
                return false,"post-fugo-narrative"
            end
        end
        ctx.storyDialogueRetryAfter[source]=os.clock()+10
        ctx.storyDialogueCooldownLogged[source]=nil
        auditStage("STORY_DIALOGUE_FAILED",{source=source,error=tostring(result)})
        moduleLog("WARN","[AutoPrestige] "..label.." did not confirm: "..tostring(result))
        if ctx.pending then ctx.pending=nil end
        return false,tostring(result)
    end
    if result~=true then
        local reason=tostring(dialogueReason or result or "dialogue did not confirm")
        if reason=="gang-narrative-handoff" then
            if source=="Storyline #11" and expectedQuest=="Defeat Pesci"
                and ctx.gangNarrativeNext=="Storyline #12" then
                ctx.gangNarrativeNext=nil
                rememberMistaDirection()
            end
            ctx.storyDialogueRetryAfter[source]=nil
            ctx.storyDialogueCooldownLogged[source]=nil
            return false,reason -- navigation hint only; do not credit the quest
        end
        ctx.storyDialogueRetryAfter[source]=os.clock()+10
        ctx.storyDialogueCooldownLogged[source]=nil
        auditStage("STORY_DIALOGUE_UNCONFIRMED",{source=source,expected=expectedQuest or "quest fingerprint",reason=reason})
        moduleLog("WARN","[AutoPrestige] "..label.." closed without the expected game-state confirmation; retrying after cooldown: "..reason)
        return false,reason
    end
    ctx.storyDialogueRetryAfter[source]=nil
    ctx.storyDialogueCooldownLogged[source]=nil
    auditStage("STORY_DIALOGUE_CONFIRMED",{source=source,expected=expectedQuest or "quest fingerprint"})
    if gangNext then ctx.gangConfirmedSource=source end
    if source=="Storyline #11" and expectedQuest=="Defeat Fugo" then
        ctx.fugoAcceptedPrestige=tonumber(stats.Prestige.Value)
    end
    if gangIndex and gangIndex>=5 and gangIndex<=10 then ctx.gangNarrativeNext=nil end
    return true
end

-- Starts a new Storyline cycle with Giorno's first mission (key "Storyline #1"). The driver resolves the
-- interaction in this order: ReplicatedStorage.Dialogue["Storyline #1"] -> live Workspace.Dialogues model
-- ("Storyline #1 (Giorno)") -> ProximityPrompt, firing Character.RemoteEvent PromptTriggered (or the
-- prompt). The source is checked BEFORE interacting so the driver's blind EndDialogue compatibility
-- branch is never used here. Attempts and the wait for the source are bounded; the end state is a clear
-- AP_STORY_START_BLOCKED stop instead of an endless loop.
local STORY_START_SOURCE="Storyline #1"
local STORY_START_MAX_ATTEMPTS=3
local STORY_START_SOURCE_WAIT=60
local STORY_START_RETRY_SECONDS=12
local function blockStoryStart(state,reason)
    auditStage("STORY_START_BLOCKED",{source=STORY_START_SOURCE,attempts=state.attempts,sourceChecks=state.sourceChecks,reason=reason})
    moduleLog("ERROR","[AutoPrestige][StoryStart] Blocked: "..reason)
    error("AP_STORY_START_BLOCKED: "..reason,0)
end
local function startStoryCycle()
    local state=ctx.storyStart
    if not state then
        state={attempts=0,sourceChecks=0,startedAt=os.clock(),nextAt=0,lastSummary=nil}
        ctx.storyStart=state
    end
    if storyStartAccepted() then return true end
    if os.clock()<state.nextAt then ctx:Wait(0.2); return true end

    local resolved,summary=ctx:ResolveStorySource(STORY_START_SOURCE)
    if not resolved then
        state.sourceChecks=state.sourceChecks+1
        state.nextAt=os.clock()+5
        moduleLog("WARN","[AutoPrestige][StoryStart] Giorno source not available (check "..tostring(state.sourceChecks)
            .."): "..tostring(summary))
        auditStage("STORY_START_SOURCE_MISSING",{source=STORY_START_SOURCE,checks=state.sourceChecks,detail=summary})
        if os.clock()-state.startedAt>=STORY_START_SOURCE_WAIT then
            blockStoryStart(state,"no Giorno source after "..tostring(STORY_START_SOURCE_WAIT).."s ("..tostring(summary)..")")
        end
        return true
    end
    if state.lastSummary~=summary then
        state.lastSummary=summary
        moduleLog("INFO","[AutoPrestige][StoryStart] Giorno source found via "..resolved.kind..": "..tostring(summary))
    end
    if state.attempts>=STORY_START_MAX_ATTEMPTS then
        blockStoryStart(state,"Giorno interaction was not confirmed after "..tostring(state.attempts)
            .." attempts; last state "..select(2,storyStartAccepted()))
    end
    local route=resolved.kind=="prompt" and "fireproximityprompt" or "Character.RemoteEvent PromptTriggered"
    moduleLog("INFO","[AutoPrestige][StoryStart] Attempt "..tostring(state.attempts+1).."/"..tostring(STORY_START_MAX_ATTEMPTS)
        ..": "..route.." on "..resolved.instance:GetFullName().."; expecting the Security Guards quest (title or QuestMaxProgress=5)")
    auditStage("STORY_START_ATTEMPT",{source=STORY_START_SOURCE,attempt=state.attempts+1,via=resolved.kind,target=resolved.instance:GetFullName()})
    local ok,result=storyDialogue(STORY_START_SOURCE,"First Giorno mission")
    ctx:Check() -- storyDialogue swallows errors; honour a cancellation raised inside it
    local accepted,evidence=storyStartAccepted()
    if ok and accepted then
        moduleLog("INFO","[AutoPrestige][StoryStart] Giorno mission accepted: "..tostring(evidence))
        auditStage("STORY_START_ACCEPTED",{source=STORY_START_SOURCE,evidence=evidence})
        ctx.storyStart=nil
        return true
    end
    if result~="retry cooldown" then state.attempts=state.attempts+1 end
    state.nextAt=os.clock()+STORY_START_RETRY_SECONDS
    moduleLog("WARN","[AutoPrestige][StoryStart] Not confirmed ("..tostring(result).."); observed "..tostring(evidence)
        .."; retrying in "..tostring(STORY_START_RETRY_SECONDS).."s (attempt "..tostring(state.attempts).."/"..tostring(STORY_START_MAX_ATTEMPTS)..")")
    return true
end

local function saveStoryMilestone(field)
    ctx[field]=true
    local saved,saveErr=ctx:SaveStoryRecord(function(record)
        record[field]=true
    end)
    if not saved then
        moduleLog("WARN","[SessionResume] Could not persist Storyline milestone "..tostring(field)..": "..tostring(saveErr))
        return false
    end
    moduleLog("INFO","[SessionResume] Saved Storyline milestone "..tostring(field).." for Prestige "
        ..tostring(LocalPlayer.PlayerStats.Prestige.Value).." cycle")
    return true
end

-- These are dialogue-only transitions documented by the YBA Story/Trello route.
-- Combat and money-gated steps are intentionally handled by their own branches below.
local STORY_DIALOGUE_NEXT = {
    ["Storyline #2"]="Storyline #3",
    ["Storyline #4"]="Storyline #5",
    ["Storyline #5"]="Storyline #6",
    ["Storyline #6"]="Storyline #7",
    ["Storyline #7"]="Storyline #8",
    ["Storyline #8"]="Storyline #9",
    ["Storyline #9"]="Storyline #10",
    ["Storyline #13"]="Storyline #14",
}

local function advanceKnownStoryDialogue()
    local current=tostring(ctx.storySource or "")
    local nextSource=STORY_DIALOGUE_NEXT[current]
    if not nextSource then return false end
    local index=tonumber(current:match("^Storyline #(%d+)$"))
    if index and index>=5 and index<=9 and ctx.gangConfirmedSource~=current then
        return false -- a restored checkpoint cannot prove the next NPC is still active
    end
    local retryAt=ctx.storyDialogueRetryAfter and ctx.storyDialogueRetryAfter[nextSource] or 0
    if os.clock()<(tonumber(retryAt) or 0) then ctx:Wait(0.5); return true end
    moduleLog("INFO","[AutoPrestige] Storyline handoff "..current.." -> "..nextSource)
    local expected=nextSource=="Storyline #10" and "Bruno money handoff"
        or (nextSource=="Storyline #16" and "Post-Bruno handoff"
        or (nextSource=="Storyline #17" and "Defeat Diavolo" or nil))
    storyDialogue(nextSource,expected)
    ctx:Wait(0.2)
    return true
end

-- Auto Prestige delegates NPC combat to the shared CombatFarm/XenonLock core.
-- Stand power is prepared once per level/Stand/Prestige before combat, not
-- in the dialogue driver. The server validates node prerequisites and cost.
local standPowerBatch
local function prepareStandPower()
    local stats=LocalPlayer.PlayerStats
    local stand=tostring(stats.Stand.Value)
    if stand=="None" or ctx.pending or LocalPlayer.PlayerGui:FindFirstChild("DialogueGui") then return end
    local function points()
        local node=stats:FindFirstChild("SkillPoints") or stats:FindFirstChild("SkillPoint")
        return node and tonumber(node.Value)
    end
    local available=points()
    if available and available<=0 then return end
    local key=tostring(stats.Prestige.Value).."|"..tostring(stats.Level.Value).."|"..stand
    if standPowerBatch and (standPowerBatch.key==key or standPowerBatch.inFlight) then return end
    local character=LocalPlayer.Character
    local remote=character and character:FindFirstChild("RemoteFunction")
    if not remote then return end
    local batch={key=key,inFlight=true,done=false,expired=false}
    standPowerBatch=batch
    moduleLog("INFO","[AutoPrestige][StandPower] Preparing Destructive Power I-V; available points="..tostring(available or "server-validated"))
    ctx:Spawn(function()
        for _,tier in ipairs({"I","II","III","IV","V"}) do
            local remaining=points()
            if not ctx:Active() or batch.expired or ctx.pending
                or LocalPlayer.PlayerGui:FindFirstChild("DialogueGui")
                or LocalPlayer.Character~=character or remote.Parent~=character
                or (remaining and remaining<=0) then break end
            local skill="Destructive Power "..tier
            local ok,result=pcall(function()
                return ctx:Invoke(remote,"LearnSkill",{Skill=skill,SkillTreeType="Stand"})
            end)
            if not ctx:Active() then break end
            moduleLog(ok and result~=false and "INFO" or "WARN","[AutoPrestige][StandPower] "..skill.." returned: "..tostring(result))
            if not batch.expired then ctx:Wait(0.15) end
        end
        batch.inFlight=false
        batch.done=true
    end)
    local deadline=os.clock()+8
    while ctx:Active() and not batch.done and os.clock()<deadline do ctx:Wait(0.1) end
    if not batch.done then
        batch.expired=true
        moduleLog("WARN","[AutoPrestige][StandPower] Preparation window elapsed; no further requests in this batch")
    end
end

local function killNPC(npcName,playerDistance,dontDestroyOnKill,extraParameters)
    ctx:Check()
    prepareStandPower()
    ctx:Check()
    local combat=modules.CombatFarm
    if not combat or type(combat.DefeatTarget)~="function" then
        error("AP_COMBAT_API_MISSING",0)
    end
    local defeated,reason=combat:DefeatTarget(npcName,extraParameters)
    ctx:Check()
    if not defeated and reason then
        moduleLog("WARN","[AutoPrestige] Shared combat will retry "..tostring(npcName)..": "..tostring(reason))
    end
    return defeated==true
end

local function checkPrestige(level, prestige)
    local stats=LocalPlayer:FindFirstChild("PlayerStats")
    local prestigeValue=stats and stats:FindFirstChild("Prestige")
    local currentPrestige=tonumber(prestigeValue and prestigeValue.Value) or tonumber(prestige) or 0

    -- Once requested, keep the story worker parked on the Prestige transition
    -- until the server increments Prestige. On success, use the same server-hop
    -- handoff as the original script so the next Prestige starts in a fresh session.
    if ctx.prestigePendingFrom~=nil then
        local pendingFrom=tonumber(ctx.prestigePendingFrom) or currentPrestige
        if currentPrestige>pendingFrom then
            ctx.prestigePendingFrom=nil
            ctx.prestigeRequestRetryAt=nil
            auditStage("PRESTIGE_CONFIRMED",{from=pendingFrom,to=currentPrestige,level=tonumber(stats.Level.Value) or 0})
            moduleLog("INFO","[AutoPrestige] Prestige "..tostring(currentPrestige).." confirmed; requesting a clean server transfer to resume progression")

            -- A clean hop is preferred, but it is not a requirement for progression.
            -- Context:Hop deliberately raises AP_TRANSFER_NOT_REQUESTED when no eligible
            -- destination exists. Catch that locally so the AFK worker stays alive.
            local hopOk,hopErr=pcall(Teleport)
            if hopOk or ctx.transferPending or not ctx:Active() then
                return true
            end

            moduleLog("WARN","[AutoPrestige] Clean server hop unavailable; continuing this Prestige cycle in the current server: "..tostring(hopErr))
            local cycleOk,cycleErr=pcall(function()
                return ctx:EnsureStoryCycle()
            end)
            if not cycleOk then
                moduleLog("WARN","[AutoPrestige] Same-server Prestige cycle reset will retry on the next story scan: "..tostring(cycleErr))
            else
                moduleLog("INFO","[AutoPrestige] New Prestige cycle loaded in the current server; continuing AFK progression.")
            end
            return true
        end
    else
        local thresholdReached=(level>=35 and currentPrestige==0)
            or (level>=40 and currentPrestige==1)
            or (level>=45 and currentPrestige==2)
        if not thresholdReached then
            return false
        end
        ctx.prestigePendingFrom=currentPrestige
        ctx.prestigeRequestRetryAt=0
        moduleLog("INFO","[AutoPrestige] Level threshold reached for Prestige "..tostring(currentPrestige+1).."; opening Prestige Master through PromptTriggered")
        auditStage("PRESTIGE_THRESHOLD_REACHED",{level=tonumber(level) or 0,prestige=currentPrestige})
    end

    -- Retry at the original script's three-second cadence. Do not run story
    -- objectives or reopen Zeppeli while waiting for the Prestige value to change.
    if os.clock()>=(tonumber(ctx.prestigeRequestRetryAt) or 0) then
        ctx.prestigeRequestRetryAt=os.clock()+3
        local ok,sent,reason=pcall(endDialogue,"Prestige","Dialogue2","Option1")
        if not ok then
            moduleLog("WARN","[AutoPrestige] Prestige request raised an error; retrying: "..tostring(sent))
            auditStage("PRESTIGE_DIALOGUE_ERROR",{error=tostring(sent)})
        elseif sent~=true then
            moduleLog("WARN","[AutoPrestige] Prestige request was not sent; retrying: "..tostring(reason or sent))
        else
            auditStage("PRESTIGE_DIALOGUE_ATTEMPT",{from=currentPrestige,next=currentPrestige+1})
        end
    end
    return true
end

-- Post-story preparation only. One bounded, serial batch per Prestige cycle
-- and runtime; never buy Stand or unrelated character upgrades.
local hamonSkillBatch=nil
local function prepareHamonSkills()
    local stats=LocalPlayer.PlayerStats
    if not ctx.storyPreviouslyCompleted or stats.Spec.Value~="Hamon (William Zeppeli)" then
        return true
    end
    local prestige=tonumber(stats.Prestige.Value)
    if hamonSkillBatch and hamonSkillBatch.prestige==prestige then
        if hamonSkillBatch.done then return true end
        if os.clock()>=hamonSkillBatch.deadline then
            hamonSkillBatch.expired=true
            hamonSkillBatch.done=true
            moduleLog("WARN","[AutoPrestige][HamonSkills] Preparation window elapsed; continuing without further skill requests")
            return true
        end
        ctx:Wait(0.1)
        return false
    end
    if hamonSkillBatch and hamonSkillBatch.inFlight then return false end
    if ctx.pending or LocalPlayer.PlayerGui:FindFirstChild("DialogueGui") then
        ctx:Wait(0.1)
        return false
    end
    local character=LocalPlayer.Character
    local remote=character and character:FindFirstChild("RemoteFunction")
    if not remote then ctx:Wait(0.1); return false end
    local batch={prestige=prestige,deadline=os.clock()+12,done=false,inFlight=true}
    hamonSkillBatch=batch
    moduleLog("INFO","[AutoPrestige][HamonSkills] Preparing Breathing Technique and Hamon Punch I-III before Vampire combat")
    ctx:Spawn(function()
        local returned,failed=0,0
        -- Ascending prerequisites; total advertised cost of these six nodes is
        -- 10 points. The server remains the authority on available skill points.
        for _,skill in ipairs({
            "Breathing Technique I","Hamon Punch I",
            "Breathing Technique II","Hamon Punch II",
            "Breathing Technique III","Hamon Punch III",
        }) do
            if not ctx:Active() or batch.expired or os.clock()>=batch.deadline
                or ctx.pending or LocalPlayer.PlayerGui:FindFirstChild("DialogueGui")
                or LocalPlayer.Character~=character
                or tonumber(stats.Prestige.Value)~=prestige
                or stats.Spec.Value~="Hamon (William Zeppeli)" then break end
            local hum=character:FindFirstChildOfClass("Humanoid")
            if not hum or hum.Health<=0 or remote.Parent~=character then break end
            local ok,result=pcall(function()
                return ctx:Invoke(remote,"LearnSkill",{Skill=skill,SkillTreeType="Spec"})
            end)
            if not ctx:Active() then break end
            if ok and result~=false then
                returned=returned+1
                moduleLog("INFO","[AutoPrestige][HamonSkills] "..skill.." request returned: "..tostring(result))
            else
                failed=failed+1
                moduleLog("WARN","[AutoPrestige][HamonSkills] "..skill.." request failed/rejected: "..tostring(result))
            end
            if not batch.expired then ctx:Wait(0.15) end
        end
        batch.inFlight=false
        batch.done=true
        if ctx:Active() then
            moduleLog("INFO",("[AutoPrestige][HamonSkills] Batch finished: %d returned, %d failed; verify learned nodes in game")
                :format(returned,failed))
        end
    end)
    return false
end

local function normalizeQuestText(value)
    return tostring(value or ""):lower():gsub("[%c]+"," "):gsub("%s+"," "):gsub("^%s+",""):gsub("%s+$","")
end

local questTextCache
local function hasQuest(panel, questName)
    if not panel then return false end
    if panel:FindFirstChild(questName) then return true end

    -- Share a single normalized snapshot across the many title checks in a tick.
    local now=os.clock()
    if not questTextCache or questTextCache.panel~=panel or now-questTextCache.at>=0.12 then
        local values={}
        for _,object in ipairs(panel:GetDescendants()) do
            if object:IsA("TextLabel") or object:IsA("TextButton") then
                local value=normalizeQuestText(object.Text)
                if value~="" then values[#values+1]=value end
            end
        end
        questTextCache={panel=panel,at=now,values=values}
    end
    local wanted=normalizeQuestText(questName)
    for _,value in ipairs(questTextCache.values) do
        if value==wanted or value:find(wanted,1,true) then return true end
    end
    return false
end

local function hasOnlyGenericPatchRow(panel)
    if not panel then return false end
    local rows={}
    for _,child in ipairs(panel:GetChildren()) do
        if not child:IsA("UIListLayout") and not child:IsA("UIPadding") then
            rows[#rows+1]=child
        end
    end
    return #rows==1 and tostring(rows[1].Name):lower()=="patch"
end

local function questProgressState()
    local stats=LocalPlayer:FindFirstChild("PlayerStats")
    local progress=stats and stats:FindFirstChild("QuestProgress")
    local maximum=stats and stats:FindFirstChild("QuestMaxProgress")
    return tonumber(progress and progress.Value) or 0,tonumber(maximum and maximum.Value) or 0
end

local function hasKnownStoryQuest(panel,activeStoryIndex,koichiQuestAlreadyComplete,lucaDefeated,bucciaratiDefeated,pesciDefeated)
    -- The quest panel can keep completed rows visible after a handoff. Only count
    -- objectives at or beyond the current Storyline checkpoint; Koichi's one-time
    -- suitcase task is also retired as soon as #2 has completed it.
    local entries={
        {"Help Giorno by Defeating Security Guards",1},
        {"Defeat Leaky Eye Luca",3},
        {"Defeat Bucciarati",4},
        {"Return Koichi's Suitcase",2},
        {"Deliver Lighter to Giorno",5},
        {"Bring the Lighter to Giorno",5},
        {"Talk to the members of Bucciarati's gang",6},
        {"Meet the members of Bucciarati's gang",6},
        {"Talk to Fugo",6},
        {"Meet Fugo",6},
        {"Talk to Mista",7},
        {"Meet Mista",7},
        {"Talk to Narancia",8},
        {"Meet Narancia",8},
        {"Talk to Abbacchio",9},
        {"Meet Abbacchio",9},
        {"Talk to Bruno",10},
        {"Meet Bruno",10},
        {"Talk to Bucciarati",10},
        {"Meet Bucciarati",10},
        {"Talk to Trish",11},
        {"Meet Trish",11},
        {"Collect $5,000 To Cover For Popo's Real Fortune",10},
        {"Defeat Fugo And His Purple Haze",11},
        {"Defeat Pesci",12},
        {"Defeat Ghiaccio",12},
        {"Defeat Diavolo",17},
        {"Take down 3 vampires",nil},
    }
    for _,entry in ipairs(entries) do
        local name,sourceIndex=entry[1],entry[2]
        local fromEarlierStory=sourceIndex and activeStoryIndex and sourceIndex<activeStoryIndex
        local retiredKoichi=koichiQuestAlreadyComplete and name=="Return Koichi's Suitcase"
        local retiredLuca=lucaDefeated and name=="Defeat Leaky Eye Luca"
        local retiredBucciarati=bucciaratiDefeated and name=="Defeat Bucciarati"
        local retiredPesci=pesciDefeated and name=="Defeat Pesci"
        if not fromEarlierStory and not retiredKoichi and not retiredLuca
            and not retiredBucciarati and not retiredPesci and hasQuest(panel,name) then
            return true
        end
    end
    return false
end

local function autoStoryStep()
    if not autoPrestigeActive() then
        moduleLog("INFO", "[AutoPrestige] Disabled — autoStoryStep() returning.")
        return
    end

    local questPanel
    local questPanelWaitStarted=os.clock()
    ctx:Until(function() questPanel=LocalPlayer.PlayerGui:FindFirstChild("Quests",true); return questPanel~=nil end,nil,"quest panel")
    local questPanelWait=os.clock()-questPanelWaitStarted
    if questPanelWait>1.5 then
        moduleLog("INFO",("[AutoPrestige] Quest panel became available after %.1fs; continuing first objective scan"):format(questPanelWait))
    end
    ctx:QuestEntries(questPanel)
    ctx:EnsureStoryCycle() -- resets story state when Prestige changed; restores same-Prestige checkpoints

    local observedProgress,observedMaximum=questProgressState()
    local observedState=table.concat({
        tostring(LocalPlayer.PlayerStats.Level.Value),
        tostring(LocalPlayer.PlayerStats.Prestige.Value),
        tostring(LocalPlayer.PlayerStats.Stand.Value),
        tostring(LocalPlayer.PlayerStats.Spec.Value),
        tostring(observedProgress).."/"..tostring(observedMaximum)
    },"|")
    if observedState~=ctx.lastAutoStoryState then
        ctx.lastAutoStoryState=observedState
        moduleLog("INFO","[AutoPrestige] Progression snapshot: Level="
            ..tostring(LocalPlayer.PlayerStats.Level.Value)
            .." Prestige="..tostring(LocalPlayer.PlayerStats.Prestige.Value)
            .." Stand="..tostring(LocalPlayer.PlayerStats.Stand.Value)
            .." Spec="..tostring(LocalPlayer.PlayerStats.Spec.Value)
            .." Quest="..tostring(observedProgress).."/"..tostring(observedMaximum))
    end
    local observedStand=LocalPlayer.PlayerStats.Stand.Value
    if getgenv().standList[observedStand] and ctx.lastAcceptedStandLog~=observedStand then
        ctx.lastAcceptedStandLog=observedStand
        moduleLog("INFO","[AutoPrestige] Valid Stand confirmed: "..tostring(observedStand).."; continuing Storyline progression")
    end

    if LocalPlayer.PlayerStats.Level.Value >= 25 and LocalPlayer.PlayerStats.Prestige.Value >= 1
    and ctx.requiemAttemptedPrestige~=tonumber(LocalPlayer.PlayerStats.Prestige.Value)
    and modules.Inventory:FindConsumableTool("Requiem Arrow")
    and (LocalPlayer.PlayerStats.Stand.Value == "King Crimson" or LocalPlayer.PlayerStats.Stand.Value == "Star Platinum") then
        ctx.requiemAttemptedPrestige=tonumber(LocalPlayer.PlayerStats.Prestige.Value)
        local evolved,reason=useItem("Requiem Arrow", "V")
        if not evolved then
            moduleLog("WARN","[AutoPrestige][AutoRequiem] Optional evolution deferred: "..tostring(reason).."; no second activation this cycle/runtime")
        end
        return true -- next iteration resumes normal progression; no unbounded Stand wait
    end

    if LocalPlayer.PlayerStats.Spec.Value == "None" and LocalPlayer.PlayerStats.Level.Value >= 25 then
        local function collectAndSell(toolName, amount)
            if LocalPlayer.PlayerStats.Money.Value>=10000 then return end
            farmItem(toolName, 1, true)
            endDialogue("Merchant", "Dialogue5", "Option2")
        end

        if not LocalPlayer.Backpack:FindFirstChild("Zeppeli's Hat") then
            farmItem("Zeppeli's Hat", 1)
        end

        if LocalPlayer.PlayerStats.Money.Value <= 10000 then
            moduleLog("INFO", "[AutoPrestige] Low money — collecting and selling items for Hamon.")
            collectAndSell("Mysterious Arrow", 25)
            collectAndSell("Rokakaka", 25)
            collectAndSell("Diamond", 10)
            collectAndSell("Steel Ball", 10)
            collectAndSell("Quinton's Glove", 10)
            collectAndSell("Pure Rokakaka", 10)
            collectAndSell("Rib Cage of The Saint's Corpse", 10)
            collectAndSell("Ancient Scroll", 10)
            collectAndSell("Clackers", 10)
            collectAndSell("Caesar's Headband", 10)
        end

        if LocalPlayer.Backpack:FindFirstChild("Zeppeli's Hat") then
            local hat=LocalPlayer.Backpack:FindFirstChild("Zeppeli's Hat")
            if not hat then farmItem("Zeppeli's Hat",1); hat=LocalPlayer.Backpack:FindFirstChild("Zeppeli's Hat") end
            LocalPlayer.Character.Humanoid:EquipTool(hat)
            local beforeSpec=LocalPlayer.PlayerStats.Spec.Value
            ctx:Dialogue("Lisa Lisa",{"Option1"},function()
                return LocalPlayer.PlayerStats.Spec.Value~=beforeSpec
            end,"Hamon purchase")
            task.wait(10)
            return true
        else
            Teleport()
        end
    end

    local questProgress,questMaxProgress=questProgressState()
    local questIncomplete=questMaxProgress>0 and questProgress<questMaxProgress
    local questComplete=questMaxProgress>0 and questProgress>=questMaxProgress

    -- Fresh YBA accounts can render only a generic "Patch" row. Giorno's
    -- first Security Guard mission is the known 5-step objective; use the
    -- replicated quest counter instead of scanning the entire PlayerGui.
    local genericPatchActive=hasOnlyGenericPatchRow(questPanel) and questMaxProgress>0

    -- Reconcile the saved checkpoint before objective mapping. Never discard a
    -- valid Storyline checkpoint based on Level alone; live objective text and
    -- the per-Prestige high-water mark decide which dialogue is next.
    local storyLevel=tonumber(LocalPlayer.PlayerStats.Level.Value) or 0
    local storyPrestige=tonumber(LocalPlayer.PlayerStats.Prestige.Value) or 0
    local storyCycleOpen=not ctx.storyPreviouslyCompleted

    local storyObjective,mappedStorySource=ctx:StoryObjective()
    local function storyIndex(source)
        return tonumber(tostring(source or ""):match("^Storyline #(%d+)$"))
    end
    local activeStoryIndex=math.max(storyIndex(ctx.storySource) or 0,tonumber(ctx.storyHighWaterIndex) or 0)
    local objectiveStoryIndex=storyIndex(mappedStorySource)
    if ctx.lucaDefeated and storyObjective=="Defeat Leaky Eye Luca" then
        if not ctx.lastIgnoredLucaObjective then
            ctx.lastIgnoredLucaObjective=true
            moduleLog("INFO","[AutoPrestige] Ignoring stale Luca quest row; Luca defeat is already checkpointed")
        end
        storyObjective=nil
        mappedStorySource=nil
        objectiveStoryIndex=nil
    elseif ctx.bucciaratiDefeated and storyObjective=="Defeat Bucciarati" then
        storyObjective=nil
        mappedStorySource=nil
        objectiveStoryIndex=nil
    elseif (ctx.pesciDefeated or ctx.pesciTurnedIn) and storyObjective=="Defeat Pesci" then
        if not ctx.lastIgnoredPesciObjective then
            ctx.lastIgnoredPesciObjective=true
            moduleLog("INFO","[AutoPrestige] Ignoring stale Pesci objective; Pesci is already defeated in this Prestige cycle")
        end
        storyObjective=nil
        mappedStorySource=nil
        objectiveStoryIndex=nil
    else
        ctx.lastIgnoredPesciObjective=nil
    end
    if objectiveStoryIndex and activeStoryIndex>objectiveStoryIndex then
        local staleKey=tostring(mappedStorySource).."<"..tostring(ctx.storySource or "none")
        if ctx.lastIgnoredStoryObjective~=staleKey then
            ctx.lastIgnoredStoryObjective=staleKey
            moduleLog("INFO","[AutoPrestige] Ignoring stale Storyline objective "..tostring(mappedStorySource)
                .." because the current cycle has already reached Storyline #"..tostring(activeStoryIndex))
        end
        storyObjective=nil
        mappedStorySource=nil
        objectiveStoryIndex=nil
    else
        ctx.lastIgnoredStoryObjective=nil
    end
    local function hasCurrentStoryQuest(panel,name,sourceIndex)
        return (not sourceIndex or activeStoryIndex<=sourceIndex) and hasQuest(panel,name)
    end

    -- Storyline #2 completes the one-time suitcase handoff. Its completed row
    -- can linger in PlayerGui, so do not let it block the #2 -> #3 Giorno handoff.
    local hasKoichiSuitcase=hasKoichiSuitcaseItem()
    local koichiQuestAlreadyComplete=not hasKoichiSuitcase
        and (activeStoryIndex>=3 or (activeStoryIndex>=2 and questComplete))
    local koichiSuitcaseQuest=hasKoichiSuitcase or (not koichiQuestAlreadyComplete
        and (storyObjective=="Return Koichi's Suitcase"
            or hasCurrentStoryQuest(questPanel,"Return Koichi's Suitcase",2)))
    local backpack=LocalPlayer:FindFirstChildOfClass("Backpack")
    local character=LocalPlayer.Character
    local hasLighter=(backpack and backpack:FindFirstChild("Lighter")~=nil)
        or (character and character:FindFirstChild("Lighter")~=nil)
        or hasCurrentStoryQuest(questPanel,"Deliver Lighter to Giorno",5)
        or hasCurrentStoryQuest(questPanel,"Bring the Lighter to Giorno",5)
    local talkObjective=storyObjective and (
        storyObjective:lower():find("talk to",1,true)
        or storyObjective:lower():find("meet ",1,true)
        or storyObjective:lower():find("deliver lighter",1,true)
    )
    local genericGiornoGuardQuest=activeStoryIndex<=1
        and genericPatchActive and questMaxProgress==5 and questProgress<questMaxProgress
    local isSecurityQuest=genericGiornoGuardQuest
        or storyObjective=="Help Giorno by Defeating Security Guards"
        or hasCurrentStoryQuest(questPanel,"Help Giorno by Defeating Security Guards",1)
    -- A confirmed Giorno #3 checkpoint plus the active one-step objective
    -- identifies the Luca fight even while the old Koichi label is fading.
    -- Never use this route for a completed counter, later story or saved kill.
    local genericLucaQuest=storyCycleOpen and activeStoryIndex==3 and ctx.storySource=="Storyline #3"
        and storyLevel>=4 and storyLevel<7
        and genericPatchActive and questMaxProgress==1 and questProgress==0
        and not ctx.lucaDefeated and not ctx.lucaTurnedIn and not ctx.bucciaratiDefeated
        and not hasKoichiSuitcase and not hasLighter
        and (not storyObjective or storyObjective=="Talk to Giorno" or storyObjective=="Defeat Leaky Eye Luca")
    local isLucaQuest=not ctx.lucaDefeated and (genericLucaQuest
        or storyObjective=="Defeat Leaky Eye Luca"
        or hasCurrentStoryQuest(questPanel,"Defeat Leaky Eye Luca",3))
    local isBucciaratiQuest=not ctx.bucciaratiDefeated and (storyObjective=="Defeat Bucciarati"
        or hasCurrentStoryQuest(questPanel,"Defeat Bucciarati",4)
        or (ctx.lucaTurnedIn==true and activeStoryIndex>=3 and activeStoryIndex<=4
            and questMaxProgress==1 and questProgress<questMaxProgress
            and (not storyObjective or storyObjective=="Defeat Bucciarati")))
    local isMoneyQuest=storyObjective=="Collect $5,000 To Cover For Popo's Real Fortune"
        or hasCurrentStoryQuest(questPanel,"Collect $5,000 To Cover For Popo's Real Fortune",10)
    if isMoneyQuest and (activeStoryIndex>=11 or ctx.fugoDefeated or ctx.postFugoNextMista) then
        if not ctx.lastMoneyQuestStaleLog then
            ctx.lastMoneyQuestStaleLog=true
            moduleLog("INFO","[AutoPrestige] Trish Storyline #11 already accepted; ignoring the stale $5,000 objective while the Fugo mission refreshes")
        end
        isMoneyQuest=false
    elseif not isMoneyQuest then
        ctx.lastMoneyQuestStaleLog=nil
    end
    -- The paid Trish #11 mission has a one-step counter. When its acceptance
    -- was confirmed, the previous money/talk label is not a reason to reopen it.
    local genericFugoQuest=storyCycleOpen and activeStoryIndex==11 and ctx.storySource=="Storyline #11"
        and genericPatchActive and questMaxProgress==1 and questProgress==0
        and not ctx.fugoDefeated and not ctx.fugoTurnedIn and not ctx.postFugoNextMista
        and not ctx.pesciDefeated and not ctx.pesciTurnedIn
        and (ctx.fugoAcceptedPrestige==storyPrestige or (storyLevel>=13 and storyLevel<16))
        and (not storyObjective or storyObjective=="Talk to Trish"
            or storyObjective=="Defeat Fugo And His Purple Haze")
    local isFugoQuest=not ctx.fugoDefeated and not ctx.fugoTurnedIn and (
        genericFugoQuest or storyObjective=="Defeat Fugo And His Purple Haze"
        or hasCurrentStoryQuest(questPanel,"Defeat Fugo",11))
    local isPesciQuest=not (ctx.pesciDefeated or ctx.pesciTurnedIn)
        and (storyObjective=="Defeat Pesci"
            or hasCurrentStoryQuest(questPanel,"Defeat Pesci",12))
    local isGhiaccioQuest=storyObjective=="Defeat Ghiaccio"
        or hasCurrentStoryQuest(questPanel,"Defeat Ghiaccio",12)
    local isDiavoloQuest=storyObjective=="Defeat Diavolo"
        or hasCurrentStoryQuest(questPanel,"Defeat Diavolo",17)
    -- Resolve combat before old dialogue/money branches. Prefer the latest
    -- recognized boss objective within the current cycle, not an old row.
    local combatStage=isDiavoloQuest and 17 or isGhiaccioQuest and 13 or isPesciQuest and 12
        or isFugoQuest and 11 or isBucciaratiQuest and 4 or isLucaQuest and 3 or isSecurityQuest and 1 or 0
    if combatStage>=3 then
        isSecurityQuest=false
        if not hasKoichiSuitcase then koichiSuitcaseQuest=false end
    end
    if combatStage>3 then isLucaQuest=false end
    if combatStage>4 then isBucciaratiQuest=false end
    if combatStage>=11 then isMoneyQuest=false end
    if combatStage>11 then isFugoQuest=false end
    if combatStage>12 then isPesciQuest=false end
    if combatStage>13 then isGhiaccioQuest=false end
    if combatStage>0 then talkObjective=false end
    local hasHamonSpec=LocalPlayer.PlayerStats.Spec.Value=="Hamon (William Zeppeli)"
    local function vampireQuestIsActive(fingerprintBeforeDialogue)
        local livePanel=LocalPlayer.PlayerGui:FindFirstChild("Quests",true) or questPanel
        for _,title in ipairs({
            "Take down 3 vampires",
            "Kill 3 Vampires",
            "Defeat 3 Vampires",
            "Kill 3 vampires",
            "Defeat 3 vampires",
        }) do
            if hasQuest(livePanel,title) then
                if hasHamonSpec then ctx.vampireQuestQuestConfirmed=true end
                return true
            end
        end

        if hasHamonSpec then
            local progress,maxProgress=questProgressState()
            local genericPatch=hasOnlyGenericPatchRow(livePanel)

            -- On rejoin, the game may expose only Patch + the 0/3 counter.
            -- A completed Storyline #14 checkpoint plus Hamon makes that
            -- three-step objective the repeatable Zeppeli vampire mission.
            if ctx.storyPreviouslyCompleted and genericPatch
                and maxProgress==3 and progress<maxProgress then
                if not ctx.vampireQuestQuestConfirmed then
                    moduleLog("INFO","[AutoPrestige] Resumed active Zeppeli vampire quest from generic Patch counter "
                        ..tostring(progress).."/"..tostring(maxProgress).."; skipping NPC dialogue")
                end
                ctx.vampireQuestQuestConfirmed=true
                return true
            end

            -- Some YBA clients render Zeppeli's accepted mission only as a
            -- generic Patch row. Keep the confirmation after the dialogue
            -- closes; 0/3 through 2/3 is still the same active vampire quest.
            if ctx.vampireQuestQuestConfirmed then
                if maxProgress==3 and progress<maxProgress then
                    return true
                end
                if maxProgress>0 and progress>=maxProgress then
                    ctx.vampireQuestQuestConfirmed=false
                end
            end

            -- The first confirmation is allowed only while the specific
            -- Zeppeli dialogue is open and the generic quest fingerprint changes.
            if fingerprintBeforeDialogue and ctx.pending and ctx.pending.dialogueSeen then
                local changed=maxProgress==3 and progress<maxProgress
                    and ctx:QuestFingerprint()~=fingerprintBeforeDialogue
                if changed then
                    ctx.vampireQuestQuestConfirmed=true
                    return true
                end
            end
        end
        return false
    end

    -- This account may finish the last Giorno dialogue manually. A Level 25+
    -- player with Hamon, a confirmed #14 checkpoint and no remaining main-story
    -- objective has moved to the Vampire/Hamon prestige loop; never reopen #14.
    local currentStoryIndex=tonumber(tostring(ctx.storySource or ""):match("^Storyline #(%d+)$")) or 0
    local storyCheckpointIndex=math.max(tonumber(ctx.storyHighWaterIndex) or 0,currentStoryIndex)
    local noMainStoryObjective=not koichiSuitcaseQuest and not genericGiornoGuardQuest
        and not isSecurityQuest and not isLucaQuest and not isBucciaratiQuest
        and not isMoneyQuest and not isFugoQuest and not isPesciQuest
        and not isGhiaccioQuest and not isDiavoloQuest and not talkObjective
    if not ctx.storyPreviouslyCompleted and not ctx.storyDiavoloDefeated
        and hasHamonSpec and storyLevel>=25 and storyCheckpointIndex>=14
        and noMainStoryObjective then
        moduleLog("INFO","[AutoPrestige] Recognized completed main Storyline from Level 25+, Hamon and cleared #14 checkpoint; switching to Vampire prestige route")
        local markedOk,marked=pcall(function() return ctx:MarkStoryCompleted() end)
        if not markedOk or marked~=true then
            moduleLog("WARN","[AutoPrestige] Could not persist manually completed Storyline checkpoint: "..tostring(marked))
        else
            auditStage("MANUAL_STORY_COMPLETION",{source="Storyline #14",reason="Hamon + Level 25+ + no main-story objective"})
        end
    end
    local auditStoryState=table.concat({
        tostring(storyObjective or "none"),
        tostring(mappedStorySource or "none"),
        tostring(ctx.storySource or "none"),
        tostring(questProgress).."/"..tostring(questMaxProgress),
        tostring(storyLevel),
        tostring(storyPrestige)
    },"|")
    if ctx.lastRemoteAuditStoryState~=auditStoryState then
        ctx.lastRemoteAuditStoryState=auditStoryState
        auditStage("STORY_STATE",{
            objective=storyObjective or "none",
            nextSource=mappedStorySource or "none",
            checkpoint=ctx.storySource or "none",
            quest=tostring(questProgress).."/"..tostring(questMaxProgress),
            level=storyLevel,
            prestige=storyPrestige
        })
    end
    local mappedCombatQuest=isSecurityQuest or isLucaQuest or isBucciaratiQuest
        or isMoneyQuest or isFugoQuest or isPesciQuest or isGhiaccioQuest or isDiavoloQuest
    local namedStoryQuest=hasKnownStoryQuest(questPanel,activeStoryIndex,koichiQuestAlreadyComplete,
        ctx.lucaDefeated==true,ctx.bucciaratiDefeated==true,ctx.pesciDefeated==true or ctx.pesciTurnedIn==true)
        or koichiSuitcaseQuest or mappedCombatQuest
    local knownStoryQuest=genericGiornoGuardQuest or namedStoryQuest

    -- A confirmed boss defeat is durable. Retry only its hand-in dialogue;
    -- never refarm the same NPC because an old quest title remains visible.
    if storyCycleOpen and ctx.lucaDefeated and not ctx.lucaTurnedIn and combatStage>3 then
        saveStoryMilestone("lucaTurnedIn")
    end
    if storyCycleOpen and ctx.bucciaratiDefeated and not ctx.bucciaratiTurnedIn and combatStage>=11 then
        saveStoryMilestone("bucciaratiTurnedIn")
    end
    if ctx.lucaDefeated and not ctx.lucaTurnedIn then
        moduleLog("INFO","[AutoPrestige] Luca already defeated; retrying Giorno Storyline #3 for the Bruno handoff")
        if storyDialogue("Storyline #3","Defeat Bucciarati") then
            saveStoryMilestone("lucaTurnedIn")
            ctx:Wait(0.2)
        else
            ctx:Wait(1)
        end
        return true
    end
    if ctx.bucciaratiDefeated and not ctx.bucciaratiTurnedIn then
        moduleLog("INFO","[AutoPrestige] Bruno already defeated; retrying Storyline #4 handoff instead of refarming")
        if storyDialogue("Storyline #4") then
            saveStoryMilestone("bucciaratiTurnedIn")
            ctx:Wait(0.2)
        else
            ctx:Wait(1)
        end
        return true
    end

    -- A completed Fugo fight is durable; a narrative hint is not quest credit.
    -- Let a live Pesci/Ghiaccio objective win, otherwise follow the old #11/#12 route.
    if not ctx.storyPreviouslyCompleted and not ctx.pesciDefeated and not ctx.fugoTurnedIn and not isFugoQuest then
        if isPesciQuest or isGhiaccioQuest or isDiavoloQuest then
            saveStoryMilestone("fugoTurnedIn")
            ctx.postFugoNextMista=nil
        elseif ctx.postFugoNextMista or ctx.fugoDefeated
            or ((ctx.storySource=="Storyline #10" or ctx.storySource=="Storyline #11")
                and storyLevel>=16 and storyLevel<=17 and (questComplete or questMaxProgress==0)
                and not isFugoQuest and not isSecurityQuest and not isLucaQuest and not isBucciaratiQuest) then
            local target=ctx.postFugoNextMista and "Storyline #12" or "Storyline #11"
            local retryAt=ctx.storyDialogueRetryAfter and ctx.storyDialogueRetryAfter[target] or 0
            if os.clock()<(tonumber(retryAt) or 0) then ctx:Wait(0.5); return true end
            moduleLog("INFO","[AutoPrestige][PostFugo] Resuming "..target.." without repeating the gang or money stages")
            if storyDialogue(target,target=="Storyline #12" and "Post-Fugo Mista" or "Defeat Pesci") then
                saveStoryMilestone("fugoTurnedIn")
                ctx.postFugoNextMista=nil
            end
            ctx:Wait(0.2)
            return true
        end
    end

    if ctx.pesciDefeated and not ctx.pesciTurnedIn then
        if isGhiaccioQuest or isDiavoloQuest then
            moduleLog("INFO","[AutoPrestige] Ghiaccio quest is already active; confirming Mista #12 handoff without refarming Pesci")
            saveStoryMilestone("pesciTurnedIn")
        else
            moduleLog("INFO","[AutoPrestige] Pesci is already defeated; retrying Mista Storyline #12 for the Ghiaccio quest")
            if storyDialogue("Storyline #12","Defeat Ghiaccio") then
                saveStoryMilestone("pesciTurnedIn")
            end
            ctx:Wait(0.5)
            return true
        end
    end

    -- A manually accepted Ghiaccio mission is stronger evidence than the
    -- previous dialogue checkpoint. Persist it before any dialogue handoff.
    if isGhiaccioQuest and not ctx.storyPreviouslyCompleted then
        -- A visible Ghiaccio objective proves the Mista #12 handoff happened,
        -- even when the user accepted it manually after an interrupted Pesci turn-in.
        ctx.pesciDefeated=true
        ctx.pesciTurnedIn=true
        local checkpointSource="Storyline #12"
        -- Computed against THIS Prestige cycle's record only (never an earlier cycle's).
        local record=ctx:LoadStoryRecord(storyPrestige)
        local previousIndex=tonumber(record.index) or 0
        local previousHigh=tonumber(record.highestIndex) or previousIndex
        local checkpointIndex=math.max(previousIndex,12)
        local checkpointSavedSource=checkpointIndex==14 and checkpointSource or (record.source or checkpointSource)
        local highestIndex=math.max(previousHigh,12)
        local highestSource=highestIndex==14 and checkpointSource or (record.highestSource or record.source or checkpointSavedSource)
        local currentIndex=tonumber(tostring(ctx.storySource or ""):match("^Storyline #(%d+)$")) or 0
        local changed=previousIndex~=checkpointIndex or previousHigh~=highestIndex
            or record.source~=checkpointSavedSource or record.highestSource~=highestSource
            or record.pesciDefeated~=true or record.pesciTurnedIn~=true
        if changed then
            local persisted,persistErr=ctx:SaveStoryRecord(function(r)
                r.index=checkpointIndex; r.source=checkpointSavedSource
                r.highestIndex=highestIndex; r.highestSource=highestSource
                r.pesciDefeated=true; r.pesciTurnedIn=true
            end)
            if persisted then
                moduleLog("INFO","[SessionResume] Active Defeat Ghiaccio quest confirmed from Mista #12; saved checkpoint at Prestige "
                    ..tostring(storyPrestige).." (this cycle only)")
            else
                moduleLog("WARN","[SessionResume] Could not persist active Ghiaccio checkpoint: "..tostring(persistErr))
            end
        end
        if checkpointIndex>=currentIndex then ctx.storySource=checkpointSavedSource end
        ctx.storyHighWaterIndex=highestIndex
        ctx.storyResumeSource=highestSource
    end

    -- Prestige carryover removed: every Prestige restarts the Storyline (storyResumeAfterPrestige is always false).
    ctx.storyResumeAfterPrestige=false

    if ctx.storyPreviouslyCompleted then
        koichiSuitcaseQuest=false
        talkObjective=false
        isSecurityQuest=false
        isLucaQuest=false
        isBucciaratiQuest=false
        isMoneyQuest=false
        isFugoQuest=false
        isPesciQuest=false
        isGhiaccioQuest=false
        isDiavoloQuest=false
        mappedCombatQuest=false
        namedStoryQuest=false
        genericGiornoGuardQuest=false
        knownStoryQuest=false
    end

    -- Generic Patch/Sample rows may be unrelated side quests. Only the confirmed
    -- StoryObjective mapper or a live known Storyline NPC can authorize dialogue.
    -- A restart can happen after XenonLock has already defeated a boss.
    -- If the replicated objective counter is complete, go straight to its exact
    -- quest-giver dialogue instead of waiting for a boss that has already despawned.
    if questComplete and mappedCombatQuest then
        local turnInSource=nil
        if isSecurityQuest then
            turnInSource="Storyline #1"
        elseif isLucaQuest then
            turnInSource="Storyline #3"
        elseif isBucciaratiQuest then
            turnInSource="Storyline #4"
        elseif isFugoQuest then
            turnInSource="Storyline #11"
        elseif isPesciQuest then
            turnInSource="Storyline #12"
        elseif isGhiaccioQuest then
            turnInSource="Storyline #14"
        elseif isDiavoloQuest then
            turnInSource="Storyline #14"
        end
        if turnInSource then
            moduleLog("INFO","[AutoPrestige] Completed story objective detected; resuming turn-in at "..turnInSource)
            if isDiavoloQuest then ctx:MarkDiavoloDefeated() end
            local turnInConfirmed=false
            if isFugoQuest then
                saveStoryMilestone("fugoDefeated")
                turnInConfirmed=storyDialogue(turnInSource,"Defeat Pesci")
                if turnInConfirmed then saveStoryMilestone("fugoTurnedIn") end
            elseif isPesciQuest then
                ctx.pesciDefeated=true
                saveStoryMilestone("pesciDefeated")
                turnInConfirmed=storyDialogue(turnInSource,"Defeat Ghiaccio")
                if turnInConfirmed then saveStoryMilestone("pesciTurnedIn") end
            elseif isGhiaccioQuest then
                turnInConfirmed=storyDialogue(turnInSource,"Defeat Diavolo")
            elseif isDiavoloQuest then
                turnInConfirmed=storyDialogue(turnInSource,"Final story reward")
            else
                turnInConfirmed=storyDialogue(turnInSource)
            end
            if isDiavoloQuest and turnInConfirmed then
                ctx.storyFinalComplete=true
                ctx:MarkStoryCompleted()
                moduleLog("INFO","[AutoPrestige] Final Storyline #14 dialogue confirmed after recovery")
            end
            ctx:Wait(0.2)
            return true
        end
    end

    if koichiSuitcaseQuest then
        if not ctx.koichiSuitcaseTurnInActive then
            ctx.koichiSuitcaseTurnInActive=true
            moduleLog("INFO","[AutoPrestige] Koichi's Suitcase detected; repeatedly checking the Storyline #2 handoff until the actual Tool is returned")
            auditStage("KOICHI_SUITCASE_HANDOFF_BEGIN",{
                toolPresent=hasKoichiSuitcase,
                objective=storyObjective or "not rendered",
                checkpoint=ctx.storySource or "none",
                quest=tostring(questProgress).."/"..tostring(questMaxProgress)
            })
        end
        local handedIn,reason=storyDialogue("Storyline #2","Return Koichi's Suitcase")
        if handedIn then
            ctx.koichiSuitcaseTurnInActive=nil
            moduleLog("INFO","[AutoPrestige] Koichi accepted the suitcase; delivery Tool is no longer in Backpack/Character")
            auditStage("KOICHI_SUITCASE_HANDOFF_CONFIRMED",{source="Storyline #2"})
        elseif reason~="retry cooldown" and not ctx.koichiSuitcaseRetryLogged then
            ctx.koichiSuitcaseRetryLogged=true
            moduleLog("WARN","[AutoPrestige] Koichi suitcase handoff is not confirmed yet; will retry safely: "..tostring(reason))
        elseif reason=="retry cooldown" then
            ctx.koichiSuitcaseRetryLogged=nil
        end
        ctx:Wait(0.5)
        return true
    else
        ctx.koichiSuitcaseTurnInActive=nil
        ctx.koichiSuitcaseRetryLogged=nil
    end

    -- A dialogue confirmed in this session authorizes the next dialogue-only
    -- gang handoff even while the previous objective label is fading out.
    -- Never override a live combat/money objective, a pending delivery, or a later stage.
    local gangNextIndex=activeStoryIndex+1
    if not ctx.storyPreviouslyCompleted and activeStoryIndex>=5 and activeStoryIndex<=9
        and ctx.gangConfirmedSource==ctx.storySource
        and not ctx.fugoDefeated and not ctx.fugoTurnedIn
        and storyIndex(ctx.storySource)==activeStoryIndex
        and not mappedCombatQuest and not hasKoichiSuitcase
        and not (backpack and backpack:FindFirstChild("Lighter"))
        and not (character and character:FindFirstChild("Lighter"))
        and (not objectiveStoryIndex or objectiveStoryIndex<=gangNextIndex) then
        local nextSource="Storyline #"..tostring(gangNextIndex)
        local retryAt=ctx.storyDialogueRetryAfter and ctx.storyDialogueRetryAfter[nextSource] or 0
        if os.clock()>=(tonumber(retryAt) or 0) then
            moduleLog("INFO","[AutoPrestige][GangHandoff] Confirmed "..ctx.storySource.." -> "..nextSource)
        end
        storyDialogue(nextSource)
        return true
    end

    -- Recover cleanly when the executor/runtime is restarted mid-story. Only
    -- talk objectives get mapped here; combat targets remain handled by XenonLock.
    if talkObjective and mappedStorySource
        and (mappedStorySource~=ctx.storySource or storyObjective=="Talk to Abbacchio")
        and not mappedCombatQuest then
        local retryAt=ctx.storyDialogueRetryAfter and ctx.storyDialogueRetryAfter[mappedStorySource] or 0
        if os.clock()<(tonumber(retryAt) or 0) then ctx:Wait(0.5); return true end
        ctx.lastGangResumeWait=nil
        moduleLog("INFO","[AutoPrestige] Story talk objective mapped to "..mappedStorySource
            .." ("..tostring(storyObjective)..")")
        if storyObjective=="Talk to Trish after Fugo" then
            storyDialogue(mappedStorySource,"Defeat Pesci")
        elseif storyObjective=="Talk to Abbacchio" then
            storyDialogue(mappedStorySource,"Talk to Bruno")
        elseif storyObjective=="Talk to Bruno at the castle" then
            storyDialogue(mappedStorySource,"Post-Bruno handoff")
        elseif storyObjective=="Talk to Giorno about Diavolo" then
            storyDialogue(mappedStorySource,"Defeat Diavolo")
        else
            storyDialogue(mappedStorySource)
        end
        ctx:Wait(0.2)
        return true
    end

    -- A restored gang checkpoint is historical, not a live quest. If the
    -- game has no active counter, inspect one dialogue from the last recorded
    -- handoff and follow explicit forward directions, without crediting quests.
    if not ctx.storyPreviouslyCompleted and activeStoryIndex>=5 and activeStoryIndex<=9
        and ctx.gangConfirmedSource~=ctx.storySource and not mappedCombatQuest then
        local hint=ctx.gangNarrativeNext
        local target=hint or ("Storyline #"..tostring(activeStoryIndex+1))
        local targetIndex=storyIndex(target)
        ctx.gangRecoveryProbes=ctx.gangRecoveryProbes or {}
        if (questComplete or questMaxProgress==0)
            and targetIndex and targetIndex>activeStoryIndex and targetIndex<=10
            and not hasKoichiSuitcase and not hasLighter
            and (not objectiveStoryIndex or objectiveStoryIndex<=targetIndex)
            and not ctx.gangRecoveryProbes[target] then
            local retryAt=ctx.storyDialogueRetryAfter and ctx.storyDialogueRetryAfter[target] or 0
            if os.clock()<(tonumber(retryAt) or 0) then ctx:Wait(0.5); return true end
            ctx.gangRecoveryProbes[target]=true
            ctx.gangNarrativeNext=nil
            moduleLog("INFO","[SessionResume][Narrative] "..(hint and "Following dialogue direction to " or "Inspecting dialogue at ")..target)
            storyDialogue(target)
            return true
        end
        local signature=tostring(ctx.storySource).."|"..tostring(storyObjective).."|"..tostring(questProgress).."/"..tostring(questMaxProgress).."|"..target
        if ctx.lastGangResumeWait~=signature then
            ctx.lastGangResumeWait=signature
            moduleLog("INFO","[SessionResume][Narrative] Waiting for readable direction or live objective; saved checkpoint="..tostring(ctx.storySource)
                .."; visible objective="..tostring(storyObjective or "none")
                .."; counter="..tostring(questProgress).."/"..tostring(questMaxProgress))
        end
        ctx:Wait(1)
        return true
    end

    -- An accepted main-story objective always has priority over a saved
    -- dialogue handoff. In particular, never open Storyline #14 while the
    -- active Defeat Ghiaccio quest is waiting to be completed.
    if not knownStoryQuest and not mappedCombatQuest and not talkObjective
        and advanceKnownStoryDialogue() then
        return true
    end

    -- Recover the final handoff after an executor restart: once Diavolo's
    -- defeat was saved, Storyline #14 must now close the story, not re-accept him.
    if not knownStoryQuest and not mappedCombatQuest and not talkObjective
        and ctx.storyDiavoloDefeated and not ctx.storyPreviouslyCompleted then
        local retryAt=tonumber(ctx.lastPostDiavoloRecoveryAt) or 0
        if os.clock()-retryAt>=12 then
            ctx.lastPostDiavoloRecoveryAt=os.clock()
            local available,reason=ctx:HasStoryDefinition("Storyline #14")
            if available then
                moduleLog("INFO","[AutoPrestige] Post-Diavolo recovery: opening final Storyline #14 dialogue and waiting for it to close")
                auditStage("POST_DIAVOLO_RECOVERY",{checkpoint="Storyline #14",expected="final dialogue closed"})
                local completed=storyDialogue("Storyline #14","Final story reward")
                if completed then
                    ctx.storyFinalComplete=true
                    ctx:MarkStoryCompleted()
                end
            else
                moduleLog("WARN","[AutoPrestige] Giorno Storyline #14 definition is not replicated yet: "..tostring(reason))
            end
        end
        return true
    end

    -- Storyline #14 is the observed direct handoff before and after Diavolo;
    -- do not route through Mista or Bruno Storylines #15/#16.
    if not knownStoryQuest and not mappedCombatQuest and not talkObjective
        and not ctx.storyPreviouslyCompleted and not ctx.storyDiavoloDefeated
        and ctx.storySource=="Storyline #14"
        and storyCycleOpen and storyLevel>=20 and storyLevel<50 then
        local retryAt=tonumber(ctx.lastPostGhiaccioRecoveryAt) or 0
        if os.clock()-retryAt>=12 then
            ctx.lastPostGhiaccioRecoveryAt=os.clock()
            local available,reason=ctx:HasStoryDefinition("Storyline #14")
            if available then
                moduleLog("INFO","[AutoPrestige] Post-Ghiaccio recovery: checkpoint #14 found with no active story quest; reopening the observed Storyline #14 direct handoff and requiring Defeat Diavolo")
                auditStage("POST_GHIACCIO_RECOVERY",{checkpoint="Storyline #14",next="Defeat Diavolo"})
                storyDialogue("Storyline #14","Defeat Diavolo")
            else
                moduleLog("WARN","[AutoPrestige] Giorno Storyline #14 definition is not replicated yet: "..tostring(reason))
            end
        end
        return true
    end

    -- New Storyline cycle: nothing confirmed yet in this Prestige cycle, no story quest evidence (a finished counter is ignored) and Level < 10.
    -- Giorno #1 (Security Guards) is the first mission; see startStoryCycle for the interaction/confirmation.
    local storyStartCandidate=not ctx.storyPreviouslyCompleted and ctx.storySource==nil
        and (tonumber(ctx.storyHighWaterIndex) or 0)==0 and storyLevel<10
        and not knownStoryQuest and not mappedCombatQuest and not talkObjective
        and not hasLighter and not isSecurityQuest and (questMaxProgress==0 or questComplete)
    if storyStartCandidate then
        startStoryCycle()
        return true
    end

    -- Storyline #4 hands over the lighter; #5 is the Giorno hand-in/recruit step.
    if hasLighter and storyLevel<=10
        and (ctx.storySource==nil or ctx.storySource=="Storyline #4") then
        moduleLog("INFO","[AutoPrestige] Lighter detected; opening Giorno Storyline #5")
        storyDialogue("Storyline #5")
        return true
    end

    -- The user's current progression is post-Bruno-boss: Bruno #4 at the
    -- Cafeteria gives the lighter. A generic Sample "KILL 5 THUGS" side quest
    -- and PlayerStats.QuestProgress 1/1 must never be mistaken for a Storyline.
    -- This bootstrap is only for the original Level 10 handoff; a rejoin at
    -- Level 11+ must resume from its saved Storyline, never restart at Bruno.
    if not knownStoryQuest and not talkObjective
        and ctx.storySource==nil
        and storyCycleOpen and storyLevel==10 then
        local brunoAvailable,brunoInfo=ctx:HasStoryDefinition("Storyline #4")
        if brunoAvailable then
            moduleLog("INFO","[AutoPrestige] No active Storyline objective; detected live Bruno Bucciarati #4 at Cafeteria. Starting lighter handoff.")
            storyDialogue("Storyline #4")
            return true
        else
            moduleLog("WARN","[AutoPrestige] Waiting for Bruno Bucciarati #4 Cafeteria prompt: "..tostring(brunoInfo))
        end
    end

    -- Rejoin recovery for the observed Level 13 stage: the earlier gang arc
    -- has ended and Trish #11 is the next dialogue once the player has $5,000.
    -- This path is also used when the quest UI only exposes a generic Sample row.
    local moneyNow=tonumber(LocalPlayer.PlayerStats.Money.Value) or 0
    local resumeTrishFromSaved=(ctx.storySource=="Storyline #10")
    local resumeTrishFromLevel=(ctx.storySource==nil and storyCycleOpen
        and storyLevel>=13 and storyLevel<15)
    if not knownStoryQuest and not talkObjective
        and (resumeTrishFromSaved or resumeTrishFromLevel) and moneyNow>=5000 then
        local trishAvailable,trishInfo=ctx:HasStoryDefinition("Storyline #11")
        if trishAvailable then
            moduleLog("INFO","[AutoPrestige] Rejoin recovery: resuming Trish Una Storyline #11 automatically (Level="
                ..tostring(storyLevel)..", Money="..tostring(moneyNow).."); no manual quest acceptance required")
            storyDialogue("Storyline #11","Defeat Fugo")
            return true
        else
            moduleLog("WARN","[AutoPrestige] Trish Storyline #11 definition unavailable during rejoin recovery: "..tostring(trishInfo))
        end
    elseif resumeTrishFromLevel and moneyNow<5000 then
        moduleLog("INFO","[AutoPrestige] Trish rejoin checkpoint detected, waiting until wallet reaches $5,000 (current $"
            ..tostring(moneyNow)..")")
    end

    -- Post-Fugo rejoin checkpoint: Trish's next conversation is still
    -- Storyline #11. Reuse that exact definition and wait for the Pesci row.
    local resumeTrishAfterFugoFromSaved=not ctx.fugoTurnedIn and not ctx.pesciDefeated
        and (ctx.fugoDefeated or ctx.postFugoNextMista or (storyLevel>=16 and (questComplete or questMaxProgress==0)))
        and (ctx.storySource=="Storyline #11" or ctx.storySource=="Storyline #12")
    local resumeTrishAfterFugoFromLevel=(ctx.storySource==nil and storyCycleOpen
        and storyLevel>=16 and storyLevel<=17 and (questComplete or questMaxProgress==0))
    if not knownStoryQuest and not talkObjective
        and (resumeTrishAfterFugoFromSaved or resumeTrishAfterFugoFromLevel) then
        local trishAfterFugoAvailable,trishAfterFugoInfo=ctx:HasStoryDefinition("Storyline #11")
        if trishAfterFugoAvailable then
            moduleLog("INFO","[AutoPrestige] Post-Fugo checkpoint detected; returning to Trish Storyline #11 (Level="
                ..tostring(storyLevel)..", source="..tostring(ctx.storySource or "live-level")..")")
            storyDialogue("Storyline #11","Defeat Pesci")
            return true
        else
            moduleLog("WARN","[AutoPrestige] Trish Storyline #11 unavailable during post-Fugo recovery: "
                ..tostring(trishAfterFugoInfo))
        end
    end

    if genericPatchActive and not genericGiornoGuardQuest and not namedStoryQuest and not ctx.storyPreviouslyCompleted then
        local source,reason=ctx:TryStorySource()
        local sourceIndex=storyIndex(source)
        -- TryStorySource reads raw UI again; it must not undo the high-water
        -- filtering already performed by this iteration of the story router.
        if sourceIndex and (sourceIndex<activeStoryIndex
            or (questIncomplete and sourceIndex==activeStoryIndex
                and (sourceIndex==3 or sourceIndex==4 or sourceIndex==11 or sourceIndex==12 or sourceIndex==14))) then
            ctx:Wait(0.5)
            return true
        end
        if source then
            local retryAt=ctx.storyDialogueRetryAfter and ctx.storyDialogueRetryAfter[source] or 0
            if os.clock()<(tonumber(retryAt) or 0) then ctx:Wait(0.5); return true end
            moduleLog("INFO","[AutoPrestige] Generic Patch objective "..tostring(questProgress).."/"
                ..tostring(questMaxProgress).." has a Storyline source "..tostring(source).."; opening it")
            storyDialogue(source)
        else
            moduleLog("WARN","[AutoPrestige] Generic Patch counter is not a Storyline objective; ignoring it and waiting for a mapped story task: "
                ..tostring(reason))
        end
        ctx:Wait(source and 0.2 or 3)
        return true
    end

    -- A Sample/Thug quest counter is not proof that the Storyline itself is complete.
    -- Never call StorySource solely because PlayerStats.QuestProgress says X/X.

    if genericGiornoGuardQuest then
        moduleLog("INFO","[AutoPrestige] Generic Patch + active 5-step counter identified as Giorno Security Guards")
    end

    if isSecurityQuest then
        moduleLog("INFO", "[AutoPrestige] Quest: Security Guard")
        local progress,maxProgress=questProgressState()
        local goal=maxProgress>0 and maxProgress or 5
        local attempts=0

        while progress<goal and attempts<20 do
            ctx:Check()
            attempts=attempts+1
            moduleLog("INFO",("[AutoPrestige] Security Guard progress: %s/%s")
                :format(tostring(progress),tostring(goal)))

            if not killNPC("Security Guard",15) then
                moduleLog("WARN","[AutoPrestige] Security Guard not confirmed; retrying on the next cycle")
                return true
            end

            local previousProgress=progress
            local creditDeadline=tick()+5
            repeat
                ctx:Wait(0.1)
                progress,maxProgress=questProgressState()
                if maxProgress>0 then goal=maxProgress end
            until progress>previousProgress or tick()>=creditDeadline

            if progress<=previousProgress then
                moduleLog("WARN","[AutoPrestige] Guard defeated but quest credit has not replicated; checking again next cycle")
                return true
            end
        end

        if progress>=goal then
            moduleLog("INFO","[AutoPrestige] Security Guard objective complete; returning to Giorno")
            ctx:Wait(1)
            storyDialogue("Storyline #1")
        else
            moduleLog("WARN","[AutoPrestige] Security Guard loop reached its safety limit; rechecking quest state")
        end
        return true

    elseif not getgenv().standList[LocalPlayer.PlayerStats.Stand.Value]
    and LocalPlayer.PlayerStats.Level.Value >= 3 and dontTPOnDeath then
        moduleLog("INFO", "[AutoPrestige] No valid stand — farming arrows.")
        attemptStandFarm()
        dontTPOnDeath = true
        return true

    elseif isLucaQuest and getgenv().standList[LocalPlayer.PlayerStats.Stand.Value] then
        if genericLucaQuest then
            moduleLog("INFO","[AutoPrestige][LucaFastHandoff] Confirmed #3 + active Patch 0/1; starting combat without waiting for quest title")
        end
        moduleLog("INFO", "[AutoPrestige] Quest: Leaky Eye Luca")
        if killNPC("Leaky Eye Luca", 15) then
            saveStoryMilestone("lucaDefeated")
            task.wait(1)
            if storyDialogue("Storyline #3","Defeat Bucciarati") then
                saveStoryMilestone("lucaTurnedIn")
            end
            return true
        else
            return true
        end

    elseif isBucciaratiQuest then
        moduleLog("INFO", "[AutoPrestige] Quest: Bucciarati")
        if killNPC("Bucciarati", 15) then
            saveStoryMilestone("bucciaratiDefeated")
            task.wait(1)
            moduleLog("INFO", "[AutoPrestige] Bucciarati defeated; opening Storyline #4 to accept the next mission")
            if storyDialogue("Storyline #4") then
                saveStoryMilestone("bucciaratiTurnedIn")
            end
            return true
        else
            return true
        end

    elseif isMoneyQuest then
        local retryAt=ctx.storyDialogueRetryAfter and ctx.storyDialogueRetryAfter["Storyline #11"] or 0
        if os.clock()<(tonumber(retryAt) or 0) then ctx:Wait(0.5); return true end
        moduleLog("INFO", "[AutoPrestige] Quest: Collect $5,000")
        if LocalPlayer.PlayerStats.Money.Value >= 5000 then
            moduleLog("INFO","[AutoPrestige] $5,000 requirement confirmed; opening Trish Storyline #11")
            storyDialogue("Storyline #11","Defeat Fugo")
            return true
        end
        if LocalPlayer.PlayerStats.Money.Value < 5000 then
            local function collectAndSell(toolName, amount)
                if countItems(toolName) <= amount then
                    if LocalPlayer.PlayerStats.Money.Value>=5000 then return true end
                    farmItem(toolName, 1, true)
                    endDialogue("Merchant", "Dialogue5", "Option2")
                    return true
                end

            end
            task.wait(10)
            collectAndSell("Mysterious Arrow", 25)
            collectAndSell("Rokakaka", 25)
            collectAndSell("Diamond", 10)
            collectAndSell("Steel Ball", 10)
            collectAndSell("Quinton's Glove", 10)
            collectAndSell("Pure Rokakaka", 10)
            collectAndSell("Rib Cage of The Saint's Corpse", 10)
            collectAndSell("Ancient Scroll", 10)
            collectAndSell("Clackers", 10)
            collectAndSell("Caesar's Headband", 10)
        end
        return true

    elseif isFugoQuest then
        if genericFugoQuest then
            moduleLog("INFO","[AutoPrestige][FugoFastHandoff] Confirmed #11 + active Patch 0/1; starting combat without waiting for quest title")
        end
        moduleLog("INFO", "[AutoPrestige] Quest: Fugo")
        if killNPC("Fugo", 15) then
            task.wait(1)
            local progress,maximum=questProgressState()
            if maximum>0 and progress>=maximum then saveStoryMilestone("fugoDefeated") end
            if storyDialogue("Storyline #11","Defeat Pesci") then saveStoryMilestone("fugoTurnedIn") end
            return true
        else
            return true
        end

    elseif isPesciQuest then
        moduleLog("INFO", "[AutoPrestige] Quest: Pesci")
        if killNPC("Pesci", 15) then
            saveStoryMilestone("pesciDefeated")
            task.wait(1)
            if storyDialogue("Storyline #12","Defeat Ghiaccio") then
                saveStoryMilestone("pesciTurnedIn")
            end
            return true
        else
            return true
        end

    elseif isGhiaccioQuest then
        moduleLog("INFO", "[AutoPrestige] Quest: Ghiaccio")
        if killNPC("Ghiaccio", 15) then
            task.wait(1)
            moduleLog("INFO","[AutoPrestige] Ghiaccio defeated; using observed Storyline #14 direct handoff and requiring Defeat Diavolo")
            auditStage("GHIACCIO_DEFEATED",{source="Storyline #14",expected="Defeat Diavolo"})
            storyDialogue("Storyline #14","Defeat Diavolo")
            return true
        else
            return true
        end

    elseif isDiavoloQuest then
        moduleLog("INFO", "[AutoPrestige] Quest: Diavolo")
        if killNPC("Diavolo", 15) then
            task.wait(1)
            ctx:MarkDiavoloDefeated()
            moduleLog("INFO","[AutoPrestige] Diavolo defeated; opening final Storyline #14 dialogue through Character.RemoteEvent PromptTriggered")
            local finalTurnIn=storyDialogue("Storyline #14","Final story reward")
            if finalTurnIn then
                ctx.storyFinalComplete=true
                ctx:MarkStoryCompleted()
                moduleLog("INFO","[AutoPrestige] Final Storyline #14 dialogue closed and confirmed; story chain marked complete")
            else
                moduleLog("WARN","[AutoPrestige] Diavolo was defeated, but the final Storyline #14 dialogue is not yet confirmed; preserving recovery state")
            end
        end
        return true

    elseif LocalPlayer.PlayerStats.Level.Value >= 50 then
        if Character:FindFirstChild("FocusCam") then
            Character.FocusCam:Destroy()
            pcall(function() delfile("AutoPres3_" .. LocalPlayer.Name .. ".txt") end)
        end
        if LocalPlayer.PlayerStats.Prestige.Value >= 3 then
            local config = _G.WhiteHubModules and _G.WhiteHubModules.Config
            if config then
                if not config:Get("PrestigeMaxNotified") then
                    local webhook = _G.WhiteHubModules and _G.WhiteHubModules.Webhook
                    if webhook and webhook.SendPrestigeComplete then
                        webhook:SendPrestigeComplete()
                    end
                    config:Set("PrestigeMaxNotified", true)
                end
                disableAutoPrestige()
            end
            return
        end

    elseif ctx.storyPreviouslyCompleted and hasHamonSpec
    and LocalPlayer.PlayerStats.Level.Value >= 25
    and LocalPlayer.PlayerStats.Level.Value ~= 50 then
        if not prepareHamonSkills() then return true end
        getgenv().HamonCharge = 10

        if not vampireQuestIsActive() then
            local retryAt=tonumber(ctx.lastVampireQuestAttemptAt) or 0
            if os.clock()>=retryAt then
                ctx.lastVampireQuestAttemptAt=os.clock()+8
                moduleLog("INFO","[AutoPrestige] No active Vampire quest; opening William Zeppeli to accept 'Take down 3 vampires'")
                local beforeDialogue=ctx:QuestFingerprint()
                local opened,accepted=pcall(function()
                    return ctx:Dialogue("William Zeppeli",{"Option1"},function()
                        return vampireQuestIsActive(beforeDialogue)
                    end,"Vampire quest acceptance",true)
                end)
                if opened and accepted then
                    ctx.vampireQuestQuestConfirmed=true
                    moduleLog("INFO","[AutoPrestige] William Zeppeli Vampire quest accepted; confirmation retained and XenonLock farm starting")
                else
                    moduleLog("WARN","[AutoPrestige] Vampire quest acceptance not confirmed; will retry safely: "..tostring(accepted))
                end
            end
            return true
        end

        moduleLog("INFO", "[AutoPrestige] Quest: Vampires (Hamon) — farming three kills")
        -- No onStep callback: Zeppeli renewal is handled only by the top-of-cycle check above.
        -- A callback ran synchronously inside the combat loop, so a dialogue could block attacks
        -- and re-open the quest before CombatFarm confirmed the last kill's credit.
        killNPC("Vampire", 15, false)
        return true

    elseif LocalPlayer.PlayerStats.Level.Value >= 50 then
        if Character:FindFirstChild("FocusCam") then
            Character.FocusCam:Destroy()
            pcall(function() delfile("AutoPres3_" .. LocalPlayer.Name .. ".txt") end)
        end
        if LocalPlayer.PlayerStats.Prestige.Value >= 3 then
            local config = _G.WhiteHubModules and _G.WhiteHubModules.Config
            if config then
                if not config:Get("PrestigeMaxNotified") then
                    local webhook = _G.WhiteHubModules and _G.WhiteHubModules.Webhook
                    if webhook and webhook.SendPrestigeComplete then
                        webhook:SendPrestigeComplete()
                    end
                    config:Set("PrestigeMaxNotified", true)
                end
                disableAutoPrestige()
            end
            return
        end
    end
end


    moduleLog("INFO","[AutoPrestige] Story worker active; running first quest scan immediately")
    local lastProgressLogAt=os.clock()+30
    while ctx:Active() do
        local characterReadyStarted=os.clock()
        refreshCharacter()
        local characterReadyWait=os.clock()-characterReadyStarted
        if characterReadyWait>1.5 and not ctx.characterReadyDelayLogged then
            ctx.characterReadyDelayLogged=true
            moduleLog("INFO",("[AutoPrestige] Character/remotes became ready after %.1fs; resuming quest scan"):format(characterReadyWait))
        end
        if isMaxPrestige() then
            local config=modules.Config
            if not config:Get("PrestigeMaxNotified") then
                modules.Webhook:SendPrestigeComplete(); config:Set("PrestigeMaxNotified",true)
            end
            return
        end
        if not checkPrestige(LocalPlayer.PlayerStats.Level.Value,LocalPlayer.PlayerStats.Prestige.Value) then
            autoStoryStep()
        end
        if os.clock()>=lastProgressLogAt then
            lastProgressLogAt=os.clock()+30
            moduleLog("INFO","[AutoPrestige] Still progressing; no progress timeout. Current state: "
                ..ctx:Fingerprint())
        end
        ctx:Wait(0.2)
    end
end)
support:Watch()
