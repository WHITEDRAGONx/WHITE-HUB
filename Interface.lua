-- REVISION: 04e73200ed6ffe3810d7e20258c07602c031fb0bc2ecb7ee49fd565a7c9015e7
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

do
-- BEGIN UIComponents.lua; original module body retained.
-- WHITE HUB shared UI components; subcomponents retain isolated local state.
-- BEGIN Compact
local Compact = (function()
-- Presentation only: reparent controls without replacing callbacks or config keys.
local Compact={}
local captions={
 ['Auto Prestige']='Auto prestige (BETA)',
 ['Enable Farm']='Item farm', ['Auto Buy Lucky']='Buy Lucky',
 ['Stay in Private Server']='Stay in server', ['Auto Restock + Server Hop (BETA)']='Auto restock', ['Use Lucky Arrow (optional)']='Lucky Arrow',
 ['Add Skill (press a key)']='Add skill', ['Clear Skills']='Clear skills',

 ['Stand consumable']='Consumable', ['Target Stand']='Stand', ['Select Quest']='Quest', ['Select NPC']='NPC',
 ['STAND FARM - EXPERIMENTAL']='STAND / BETA',
 ['FARM SETTINGS']='AUTOMATION', ['QUEST FARM']='QUEST', ['NPC FARM']='NPC',
}
function Compact:Init() end
function Compact:Caption(text) return captions[text] or text end
function Compact:Observe(page,track)
 local serial=0
 track(page.ChildAdded:Connect(function(child)
  if child:IsA('GuiObject') then serial=serial+1; child.LayoutOrder=serial end
 end))
end
function Compact:ScaleFor(object)
 local factor=1
 local node=object
 while node do
  local scale=node:FindFirstChildOfClass('UIScale')
  if scale then factor=factor*scale.Scale end
  node=node.Parent
 end
 return factor>0 and factor or 1
end
local function list(parent,track,padding)
 local layout=Instance.new('UIListLayout',parent)
 layout.SortOrder=Enum.SortOrder.LayoutOrder; layout.Padding=UDim.new(0,padding or 5)
 local function fit() parent.Size=UDim2.new(1,-4,0,layout.AbsoluteContentSize.Y / Compact:ScaleFor(parent)+8) end
 track(layout:GetPropertyChangedSignal('AbsoluteContentSize'):Connect(fit)); fit()
 return layout
end
function Compact:Arrange(page,track,theme)
 if page:GetAttribute('CompactGrouped') then return end
 page:SetAttribute('CompactGrouped',true)
 local nodes={}
 for _,child in ipairs(page:GetChildren()) do if child:IsA('GuiObject') then nodes[#nodes+1]=child end end
 table.sort(nodes,function(a,b) return a.LayoutOrder<b.LayoutOrder end)
 local card,groups=nil,nil
 local function createCard(header)
  local root=Instance.new('Frame',page); root.Name='ControlCard'
  root.BackgroundColor3=theme.PANEL; root.BorderSizePixel=0
  Instance.new('UICorner',root).CornerRadius=UDim.new(0,9)
  local stroke=Instance.new('UIStroke',root); stroke.Color=theme.GOLD_EDGE; stroke.Transparency=0.82
  list(root,track,6)
  if header then header.Parent=root; header.LayoutOrder=0; header.BackgroundTransparency=1 end
  return root,{}
 end
 for _,node in ipairs(nodes) do
  if node.Name=='Section' then card,groups=createCard(node)
  else
   if not card then card,groups=createCard() end
   local kind,order
   if node.Name=='ToggleRow' then kind,order='Switches',10
   elseif node.Name=='DropdownRow' or node:IsA('TextBox') then kind,order='Fields',20
   elseif node:IsA('TextButton') then kind,order='Actions',30
   else kind,order='Status',40 end
   local group=groups[kind]
   if not group then
    group=Instance.new('Frame',card); group.Name=kind; group.LayoutOrder=order
    group.BackgroundTransparency=1; list(group,track,4); groups[kind]=group
   end
   node.Parent=group
   if node:IsA('TextButton') then
    node.Text=self:Caption(node.Text); node.TextScaled=false; node.TextSize=11
    node.TextTruncate=Enum.TextTruncate.AtEnd; node.Size=UDim2.new(1,-4,0,32)
   elseif node:IsA('TextBox') then
    node.TextSize=12; node.Size=UDim2.new(1,-4,0,32)
   end
  end
 end
end
function Compact:Responsive(frame,width,height,track)
 local camera=workspace.CurrentCamera
 if not camera then return end
 local scale=Instance.new('UIScale',frame)
 local function update()
  local view=camera.ViewportSize
  scale.Scale=math.min(1,view.X*0.94/width,view.Y*0.78/height)
 end
 update(); track(camera:GetPropertyChangedSignal('ViewportSize'):Connect(update))
end
return Compact

end)()
-- END Compact

-- BEGIN Choice
local Choice = (function()
-- One shared right-side picker for every single- and multi-select control.
local Choice={}
local catalog,overlay,connections,activeButton=nil,nil,{},nil
function Choice:Init(modules) catalog=modules.GameCatalog end
function Choice:Close()
 for _,c in ipairs(connections) do pcall(function() c:Disconnect() end) end
 table.clear(connections)
 if overlay then pcall(function() overlay:Destroy() end); overlay=nil end
 activeButton=nil
end
function Choice:Destroy() self:Close() end
function Choice:Toggle(current,name,limit)
 if type(name)~='string' or name=='' or name=='None' or #name>100 or name:find('%c') then return nil,'Invalid choice' end
 local names=catalog:Names(current); local index=table.find(names,name)
 if index then table.remove(names,index)
 elseif #names<(limit or 25) then names[#names+1]=name; table.sort(names)
 else return nil,'Selection limit: '..tostring(limit or 25) end
 return names
end
function Choice:Filter(options,query)
 local result={}; query=tostring(query or ''):lower()
 for _,name in ipairs(options) do
  if type(name)=='string' and (query=='' or name:lower():find(query,1,true)) then result[#result+1]=name end
 end
 return result
end
function Choice:Show(button,label,getOptions,getSelected,setSelected,beforeChange,UI,theme,single,useCatalog,renderSelection,formatOption)
 self:Close()
 local player=game:GetService('Players').LocalPlayer
 local playerGui=player and player:FindFirstChildOfClass('PlayerGui')
 if not playerGui then return end
 overlay=Instance.new('ScreenGui')
 overlay.Name='WhiteHubChoices'; overlay.IgnoreGuiInset=true
 overlay.ResetOnSpawn=false; overlay.DisplayOrder=120
 overlay.ZIndexBehavior=Enum.ZIndexBehavior.Sibling; overlay.Parent=playerGui
 activeButton=button
 local function listen(signal,callback)
  connections[#connections+1]=signal:Connect(callback)
 end
 local outside=Instance.new('TextButton')
 outside.Name='DismissPicker'; outside.Size=UDim2.new(1,0,1,0)
 outside.Position=UDim2.new(0,0,0,0); outside.BackgroundTransparency=1
 outside.BorderSizePixel=0; outside.Text=''; outside.AutoButtonColor=false
 outside.Active=true; outside.ZIndex=1; outside.Parent=overlay
 listen(outside.Activated,function() self:Close() end)
 local panel=Instance.new('Frame')
 panel.Name='RightSidePicker'; panel.Active=true; panel.ClipsDescendants=true
 panel.BackgroundColor3=theme.PANEL2; panel.BorderSizePixel=0
 panel.ZIndex=2; panel.Parent=overlay
 Instance.new('UICorner',panel).CornerRadius=UDim.new(0,10)
 local panelStroke=Instance.new('UIStroke',panel)
 panelStroke.Color=theme.GOLD_EDGE; panelStroke.Thickness=1.2; panelStroke.Transparency=0.12
 local camera=workspace.CurrentCamera
 local view=camera and camera.ViewportSize or Vector2.new(800,600)
 local width=math.min(276,math.max(190,view.X-20))
 local height=math.min(360,math.max(190,view.Y-20))
 panel.Size=UDim2.fromOffset(width,height)
 local hub=button:FindFirstAncestor('MainFrame')
 local x
 if hub then
  x=hub.AbsolutePosition.X+hub.AbsoluteSize.X+10
 else
  local buttonPosition,buttonSize=button.AbsolutePosition,button.AbsoluteSize
  x=buttonPosition.X+buttonSize.X+10
 end
 if x+width>view.X-8 then
  if hub then x=hub.AbsolutePosition.X-width-10 else x=view.X-width-8 end
 end
 x=math.clamp(x,8,math.max(8,view.X-width-8))
 local buttonPosition,buttonSize=button.AbsolutePosition,button.AbsoluteSize
 local y=math.clamp(buttonPosition.Y+buttonSize.Y/2-height/2,8,math.max(8,view.Y-height-8))
 panel.Position=UDim2.fromOffset(x,y)
 local title=Instance.new('TextLabel',panel)
 title.BackgroundTransparency=1; title.Position=UDim2.fromOffset(12,7)
 title.Size=UDim2.new(1,-62,0,20); title.Font=Enum.Font.GothamBold
 title.Text=tostring(label or 'SELECT'); title.TextSize=13
 title.TextColor3=theme.WHITE; title.TextXAlignment=Enum.TextXAlignment.Left
 title.TextTruncate=Enum.TextTruncate.AtEnd; title.ZIndex=3
 local mode=Instance.new('TextLabel',panel)
 mode.BackgroundTransparency=1; mode.Position=UDim2.fromOffset(12,25)
 mode.Size=UDim2.new(1,-60,0,15); mode.Font=Enum.Font.Gotham
 mode.Text=single and 'SINGLE SELECTION' or 'MULTI SELECTION'
 mode.TextSize=9; mode.TextColor3=theme.GOLD
 mode.TextXAlignment=Enum.TextXAlignment.Left; mode.ZIndex=3
 local close=Instance.new('TextButton',panel)
 close.Size=UDim2.fromOffset(26,26); close.Position=UDim2.new(1,-34,0,7)
 close.BackgroundColor3=theme.PANEL3; close.BorderSizePixel=0
 close.Text='×'; close.TextColor3=theme.WHITE; close.TextSize=18
 close.Font=Enum.Font.GothamBold; close.ZIndex=4
 Instance.new('UICorner',close).CornerRadius=UDim.new(0,6)
 listen(close.Activated,function() self:Close() end)
 local search=Instance.new('TextBox',panel)
 search.Name='SearchOptions'; search.Position=UDim2.fromOffset(8,47)
 search.Size=UDim2.new(1,-16,0,30); search.BackgroundColor3=theme.PANEL
 search.BorderSizePixel=0; search.TextColor3=theme.WHITE
 search.PlaceholderColor3=theme.MUTED or theme.WHITE
 search.PlaceholderText='Search options...'; search.Text=''
 search.TextSize=11; search.Font=Enum.Font.Gotham
 search.ClearTextOnFocus=false; search.ZIndex=4
 Instance.new('UICorner',search).CornerRadius=UDim.new(0,6)
 local list=Instance.new('ScrollingFrame',panel)
 list.Name='Options'; list.Position=UDim2.fromOffset(8,84)
 list.Size=UDim2.new(1,-16,1,-116); list.BackgroundTransparency=1
 list.BorderSizePixel=0; list.Active=true; list.ScrollingEnabled=true
 list.ScrollingDirection=Enum.ScrollingDirection.Y
 list.ScrollBarThickness=4; list.ScrollBarImageColor3=theme.GOLD
 list.CanvasSize=UDim2.new(0,0,0,0); list.ZIndex=3
 local layout=Instance.new('UIListLayout',list)
 layout.SortOrder=Enum.SortOrder.LayoutOrder; layout.Padding=UDim.new(0,3)
 local status=Instance.new('TextLabel',panel)
 status.BackgroundTransparency=1; status.Position=UDim2.new(0,10,1,-26)
 status.Size=UDim2.new(1,-20,0,18); status.Font=Enum.Font.Gotham
 status.TextSize=10; status.TextColor3=theme.MUTED or theme.WHITE
 status.TextXAlignment=Enum.TextXAlignment.Left; status.ZIndex=3
 local selectedNow=getSelected()
 if type(selectedNow)~='table' then selectedNow={} end
 local rawOptions=getOptions()
 if type(rawOptions)~='table' then rawOptions={} end
 local options,seen={},{}
 if useCatalog and catalog then
  options=catalog:Names(rawOptions,selectedNow)
 else
  for _,name in ipairs(rawOptions) do
   if type(name)=='string' and not seen[name] then
    seen[name]=true; options[#options+1]=name
   end
  end
 end
 local rows={}
 local function readSelected()
  local value=getSelected()
  return type(value)=='table' and value or {}
 end
 local function updateDisplay(selected)
  if renderSelection then
   pcall(renderSelection,selected)
  else
   button.Text=#selected==0 and 'Select...' or (#selected==1 and selected[1] or tostring(#selected)..' selected')
  end
 end
 local function redraw()
  local selected=readSelected()
  for _,entry in ipairs(rows) do
   local chosen=table.find(selected,entry.name)~=nil
   entry.button.Text=(chosen and '  ✓  ' or '      ')..(entry.label or entry.name)
   entry.button.BackgroundColor3=chosen and theme.PANEL or theme.PANEL3
   entry.button.TextColor3=chosen and theme.GOLD or theme.WHITE
  end
  updateDisplay(selected)
  local selectedLabel=#selected>0 and (type(formatOption)=='function' and tostring(formatOption(selected[1])) or tostring(selected[1])) or ''
  status.Text=single and (#selected>0 and ('Selected: '..selectedLabel) or 'Choose one option')
   or (tostring(#selected)..' selected • tap to add or remove')
 end
 local function updateCanvas()
  list.CanvasSize=UDim2.new(0,0,0,layout.AbsoluteContentSize.Y+8)
 end
 listen(layout:GetPropertyChangedSignal('AbsoluteContentSize'),updateCanvas)
 for i,name in ipairs(options) do
  local option=Instance.new('TextButton',list)
  local displayName=type(formatOption)=='function' and tostring(formatOption(name)) or name
  option.Name='Option_'..tostring(i); option.LayoutOrder=i
  option.Size=UDim2.new(1,-6,0,32); option.BackgroundColor3=theme.PANEL3
  option.BorderSizePixel=0; option.TextColor3=theme.WHITE
  option.TextSize=formatOption and 10 or 11; option.Font=Enum.Font.Gotham
  option.TextXAlignment=Enum.TextXAlignment.Left
  option.TextTruncate=Enum.TextTruncate.AtEnd
  option.AutoButtonColor=true; option.ZIndex=4
  Instance.new('UICorner',option).CornerRadius=UDim.new(0,6)
  rows[#rows+1]={button=option,name=name,label=displayName}
  listen(option.Activated,function()
   local value,reason
   if single then value={name} else value,reason=self:Toggle(readSelected(),name,25) end
   if not value then
    if UI and UI.ShowPopup then UI:ShowPopup(reason,4) end
    return
   end
   if beforeChange then pcall(beforeChange) end
   local ok,result=pcall(setSelected,value)
   if not ok then
    if UI and UI.ShowPopup then UI:ShowPopup('Could not apply selection. Check the runtime log.',4) end
    return
   end
   if result==false then return end
   redraw()
   if single then self:Close() end
  end)
 end
 local function filter()
  local query=tostring(search.Text or ''):lower()
  for _,entry in ipairs(rows) do
   local nameMatch=query=='' or entry.name:lower():find(query,1,true)~=nil
   local labelMatch=query=='' or (entry.label or ''):lower():find(query,1,true)~=nil
   entry.button.Visible=nameMatch or labelMatch
  end
  list.CanvasPosition=Vector2.new(0,0)
  task.defer(updateCanvas)
 end
 listen(search:GetPropertyChangedSignal('Text'),filter)
 if camera then
  listen(camera:GetPropertyChangedSignal('ViewportSize'),function() self:Close() end)
 end
 redraw(); filter(); updateCanvas()
end
function Choice:Bind(button,label,getOptions,getSelected,setSelected,beforeChange,UI,theme,track,single,renderSelection,useCatalog,formatOption)
 local function refresh()
  if activeButton==button then self:Close() end
  local selected=getSelected()
  if type(selected)~='table' then selected={} end
  if renderSelection then
   pcall(renderSelection,selected)
  else
   button.Text=#selected==0 and 'Select...' or (#selected==1 and selected[1] or tostring(#selected)..' selected')
  end
 end
 local connection=button.Activated:Connect(function()
  if activeButton==button then self:Close()
  else self:Show(button,label,getOptions,getSelected,setSelected,beforeChange,UI,theme,single,useCatalog,renderSelection,formatOption) end
 end)
 if track then track(connection) end
 return refresh
end
function Choice:Build(parent,label,getOptions,getSelected,setSelected,beforeChange,UI,theme,track,single,formatOption)
 local row=Instance.new('Frame',parent); row.Name='DropdownRow'; row.Size=UDim2.new(1,-4,0,36)
 row.BackgroundColor3=theme.PANEL; row.BorderSizePixel=0
 Instance.new('UICorner',row).CornerRadius=UDim.new(0,8)
 local title=Instance.new('TextLabel',row); title.BackgroundTransparency=1
 title.Position=UDim2.new(0,10,0,0); title.Size=UDim2.new(0.42,-10,1,0)
 title.Text=label; title.TextSize=12; title.Font=Enum.Font.Gotham; title.TextColor3=theme.WHITE
 title.TextXAlignment=Enum.TextXAlignment.Left; title.TextTruncate=Enum.TextTruncate.AtEnd
 local button=Instance.new('TextButton',row); button.Position=UDim2.new(0.42,0,0,4)
 button.Size=UDim2.new(0.58,-8,1,-8); button.BackgroundColor3=theme.PANEL2
 button.TextColor3=theme.WHITE; button.TextSize=12; button.Font=Enum.Font.Gotham
 button.TextTruncate=Enum.TextTruncate.AtEnd; button.BorderSizePixel=0
 Instance.new('UICorner',button).CornerRadius=UDim.new(0,6)
 local function render(selected)
  local singleText=#selected==1 and (type(formatOption)=='function' and tostring(formatOption(selected[1])) or selected[1]) or nil
  button.Text=#selected==0 and 'Select...' or (singleText or tostring(#selected)..' selected')
 end
 local refresh=self:Bind(button,label,getOptions,getSelected,setSelected,beforeChange,UI,theme,track,single,render,true,formatOption)
 refresh()
 return button,refresh
end
return Choice

end)()
-- END Choice

-- BEGIN Stand
local Stand = (function()
-- Scoped Stand controls; the parent UI owns connections.
local StandV2UI={}
function StandV2UI:Init() end
function StandV2UI:BuildSkins(FarmPage,UI,_config,_standFarm,stopForTargetEdit,trackConnection,THEME,choices,catalog)
    choices:Build(FarmPage,"Skins",
        function() return catalog:GetSkins(_config and _config:Get("StandFarmSkinTargets")) end,
        function() return catalog:CanonicalSkinTargets(_config and _config:Get("StandFarmSkinTargets")) end,
        function(names)
            if not _config then return false end
            _config:Set("StandFarmSkinTargets",catalog:CanonicalSkinTargets(names))
        end,stopForTargetEdit,UI,THEME,trackConnection,false,
        function(name) return catalog:GetSkinDisplayName(name) end)
end
function StandV2UI:BuildStats(FarmPage,UI,_standFarm,trackConnection,styleActionButton)
    local pityStats=UI:AddLabel(FarmPage,"")
    pityStats.TextScaled=false
    pityStats.TextWrapped=true
    pityStats.Size=UDim2.new(1,-4,0,62)
    pityStats.TextSize=10
    task.spawn(function()
        while pityStats.Parent do
            if _standFarm then
                local state=uiStandStatus(_standFarm)
                local m=state.metrics or {}
                pityStats.Text=("Pity: %s | Remaining: %s | Delta: %s\nAttempts: %d | M. Arrow: %d | Lucky: %d\nRib: %d | Roka: %d | Rolls/h: %.1f\nRestocks: %d | Chain hops: %d | Last skin: %s"):format(
                    tostring(state.pity or "?"),tostring(m.pity_remaining or "off"),tostring(m.pity_delta or "?"),
                    m.attempts or 0,m.arrows or 0,m.luckyArrows or 0,m.ribs or 0,m.rokas or 0,m.rolls_per_hour or 0,
                    m.restocks or 0,m.hops or 0,tostring(m.lastSkin or ""))
            end
            task.wait(2)
        end
    end)
end
return StandV2UI

end)()
-- END Stand

local Components={Compact=Compact,Choice=Choice,Stand=Stand}
function Components:Init(modules)
    Compact:Init(modules); Choice:Init(modules); Stand:Init(modules)
end
function Components:Destroy() Choice:Destroy() end
Bundle.UIComponents = Components

end

do
-- BEGIN Settings.lua; original module body retained.
-- Client presentation settings only; no farm, dialogue or inventory ownership.
local Players = game:GetService("Players")
local Lighting = game:GetService("Lighting")
local RunService = game:GetService("RunService")
local Settings = {}
local BUILD = "SETTINGS-YBA-20261201-R10-LOWGFX-PROBE-RETRY"
local config, logger, ui, statusLabel, fpsLabel, overlayFpsLabel
local alive, capOn, lowOn, blackOn, unlockOn = false, false, false, false, false
local lowEpoch, lowConnections = 0, {}
local originals = setmetatable({}, {__mode="k"})
local fpsSetter, fpsPrevious, fpsAssumed
local unlockSetter, unlockPrevious, unlockAssumed, unlockApplied
local overlay, recoveryConnection, fpsConnection
local qualityApplied, effectsChanged = false, 0
local messages = {cap="Off", low="Off", black="Off"}
local measuredFps=nil
local function publishFps()
    local reading=measuredFps and string.format("%d FPS",math.floor(measuredFps+0.5)) or "Measuring FPS..."
    if fpsLabel and fpsLabel.Parent then fpsLabel.Text="LIVE FPS: "..reading end
    if overlayFpsLabel and overlayFpsLabel.Parent then overlayFpsLabel.Text=reading end
end
local function startFpsMonitor()
    if fpsConnection then fpsConnection:Disconnect();fpsConnection=nil end
    local frames,seconds=0,0
    measuredFps=nil
    fpsConnection=RunService.RenderStepped:Connect(function(dt)
        if not alive then return end
        if type(dt)~="number" or dt<=0 or dt>1 then return end
        frames+=1;seconds+=dt
        if seconds>=0.8 then
            measuredFps=frames/seconds
            frames,seconds=0,0
            publishFps()
        end
    end)
end
local nativeState, nativeMessage = "idle", "Not requested"
local nativeIssued = false
-- The owner's R4 shows that YBA removes this control after activation. Keep request
-- state across Init/OFF; only one guarded retry is allowed while the control remains.
local nativeRequests = rawget(_G,"WhiteHubNativeLowGFXRequests")
if type(nativeRequests)~="table" then
    nativeRequests=setmetatable({}, {__mode="k"})
    rawset(_G,"WhiteHubNativeLowGFXRequests",nativeRequests)
end
local labels = {
    SettingsCapFPS30="Cap FPS at 30",
    SettingsUncapFPS="Unlock FPS (BETA)",
    SettingsLowGraphics="Low graphics",
    SettingsBlackScreen="Black screen",
}

local function log(level, message)
    if logger then pcall(logger.Write, logger, level, "Settings", message) end
end

local function refresh()
    if statusLabel and statusLabel.Parent then
        statusLabel.Text = "FPS: "..messages.cap.."\nGraphics: "..messages.low.."\nYBA: "..nativeMessage.."\nScreen: "..messages.black
    end
    if ui then
        ui:SetToggleValue(labels.SettingsCapFPS30, capOn)
        ui:SetToggleValue(labels.SettingsUncapFPS, unlockOn)
        ui:SetToggleValue(labels.SettingsLowGraphics, lowOn)
        ui:SetToggleValue(labels.SettingsBlackScreen, blackOn)
    end
end

local function nativeTarget()
    local player=Players.LocalPlayer
    local parent=player and player:FindFirstChild("PlayerGui")
    local hud=parent and parent:FindFirstChild("HUD")
    local main=hud and hud:FindFirstChild("Main")
    local frames=main and main:FindFirstChild("Frames")
    local settings=frames and frames:FindFirstChild("Settings")
    local list=settings and settings:FindFirstChild("List")
    local row=list and list:FindFirstChild("ToggleLowGFX")
    local button=row and row:FindFirstChild("Button")
    return hud,list,row,button
end

local function nativeInput(button)
    if type(getconnections)~="function" then return nil,"Click inspection unsupported" end
    local ok,signal=pcall(function() return button.MouseButton1Click end)
    if not ok or not signal then return nil,"Click signal unavailable" end
    local inspected,connections=pcall(getconnections,signal)
    if not inspected or type(connections)~="table" then return nil,"Click inspection failed" end
    local handlers={}
    for _,connection in pairs(connections) do
        local enabled,connected,fire,fn
        pcall(function() enabled=connection.Enabled end)
        pcall(function() connected=connection.Connected end)
        pcall(function() fire=connection.Fire end)
        pcall(function() fn=connection.Function end)
        if enabled~=false and connected~=false and
            (type(fire)=="function" or type(fn)=="function") then
            handlers[#handlers+1]={connection=connection,fire=fire,fn=fn}
            if #handlers>16 then return nil,"Too many click handlers" end
        end
    end
    if #handlers==0 then return nil,"No inspectable click handler" end
    if #handlers==1 then
        local handler=handlers[1]
        -- Delta's bound connection input is already used by our dialogue code.
        -- A present firesignal can silently do nothing; do not prefer it here.
        if type(handler.fire)=="function" then
            return function() return handler.fire(handler.connection) end,"connection-fire",1
        end
        return handler.fn,"connection-function",1
    end
    if type(firesignal)=="function" then
        return function() return firesignal(signal) end,"firesignal",#handlers
    end
    return nil,"Multiple handlers need signal dispatch"
end

local function requestNativeLow(epoch)
    local MAX_NATIVE_ATTEMPTS = 2
    local function active() return alive and lowOn and epoch==lowEpoch end
    local function report(state,message,level)
        if not active() then return end
        nativeState,nativeMessage=state,message
        log(level or "INFO","[NativeLowGFX] "..message)
        refresh()
    end
    local function retryProbeLater(message)
        report("waiting",message.."; native handler discovery will retry automatically","WARN")
        task.delay(5,function()
            if active() then requestNativeLow(epoch) end
        end)
    end

    task.spawn(function()
        local hud,list,row,button,dispatch,route,count
        local waitUntil=os.clock()+40
        local lastProbeReason="Native menu/handler is still loading"
        -- Settings initializes before YBA's native Settings handlers. Wait for
        -- the real handler instead of permanently giving up on the first empty
        -- getconnections() result. OFF/reload cancels this watcher immediately.
        while active() and os.clock()<waitUntil do
            hud,list,row,button=nativeTarget()
            if list and row and button and row.Parent==list
                and button:IsA("TextButton") and button.Text=="TOGGLE LOW GFX" then
                dispatch,route,count=nativeInput(button)
                if dispatch then break end
                lastProbeReason=route or lastProbeReason
            elseif not list then
                lastProbeReason="Native Settings menu is not replicated yet"
            else
                lastProbeReason="Native ToggleLowGFX button is not ready yet"
            end
            task.wait(0.5)
        end
        if not active() then return end
        if not list then retryProbeLater("Native menu unavailable after 40s; local effects remain enabled");return end
        if not row or not button then retryProbeLater("Native ToggleLowGFX control unavailable after 40s; local effects remain enabled");return end
        if not dispatch then
            retryProbeLater("No inspectable native click handler after 40s ("..tostring(lastProbeReason).."); local effects remain enabled")
            return
        end

        local previous=nativeRequests[hud]
        if previous and previous.inFlight then
            nativeIssued=nativeIssued or previous.issued==true
            report(previous.state or "requested","Native request is still running; waiting for its UI result")
            return
        end
        if previous and previous.issued then
            nativeIssued=true
            if previous.state=="control_removed" then
                report("control_removed","Control removed after request; session change")
                return
            end
            local attempts=tonumber(previous.attempts) or 1
            local retryable=previous.state=="unconfirmed"
                or previous.state=="observation_cancelled"
                or previous.state=="requested"
            if not retryable or attempts>=MAX_NATIVE_ATTEMPTS then
                report(previous.state or "requested","Prior state="..tostring(previous.state)
                    .."; attempts="..tostring(attempts).."; automatic retry limit reached")
                return
            end
            if not row or not button or row.Parent~=list then
                report("unavailable","Native control is no longer available; avoiding a duplicate toggle","WARN")
                return
            end
            log("WARN","[NativeLowGFX] Previous request was not confirmed and the native control is still present; retrying once.")
        end

        if not row or not button then
            report("unavailable","Control absent: used already or unavailable","WARN");return
        end
        if not button:IsA("TextButton") or button.Text~="TOGGLE LOW GFX" then
            report("unavailable","Unexpected native control; local effects only","WARN");return
        end
        if not active() then return end
        -- dispatch/route/count were resolved by the stable-handler watcher above.
        local record=previous or {attempts=0}
        record.state="pending"
        record.route=route
        record.attempts=(tonumber(record.attempts) or 0)+1
        record.inFlight=true
        nativeRequests[hud]=record
        local finished,callOk=false,false
        task.spawn(function()
            if not active() or nativeRequests[hud]~=record then
                record.inFlight=false
                finished=true
                return
            end
            local currentHud,currentList,currentRow,currentButton=nativeTarget()
            if currentHud~=hud or currentList~=list or currentRow~=row or currentButton~=button then
                record.inFlight=false
                finished=true
                return
            end
            log("INFO","[NativeLowGFX] Dispatch attempt="..tostring(record.attempts)
                .." route="..route.."; handlers="..tostring(count).."; result pending")
            if not active() then
                record.inFlight=false
                finished=true
                return
            end
            -- Set the guard before entering a yielding/native callback. A second
            -- dispatch is permitted only after the control remains present and the
            -- first request times out unconfirmed; never double-fire concurrently.
            record.issued=true
            record.state="requested"
            nativeIssued=true
            nativeState,nativeMessage="requested","Request issued; waiting for native UI"
            local ok,result=pcall(dispatch)
            callOk=ok and result~=false
            record.inFlight=false
            finished=true
        end)

        -- A game callback may yield. Observe its UI outcome for at most 8 seconds.
        for _=1,32 do
            if not active() then
                if record.issued and record.state=="requested" and not record.inFlight then
                    record.state="observation_cancelled"
                end
                return
            end
            local currentHud,currentList=nativeTarget()
            if record.issued and currentHud==hud and currentList==list and row.Parent~=list then
                record.state="control_removed"
                report("control_removed","Control removed after request; session change")
                return
            end
            if finished and not callOk then
                record.state=record.issued and "failed" or "not_sent"
                report(record.state,"Request failed/changed UI; no repeat dispatch after callback failure","WARN")
                return
            end
            task.wait(0.25)
        end

        if not active() then return end
        record.state="unconfirmed"
        if record.attempts<MAX_NATIVE_ATTEMPTS and not record.inFlight
            and row.Parent==list then
            report("retrying","First native request was unconfirmed; one guarded retry will run")
            task.wait(0.75)
            if active() then requestNativeLow(epoch) end
            return
        end
        report("unconfirmed","Request still unconfirmed after "..tostring(record.attempts)
            .." attempt(s); native control was not removed","WARN")
    end)
end

local function fpsValue()
    local getter = getfpscap or get_fps_cap
    if type(getter) ~= "function" then return nil end
    local ok, value = pcall(getter)
    if ok and type(value)=="number" and value==value and value>=0 and value<math.huge then return value end
end

local function restoreUnlock()
    if not unlockOn then return true end
    local current=fpsValue()
    if current==nil or current==0 or (unlockApplied and math.abs(current-unlockApplied)<0.1) then
        if type(unlockSetter)=="function" then
            local ok,result=pcall(unlockSetter,unlockPrevious)
            if not ok or result==false then return false,"Could not restore the previous FPS limit." end
        end
    end
    unlockOn=false;unlockSetter=nil;unlockPrevious=nil;unlockAssumed=nil;unlockApplied=nil
    messages.cap="Off"
    return true
end
local function setCap(enabled)
    if enabled == capOn then return true end
    if enabled and unlockOn then
        local stopped,why=restoreUnlock()
        if not stopped then return false,why end
    end
    if enabled then
        local setter = setfpscap or set_fps_cap
        if type(setter) ~= "function" then
            messages.cap="Not supported by this executor"
            return false, "This executor does not support an FPS cap."
        end
        local previous = fpsValue()
        local ok, result = pcall(setter, 30)
        if not ok or result==false then
            messages.cap="Request failed"
            return false, "Could not apply the 30 FPS cap."
        end
        fpsSetter, fpsPrevious, fpsAssumed = setter, previous or 60, previous==nil
        capOn=true
        messages.cap=fpsAssumed and "30 requested; OFF restores 60" or "30 requested"
        if fpsAssumed then log("WARN", "Previous FPS cap unreadable; disabling will restore 60 FPS.") end
    else
        local current = fpsValue()
        -- Keep a cap changed by the player/another tool after our request.
        if current==nil or current==30 then
            local ok, result = pcall(fpsSetter, fpsPrevious)
            if not ok or result==false then
                messages.cap="Restore failed; retry OFF"
                return false, "Could not restore the previous FPS cap."
            end
        end
        capOn=false; fpsSetter=nil; fpsPrevious=nil; fpsAssumed=nil
        messages.cap="Off"
    end
    return true
end

local function setUnlock(enabled)
    if enabled==unlockOn then return true end
    if not enabled then return restoreUnlock() end
    if capOn then
        local stopped,why=setCap(false)
        if not stopped then return false,why end
    end
    local setter=setfpscap or set_fps_cap
    if type(setter)~="function" then return false,"This executor does not support FPS unlock." end
    local previous=fpsValue()
    local ok,result=pcall(setter,0)
    local selected=0
    if not ok or result==false then
        selected=999
        ok,result=pcall(setter,selected)
    end
    if not ok or result==false then return false,"FPS unlock request failed." end
    unlockSetter=setter;unlockPrevious=previous or 60;unlockAssumed=previous==nil;unlockApplied=selected
    unlockOn=true
    messages.cap=selected==0 and "Unlimited requested" or "999 FPS limit requested"
    if unlockAssumed then log("WARN","Previous FPS limit unreadable; disabling Unlock FPS restores 60.") end
    return true
end

local function change(object, property, value)
    local ok, before = pcall(function() return object[property] end)
    if not ok or before==nil or before==value then return false end
    local fields=originals[object]
    if fields and fields[property] then return false end
    local written = pcall(function() object[property]=value end)
    if not written then return false end
    fields=fields or {}; originals[object]=fields
    fields[property]={before=before, applied=value}
    return true
end

local function reduceEffect(object)
    if not lowOn then return end
    if object:IsA("PostEffect") or object:IsA("ParticleEmitter")
        or object:IsA("Trail") or object:IsA("Beam") then
        if change(object,"Enabled",false) then effectsChanged=effectsChanged+1 end
    end
end

local function restoreGraphics()
    for object, fields in pairs(originals) do
        for property, entry in pairs(fields) do
            pcall(function()
                if object[property]==entry.applied then object[property]=entry.before end
            end)
        end
    end
    originals=setmetatable({}, {__mode="k"})
end

local function setLow(enabled)
    if enabled==lowOn then return true end
    lowEpoch=lowEpoch+1
    for _,connection in ipairs(lowConnections) do pcall(function() connection:Disconnect() end) end
    lowConnections={}
    lowOn=enabled
    if not enabled then
        restoreGraphics(); qualityApplied=false; effectsChanged=0; messages.low="Off"
        if nativeState=="control_removed" then nativeMessage="Session change remains; rejoin to reset"
        elseif nativeIssued then nativeMessage="Local OFF; native request may need rejoin"
        else nativeState="idle";nativeMessage="Not requested" end
        return true
    end
    local ok, gameSettings=pcall(function() return UserSettings():GetService("UserGameSettings") end)
    if ok and gameSettings then
        local target=Enum.SavedQualitySetting.QualityLevel1
        local readable,current=pcall(function() return gameSettings.SavedQualityLevel end)
        qualityApplied=change(gameSettings,"SavedQualityLevel",target)
            or (readable and current==target)
    end
    change(Lighting,"GlobalShadows",false)
    messages.low=qualityApplied and "Low quality; reducing effects" or "Effects only; lower quality manually"
    nativeState,nativeMessage="pending","Waiting for native control"
    local epoch=lowEpoch
    requestNativeLow(epoch)
    local watchRoots={workspace,Lighting}
    for _,root in ipairs(watchRoots) do
        local connected, connection=pcall(function()
            return root.DescendantAdded:Connect(function(object)
                if alive and lowOn and epoch==lowEpoch then reduceEffect(object) end
            end)
        end)
        if connected then lowConnections[#lowConnections+1]=connection end
    end

    -- Existing effects are inspected lazily and in small DFS batches. Avoid
    -- Workspace:GetDescendants(), which allocates a huge array during game entry.
    task.delay(1.25,function()
        if not alive or not lowOn or epoch~=lowEpoch then return end
        local roots={Lighting}
        local living=workspace:FindFirstChild("Living")
        if living then roots[#roots+1]=living end
        for _,root in ipairs(roots) do
            if not alive or not lowOn or epoch~=lowEpoch then return end
            local pending={}
            local ok,children=pcall(function() return root:GetChildren() end)
            if ok then
                for index=#children,1,-1 do pending[#pending+1]=children[index] end
            end
            local processed=0
            while #pending>0 do
                if not alive or not lowOn or epoch~=lowEpoch then return end
                local object=pending[#pending]
                pending[#pending]=nil
                reduceEffect(object)
                local childOk,descendants=pcall(function() return object:GetChildren() end)
                if childOk then
                    for index=#descendants,1,-1 do pending[#pending+1]=descendants[index] end
                end
                processed=processed+1
                if processed%80==0 then task.wait() end
            end
        end
        if not alive or not lowOn or epoch~=lowEpoch then return end
        messages.low=qualityApplied and "Low quality; effects reduced" or "Effects only; lower quality manually"
        refresh()
    end)
    return true
end

local function makeOverlay()
    local player=Players.LocalPlayer
    local parent=player and player:FindFirstChild("PlayerGui")
    if not parent then return false end
    overlay=Instance.new("ScreenGui")
    overlay.Name="WhiteHubBlackScreen"
    overlay.IgnoreGuiInset=true; overlay.ResetOnSpawn=false
    overlay.DisplayOrder=20; overlay.ZIndexBehavior=Enum.ZIndexBehavior.Sibling
    overlay.Parent=parent
    local background=Instance.new("Frame",overlay)
    background.Name="BlackBackground"; background.Size=UDim2.new(1,0,1,0)
    background.BackgroundColor3=Color3.fromRGB(0,0,0)
    background.BorderSizePixel=0; background.Active=false
    local text=Instance.new("TextLabel",background)
    text.AnchorPoint=Vector2.new(0.5,0.5); text.Position=UDim2.new(0.5,0,0.25,0)
    text.Size=UDim2.new(0.9,0,0,68); text.BackgroundTransparency=1
    text.Text="BLACK SCREEN MODE\nWHITE HUB is still running."
    text.TextColor3=Color3.fromRGB(188,207,228); text.TextSize=16
    text.Font=Enum.Font.GothamMedium; text.TextWrapped=true
    local button=Instance.new("TextButton",background)
    button.Name="ShowGame"; button.AnchorPoint=Vector2.new(0.5,1)
    button.Position=UDim2.new(0.5,0,1,-28); button.Size=UDim2.new(0,180,0,44)
    button.Text="SHOW GAME"; button.TextSize=14; button.Font=Enum.Font.GothamBold
    button.BackgroundColor3=Color3.fromRGB(145,163,184)
    button.TextColor3=Color3.fromRGB(10,13,18); button.BorderSizePixel=0
    Instance.new("UICorner",button).CornerRadius=UDim.new(0,8)
    overlayFpsLabel=Instance.new("TextLabel",background)
    overlayFpsLabel.Name="LiveFPS"
    overlayFpsLabel.BackgroundTransparency=1
    overlayFpsLabel.AnchorPoint=Vector2.new(0.5,0.5)
    overlayFpsLabel.Position=UDim2.new(0.5,0,0.45,0)
    overlayFpsLabel.Size=UDim2.new(0.9,0,0,38)
    overlayFpsLabel.TextColor3=Color3.fromRGB(204,223,241)
    overlayFpsLabel.TextSize=24
    overlayFpsLabel.Font=Enum.Font.GothamBold
    overlayFpsLabel.Text="Measuring FPS..."
    publishFps()
    recoveryConnection=button.Activated:Connect(function()
        Settings:RestoreView()
    end)
    return true
end

local function setBlack(enabled)
    if enabled==blackOn then return true end
    if enabled then
        local ok, created=pcall(makeOverlay)
        if not ok or not created then
            if overlay then pcall(function() overlay:Destroy() end); overlay=nil end
            return false,"Could not create the black screen controls."
        end
        -- A native renderer pause can affect the game/executor's frame-driven
        -- code. This mode only draws a UI cover; the engine keeps running.
        blackOn=true
        messages.black="Black screen: visual only"
    else
        if recoveryConnection then recoveryConnection:Disconnect(); recoveryConnection=nil end
        if overlay then overlay:Destroy(); overlay=nil end
        overlayFpsLabel=nil
        blackOn=false; messages.black="Off"
    end
    return true
end

local actions={SettingsCapFPS30=setCap, SettingsUncapFPS=setUnlock, SettingsLowGraphics=setLow, SettingsBlackScreen=setBlack}
function Settings:SetOption(key,enabled)
    if not alive or not actions[key] or type(enabled)~="boolean" then return false,"Unknown setting." end
    local ok, reason=actions[key](enabled)
    if ok then
        if key=="SettingsCapFPS30" and enabled then
            config:SetMany({SettingsCapFPS30=true,SettingsUncapFPS=false})
        elseif key=="SettingsUncapFPS" and enabled then
            config:SetMany({SettingsCapFPS30=false,SettingsUncapFPS=true})
        else config:Set(key,enabled) end
    end
    log(ok and "INFO" or "WARN", ok and labels[key].." = "..tostring(enabled) or tostring(reason))
    refresh()
    return ok,reason
end
function Settings:GetStatus()
    return {build=BUILD,cap30=capOn,uncap=unlockOn,low=lowOn,black=blackOn,rendering_paused=false,
        native_low_gfx=nativeState,
        message="FPS: "..messages.cap.." | Graphics: "..messages.low.." | YBA: "..nativeMessage.." | Screen: "..messages.black}
end
function Settings:RestoreView()
    local ok,reason=setBlack(false)
    if ok and config then config:Set("SettingsBlackScreen",false) end
    if not ok then log("WARN",tostring(reason)) end
    refresh()
    return ok,reason
end
function Settings:Build(page,owner,makeToggle,theme)
    local status=self:GetStatus()
    for _,option in ipairs({{"SettingsCapFPS30",status.cap30},{"SettingsUncapFPS",status.uncap},{"SettingsLowGraphics",status.low},{"SettingsBlackScreen",status.black}}) do
        local key=option[1]
        makeToggle(page,labels[key],option[2],function(enabled)
            local ok,reason=self:SetOption(key,enabled)
            if not ok then owner:ShowPopup(reason,5) end
        end)
    end
    fpsLabel=owner:AddLabel(page,"LIVE FPS: Measuring FPS...")
    fpsLabel.Size=UDim2.new(1,-4,0,26)
    fpsLabel.TextSize=15
    fpsLabel.Font=Enum.Font.GothamBold
    fpsLabel.TextColor3=theme.GOLD_BRIGHT or theme.WHITE
    publishFps()
    statusLabel=owner:AddLabel(page,"")
    statusLabel.Size=UDim2.new(1,-4,0,86); statusLabel.TextWrapped=true; statusLabel.TextSize=10
    statusLabel.TextColor3=theme.MUTED
    local note=owner:AddLabel(page,"Low graphics is auto-enabled before other modules start. Native YBA Low GFX uses one guarded request/retry.\nNative changes may need a rejoin to undo.\nEnable Black screen manually each load.")
    note.Size=UDim2.new(1,-4,0,52); note.TextWrapped=true; note.TextSize=10
    ui=owner; refresh()
end
function Settings:Init(modules)
    if modules.TaskManager and type(modules.TaskManager.Scope)=="function" then taskScope=modules.TaskManager:Scope("Interface") end
    self:Destroy()
    config,logger=modules.Config,modules.RuntimeLog
    alive=true
    startFpsMonitor()
    if config:Get("SettingsBlackScreen")==true then
        config:Set("SettingsBlackScreen",false)
        log("INFO","Saved Black screen reset to OFF; enable the visual mode manually.")
    end

    -- Low graphics is the first startup action and is always re-enabled on a new runtime.
    local lowOk,lowReason=actions.SettingsLowGraphics(true)
    if lowOk then
        config:Set("SettingsLowGraphics",true)
    else
        log("WARN","Automatic Low Graphics could not be fully applied: "..tostring(lowReason))
    end

    for _,key in ipairs({"SettingsUncapFPS","SettingsCapFPS30"}) do
        if config:Get(key)==true then
            local ok,reason=actions[key](true)
            if not ok then log("WARN",tostring(reason)) end
        end
    end
    log("INFO","Build "..BUILD.."; Low graphics auto-enabled first; Black screen remains OFF.")
end
function Settings:Destroy()
    alive=false; ui=nil; statusLabel=nil; fpsLabel=nil;overlayFpsLabel=nil
    if fpsConnection then fpsConnection:Disconnect();fpsConnection=nil end
    measuredFps=nil
    setLow(false)
    local capOk,capReason=setCap(false)
    local unlockOk,unlockReason=restoreUnlock()
    local blackOk,blackReason=setBlack(false)
    if not capOk then log("WARN",tostring(capReason)) end
    if not unlockOk then log("WARN",tostring(unlockReason)) end
    if not blackOk then log("WARN",tostring(blackReason)) end
end
Bundle.Settings = Settings

end

do
-- BEGIN UI.lua; original module body retained.
-- =====================
-- UI.lua (WHITE HUB V3)
-- FUTURE GOLD UI: optimized black/white/bright-gold theme with lightweight glow.
-- =====================

local Players          = game:GetService("Players")
local TweenService     = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local TextService      = game:GetService("TextService")
local HttpService      = game:GetService("HttpService")

local Player    = Players.LocalPlayer
local PlayerGui = Player:WaitForChild("PlayerGui")

local UI = {}

local UI_BUILD = "SILVER-V5-PUBLIC-20261213-R22-COMPACT-DECISION"
UI.Build = UI_BUILD

local THEME = {
    BG = Color3.fromRGB(10, 13, 18),
    BG2 = Color3.fromRGB(15, 19, 25),
    PANEL = Color3.fromRGB(20, 25, 32),
    PANEL2 = Color3.fromRGB(28, 35, 44),
    PANEL3 = Color3.fromRGB(36, 45, 56),
    WHITE = Color3.fromRGB(218, 226, 236),
    MUTED = Color3.fromRGB(170, 174, 184),
    MUTED2 = Color3.fromRGB(112, 116, 128),
    GOLD = Color3.fromRGB(145, 163, 184),
    GOLD_BRIGHT = Color3.fromRGB(188, 207, 228),
    GOLD_WHITE = Color3.fromRGB(222, 233, 245),
    GOLD_DARK = Color3.fromRGB(66, 83, 103),
    GOLD_EDGE = Color3.fromRGB(98, 120, 146),
    RED = Color3.fromRGB(135, 45, 52),
    RED_BRIGHT = Color3.fromRGB(215, 74, 82),
    GREEN = Color3.fromRGB(72, 170, 105),
}

local function addGradient(parent, c1, c2, rotation)
    local g = Instance.new("UIGradient")
    g.Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0, c1),
        ColorSequenceKeypoint.new(1, c2),
    })
    g.Rotation = rotation or 90
    g.Parent = parent
    return g
end

local function addStroke(parent, color, thickness, transparency)
    local s = Instance.new("UIStroke")
    s.Color = color or THEME.GOLD_EDGE
    s.Thickness = thickness or 1.1
    s.Transparency = transparency or 0
    s.Parent = parent
    return s
end

-- Only used on the main window + launcher. No RenderStepped loops.
local function pulseStroke(stroke, brightColor, dimColor)
    if not stroke then return end
    task.spawn(function()
        while stroke.Parent do
            local up = TweenService:Create(stroke, TweenInfo.new(0.9, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), {
                Color = brightColor or THEME.GOLD_BRIGHT,
                Transparency = 0.02,
                Thickness = 1.8,
            })
            up:Play()
            up.Completed:Wait()
            if not stroke.Parent then break end
            local down = TweenService:Create(stroke, TweenInfo.new(0.9, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), {
                Color = dimColor or THEME.GOLD_EDGE,
                Transparency = 0.28,
                Thickness = 1.15,
            })
            down:Play()
            down.Completed:Wait()
        end
    end)
end

local function styleActionButton(button, primary)
    button.BorderSizePixel = 0
    button.BackgroundColor3 = primary and THEME.GOLD or THEME.PANEL2
    button.TextColor3 = primary and THEME.BG or THEME.WHITE
    local corner = button:FindFirstChildOfClass("UICorner") or Instance.new("UICorner", button)
    corner.CornerRadius = UDim.new(0, 7)
    local stroke = button:FindFirstChildOfClass("UIStroke") or addStroke(button, primary and THEME.GOLD_BRIGHT or THEME.GOLD_EDGE, 1.1, primary and 0.05 or 0.25)
    stroke.Color = primary and THEME.GOLD_BRIGHT or THEME.GOLD_EDGE
    return stroke
end

local _config      = nil
local _farm        = nil
local _webhook     = nil
local _combatFarm  = nil
local _standFarm = nil
local _standV2UI = nil
local _prestigeRuntime = nil
local _compactUI = nil
local _settings = nil
local _community = nil
local _halloween = nil
local _catalog, _choices = nil, nil
local _serverHop   = nil
local _runtimeLog   = nil
local _remoteAudit = nil

local toggleObjects = {}
local dropdownContainer = nil
local mainScreenGui = nil
local uiConnections = {}
local activeSkillCapture = nil

local function trackConnection(connection)
    if connection then table.insert(uiConnections, connection) end
    return connection
end

-- Owner-supplied button click, original MP3 bytes (1536 bytes).
-- denielcz-immersivecontrol-button-click-sound-463065.mp3
local CUSTOM_CLICK_BASE64=[=[//vUxAAAJuHs+nW+AAXrRGLDPeAAAAKjIQXUcMCCAEIIemLlJmpqZWLoJjIzc0dPNPRQ5XMsbDpNA+rsPKdjCX04RGjgjGM6BQxSXzPJ/M5l0x+HwaADDwmMgjcxWESQJGKhwY6GRiIGJemBQWAgeXwTEU0dx2FyJiMEZGWQQUgVrbjx5cjLILQCJgQJNv/L6lJuMQ5LMaeNxuX3IbjdvXM5XL7kNy/KUQw/kYsbpKSkwwpMOZ0lJSczp43bqP/D/ZQ/jkP5Yrv4/kYpKSMRixuMRiWSiMRh/IxYzlbtxu3qUQw/jX3fl+UohiMSyxn+GH50+fc68bhty2ds7cuH7HNyuG3/h+3Uf+H5fT09PT09PSWMP////1UlEMP4/j+Synp5XG43G43Db/uQzhnDOHIhzlPL4xGIxGIxLLHM6kodhhiwipFiOJOVKTAwBARTCzC1LABZiyBCAECAwQQNjAkByNLM9M0NVHjCYHXAAKq4TL/KtM28o0y/k9Tg+x3MB8BwwJgfTaITwNTxhA2+8/j4luqMCIFEwNgBTWYLmNTU0Uxgw4zZNARMnMzoyMx5jAAAbMB4EkmBUML8GEwrAggwJgx3x+jBuDNMLwKciACdKXmBWBCYHgBpgogzmDKBeYLwFhhVBhmBmDoYOoLRgggbQiW1eZViYAlOtqMaUEAwCaK0KlUurJ695/69pSVifeVdUjTC0qDsqlTWtw1z9b7vt6xUlkXt16GGqWxS1Yy/t/+a7lcyvOXD9WX8szVuo/c9Gaa/Uj+FqrBvamrFvVLRSp6M7U3WsQmPUT8TD9v/WuWbc7As5GIrykvQDErdWjjNx+obqQJJ3BmYNnbMre+Vbq5YzEhZpG5U2kGU7df/////////5q4/0QynXbgr3GdKEzd9sMOQ3Qf/////////zTuxV+4xOQM5z9QJQw9LoahVqPS9HKABQToNkIywOSmSyHN6GnKdOpCVHlGp6rOxK3Uf6bl1bOW/DMVlUNTsNW72VaXRGQ3JdduUMO67//vUxByDr83u6hz9AATgPdWIxOX4l+Oq8O4boHewrxmkdqTxmJRbspf2WP9T2JtrsEurEn+cqLrCva/0MsNWFTFcRTZYFYQwYRqCmSumws1ZUj0WSZOvMwQFQxEZOVaq+kfpXdQRGJBMPWqyJCUpdK1pJ1L5YqnMg8rqHm5gkAqNOlfJggZUCDwsxQsvoYAGYYaYoCBA4OKgkUjmmIECi3TE3cUfL0jAMziEHBC9YOFAgWGAQANFiKKQgEmQKgpKYBCaYuYIOZpOZwGh8EBgYZNMlMSCTDMcLBrA4KhNdrRhkZkiRsloUEFmwcZVMFg5iAKmAsGMawNmOBBMxQEwQsxhU2FM70s0RUy6YWTmOEgAaaJONEEvzFEzTXTu2jMjQMkNKGNBFNMGN20GjyqwyQM+EMUtM0EOHSEr5plZmCZpoJqyyaZhDpvJJtBIWOnKmmUACMqPC12LW6kACRqK5420VR6GkaR4Mzx/GS8XRkojYfnq7q4PZREI0NF2N7JEIQeGhGQG3NRr/1uNISIZGSiNjfFYqdUXYfHLGtWp6Kelsahl4npemCJu5SxpwWZL5Xy3SG6SlcpW1LZJ1KVVRh7aQfIc4KeuJwxG4o9zLVhk0VUlsLvZozZnLcn3hEus2qKeh12oBgx6W6xCmftfqCwEDBpwiTFExEQX/ZY+qAYAGgVoRRjEIMUMMUOESjajE19KyrbWgu9eieRdEAhAw8VQGThkVVRpKDxiEmW8YmIX4Eexg0mcgDnyIhcbdElSoAjol+rhTlNVIZNFN5DiKAp+PG4xdkwxjAVCrgxKMSgBgywxZQmKEgS0wWDIQEpk30tEv0kESgMCBSBAWIiR0QYBL7BYMEmAh0lkMVsHJlYEK4pMQU1FMy4xMDCqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq]=]
local function decodeClickAsset()
    local alphabet="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    local lookup={}
    for i=1,#alphabet do lookup[alphabet:sub(i,i)]=i-1 end
    local chunks={}
    for i=1,#CUSTOM_CLICK_BASE64,4 do
        local a=lookup[CUSTOM_CLICK_BASE64:sub(i,i)]
        local b=lookup[CUSTOM_CLICK_BASE64:sub(i+1,i+1)]
        local c=lookup[CUSTOM_CLICK_BASE64:sub(i+2,i+2)]
        local d=lookup[CUSTOM_CLICK_BASE64:sub(i+3,i+3)]
        local n=((a*64+b)*64+c)*64+d
        chunks[#chunks+1]=string.char(math.floor(n/65536),math.floor(n/256)%256,n%256)
    end
    return table.concat(chunks)
end
local function customClickId()
    local resolve=type(getcustomasset)=="function" and getcustomasset or getsynasset
    if type(resolve)~="function" or type(writefile)~="function" then return nil end
    local data=decodeClickAsset()
    local path="WhiteHub_UI_Click_8d81cbfe.mp3"
    local cached=false
    if type(readfile)=="function" then
        local ok,old=pcall(readfile,path)
        cached=ok and old==data
    end
    if not cached then writefile(path,data) end
    local id=resolve(path)
    if type(id)=="string" and id~="" then return id end
    return nil
end

-- UI-only sound palette, reused and released with the interface.
local uiAudio={root=nil,connections={},buttons={},pool={},last={},config=nil}
local soundPalette={
    click={"button.wav",0.15,1.15,0.045},
    on={"switch.wav",0.14,1.30,0.045},
    off={"switch.wav",0.13,0.90,0.045},
    tick={"button.wav",0.10,1.0,0.045},
    copy={"electronicpingshort.wav",0.17,1.30,0.10},
    error={"switch.wav",0.12,0.65,0.15},
    open={"switch.wav",0.13,1.45,0.10},
    close={"switch.wav",0.11,0.80,0.10},
}
function uiAudio:Play(kind,pitch)
    if not self.root or not self.root.Parent then return end
    if self.config and self.config:Get("SettingsUISounds")==false then return end
    local spec=soundPalette[kind]
    if not spec then return end
    local now=os.clock()
    if now-(self.last[kind] or -10)<spec[4] then return end
    self.last[kind]=now
    pcall(function()
        local sound=self.pool[kind]
        local custom=kind=="click" and self.pool.customClick
        if custom and custom.IsLoaded then sound=custom end
        if not sound or not sound.IsLoaded then return end
        sound:Stop()
        sound.PlaybackSpeed=math.clamp(pitch or (sound==custom and 1 or spec[3]),0.6,2)
        sound.TimePosition=0
        sound:Play()
    end)
end
function uiAudio:Tick(value)
    self:Play("tick",0.85+0.95*math.clamp(value/100,0,1))
end
function uiAudio:Destroy()
    for _,connection in ipairs(self.connections) do pcall(function() connection:Disconnect() end) end
    for _,connection in pairs(self.buttons) do pcall(function() connection:Disconnect() end) end
    table.clear(self.connections);table.clear(self.buttons)
    table.clear(self.pool);table.clear(self.last)
    if self.root then pcall(function() self.root:Destroy() end) end
    self.root=nil;self.config=nil
end
function uiAudio:Init(config)
    self:Destroy()
    self.config=config
    local ok=pcall(function()
        local service=game:GetService("SoundService")
        local old=service:FindFirstChild("WhiteHubUIAudio")
        if old then old:Destroy() end
        local root=Instance.new("Folder")
        root.Name="WhiteHubUIAudio";root.Parent=service;self.root=root
        for kind,spec in pairs(soundPalette) do
            local sound=Instance.new("Sound")
            sound.Name=kind;sound.SoundId="rbxasset://sounds/"..spec[1]
            sound.Volume=spec[2];sound.PlaybackSpeed=spec[3]
            sound.Looped=false;sound.Parent=root
            self.pool[kind]=sound
        end
        local assets={}
        for _,sound in pairs(self.pool) do assets[#assets+1]=sound end
        task.spawn(function()
            if self.root==root and root.Parent then
                pcall(function() game:GetService("ContentProvider"):PreloadAsync(assets) end)
            end
        end)
        -- Load the custom sound independently, keeping built-in clicks available.
        task.spawn(function()
            local success,id=pcall(customClickId)
            if not success or not id or self.root~=root or not root.Parent then return end
            pcall(function()
                local custom=Instance.new("Sound")
                custom.Name="CustomClick";custom.SoundId=id
                custom.Volume=soundPalette.click[2]*1.15;custom.PlaybackSpeed=1
                custom.Looped=false;custom.Parent=root
                self.pool.customClick=custom
                game:GetService("ContentProvider"):PreloadAsync({custom})
            end)
        end)
        local names={WhiteHubV3=true,WhiteHubChoices=true,WhiteHubPopup=true,
            WhiteHubCreditsPopup=true,DropdownContainer=true}
        local function bind(object)
            if not object:IsA("GuiButton") or self.buttons[object] then return end
            local screen=object:FindFirstAncestorWhichIsA("ScreenGui")
            if not screen or not names[screen.Name] then return end
            self.buttons[object]=object.Activated:Connect(function()
                if object.Parent and object:GetAttribute("WhiteHubManualAudio")~=true then
                    self:Play("click")
                end
            end)
        end
        self.connections[#self.connections+1]=PlayerGui.DescendantAdded:Connect(bind)
        self.connections[#self.connections+1]=PlayerGui.DescendantRemoving:Connect(function(object)
            local connection=self.buttons[object]
            if connection then connection:Disconnect();self.buttons[object]=nil end
        end)
        for _,screen in ipairs(PlayerGui:GetChildren()) do
            if screen:IsA("ScreenGui") and names[screen.Name] then
                for _,object in ipairs(screen:GetDescendants()) do bind(object) end
            end
        end
    end)
    if not ok then self:Destroy() end
end

-- Dynamic NPC list (unique names)
local dynamicNPCList = {}
local npcDropdownRefresh = nil

function UI:Init(Modules)
    _config      = Modules.Config
    _farm        = Modules.Farm
    _webhook     = Modules.Webhook
    _combatFarm  = Modules.CombatFarm
    _standFarm   = Modules.StandFarm
    _standV2UI = Modules.UIComponents.Stand
    _prestigeRuntime = Modules.AutoPrestigeRuntime
    _compactUI = Modules.UIComponents.Compact
    _settings = Modules.Settings
    _community = Modules.CommunityFeatures
    _halloween = Modules.HalloweenExchange
    _catalog, _choices = Modules.GameCatalog, Modules.UIComponents.Choice
    _serverHop   = Modules.ServerHop
    _runtimeLog  = Modules.RuntimeLog
    _remoteAudit = Modules.RemoteAudit
end

local function stopPrestigeForSwitch(label, keepToggleOn)
    if not _prestigeRuntime then return true end
    _prestigeRuntime:Stop()
    if _prestigeRuntime:IsBusy() then
        if not keepToggleOn then UI:SetToggleValue(label,false) end
        UI:ShowPopup("Auto Prestige result pending. Wait for confirmation before switching.",6)
        return false
    end
    return true
end

local function runtimeLog(level, message)
    if _runtimeLog and type(_runtimeLog.Write) == "function" then
        pcall(_runtimeLog.Write, _runtimeLog, level, "UI", message)
    end
end

local function copyToClipboard(text)
    if type(setclipboard) == "function" then
        local ok = pcall(setclipboard, text)
        if ok then return true end
    end
    if type(toclipboard) == "function" then
        local ok = pcall(toclipboard, text)
        if ok then return true end
    end
    if Clipboard and type(Clipboard.set) == "function" then
        local ok = pcall(function() Clipboard.set(text) end)
        if ok then return true end
    end
    return false
end

-- =====================
-- CREDITS POPUP
-- =====================
local function CreateCreditsPopup()
    local gui = Instance.new("ScreenGui")
    gui.Name = "WhiteHubCreditsPopup"
    gui.DisplayOrder = 30
    gui.Parent = PlayerGui
    gui.ResetOnSpawn = false

    local frame = Instance.new("Frame")
    frame.Size = UDim2.new(0, 190, 0, 54)
    frame.Position = UDim2.new(0, -205, 1, -170)
    frame.BackgroundColor3 = THEME.PANEL
    frame.BorderSizePixel = 0
    frame.Parent = gui
    Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 10)
    local fs = addStroke(frame, THEME.GOLD, 1.15, 0.12)
    addGradient(frame, THEME.PANEL2, THEME.BG2, 90)

    local accent = Instance.new("Frame")
    accent.Size = UDim2.new(0, 3, 1, -14)
    accent.Position = UDim2.new(0, 7, 0, 7)
    accent.BackgroundColor3 = THEME.GOLD_BRIGHT
    accent.BorderSizePixel = 0
    accent.Parent = frame
    Instance.new("UICorner", accent).CornerRadius = UDim.new(1, 0)

    local t1 = Instance.new("TextLabel", frame)
    t1.Size = UDim2.new(1, -24, 0, 26)
    t1.Position = UDim2.new(0, 17, 0, 5)
    t1.BackgroundTransparency = 1
    t1.Text = "WHITE HUB  //  V5"
    t1.TextColor3 = THEME.WHITE
    t1.TextSize = 15
    t1.Font = Enum.Font.GothamBold
    t1.TextXAlignment = Enum.TextXAlignment.Left

    local t2 = Instance.new("TextLabel", frame)
    t2.Size = UDim2.new(1, -24, 0, 17)
    t2.Position = UDim2.new(0, 17, 0, 30)
    t2.BackgroundTransparency = 1
    t2.Text = "SILVER • " .. UI_BUILD
    t2.TextColor3 = THEME.GOLD_BRIGHT
    t2.TextSize = 9
    t2.Font = Enum.Font.GothamMedium
    t2.TextXAlignment = Enum.TextXAlignment.Left

    TweenService:Create(frame, TweenInfo.new(0.32, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), {
        Position = UDim2.new(0, 10, 1, -170)
    }):Play()
    task.delay(4, function()
        if not frame.Parent then return end
        local t = TweenService:Create(frame, TweenInfo.new(0.28, Enum.EasingStyle.Quint, Enum.EasingDirection.In), {
            Position = UDim2.new(0, -205, 1, -170)
        })
        t:Play()
        t.Completed:Connect(function() if gui.Parent then gui:Destroy() end end)
    end)
end

-- =====================
-- UI HELPERS
-- =====================
local function AutoCanvas(scroll)
    local list = scroll:FindFirstChildOfClass("UIListLayout")
    if not list then return end
    local function update()
        scroll.CanvasSize = UDim2.new(0,0,0, list.AbsoluteContentSize.Y / (_compactUI and _compactUI:ScaleFor(scroll) or 1) + 10)
    end
    update()
    list:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(update)
end

local function MakeSection(parent, text)
    local frame = Instance.new("Frame")
    frame.Name = "Section"
    frame.Size = UDim2.new(1, -4, 0, 24)
    frame.BackgroundColor3 = THEME.BG2
    frame.BorderSizePixel = 0
    frame.Parent = parent
    Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 7)
    local stroke = addStroke(frame, THEME.GOLD_EDGE, 1, 0.42)

    local accent = Instance.new("Frame")
    accent.Size = UDim2.new(0, 3, 0.58, 0)
    accent.Position = UDim2.new(0, 6, 0.21, 0)
    accent.BackgroundColor3 = THEME.GOLD_BRIGHT
    accent.BorderSizePixel = 0
    accent.Parent = frame
    Instance.new("UICorner", accent).CornerRadius = UDim.new(1, 0)

    local lbl = Instance.new("TextLabel")
    lbl.Size = UDim2.new(1, -18, 1, 0)
    lbl.Position = UDim2.new(0, 14, 0, 0)
    lbl.BackgroundTransparency = 1
    lbl.Text = _compactUI and _compactUI:Caption(text) or text
    lbl.TextColor3 = THEME.GOLD_BRIGHT
    lbl.TextSize = 12
    lbl.Font = Enum.Font.GothamBold
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.Parent = frame
end

local PILOT_CONFLICTING_TOGGLES = {
    ["Enable Farm"]=true,
    ["Events Items Farm"]=true,
    ["Stand Farm (BETA)"]=true,
    ["Quest Farm"]=true,
    ["NPC Farm"]=true,
    ["Auto Prestige"]=true,
}

local function MakeToggle(parent, labelText, default, onChanged)
    local holder = Instance.new("Frame")
    holder.Name             = "ToggleRow"
    holder.Size             = UDim2.new(1,-4,0,34)
    holder.BackgroundColor3 = THEME.PANEL
    holder.BorderSizePixel  = 0
    holder.Parent           = parent
    Instance.new("UICorner", holder).CornerRadius = UDim.new(0,7)
    local stroke = Instance.new("UIStroke", holder)
    stroke.Color = THEME.GOLD_EDGE
    stroke.Transparency = 0.48
    stroke.Thickness = 1

    local lbl = Instance.new("TextLabel")
    lbl.Size             = UDim2.new(1,-68,1,0)
    lbl.Position         = UDim2.new(0,10,0,0)
    lbl.BackgroundTransparency = 1
    lbl.Text             = _compactUI and _compactUI:Caption(labelText) or labelText
    lbl.TextColor3       = THEME.WHITE
    lbl.TextScaled       = false
    lbl.TextSize         = 12
    lbl.TextTruncate     = Enum.TextTruncate.AtEnd
    lbl.Font             = Enum.Font.Gotham
    lbl.TextXAlignment   = Enum.TextXAlignment.Left
    lbl.Parent           = holder

    local state = { enabled = (default == nil) and true or default }

    local track = Instance.new("TextButton")
    track.Size             = UDim2.new(0,48,0,24)
    track.Position         = UDim2.new(1,-56,0.5,-12)
    track.BackgroundColor3 = state.enabled and THEME.GOLD or THEME.PANEL2
    track.Text             = ""
    track.BorderSizePixel  = 0
    track.Parent           = holder
    Instance.new("UICorner", track).CornerRadius = UDim.new(1,0)
    local trackStroke = addStroke(track, state.enabled and THEME.GOLD_BRIGHT or THEME.GOLD_EDGE, 1, state.enabled and 0.05 or 0.55)

    local circle = Instance.new("Frame")
    circle.Size             = UDim2.new(0,16,0,16)
    circle.Position         = state.enabled and UDim2.new(1,-19,0.5,-8) or UDim2.new(0,3,0.5,-8)
    circle.BackgroundColor3 = THEME.WHITE
    circle.BorderSizePixel  = 0
    circle.Parent           = track
    Instance.new("UICorner", circle).CornerRadius = UDim.new(1,0)

    local function render(animated)
        local bg = state.enabled and THEME.GOLD or THEME.PANEL2
        local pos = state.enabled and UDim2.new(1,-19,0.5,-8) or UDim2.new(0,3,0.5,-8)
        local strokeColor = state.enabled and THEME.GOLD_BRIGHT or THEME.GOLD_EDGE
        local strokeTransparency = state.enabled and 0.05 or 0.55
        if animated then
            TweenService:Create(track, TweenInfo.new(0.18), {BackgroundColor3 = bg}):Play()
            TweenService:Create(circle, TweenInfo.new(0.18), {Position = pos}):Play()
            TweenService:Create(trackStroke, TweenInfo.new(0.18), {Color = strokeColor, Transparency = strokeTransparency}):Play()
        else
            track.BackgroundColor3 = bg
            circle.Position = pos
            trackStroke.Color = strokeColor
            trackStroke.Transparency = strokeTransparency
        end
    end

    track:SetAttribute("WhiteHubManualAudio",true)
    track.MouseButton1Click:Connect(function()
        local nextEnabled=not state.enabled
        if nextEnabled and PILOT_CONFLICTING_TOGGLES[labelText]
            and _community and type(_community.IsPiloting)=="function" then
            local checkOk,piloting=pcall(_community.IsPiloting,_community)
            if checkOk and piloting==true then
                runtimeLog("WARN","[Pilot] Refused concurrent movement feature: "..tostring(labelText))
                UI:ShowPopup("Stop Stand Pilot before starting another farm or Auto Prestige.",5)
                return
            end
        end
        state.enabled=nextEnabled
        render(true)
        onChanged(state.enabled)
        uiAudio:Play(state.enabled and "on" or "off")
    end)

    toggleObjects[labelText] = {
        holder = holder,
        track = track,
        circle = circle,
        state = state,
        render = render,
    }
end

function UI:AddLabel(parent, text)
    local lbl = Instance.new("TextLabel")
    lbl.Size = UDim2.new(1,-4,0,24)
    lbl.Position = UDim2.new(0,2,0,0)
    lbl.BackgroundTransparency = 1
    lbl.Text = text
    lbl.TextColor3 = THEME.WHITE
    lbl.TextSize = 11
    lbl.Font = Enum.Font.Gotham
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.Parent = parent
    return lbl
end

local function ensureDropdownContainer()
    if not dropdownContainer or not dropdownContainer.Parent then
        dropdownContainer = Instance.new("ScreenGui")
        dropdownContainer.Name = "DropdownContainer"
        dropdownContainer.DisplayOrder = 31
        dropdownContainer.ResetOnSpawn = false
        dropdownContainer.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
        dropdownContainer.Parent = PlayerGui
    end
    return dropdownContainer
end

-- All compact dropdowns use the same right-side picker as multi-select controls.
local function MakeStyledDropdown(parent, labelText, options, callback)
    local holder = Instance.new("Frame")
    holder.Name = "DropdownRow"
    holder.Size = UDim2.new(1,-4,0,36)
    holder.BackgroundColor3 = THEME.PANEL
    holder.BorderSizePixel = 0
    holder.Parent = parent
    Instance.new("UICorner", holder).CornerRadius = UDim.new(0,7)
    local stroke = Instance.new("UIStroke", holder)
    stroke.Color = THEME.GOLD_EDGE
    stroke.Thickness = 1.2

    local lbl = Instance.new("TextLabel")
    lbl.Size = UDim2.new(0.46,0,1,0)
    lbl.Position = UDim2.new(0,8,0,0)
    lbl.BackgroundTransparency = 1
    lbl.Text = _compactUI and _compactUI:Caption(labelText) or labelText
    lbl.TextColor3 = THEME.WHITE
    lbl.TextScaled = false
    lbl.TextSize = 12
    lbl.TextTruncate = Enum.TextTruncate.AtEnd
    lbl.Font = Enum.Font.Gotham
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.Parent = holder

    local dropdownBtn = Instance.new("TextButton")
    dropdownBtn.Size = UDim2.new(0.52,0,1,0)
    dropdownBtn.Position = UDim2.new(0.46,0,0,0)
    dropdownBtn.BackgroundColor3 = THEME.PANEL3
    dropdownBtn.BorderSizePixel = 0
    dropdownBtn.Text = (options and options[1]) or "None"
    dropdownBtn.TextColor3 = THEME.WHITE
    dropdownBtn.TextSize = 11
    dropdownBtn.TextTruncate = Enum.TextTruncate.AtEnd
    dropdownBtn.Font = Enum.Font.Gotham
    dropdownBtn.Parent = holder
    Instance.new("UICorner", dropdownBtn).CornerRadius = UDim.new(0,7)
    local btnStroke = Instance.new("UIStroke", dropdownBtn)
    btnStroke.Color = THEME.GOLD_DARK
    btnStroke.Thickness = 1.2

    local currentOptions = options or {}
    local function getSelected()
        local selected = dropdownBtn.Text
        return table.find(currentOptions, selected) and {selected} or {}
    end
    local function setSelected(values)
        local selected = values and values[1]
        dropdownBtn.Text = selected or "None"
        if selected and callback then callback(selected) end
    end
    local function render(selected)
        dropdownBtn.Text = selected[1] or "None"
    end
    local refresh = _choices:Bind(dropdownBtn,labelText,
        function() return currentOptions end,getSelected,setSelected,
        nil,UI,THEME,trackConnection,true,render,false)

    return dropdownBtn, function(newOptions)
        currentOptions = newOptions or {}
        if not table.find(currentOptions, dropdownBtn.Text) then
            dropdownBtn.Text = currentOptions[1] or "None"
        end
        refresh()
    end
end

function UI:ShowPopup(message, duration)
    duration = duration or 3
    local screenGui = PlayerGui:FindFirstChild("WhiteHubPopup")
    if not screenGui then
        screenGui = Instance.new("ScreenGui")
        screenGui.Name = "WhiteHubPopup"
        screenGui.DisplayOrder = 31
        screenGui.ResetOnSpawn = false
        screenGui.Parent = PlayerGui
    end

    local frame = Instance.new("Frame")
    frame.Size = UDim2.new(0, 270, 0, 50)
    frame.Position = UDim2.new(1, -282, 1, -70)
    frame.BackgroundColor3 = THEME.PANEL
    frame.BackgroundTransparency = 0.03
    frame.BorderSizePixel = 0
    frame.Parent = screenGui
    Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 10)
    addStroke(frame, THEME.GOLD, 1.15, 0.12)
    addGradient(frame, THEME.PANEL2, THEME.BG2, 90)

    local accent = Instance.new("Frame")
    accent.Size = UDim2.new(0, 3, 1, -12)
    accent.Position = UDim2.new(0, 7, 0, 6)
    accent.BackgroundColor3 = THEME.GOLD_BRIGHT
    accent.BorderSizePixel = 0
    accent.Parent = frame
    Instance.new("UICorner", accent).CornerRadius = UDim.new(1,0)

    local label = Instance.new("TextLabel")
    label.Size = UDim2.new(1, -22, 1, 0)
    label.Position = UDim2.new(0, 16, 0, 0)
    label.BackgroundTransparency = 1
    label.Text = message
    label.TextColor3 = THEME.WHITE
    label.TextSize = 12
    label.Font = Enum.Font.GothamMedium
    label.TextWrapped = true
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.Parent = frame

    frame.Position = UDim2.new(1, 10, 1, -70)
    TweenService:Create(frame, TweenInfo.new(0.25, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), {Position = UDim2.new(1,-282,1,-70)}):Play()
    task.delay(duration, function()
        if not frame.Parent then return end
        local t = TweenService:Create(frame, TweenInfo.new(0.24, Enum.EasingStyle.Quint, Enum.EasingDirection.In), {Position = UDim2.new(1,10,1,-70), BackgroundTransparency = 1})
        t:Play()
        t.Completed:Connect(function() if frame.Parent then frame:Destroy() end end)
    end)
end

function UI:ShowStandDecision(info, callback)
    if type(info)~="table" or type(callback)~="function" then return false end
    local screenGui=PlayerGui:FindFirstChild("WhiteHubStandDecision")
    if screenGui then screenGui:Destroy() end
    screenGui=Instance.new("ScreenGui")
    screenGui.Name="WhiteHubStandDecision"
    screenGui.DisplayOrder=80
    screenGui.ResetOnSpawn=false
    screenGui.IgnoreGuiInset=true
    screenGui.Parent=PlayerGui

    local frame=Instance.new("Frame")
    frame.Name="StandDecision"
    frame.AnchorPoint=Vector2.new(1,0.5)
    frame.Position=UDim2.new(1,-12,0.5,0)
    frame.Size=UDim2.new(0,208,0,260)
    frame.BackgroundColor3=THEME.PANEL
    frame.BorderSizePixel=0
    frame.Parent=screenGui
    Instance.new("UICorner",frame).CornerRadius=UDim.new(0,10)
    addStroke(frame,THEME.GOLD_BRIGHT,1.35,0.05)
    addGradient(frame,THEME.PANEL2,THEME.BG2,90)

    local title=Instance.new("TextLabel")
    title.Size=UDim2.new(1,-20,0,24)
    title.Position=UDim2.new(0,10,0,8)
    title.BackgroundTransparency=1
    title.Text="STAND FOUND"
    title.TextColor3=THEME.GOLD_BRIGHT
    title.TextSize=13
    title.Font=Enum.Font.GothamBold
    title.TextXAlignment=Enum.TextXAlignment.Left
    title.Parent=frame

    local stand=Instance.new("TextLabel")
    stand.Size=UDim2.new(1,-20,0,22)
    stand.Position=UDim2.new(0,10,0,36)
    stand.BackgroundTransparency=1
    stand.Text="Stand: "..tostring(info.stand or "Unknown")
    stand.TextColor3=THEME.WHITE
    stand.TextSize=11
    stand.Font=Enum.Font.GothamBold
    stand.TextXAlignment=Enum.TextXAlignment.Left
    stand.TextTruncate=Enum.TextTruncate.AtEnd
    stand.Parent=frame

    local skin=Instance.new("TextLabel")
    skin.Size=UDim2.new(1,-20,0,34)
    skin.Position=UDim2.new(0,10,0,60)
    skin.BackgroundTransparency=1
    skin.Text="Skin: "..tostring(info.skin or "Unknown")
    skin.TextColor3=THEME.WHITE
    skin.TextSize=10
    skin.Font=Enum.Font.Gotham
    skin.TextWrapped=true
    skin.TextXAlignment=Enum.TextXAlignment.Left
    skin.Parent=frame

    local details=Instance.new("TextLabel")
    details.Size=UDim2.new(1,-20,0,34)
    details.Position=UDim2.new(0,10,0,98)
    details.BackgroundTransparency=1
    local points=tonumber(info.points)
    details.Text=("Tier: %s\\nValue: %s"):format(tostring(info.tier or "Unranked"),
        points and (tostring(points).." pts") or "Not listed")
    details.TextColor3=THEME.MUTED
    details.TextSize=10
    details.Font=Enum.Font.GothamMedium
    details.TextXAlignment=Enum.TextXAlignment.Left
    details.TextYAlignment=Enum.TextYAlignment.Top
    details.Parent=frame

    local reason=Instance.new("TextLabel")
    reason.Size=UDim2.new(1,-20,0,20)
    reason.Position=UDim2.new(0,10,0,136)
    reason.BackgroundTransparency=1
    reason.Text=tostring(info.reason or "Protected result")
    reason.TextColor3=THEME.MUTED2
    reason.TextSize=9
    reason.Font=Enum.Font.Gotham
    reason.TextXAlignment=Enum.TextXAlignment.Left
    reason.TextTruncate=Enum.TextTruncate.AtEnd
    reason.Parent=frame

    local decided=false
    local function choose(value,extra)
        if decided then return end
        decided=true
        if screenGui and screenGui.Parent then screenGui:Destroy() end
        callback(value,extra)
    end

    local function makeChoice(name,label,top,color,value)
        local button=Instance.new("TextButton")
        button.Name=name
        button.Size=UDim2.new(1,-20,0,26)
        button.Position=UDim2.new(0,10,0,top)
        button.BackgroundColor3=color
        button.BorderSizePixel=0
        button.Text=label
        button.TextColor3=Color3.new(1,1,1)
        button.TextSize=10
        button.Font=Enum.Font.GothamBold
        button.Parent=frame
        Instance.new("UICorner",button).CornerRadius=UDim.new(0,7)
        button.MouseButton1Click:Connect(function() choose(value) end)
    end

    local options=info.slot_options
    if type(options)=="table" and #options>0 then
        title.Text="KEEP + STORE"
        details.Text="All three storage slots are occupied. Select the exact Stand you want to replace."
        details.TextWrapped=true
        details.Size=UDim2.new(1,-20,0,48)
        reason.Text="The selected Stand will be equipped and removed with one Rokakaka."
        reason.TextWrapped=true
        reason.TextTruncate=Enum.TextTruncate.None
        reason.Size=UDim2.new(1,-20,0,42)
        reason.Position=UDim2.new(0,10,0,150)

        local panel=Instance.new("Frame")
        panel.Name="StorageSlotSelector"
        panel.AnchorPoint=Vector2.new(1,0.5)
        panel.Position=UDim2.new(1,-228,0.5,0)
        panel.Size=UDim2.new(0,220,0,260)
        panel.BackgroundColor3=THEME.PANEL
        panel.BorderSizePixel=0
        panel.Parent=screenGui
        Instance.new("UICorner",panel).CornerRadius=UDim.new(0,10)
        addStroke(panel,THEME.GOLD_BRIGHT,1.25,0.08)
        addGradient(panel,THEME.PANEL2,THEME.BG2,90)

        local panelTitle=Instance.new("TextLabel",panel)
        panelTitle.Size=UDim2.new(1,-16,0,23)
        panelTitle.Position=UDim2.new(0,8,0,6)
        panelTitle.BackgroundTransparency=1
        panelTitle.Text="SELECT STORAGE SLOT"
        panelTitle.TextColor3=THEME.GOLD_BRIGHT
        panelTitle.TextSize=11
        panelTitle.Font=Enum.Font.GothamBold
        panelTitle.TextXAlignment=Enum.TextXAlignment.Left

        local selectedLabel=Instance.new("TextLabel",panel)
        selectedLabel.Size=UDim2.new(1,-16,0,24)
        selectedLabel.Position=UDim2.new(0,8,0,194)
        selectedLabel.BackgroundTransparency=1
        selectedLabel.Text="Select a slot to review it"
        selectedLabel.TextColor3=THEME.MUTED
        selectedLabel.TextSize=9
        selectedLabel.Font=Enum.Font.GothamMedium
        selectedLabel.TextWrapped=true
        selectedLabel.TextXAlignment=Enum.TextXAlignment.Left

        local selected=nil
        local selectedButton=nil
        for index=1,math.min(#options,3) do
            local option=options[index]
            if type(option)=="table" then
                local row=Instance.new("TextButton")
                row.Name="StorageSlot"..tostring(index)
                row.Size=UDim2.new(1,-16,0,47)
                row.Position=UDim2.new(0,8,0,33+(index-1)*51)
                row.BackgroundColor3=THEME.PANEL2
                row.BorderSizePixel=0
                row.TextXAlignment=Enum.TextXAlignment.Left
                row.TextYAlignment=Enum.TextYAlignment.Center
                row.TextWrapped=true
                row.TextSize=9
                row.Font=Enum.Font.GothamMedium
                row.TextColor3=THEME.WHITE
                local valueText=option.points and (tostring(option.tier or "Unranked").." · "..tostring(option.points).." pts")
                    or tostring(option.tier or "Value not listed")
                row.Text=("%s  |  %s\\n%s\\n%s"):format(
                    tostring(option.display or option.slot or ("Slot "..index)),
                    tostring(option.stand or "Unknown Stand"),
                    tostring(option.skin or "No skin"),
                    valueText)
                row.Parent=panel
                Instance.new("UICorner",row).CornerRadius=UDim.new(0,6)
                addStroke(row,THEME.GOLD_EDGE,1,0.45)
                row.MouseButton1Click:Connect(function()
                    if selectedButton and selectedButton.Parent then
                        selectedButton.BackgroundColor3=THEME.PANEL2
                    end
                    selected=option
                    selectedButton=row
                    row.BackgroundColor3=THEME.GOLD_DARK
                    selectedLabel.Text=("Selected: %s — %s / %s"):format(
                        tostring(option.display or option.slot),
                        tostring(option.stand),tostring(option.skin))
                end)
            end
        end

        local cancel=Instance.new("TextButton",panel)
        cancel.Name="CancelStore"
        cancel.Size=UDim2.new(0.43,-6,0,25)
        cancel.Position=UDim2.new(0,8,1,-33)
        cancel.BackgroundColor3=Color3.fromRGB(42,112,73)
        cancel.BorderSizePixel=0
        cancel.Text="CANCEL"
        cancel.TextColor3=Color3.new(1,1,1)
        cancel.TextSize=9
        cancel.Font=Enum.Font.GothamBold
        Instance.new("UICorner",cancel).CornerRadius=UDim.new(0,6)
        cancel.MouseButton1Click:Connect(function() choose("cancel_store") end)

        local confirm=Instance.new("TextButton",panel)
        confirm.Name="AllowSwap"
        confirm.Size=UDim2.new(0.57,-10,0,25)
        confirm.Position=UDim2.new(0.43,2,1,-33)
        confirm.BackgroundColor3=THEME.RED
        confirm.BorderSizePixel=0
        confirm.Text="SWAP + ROKA"
        confirm.TextColor3=Color3.new(1,1,1)
        confirm.TextSize=9
        confirm.Font=Enum.Font.GothamBold
        Instance.new("UICorner",confirm).CornerRadius=UDim.new(0,6)
        confirm.MouseButton1Click:Connect(function()
            if selected then choose("replace_slot",selected) end
        end)
        return true
    end

    if info.swap then
        title.Text="CONFIRM SWAP + ROKA"
        stand.Text="Store: "..tostring(info.stand)
        skin.Text="Skin: "..tostring(info.skin)
        details.Text=tostring(info.swap.display).." will lose:\\n"..tostring(info.swap.stand).." / "..tostring(info.swap.skin)
        details.TextWrapped=true
        details.TextScaled=true
        reason.Text="Roka permanently removes the old Stand."
        reason.Size=UDim2.new(1,-20,0,28)
        reason.TextWrapped=true
        reason.TextTruncate=Enum.TextTruncate.None
        makeChoice("CancelStore","CANCEL STORE",174,Color3.fromRGB(42,112,73),"cancel_store")
        makeChoice("AllowSwap","ALLOW SWAP + ROKA",214,THEME.RED,"replace_slot")
        return true
    end
    makeChoice("Keep","KEEP",164,Color3.fromRGB(42,112,73),"keep")
    makeChoice("KeepStore","KEEP + STORE",194,THEME.GOLD_DARK,"keep_store")
    makeChoice("Discard","DISCARD",224,THEME.RED,"discard")
    return true
end

function UI:CloseStandDecision()
    local decisionGui = PlayerGui:FindFirstChild("WhiteHubStandDecision")
    if decisionGui then pcall(function() decisionGui:Destroy() end) end
    standUiSnapshot = nil
end

function UI:SetToggleValue(toggleName, value)
    local toggle = toggleObjects[toggleName]
    if toggle then
        toggle.state.enabled = value == true
        toggle.render(false)
        return true
    end
    warn("[UI] Toggle not found: " .. toggleName)
    return false
end

-- =====================
-- DYNAMIC NPC DETECTION (unique names, Xenon V5 style)
-- =====================
local function updateNPCList()
    local uniqueNames = {}
    local living = workspace:FindFirstChild("Living")
    if not living then
        dynamicNPCList = {}
        return dynamicNPCList
    end
    for _, obj in pairs(living:GetChildren()) do
        if obj:FindFirstChild("Spawn") then
            uniqueNames[obj.Name] = true
        end
    end
    local newList = {}
    for name in pairs(uniqueNames) do
        table.insert(newList, name)
    end
    table.sort(newList)
    dynamicNPCList = newList
    return newList
end

-- Pity conversion is an estimate based on the documented normal-roll
-- baseline (1%) and increment (0.04 percentage points per count).
-- Preserve the existing integer configuration; 0 disables the limit.
local function pityPercent(count)
    return 1+0.04*count
end
local function parsePityLimit(text)
    local raw=tostring(text or ""):lower():gsub(",","."):match("^%s*(.-)%s*$")
    if raw=="off" then return 0 end
    local percent=raw:match("^(%d+%.?%d*)%s*%%$")
    if percent then
        local value=tonumber(percent)
        if not value or value<=1 or value>10 then return nil end
        return math.ceil((value-1)*25-1e-8)
    end
    local number=raw:match("^(%d+)%s*pity$") or raw:match("^(%d+)$")
    local count=tonumber(number)
    if not count or count>10000 then return nil end
    return count
end

local function pityDragValue(x,left,width,maximum)
    local ratio=math.clamp((x-left)/math.max(1,width),0,1)
    return math.floor(ratio*maximum+0.5),ratio
end

local function buildPityControl(parent,config)
    local count=tonumber(config and config:Get("StandFarmPityLimit")) or 20
    count=math.clamp(math.floor(count),0,10000)
    local range=math.max(225,count)
    local drag=nil
    local frame=Instance.new("Frame",parent)
    frame.Name="PityLimitControl"
    frame.Size=UDim2.new(1,-4,0,108)
    frame.BackgroundColor3=THEME.PANEL2
    frame.BorderSizePixel=0
    Instance.new("UICorner",frame).CornerRadius=UDim.new(0,6)
    local title=Instance.new("TextLabel",frame)
    title.BackgroundTransparency=1
    title.Position=UDim2.new(0,8,0,3)
    title.Size=UDim2.new(1,-16,0,20)
    title.Font=Enum.Font.Code
    title.TextSize=11
    title.TextColor3=THEME.WHITE
    title.TextXAlignment=Enum.TextXAlignment.Left
    local input=Instance.new("TextBox",frame)
    input.Position=UDim2.new(0,8,0,25)
    input.Size=UDim2.new(1,-16,0,27)
    input.BackgroundColor3=THEME.PANEL3
    input.BorderSizePixel=0
    input.Font=Enum.Font.Code
    input.TextSize=12
    input.TextColor3=THEME.WHITE
    input.ClearTextOnFocus=false
    input.PlaceholderText="10 pity or 3%"
    Instance.new("UICorner",input).CornerRadius=UDim.new(0,5)
    local track=Instance.new("TextButton",frame)
    track.Name="PitySlider"
    track.Position=UDim2.new(0,8,0,52)
    track.Size=UDim2.new(1,-16,0,28)
    track.BackgroundTransparency=1
    track.AutoButtonColor=false
    track.BorderSizePixel=0
    track.Text=""
    track:SetAttribute("WhiteHubManualAudio",true)
    local rail=Instance.new("Frame",track)
    rail.Name="PityRail"
    rail.Position=UDim2.new(0,0,0.5,-5)
    rail.Size=UDim2.new(1,0,0,10)
    rail.BackgroundColor3=Color3.fromRGB(46,30,68)
    rail.BorderSizePixel=0
    rail.ClipsDescendants=true
    rail.Active=false
    Instance.new("UICorner",rail).CornerRadius=UDim.new(1,0)
    local fill=Instance.new("Frame",rail)
    fill.BackgroundColor3=Color3.fromRGB(162,89,255)
    fill.BorderSizePixel=0
    fill.Active=false
    fill.ZIndex=rail.ZIndex+1
    Instance.new("UICorner",fill).CornerRadius=UDim.new(1,0)
    local valueLabel=Instance.new("TextLabel",frame)
    valueLabel.Name="PitySliderValue"
    valueLabel.Position=UDim2.new(0,8,0,79)
    valueLabel.Size=UDim2.new(1,-16,0,13)
    valueLabel.BackgroundTransparency=1
    valueLabel.Font=Enum.Font.Code
    valueLabel.TextSize=10
    valueLabel.TextColor3=Color3.fromRGB(210,170,255)
    valueLabel.TextXAlignment=Enum.TextXAlignment.Left
    valueLabel.Active=false
    local hint=Instance.new("TextLabel",frame)
    hint.Position=UDim2.new(0,8,0,92)
    hint.Size=UDim2.new(1,-16,0,14)
    hint.BackgroundTransparency=1
    hint.Font=Enum.Font.Code
    hint.TextSize=10
    hint.TextColor3=THEME.MUTED
    hint.TextXAlignment=Enum.TextXAlignment.Left
    hint.Text="0 = OFF | % estimated (normal rolls)"
    local function render(value,dragRatio)
        local ratio=dragRatio or math.clamp(value/range,0,1)
        fill.Size=UDim2.new(ratio,0,1,0)
        fill.Visible=ratio>0
        valueLabel.Text=value==0 and "OFF" or ("%d pity  |  ~%.2f%%"):format(value,pityPercent(value))
        title.Text="Stop at pity"
        input.Text=tostring(value)
    end
    local function commit(value)
        local changed=count~=value
        count=value
        -- Keep the scale stable throughout this UI session. Typed values may expand it.
        range=math.max(range,count)
        if config and changed then config:Set("StandFarmPityLimit",count) end
        render(count)
    end
    local preview=count
    local scroll=frame:FindFirstAncestorWhichIsA("ScrollingFrame")
    local wasScrolling
    local function endDrag()
        drag=nil
        if scroll and wasScrolling~=nil then scroll.ScrollingEnabled=wasScrolling end
        wasScrolling=nil
    end
    local function move(x)
        local width=rail.AbsoluteSize.X
        if width<=0 then return end
        local value,ratio=pityDragValue(x,rail.AbsolutePosition.X,width,range)
        if value~=preview then
            preview=value
            uiAudio:Tick(preview)
        end
        render(preview,ratio)
    end
    trackConnection(input.FocusLost:Connect(function()
        if drag then return end
        local value=parsePityLimit(input.Text)
        if value==nil then
            render(count)
            hint.Text="Use 0-10000 pity or >1% to 10%"
            uiAudio:Play("error")
            return
        end
        hint.Text="0 = OFF | % estimated (normal rolls)"
        if value~=count then uiAudio:Tick(value) end
        commit(value)
    end))
    trackConnection(track.InputBegan:Connect(function(event)
        local kind=event.UserInputType
        if drag or (kind~=Enum.UserInputType.MouseButton1 and kind~=Enum.UserInputType.Touch) then return end
        drag=event
        preview=count
        if scroll then wasScrolling=scroll.ScrollingEnabled;scroll.ScrollingEnabled=false end
        move(event.Position.X)
    end))
    trackConnection(UserInputService.InputChanged:Connect(function(event)
        if not drag then return end
        if (drag.UserInputType==Enum.UserInputType.MouseButton1 and event.UserInputType==Enum.UserInputType.MouseMovement)
            or (drag.UserInputType==Enum.UserInputType.Touch and event==drag) then move(event.Position.X) end
    end))
    trackConnection(UserInputService.InputEnded:Connect(function(event)
        if not drag then return end
        if event==drag or (drag.UserInputType==Enum.UserInputType.MouseButton1 and event.UserInputType==Enum.UserInputType.MouseButton1) then
            -- The last movement sample is authoritative; release coordinates may be stale.
            endDrag()
            hint.Text="0 = OFF | % estimated (normal rolls)"
            commit(preview)
        end
    end))
    trackConnection(UserInputService.WindowFocusReleased:Connect(function()
        if drag then endDrag();render(count) end
    end))
    render(count)
end

function UI:Create()
    self:Destroy()
    toggleObjects = {}
    runtimeLog("INFO", "UI build loaded: " .. UI_BUILD)

    for _, guiName in ipairs({"WhiteHubV3", "DropdownContainer", "WhiteHubCreditsPopup"}) do
        local old = PlayerGui:FindFirstChild(guiName)
        if old then old:Destroy() end
    end

    uiAudio:Init(_config)
    CreateCreditsPopup()

    -- Initial NPC scan
    updateNPCList()
    local living = workspace:FindFirstChild("Living")
    if living then
        trackConnection(living.ChildAdded:Connect(function(child)
            if child:FindFirstChild("Spawn") then
                updateNPCList()
                if npcDropdownRefresh then npcDropdownRefresh(dynamicNPCList) end
            end
        end))
        trackConnection(living.ChildRemoved:Connect(function()
            updateNPCList()
            if npcDropdownRefresh then npcDropdownRefresh(dynamicNPCList) end
        end))
    end

    local W, H = 540, 420

    local ScreenGui = Instance.new("ScreenGui")
    ScreenGui.Name = "WhiteHubV3"
    ScreenGui.DisplayOrder = 30
    mainScreenGui = ScreenGui
    ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    ScreenGui.ResetOnSpawn   = false
    ScreenGui.Parent         = PlayerGui

    local MainFrame = Instance.new("Frame", ScreenGui)
    MainFrame.Name             = "MainFrame"
    MainFrame.BackgroundColor3 = THEME.BG
    MainFrame.BorderSizePixel  = 0
    MainFrame.AnchorPoint      = Vector2.new(0.5,0.5)
    MainFrame.Position         = UDim2.new(0.5,0,0.44,0)
    MainFrame.Size             = UDim2.new(0,W,0,H)
    MainFrame.Visible          = false
    if _compactUI then _compactUI:Responsive(MainFrame,W,H,trackConnection) end
    Instance.new("UICorner", MainFrame).CornerRadius = UDim.new(0,12)
    local mfStroke = addStroke(MainFrame, THEME.GOLD_EDGE, 1.25, 0.24)
    addGradient(MainFrame, THEME.BG, THEME.BG2, 90)
    pulseStroke(mfStroke, THEME.GOLD_BRIGHT, THEME.GOLD_EDGE)

    local TopBar = Instance.new("Frame", MainFrame)
    TopBar.Name             = "TopBar"
    TopBar.BackgroundColor3 = THEME.PANEL
    TopBar.BorderSizePixel  = 0
    TopBar.Size             = UDim2.new(1,0,0,42)
    Instance.new("UICorner", TopBar).CornerRadius = UDim.new(0,12)
    addGradient(TopBar, THEME.PANEL2, THEME.PANEL, 0)
    local topFix = Instance.new("Frame", TopBar)
    topFix.BackgroundColor3 = THEME.PANEL
    topFix.BorderSizePixel  = 0
    topFix.Position         = UDim2.new(0,0,0.5,0)
    topFix.Size             = UDim2.new(1,0,0.5,0)

    local bolt = Instance.new("TextLabel", TopBar)
    bolt.BackgroundTransparency = 1
    bolt.Position = UDim2.new(0, 12, 0, 0)
    bolt.Size = UDim2.new(0, 18, 1, 0)
    bolt.Text = "⚡"
    bolt.TextColor3 = THEME.GOLD_BRIGHT
    bolt.TextSize = 17
    bolt.Font = Enum.Font.GothamBold

    local Title = Instance.new("TextLabel", TopBar)
    Title.BackgroundTransparency = 1
    Title.BorderSizePixel = 0
    Title.Position = UDim2.new(0, 38, 0, 0)
    Title.Size = UDim2.new(0, 124, 1, 0)
    Title.Text = "WHITE HUB"
    Title.TextColor3 = THEME.WHITE
    Title.TextSize = 19
    Title.Font = Enum.Font.GothamBold
    Title.TextXAlignment = Enum.TextXAlignment.Left

    local versionLabel = Instance.new("TextLabel", TopBar)
    versionLabel.BackgroundTransparency = 1
    versionLabel.Position = UDim2.new(0, 166, 0, 1)
    versionLabel.Size = UDim2.new(0, 112, 1, -2)
    versionLabel.Text = "// V5 / SILVER"
    versionLabel.TextColor3 = THEME.GOLD_BRIGHT
    versionLabel.TextSize = 11
    versionLabel.Font = Enum.Font.GothamBold
    versionLabel.TextXAlignment = Enum.TextXAlignment.Left

    local topLine = Instance.new("Frame", TopBar)
    topLine.Size = UDim2.new(1, -20, 0, 1)
    topLine.Position = UDim2.new(0, 10, 1, -1)
    topLine.BackgroundColor3 = THEME.GOLD
    topLine.BackgroundTransparency = 0.2
    topLine.BorderSizePixel = 0

    local CloseButton = Instance.new("TextButton", TopBar)
    CloseButton.BackgroundColor3 = THEME.RED
    CloseButton.BorderSizePixel  = 0
    CloseButton.Position         = UDim2.new(1,-38,0.5,-14)
    CloseButton.Size             = UDim2.new(0,28,0,28)
    CloseButton.Text             = "X"
    CloseButton.TextColor3       = THEME.WHITE
    CloseButton.TextSize         = 16
    CloseButton.Font             = Enum.Font.GothamBold
    Instance.new("UICorner", CloseButton).CornerRadius = UDim.new(1,0)
    addStroke(CloseButton, THEME.RED_BRIGHT, 1, 0.2)
    CloseButton.MouseEnter:Connect(function()
        TweenService:Create(CloseButton, TweenInfo.new(0.12), {BackgroundColor3 = THEME.RED_BRIGHT}):Play()
    end)
    CloseButton.MouseLeave:Connect(function()
        TweenService:Create(CloseButton, TweenInfo.new(0.12), {BackgroundColor3 = THEME.RED}):Play()
    end)

    local Sidebar = Instance.new("ScrollingFrame", MainFrame)
    Sidebar.Active = true
    Sidebar.ScrollBarThickness = 2
    Sidebar.ScrollBarImageColor3 = THEME.GOLD
    Sidebar.CanvasSize = UDim2.new(0,0,0,0)
    Sidebar.AutomaticCanvasSize = Enum.AutomaticSize.Y
    Sidebar.BackgroundColor3 = THEME.BG2
    Sidebar.BackgroundTransparency = 0.08
    Sidebar.BorderSizePixel = 0
    Sidebar.Position = UDim2.new(0,8,0,49)
    Sidebar.Size = UDim2.new(0,108,1,-58)
    Instance.new("UICorner", Sidebar).CornerRadius = UDim.new(0,10)
    addStroke(Sidebar, THEME.GOLD_EDGE, 1, 0.72)
    local sidebarPadding = Instance.new("UIPadding", Sidebar)
    sidebarPadding.PaddingLeft = UDim.new(0,5)
    sidebarPadding.PaddingRight = UDim.new(0,5)
    sidebarPadding.PaddingTop = UDim.new(0,6)
    sidebarPadding.PaddingBottom = UDim.new(0,6)
    local sideLayout = Instance.new("UIListLayout", Sidebar)
    sideLayout.Padding = UDim.new(0,4)
    sideLayout.SortOrder = Enum.SortOrder.LayoutOrder

    local PagesFrame = Instance.new("Frame", MainFrame)
    PagesFrame.BackgroundTransparency = 1
    PagesFrame.BorderSizePixel        = 0
    PagesFrame.Position = UDim2.new(0,124,0,49)
    PagesFrame.Size = UDim2.new(1,-132,1,-58)

    local function MakePage(name)
        local scroll = Instance.new("ScrollingFrame", PagesFrame)
        scroll.Name                    = name
        scroll.Active                  = true
        scroll.BackgroundTransparency  = 1
        scroll.BorderSizePixel         = 0
        scroll.ScrollBarThickness      = 4
        scroll.ScrollBarImageColor3    = THEME.GOLD
        scroll.Size                    = UDim2.new(1,0,1,0)
        scroll.Visible                 = false
        local layout = Instance.new("UIListLayout", scroll)
        layout.Padding = UDim.new(0,6)
        layout.SortOrder = Enum.SortOrder.LayoutOrder
        local pad = Instance.new("UIPadding", scroll)
        pad.PaddingLeft = UDim.new(0,6)
        pad.PaddingRight = UDim.new(0,6)
        pad.PaddingTop = UDim.new(0,6)
        scroll.ClipsDescendants = true
        if _compactUI then _compactUI:Observe(scroll,trackConnection) end
        return scroll
    end

    local FarmPage    = MakePage("FarmPage")
    local StandPage   = MakePage("StandPage")
    local ItemsPage   = MakePage("ItemsPage")
    local QuestPage   = MakePage("QuestPage")
    local TeleportPage = MakePage("TeleportPage")
    local WebhookPage = MakePage("WebhookPage")
    local ConsolePage = MakePage("ConsolePage")
    local WhiteSpyPage = MakePage("WhiteSpyPage")
    local SettingsPage = MakePage("SettingsPage")
    local EventsPage = MakePage("EventsPage")
    local CreditsPage = MakePage("CreditsPage")
    FarmPage.Visible = true

    -- Sidebar groups: one entry per area, with an in-page switcher for related pages.
    -- (Console = LOGS | WHITE SPY, Tools = TELEPORT | WEBHOOK, Settings = SETTINGS | ABOUT.)
    local GROUP_BAR_H = 32
    local SetActiveTab -- forward declaration; assigned below

    local tabDefs = {
        { name="Farm",     page=FarmPage    },
        { name="Combat",   page=QuestPage   },
        { name="Stand",    page=StandPage   },
        { name="Items",    page=ItemsPage   },
        { name="Events",   page=EventsPage  },
        { name="Tools",    page=TeleportPage, group={
            { page=TeleportPage, label="TELEPORT" },
            { page=WebhookPage,  label="WEBHOOK"  },
        } },
        { name="Console",  page=ConsolePage, group={
            { page=ConsolePage,  label="LOGS"       },
            { page=WhiteSpyPage, label="WHITE SPY"  },
        } },
        { name="Settings", page=SettingsPage, group={
            { page=SettingsPage, label="SETTINGS" },
            { page=CreditsPage,  label="ABOUT"    },
        } },
    }
    local tabButtons = {}
    local tabIndicators = {}
    local groupBars = {}

    for _, def in ipairs(tabDefs) do
        if def.group then
            local bar = Instance.new("Frame")
            bar.Name = "GroupBar_" .. def.name
            bar.BackgroundTransparency = 1
            bar.BorderSizePixel = 0
            bar.Position = UDim2.new(0,4,0,0)
            bar.Size = UDim2.new(1,-8,0,GROUP_BAR_H - 4)
            bar.Visible = false
            bar.Parent = PagesFrame
            local buttons = {}
            for index, member in ipairs(def.group) do
                member.page.Position = UDim2.new(0,0,0,GROUP_BAR_H)
                member.page.Size = UDim2.new(1,0,1,-GROUP_BAR_H)
                local button = Instance.new("TextButton")
                button.Size = UDim2.new(1 / #def.group,-3,1,0)
                button.Position = UDim2.new((index - 1) / #def.group,0,0,0)
                button.BackgroundColor3 = THEME.PANEL3
                button.BorderSizePixel = 0
                button.Text = member.label
                button.TextColor3 = THEME.MUTED
                button.TextSize = 11
                button.Font = Enum.Font.GothamBold
                button.AutoButtonColor = false
                button.Parent = bar
                Instance.new("UICorner", button).CornerRadius = UDim.new(0,6)
                local stroke = Instance.new("UIStroke", button)
                stroke.Color = THEME.GOLD_EDGE
                stroke.Transparency = 0.55
                button.MouseButton1Click:Connect(function()
                    SetActiveTab(member.page)
                end)
                buttons[member.page] = button
            end
            groupBars[def.name] = { frame = bar, buttons = buttons }
        end
    end

    local C_BG2      = THEME.PANEL
    local C_BG3      = THEME.PANEL2
    local C_Stroke   = THEME.GOLD_EDGE
    local C_StrokeAct= THEME.GOLD_BRIGHT
    local C_Text     = THEME.WHITE

    local refreshConsole
    local refreshWhiteSpy
    function SetActiveTab(activePage)
        if _choices then _choices:Close() end
        for _, def in ipairs(tabDefs) do
            local isActive = (def.page == activePage)
            if def.group then
                isActive = false
                for _, member in ipairs(def.group) do
                    member.page.Visible = (member.page == activePage)
                    if member.page == activePage then
                        isActive = true
                        def.lastPage = member.page
                    end
                end
                local bar = groupBars[def.name]
                if bar then
                    bar.frame.Visible = isActive
                    for page, button in pairs(bar.buttons) do
                        local selected = page == activePage
                        button.BackgroundColor3 = selected and THEME.GOLD_DARK or THEME.PANEL3
                        button.TextColor3 = selected and THEME.WHITE or THEME.MUTED
                        local stroke = button:FindFirstChildOfClass("UIStroke")
                        if stroke then
                            stroke.Color = selected and THEME.GOLD_BRIGHT or THEME.GOLD_EDGE
                            stroke.Transparency = selected and 0.05 or 0.55
                        end
                    end
                end
            else
                def.page.Visible = isActive
            end
            local btn = tabButtons[def.name]
            if btn then
                local s = btn:FindFirstChildOfClass("UIStroke")
                local indicator = tabIndicators[def.name]
                if isActive then
                    TweenService:Create(btn, TweenInfo.new(.15), {BackgroundColor3=C_BG3, TextColor3=THEME.WHITE}):Play()
                    if s then TweenService:Create(s, TweenInfo.new(.15), {Color=C_StrokeAct, Transparency=0.05}):Play() end
                    if indicator then indicator.Visible = true end
                else
                    TweenService:Create(btn, TweenInfo.new(.15), {BackgroundColor3=C_BG2, TextColor3=THEME.MUTED}):Play()
                    if s then TweenService:Create(s, TweenInfo.new(.15), {Color=C_Stroke, Transparency=0.45}):Play() end
                    if indicator then indicator.Visible = false end
                end
            end
        end
        if activePage == ConsolePage and refreshConsole then
            task.defer(refreshConsole)
        end
        if activePage == WhiteSpyPage and refreshWhiteSpy then
            task.defer(refreshWhiteSpy)
        end
    end

    for _, def in ipairs(tabDefs) do
        local btn = Instance.new("TextButton", Sidebar)
        btn.BackgroundColor3 = C_BG2
        btn.BorderSizePixel  = 0
        btn.Size             = UDim2.new(1,0,0,34)
        btn.Text             = def.name
        btn.TextColor3       = C_Text
        btn.TextSize         = 12
        btn.Font             = Enum.Font.GothamBold
        btn.TextXAlignment   = Enum.TextXAlignment.Left
        btn.Text             = "   " .. def.name
        Instance.new("UICorner", btn).CornerRadius = UDim.new(0,7)
        local bs = Instance.new("UIStroke", btn)
        bs.Color = C_Stroke
        bs.Transparency = 0.45
        local indicator = Instance.new("Frame", btn)
        indicator.Size = UDim2.new(0, 3, 0.58, 0)
        indicator.Position = UDim2.new(0, 5, 0.21, 0)
        indicator.BackgroundColor3 = THEME.GOLD_BRIGHT
        indicator.BorderSizePixel = 0
        indicator.Visible = false
        Instance.new("UICorner", indicator).CornerRadius = UDim.new(1,0)
        tabButtons[def.name] = btn
        tabIndicators[def.name] = indicator
        btn.MouseButton1Click:Connect(function()
            SetActiveTab(def.lastPage or def.page)
        end)
    end

    do
        local s = tabButtons["Farm"]:FindFirstChildOfClass("UIStroke")
        tabButtons["Farm"].BackgroundColor3 = C_BG3
        tabButtons["Farm"].TextColor3 = THEME.WHITE
        if tabIndicators["Farm"] then tabIndicators["Farm"].Visible = true end
        if s then s.Color = C_StrokeAct; s.Transparency = 0.05 end
    end

    -- =====================
    -- SETTINGS PAGE
    -- =====================
    MakeSection(SettingsPage, "PERFORMANCE")
    if _settings then _settings:Build(SettingsPage,UI,MakeToggle,THEME) end
    MakeSection(SettingsPage, "REMOTE CONTROL")
    UI:AddLabel(SettingsPage, "Link this installation to Discord to receive private KEEP / DISCARD decisions.")
    local remoteLinkCode = Instance.new("TextBox")
    remoteLinkCode.Name = "RemoteLinkCode"
    remoteLinkCode.Size = UDim2.new(1, -4, 0, 34)
    remoteLinkCode.BackgroundColor3 = THEME.PANEL2
    remoteLinkCode.BorderSizePixel = 0
    remoteLinkCode.TextColor3 = THEME.WHITE
    remoteLinkCode.PlaceholderColor3 = THEME.MUTED
    remoteLinkCode.PlaceholderText = "Paste the 12-character code from Discord /link"
    remoteLinkCode.Text = ""
    remoteLinkCode.TextSize = 12
    remoteLinkCode.Font = Enum.Font.Gotham
    remoteLinkCode.ClearTextOnFocus = false
    remoteLinkCode.Parent = SettingsPage
    Instance.new("UICorner", remoteLinkCode).CornerRadius = UDim.new(0, 7)
    addStroke(remoteLinkCode, THEME.GOLD_EDGE, 1, 0.35)

    local remoteLinkButton = Instance.new("TextButton")
    remoteLinkButton.Name = "RemoteLinkButton"
    remoteLinkButton.Size = UDim2.new(1, -4, 0, 36)
    remoteLinkButton.Text = "LINK DISCORD ACCOUNT"
    remoteLinkButton.TextColor3 = THEME.BG
    remoteLinkButton.TextSize = 12
    remoteLinkButton.Font = Enum.Font.GothamBold
    remoteLinkButton.Parent = SettingsPage
    styleActionButton(remoteLinkButton, true)

    local remoteLinkStatus = UI:AddLabel(SettingsPage, "Not linked. Run /link in the WHITE HUB Discord server.")
    remoteLinkStatus.Name = "RemoteLinkStatus"
    remoteLinkStatus.Size = UDim2.new(1, -4, 0, 38)
    remoteLinkStatus.TextWrapped = true
    remoteLinkStatus.TextYAlignment = Enum.TextYAlignment.Center
    remoteLinkStatus.TextColor3 = THEME.MUTED

    local function refreshRemoteLinkStatus()
        if not _webhook or type(_webhook.GetRemoteDeviceStatus) ~= "function" then
            remoteLinkStatus.Text = "Remote Control service unavailable."
            return
        end
        local stateOk, state = pcall(_webhook.GetRemoteDeviceStatus, _webhook)
        if stateOk and type(state) == "table" and state.linked == true then
            remoteLinkStatus.Text = "Linked to Discord on this installation. Use /status in Discord to verify the server connection."
            remoteLinkStatus.TextColor3 = THEME.GOLD_BRIGHT
        else
            remoteLinkStatus.Text = "Not linked. Run /link in the WHITE HUB Discord server."
            remoteLinkStatus.TextColor3 = THEME.MUTED
        end
    end
    refreshRemoteLinkStatus()

    local remoteLinkBusy = false
    trackConnection(remoteLinkButton.Activated:Connect(function()
        if remoteLinkBusy then return end
        if not _webhook or type(_webhook.LinkRemoteDevice) ~= "function" then
            remoteLinkStatus.Text = "Remote Control service unavailable."
            return
        end
        local code = tostring(remoteLinkCode.Text or ""):upper():gsub("%s+", "")
        if #code ~= 12 then
            remoteLinkStatus.Text = "Enter the 12-character code generated by Discord /link."
            return
        end
        remoteLinkBusy = true
        remoteLinkButton.Text = "LINKING..."
        remoteLinkButton.Active = false
        task.spawn(function()
            local callOk, linked, message = pcall(
                _webhook.LinkRemoteDevice,
                _webhook,
                code,
                "YBA / " .. tostring(game.JobId)
            )
            remoteLinkBusy = false
            remoteLinkButton.Active = true
            remoteLinkButton.Text = "LINK DISCORD ACCOUNT"
            if callOk and linked == true then
                remoteLinkCode.Text = ""
                remoteLinkStatus.Text = tostring(message or "Discord linked successfully.")
                remoteLinkStatus.TextColor3 = THEME.GOLD_BRIGHT
                UI:ShowPopup("WHITE HUB linked to Discord.", 4)
            else
                remoteLinkStatus.Text = tostring(callOk and message or "Link request failed; check the Console.")
                remoteLinkStatus.TextColor3 = THEME.RED
            end
        end)
    end))
    MakeSection(SettingsPage, "INTERFACE")

    MakeToggle(SettingsPage,"UI Sounds",not (_config and _config:Get("SettingsUISounds")==false),function(enabled)
        if _config then _config:Set("SettingsUISounds",enabled) end
    end)
    AutoCanvas(SettingsPage)

    -- =====================
    -- FARM PAGE
    -- =====================
    MakeSection(FarmPage, "FARM SETTINGS")
    
    MakeToggle(FarmPage, "Enable Farm", _config and _config:Get("FarmEnabled"), function(v)
        if v and not stopPrestigeForSwitch("Enable Farm") then return end
        if v and _standFarm and _standFarm:IsRunning() then
            _standFarm:Pause("another user-selected mode/settings change")
        end
        if _config then
            if v then
                _config:SetMany({FarmEnabled=true, EventItemsFarmEnabled=false})
                UI:SetToggleValue("Events Items Farm", false)
            else
                _config:Set("FarmEnabled", false)
            end
        end
        if not v then
            print("[UI] Farm disabled by user.")
            runtimeLog("INFO", "Farm disabled by user.")
            if _webhook then _webhook:SendFarmDisabled() end
        else
            print("[UI] Farm enabled. Resuming...")
            runtimeLog("INFO", "Farm enabled by user.")
            if _webhook then _webhook:SendFarmResumed() end
        end
    end)
    
    MakeToggle(FarmPage, "Fast Pickup (All Item Farms) - recommended",_config and _config:Get("FastPickupEnabled")==true,function(v)
        if _config then _config:Set("FastPickupEnabled",v==true) end
        runtimeLog("INFO","[PickupTune] "..(v and "Shared fast pickup enabled for Item/Event/Auto Prestige/Stand restocks"
            or "Shared fast pickup disabled for all item collectors"))
    end)

    MakeToggle(FarmPage, "Auto Sell", _config and _config:Get("AutoSell"), function(v)
        if _config then _config:Set("AutoSell", v) end
    end)
    MakeToggle(FarmPage, "Auto Buy Lucky", _config and _config:Get("BuyLucky"), function(v)
        if _config then _config:Set("BuyLucky", v) end
    end)
    -- Event currency: Lucky Arrow from Jack's "Normal Items" shop (100 points). Persisted.
    MakeToggle(FarmPage, "Auto Buy Lucky (Candy)", _config and _config:Get("HalloweenAutoBuyLucky")==true, function(v)
        if _config then _config:Set("HalloweenAutoBuyLucky", v==true) end
        runtimeLog("INFO", "[Halloween] Auto Buy Lucky Arrow (candy) "..(v and "ON" or "OFF"))
        if v and _halloween and type(_halloween.LuckyBuyReadiness)=="function" then
            local ok,ready,why=pcall(_halloween.LuckyBuyReadiness,_halloween)
            UI:ShowPopup(ready and "Auto Buy Lucky (Candy) armed: buys a Lucky Arrow at each safe checkpoint while you have 100+ points."
                or ("Auto Buy Lucky (Candy) armed, pending: "..tostring(ok and why or "not ready")..". No points spent."),7)
        end
    end)

    MakeToggle(FarmPage, "Stay in Private Server", _config and _config:Get("StayInPrivateServer"), function(v)
        if _config then _config:Set("StayInPrivateServer", v) end
        print("[UI] Stay in Private Server set to " .. tostring(v))
        runtimeLog("INFO", "Stay in Private Server = " .. tostring(v))
    end)
    -- Manual Server Hop uses the existing ServerHop.lua logic. No automatic
    -- hop timers or Merchant code are changed.
    local manualHopBusy = false
    local manualHopButton = Instance.new("TextButton")
    manualHopButton.Size = UDim2.new(1, -4, 0, 34)
    manualHopButton.Font = Enum.Font.GothamBold
    manualHopButton.TextSize = 13
    manualHopButton.Text = "SERVER HOP NOW"
    manualHopButton.Parent = FarmPage
    styleActionButton(manualHopButton, false)
    trackConnection(manualHopButton.MouseButton1Click:Connect(function()
        if not stopPrestigeForSwitch("Auto Prestige") then return end
        if manualHopBusy then return end
        manualHopBusy = true
        manualHopButton.Text = "HOPPING..."
        task.spawn(function()
            local ok, result = pcall(function()
                return _serverHop and _serverHop:Hop() or false
            end)
            if not ok or result ~= true then
                runtimeLog("WARN", "Manual Server Hop did not start: " .. tostring(result))
            end
            task.wait(1.2)
            if manualHopButton.Parent then
                manualHopButton.Text = "SERVER HOP NOW"
            end
            manualHopBusy = false
        end)
    end))

    MakeSection(FarmPage, "PRESTIGE")
    MakeToggle(FarmPage, "Auto Prestige", _config and _config:Get("AutoPrestige"), function(v)
        if _prestigeRuntime then
            if not v then _prestigeRuntime:Stop(); return end
            _config:SetMany({FarmEnabled=false,EventItemsFarmEnabled=false,QuestFarmEnabled=false,NPCFarmEnabled=false,AutoPrestige=false})
            if _standFarm then _standFarm:Pause("another user-selected mode/settings change") end
            if _combatFarm then _combatFarm:Stop() end
            UI:SetToggleValue("Enable Farm",false); UI:SetToggleValue("Events Items Farm",false)
            UI:SetToggleValue("Quest Farm",false); UI:SetToggleValue("NPC Farm",false)
            if _farm and _farm.WaitForCollection and not _farm:WaitForCollection(3) then
                UI:SetToggleValue("Auto Prestige", false)
                UI:ShowPopup("Pickup is still finishing; retry Auto Prestige.", 5)
                return
            end
            local ok,reason=_prestigeRuntime:Start()
            if not ok then UI:SetToggleValue("Auto Prestige",false); UI:ShowPopup(tostring(reason),6) end
            return
        end
        if _config then
            if v then
                _config:SetMany({ AutoPrestige = true, EventItemsFarmEnabled = false, QuestFarmEnabled = false, NPCFarmEnabled = false })
            else
                _config:Set("AutoPrestige", false)
            end
        end
        getgenv().AutoPrestigeEnabled = v
        if v then
            if _standFarm and _standFarm:IsRunning() then
                _standFarm:Pause("another user-selected mode/settings change")
            end
            UI:SetToggleValue("Quest Farm", false)
            UI:SetToggleValue("NPC Farm", false)
            UI:SetToggleValue("Events Items Farm", false)
            if _combatFarm then _combatFarm:Stop() end
            print("[UI] Auto Prestige enabled.")
            runtimeLog("INFO", "Auto Prestige enabled.")
        else
            print("[UI] Auto Prestige disabled.")
            runtimeLog("INFO", "Auto Prestige disabled.")
        end
    end)

    -- Read-only Story Analyzer, placed directly below Auto Prestige.
    local storyAnalyzerBusy = false
    local storyAnalyzerButton = Instance.new("TextButton")
    storyAnalyzerButton.Size = UDim2.new(1, -4, 0, 34)
    storyAnalyzerButton.Font = Enum.Font.GothamBold
    storyAnalyzerButton.TextSize = 12
    storyAnalyzerButton.Text = "RECORD STORY / NPC / DIALOGUE (30s)"
    storyAnalyzerButton.Parent = FarmPage
    styleActionButton(storyAnalyzerButton, false)
    trackConnection(storyAnalyzerButton.MouseButton1Click:Connect(function()
        if storyAnalyzerBusy then return end
        if not _community or type(_community.WatchStoryAnalyzer) ~= "function" then
            UI:ShowPopup("Story Analyzer unavailable.", 5)
            return
        end
        storyAnalyzerBusy = true
        storyAnalyzerButton.Text = "RECORDING STORY DATA..."
        task.spawn(function()
            local ok, result = pcall(function()
                return _community:WatchStoryAnalyzer(30)
            end)
            if not ok then
                runtimeLog("WARN", "Story Analyzer failed: " .. tostring(result))
                UI:ShowPopup("Story Analyzer failed; check Console.", 5)
            elseif result ~= true then
                UI:ShowPopup(tostring(result), 5)
            else
                UI:ShowPopup("Story capture finished. Copy [StoryAnalyzer] lines from Console.", 6)
            end
            storyAnalyzerBusy = false
            if storyAnalyzerButton.Parent then
                storyAnalyzerButton.Text = "RECORD STORY / NPC / DIALOGUE (30s)"
            end
        end)
    end))

    if _prestigeRuntime then _prestigeRuntime:BuildStatus(FarmPage,UI) end

    do
    local FarmPage = StandPage
    MakeSection(FarmPage, "STAND FARM")

    local function stopStandFarmForSettingsChange()
        if _standFarm then _standFarm:Pause("another user-selected mode/settings change") end
    end

    local availableStands = {
        "Star Platinum", "The World", "Crazy Diamond", "Killer Queen",
        "Gold Experience", "King Crimson", "Silver Chariot", "Whitesnake",
        "Stone Free", "The Hand", "Hierophant Green", "Magician's Red",
        "Purple Haze", "White Album", "Aerosmith", "Six Pistols", "Cream",
        "Mr. President", "Scary Monsters", "The World Alternate Universe",
        "D4C", "Tusk ACT 1", "Soft & Wet", "Sticky Fingers", "Anubis",
        "Hermit Purple", "Beach Boy", "Red Hot Chili Pepper",
        "Gold Experience Requiem", "Chariot Requiem", "C-Moon", "Made in Heaven",
        "Tusk ACT 2", "Tusk ACT 3", "Tusk ACT 4", "D4C: Love Train",
        "Killer Queen: Bites the Dust", "King Crimson Requiem",
        "Crazy Diamond Requiem", "Star Platinum: The World",
        "The World Over Heaven", "Diver Down", "Shadow The World",
        "Weather Report", "Soft & Wet: Go Beyond", "Chili Pepper (Alternate Universe)",
    }

    local function selectedStandTargets()
        local saved = _config and _config:Get("StandFarmTargets")
        if type(saved) == "table" then return _catalog:Names(saved) end
        local legacy = _config and _config:Get("StandFarmTarget")
        return _catalog:Names({}, type(legacy) == "string" and {legacy} or {})
    end
    _choices:Build(FarmPage, "Stands",
        function() return availableStands end,
        selectedStandTargets,
        function(names)
            if not _config then return false end
            _config:Set("StandFarmTargets", names)
            _config:Set("StandFarmTarget", "")
        end,
        stopStandFarmForSettingsChange, UI, THEME, trackConnection)

    if _standV2UI then
        _standV2UI:BuildSkins(FarmPage, UI, _config, _standFarm,
            stopStandFarmForSettingsChange, trackConnection, THEME, _choices, _catalog)
    end

    MakeSection(FarmPage, "CONSUMABLES")
    local function getSelectedConsumables()
        local saved = _config and _config:Get("StandFarmConsumables")
        if type(saved) ~= "table" then
            return {"Mysterious Arrow", "Rib Cage of The Saint's Corpse"}
        end
        local out = {}
        for _, name in ipairs(saved) do
            if type(name) == "string" then out[#out + 1] = name end
        end
        return out
    end

    local luckyAllowed = (_config and _config:Get("StandFarmUseLuckyArrow")) == true
    local function getConsumableOptions()
        local options = {"Mysterious Arrow", "Rib Cage of The Saint's Corpse"}
        if luckyAllowed then options[#options + 1] = "Lucky Arrow" end
        return options
    end
    local function getVisibleConsumableSelection()
        local selected = getSelectedConsumables()
        local options = getConsumableOptions()
        local filtered = {}
        for _, name in ipairs(selected) do
            if table.find(options, name) then filtered[#filtered + 1] = name end
        end
        return filtered
    end
    local function saveConsumableSelection(names)
        if not _config or type(names) ~= "table" then return false end
        local allowed = getConsumableOptions()
        local selected, seen = {}, {}
        for _, name in ipairs(names) do
            if not table.find(allowed, name) then
                UI:ShowPopup("This consumable is not authorized or available.", 5)
                return false
            end
            if not seen[name] then
                seen[name] = true
                selected[#selected + 1] = name
            end
        end
        _config:Set("StandFarmConsumables", selected)
        return true
    end

    local _, refreshConsumablePicker = _choices:Build(FarmPage, "Consumables",
        getConsumableOptions,
        getVisibleConsumableSelection,
        saveConsumableSelection,
        stopStandFarmForSettingsChange, UI, THEME, trackConnection)

    MakeToggle(FarmPage, "Use Lucky Arrow (optional)", luckyAllowed, function(enabled)
        stopStandFarmForSettingsChange()
        luckyAllowed = enabled == true
        if _config then
            _config:Set("StandFarmUseLuckyArrow", luckyAllowed)
            if not luckyAllowed then
                local selected = getSelectedConsumables()
                for index = #selected, 1, -1 do
                    if selected[index] == "Lucky Arrow" then table.remove(selected, index) end
                end
                _config:Set("StandFarmConsumables", selected)
            end
        end
        if refreshConsumablePicker then refreshConsumablePicker() end
    end)

    MakeSection(FarmPage, "EVOLUTIONS")
    local requiemInfo = UI:AddLabel(FarmPage,
        "Auto Requiem detects your equipped Stand automatically and uses the Requiem Arrow for supported base Stands. No Stand or skin target selection is required. Complete Rin's SBR unlock manually; the race is not automated.")
    requiemInfo.TextWrapped = true
    requiemInfo.Size = UDim2.new(1, -4, 0, 42)
    requiemInfo.TextYAlignment = Enum.TextYAlignment.Top
    MakeToggle(FarmPage, "Auto Requiem",
        _config and _config:Get("StandFarmAutoRequiem") == true, function(enabled)
            stopStandFarmForSettingsChange()
            if _config then _config:Set("StandFarmAutoRequiem", enabled) end
        end)

    local mihInfo = UI:AddLabel(FarmPage,
        "Auto MIH does not require selecting Made in Heaven or a skin. When enabled, a Whitesnake roll is preserved and automatically starts Pucci's Green Baby quests; C-Moon then continues Heaven's Plan. Keep C-Moon equipped for the final Pucci dialogue.")
    mihInfo.TextWrapped = true
    mihInfo.Size = UDim2.new(1, -4, 0, 42)
    mihInfo.TextYAlignment = Enum.TextYAlignment.Top
    MakeToggle(FarmPage, "Auto MIH",
        _config and _config:Get("StandFarmAutoMIH") == true, function(enabled)
            -- The progression is automatic: no Made in Heaven target/skin selection
            -- is required, and the running Stand Farm reads this flag live.
            if _config then _config:Set("StandFarmAutoMIH", enabled) end
        end)

    local requiemExceptionInfo = UI:AddLabel(FarmPage,
        "Crazy Diamond Requiem has a separate Suno quest (healing, criminals, villain-Stand players and Yoshikage Kira). This automation will not consume an arrow for that path.")
    requiemExceptionInfo.TextWrapped = true
    requiemExceptionInfo.Size = UDim2.new(1, -4, 0, 42)
    requiemExceptionInfo.TextYAlignment = Enum.TextYAlignment.Top

    MakeSection(FarmPage, "PROTECTION")
    MakeToggle(FarmPage, "Keep Valuable Skin",
        not (_config and _config:Get("StandFarmKeepValuableSkin") == false), function(enabled)
            stopStandFarmForSettingsChange()
            if _config then _config:Set("StandFarmKeepValuableSkin", enabled) end
        end)
    MakeToggle(FarmPage, "Keep Any Shiny",
        _config and _config:Get("StandFarmKeepAnyShiny") == true, function(enabled)
            stopStandFarmForSettingsChange()
            if _config then _config:Set("StandFarmKeepAnyShiny", enabled) end
        end)
    MakeToggle(FarmPage, "Auto Restock + Server Hop (BETA)",
        (_config and _config:Get("StandFarmAutoRestock")) == true, function(enabled)
            if _standFarm then _standFarm:Pause("another user-selected mode/settings change") end
            if _config then _config:Set("StandFarmAutoRestock", enabled) end
        end)

    buildPityControl(FarmPage,_config)

    MakeSection(FarmPage, "AUTOMATION")
    MakeToggle(FarmPage, "Stand Farm (BETA)",
        _config and _config:Get("StandFarmEnabled")==true, function(enabled)
        if enabled and _config then _config:Set("StandFarmEnabled",true) end
        if enabled and _config and _config:Get("EventItemsFarmEnabled") then
            if _standFarm then _standFarm:ResumeSavedSession() end
            UI:ShowPopup("Stand Farm remains ON; it will resume after Events Items Farm finishes.", 5)
            return
        end
        if enabled and not stopPrestigeForSwitch("Stand Farm (BETA)",true) then
            if _standFarm then _standFarm:ResumeSavedSession() end
            return
        end
        if not _standFarm then
            runtimeLog("WARN","StandFarm module unavailable; saved Stand Farm intent remains ON")
            UI:ShowPopup("Stand Farm module is unavailable; saved ON state was retained.", 5)
            return
        end
        if enabled then
            if _config then _config:Set("StandFarmEnabled",true) end
            local callOk,ok,reason=pcall(function() return _standFarm:Start() end)
            if not callOk then reason=ok;ok=false end
            if not ok then
                if _config and _config:Get("StandFarmEnabled")==true then
                    runtimeLog("WARN", "Stand Farm remains ON; waiting for a safe retry: " .. tostring(reason))
                    _standFarm:ResumeSavedSession()
                    UI:ShowPopup("Stand Farm remains ON and will retry: "..tostring(reason), 5)
                else
                    UI:SetToggleValue("Stand Farm (BETA)", false)
                    runtimeLog("INFO", "Stand Farm completed a protection/target/pity requirement: " .. tostring(reason))
                    UI:ShowPopup(tostring(reason), 5)
                end
            end
        else
            _standFarm:Stop()
        end
    end)

    local standStatus = UI:AddLabel(FarmPage, "Stand Farm: idle")
    standStatus.TextScaled = false
    standStatus.TextWrapped = true
    standStatus.Size = UDim2.new(1, -4, 0, 40)
    task.spawn(function()
        while standStatus.Parent do
            task.wait(2)
            if not standStatus.Parent then break end
            if _standFarm then
                local state = uiStandStatus(_standFarm)
                standStatus.Text = ("%s | %s | Pity %s | Rolls %d\n%s"):format(
                    tostring(state.consumable or "no source"), tostring(state.stand or "?"), tostring(state.pity or "?"),
                    tonumber(state.rolls) or 0, tostring(state.message or "Idle"))
                if not state.running and not (_config and _config:Get("StandFarmEnabled")==true) then
                    UI:SetToggleValue("Stand Farm (BETA)", false)
                end
            end
        end
    end)

    if _standV2UI then _standV2UI:BuildStats(FarmPage,UI,_standFarm,trackConnection,styleActionButton) end
    AutoCanvas(FarmPage)

    end
    AutoCanvas(FarmPage)

    -- =====================
    -- ITEMS PAGE
    -- =====================
    MakeSection(ItemsPage, "SELL ITEMS")

    -- Manual one-shot Merchant sale: independent of the Auto Sell toggle and
    -- the Server Hop timer. The same saved item selection is respected.
    local sellNowButton = Instance.new("TextButton")
    sellNowButton.Name = "SellNow"
    sellNowButton.Size = UDim2.new(1, -4, 0, 36)
    sellNowButton.Text = "SELL NOW"
    sellNowButton.Font = Enum.Font.GothamBold
    sellNowButton.TextSize = 13
    sellNowButton.Parent = ItemsPage
    styleActionButton(sellNowButton, true)

    local manualSaleUiBusy = false
    trackConnection(sellNowButton.MouseButton1Click:Connect(function()
        if manualSaleUiBusy then return end
        if not _farm or type(_farm.SellNow) ~= "function" then
            UI:ShowPopup("Manual Merchant sale is unavailable.", 4)
            return
        end
        manualSaleUiBusy = true
        sellNowButton.Text = "SELLING..."
        task.spawn(function()
            local ok, sold, description = pcall(function()
                return _farm:SellNow()
            end)
            if ok and sold then
                runtimeLog("INFO", "SELL NOW: " .. tostring(description))
                UI:ShowPopup(tostring(description), 4)
            else
                local reason = ok and tostring(description) or "Unexpected sale error; see Console"
                runtimeLog("WARN", "SELL NOW: " .. reason)
                UI:ShowPopup(reason, 5)
            end
            if sellNowButton and sellNowButton.Parent then
                sellNowButton.Text = "SELL NOW"
            end
            manualSaleUiBusy = false
        end)
    end))

    local itemOrder = { "Gold Coin","Diamond","Rokakaka","Pure Rokakaka","Mysterious Arrow","Lucky Arrow","Lucky Stone Mask","Ancient Scroll","Caesar's Headband","Stone Mask","Rib Cage of The Saint's Corpse","Quinton's Glove","Zeppeli's Hat","Clackers","Steel Ball","Dio's Diary", }
    for _, name in ipairs(itemOrder) do
        local default = _config and _config:GetSellItem(name)
        if default == nil then default = true end
        MakeToggle(ItemsPage, name, default, function(v)
            if _config then _config:SetSellItem(name, v) end
        end)
    end
    AutoCanvas(ItemsPage)

    -- =====================
    -- QUESTS & NPCS TAB
    -- =====================
    MakeSection(QuestPage, "QUEST FARM")
    
    MakeToggle(QuestPage, "Auto Choose Quest", _config and _config:Get("AutoChooseQuest"), function(v)
        if _config then _config:Set("AutoChooseQuest", v) end
        print("[UI] Auto Choose Quest set to " .. tostring(v))
        runtimeLog("INFO", "Auto Choose Quest = " .. tostring(v))
    end)
    
    local questList = {
        "Officer Sam [Lvl. 1+]",
        "Deputy Bertrude [Lvl. 10+]",
        "Abbacchio's Partner [Lvl 15+]",
        "Homeless Man Jill [Lvl. 15+]",
        "Dracula [Lvl. 20+]",
        "William Zeppeli [Lvl. 25+]",
        "Doppio [Lvl. 30+]",
        "Dio [Lvl. 35+]",
        "Heaven Ascension DIO"
    }
    local questDropdown = _choices:Build(QuestPage,"Quest",
        function() return _catalog:GetQuests(questList) end,
        function() return _catalog:Names({}, {_config and _config:Get("SelectedQuest")}) end,
        function(names)
            local selected=names[1]
            if _catalog:IsInfo(selected) or not table.find(questList,selected) then
                UI:ShowPopup("Quest catalog only: objective not mapped. Current quest selection unchanged.",5)
                return false
            end
            if _config then _config:Set("SelectedQuest",selected) end
        end,nil,UI,THEME,trackConnection,true)

    -- Quest/NPC are mutually exclusive and CombatFarm enforces one worker.
    MakeToggle(QuestPage, "Quest Farm", _config and _config:Get("QuestFarmEnabled"), function(v)
        if v and not stopPrestigeForSwitch("Quest Farm") then return end
        if v and _config and _config:Get("EventItemsFarmEnabled") then
            _config:Set("EventItemsFarmEnabled", false)
            UI:SetToggleValue("Events Items Farm", false)
            if _farm and _farm.WaitForCollection and not _farm:WaitForCollection(3) then
                UI:SetToggleValue("Quest Farm", false)
                UI:ShowPopup("Event pickup is still in progress. Try Quest Farm again.", 5)
                return
            end
        end
        if _config then
            if v then
                _config:SetMany({ QuestFarmEnabled = true, NPCFarmEnabled = false, EventItemsFarmEnabled = false, AutoPrestige = false })
            else
                _config:Set("QuestFarmEnabled", false)
            end
        end
        if v then
            if _standFarm and _standFarm:IsRunning() then
                _standFarm:Pause("another user-selected mode/settings change")
            end
            getgenv().AutoPrestigeEnabled = false
            UI:SetToggleValue("NPC Farm", false)
            UI:SetToggleValue("Events Items Farm", false)
            UI:SetToggleValue("Auto Prestige", false)
            runtimeLog("INFO", "Quest Farm enabled.")
            if _combatFarm then _combatFarm:StartQuest() end
        else
            runtimeLog("INFO", "Quest Farm disabled.")
            if _combatFarm then
                local running, mode = _combatFarm:IsRunning()
                if running and mode == "Quest" then _combatFarm:Stop() end
            end
        end
    end)
    
    MakeSection(QuestPage, "NPC FARM")
    
    -- Dynamic NPC dropdown (unique names) with refresh support
    local npcBtn, npcRefresh = MakeStyledDropdown(QuestPage, "Select NPC", dynamicNPCList, function(selected)
        if _config then _config:Set("SelectedNPC", selected) end
    end)
    npcDropdownRefresh = npcRefresh
    local savedNPC = _config and _config:Get("SelectedNPC")
    if savedNPC and savedNPC ~= "" and table.find(dynamicNPCList, savedNPC) then
        npcBtn.Text = savedNPC
    end
    
    MakeToggle(QuestPage, "NPC Farm", _config and _config:Get("NPCFarmEnabled"), function(v)
        if v and not stopPrestigeForSwitch("NPC Farm") then return end
        if v and _config and _config:Get("EventItemsFarmEnabled") then
            _config:Set("EventItemsFarmEnabled", false)
            UI:SetToggleValue("Events Items Farm", false)
            if _farm and _farm.WaitForCollection and not _farm:WaitForCollection(3) then
                UI:SetToggleValue("NPC Farm", false)
                UI:ShowPopup("Event pickup is still in progress. Try NPC Farm again.", 5)
                return
            end
        end
        if _config then
            if v then
                _config:SetMany({ NPCFarmEnabled = true, QuestFarmEnabled = false, EventItemsFarmEnabled = false, AutoPrestige = false })
            else
                _config:Set("NPCFarmEnabled", false)
            end
        end
        if v then
            if _standFarm and _standFarm:IsRunning() then
                _standFarm:Pause("another user-selected mode/settings change")
            end
            getgenv().AutoPrestigeEnabled = false
            UI:SetToggleValue("Quest Farm", false)
            UI:SetToggleValue("Events Items Farm", false)
            UI:SetToggleValue("Auto Prestige", false)
            runtimeLog("INFO", "NPC Farm enabled.")
            if _combatFarm then _combatFarm:StartNPC() end
        else
            runtimeLog("INFO", "NPC Farm disabled.")
            if _combatFarm then
                local running, mode = _combatFarm:IsRunning()
                if running and mode == "NPC" then _combatFarm:Stop() end
            end
        end
    end)

    -- One-shot player targeting: dropdown only lists current server players.
    -- CombatFarm moves only StandMorph; the local HumanoidRootPart stays put.
    MakeSection(QuestPage, "PLAYER TARGET")
    local PLAYER_PLACEHOLDER="Select a player..."
    local NO_PLAYERS="No other players"
    local selectedTargetPlayer=nil -- Player instance; never auto-selected
    local playerLabelMap={}
    local playerTargetDropdown,playerTargetDropdownRefresh=nil,nil
    local function playerLabel(other)
        if other.DisplayName~="" and other.DisplayName~=other.Name then
            return ("%s (@%s)"):format(other.DisplayName,other.Name)
        end
        return other.Name
    end
    -- `leaving` is excluded because PlayerRemoving fires while it is still listed.
    local function currentPlayerTargets(leaving)
        local labels={}
        playerLabelMap={}
        for _,other in ipairs(Players:GetPlayers()) do
            if other~=Player and other~=leaving and other.Parent==Players then
                local label=playerLabel(other)
                labels[#labels+1]=label
                playerLabelMap[label]=other
            end
        end
        table.sort(labels)
        table.insert(labels,1,#labels==0 and NO_PLAYERS or PLAYER_PLACEHOLDER)
        return labels
    end
    local playerTargetOptions=currentPlayerTargets(nil)
    playerTargetDropdown,playerTargetDropdownRefresh=MakeStyledDropdown(
        QuestPage,"Target Player",playerTargetOptions,function(label)
            local chosen=playerLabelMap[label]
            selectedTargetPlayer=(chosen and chosen.Parent==Players) and chosen or nil
        end)
    local function refreshPlayerTargets(leaving)
        if typeof(leaving)~="Instance" or not leaving:IsA("Player") then leaving=nil end
        local previous=selectedTargetPlayer
        if previous and (previous==leaving or previous.Parent~=Players) then
            previous=nil
            selectedTargetPlayer=nil
        end
        playerTargetOptions=currentPlayerTargets(leaving)
        if playerTargetDropdownRefresh then playerTargetDropdownRefresh(playerTargetOptions) end
        if previous and playerTargetDropdown then playerTargetDropdown.Text=playerLabel(previous) end
    end
    trackConnection(Players.PlayerAdded:Connect(function() refreshPlayerTargets(nil) end))
    trackConnection(Players.PlayerRemoving:Connect(refreshPlayerTargets))

    -- Toggle: ON starts the Stand-only lock (owner held 35 studs under the Stand like NPC Farm), OFF stops it.
    local PLAYER_TOGGLE="Player Target"
    local playerTargetSession=0
    MakeToggle(QuestPage,PLAYER_TOGGLE,false,function(v)
        if not v then
            playerTargetSession=playerTargetSession+1
            if _combatFarm then
                local running,mode=_combatFarm:IsRunning()
                if running and mode=="PlayerTarget" then _combatFarm:Stop() end
            end
            return
        end
        local function reject(message)
            UI:SetToggleValue(PLAYER_TOGGLE,false)
            if message then UI:ShowPopup(message,5) end
        end
        local targetPlayer=selectedTargetPlayer
        if not targetPlayer or targetPlayer.Parent~=Players then
            selectedTargetPlayer=nil
            return reject("Select an online player first.")
        end
        if not _combatFarm then return reject("CombatFarm unavailable.") end
        if not stopPrestigeForSwitch("Player Target") then return reject(nil) end
        if _standFarm and _standFarm:IsRunning() then
            _standFarm:Pause("another user-selected mode/settings change")
        end
        if _community and _community.IsPiloting and _community:IsPiloting() then
            _community:StopPilot()
        end
        local running=_combatFarm:IsRunning()
        if running then _combatFarm:Stop() end
        if _config then
            _config:SetMany({
                QuestFarmEnabled=false,NPCFarmEnabled=false,
                EventItemsFarmEnabled=false,AutoPrestige=false
            })
        end
        getgenv().AutoPrestigeEnabled=false
        UI:SetToggleValue("Quest Farm",false)
        UI:SetToggleValue("NPC Farm",false)
        UI:SetToggleValue("Events Items Farm",false)
        UI:SetToggleValue("Auto Prestige",false)
        playerTargetSession=playerTargetSession+1
        local session=playerTargetSession
        local function beginPlayerTarget()
            if session~=playerTargetSession then return end -- toggled OFF while waiting
            local ok,reason=_combatFarm:StartPlayerTarget(targetPlayer,function(endReason)
                if session~=playerTargetSession then return end
                UI:SetToggleValue(PLAYER_TOGGLE,false)
                if endReason~="Cancelled manually" then
                    UI:ShowPopup("Player Target ended: "..tostring(endReason),6)
                end
            end)
            if not ok then
                reject(tostring(reason))
            else
                UI:ShowPopup("Player Target ON: "..targetPlayer.Name,4)
            end
        end
        if _combatFarm:IsBusy() then
            UI:ShowPopup("Waiting for the previous combat worker to stop...",4)
            task.spawn(function()
                local deadline=tick()+4
                while _combatFarm and _combatFarm:IsBusy() and tick()<deadline do
                    task.wait(0.05)
                end
                if session~=playerTargetSession then return end
                if not _combatFarm or _combatFarm:IsBusy() then
                    return reject("Previous combat worker is still stopping. Try again.")
                end
                beginPlayerTarget()
            end)
        else
            beginPlayerTarget()
        end
    end)

    MakeSection(QuestPage, "AUTO SKILLS")
    local skillsLabel = UI:AddLabel(QuestPage, "Skills: None")
    
    local function updateSkillsLabel()
        local skills = _config:Get("AutoSkills") or {}
        local text = #skills > 0 and "Skills: " .. table.concat(skills, ", ") or "Skills: None"
        skillsLabel.Text = text
    end
    updateSkillsLabel()
    
    MakeToggle(QuestPage, "Add Skill (press a key)", false, function(v)
        if activeSkillCapture then
            activeSkillCapture:Disconnect()
            activeSkillCapture = nil
        end
        if not v then return end

        activeSkillCapture = UserInputService.InputBegan:Connect(function(input, gp)
            if gp then return end
            local key = input.KeyCode.Name
            if key and key ~= "Unknown" then
                local current = _config:Get("AutoSkills") or {}
                if not table.find(current, key) then
                    table.insert(current, key)
                    _config:Set("AutoSkills", current)
                    updateSkillsLabel()
                end
                if activeSkillCapture then
                    activeSkillCapture:Disconnect()
                    activeSkillCapture = nil
                end
                UI:SetToggleValue("Add Skill (press a key)", false)
            end
        end)
    end)
    
    MakeToggle(QuestPage, "Clear Skills", false, function(v)
        if v then
            _config:Set("AutoSkills", {})
            updateSkillsLabel()
            UI:SetToggleValue("Clear Skills", false)
        end
    end)
    

    -- Separate item collection mode, reusing Farm.lua and original pickup guards.
    MakeSection(EventsPage, "EVENT ITEMS FARM")
    MakeToggle(EventsPage, "Events Items Farm",
        _config and _config:Get("EventItemsFarmEnabled") == true, function(on)
        if not _config then return end
        if on then
            local blocked = _config:Get("AutoPrestige") or _config:Get("StandFarmEnabled")
                or _config:Get("QuestFarmEnabled") or _config:Get("NPCFarmEnabled")
            if _prestigeRuntime and _prestigeRuntime:IsBusy() then blocked = true end
            if _standFarm and _standFarm:IsRunning() then blocked = true end
            if _combatFarm then
                local combatRunning = _combatFarm:IsRunning()
                if combatRunning then blocked = true end
            end
            if _community and _community.IsPiloting and _community:IsPiloting() then
                blocked = true
            end
            if _farm and _farm.CanEnableEvent and not _farm:CanEnableEvent() then blocked = true end
            if blocked then
                UI:SetToggleValue("Events Items Farm",false)
                UI:ShowPopup("Stop Prestige, Stand, Quest or NPC Farm before enabling Event Farm.",6)
                return
            end
            _config:SetMany({FarmEnabled=false, EventItemsFarmEnabled=true})
            UI:SetToggleValue("Enable Farm", false)
            runtimeLog("INFO", "[EventFarm] Candy-only mode enabled.")
            UI:ShowPopup("Event Farm ON: only Yellow, Blue, Green and Red Candy.",5)
        else
            _config:Set("EventItemsFarmEnabled",false)
            runtimeLog("INFO", "[EventFarm] Disabled; normal farm remains OFF.")
        end
    end)
    -- Read-only reward wishlist based on 39 captured dialogue states from Jack.
    -- User can choose target; no purchase/candy action until server behavior is proven.
    MakeSection(EventsPage, "HALLOWEEN REWARDS - BETA")
    local rewards={
        ["2026 Halloween Event Items"]={
            {"Boxing Blobs (Boxing Gloves Skin)",60},
            {"Spectral Marrow (Pluck Skin)",70},
            {"Jack-o-Ball (Steel Ball Skin)",45},
            {"Sanguine Veil (Umbrella Skin)",75}
        },
        ["2022 Halloween Event Items"]={
            {"Eye of The Saint's Corpse (Steel Ball Skin)",45},
            {"Bone Gloves (Boxing Gloves Skin)",60},
            {"Cursed Scythe (Pluck Skin)",70}
        },
        ["2021 Halloween Event Items"]={
            {"Stop Sign",45},{"Boxing Claws (Boxing Gloves Skin)",60},
            {"Scythe (Pluck Skin)",70},{"Random Halloween Cosmetic",25}
        },
        ["Normal Items"]={
            {"Mysterious Arrow",2},{"Rokakaka",3},
            {"Rib Cage of The Saint's Corpse",5},{"DIO's Diary",10},
            {"Green Baby",15},{"Lucky Arrow",100}
        },
    }
    local categoryNames={
        "2026 Halloween Event Items", "2022 Halloween Event Items",
        "2021 Halloween Event Items", "Normal Items"
    }
    local currentCategory=_config:Get("HalloweenRewardCategory")
    if not rewards[currentCategory] then currentCategory=categoryNames[1] end
    local function labelsFor(category)
        local options={"Choose reward..."}
        for _,record in ipairs(rewards[category] or {}) do
            options[#options+1]=record[1].." - "..tostring(record[2]).." points"
        end
        return options
    end
    local refreshRewards=nil
    local categoryBtn=MakeStyledDropdown(EventsPage,"Category",categoryNames,function(category)
        currentCategory=category
        _config:SetMany({HalloweenRewardCategory=category,HalloweenRewardTarget="",HalloweenAutoBuy=false})
        UI:SetToggleValue("Auto Buy Selected Reward (once)",false)
        if refreshRewards then refreshRewards(labelsFor(category)) end
        UI:ShowPopup("Category saved. Re-arm Auto Buy after choosing the reward.",5)
    end)
    categoryBtn.Text=currentCategory
    local choices=labelsFor(currentCategory)
    local rewardBtn
    rewardBtn,refreshRewards=MakeStyledDropdown(EventsPage,"Reward",choices,function(selection)
        _config:SetMany({HalloweenRewardTarget=selection=="Choose reward..." and "" or selection,
            HalloweenAutoBuy=false})
        UI:SetToggleValue("Auto Buy Selected Reward (once)",false)
        UI:ShowPopup("Reward updated. Arm Auto Buy again to authorize one purchase.",5)
    end)
    local savedReward=_config:Get("HalloweenRewardTarget")
    if table.find(choices,savedReward) then rewardBtn.Text=savedReward end
    -- Jack automatic exchange uses safe checkpoints in normal Farm, Event Farm or idle.
    -- Saved reward is not permission to spend. Buy permission is per-runtime.
    MakeSection(EventsPage, "JACK EXCHANGE - OPT IN BETA")
    MakeToggle(EventsPage,"Invisible Jack Dialogue (BETA)",
        _config and _config:Get("HalloweenFastDialogue")==true,function(v)
            if _config then _config:Set("HalloweenFastDialogue",v==true) end
            runtimeLog("INFO","[Halloween] Hidden Jack dialogue "..(v and "ON" or "OFF"))
        end)
    MakeToggle(EventsPage, "Auto Turn-In Candy",
        _config and _config:Get("HalloweenAutoTurnIn")==true, function(on)
            if _config then _config:Set("HalloweenAutoTurnIn",on==true) end
            runtimeLog("INFO", "[Halloween] Auto Turn-In "..(on and "ON" or "OFF"))
            local cap=_halloween and type(_halloween.GetCandyCap)=="function" and _halloween:GetCandyCap()
            local limitText=cap and ("%d candy per color (%d total)"):format(cap,cap*4) or "the verified gamepass-adjusted candy capacity"
            UI:ShowPopup(on and ("Auto Turn-In armed: remote-only delivery at "..limitText..". Points reset when leaving the server. Runs at a safe checkpoint.")
                or "Auto Turn-In disabled.",7)
        end)
    MakeToggle(EventsPage, "Auto Buy Selected Reward (once)",
        false, function(on)
            if not _config or not _halloween then return end
            if on then
                if (_config:Get("HalloweenRewardTarget") or "")=="" then
                    UI:SetToggleValue("Auto Buy Selected Reward (once)",false)
                    UI:ShowPopup("Select a reward first. No points spent.",5)
                    return
                end
                local ready,why=_halloween:AutoBuyReadiness()
                UI:ShowPopup(ready and
                    "Auto Buy armed for this session: one purchase at the next safe checkpoint." or
                    ("Auto Buy armed but pending: "..tostring(why)..". No points spent."),7)
            end
            _config:Set("HalloweenAutoBuy",on==true)
            runtimeLog("INFO","[Halloween] Independent Auto Buy (one attempt) "..(on and "ON" or "OFF"))
        end)
    local function eventAction(text,handler)
        local b=Instance.new("TextButton")
        b.Name="HalloweenAction"
        b.Size=UDim2.new(1,-4,0,34)
        b.Text=text
        b.TextSize=12
        b.Font=Enum.Font.GothamBold
        b.Parent=EventsPage
        styleActionButton(b,false)
        local running=false
        trackConnection(b.MouseButton1Click:Connect(function()
            if running then return end
            running=true
            b.Text="WORKING..."
            task.spawn(function()
                local ok,success,message=pcall(handler)
                local report=ok and tostring(message) or "Unexpected Halloween error; inspect Console."
                runtimeLog(ok and success and "INFO" or "WARN", "[Halloween] "..report)
                UI:ShowPopup(report,6)
                if b.Parent then b.Text=text end
                running=false
            end)
        end))
    end
    eventAction("GO TO HALLOWEEN JACK",function()
        if not _community then return false,"Jack teleport unavailable" end
        return _community:TeleportToLandmark("jack")
    end)
    eventAction("TURN IN CANDY NOW (ONCE)",function()
        if not _halloween then return false,"Exchange module unavailable" end
        return _halloween:TurnInCandy("manual")
    end)
    eventAction("BUY SELECTED REWARD NOW (ONCE)",function()
        if not _halloween then return false,"Exchange module unavailable" end
        return _halloween:BuySelectedReward("manual")
    end)

    -- Community features are separate opt-in tools; do not modify core workers.
    -- Reflow all affected pages after inserting buttons/sections.
    if _community then
        -- Reuse the native Silver toggle visual and registry. A stopped Pilot
        -- resets this switch through UI:SetToggleValue without re-firing callbacks.
        UI._buildCommunityPilotToggle = function(page, label, callback)
            MakeToggle(page, label, false, callback)
        end
        _community:Build(StandPage, QuestPage, EventsPage, SettingsPage,
            UI, MakeSection, styleActionButton, trackConnection)
        _community:BuildTeleports(TeleportPage, UI, MakeSection,
            styleActionButton, trackConnection, MakeStyledDropdown)
    end
    AutoCanvas(StandPage)
    AutoCanvas(QuestPage)
    AutoCanvas(TeleportPage)
    AutoCanvas(EventsPage)
    AutoCanvas(SettingsPage)

    -- =====================
    -- WEBHOOK PAGE
    -- =====================
    MakeSection(WebhookPage, "DISCORD WEBHOOK")
    local whHolder = Instance.new("Frame")
    whHolder.Size             = UDim2.new(1,-4,0,42)
    whHolder.BackgroundColor3 = THEME.PANEL
    whHolder.BorderSizePixel  = 0
    whHolder.Parent           = WebhookPage
    Instance.new("UICorner", whHolder).CornerRadius = UDim.new(0,7)
    local whStroke = Instance.new("UIStroke", whHolder)
    whStroke.Color = THEME.GOLD_EDGE
    local whBox = Instance.new("TextBox")
    whBox.Size               = UDim2.new(1,-12,1,0)
    whBox.Position           = UDim2.new(0,8,0,0)
    whBox.BackgroundColor3   = THEME.PANEL3
    whBox.BackgroundTransparency = 0
    whBox.Text               = (_config and _config:Get("WebhookURL")) or ""
    whBox.PlaceholderText    = "https://discord.com/api/webhooks/..."
    whBox.TextColor3         = THEME.WHITE
    whBox.PlaceholderColor3  = THEME.MUTED
    whBox.TextSize           = 14
    whBox.Font               = Enum.Font.Gotham
    whBox.TextXAlignment     = Enum.TextXAlignment.Left
    whBox.ClearTextOnFocus   = false
    whBox.Parent             = whHolder
    whBox.Focused:Connect(function()
        TweenService:Create(whStroke, TweenInfo.new(0.1), {Color=THEME.GOLD_BRIGHT}):Play()
        whBox.BackgroundColor3 = THEME.PANEL3
    end)
    whBox.FocusLost:Connect(function()
        if _config then _config:Set("WebhookURL", whBox.Text) end
        TweenService:Create(whStroke, TweenInfo.new(0.1), {Color=THEME.GOLD_EDGE}):Play()
        whBox.BackgroundColor3 = THEME.PANEL3
    end)

    local resetBtn = Instance.new("TextButton")
    resetBtn.Size = UDim2.new(1,-4,0,36)
    resetBtn.Position = UDim2.new(0,0,0,50)
    resetBtn.BackgroundColor3 = THEME.GOLD_DARK
    resetBtn.BorderSizePixel = 0
    resetBtn.Text = "RESET WEBHOOK FLAGS"
    resetBtn.TextColor3 = THEME.WHITE
    resetBtn.TextScaled = false
    resetBtn.TextSize = 12
    resetBtn.Font = Enum.Font.GothamBold
    resetBtn.Parent = WebhookPage
    Instance.new("UICorner", resetBtn).CornerRadius = UDim.new(0,7)
    styleActionButton(resetBtn, true)
    resetBtn.MouseButton1Click:Connect(function()
        if _config then
            _config:Set("Phase1Notified", false)
            _config:Set("Phase3Notified", false)
            print("[UI] Webhook flags reset.")
            runtimeLog("INFO", "Webhook notification flags reset.")
            if _webhook then
                _webhook:Send("🔄 **Webhook flags reset**\nPlayer: `" .. Player.Name .. "`\nPhase1 and Phase3 notifications will be re‑sent on next completion.")
            end
        end
    end)
    resetBtn.MouseEnter:Connect(function()
        TweenService:Create(resetBtn, TweenInfo.new(0.15), {BackgroundColor3=THEME.GOLD_BRIGHT}):Play()
    end)
    resetBtn.MouseLeave:Connect(function()
        TweenService:Create(resetBtn, TweenInfo.new(0.15), {BackgroundColor3=THEME.GOLD}):Play()
    end)

    AutoCanvas(WebhookPage)

    -- =====================
    -- RUNTIME CONSOLE PAGE
    -- =====================
    MakeSection(ConsolePage, "RUNTIME CONSOLE")

    -- The screen shows a short window of KEY events. Everything else stays stored and is always
    -- included in COPY FULL REPORT, which ignores every visual filter.
    local CONSOLE_VISIBLE_ENTRIES = 300

    local consoleStatus = Instance.new("TextLabel")
    consoleStatus.Size = UDim2.new(1,-4,0,26)
    consoleStatus.BackgroundColor3 = THEME.PANEL
    consoleStatus.BorderSizePixel = 0
    consoleStatus.TextColor3 = THEME.MUTED
    consoleStatus.TextSize = 10
    consoleStatus.Font = Enum.Font.Gotham
    consoleStatus.TextXAlignment = Enum.TextXAlignment.Left
    consoleStatus.Text = " Runtime log unavailable"
    consoleStatus.Parent = ConsolePage
    Instance.new("UICorner", consoleStatus).CornerRadius = UDim.new(0,6)

    local consoleViewBar = Instance.new("Frame")
    consoleViewBar.Size = UDim2.new(1,-4,0,26)
    consoleViewBar.BackgroundTransparency = 1
    consoleViewBar.Parent = ConsolePage

    local activeConsoleView = "KEY"
    local consoleViewButtons = {}
    local consoleViewDefs = {
        {key="KEY", label="KEY EVENTS"},
        {key="ALL", label="ALL EVENTS"},
    }
    local function updateConsoleViewVisuals()
        for key, button in pairs(consoleViewButtons) do
            local selected = key == activeConsoleView
            button.BackgroundColor3 = selected and THEME.GOLD_DARK or THEME.PANEL3
            button.TextColor3 = selected and THEME.WHITE or THEME.MUTED
            local stroke = button:FindFirstChildOfClass("UIStroke")
            if stroke then
                stroke.Color = selected and THEME.GOLD_BRIGHT or THEME.GOLD_EDGE
                stroke.Transparency = selected and 0.05 or 0.55
            end
        end
    end
    for index, definition in ipairs(consoleViewDefs) do
        local button = Instance.new("TextButton")
        button.Size = UDim2.new(0.5,-3,1,0)
        button.Position = UDim2.new((index - 1) * 0.5,0,0,0)
        button.BackgroundColor3 = THEME.PANEL3
        button.BorderSizePixel = 0
        button.Text = definition.label
        button.TextColor3 = THEME.MUTED
        button.TextSize = 10
        button.Font = Enum.Font.GothamBold
        button.AutoButtonColor = false
        button.Parent = consoleViewBar
        Instance.new("UICorner", button).CornerRadius = UDim.new(0,6)
        local stroke = Instance.new("UIStroke", button)
        stroke.Color = THEME.GOLD_EDGE
        stroke.Transparency = 0.55
        consoleViewButtons[definition.key] = button
        button.MouseButton1Click:Connect(function()
            activeConsoleView = definition.key
            updateConsoleViewVisuals()
            if refreshConsole then refreshConsole() end
        end)
    end
    updateConsoleViewVisuals()

    local consoleHolder = Instance.new("Frame")
    consoleHolder.Size = UDim2.new(1,-4,0,190)
    consoleHolder.BackgroundColor3 = THEME.BG2
    consoleHolder.BorderSizePixel = 0
    consoleHolder.Parent = ConsolePage
    Instance.new("UICorner", consoleHolder).CornerRadius = UDim.new(0,7)
    local consoleStroke = Instance.new("UIStroke", consoleHolder)
    consoleStroke.Color = THEME.GOLD_EDGE

    local logScroll = Instance.new("ScrollingFrame")
    logScroll.Size = UDim2.new(1,-8,1,-8)
    logScroll.Position = UDim2.new(0,4,0,4)
    logScroll.BackgroundTransparency = 1
    logScroll.BorderSizePixel = 0
    logScroll.ScrollBarThickness = 4
    logScroll.ScrollBarImageColor3 = THEME.GOLD
    logScroll.CanvasSize = UDim2.new(0,0,0,0)
    logScroll.Parent = consoleHolder

    local logLabel = Instance.new("TextLabel")
    logLabel.Size = UDim2.new(1,-8,0,20)
    logLabel.Position = UDim2.new(0,4,0,0)
    logLabel.BackgroundTransparency = 1
    logLabel.TextColor3 = THEME.WHITE
    logLabel.TextSize = 11
    logLabel.Font = Enum.Font.Code
    logLabel.TextXAlignment = Enum.TextXAlignment.Left
    logLabel.TextYAlignment = Enum.TextYAlignment.Top
    logLabel.TextWrapped = true
    logLabel.Text = "No runtime entries yet."
    logLabel.Parent = logScroll

    local consoleButtons = Instance.new("Frame")
    consoleButtons.Size = UDim2.new(1,-4,0,30)
    consoleButtons.BackgroundTransparency = 1
    consoleButtons.Parent = ConsolePage

    local function makeConsoleButton(parent, text, xScale, widthScale, accent)
        local button = Instance.new("TextButton")
        button.Size = UDim2.new(widthScale,-3,1,0)
        button.Position = UDim2.new(xScale,0,0,0)
        button.BackgroundColor3 = accent and THEME.GOLD_DARK or THEME.PANEL3
        button.BorderSizePixel = 0
        button.Text = text
        button.TextColor3 = THEME.WHITE
        button.TextSize = 10
        button.Font = Enum.Font.GothamBold
        button.AutoButtonColor = false
        button.Parent = parent
        Instance.new("UICorner", button).CornerRadius = UDim.new(0,7)
        styleActionButton(button, accent)
        return button
    end

    local copyFullBtn = makeConsoleButton(consoleButtons, "COPY FULL REPORT", 0.00, 0.50, true)
    local followLogBtn = makeConsoleButton(consoleButtons, "Follow: ON", 0.50, 0.25, false)
    local clearLogBtn = makeConsoleButton(consoleButtons, "CLEAR", 0.75, 0.25, false)

    local followConsole = not _config or _config:Get("ConsoleFollow") ~= false
    followLogBtn.Text = followConsole and "Follow: ON" or "Follow: OFF"

    local function executorName()
        local name = "Unknown"
        pcall(function()
            if type(identifyexecutor) == "function" then
                local a, b = identifyexecutor()
                name = b ~= nil and (tostring(a) .. " " .. tostring(b)) or tostring(a)
            end
        end)
        return name
    end

    local function formatConsoleEntry(entry, showRepeat)
        if _runtimeLog and type(_runtimeLog.FormatEntry) == "function" then
            local ok, line = pcall(function()
                return _runtimeLog:FormatEntry(entry, {showRepeat = showRepeat, noTrace = true})
            end)
            if ok and type(line) == "string" then return line end
        end
        return ("[%s] [%s] [%s] %s"):format(
            tostring(entry.Time or "?"), tostring(entry.Level or "INFO"),
            tostring(entry.Module or "General"), tostring(entry.Message or ""))
    end

    local function consoleEntries(view)
        if not _runtimeLog then return {} end
        if type(_runtimeLog.GetEntryRefs) == "function" then
            local ok, result = pcall(function() return _runtimeLog:GetEntryRefs(view, CONSOLE_VISIBLE_ENTRIES) end)
            if ok and type(result) == "table" then return result end
        end
        -- Older Main.lua without the two-ring log: fall back to the legacy copy API.
        local ok, result = pcall(function() return _runtimeLog:GetEntries() end)
        if ok and type(result) == "table" then
            local start = math.max(1, #result - CONSOLE_VISIBLE_ENTRIES + 1)
            local trimmed = {}
            for index = start, #result do trimmed[#trimmed + 1] = result[index] end
            return trimmed
        end
        return {}
    end

    local function renderConsoleText(view)
        local entries = consoleEntries(view)
        local lines = {
            view == "KEY" and "KEY EVENTS - routine chatter is hidden here but kept in COPY FULL REPORT"
                or "ALL EVENTS - newest " .. tostring(CONSOLE_VISIBLE_ENTRIES) .. " (full history is in COPY FULL REPORT)",
            "----------------------------------------",
        }
        for _, entry in ipairs(entries) do
            lines[#lines + 1] = formatConsoleEntry(entry, view == "KEY")
        end
        if #entries == 0 then
            lines[#lines + 1] = view == "KEY" and "No key events yet." or "No runtime entries yet."
        end
        return table.concat(lines, "\n"), #entries
    end

    local consoleCachedText = "No runtime entries yet."
    local consoleRenderRevision = 0
    refreshConsole = function()
        if not _runtimeLog then
            consoleStatus.Text = " Runtime log unavailable"
            logLabel.Text = "RuntimeLog was not provided by Main.lua."
            consoleCachedText = logLabel.Text
            return
        end

        local stats = _runtimeLog:GetStats()
        local lastIssue = _runtimeLog:GetLastError()
        local text, shown = renderConsoleText(activeConsoleView)
        consoleCachedText = text
        consoleStatus.Text = (" KEY %d   WARN %d   ERROR %d   HIDDEN %d   STORED %d"):format(
            tonumber(stats.Key) or tonumber(stats.Total) or 0,
            tonumber(stats.WARN) or 0,
            tonumber(stats.ERROR) or 0,
            tonumber(stats.Routine) or 0,
            tonumber(stats.Stored) or tonumber(stats.Total) or 0
        )
        if lastIssue then
            consoleStatus.Text = consoleStatus.Text .. "   LAST: " .. tostring(lastIssue.Module)
        end

        logLabel.Text = text
        consoleRenderRevision = consoleRenderRevision + 1
        local revision = consoleRenderRevision
        task.defer(function()
            if revision ~= consoleRenderRevision or not logScroll.Parent then return end
            local width = math.max(120, logScroll.AbsoluteSize.X - 12)
            local ok, bounds = pcall(function()
                return TextService:GetTextSize(text, 11, Enum.Font.Code, Vector2.new(width, 100000))
            end)
            local height = ok and math.max(20, bounds.Y + 10) or math.max(20, (#text / 45) * 14)
            local retainedY = logScroll.CanvasPosition.Y
            logLabel.Size = UDim2.new(1,-8,0,height)
            logScroll.CanvasSize = UDim2.new(0,0,0,height + 6)
            local maxY = math.max(0, height + 6 - logScroll.AbsoluteSize.Y)
            logScroll.CanvasPosition = Vector2.new(0, followConsole and maxY or math.clamp(retainedY, 0, maxY))
        end)
    end

    local function buildSaleRuntimeLog()
        if not _runtimeLog or type(_runtimeLog.GetEntries) ~= "function" then
            return "Auto Sell diagnostics unavailable"
        end
        local lines = {}
        local count, completed = 0, 0
        local ok, entries = pcall(function() return _runtimeLog:GetEntries() end)
        if ok and type(entries) == "table" then
            for _, entry in ipairs(entries) do
                local message = tostring(entry.Message or "")
                local moduleName = tostring(entry.Module or "")
                local isSellPerf = message:find("[SellPerf]", 1, true) ~= nil
                local isInventory = moduleName == "Inventory"
                    and (message:find("Sell", 1, true) ~= nil
                        or message:find("Sold", 1, true) ~= nil
                        or message:find("Merchant", 1, true) ~= nil)
                if isSellPerf or isInventory then
                    local occurrences = math.max(1, tonumber(entry.Repeat) or 1)
                    count = count + occurrences
                    if isSellPerf and message:find("END id=", 1, true) then
                        completed = completed + occurrences
                    end
                    local repeatText = occurrences > 1 and (" (x" .. tostring(occurrences) .. " retained occurrences)") or ""
                    lines[#lines + 1] = ("[%s] [%s] [%s] %s%s"):format(
                        tostring(entry.Time or "?"), tostring(entry.Level or "INFO"), moduleName, message, repeatText)
                end
            end
        end
        if count == 0 then
            lines[#lines + 1] = "No Auto Sell events recorded in this runtime."
        elseif completed == 0 then
            lines[#lines + 1] = "Sale has not finished yet: no [SellPerf] END recorded."
        end
        if completed == 0 and type(readfile) == "function" then
            local savedOk, saved = pcall(readfile, "WhiteHubLastSellReport.txt")
            if savedOk and type(saved) == "string"
                and saved:find("WHITE HUB V5 - LAST COMPLETED AUTO SELL", 1, true) == 1
                and #saved <= 50000 then
                lines[#lines + 1] = ""
                lines[#lines + 1] = "LAST COMPLETED SALE (SAVED ON DEVICE / MAY BE FROM PREVIOUS SERVER)"
                lines[#lines + 1] = saved
            end
        end
        return table.concat(lines, "\n")
    end

    -- WHITE SPY report. Only what RemoteAudit actually recorded or discovered is listed.
    local function ensureSpyMap(force)
        if not _remoteAudit then return nil end
        local stats = _remoteAudit._lastScanStats
        -- The initial UI refresh must stay cheap. Scans happen only on explicit
        -- COPY REPORT or when the user turns Capture ON.
        if force then
            local ok, result = pcall(function() return _remoteAudit:Scan() end)
            if ok and type(result) == "table" then stats = result end
        end
        return stats or {Events=0,Functions=0,Total=0,Scanned=0}
    end

    local function buildSpyReportText(forceScan, maxRecords)
        if not _remoteAudit then
            return "WHITE SPY module unavailable (RemoteAudit was not provided by CoreServices)."
        end
        local stats = ensureSpyMap(forceScan) or {Events = 0, Functions = 0, Total = 0, Scanned = 0}
        local events, functions = {}, {}
        local catalog = type(_remoteAudit._catalog) == "table" and _remoteAudit._catalog or {}
        for _, entry in pairs(catalog) do
            if entry.Class == "RemoteFunction" then
                functions[#functions + 1] = tostring(entry.Path)
            else
                events[#events + 1] = tostring(entry.Path)
            end
        end
        table.sort(events)
        table.sort(functions)

        local lines = {
            "WHITE SPY REPORT",
            "----------------------------------------",
            "Build: " .. tostring(_remoteAudit.Build),
            "Capture: " .. (_remoteAudit._enabled == true and "ON" or "OFF"),
            "SCOPE: observes calls made by WHITE HUB modules, NPC proximity prompts, quest/dialogue UI",
            "changes and matching inbound RemoteEvents. It is NOT a global hook: calls made only by the",
            "game's own LocalScripts are not captured, so a missing call here does not prove it never happened.",
            "LOCAL_CALL_OK only means FireServer returned locally; it is not server acceptance.",
            ("Map: %d RemoteEvents | %d RemoteFunctions | scanned %d objects"):format(
                #events, #functions, tonumber(stats.Scanned) or 0),
            "",
            "REMOTE EVENTS (" .. tostring(#events) .. ")",
        }
        for _, path in ipairs(events) do lines[#lines + 1] = "  " .. path end
        if #events == 0 then lines[#lines + 1] = "  none discovered yet" end
        lines[#lines + 1] = ""
        lines[#lines + 1] = "REMOTE FUNCTIONS (" .. tostring(#functions) .. ")"
        for _, path in ipairs(functions) do lines[#lines + 1] = "  " .. path end
        if #functions == 0 then lines[#lines + 1] = "  none discovered yet" end

        local records = type(_remoteAudit.GetRecords) == "function" and _remoteAudit:GetRecords(maxRecords or 1000) or {}
        local limit = tonumber(_remoteAudit._maxRecords) or 0
        lines[#lines + 1] = ""
        lines[#lines + 1] = ("OBSERVED ACTIVITY (%d record(s) retained, oldest first; RemoteAudit keeps at most %d, "
            .. "older ones were evicted and may still appear in the runtime log as [WHITE SPY] lines)"):format(#records, limit)
        for _, record in ipairs(records) do
            local repeatText = (tonumber(record.Count) or 1) > 1 and (" x" .. tostring(record.Count)) or ""
            lines[#lines + 1] = ("[%s] [%s] [%s] [%s] %s%s"):format(
                tostring(record.Time or "?"), tostring(record.Kind or "?"), tostring(record.Module or "?"),
                tostring(record.Status or "?"), tostring(record.Detail or record.Remote or ""), repeatText)
            if record.Method then lines[#lines + 1] = "    METHOD: " .. tostring(record.Method) end
            if record.Remote then lines[#lines + 1] = "    REMOTE: " .. tostring(record.Remote) end
            if record.Args and record.Args ~= "-" then lines[#lines + 1] = "    ARGS: " .. tostring(record.Args) end
            if record.Return then lines[#lines + 1] = "    RETURN: " .. tostring(record.Return) end
            if record.Error then lines[#lines + 1] = "    ERROR: " .. tostring(record.Error) end
        end
        if #records == 0 then
            lines[#lines + 1] = "  No activity captured yet. Keep capture ON and trigger a WHITE HUB dialogue, quest or NPC prompt."
        end
        return table.concat(lines, "\n")
    end

    local function readPlayerStat(name)
        local value = "n/a"
        pcall(function()
            local stats = Player:FindFirstChild("PlayerStats")
            local object = stats and stats:FindFirstChild(name)
            if object and object.Value ~= nil then value = tostring(object.Value) end
        end)
        return value
    end

    local function isWhiteSpyLogEntry(entry)
        local moduleName=tostring(entry and entry.Module or ""):lower()
        local message=tostring(entry and entry.Message or ""):lower()
        if moduleName=="remoteaudit" or moduleName:find("remoteaudit",1,true) then return true end
        if message:find("[white spy]",1,true) or message:find("[remoteaudit]",1,true) then return true end
        for _,category in ipairs(entry and entry.Categories or {}) do
            if tostring(category):upper()=="WHITE SPY" then return true end
        end
        return false
    end

    local function buildConsoleReport()
        local parts={}
        local function add(value) parts[#parts+1]=tostring(value or "") end
        local function probe(label,fn)
            local ok,value=pcall(fn)
            add(label..": "..(ok and tostring(value) or ("unavailable ("..tostring(value)..")")))
        end
        local generated="?"
        pcall(function() generated=os.date("%Y-%m-%d %H:%M:%S") end)

        add("WHITE HUB V5 - CONSOLE REPORT")
        add(string.rep("=",36))
        add("Generated: "..generated)
        add("UI build: "..tostring(UI_BUILD))
        add("Runtime ID: "..tostring(_runtimeLog and _runtimeLog.RuntimeId or "unknown"))
        add("PlaceId: "..tostring(game.PlaceId))
        add("JobId: "..tostring(game.JobId))
        add("Player: "..tostring(Player and Player.Name or "unknown"))
        add("Executor: "..executorName())
        add("")
        add("PLAYER STATE")
        for _,name in ipairs({"Level","Prestige","Stand","Spec"}) do
            add(name..": "..readPlayerStat(name))
        end

        add("")
        add("FEATURE STATE")
        if _farm and type(_farm.IsRunning)=="function" then
            probe("Item Farm",function() return _farm:IsRunning() end)
        end
        if _combatFarm and type(_combatFarm.IsRunning)=="function" then
            probe("Combat Farm",function() return _combatFarm:IsRunning() end)
        end
        if _standFarm and type(_standFarm.IsRunning)=="function" then
            probe("Stand Farm",function() return _standFarm:IsRunning() end)
        end
        if _prestigeRuntime and type(_prestigeRuntime.GetStatus)=="function" then
            probe("Auto Prestige",function()
                local status=_prestigeRuntime:GetStatus()
                return ("running=%s busy=%s reason=%s pending=%s"):format(
                    tostring(status.running),tostring(status.busy),
                    tostring(status.reason),tostring(status.pending))
            end)
        end

        add("")
        add("LOG SUMMARY")
        local logLines={}
        if _runtimeLog then
            local stats=_runtimeLog:GetStats()
            add(("Written=%d | Retained=%d | INFO=%d | WARN=%d | ERROR=%d | Lost=%d"):format(
                tonumber(stats.Written) or tonumber(stats.Total) or 0,
                tonumber(stats.Total) or 0,tonumber(stats.INFO) or 0,
                tonumber(stats.WARN) or 0,tonumber(stats.ERROR) or 0,
                tonumber(stats.Lost) or 0))

            local entries={}
            if type(_runtimeLog.GetEntryRefs)=="function" then
                local ok,result=pcall(function() return _runtimeLog:GetEntryRefs("KEY",160) end)
                if ok and type(result)=="table" then entries=result end
            end
            if #entries==0 and type(_runtimeLog.GetEntries)=="function" then
                local ok,result=pcall(function() return _runtimeLog:GetEntries() end)
                if ok and type(result)=="table" then
                    local first=math.max(1,#result-159)
                    for index=first,#result do entries[#entries+1]=result[index] end
                end
            end

            for _,entry in ipairs(entries) do
                if not isWhiteSpyLogEntry(entry) then
                    local formatted,line=pcall(function()
                        if type(_runtimeLog.FormatEntry)=="function" then
                            return _runtimeLog:FormatEntry(entry,{showRepeat=true,noTrace=true})
                        end
                        return ("[%s] [%s] [%s] %s"):format(
                            tostring(entry.Time or "?"),tostring(entry.Level or "INFO"),
                            tostring(entry.Module or "General"),tostring(entry.Message or ""))
                    end)
                    if formatted and type(line)=="string" and line~="" then
                        if #line>1100 then line=line:sub(1,1100).." ...[line shortened]" end
                        logLines[#logLines+1]=line
                    end
                end
            end
        else
            add("RuntimeLog unavailable.")
        end

        add("")
        add("RECENT KEY EVENTS (WHITE SPY / RemoteAudit excluded)")
        local MAX_REPORT_CHARS=18000
        local prefix=table.concat(parts,"\n")
        local budget=math.max(500,MAX_REPORT_CHARS-#prefix-180)
        local totalChars=0
        for _,line in ipairs(logLines) do totalChars=totalChars+#line+1 end
        local omitted=0
        while totalChars>budget and #logLines>1 do
            totalChars=totalChars-#logLines[1]-1
            table.remove(logLines,1)
            omitted=omitted+1
        end
        if #logLines==0 then
            add("No non-WHITE-SPY key events retained.")
        else
            if omitted>0 then
                add(("[Older events omitted to keep this report compact: %d]"):format(omitted))
            end
            for _,line in ipairs(logLines) do add(line) end
        end

        local report=table.concat(parts,"\n")
        if #report>MAX_REPORT_CHARS then
            local notice="\n[REPORT SHORTENED TO 18000 CHARACTERS]"
            report=report:sub(1,MAX_REPORT_CHARS-#notice)..notice
        end
        return report
    end

    local function copyGeneratedReport(button, idleText, builder, reportKind)
        local ok,report=pcall(builder)
        if not ok then
            runtimeLog("ERROR",tostring(reportKind or "Report").." generation failed: "..tostring(report))
            report="WHITE HUB V5 - "..string.upper(tostring(reportKind or "REPORT")).." FAILED\n"..tostring(report)
        end
        if copyToClipboard(report) then
            uiAudio:Play("copy")
            button.Text="COPIED!"
            runtimeLog("INFO",("%s report copied to clipboard (%d characters)."):format(tostring(reportKind or "Report"),#report))
        else
            uiAudio:Play("error")
            button.Text="NO CLIPBOARD"
            runtimeLog("WARN",tostring(reportKind or "Report").." clipboard API unavailable; report printed to the executor console.")
            print(report)
        end
        task.delay(2,function()
            if button and button.Parent then button.Text=idleText end
        end)
    end

    copyFullBtn:SetAttribute("WhiteHubManualAudio",true)
    copyFullBtn.MouseButton1Click:Connect(function()
        copyGeneratedReport(copyFullBtn, "COPY FULL REPORT", buildConsoleReport, "Console")
    end)
    followLogBtn.MouseButton1Click:Connect(function()
        followConsole = not followConsole
        followLogBtn.Text = followConsole and "Follow: ON" or "Follow: OFF"
        if _config then _config:Set("ConsoleFollow", followConsole) end
        if followConsole then refreshConsole() end
    end)
    clearLogBtn.MouseButton1Click:Connect(function()
        if not _runtimeLog then return end
        if activeConsoleView == "KEY" then
            if type(_runtimeLog.ClearKey) == "function" then
                _runtimeLog:ClearKey()
            else
                UI:ShowPopup("KEY-only clear is unavailable in this RuntimeLog build.", 4)
                return
            end
        else
            _runtimeLog:Clear()
        end
        refreshConsole()
    end)

    if _runtimeLog and type(_runtimeLog.Subscribe) == "function" then
        local consoleRefreshPending = false
        trackConnection(_runtimeLog:Subscribe(function()
            if not ConsolePage.Visible or consoleRefreshPending then return end
            consoleRefreshPending = true
            task.delay(0.25, function()
                consoleRefreshPending = false
                if ConsolePage.Visible and logLabel and logLabel.Parent then refreshConsole() end
            end)
        end))
    end

    refreshConsole()
    AutoCanvas(ConsolePage)


    -- =====================
    -- WHITE SPY PAGE
    -- =====================
    MakeSection(WhiteSpyPage, "WHITE SPY // SCOPED GAME FLOW")

    local spyDescription = Instance.new("TextLabel")
    spyDescription.Size = UDim2.new(1,-4,0,48)
    spyDescription.BackgroundColor3 = THEME.PANEL
    spyDescription.BorderSizePixel = 0
    spyDescription.TextColor3 = THEME.MUTED
    spyDescription.TextSize = 10
    spyDescription.Font = Enum.Font.Gotham
    spyDescription.TextWrapped = true
    spyDescription.TextXAlignment = Enum.TextXAlignment.Left
    spyDescription.TextYAlignment = Enum.TextYAlignment.Center
    spyDescription.Text = " Observes calls made by WHITE HUB modules, NPC prompts and quest/dialogue changes. Not a global hook: calls made only by the game's own scripts are not captured."
    spyDescription.Parent = WhiteSpyPage
    Instance.new("UICorner", spyDescription).CornerRadius = UDim.new(0,6)

    local spyStatus = Instance.new("TextLabel")
    spyStatus.Size = UDim2.new(1,-4,0,26)
    spyStatus.BackgroundColor3 = THEME.PANEL
    spyStatus.BorderSizePixel = 0
    spyStatus.TextColor3 = THEME.MUTED
    spyStatus.TextSize = 10
    spyStatus.Font = Enum.Font.Gotham
    spyStatus.TextXAlignment = Enum.TextXAlignment.Left
    spyStatus.Text = " WHITE SPY unavailable"
    spyStatus.Parent = WhiteSpyPage
    Instance.new("UICorner", spyStatus).CornerRadius = UDim.new(0,6)

    local spyHolder = Instance.new("Frame")
    spyHolder.Size = UDim2.new(1,-4,0,190)
    spyHolder.BackgroundColor3 = THEME.BG2
    spyHolder.BorderSizePixel = 0
    spyHolder.Parent = WhiteSpyPage
    Instance.new("UICorner", spyHolder).CornerRadius = UDim.new(0,7)
    local spyHolderStroke = Instance.new("UIStroke", spyHolder)
    spyHolderStroke.Color = THEME.GOLD_EDGE

    local spyScroll = Instance.new("ScrollingFrame")
    spyScroll.Size = UDim2.new(1,-8,1,-8)
    spyScroll.Position = UDim2.new(0,4,0,4)
    spyScroll.BackgroundTransparency = 1
    spyScroll.BorderSizePixel = 0
    spyScroll.ScrollBarThickness = 4
    spyScroll.ScrollBarImageColor3 = THEME.GOLD
    spyScroll.CanvasSize = UDim2.new(0,0,0,0)
    spyScroll.Parent = spyHolder

    local spyLabel = Instance.new("TextLabel")
    spyLabel.Size = UDim2.new(1,-8,0,20)
    spyLabel.Position = UDim2.new(0,4,0,0)
    spyLabel.BackgroundTransparency = 1
    spyLabel.TextColor3 = THEME.WHITE
    spyLabel.TextSize = 10
    spyLabel.Font = Enum.Font.Code
    spyLabel.TextXAlignment = Enum.TextXAlignment.Left
    spyLabel.TextYAlignment = Enum.TextYAlignment.Top
    spyLabel.TextWrapped = true
    spyLabel.Text = "Waiting for WHITE SPY..."
    spyLabel.Parent = spyScroll

    local spyControls = Instance.new("Frame")
    spyControls.Size = UDim2.new(1,-4,0,30)
    spyControls.BackgroundTransparency = 1
    spyControls.Parent = WhiteSpyPage

    local spyCaptureBtn = makeConsoleButton(spyControls, "CAPTURE: ON", 0.00, 0.34, false)
    local spyCopyFullBtn = makeConsoleButton(spyControls, "COPY SPY REPORT", 0.34, 0.66, true)

    refreshWhiteSpy = function()
        if not _remoteAudit then
            spyStatus.Text = " WHITE SPY module unavailable"
            spyLabel.Text = "RemoteAudit was not provided by CoreServices."
            spyCaptureBtn.Text = "CAPTURE: N/A"
            return
        end
        local captureEnabled = _remoteAudit._enabled == true
        local stored = type(_remoteAudit._records) == "table" and #_remoteAudit._records or 0
        local spyText = buildSpyReportText(false, 150)
        local stats = _remoteAudit._lastScanStats or {}
        spyStatus.Text = (" CAPTURE %s  |  RECORDS %d  |  EVENTS %d  FUNCS %d"):format(
            captureEnabled and "ON" or "OFF", stored,
            tonumber(stats.Events) or 0, tonumber(stats.Functions) or 0)
        spyCaptureBtn.Text = captureEnabled and "CAPTURE: ON" or "CAPTURE: OFF"

        spyLabel.Text = spyText
        task.defer(function()
            if not spyScroll.Parent then return end
            local width = math.max(120, spyScroll.AbsoluteSize.X - 12)
            local ok, bounds = pcall(function()
                return TextService:GetTextSize(spyText, 10, Enum.Font.Code, Vector2.new(width, 100000))
            end)
            local height = ok and math.max(20, bounds.Y + 10) or math.max(20, (#spyText / 48) * 13)
            local retainedY = spyScroll.CanvasPosition.Y
            spyLabel.Size = UDim2.new(1,-8,0,height)
            spyScroll.CanvasSize = UDim2.new(0,0,0,height + 6)
            spyScroll.CanvasPosition = Vector2.new(0, math.clamp(retainedY, 0, math.max(0,height + 6 - spyScroll.AbsoluteSize.Y)))
        end)
    end

    spyCaptureBtn.MouseButton1Click:Connect(function()
        if not _remoteAudit then return end
        _remoteAudit:SetEnabled(_remoteAudit._enabled ~= true)
        if refreshWhiteSpy then refreshWhiteSpy() end
    end)

    spyCopyFullBtn:SetAttribute("WhiteHubManualAudio",true)
    spyCopyFullBtn.MouseButton1Click:Connect(function()
        copyGeneratedReport(spyCopyFullBtn, "COPY SPY REPORT", function() return buildSpyReportText(true, 180) end, "WHITE SPY")
    end)

    if _remoteAudit and type(_remoteAudit.Subscribe) == "function" then
        local spyRefreshPending = false
        trackConnection(_remoteAudit:Subscribe(function()
            if not WhiteSpyPage.Visible or spyRefreshPending then return end
            spyRefreshPending = true
            task.delay(0.4, function()
                spyRefreshPending = false
                if WhiteSpyPage.Visible and refreshWhiteSpy then refreshWhiteSpy() end
            end)
        end))
    end

    refreshWhiteSpy()
    AutoCanvas(WhiteSpyPage)


    -- =====================
        -- CREDITS PAGE
    -- =====================
    MakeSection(CreditsPage, "WHITE HUB")
    local creditLabel = Instance.new("TextLabel")
    creditLabel.Size             = UDim2.new(1,-4,0,44)
    creditLabel.BackgroundColor3 = THEME.PANEL
    creditLabel.BorderSizePixel  = 0
    creditLabel.Text             = "WHITE HUB V5  •  " .. UI_BUILD .. "  •  WHITE DRAGON"
    creditLabel.TextColor3       = THEME.WHITE
    creditLabel.TextScaled       = false
    creditLabel.TextSize         = 12
    creditLabel.Font             = Enum.Font.GothamBold
    creditLabel.Parent           = CreditsPage
    Instance.new("UICorner", creditLabel).CornerRadius = UDim.new(0,7)
    local creditStroke = Instance.new("UIStroke", creditLabel)
    creditStroke.Color = THEME.GOLD_EDGE
    local discordBtn = Instance.new("TextButton")
    discordBtn.Size             = UDim2.new(1,-4,0,36)
    discordBtn.BackgroundColor3 = THEME.GOLD_DARK
    discordBtn.BorderSizePixel  = 0
    discordBtn.Text             = "DISCORD  //  discord.gg/j3C4Xa6DzN"
    discordBtn.TextColor3       = THEME.WHITE
    discordBtn.TextScaled       = false
    discordBtn.TextSize         = 12
    discordBtn.Font             = Enum.Font.GothamBold
    discordBtn.Parent           = CreditsPage
    Instance.new("UICorner", discordBtn).CornerRadius = UDim.new(0,7)
    styleActionButton(discordBtn, true)
    discordBtn.MouseEnter:Connect(function()
        TweenService:Create(discordBtn, TweenInfo.new(0.15), {BackgroundColor3=THEME.GOLD_BRIGHT}):Play()
    end)
    discordBtn.MouseLeave:Connect(function()
        TweenService:Create(discordBtn, TweenInfo.new(0.15), {BackgroundColor3=THEME.GOLD}):Play()
    end)
    discordBtn:SetAttribute("WhiteHubManualAudio",true)
    discordBtn.MouseButton1Click:Connect(function()
        local copied=copyToClipboard("https://discord.gg/j3C4Xa6DzN")
        uiAudio:Play(copied and "copy" or "error")
        local orig = discordBtn.Text
        discordBtn.Text = copied and "✅ Copied!" or "NO CLIPBOARD"
        TweenService:Create(discordBtn, TweenInfo.new(0.15), {BackgroundColor3=THEME.GREEN}):Play()
        task.delay(2, function()
            discordBtn.Text = orig
            TweenService:Create(discordBtn, TweenInfo.new(0.15), {BackgroundColor3=THEME.GOLD}):Play()
        end)
    end)
    AutoCanvas(CreditsPage)

    -- =====================
    -- TOGGLE BUTTON
    -- =====================
    local ToggleBtn = Instance.new("TextButton", ScreenGui)
    ToggleBtn.BackgroundColor3 = THEME.PANEL
    ToggleBtn.BorderSizePixel = 0
    ToggleBtn.Position = UDim2.new(0, 10, 1, -276)
    ToggleBtn.Size = UDim2.new(0, 108, 0, 30)
    ToggleBtn.Text = ""
    ToggleBtn.AutoButtonColor = false
    ToggleBtn.Font = Enum.Font.GothamBold
    Instance.new("UICorner", ToggleBtn).CornerRadius = UDim.new(0, 8)
    addGradient(ToggleBtn, THEME.PANEL2, THEME.BG2, 90)
    local tStroke = addStroke(ToggleBtn, THEME.GOLD_EDGE, 1.15, 0.25)
    pulseStroke(tStroke, THEME.GOLD_BRIGHT, THEME.GOLD_EDGE)

    local launcherBolt = Instance.new("TextLabel", ToggleBtn)
    launcherBolt.BackgroundTransparency = 1
    launcherBolt.Position = UDim2.new(0, 7, 0, 0)
    launcherBolt.Size = UDim2.new(0, 20, 1, 0)
    launcherBolt.Text = "⚡"
    launcherBolt.TextColor3 = THEME.GOLD_BRIGHT
    launcherBolt.TextSize = 14
    launcherBolt.Font = Enum.Font.GothamBold

    local launcherText = Instance.new("TextLabel", ToggleBtn)
    launcherText.BackgroundTransparency = 1
    launcherText.Position = UDim2.new(0, 28, 0, 0)
    launcherText.Size = UDim2.new(1, -34, 1, 0)
    launcherText.Text = "WHITE HUB"
    launcherText.TextColor3 = THEME.WHITE
    launcherText.TextSize = 11
    launcherText.Font = Enum.Font.GothamBold
    launcherText.TextXAlignment = Enum.TextXAlignment.Left

    ToggleBtn.MouseEnter:Connect(function()
        TweenService:Create(ToggleBtn, TweenInfo.new(0.14), {BackgroundColor3 = THEME.PANEL3}):Play()
        TweenService:Create(launcherBolt, TweenInfo.new(0.14), {TextColor3 = THEME.GOLD_WHITE}):Play()
    end)
    ToggleBtn.MouseLeave:Connect(function()
        TweenService:Create(ToggleBtn, TweenInfo.new(0.14), {BackgroundColor3 = THEME.PANEL}):Play()
        TweenService:Create(launcherBolt, TweenInfo.new(0.14), {TextColor3 = THEME.GOLD_BRIGHT}):Play()
    end)

    local isOpen = false
    local function ToggleWindow()
        isOpen = not isOpen
        uiAudio:Play(isOpen and "open" or "close")
        if not isOpen and _choices then _choices:Close() end
        if isOpen then
            MainFrame.Visible = true
            MainFrame.Size = UDim2.new(0,0,0,0)
            MainFrame.Position = UDim2.new(0.5,0,0.44,0)
            TweenService:Create(MainFrame, TweenInfo.new(0.2, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), {
                Size = UDim2.new(0,W,0,H),
                Position = UDim2.new(0.5,0,0.44,0),
            }):Play()
        else
            local t = TweenService:Create(MainFrame, TweenInfo.new(0.15, Enum.EasingStyle.Quint, Enum.EasingDirection.In), {
                Size = UDim2.new(0,0,0,0),
                Position = UDim2.new(0.5,0,0.44,0),
            })
            t:Play()
            t.Completed:Connect(function() MainFrame.Visible = false end)
        end
    end

    -- Use the same window state as the launcher and RightAlt.
    UI.MinimizeForStorage=function()
        if mainScreenGui~=ScreenGui or not ScreenGui.Parent then return false end
        if isOpen then ToggleWindow(); return true end
        return MainFrame.Visible
    end

    ToggleBtn:SetAttribute("WhiteHubManualAudio",true)
    CloseButton:SetAttribute("WhiteHubManualAudio",true)
    ToggleBtn.MouseButton1Click:Connect(ToggleWindow)
    CloseButton.MouseButton1Click:Connect(function() if isOpen then ToggleWindow() end end)

    trackConnection(UserInputService.InputBegan:Connect(function(input, gp)
        if gp then return end
        if input.KeyCode == Enum.KeyCode.RightAlt then ToggleWindow()
        elseif input.KeyCode == Enum.KeyCode.RightControl then
            ToggleBtn.Visible = not ToggleBtn.Visible
        end
    end))

    local dragging, dragStart, startPos = false, nil, nil
    TopBar.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = MainFrame.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then dragging = false end
            end)
        end
    end)
    trackConnection(UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local d = input.Position - dragStart
            MainFrame.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end))

    if _compactUI then
        for _,page in ipairs({FarmPage,StandPage,ItemsPage,QuestPage,TeleportPage,SettingsPage,EventsPage,CreditsPage}) do
            _compactUI:Arrange(page,trackConnection,THEME)
        end
    end

    -- Restore a persisted combat mode, resolving old configs that had both enabled.
    if _config then
        if _config:Get("QuestFarmEnabled") then
            _config:Set("NPCFarmEnabled", false)
            UI:SetToggleValue("NPC Farm", false)
            if _combatFarm then _combatFarm:StartQuest() end
        elseif _config:Get("NPCFarmEnabled") then
            if _combatFarm then _combatFarm:StartNPC() end
        end
    end
end

function UI:Notify(msg) print("[UI] " .. tostring(msg)) end

function UI:SetVisible(value)
    if mainScreenGui then
        mainScreenGui.Enabled = value == true
    end
end

function UI:Destroy()
    uiAudio:Destroy()
    local decisionGui=PlayerGui:FindFirstChild("WhiteHubStandDecision")
    if decisionGui then decisionGui:Destroy() end
    standUiSnapshot=nil
    if _choices then _choices:Close() end
    if activeSkillCapture then
        pcall(function() activeSkillCapture:Disconnect() end)
        activeSkillCapture = nil
    end
    for _, connection in ipairs(uiConnections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(uiConnections)
    if dropdownContainer then
        pcall(function() dropdownContainer:Destroy() end)
        dropdownContainer = nil
    end
    UI.MinimizeForStorage=nil
    if mainScreenGui then
        pcall(function() mainScreenGui:Destroy() end)
        mainScreenGui = nil
    end
    toggleObjects = {}
end

Bundle.UI = UI

end

return Bundle
