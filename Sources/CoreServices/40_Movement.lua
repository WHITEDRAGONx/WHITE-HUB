do
-- BEGIN Movement.lua; original module body retained.
-- =====================
-- Movement.lua (WHITE HUB V3)
-- TweenService movement with cancellation and walkable-surface projection.
-- =====================

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local TweenService = game:GetService("TweenService")

local Player = Players.LocalPlayer
local Movement = {}

local _connections = {}
local _movementSequence = 0
local _activeTween = nil
local _partTweens = {}

local function disconnectAll()
    for _, connection in ipairs(_connections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(_connections)
end

local function GetCharacterParts()
    local char = Player.Character
    if not char then return nil, nil, nil end
    return char,
        char:FindFirstChild("HumanoidRootPart"),
        char:FindFirstChildWhichIsA("Humanoid")
end

local function cancelMove()
    _movementSequence = _movementSequence + 1
    local tween = _activeTween
    _activeTween = nil
    if tween then
        pcall(function() tween:Cancel() end)
    end
end

local function cancelPartTweens()
    for part, tween in pairs(_partTweens) do
        _partTweens[part] = nil
        pcall(function() tween:Cancel() end)
    end
end

function Movement:Init()
    disconnectAll()
    table.insert(_connections, Player.CharacterAdded:Connect(function()
        cancelMove()
        cancelPartTweens()
        task.wait(1)
        Movement:FixCamera()
    end))
end

-- Noclip is intentionally rejected. Collision remains controlled by YBA.
function Movement:SetNoclip(value)
    if value == true then
        return false, "Noclip is disabled; use normal character movement"
    end
    return true
end

-- Resolve legacy coordinates to a solid walkable surface. No underground targets.
function Movement:GetSurfaceCFrame(cf, clearance)
    if typeof(cf) ~= "CFrame" then
        return nil, "Invalid destination"
    end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = {Player.Character}
    params.IgnoreWater = false
    local origin = Vector3.new(cf.Position.X, math.max(cf.Position.Y + 256, 256), cf.Position.Z)
    local result = Workspace:Raycast(origin, Vector3.new(0, -2048, 0), params)
    if not result or result.Normal.Y < 0.55 or result.Material == Enum.Material.Water then
        return nil, "No safe walkable surface found below destination"
    end
    local position = result.Position + Vector3.new(0, math.max(2.5, tonumber(clearance) or 3.25), 0)
    return CFrame.new(position) * (cf - cf.Position)
end

-- Animate the character root with TweenService. Collision stays enabled and
-- duration is explicit when supplied, otherwise derived from distance/WalkSpeed.
function Movement:MoveTo(cf, duration)
    if typeof(cf) ~= "CFrame" then return false, "Invalid Tween destination" end
    local char, root, humanoid = GetCharacterParts()
    if not char or not root or not humanoid or humanoid.Health <= 0 then
        return false, "Live Character/Humanoid is unavailable"
    end

    cancelMove()
    local sequence = _movementSequence
    local distance = (root.Position - cf.Position).Magnitude
    if distance <= 0.75 then return true end

    local walkSpeed = math.max(4, tonumber(humanoid.WalkSpeed) or 16)
    local tweenDuration = tonumber(duration)
    if not tweenDuration or tweenDuration <= 0 then
        tweenDuration = distance / walkSpeed
    end
    tweenDuration = math.clamp(tweenDuration, 0.15, 60)

    local tween
    local created, createResult = pcall(function()
        return TweenService:Create(
            root,
            TweenInfo.new(tweenDuration, Enum.EasingStyle.Linear, Enum.EasingDirection.Out),
            {CFrame = cf}
        )
    end)
    if not created or not createResult then
        return false, tostring(createResult or "Unable to create movement tween")
    end
    tween = createResult
    _activeTween = tween

    local played, playError = pcall(function() tween:Play() end)
    if not played then
        if _activeTween == tween then _activeTween = nil end
        return false, tostring(playError)
    end

    local waited, playbackState = pcall(function()
        return tween.Completed:Wait()
    end)
    if _activeTween == tween then _activeTween = nil end

    if sequence ~= _movementSequence then
        return false, "Tween movement was cancelled"
    end
    if Player.Character ~= char or not root.Parent or humanoid.Health <= 0 then
        return false, "Character changed during Tween movement"
    end
    if not waited then
        return false, tostring(playbackState)
    end
    if playbackState ~= Enum.PlaybackState.Completed then
        return false, "Tween movement did not complete"
    end
    return true
end

-- Compatibility aliases: older modules retain their API and now use TweenService.
function Movement:TweenTo(cf, duration)
    return self:MoveTo(cf, duration)
end

function Movement:MoveToSurface(cf, clearance, duration)
    local surface, reason = self:GetSurfaceCFrame(cf, clearance)
    if not surface then return false, reason end
    return self:MoveTo(surface, duration)
end

function Movement:TweenToSurface(cf, duration, clearance)
    return self:MoveToSurface(cf, clearance or 3.25, duration)
end

function Movement:Teleport(cf, duration)
    return self:MoveToSurface(cf, 3.25, duration)
end

-- Smoothly position a StandMorph BasePart without an instantaneous CFrame write.
function Movement:TweenPart(part, cf, duration)
    if typeof(part) ~= "Instance" or not part:IsA("BasePart") then
        return false, "TweenPart requires a BasePart"
    end
    if typeof(cf) ~= "CFrame" or not part.Parent then
        return false, "Invalid TweenPart destination"
    end

    local previous = _partTweens[part]
    if previous then
        _partTweens[part] = nil
        pcall(function() previous:Cancel() end)
    end

    local tweenDuration = math.clamp(tonumber(duration) or 0.12, 0.05, 3)
    local created, tween = pcall(function()
        return TweenService:Create(
            part,
            TweenInfo.new(tweenDuration, Enum.EasingStyle.Linear, Enum.EasingDirection.Out),
            {CFrame = cf}
        )
    end)
    if not created or not tween then
        return false, tostring(tween or "Unable to create StandPart tween")
    end

    _partTweens[part] = tween
    tween.Completed:Connect(function()
        if _partTweens[part] == tween then
            _partTweens[part] = nil
        end
    end)

    local played, playError = pcall(function() tween:Play() end)
    if not played then
        if _partTweens[part] == tween then _partTweens[part] = nil end
        return false, tostring(playError)
    end
    return true
end

-- Physics forces are not used to immobilize the character.
function Movement:Freeze()
    return nil
end

function Movement:FreezeAtPosition(cf)
    if typeof(cf) == "CFrame" then
        local moved, reason = self:MoveToSurface(cf, 3.25)
        if not moved then return nil, reason end
    end
    return nil
end

function Movement:Unfreeze(_bodyVelocity)
    return true
end

function Movement:FixCamera()
    pcall(function()
        local camera = Workspace.CurrentCamera
        if not camera then return end
        camera.CameraType = Enum.CameraType.Custom
        local char, root, humanoid = GetCharacterParts()
        if humanoid then camera.CameraSubject = humanoid end
        if root then camera.CFrame = CFrame.new(root.Position + Vector3.new(0, 5, 10), root.Position) end
    end)
end

function Movement:GetCharacter(part)
    local char = Player.Character
    if not char then return nil end
    if not part then return char end
    return char:FindFirstChild(part)
end

function Movement:SetFocusOnPart(part)
    local char = Player.Character
    if not char or not part then return end
    local focus = char:FindFirstChild("FocusCam")
    if not focus then
        focus = Instance.new("ObjectValue")
        focus.Name = "FocusCam"
        focus.Parent = char
    end
    focus.Value = part
end

function Movement:ClearFocus()
    local char = Player.Character
    if not char then return end
    local focus = char:FindFirstChild("FocusCam")
    if focus then focus:Destroy() end
end

function Movement:Destroy()
    cancelMove()
    cancelPartTweens()
    self:ClearFocus()
    disconnectAll()
end

Bundle.Movement = Movement

end
