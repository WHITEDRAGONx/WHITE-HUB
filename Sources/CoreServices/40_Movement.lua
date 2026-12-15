do
-- BEGIN Movement.lua; original module body retained.
-- =====================
-- Movement.lua (WHITE HUB V3)
-- Surface projection + native Humanoid movement only.
-- =====================

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local Player = Players.LocalPlayer
local Movement = {}

local _connections = {}
local _movementSequence = 0
local _activeHumanoid = nil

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
    local humanoid = _activeHumanoid
    local _, root = GetCharacterParts()
    if humanoid and humanoid.Parent and root then
        pcall(function() humanoid:MoveTo(root.Position) end)
    end
    _activeHumanoid = nil
end

function Movement:Init()
    disconnectAll()
    table.insert(_connections, Player.CharacterAdded:Connect(function()
        cancelMove()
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

-- Native Humanoid:MoveTo; the game controls acceleration, collisions and replication.
-- This replaces client-side TweenService/CFrame displacement. duration is ignored
-- for compatibility because WalkSpeed is owned by the game.
function Movement:MoveTo(cf)
    if typeof(cf) ~= "CFrame" then return false, "Invalid MoveTo destination" end
    local char, root, humanoid = GetCharacterParts()
    if not char or not root or not humanoid or humanoid.Health <= 0 then
        return false, "Live Character/Humanoid is unavailable"
    end

    cancelMove()
    local sequence = _movementSequence
    local destination = cf.Position
    local distance = (root.Position - destination).Magnitude
    if distance <= 3 then return true end

    local walkSpeed = math.max(4, tonumber(humanoid.WalkSpeed) or 16)
    local timeout = math.clamp(distance / walkSpeed * 2.5 + 3, 4, 60)
    local deadline = os.clock() + timeout
    _activeHumanoid = humanoid
    local called, moveError = pcall(function() humanoid:MoveTo(destination) end)
    if not called then
        _activeHumanoid = nil
        return false, tostring(moveError)
    end

    while sequence == _movementSequence and Player.Character == char
        and root.Parent == char and humanoid.Health > 0 and os.clock() < deadline do
        if (root.Position - destination).Magnitude <= 3 then
            _activeHumanoid = nil
            return true
        end
        task.wait(0.1)
    end

    if sequence == _movementSequence then
        pcall(function() humanoid:MoveTo(root.Position) end)
        _activeHumanoid = nil
    end
    if Player.Character ~= char or not root.Parent then
        return false, "Character changed during MoveTo"
    end
    if sequence ~= _movementSequence then
        return false, "MoveTo was cancelled"
    end
    return false, "Native Humanoid movement did not reach the destination"
end

-- Compatibility aliases used by older modules; all now use native walking.
function Movement:TweenTo(cf)
    return self:MoveTo(cf)
end

function Movement:MoveToSurface(cf, clearance)
    local surface, reason = self:GetSurfaceCFrame(cf, clearance)
    if not surface then return false, reason end
    return self:MoveTo(surface)
end

function Movement:TweenToSurface(cf, _duration, clearance)
    return self:MoveToSurface(cf, clearance or 3.25)
end

-- Legacy Teleport alias no longer teleports or changes CFrame.
function Movement:Teleport(cf)
    return self:MoveToSurface(cf, 3.25)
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
    self:ClearFocus()
    disconnectAll()
end

Bundle.Movement = Movement

end

