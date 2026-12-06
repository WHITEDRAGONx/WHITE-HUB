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

