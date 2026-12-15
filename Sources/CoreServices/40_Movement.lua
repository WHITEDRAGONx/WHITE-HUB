do
-- BEGIN Movement.lua; original module body retained.
-- =====================
-- Movement.lua (WHITE HUB V3)
-- Visible Tween movement, surface resolution, collision restoration.
-- =====================

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Player = Players.LocalPlayer
local Movement = {}

local _connections = {}
local _activeTween = nil
local _movementSequence = 0

local function disconnectAll()
    for _, connection in ipairs(_connections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(_connections)
end

local function cancelTween()
    _movementSequence = _movementSequence + 1
    if _activeTween then
        pcall(function() _activeTween:Cancel() end)
        _activeTween = nil
    end
end

local function GetHRP()
    local char = Player.Character
    return char and char:FindFirstChild("HumanoidRootPart") or nil
end

function Movement:Init()
    disconnectAll()
    table.insert(_connections, Player.CharacterAdded:Connect(function()
        cancelTween()
        task.wait(1)
        Movement:FixCamera()
    end))
end

-- Noclip was used by the old underground movement paths. It is deliberately
-- rejected now; character collision remains owned by the game.
function Movement:SetNoclip(value)
    if value == true then
        return false, "Noclip is disabled in visible-movement mode"
    end
    return true
end

-- Resolve an X/Z destination to the first solid, walkable surface below it.
-- This keeps legacy safe-spot coordinates from sending the character below the map.
function Movement:GetSurfaceCFrame(cf, clearance)
    if typeof(cf) ~= "CFrame" then
        return nil, "Invalid CFrame destination"
    end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = {Player.Character}
    params.IgnoreWater = false

    local origin = Vector3.new(cf.Position.X, math.max(cf.Position.Y + 256, 256), cf.Position.Z)
    local result = Workspace:Raycast(origin, Vector3.new(0, -2048, 0), params)
    if not result or result.Normal.Y < 0.55 or result.Material == Enum.Material.Water then
        return nil, "No safe surface found below destination"
    end

    local height = math.max(2.5, tonumber(clearance) or 3.25)
    local position = result.Position + Vector3.new(0, height, 0)
    return CFrame.new(position) * (cf - cf.Position)
end

-- Straight-line, visible CFrame tween. Default speed is bounded and linear.
function Movement:TweenTo(cf, duration)
    if typeof(cf) ~= "CFrame" then
        return false, "Invalid Tween destination"
    end
    local char = Player.Character
    local hrp = GetHRP()
    if not char or not hrp or not hrp.Parent then
        return false, "Character root is unavailable"
    end

    local distance = (hrp.Position - cf.Position).Magnitude
    local seconds = tonumber(duration)
    if not seconds then
        seconds = math.clamp(distance / 120, 0.15, 4)
    else
        seconds = math.clamp(seconds, 0.1, 6)
    end

    cancelTween()
    local sequence = _movementSequence
    local tween = TweenService:Create(
        hrp,
        TweenInfo.new(seconds, Enum.EasingStyle.Linear, Enum.EasingDirection.Out),
        {CFrame = cf}
    )
    _activeTween = tween
    tween:Play()

    local playbackState = tween.Completed:Wait()
    if _activeTween == tween then _activeTween = nil end
    if sequence ~= _movementSequence or Player.Character ~= char or not hrp.Parent then
        return false, "Movement was cancelled or Character changed"
    end
    if playbackState ~= Enum.PlaybackState.Completed then
        return false, "Tween did not complete"
    end
    return true
end

function Movement:TweenToSurface(cf, duration, clearance)
    local surface, reason = self:GetSurfaceCFrame(cf, clearance)
    if not surface then return false, reason end
    return self:TweenTo(surface, duration)
end

-- Compatibility: old Teleport callers now receive a surface-projected Tween.
-- Call TweenTo only when an exact, already-safe CFrame must be restored.
function Movement:Teleport(cf, duration)
    return self:TweenToSurface(cf, duration, 3.25)
end

function Movement:Freeze()
    local hrp = GetHRP()
    if not hrp then return nil end
    local bv = Instance.new("BodyVelocity")
    bv.Name = "WhiteHubFreeze"
    bv.Velocity = Vector3.new(0, 0, 0)
    bv.MaxForce = Vector3.new(1e5, 1e5, 1e5)
    bv.Parent = hrp
    return bv
end

function Movement:FreezeAtPosition(cf)
    if typeof(cf) == "CFrame" then
        local moved = self:TweenToSurface(cf)
        if not moved then return nil end
    end
    return self:Freeze()
end

function Movement:Unfreeze(bv)
    if bv and bv.Parent then bv:Destroy() end
end

function Movement:FixCamera()
    pcall(function()
        local camera = Workspace.CurrentCamera
        if not camera then return end
        camera.CameraType = Enum.CameraType.Custom
        local char = Player.Character
        if not char then return end
        local hrp = char:FindFirstChild("HumanoidRootPart")
        local hum = char:FindFirstChildWhichIsA("Humanoid")
        if hum then camera.CameraSubject = hum end
        if hrp then
            camera.CFrame = CFrame.new(hrp.Position + Vector3.new(0, 5, 10), hrp.Position)
        end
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
    cancelTween()
    self:ClearFocus()
    disconnectAll()
end

Bundle.Movement = Movement

end

