-- Exercise the real catalog, worker, GUI reader, skin reads and item flow.
-- Object names are deliberately arbitrary. These are fixtures, not a HUD dump.
local Bundle={}
-- INSERT CATALOG
local function makeFarm(game,task,os,globals)
    local _G=globals or {}
    local CFrame={new=function() return {Position=0} end}
-- INSERT STAND FARM
end

local function node(parent,class,name,text,x,y)
    local n={Parent=parent,Name=name,ClassName=class,Text=text or "",children={},
        AbsolutePosition={X=x or 0,Y=y or 0},AbsoluteSize={X=120,Y=20},
        Active=true,Visible=true,Enabled=true,Interactable=true}
    if parent then table.insert(parent.children,n) end
    function n:IsA(t)
        return t==class or (t=="GuiButton" and (class=="TextButton" or class=="ImageButton"))
            or (t=="GuiObject" and (class=="Frame" or class=="TextLabel" or self:IsA("GuiButton")))
    end
    function n:IsDescendantOf(root)
        return self.Parent~=nil and (self.Parent==root or self.Parent:IsDescendantOf(root))
    end
    function n:GetFullName()
        return self.Parent and self.Parent:GetFullName().."."..name or name
    end
    function n:GetChildren() return self.children end
    function n:GetDescendants()
        local all={}
        local function visit(p)
            for _,child in ipairs(p.children) do
                table.insert(all,child)
                visit(child)
            end
        end
        visit(self)
        return all
    end
    function n:FindFirstChild(key)
        for _,child in ipairs(self.children) do if child.Name==key then return child end end
    end
    function n:FindFirstChildOfClass(t)
        for _,child in ipairs(self.children) do if child:IsA(t) then return child end end
    end
    n.FindFirstChildWhichIsA=n.FindFirstChildOfClass
    return n
end

