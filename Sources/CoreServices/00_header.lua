-- Shared task facade; bind after dependency initialization, never override global task.
local rawTask=task
local taskScope=nil
local task=setmetatable({
    spawn=function(fn,...) if taskScope then return taskScope.spawn(fn,...) end;return rawTask.spawn(fn,...) end,
    delay=function(seconds,fn,...) if taskScope then return taskScope.delay(seconds,fn,...) end;return rawTask.delay(seconds,fn,...) end,
    defer=function(fn,...) if taskScope then return taskScope.defer(fn,...) end;return rawTask.defer(fn,...) end,
},{__index=rawTask})
-- WH-RUNTIME-20261206-CORE-R2
-- WH-RUNTIME-20261206-CORE-R1
-- WHITE HUB bundled modules. Each module has a private lexical scope.
-- CORE-SERVICES-20261201-R11-ACCOUNT-PROFILE-CHECKPOINT-ISOLATION
local Bundle = {}

