-- Roblox Studio only. Run once in the Client command bar during Play with
-- Stands open and a row selected. No need to press Equip Stand.
-- Read-only: no input listeners, clicks, network requests or script source.
local run=game:GetService("RunService")
assert(run:IsStudio() and run:IsClient(),"Use Play in Roblox Studio and select Client")
local player=game:GetService("Players").LocalPlayer
local gui=player and player:FindFirstChild("PlayerGui")
assert(gui,"Wait for PlayerGui, open Stands and run again")
local root=gui:FindFirstChild("HUD") or gui
local lines,seen={},{}
local function path(node)
    local parts={}
    while node and node~=gui do
        table.insert(parts,1,node.Name)
        node=node.Parent
    end
    return "PlayerGui."..table.concat(parts,".")
end
local function describe(node,text)
    if seen[node] or node==gui or #lines>=48 then return end
    seen[node]=true
    local flags=""
    if node:IsA("GuiObject") then
        local p,s=node.AbsolutePosition,node.AbsoluteSize
        flags=("visible=%s active=%s xy=%d,%d size=%dx%d"):format(
            tostring(node.Visible),tostring(node.Active),p.X,p.Y,s.X,s.Y)
        if node:IsA("GuiButton") then flags=flags.." interactable="..tostring(node.Interactable) end
    end
    lines[#lines+1]=("%s [%s] %s %s"):format(path(node),node.ClassName,flags,text or "")
end

local queue={root}
local nextIndex,visits=1,0
local matches={}
while nextIndex<=#queue and visits<6000 do
    local parent=queue[nextIndex]
    nextIndex=nextIndex+1
    for _,node in ipairs(parent:GetChildren()) do
        visits=visits+1
        if visits>6000 then break end
        if visits%80==0 then task.wait() end
        local object=node:IsA("GuiObject")
        if object or node:IsA("ScreenGui") or node:IsA("Folder") then
            if not object or node.Visible then queue[#queue+1]=node end
            local text=""
            if node:IsA("TextLabel") or node:IsA("TextButton") then
                text=(node.ContentText or node.Text):gsub("%s+"," "):sub(1,110)
            end
            local key=text:lower():match("^%s*(.-)%s*$")
            if key=="main menu" or key=="stands" or key=="equip stand" or key=="equip selected stand"
                or key:match("^currently selected") or key:match("^slot%s*%d") or key:match("^equipped")
                or key=="purchase new slot" or node.Name=="Menu" or node.Name=="Stands" then
                matches[#matches+1]=node
                describe(node,text)
            end
        end
    end
end
for _,node in ipairs(matches) do
    local parent=node.Parent
    if parent then
        describe(parent)
        for _,neighbor in ipairs(parent:GetChildren()) do
            if neighbor:IsA("GuiButton") then describe(neighbor) end
        end
        for _,child in ipairs(node:GetChildren()) do
            if child:IsA("GuiButton") then describe(child) end
        end
    end
end
print(("[StoreStudio] %d matches in %s%s\n%s\n[/StoreStudio]"):format(
    #matches,path(root),visits>6000 and " (partial)" or "",table.concat(lines,"\n")))
