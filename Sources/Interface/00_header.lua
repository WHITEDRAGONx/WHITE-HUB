-- Shared task facade; bind after dependency initialization, never override global task.
local rawTask=task
local taskScope=nil
local task=setmetatable({
    spawn=function(fn,...) if taskScope then return taskScope.spawn(fn,...) end;return rawTask.spawn(fn,...) end,
    delay=function(seconds,fn,...) if taskScope then return taskScope.delay(seconds,fn,...) end;return rawTask.delay(seconds,fn,...) end,
    defer=function(fn,...) if taskScope then return taskScope.defer(fn,...) end;return rawTask.defer(fn,...) end,
},{__index=rawTask})
-- WH-RUNTIME-20261206-INTERFACE-R1
-- WHITE HUB bundled modules. Each module has a private lexical scope.
-- SILVER-V5-PUBLIC-20261201-UX-R23-FAULT-TOLERANT-STANDFARM
local Bundle = {}
local standUiSnapshot=nil
local function uiStandStatus(farm)
    local now=os.clock()
    if standUiSnapshot and standUiSnapshot.farm==farm and now-standUiSnapshot.at<0.35 then return standUiSnapshot.value end
    local value=farm:GetStatus()
    standUiSnapshot={farm=farm,at=now,value=value}
    return value
end

