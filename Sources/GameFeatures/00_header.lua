-- Shared task facade; bind after dependency initialization, never override global task.
local rawTask=task
local taskScope=nil
local task=setmetatable({
    spawn=function(fn,...) if taskScope then return taskScope.spawn(fn,...) end;return rawTask.spawn(fn,...) end,
    delay=function(seconds,fn,...) if taskScope then return taskScope.delay(seconds,fn,...) end;return rawTask.delay(seconds,fn,...) end,
    defer=function(fn,...) if taskScope then return taskScope.defer(fn,...) end;return rawTask.defer(fn,...) end,
},{__index=rawTask})
-- WH-RUNTIME-20261206-FEATURES-R1
-- WHITE HUB bundled modules. Each module has a private lexical scope.
-- GAMEFEATURES-20261201-R17-VERIFIED-STAND-PILOT-SUMMON
-- OFFICIAL-TIERLIST-20261201-V1.81: all 255 PDF skin rows indexed by original Stand, rarity, points and tier.
-- LEGACY-COMPAT: GAMEFEATURES-20261201-R15-OFFICIAL-TIERLIST-UNICODE-KEY-FALLBACK
-- LEGACY-COMPAT: GAMEFEATURES-20261201-R7-UNDERGROUND-STAND-PHYSICS
local Bundle = {}