local function run(case,expected)
    local now,guid,log,requests=0,0,{},{}
    local selects,equips,rokas,rolls,wrong,retries,navigations=0,0,0,0,0,0,0
    local selected,respawnAt,loadAt,showAt=0,nil,nil,nil
    local batches,hiddenReads,walks=0,0,0
    local pendingTasks,polls,cancels,localChoice={},0,0,nil
    local localCase=case=="local_first" or case=="local_pending"
    local player=node(nil,"Player","Player")
    local gui=node(player,"PlayerGui","PlayerGui")
    local hud=node(gui,"ScreenGui","HUD")
    local bag=node(player,"Backpack","Backpack")
    local stats=node(player,"Folder","PlayerStats")
    local stand=node(stats,"StringValue","Stand")
    local pity=node(stats,"IntValue","PityCount")
    stand.Value,pity.Value="Purple Haze",12
    local skins={Stand="Crimson Mist",Slot1="None",Slot2="Vexus Crimson",Slot3="Autumn Vines"}
    local displaced="Cream"
    local function spawn()
        local char=node(player,"Model","Body")
        player.Character=char
        node(char,"Humanoid","Humanoid").Health=100
        node(char,"Part","HumanoidRootPart").Position=setmetatable({},{__sub=function() return {Magnitude=0} end})
        local remote=node(char,"RemoteFunction","RemoteFunction")
        function remote:InvokeServer(action,key)
            if action=="LearnSkill" then return true end
            assert(action=="ReturnStandSkin")
            return skins[key]
        end
    end
    spawn()
    local menu=node(hud,"Frame","Top")
    local hamburger=node(menu,"ImageButton","Open","",600,400)
    node(menu,"TextLabel","Hover","MAIN MENU",470,400).Visible=false
    local tabs=node(hud,"Frame","Categories")
    local tab=node(tabs,"ImageButton","Second","",200,40)
    node(tab,"TextLabel","Title","Stands",200,40)
    node(tabs,"TextButton","First","Character",200,10)
    node(tabs,"TextButton","Third","Fighting Styles",200,70)
    local page
    if case:match("^native") or case=="known_panel" or case=="manual_open" or case=="manual_timeout" then
        local main=node(hud,"Frame","Main")
        local frames=node(main,"Frame","Frames")
        page=node(frames,"Frame","Stands")
    else
        page=node(hud,"Frame","Dynamic")
    end
    local list=node(page,"Frame","Owned")
    local equipped=node(list,"TextButton","Current","EQUIPPED: Crimson Mist\n(Purple Haze)",0,10)
    local row=node(list,"Frame","A","",0,40)
    local first=node(row,"TextLabel","Label","SLOT 1: Cream",0,40)
    local hit=node(row,"ImageButton","Input","",0,40)
    local second=node(list,"TextButton","B","SLOT 2: Vexus Crimson\n(King Crimson)",0,70)
    local third=node(list,"TextButton","C","SLOT 3: Autumn Vines\n(Hermit Purple)",0,100)
    node(list,"TextButton","Buy","PURCHASE NEW SLOT",0,130)
    node(list,"TextButton","Hidden","SLOT 1: Empty",0,40).Visible=false
    local panel=node(page,"Frame","Details")
    node(panel,"TextLabel","Header","Currently Selected:",200,10)
    local choice=node(panel,"TextLabel","Value","EQUIPPED",200,40)
    local equip=node(page,"TextButton","Swap","Equip Stand",200,70)
    local function selectSlot(index)
        if case=="native_delayed" then choice.Visible=true; equip.Visible=true end
        selects=selects+1
        selected=index
        if case~="missed" then choice.Text="SLOT "..index end
        if case=="late_change" then first.Text="SLOT 1: Beach Boy" end
    end
    hit.click=function() selectSlot(1) end
    second.click=function() selectSlot(2) end
    third.click=function() selectSlot(3) end
    hamburger.click=function() navigations=navigations+1; showAt=now+0.35 end
    tab.click=function() navigations=navigations+1; tabs.Visible=false; page.Visible=true end
    tabs.Visible=case=="open_menu"
    page.Visible=case~="video" and not tabs.Visible
    if case=="no_opener" then
        page.Visible=false
        hamburger.Visible=false
        local hidden=node(hud,"Frame","Inventory")
        hidden.Visible=false
        for i=1,1500 do node(hidden,"TextLabel","Hidden","SLOT 1: Empty") end
        function hidden:GetChildren() hiddenReads=hiddenReads+1; return self.children end
        function hud:GetDescendants() walks=walks+1; return {} end
    elseif case=="manual_open" or case=="manual_timeout" then
        page.Visible=false
        hamburger.Visible=false
    elseif case=="many_visible" or case=="known_panel" then
        for i=1,192 do node(hud,"TextLabel","Title","UI "..i) end
    elseif case=="empty" or case=="false_empty" or case=="empty_no_transfer" then
        second.Text="SLOT 2: Empty"
        if case~="false_empty" then skins.Slot2="None" end
    elseif case=="unknown" then first.Text="SLOT 1: Loading..."
    elseif case=="duplicate" then node(list,"TextButton","Copy","SLOT 1: Empty",0,160)
    elseif case=="unranked" then first.Text="SLOT 1: Mystery (Cream)"; skins.Slot1="Mystery"
    elseif case=="low" or case=="keep_shiny" then first.Text="SLOT 1: Nocturne (Cream)"; skins.Slot1="Nocturne"
    elseif case=="all_valuable" then first.Text="SLOT 1: Cream Nog (Cream)"; skins.Slot1="Cream Nog"
    elseif case=="locked" then first.Text="SLOT 1: Locked"
    elseif case=="other_hud" then node(gui,"ScreenGui","HUD")
    elseif case=="extra_slot" then node(list,"TextButton","Ten","SLOT 10: Empty",0,200)
    elseif case=="cross_panel" then choice.Visible=false; node(page,"TextLabel","Other","SLOT 1",300,200)
    elseif case=="combined" then panel.children[1].Text="Currently Selected: SLOT 1"; choice.Visible=false; selected=1
    elseif case=="preselected" then selected=1; choice.Text="SLOT 1"
    elseif case=="shadow" then first.ContentText="SLOT 1: Cream"; first.Text="<b>SLOT 1:</b> Cream"
    elseif case=="missing" then hud.Name="Other"; player:FindFirstChild("PlayerGui").children={}
    elseif case=="split" then first.Text="SLOT 1:"; node(row,"TextLabel","Value","Cream",0,40)
    elseif case=="nobutton" then hit.Visible=false
    elseif case=="no_selection" then choice.Visible=false
    elseif case=="wrong_equipped" then equipped.Text="EQUIPPED: Autumn Vines (Hermit Purple)"
    elseif case=="other_target" then first.Text="SLOT 1: Beach Boy"
    end
    if case:match("^native") then
        local main=page.Parent.Parent
        local function move(obj,parent,name)
            table.remove(obj.Parent.children,table.find(obj.Parent.children,obj))
            obj.Parent,obj.Name=parent,name
            table.insert(parent.children,obj)
        end
        move(hamburger,main,"ToggleHUD")
        move(tab,main,"ToggleStands")
        tab.children[1].Visible=false
        page.Visible=false
        tab.Visible=false
        hamburger.click=function() navigations=navigations+1; tab.Visible=true end
        tab.click=function() navigations=navigations+1; tab.Visible=false; page.Visible=true end
        list.Name="ScrollingFrame"
        panel.Name="Currently_Selected"
        panel.children[1].Visible=false
        choice.Name="TextLabel"
        equip.Name,equip.Text="Equip",""
        node(equip,"ImageLabel","ImageLabel")
        for i,b in ipairs({equipped,second,third}) do
            b.Name=i==1 and "Equipped" or "Slot"..i
            node(b,"TextLabel","TextLabel",b.Text,0,b.AbsolutePosition.Y)
            b.Text=""
        end
        move(hit,list,"Slot1")
        if case=="native_pointer" then hit.Active=false; equip.Active=false end
        if case=="native_locked" then hit.Interactable=false end
        if case=="native_equip_locked" then equip.Interactable=false end
        move(first,hit,"TextLabel")
        if case=="native_duplicate" then node(list,"ImageButton","Slot1") end
    end
    local coveredUntil=case=="native_hub" and math.huge or 0
    local standPage=node(nil,"Frame","StandPage")
    local transient=case=="native_sliding"
    local blocked=node(nil,"TextButton","Overlay")
    function gui:GetGuiObjectsAtPosition(x,y)
        if case=="broken_gui" then error("injected GUI error") end
        local found={}
        for _,b in ipairs(hud:GetDescendants()) do
            if b:IsA("GuiButton") and b.AbsolutePosition.X+60==x and b.AbsolutePosition.Y+10==y then
                local shown=true
                local p=b
                while p and p~=hud do shown=shown and p.Visible; p=p.Parent end
                if shown then table.insert(found,b) end
            end
        end
        if found[1]==tab and (now<coveredUntil or transient) then
            table.insert(found,1,standPage)
            transient=false
        end
        if case=="blocked" and found[1]==equip then table.insert(found,1,blocked) end
        return found
    end
    equip.click=function()
        equips=equips+1
        local key="Slot"..selected
        if case=="no_transfer" or case=="empty_no_transfer" then return end
        local previous=skins[key]
        local target=selected==2 and second or first
        equipped.Text="EQUIPPED: "..(selected==2 and "None" or (case=="low" and "Nocturne (Cream)" or displaced))
        target.Text="SLOT "..selected..": Crimson Mist (Purple Haze)"
        target.ContentText=nil
        if case=="split" then row.children[3].Visible=false end
        if case:match("^native") then equipped.children[1].Text=equipped.Text end
        stand.Value=selected==2 and "None" or displaced
        skins.Stand,skins[key]=previous,"Crimson Mist"
        if case=="wrong_skin" then skins.Stand="Nocturne" end
        if case=="bad_ui" then target.Text="SLOT 1: Autumn Vines (Hermit Purple)" end
        if case=="bad_selection" then choice.Text="???" end
        if case=="missing_proof" then skins[key]="None" end
        if case=="wrong_stand" then stand.Value="Star Platinum" end
        if case=="video" then loadAt=now+1; respawnAt=now+1.6 end
    end
    local input={}
    function input:SendMouseButtonEvent(x,y,_,pressed)
        if pressed then return end
        local target=gui:GetGuiObjectsAtPosition(x,y)[1]
        if target and target.click then target.click() else wrong=wrong+1 end
    end
    local services={Players={LocalPlayer=player},VirtualInputManager=input,
        HttpService={GenerateGUID=function() guid=guid+1; return "guid"..guid end}}
    if case=="native_inset" then
        services.GuiService={GetGuiInset=function() return {X=0,Y=36} end}
        function input:SendMouseMoveEvent(x,y) self.x,self.y=x,y end
        local send=input.SendMouseButtonEvent
        function input:SendMouseButtonEvent(x,y,k,pressed)
            assert(x==self.x and y==self.y)
            send(self,x,y-36,k,pressed)
        end
    end
    local game={GetService=function(_,key) return services[key] end}
    local cfg={StandFarmKeepValuableSkin=true,StandFarmPityLimit=225,StandFarmAutoRestock=false,
        StandFarmKeepAnyShiny=case=="keep_shiny",
        StandFarmTargets=case=="other_target" and {"Beach Boy"} or {}}
    function cfg:Get(key) return self[key] end
    function cfg:Set(key,value) self[key]=value end
    local task={spawn=function(fn,...) fn(...) end,delay=function() retries=retries+1 end}
    if localCase then
        function task.spawn(fn,...)
            local co=coroutine.create(fn)
            local ok,err=coroutine.resume(co,...)
            assert(ok,err)
            if coroutine.status(co)=="suspended" then table.insert(pendingTasks,co) end
            return co
        end
    end
    function task.wait(seconds)
        if not seconds then batches=batches+1 end
        now=now+(seconds or 0.1)
        assert(now<60,"timeout: "..case)
        if showAt and now>=showAt then tabs.Visible=true; showAt=nil end
        if loadAt and now>=loadAt then player.Character=nil; page.Visible=false; loadAt=nil end
        if respawnAt and now>=respawnAt then spawn(); respawnAt=nil end
    end
    local inv={}
    local roka=node(bag,"Tool","Rokakaka")
    local arrow=node(bag,"Tool","Mysterious Arrow")
    function inv:FindConsumableTool(name) return bag:FindFirstChild(name) end
    function inv:Count(name) return name=="Rokakaka" and 2-rokas or 2-rolls end
    function inv:EquipTool(name)
        if case=="before_roka" then skins.Slot1="None" end
        if case=="changed_hand" then skins.Stand="Nocturne" end
        return self:FindConsumableTool(name)
    end
    function roka:Activate()
        rokas=rokas+1
        assert(stand.Value=="Cream" and skins.Slot1=="Crimson Mist" and #requests==(case=="dual_allow" and 1 or 2))
        stand.Value,skins.Stand="None","None"
        respawnAt=now+0.3
    end
    function arrow:Activate()
        rolls=rolls+1
        assert(stand.Value=="None" and not respawnAt)
        stand.Value,pity.Value="Star Platinum",225
    end
    local webhook={}
    function webhook:CreateRemoteDecision(request)
        table.insert(requests,request)
        return {decision_id=case=="same_id" and "1" or tostring(#requests)}
    end
    function webhook:PollRemoteDecision(id,token)
        assert(token==requests[tonumber(id)].run_token)
        if id=="1" and localCase then
            polls=polls+1
            localChoice("keep_store")
            coroutine.yield()
            return "discard","claimed"
        end
        if id=="1" then return "keep_store","claimed" end
        if case=="cancel" then return "cancel_store","claimed" end
        if case=="expired" then return nil,"expired" end
        if case=="all_valuable" and id=="2" then
            local options=requests[2].slot_options
            assert(type(options)=="table" and #options==3)
            return "replace_slot","claimed",options[1]
        end
        if (case=="other_target" or case=="keep_shiny" or case=="locked") and id=="2" then
            local options=requests[2].slot_options
            if case=="other_target" or case=="locked" then
                assert(type(options)=="table" and #options==2)
                assert(options[1].slot=="Slot2" and options[2].slot=="Slot3")
            else
                assert(type(options)=="table" and #options==3)
                assert(options[1].slot=="Slot1" and options[1].skin=="Nocturne")
            end
            return "cancel_store","claimed"
        end
        if case=="changed" then first.Text="SLOT 1: Beach Boy" end
        if case=="free_now" then second.Text="SLOT 2: None"; skins.Slot2="None" end
        if case=="new_skin" then skins.Stand="Magellan" end
        if case=="native_delayed" then choice.Visible=false; equip.Visible=false end
        if case=="native_no_equip" then equip.Visible=false end
        if case=="native_no_selection" then choice.Visible=false end
        return "replace_slot","claimed"
    end
    local globals={}
    local manualAt
    if case=="manual_open" or case=="manual_timeout" then
        globals.WhiteHubModules={UI={ShowPopup=function()
            manualAt=now
        end}}
        local wait=task.wait
        function task.wait(seconds)
            wait(seconds)
            if manualAt and case=="manual_open" and now>=manualAt+4 then page.Visible=true end
        end
    end
    if localCase then
        globals.WhiteHubModules={UI={ShowStandDecision=function(_,info,choose)
            localChoice=choose
            if case=="local_first" then choose("keep_store") end
        end}}
        function webhook:CancelRemoteDecision(id,token)
            assert(id=="1" and token==requests[1].run_token)
            cancels=cancels+1
            coroutine.yield()
        end
    end
    if case=="native_hub" then
        globals.WhiteHubModules={UI={MinimizeForStorage=function()
            if coveredUntil~=math.huge then return false end
            coveredUntil=now+0.15
            return true
        end}}
    end
    local swapShown=false
    if case:match("^dual_") then
        globals.WhiteHubModules={UI={ShowStandDecision=function(_,info,choose)
            if info.swap then
                assert(info.swap.display=="Slot 1" and info.swap.stand=="Cream")
                swapShown=true
                if case=="dual_cancel" then choose("cancel_store") end
                if case=="dual_allow" then choose("replace_slot") end
            elseif case=="dual_allow" then choose("keep_store") end
            return true
        end}}
    end
    local farm=makeFarm(game,task,{clock=function() return now end,time=function() return 1 end},globals)
    farm:Init({Config=cfg,Inventory=inv,Webhook=webhook,GameCatalog=Bundle.GameCatalog,
        RuntimeLog={Write=function(_,_,_,msg) table.insert(log,msg) end}})
    local started,reason=farm:Start()
    local actual=table.concat({#requests,selects,equips,rokas,rolls},",")
    local report=case.." expected "..expected.." got "..actual.."\n"..table.concat(log,"\n")
    assert(started,reason)
    if case:match("^dual_") then assert(swapShown,report) end
    if case=="manual_open" or case=="manual_timeout" then
        assert(manualAt and batches==0 and now-manualAt>=4,report)
    elseif case=="no_opener" then
        assert(hiddenReads==0 and walks==0 and batches==0 and #log<20,report)
    elseif case=="many_visible" then
        assert(batches>=3 and batches<=8,report)
    elseif case=="known_panel" then
        assert(batches==0,report)
    elseif localCase then
        assert(cancels==1 and polls==(case=="local_first" and 0 or 1),report)
        assert(#pendingTasks==cancels+polls and rolls==1,report)
        for _,co in ipairs(pendingTasks) do assert(coroutine.resume(co)) end
        assert(equips==1 and rokas==1 and rolls==1,report)
    end
    assert(actual==expected and retries==0 and wrong==0 and not cfg.StandFarmEnabled,report)
    assert(navigations==((case=="video" or case:match("^native")) and 2 or case=="open_menu" and 1 or 0),report)
    assert(not farm:GetStatus().manual_storage_busy,report)
    if #requests==2 then
        local dm=requests[2]
        assert(dm.decision_type=="overwrite",report)
        if case=="all_valuable" then
            assert(type(dm.slot_options)=="table" and #dm.slot_options==3,report)
            assert(dm.slot_options[1].slot=="Slot1" and dm.slot_options[1].display=="Slot 1",report)
            assert(dm.slot_options[1].stand=="Cream" and dm.slot_options[1].skin=="Cream Nog",report)
        elseif case=="other_target" then
            assert(type(dm.slot_options)=="table" and #dm.slot_options==2,report)
            assert(dm.slot_options[1].slot=="Slot2" and dm.slot_options[2].slot=="Slot3",report)
        elseif case=="keep_shiny" then
            assert(type(dm.slot_options)=="table" and #dm.slot_options==3,report)
            assert(dm.slot_options[1].slot=="Slot1" and dm.slot_options[1].skin=="Nocturne",report)
        elseif case=="locked" then
            assert(type(dm.slot_options)=="table" and #dm.slot_options==2,report)
            assert(dm.slot_options[1].slot=="Slot2" and dm.slot_options[2].slot=="Slot3",report)
        else
            assert(dm.target_slot=="Slot 1" and dm.occupied_stand=="Cream",report)
            assert(dm.occupied_skin==(case=="low" and "Nocturne" or "None"),report)
        end
    end
    if case=="duplicate" or case=="unknown" or case=="missing" then
        assert(table.concat(log):find("[StoreUI]",1,true),report)
    end
    if rokas>0 then assert(farm:GetStatus().metrics.rokas==1,report) end
    if rolls>0 then assert(farm:GetStatus().rolls==1,report) end
    print("PASS "..case)
end
-- Expected counts: decision requests, row clicks, Equip clicks, Rokakakas, next rolls.
run("dual_allow","1,1,1,1,1")
run("dual_cancel","1,0,0,0,0")
run("dual_remote","2,1,1,1,1")
run("native_hub","2,1,1,1,1")
run("native_sliding","2,1,1,1,1")
run("native_pointer","2,1,1,1,1")
run("native_locked","2,0,0,0,0")
run("native_equip_locked","2,1,0,0,0")
run("native_inset","2,1,1,1,1")
run("native","2,1,1,1,1")
run("native_delayed","2,1,1,1,1")
run("native_no_equip","2,1,0,0,0")
run("native_no_selection","2,1,0,0,0")
run("native_duplicate","1,0,0,0,0")
run("no_opener","1,0,0,0,0")
run("manual_open","2,1,1,1,1")
run("manual_timeout","1,0,0,0,0")
for _,case in ipairs({"known_panel","many_visible","local_first","local_pending"}) do run(case,"2,1,1,1,1") end
for _,case in ipairs({"video","open_menu","low","shadow","split","extra_slot"}) do run(case,"2,1,1,1,1") end
run("preselected","2,0,1,1,1")
run("combined","2,0,1,1,1")
run("empty","1,1,1,0,1")
run("empty_no_transfer","1,1,1,0,0")
for _,case in ipairs({"unknown","duplicate","unranked","missing","false_empty","nobutton",
    "no_selection","wrong_equipped","other_hud","cross_panel"}) do run(case,"1,0,0,0,0") end
run("other_target","2,0,0,0,0")
run("keep_shiny","2,0,0,0,0")
run("locked","2,0,0,0,0")
run("all_valuable","2,1,1,1,1")
for _,case in ipairs({"cancel","expired","changed","same_id","new_skin","free_now","broken_gui"}) do run(case,"2,0,0,0,0") end
for _,case in ipairs({"missed","late_change","blocked"}) do run(case,"2,1,0,0,0") end
for _,case in ipairs({"no_transfer","wrong_skin","missing_proof","wrong_stand","before_roka","changed_hand","bad_ui","bad_selection"}) do
    run(case,"2,1,1,0,0")
end
