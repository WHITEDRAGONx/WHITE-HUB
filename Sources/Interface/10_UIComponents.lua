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

