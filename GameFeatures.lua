-- WHITE HUB bundled modules. Each module has a private lexical scope.
-- GAMEFEATURES-20261201-R13-SKIN-STAND-CATALOG-SYNTAX-FIX
-- CATALOG-FALLBACK-20261201-V183-R1: 21 skins from YBA v1.81-v1.83 added; online Trello names refresh remains enabled.
-- LEGACY-COMPAT: GAMEFEATURES-20261201-R7-UNDERGROUND-STAND-PHYSICS
local Bundle = {}

do
-- BEGIN GameCatalog.lua; original module body retained.
-- BEGIN OnlineCatalog
local OnlineCatalog = (function()
-- Public names-only Trello data. No downloaded code or credentials.
local Refresh={}
local modules,epoch,busy,names,state=nil,0,false,{},'fallback'
local skinStandByName={}
local TTL=21600
local BASE='https://api.trello.com/1/boards/ROfFdASc/'

local function checked(values)
    if type(values)~='table' or #values>1000 then return nil end
    local out,seen,count={},{},0
    for key,value in pairs(values) do
        count=count+1
        if type(key)~='number' or key%1~=0 or key<1 or key>#values
            or type(value)~='string' or value=='' or value=='None'
            or #value>100 or value:find('%c') then
            return nil
        end
    end
    if count~=#values then return nil end
    for _,name in ipairs(values) do
        if not seen[name] then
            seen[name]=true
            out[#out+1]=name
        end
    end
    table.sort(out)
    return out
end

local function checkedStandMap(values)
    if type(values)~='table' then return nil end
    local out,count={},0
    for skin,stand in pairs(values) do
        count=count+1
        if count>1000 or type(skin)~='string' or skin=='' or #skin>100
            or skin:find('%c') or type(stand)~='string' or stand==''
            or #stand>100 or stand:find('%c') then
            return nil
        end
        out[skin]=stand
    end
    return out
end

local function log(message)
    if modules and modules.RuntimeLog then
        pcall(modules.RuntimeLog.Write,modules.RuntimeLog,'INFO','GameCatalog',message)
    end
end

function Refresh:GetNames()
    local out={}
    for index,value in ipairs(names) do out[index]=value end
    return out
end

function Refresh:GetStandForSkin(skin)
    if type(skin)~='string' then return nil end
    local direct=skinStandByName[skin]
    if direct then return direct end
    local wanted=skin:lower()
    for name,stand in pairs(skinStandByName) do
        if name:lower()==wanted then return stand end
    end
    return nil
end

function Refresh:GetState()
    return state
end

function Refresh:Destroy()
    epoch=epoch+1
    modules=nil
    busy=false
    skinStandByName={}
    state='stopped'
end

function Refresh:Refresh()
    if busy or not modules then return false end
    busy=true
    state='refreshing'
    local token=epoch
    local deadline=os.clock()+10
    local owner=modules

    local function alive()
        return token==epoch and modules==owner and os.clock()<deadline
    end

    local function read(path)
        if not alive() then error('cancelled') end
        local body=game:HttpGet(BASE..path)
        if not alive() or type(body)~='string' or #body>250000 then
            error('unavailable')
        end
        return game:GetService('HttpService'):JSONDecode(body)
    end

    task.delay(10,function()
        if token==epoch and busy then
            state='timeout'
            log('Skin catalog refresh timed out; local/fixed names retained')
        end
    end)

    task.spawn(function()
        local ok,result,standMap=pcall(function()
            local lists=read('lists?fields=name')
            local standByListId={}
            if type(lists)~='table' or #lists>128 then error('invalid lists') end

            local prefix='Stand Skins:'
            for _,list in ipairs(lists) do
                if type(list)=='table' and type(list.name)=='string'
                    and list.name:sub(1,#prefix)==prefix and type(list.id)=='string' then
                    local standName=string.match(list.name:sub(#prefix+1),'^%s*(.-)%s*$') or ''
                    if standName~='' and #standName<=100 then
                        standByListId[list.id]=standName
                    end
                end
            end
            if next(standByListId)==nil then error('no skin lists') end

            local cards=read('cards?fields=name,idList&limit=1000')
            local titles,map={},{}
            if type(cards)~='table' or #cards>1000 then error('invalid cards') end
            for _,card in ipairs(cards) do
                local standName=type(card)=='table' and standByListId[card.idList]
                if standName and type(card.name)=='string' and card.name~='' then
                    titles[#titles+1]=card.name
                    map[card.name]=standName
                end
            end

            local clean=checked(titles)
            local cleanMap=checkedStandMap(map)
            if not clean or #clean==0 or not cleanMap or next(cleanMap)==nil then
                error('invalid skin/Stand mapping')
            end
            return clean,cleanMap
        end)

        busy=false
        if token~=epoch or modules~=owner then return end
        if ok and alive() then
            names=result
            skinStandByName=standMap
            state='trello'
            if owner.Config then
                pcall(owner.Config.Set,owner.Config,'SkinCatalogCache',{
                    schema=2,
                    board='ROfFdASc',
                    time=os.time(),
                    names=names,
                    standMap=skinStandByName
                })
            end
            log('Skin catalog updated automatically: '..tostring(#names)..' Trello names with explicit Stand ownership')
        else
            state='offline'
            log('Skin catalog online refresh unavailable; local/fixed names retained; skin-to-Stand mapping unavailable')
        end
    end)
    return true
end

function Refresh:Init(all)
    epoch=epoch+1
    modules=all
    names={}
    skinStandByName={}
    state='fallback'

    local cache=all.Config and all.Config:Get('SkinCatalogCache')
    local clean=type(cache)=='table' and (cache.schema==1 or cache.schema==2)
        and cache.board=='ROfFdASc' and checked(cache.names)
    local cachedMap=type(cache)=='table' and cache.schema==2 and checkedStandMap(cache.standMap)
    local fresh=type(cache)=='table' and cache.schema==2 and clean and cachedMap
        and type(cache.time)=='number' and cache.time<=os.time()+60
        and os.time()-cache.time<TTL

    if clean then
        names=clean
        state='cache'
    end
    if cachedMap then skinStandByName=cachedMap end
    if not fresh then self:Refresh() end

    local token=epoch
    local function scheduled()
        if token~=epoch or not modules then return end
        self:Refresh()
        task.delay(TTL,scheduled)
    end
    task.delay(TTL,scheduled)
end

return Refresh

end)()
-- END OnlineCatalog

-- Facts-only Trello titles + owner-authorized Xenon name fallback, 2026-10-12.
-- No remote code, module require, HTTP at runtime or objective inference.
local Catalog={}
local skinNames={
 "..|.....|..|.",
 "ARHCP",
 "Aang",
 "Aang WR",
 "Ace",
 "Ace MR",
 "Action-Figure Platinum",
 "Actually Red Hot Chili Pepper",
 "Aero OH",
 "Aerosleigh",
 "Aerosmith Over Heaven",
 "All-Starsnake",
 "Alternate",
 "Anime WR",
 "Anti Umbral",
 "Anti-Umbral",
 "Arlong",
 "Arlong TW",
 "Arlong TWOH",
 "Astral Enigma",
 "Asuna",
 "BIBLICALY ACCURATE GE",
 "BLADE OF EXILE",
 "Baseball Platinum",
 "Bell Pepper",
 "Bell Pepper AU",
 "Bell Peppers",
 "Biblically Accurate Experience",
 "Bites The Ice",
 "Blade Of The Exile",
 "Blade of The Exile",
 "Bloodthirster",
 "Bloodthirster Anubis",
 "Bondrewd",
 "Booette",
 "Booette STW",
 "Bubblegum Diver Down",
 "Buggy D. Clown",
 "CHROMO TH",
 "CURSED AEROSMITH",
 "Candy Cane World",
 "Casull",
 "Charged Creeper Queen",
 "Charmy Green",
 "Chopper",
 "Chromo",
 "Chromo Hando",
 "Comic Venom",
 "Comic Venom Spider-Man",
 "Cornsake",
 "Cornsnake",
 "Cracked WORLD",
 "Cracked World",
 "Crazy Idol",
 "Crazy Idol Requiem",
 "Crazy Overseer",
 "Crazy Overseer CD",
 "Crazy Ruby",
 "Crazy Sapphire Requiem",
 "Cream Nog",
 "Creeper Queen",
 "Crimson Mist",
 "Cthulhu",
 "Cursed Aero Platinum",
 "Cursed Areosmith",
 "D4She",
 "DARK DETERMINATION TUSK",
 "DEVIL'S MOON",
 "DIGITAL SPTW",
 "Dark Determination",
 "Dead Experience",
 "Deadeye Drifter",
 "Deep Sea Diver",
 "Deimos Crimson",
 "Deimos Queen",
 "Deimos Snake",
 "Devil MIH",
 "Devil Moon",
 "Devil Pepper",
 "Devil Snake",
 "Devil4C",
 "Devil4c",
 "Diamondhead",
 "Digital Platinum",
 "Digital Star Platinum",
 "Diva Down",
 "Doing Well",
 "Doodelbop",
 "Doodle Bop",
 "DoodleBop",
 "ELDRITCH HG",
 "Eldritch Green",
 "Eldritch Hierophant",
 "Elf Pistol",
 "Elf Pistols",
 "Elizabeth Liones",
 "Elucidator & Dark Repulser",
 "Emperor",
 "Emperor OVA",
 "FEMALE HANDO",
 "FESTIVE PLATINUM",
 "FESTIVE SPTW",
 "FESTIVE THE WORLD",
 "FROSTBITE",
 "Female Hando",
 "Female The Hand",
 "Festive Free",
 "Festive Platinum",
 "Festive Platinum SPTW",
 "Festive Star Platinum",
 "Festive TWOH",
 "Festive World",
 "Forged By Hell",
 "Forged in Hell",
 "Frost HG",
 "FrostBite",
 "Frostbite KQ",
 "Frostbite KQ BTD",
 "Frozone",
 "Fused Zamasu",
 "Ghost Chariot",
 "Ghost Chariot Requiem",
 "Ghost Face",
 "Ghost TWOH",
 "Ghost The World",
 "Ghost World",
 "Ghost World TWOH",
 "Ghostface",
 "Ghostface SCR",
 "Gilded Diamond",
 "Glacier Trackstar",
 "Glock - 18 | Fade",
 "Glock-18",
 "Glock-18 Fade",
 "Go/Jo",
 "Goku Black",
 "Goku Black KCR",
 "Gold & Wet",
 "Gold Platinum",
 "Golden & Wet",
 "Golden Freiza",
 "Golden Frieza",
 "Golden Retribution",
 "Grim Reaper",
 "Grim Reaper KCR",
 "HEAVEN'S ACT 4",
 "HORSEMAN OF HEAVEN",
 "Haunted Jack-O-Platinum",
 "Haunted Jack-O-Platinum: The World",
 "Headhunter",
 "Heaven ACT 4",
 "Heaven Act 4",
 "Heaven Spirit",
 "Hexed Spirit Requiem",
 "Hidden Leaf Hero",
 "Hidden Leaf Hero LOVE TRAIN",
 "Hierophant Frost",
 "Holiday Tangle",
 "Holly's Sickness",
 "Horseman of Heaven",
 "Horsemen Of Heaven",
 "Ice Cold Chili Pepper",
 "Ice Cold Chili Pepper AU",
 "Ice Cold Chili Peppers",
 "Ice Cold Peppers",
 "Jack-O-Platinum",
 "Jack-O-Platinum SPTW",
 "Jack-o-Platinum",
 "Jacko SP",
 "Jacko SPTW",
 "Jade Peace",
 "Jade Serenity",
 "Jaguar Platinum",
 "Jester Crimson",
 "Joe Poopoo",
 "Joe Priduhh",
 "Joe's Poop",
 "Joe's Pride",
 "KING OF THE END (KCR)",
 "KING PEPPERMINT",
 "Kanshou & Bakuya",
 "Kars",
 "Kars Hair",
 "Kars Har",
 "Kars' hair",
 "Kikoku",
 "Killer Queen BTI",
 "Killer Queen: Bites The Ice",
 "Killer Queen: Bites the Ice",
 "Killer Reveal",
 "Killua",
 "Killua CPAU",
 "King Crampus",
 "King Krampus",
 "King Peppermint",
 "King of The End",
 "Korra",
 "Korra WR",
 "Krampus KCR",
 "LIGHTBRINGER",
 "LORD BOROS",
 "Light Bringer",
 "Linked Sword",
 "Linked Sword Anubis",
 "Lord Boros",
 "Lord Boros GER",
 "Luffy Gear 4",
 "Luffy Platinum",
 "MADE IN CHRISTMAS FUTURE",
 "MCU Spider-Man",
 "MIRAGE OF PHANTOMS",
 "MR JOESTAR",
 "Made in Christmas Future",
 "Made in Christmas Future MIH",
 "Made in Pibble",
 "Magellan",
 "Magician's Red Over Heaven",
 "Magician's Red: Over Heaven",
 "Magicians Red Over Heaven",
 "Manga Crimson",
 "Manga Diver Down",
 "Manga WR",
 "Manga/Anime WR",
 "Mecha Diamond",
 "Megumin",
 "Mermaid",
 "Merry",
 "Merry & Sweet",
 "Mintsnake",
 "Mirage Of Phantoms TWOH",
 "Mirage of Phantoms",
 "Misaka",
 "Misaka Mikoto",
 "Molted Chariot",
 "Moon of Christmas Present",
 "Mr Juke's Angel",
 "Mr Jukes Angel",
 "Mr Jukes Angels",
 "Mr Pekin",
 "Mr Tentacle",
 "Mr. Joestar",
 "Mr. Jukes Angels",
 "Mr. Pekin",
 "Mr. Tentacles",
 "Ms. Aerosmith",
 "Muffet",
 "NEON ASCENSION CD",
 "Nah I'd Win",
 "Nah Id Win",
 "Nah, I'd Lose",
 "Nah, I'd Stabilize",
 "Nah, I'd Win",
 "Nautilodaunt",
 "Neco Arc",
 "Neo WORLD",
 "Neo World",
 "Neon Ascension",
 "Neon Ascension Diamond",
 "Nerf Jolt",
 "Nocturne",
 "Nonosama Bo",
 "Noob TWOH",
 "ODM Gear",
 "ONE ABOVE ALL",
 "OVA Chariot",
 "OVA Chariot SCR",
 "OVA Emperor",
 "OVA Platinum",
 "OVA Silver Chariot",
 "OVA The World",
 "Old President",
 "One Above All",
 "Overseer CD",
 "PUMPKIN PATCH STONE FREE",
 "Peppermint KCR",
 "Pinky Fingers",
 "Polar President",
 "Pumpkin Patch",
 "Pumpkin Patch SF",
 "Pyro",
 "Pyro MR",
 "Queen Crimson",
 "RETRO THE WORLD: OVER HEAVEN",
 "Retro Scary Monsters",
 "Retro TWOH",
 "Retro The World Over Heaven",
 "Reverse Monsters",
 "Risotto",
 "Risotto Hairs",
 "Risotto's Hair",
 "Rock Unleashed",
 "Rogue Ninja",
 "SCP 049",
 "SCP 049 KQ:BTD",
 "SCP 2521",
 "SCP-049",
 "SCP-049 BTD",
 "SCP-2521",
 "SMTWAU",
 "SOCP MIH",
 "SPTW V2",
 "STW Alternate",
 "SUMO PLATINUM",
 "Sailor",
 "Sailor GB",
 "Sailor S&W",
 "Sakara",
 "Sakura",
 "Sasageyo",
 "Scarlet Queen",
 "Scary Monsters Retro The World",
 "Scary Monsters TWAU",
 "Scary Monsters: Retro The World",
 "Scary Monsters: The World",
 "Scary Monsters: The World Alternate Universe",
 "Shadow Killer Queen",
 "Shadow TW",
 "Shadow TWOH",
 "Shadow The Waifu",
 "Shadow The World",
 "Shadow The World OH",
 "Shadow The World STW",
 "Shadow The World: Alternate",
 "Shadow World",
 "Shadow World STW",
 "Shadow World TWOH",
 "Shanks",
 "Shanks SCR",
 "Sheared Snow Golem",
 "Sheared Snow Golem MR",
 "Shining Ruby",
 "Snake of Christmas Past",
 "Snow Golem",
 "Snow Golem MR",
 "Soft & Starry",
 "Soft and Starry",
 "Sorcerer's Ember",
 "Sorcerer's Red",
 "Spearmint Chariot",
 "Spider-Man",
 "Spirit Bomb Sword",
 "Spunch Bop",
 "SpunchBop",
 "SpunchBop GB",
 "Star Platinum OVA",
 "Star Platinum Stone Ocean",
 "Star Platinum: Stone Ocean",
 "Star Striped Eagle",
 "Star Striped Eagle MR",
 "Star Waifu",
 "Star Waifu: The World",
 "Stone Platinum",
 "Stormy",
 "Stormy WR",
 "Sukuna",
 "Sumo Platinum",
 "Sumo Platinum SPTW",
 "Sumo Platinum: SPTW",
 "Sumo SPTW",
 "Sumo TWOH",
 "Sumo The World",
 "Sumo World",
 "Sweet",
 "TAKOIZU DRAGON",
 "THE WAIFU ALTERNATE UNIVERSE",
 "THE WAIFU V1",
 "TOMB CRYPT TUSK",
 "TRAIN TO HELL",
 "TWAU Over Heaven",
 "TWAU:OH",
 "TWGH:OH",
 "Takoizu Dragon BB",
 "Tentacle Black",
 "Tentacle Purple",
 "Tentacle Yellow",
 "Thanos",
 "Thanos TH",
 "The Big Nut",
 "The Bunny Devil",
 "The Control Devil",
 "The Gifter",
 "The Grinch",
 "The Grinch C-MOON",
 "The Grinch CMOON",
 "The Grinch MIH",
 "The Noob",
 "The Noob Over Heaven",
 "The Nutcracker",
 "The Other Hand",
 "The Plague Doctor",
 "The Waifu",
 "The Waifu Alternate Universe",
 "The Waifu Over Heaven",
 "The Waifu TWOH",
 "The Waifu V2 OH",
 "The Waifu v2",
 "The Waifu: Alternate Universe",
 "The World 2",
 "The World OVA",
 "The World Ultimate",
 "The World Under Hell",
 "The World's Greatest High",
 "The World's Greatest High OH",
 "The World: Greatest High",
 "The World: Ultimate",
 "Tomb Crypt",
 "Tomb Crypt Tusk",
 "Toy Sticky Fingers",
 "Train To Hell",
 "Triangle Guard",
 "Triangle Guard D4C",
 "Triangle Guard D4C LT",
 "Triangle Guard LT",
 "Tsunade",
 "Tsunate",
 "Tusk Dark Determination",
 "Tyrant Crimson",
 "Tyrant Crimson KC",
 "Tyrant Crimson KCR",
 "Tyrant KC",
 "Tyrant KCR",
 "Tākoizu Dragon",
 "Uber Spy",
 "Undead Flare",
 "Undead Hand",
 "Vanilla Ice Cream",
 "Vela Nova",
 "Venom",
 "Vexus Crimson",
 "Vexus KC",
 "Vexus KCR",
 "Vinegar Crimson",
 "Virus Vessel",
 "Volcanic Diamond",
 "Volcanic Spirit Requiem",
 "WISPY CHARIOT",
 "Warhammer Titan",
 "Warhammer Titan WA",
 "Weather Reporter",
 "WeatherSnake",
 "Weathersnake",
 "Wendigo",
 "Whisper",
 "Yuji Itadori",
 "Yuji Itadori SF",
 "Yuki Cmoon",
 "Yuki MIH",
 "Yuki Tsukumo",
 "Yuki Tsukumo C-Moon",
 "Yuki Tsukumo Cmoon",
 "Yuki Tsukumo MIH",
 "Zenitsu",
 "Zenitsu CPAU",
 "Zenitzu",
 "Zeus (GOW)",
 "Zeus (OP)",
 "Zeus GOW",
 "Zeus God of War",
 "Zeus OP",
 "Zeus One Piece",
 "●●|●●●●●|●●|●",
    "Crazy Overseer Requiem",
    "SCP-106",
    "Hollow Ace",
    "The Doorman",
    "Revenant Diamond",
    "Fury Nautilodaunt",
    "Wispy Willow",
    "Helsing's Crossbow",
    "Autumn Vines",
    "Gummy Worm",
    "Smelter Chariot",
    "Pillage & Plunder",
    "O5 Keycard",
    "Xenoraptor",
    "Bride's Requiem",
    "Scary World",
    "Nether Report",
    "Pilgrim Platinum",
    "Roasted Turkey",
    "Electric Turkey",
    "Scarecrow",
}
local questNames={
 "Abbacchio's Partner",
 "Bruno Bucciarati #10",
 "Bruno Bucciarati #16",
 "Bruno Bucciarati #4.",
 "DIO (Quest)",
 "Darius, The Executioner [Cooldown]",
 "Deputy Bertrude",
 "Doppio",
 "Dracula",
 "Enrico Pucci (Diver Down)",
 "Enrico Pucci (Heaven's Plan)",
 "Enya The Hag",
 "Giorno Giovanna #1.",
 "Giorno Giovanna #17 (Final)",
 "Giorno Giovanna #3.",
 "Giorno Giovanna #5",
 "Guido Mista #14-15",
 "Guido Mista #7.",
 "Heaven's Plan Questline",
 "Homeless Man Jill",
 "Jesus",
 "Jotaro",
 "Jotaro Kujo (Weather Report)",
 "Kars",
 "Koichi Hirose #2.",
 "Leone Abbacchio #9",
 "Narancia Ghirga #8.",
 "Officer Sam",
 "Pannacotta Fugo #6.",
 "Prestige Master Rin (SBR Version)",
 "Suno The Arrowsmith",
 "The Arrowsmith (Crazy Diamond Requiem)",
 "Trish Una #11-13",
 "Will Anthonio Zeppeli",
}
local function valid(name)
 return type(name)=='string' and name~='' and name~='None' and #name<=100 and not name:find('%c')
end
local modules=nil
Catalog.Online=OnlineCatalog
function Catalog:Init(all) modules=all; OnlineCatalog:Init(all) end
function Catalog:Destroy() OnlineCatalog:Destroy(); modules=nil end
function Catalog:Names(values,selected)
 local out,seen={},{}
 for _,list in ipairs({values or {},selected or {}}) do
  if type(list)=='table' then
   for _,name in ipairs(list) do
    if valid(name) and not seen[name] then seen[name]=true; out[#out+1]=name end
   end
  end
 end
 table.sort(out); return out
end
local function children(root,limit,visit)
 if not root or type(root.GetChildren)~='function' then return end
 local ok,nodes=pcall(root.GetChildren,root)
 if not ok or type(nodes)~='table' then return end
 for i,node in ipairs(nodes) do if i>limit then break end; visit(node) end
end
local function child(root,name)
 if not root or type(root.FindFirstChild)~='function' then return nil end
 local ok,value=pcall(root.FindFirstChild,root,name); return ok and value or nil
end
function Catalog:GetStandForSkin(skinName)
 return OnlineCatalog:GetStandForSkin(skinName)
end
function Catalog:GetSkins(saved)
 local names=self:Names(skinNames,saved)
 if modules then names=self:Names(names,OnlineCatalog:GetNames()) end
 if modules and modules.StandFarm then
  local ok,value=pcall(modules.StandFarm.GetStatus,modules.StandFarm)
  if ok and value and value.metrics and valid(value.metrics.lastSkin) then names[#names+1]=value.metrics.lastSkin end
 end
 local ok,rs=pcall(function() return game:GetService('ReplicatedStorage') end)
 if ok then
  local budget=256
  for _,parent in ipairs({rs,child(rs,'Objects') or false,child(rs,'Models') or false,child(rs,'Assets') or false}) do
   for _,key in ipairs({'StandSkins','Skins','Shinys','SkinModels','SkinData','SkinNames'}) do
    children(child(parent,key),128,function(node)
     if budget<=0 then return end; budget=budget-1
     if node:IsA('Folder') then
      children(node,64,function(leaf)
       if budget<=0 then return end; budget=budget-1
       local value=leaf.Name
       if leaf:IsA('StringValue') then local ok,v=pcall(function() return leaf.Value end); if ok and valid(v) then value=v end end
       if valid(value) then names[#names+1]=value end
      end)
     else
      local value=node.Name
      if node:IsA('StringValue') then local ok,v=pcall(function() return node.Value end); if ok and valid(v) then value=v end end
      if valid(value) then names[#names+1]=value end
     end
    end)
   end
  end
 end
 return self:Names(names)
end
function Catalog:GetQuests(supported)
 local options=self:Names(supported); local known={}
 for _,name in ipairs(options) do known[name]=true end
 local extras={}
 local function inspect(node)
  local name=node.Name
  if valid(name) and (name:lower():find('lvl',1,true) or name:find('Storyline#',1,true)) then extras[#extras+1]=name end
 end
 local ok,rs=pcall(function() return game:GetService('ReplicatedStorage') end)
 if ok then children(child(rs,'NewDialogue'),128,inspect) end
 children(child(workspace,'Dialogues'),128,inspect)
 if #extras==0 then for _,name in ipairs(questNames) do extras[#extras+1]=name end end
 for _,name in ipairs(self:Names(extras)) do if not known[name] then options[#options+1]='INFO | '..name end end
 return options
end
function Catalog:IsInfo(name) return type(name)=='string' and name:sub(1,7)=='INFO | ' end
Bundle.GameCatalog = Catalog

end

do
-- BEGIN CommunityFeatures.lua; original module body retained.
-- WHITE HUB V5 SILVER - community features (opt-in / fail closed)
-- Independent of Inventory, Merchant Zero Delay, XenonLock and external diagnostic modules.
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local VirtualUser = game:GetService("VirtualUser")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Player = Players.LocalPlayer

local Community = {}
local modules, config, logger
local pilot, afkConnection = nil, nil
local connections = {}
local enabled = true
local function log(level, message)
    if logger then pcall(logger.Write, logger, level, "Community", tostring(message)) end
end
local function disconnect(connection)
    if connection then pcall(function() connection:Disconnect() end) end
end
local function activeWorkers()
    if not config then return true end
    for _, name in ipairs({"FarmEnabled", "EventItemsFarmEnabled", "StandFarmEnabled", "QuestFarmEnabled", "NPCFarmEnabled", "AutoPrestige"}) do
        if config:Get(name) == true then return true, name end
    end
    if modules and modules.Farm and modules.Farm.IsBusy and modules.Farm:IsBusy() then
        return true, "Farm busy"
    end
    if modules and modules.AutoPrestigeRuntime and modules.AutoPrestigeRuntime:IsBusy() then
        return true, "Prestige busy"
    end
    return false
end
local function charParts()
    local c = Player.Character
    local h = c and c:FindFirstChildOfClass("Humanoid")
    local hrp = c and c:FindFirstChild("HumanoidRootPart")
    return c, h, hrp
end
local function probe(text)
    local matches = {}
    for _, root in ipairs({workspace:FindFirstChild("Dialogues"),
        ReplicatedStorage:FindFirstChild("NewDialogue"), ReplicatedStorage:FindFirstChild("Dialogue")}) do
        if root then
            local count = 0
            for _, obj in ipairs(root:GetDescendants()) do
                local n = obj.Name:lower()
                if n:find(text, 1, true) or
                    (text == "halloween" and (n:find("candy",1,true) or n:find("jack",1,true))) then
                    local path = obj:GetFullName()
                    if #path > 180 then path = path:sub(1,180) end
                    matches[#matches+1] = path
                    if #matches >= 12 then return matches end
                end
                count = count + 1
                if count >= 1200 then break end
            end
        end
    end
    return matches
end
local function candyCounts()
    local counts = {["Yellow Candy"]=0, ["Blue Candy"]=0, ["Green Candy"]=0, ["Red Candy"]=0}
    local sources = {Player:FindFirstChild("Backpack"), Player.Character}
    for _,root in ipairs(sources) do
        if root then
            for _,entry in ipairs(root:GetChildren()) do
                if counts[entry.Name]~=nil and entry:IsA("Tool") then
                    counts[entry.Name]=counts[entry.Name]+1
                end
            end
        end
    end
    return counts
end
function Community:ScanCandy()
    local found=candyCounts()
    local messages={}
    for _,name in ipairs({"Yellow Candy","Blue Candy","Green Candy","Red Candy"}) do
        messages[#messages+1]=name..": "..tostring(found[name])
    end
    local summary=table.concat(messages," | ")
    log("INFO", "[Halloween][Inventory] "..summary)
    return true,summary.." (Backpack + equipped only)"
end
function Community:ScanEvent()
    local found=probe("halloween")
    local candy=candyCounts()
    if #found == 0 then
        log("WARN","[Halloween] No loaded Halloween/Jack dialogue found. Exchange will require actual Jack dialogue.")
    else
        log("INFO", "[Halloween] Candidate nodes: " .. table.concat(found, " | "))
    end
    log("INFO",("[Halloween] Candy tools: Yellow=%d Blue=%d Green=%d Red=%d"):format(
        candy["Yellow Candy"],candy["Blue Candy"],candy["Green Candy"],candy["Red Candy"]))
    return #found>0,
        ("Event nodes: %d. Candy found: %d. Interact with Jack, then INSPECT EVENT DIALOGUE."):format(
        #found,candy["Yellow Candy"]+candy["Blue Candy"]+candy["Green Candy"]+candy["Red Candy"])
end
-- Inspect only the currently open game dialogue. We do not press buttons,
-- buy rewards or reveal private arguments; this supplies verified labels for a later release.
function Community:InspectEventDialogue()
    local pg = Player:FindFirstChild("PlayerGui")
    local gui = pg and pg:FindFirstChild("DialogueGui")
    if not gui then return false, "Open Jack's dialogue first, then inspect it." end
    local names = {}
    for _, d in ipairs(gui:GetDescendants()) do
        if d:IsA("TextButton") or d:IsA("TextLabel") then
            local textValue = tostring(d.Text or ""):gsub("[\\r\\n]", " ")
            if #textValue>0 then names[#names+1] = d.Name .. ":" .. textValue:sub(1,110) end
            if #names>=35 then break end
        end
    end
    log("INFO", "[Halloween][Dialogue] "..table.concat(names, " | "))
    -- Option names / visible state are needed to reconstruct the current
    -- event quest dialog safely. No callbacks are invoked by this inspector.
    for _,obj in ipairs(gui:GetDescendants()) do
        if obj.Name:match("^Option%d+$") then
            local labelText={}
            for _,label in ipairs(obj:GetDescendants()) do
                if (label:IsA("TextButton") or label:IsA("TextLabel")) and label.Text~="" then
                    labelText[#labelText+1]=label.Text:sub(1,140)
                end
                if #labelText>=8 then break end
            end
            log("INFO",("[Halloween][Option] %s visible=%s text=%s"):format(
                obj.Name,tostring(obj:IsA("GuiObject") and obj.Visible),
                table.concat(labelText," / ")))
        end
    end
    return true, "Event dialogue inspected (labels logged); no options clicked."
end
-- Read-only Story/NPC analyzer for Auto Prestige diagnosis.
-- Captures streamed quest NPCs, prompts, dialogue definitions and live UI changes.
-- It never fires remotes, clicks options, or changes quest state.
function Community:WatchStoryAnalyzer(seconds)
    if self._storyWatchActive then return false, "Story Analyzer capture is already running." end
    self._storyWatchActive = true
    local duration = math.clamp(tonumber(seconds) or 30, 5, 60)
    local expires = tick() + duration
    local function safePath(obj)
        local ok, path = pcall(function() return obj:GetFullName() end)
        return (ok and path or tostring(obj.Name)):sub(1, 180)
    end
    local function logTree(root, tag, predicate, limit)
        if not root then
            log("INFO", "[StoryAnalyzer]["..tag.."] root missing")
            return
        end
        local count = 0
        for _, obj in ipairs(root:GetDescendants()) do
            if predicate(obj) then
                local detail = obj.ClassName.." "..safePath(obj)
                if obj:IsA("ProximityPrompt") then
                    detail = detail .. (" enabled=%s action=%s object=%s distance=%s"):format(
                        tostring(obj.Enabled), tostring(obj.ActionText), tostring(obj.ObjectText),
                        tostring(obj.MaxActivationDistance))
                end
                local attrs = {}
                for key, value in pairs(obj:GetAttributes()) do
                    attrs[#attrs+1] = tostring(key).."="..tostring(value):sub(1,100)
                    if #attrs >= 8 then break end
                end
                if #attrs > 0 then detail = detail.." attrs={"..table.concat(attrs,",").."}" end
                log("INFO", "[StoryAnalyzer]["..tag.."] "..detail)
                count = count + 1
                if count >= limit then break end
            end
        end
        log("INFO", "[StoryAnalyzer]["..tag.."] listed="..tostring(count))
    end
    log("INFO", "[StoryAnalyzer] Started "..tostring(duration).."s read-only capture. Walk near/interact with Giorno and click dialogue choices normally.")
    local worldDialogues = workspace:FindFirstChild("Dialogues")
    logTree(worldDialogues, "WorldNPC", function(obj)
        return obj:IsA("Model") or obj:IsA("ProximityPrompt") or obj:IsA("ClickDetector")
            or obj:IsA("RemoteEvent") or obj:IsA("RemoteFunction")
    end, 100)
    for _, rootName in ipairs({"NewDialogue", "Dialogue"}) do
        local root = ReplicatedStorage:FindFirstChild(rootName)
        logTree(root, "Definition", function(obj)
            local n = obj.Name:lower()
            return n:find("giorno",1,true) or n:find("storyline",1,true)
                or n:find("dialogue",1,true) or n:find("security",1,true)
                or obj:IsA("ProximityPrompt")
        end, 80)
    end
    local pg = Player:FindFirstChild("PlayerGui")
    local questPanel = pg and pg:FindFirstChild("Quests", true)
    logTree(questPanel, "QuestUI", function(obj)
        return obj:IsA("GuiObject") or obj:IsA("UIListLayout")
            or obj:IsA("StringValue") or obj:IsA("ObjectValue")
    end, 70)
    local lastSignature, captured = nil, 0
    while self._storyWatchActive and enabled and tick() < expires do
        pg = Player:FindFirstChild("PlayerGui")
        local gui = pg and pg:FindFirstChild("DialogueGui")
        local entries = {}
        if gui then
            entries[#entries+1] = "guiEnabled="..tostring(gui:IsA("ScreenGui") and gui.Enabled)
            for _, obj in ipairs(gui:GetDescendants()) do
                if obj:IsA("TextLabel") or obj:IsA("TextButton") or obj:IsA("TextBox") then
                    local textValue = tostring(obj.Text or ""):gsub("[%c]", " "):sub(1,180)
                    if textValue ~= "" then
                        entries[#entries+1] = obj.ClassName..":"..obj.Name
                            ..":visible="..tostring(obj:IsA("GuiObject") and obj.Visible)
                            ..":text="..textValue
                    end
                elseif obj.Name:match("^Option%d+$") and obj:IsA("GuiObject") then
                    entries[#entries+1] = "OPTION:"..obj.Name..":visible="..tostring(obj.Visible)
                end
                if #entries >= 45 then break end
            end
        else
            entries[1] = "DialogueGui closed"
        end
        local currentQuestPanel = pg and pg:FindFirstChild("Quests", true)
        for _, obj in ipairs(currentQuestPanel and currentQuestPanel:GetChildren() or {}) do
            if not obj:IsA("UIListLayout") and not obj:IsA("UIPadding") then
                entries[#entries+1] = "QuestEntry:"..obj.Name
                for _, child in ipairs(obj:GetDescendants()) do
                    if child:IsA("TextLabel") or child:IsA("TextButton") then
                        local t = tostring(child.Text or ""):gsub("[%c]", " "):sub(1,140)
                        if t ~= "" then entries[#entries+1] = "QuestText:"..child.Name.."="..t end
                        if #entries >= 60 then break end
                    end
                end
            end
            if #entries >= 60 then break end
        end
        local signature = table.concat(entries, " | ")
        if signature ~= lastSignature then
            captured = captured + 1
            log("INFO", "[StoryAnalyzer][State "..captured.."] "..signature:sub(1,5000))
            lastSignature = signature
        end
        task.wait(0.25)
    end
    self._storyWatchActive = false
    log("INFO", "[StoryAnalyzer] Finished. Distinct UI states captured="..tostring(captured).."; no remotes fired and no options clicked.")
    return true, "Story capture finished; copy [StoryAnalyzer] lines from Console."
end

-- Timed, read-only discovery recorder. The user clicks Jack's options
-- normally while this watches *only* YBA's DialogueGui; no remote arguments,
-- purchases, or callbacks are fired by this feature.
function Community:WatchEventDialogue(seconds)
    if self._eventWatchActive then return false, "Jack dialogue capture is already running." end
    self._eventWatchActive=true
    local duration=math.clamp(tonumber(seconds) or 30,5,45)
    local expires=tick()+duration
    local lastSignature=nil
    local captured=0
    log("INFO","[Halloween][Watch] Started "..tostring(duration).."s capture. Interact with Jack; open turn-in (Option2) and points shop (Option3) manually.")
    while self._eventWatchActive and enabled and tick()<expires do
        local pg=Player:FindFirstChild("PlayerGui")
        local gui=pg and pg:FindFirstChild("DialogueGui")
        local entries={}
        if gui then
            for _,obj in ipairs(gui:GetDescendants()) do
                if obj.Name:match("^Option%d+$") and obj:IsA("GuiObject") and obj.Visible then
                    local fragments={}
                    for _,d in ipairs(obj:GetDescendants()) do
                        if (d:IsA("TextButton") or d:IsA("TextLabel")) and d.Text~="" then
                            local t=tostring(d.Text):gsub("[%c]"," "):sub(1,145)
                            if not table.find(fragments,t) then
                                fragments[#fragments+1]=t
                            end
                        end
                        if #fragments>=3 then break end
                    end
                    if #fragments>0 then
                        entries[#entries+1]=obj.Name.."="..table.concat(fragments," / ")
                    end
                end
                if #entries>=14 then break end
            end
            -- Reward pages often expose point balances in labels, not options.
            local extra=0
            for _,obj in ipairs(gui:GetDescendants()) do
                if obj:IsA("TextLabel") and obj.Visible then
                    local t=tostring(obj.Text or ""):gsub("[%c]"," "):sub(1,115)
                    local lower=t:lower()
                    if #t>3 and (lower:find("candy",1,true) or lower:find("point",1,true)
                        or lower:find("redeem",1,true) or lower:find("cost",1,true)) then
                        local tag="Info="..t
                        if not table.find(entries,tag) then
                            entries[#entries+1]=tag
                            extra=extra+1
                        end
                    end
                end
                if extra>=7 or #entries>=20 then break end
            end
        end
        table.sort(entries)
        local snapshot=gui and (#entries>0 and table.concat(entries," | ") or "Dialogue open; no visible options yet") or "Dialogue closed"
        if snapshot~=lastSignature then
            captured=captured+1
            log("INFO","[Halloween][Watch] state="..captured.." "..snapshot:sub(1,1800))
            lastSignature=snapshot
        end
        task.wait(0.28)
    end
    self._eventWatchActive=false
    log("INFO","[Halloween][Watch] Finished: "..captured.." distinct dialogue states captured. No purchases or candy turn-ins triggered by scanner.")
    return true, "Captured "..captured.." event dialogue states; copy the Console log."
end

function Community:OpenHalloweenDialogue()
    local dlg = ReplicatedStorage:FindFirstChild("NewDialogue")
    local npc = dlg and dlg:FindFirstChild("Halloween Event")
    local c = Player.Character
    local remote = c and c:FindFirstChild("RemoteEvent")
    if not npc or not remote then return false,"Current Halloween event dialogue is not available." end
    local ok, err = pcall(function() remote:FireServer("PromptTriggered", npc) end)
    if not ok then log("WARN", "[Halloween] "..tostring(err)); return false,"Event dialogue request failed" end
    log("INFO","[Halloween] Opened NPC dialogue only; no candy or money spent.")
    return true,"Halloween dialogue requested. Select an option manually."
end
-- Physics-based Stand Pilot: camera-relative Stand input + a collision-aware body tether.
-- No root CFrame loop, no Anchored body, no CanCollide changes, and no noclip pass.
-- Physics-preserving Stand Pilot. Keep YBA's native StandAttach constraints active;
-- raise only its character-side target so the Stand stays 35 studs above the player.
function Community:StopPilot()
    local state=pilot
    if not state then
        if self._pilotStarting then
            self._pilotStartCancelled=true
            return true,"Pilot activation cancelled."
        end
        return false,"Pilot not running"
    end

    pilot=nil
    for _,key in ipairs({"move","jump","bodyJump","respawn","unsummon","standGone","animation","running","stateChanged"}) do
        disconnect(state[key])
    end

    -- Remove the suspension force before moving the player back to a safe spot.
    if state.bodyFollow and state.bodyFollow.Parent then
        pcall(function() state.bodyFollow:Destroy() end)
    end
    if state.bodyAttachment and state.bodyAttachment.Parent then
        pcall(function() state.bodyAttachment:Destroy() end)
    end

    local currentCharacter=Player.Character==state.char
    local characterAlive=currentCharacter and state.hum and state.hum.Parent and state.hum.Health>0
    if state.hrp and state.hrp.Parent then
        pcall(function()
            if currentCharacter then
                local destination=state.originalBodyCFrame
                local standFrame=characterAlive and state.lastSafeStandCFrame or nil
                if standFrame then
                    local candidate=standFrame+Vector3.new(0,3,0)
                    local distance=(candidate.Position-state.originalBodyCFrame.Position).Magnitude
                    if candidate.Position.Y>(state.safeFloorY or -math.huge) and distance<=5000 then
                        destination=candidate
                    end
                end
                state.hrp.CFrame=destination
                state.hrp.AssemblyLinearVelocity=Vector3.zero
                state.hrp.AssemblyAngularVelocity=Vector3.zero
            end
            state.hrp.Anchored=state.originalBodyAnchored
        end)
    end

    -- Restore player collision/touch and Stand contact/anchoring exactly as captured.
    for part,previous in pairs(state.playerParts or {}) do
        if part and part.Parent then
            pcall(function()
                part.CanCollide=previous.CanCollide
                part.CanTouch=previous.CanTouch
                part.CanQuery=previous.CanQuery
            end)
        end
    end
    for part,previous in pairs(state.standParts or {}) do
        if part and part.Parent then
            pcall(function()
                part.CanCollide=previous.CanCollide
                part.Anchored=previous.Anchored
            end)
        end
    end
    for object,previous in pairs(state.constraints or {}) do
        if object and object.Parent then
            pcall(function() object.Enabled=previous end)
        end
    end

    local standHumanoid=state.controller
    if standHumanoid and standHumanoid.Parent then
        pcall(function()
            standHumanoid.WalkSpeed=state.standWalkSpeed
            standHumanoid.JumpPower=state.standJumpPower
            standHumanoid.JumpHeight=state.standJumpHeight
            standHumanoid.AutoRotate=state.standAutoRotate
            standHumanoid.PlatformStand=state.standPlatformStand
        end)
    end

    if state.focus and state.focus.Parent then
        if state.createdFocus then
            pcall(function() state.focus:Destroy() end)
        else
            pcall(function() state.focus.Value=state.oldFocus end)
        end
    end

    local camera=workspace.CurrentCamera
    if camera and camera==state.camera then
        pcall(function()
            if characterAlive then
                camera.CameraType=state.originalCameraType
                camera.CameraSubject=state.originalSubject
            else
                local current=Player.Character
                local currentHumanoid=current and current:FindFirstChildOfClass("Humanoid")
                camera.CameraType=Enum.CameraType.Custom
                if currentHumanoid then camera.CameraSubject=currentHumanoid end
            end
        end)
    end

    if self._pilotUI and self._pilotUI.SetToggleValue then
        pcall(function() self._pilotUI:SetToggleValue("Stand Pilot",false) end)
    end
    log("INFO","[Pilot] Stopped; suspension tether removed and original player/Stand physics restored.")
    return true,"Stand Pilot OFF. Player and Stand physics restored."
end

function Community:IsPiloting()
    return pilot~=nil or self._pilotStarting==true
end

function Community:StartPilot()
    if pilot or self._pilotStarting then
        return false,"Stand Pilot is already starting or active"
    end
    local busy,name=activeWorkers()
    if busy then return false,"Disable other farms first: "..tostring(name) end

    local c,h,hrp=charParts()
    if not c or not h or not hrp or h.Health<=0 then
        return false,"Character not ready"
    end
    if hrp.Anchored then
        return false,"Player root is already anchored; Pilot will not take movement ownership."
    end

    self._pilotStarting=true
    self._pilotStartCancelled=false
    local function abort(reason)
        self._pilotStarting=false
        self._pilotStartCancelled=false
        return false,reason
    end

    local stand=c:FindFirstChild("StandMorph")
    if not stand then
        local remote=c:FindFirstChild("RemoteEvent")
        if not remote then return abort("No Stand summoned and ToggleStand remote is unavailable.") end
        local requested,requestError=pcall(function()
            remote:FireServer("ToggleStand","Toggle")
        end)
        if not requested then
            return abort("Could not request Stand summon: "..tostring(requestError))
        end
        local waitOk,result=pcall(function() return c:WaitForChild("StandMorph",3) end)
        stand=waitOk and result or nil
    end

    if self._pilotStartCancelled then return abort("Pilot activation cancelled.") end
    if Player.Character~=c then return abort("Character changed while summoning Stand.") end
    if not stand or not stand:IsDescendantOf(c) then
        return abort("Stand did not summon; no character movement was changed.")
    end

    local controller=stand:FindFirstChild("AnimationController")
        or stand:WaitForChild("AnimationController",2)
    if not controller or not controller:IsA("Humanoid") then
        return abort("StandMorph.AnimationController (Humanoid) was not found.")
    end

    local root=stand:FindFirstChild("HumanoidRootPart") or stand.PrimaryPart
    if not root then root=stand:WaitForChild("HumanoidRootPart",2) end
    if not root or not root:IsA("BasePart") or not root:IsDescendantOf(c) then
        return abort("Stand root unavailable; Pilot remains OFF.")
    end
    if root.Anchored then
        return abort("Stand root is already anchored; Pilot will not fight another movement owner.")
    end

    local attach=root:FindFirstChild("StandAttach") or root:WaitForChild("StandAttach",2)
    if not attach then return abort("StandAttach not found; Pilot remains OFF.") end

    local constraints={}
    local alignPositions={}
    local alignOrientations={}
    for _,child in ipairs(attach:GetDescendants()) do
        if child:IsA("AlignPosition") then
            constraints[child]=child.Enabled
            alignPositions[#alignPositions+1]=child
        elseif child:IsA("AlignOrientation") then
            constraints[child]=child.Enabled
            alignOrientations[#alignOrientations+1]=child
        end
    end
    if #alignPositions~=1 or #alignOrientations==0 then
        return abort("Expected native StandAttach AlignPosition and AlignOrientation; Pilot remains OFF.")
    end

    local camera=workspace.CurrentCamera
    if not camera then return abort("Camera not ready.") end

    local bodyOffset=35
    local safeFloorY=workspace.FallenPartsDestroyHeight+80
    if root.Position.Y-bodyOffset<=safeFloorY then
        return abort("Not enough safe vertical space for the 35-stud player tether; Pilot was not started.")
    end

    for _,name in ipairs({"WhiteHubPilotBodyAttachment","WhiteHubPilotBodyFollow"}) do
        if c:FindFirstChild(name,true) then
            return abort("A previous Pilot suspension object remains ("..name.."); reload before retrying.")
        end
    end

    local focus=c:FindFirstChild("FocusCam")
    local createdFocus=false
    local previousFocus=focus and focus.Value or nil
    if not focus then
        focus=Instance.new("ObjectValue")
        focus.Name="FocusCam"
        focus.Parent=c
        createdFocus=true
    end

    local animator=controller:FindFirstChildOfClass("Animator")
        or controller:WaitForChild("Animator",1)
    local animateDriver=stand:FindFirstChild("Animate",true)
    local animationCount=0
    for _,item in ipairs(stand:GetDescendants()) do
        if item:IsA("Animation") then animationCount=animationCount+1 end
    end

    local state={
        char=c,stand=stand,root=root,controller=controller,hrp=hrp,hum=h,
        focus=focus,createdFocus=createdFocus,oldFocus=previousFocus,
        constraints=constraints,playerParts={},standParts={},
        camera=camera,originalCameraType=camera.CameraType,
        originalSubject=camera.CameraSubject,
        originalBodyCFrame=hrp.CFrame,originalBodyAnchored=hrp.Anchored,
        standWalkSpeed=controller.WalkSpeed,
        standJumpPower=controller.JumpPower,
        standJumpHeight=controller.JumpHeight,
        standAutoRotate=controller.AutoRotate,
        standPlatformStand=controller.PlatformStand,
        bodyOffset=bodyOffset,safeFloorY=safeFloorY,
        lastSafeStandCFrame=root.CFrame,
        animator=animator,animateDriver=animateDriver,animationCount=animationCount,
        lastJumpAt=0,walkReported=false,
    }
    pilot=state
    self._pilotStarting=false
    self._pilotStartCancelled=false

    local setupOk,setupError=pcall(function()
        -- Detach the Stand spatially from the underground player. Keep the
        -- constraints' original states in state and restore them on every exit.
        for object in pairs(constraints) do object.Enabled=false end

        -- The player is suspended below the Stand by a strong physics constraint.
        -- It is not anchored or moved by CFrame while Pilot is active.
        for _,part in ipairs(c:GetDescendants()) do
            if part:IsA("BasePart") and not part:IsDescendantOf(stand) then
                state.playerParts[part]={
                    CanCollide=part.CanCollide,
                    CanTouch=part.CanTouch,
                    CanQuery=part.CanQuery,
                }
                part.CanCollide=false
                part.CanTouch=false
                part.CanQuery=false
            end
        end

        -- Make the Stand rig independently physical. Only its lower visible rig
        -- parts become floor-contact parts; root/effects/accessories are excluded.
        local boxCFrame,boxSize=stand:GetBoundingBox()
        local bottomY=boxCFrame.Position.Y-boxSize.Y/2
        local contactLimit=bottomY+math.max(1,boxSize.Y*0.38)
        local contactParts={}
        local lowestPart=nil
        local lowestBottom=math.huge

        local function insideAccessory(part)
            local node=part.Parent
            while node and node~=stand do
                if node:IsA("Accessory") then return true end
                node=node.Parent
            end
            return false
        end

        for _,part in ipairs(stand:GetDescendants()) do
            if part:IsA("BasePart") and not insideAccessory(part) then
                state.standParts[part]={
                    CanCollide=part.CanCollide,
                    Anchored=part.Anchored,
                }
                part.Anchored=false

                if part~=root and part.Transparency<0.95 and part.Size.Magnitude>0.6 then
                    local partBottom=part.Position.Y-part.Size.Y/2
                    if partBottom<lowestBottom then
                        lowestBottom=partBottom
                        lowestPart=part
                    end
                    if partBottom<=contactLimit then
                        contactParts[#contactParts+1]=part
                    end
                end
            end
        end

        if #contactParts==0 and lowestPart then
            contactParts[1]=lowestPart
        end
        if #contactParts==0 then
            error("No visible lower Stand body part was found for ground contact; Pilot refused to fake physical contact.")
        end

        local contactNames={}
        for _,part in ipairs(contactParts) do
            part.CanCollide=true
            contactNames[#contactNames+1]=part.Name.."@"..tostring(part.CollisionGroup)
        end
        for part in pairs(state.standParts) do
            if part~=root and not table.find(contactParts,part) then
                part.CanCollide=false
            elseif part==root then
                part.CanCollide=false
            end
        end

        -- Do not let the player Humanoid fight Stand movement. Its movement input
        -- is still read below and forwarded to the Stand Humanoid.
        controller.PlatformStand=false
        controller.AutoRotate=true
        if controller.WalkSpeed<=0 then
            controller.WalkSpeed=math.max(16,h.WalkSpeed or 16)
        end
        if controller.UseJumpPower then
            if controller.JumpPower<=0 then controller.JumpPower=50 end
        elseif controller.JumpHeight<=0 then
            controller.JumpHeight=7.2
        end

        local bodyAttachment=Instance.new("Attachment")
        bodyAttachment.Name="WhiteHubPilotBodyAttachment"
        bodyAttachment.Position=Vector3.zero
        bodyAttachment.Parent=hrp
        state.bodyAttachment=bodyAttachment

        local follow=Instance.new("AlignPosition")
        follow.Name="WhiteHubPilotBodyFollow"
        follow.Mode=Enum.PositionAlignmentMode.OneAttachment
        follow.Attachment0=bodyAttachment
        follow.ApplyAtCenterOfMass=true
        follow.ReactionForceEnabled=false
        follow.RigidityEnabled=false
        follow.MaxForce=10000000
        follow.MaxVelocity=500
        follow.Responsiveness=100
        pcall(function() follow.ForceLimitMode=Enum.ForceLimitMode.Magnitude end)
        follow.Position=root.Position-Vector3.new(0,bodyOffset,0)
        follow.Parent=hrp
        state.bodyFollow=follow

        focus.Value=controller
        pcall(function() controller:ChangeState(Enum.HumanoidStateType.Running) end)

        local function jumpStand()
            if pilot~=state or not controller.Parent then return end
            local now=os.clock()
            if now-state.lastJumpAt<0.28 then return end
            state.lastJumpAt=now
            pcall(function()
                controller.Jump=true
                controller:ChangeState(Enum.HumanoidStateType.Jumping)
            end)
        end

        state.jump=UIS.JumpRequest:Connect(jumpStand)
        state.bodyJump=h:GetPropertyChangedSignal("Jump"):Connect(function()
            if h.Jump then jumpStand() end
        end)
        state.respawn=Player.CharacterAdded:Connect(function()
            self:StopPilot()
        end)

        local summoned=c:FindFirstChild("SummonedStand")
        if summoned and summoned:IsA("BoolValue") then
            state.unsummon=summoned:GetPropertyChangedSignal("Value"):Connect(function()
                if not summoned.Value then self:StopPilot() end
            end)
        end
        state.standGone=stand.AncestryChanged:Connect(function()
            if pilot==state and not stand:IsDescendantOf(c) then self:StopPilot() end
        end)

        if animator then
            state.animation=animator.AnimationPlayed:Connect(function(track)
                local animation=track and track.Animation
                local animationName=animation and animation.Name or (track and track.Name) or "unknown"
                log("INFO","[Pilot][Animation] Started "..tostring(animationName)..
                    " | id="..tostring(animation and animation.AnimationId or "unknown"))
            end)
        end
        state.running=controller.Running:Connect(function(speed)
            if speed>0.5 and not state.walkReported then
                state.walkReported=true
                log("INFO","[Pilot] Stand controller reports movement speed="..string.format("%.1f",speed))
            elseif speed<=0.1 then
                state.walkReported=false
            end
        end)
        state.stateChanged=controller.StateChanged:Connect(function(_,newState)
            if newState==Enum.HumanoidStateType.Jumping or newState==Enum.HumanoidStateType.Landed then
                log("INFO","[Pilot] Stand state="..tostring(newState))
            end
        end)

        state.move=RunService.Heartbeat:Connect(function()
            if pilot~=state then return end
            if Player.Character~=c or not root:IsDescendantOf(c)
                or not controller:IsDescendantOf(stand)
                or h.Health<=0 or not hrp.Parent
                or not follow.Parent or not follow.Enabled
                or root.Anchored
                or (summoned and summoned:IsA("BoolValue") and not summoned.Value) then
                self:StopPilot()
                return
            end

            local workerBusy,workerName=activeWorkers()
            if workerBusy then
                log("WARN","[Pilot] Movement ownership changed ("..tostring(workerName).."); stopping safely.")
                self:StopPilot()
                return
            end

            local targetPosition=root.Position-Vector3.new(0,bodyOffset,0)
            if targetPosition.Y<=safeFloorY then
                log("WARN","[Pilot] Underground follower reached the safe height limit; stopping before void destruction.")
                self:StopPilot()
                return
            end

            local currentCamera=workspace.CurrentCamera
            if not currentCamera then
                self:StopPilot()
                return
            end

            local moved,moveError=pcall(function()
                local direction=h.MoveDirection
                if direction.Magnitude<0.05 and not UIS.TouchEnabled then
                    local f=Vector3.new(currentCamera.CFrame.LookVector.X,0,currentCamera.CFrame.LookVector.Z)
                    local r=Vector3.new(currentCamera.CFrame.RightVector.X,0,currentCamera.CFrame.RightVector.Z)
                    if f.Magnitude>0.05 and r.Magnitude>0.05 then
                        f=f.Unit
                        r=r.Unit
                        direction=(UIS:IsKeyDown(Enum.KeyCode.W) and f or Vector3.zero)
                            -(UIS:IsKeyDown(Enum.KeyCode.S) and f or Vector3.zero)
                            +(UIS:IsKeyDown(Enum.KeyCode.D) and r or Vector3.zero)
                            -(UIS:IsKeyDown(Enum.KeyCode.A) and r or Vector3.zero)
                    end
                end

                local cameraRelative=currentCamera.CFrame:VectorToObjectSpace(direction)
                controller:Move(cameraRelative,true)
                follow.Position=targetPosition
                state.lastSafeStandCFrame=root.CFrame
            end)
            if not moved and pilot==state then
                log("WARN","[Pilot] Stand movement/suspension update failed; restoring safely: "..tostring(moveError))
                self:StopPilot()
            end
        end)

        state.lastStandContactNames=contactNames
    end)

    if not setupOk then
        if pilot==state then self:StopPilot() end
        self._pilotStarting=false
        return false,"Pilot setup failed; player tether, Stand contacts and original physics were restored: "..tostring(setupError)
    end

    local collidableStandParts=0
    for part in pairs(state.standParts) do
        if part.CanCollide then collidableStandParts=collidableStandParts+1 end
    end
    log("INFO",("[Pilot] Stand ground physics active | floorContactParts=%d | contact=%s | StandRootAnchored=%s | playerSuspension=AlignPosition | playerOffset=%d below Stand | MaxForce=10000000"):format(
        #state.lastStandContactNames,table.concat(state.lastStandContactNames,","),
        tostring(root.Anchored),bodyOffset))
    log("INFO",("[Pilot] Player body floating via AlignPosition | CanCollide/CanTouch/CanQuery disabled on %d parts; Stand movement uses its Humanoid."):format(
        (function() local n=0;for _ in pairs(state.playerParts) do n=n+1 end;return n end)()))
    if not animator then
        log("WARN","[Pilot] Stand has no Animator; native walk/jump animations may not play.")
    elseif not animateDriver and animationCount==0 then
        log("WARN","[Pilot] No Stand Animate driver or Animation objects were found; custom locomotion animation cannot be inferred safely.")
    end
    return true,"Stand Pilot ON: Stand has physical lower-body ground contact; player floats 35 studs below on a strong physics tether."
end

function Community:SetAntiAFK(on)
    if config then config:Set("CommunityAntiAFK", on==true) end
    disconnect(afkConnection);afkConnection=nil
    if on then
        local ok, con=pcall(function()
            return Player.Idled:Connect(function()
                pcall(function()
                    VirtualUser:CaptureController()
                    VirtualUser:ClickButton2(Vector2.new())
                end)
                log("INFO","[Safety] AFK activity requested; kick protection not guaranteed.")
            end)
        end)
        if ok then afkConnection=con else return false,"Anti-AFK not supported by executor" end
    end
    return true,on and "Anti-AFK enabled" or "Anti-AFK disabled"
end
local function button(page, text, callback, UI, style, track)
    local b=Instance.new("TextButton")
    b.Name="CommunityAction"
    b.Size=UDim2.new(1,-4,0,34)
    b.Text=text
    b.Font=Enum.Font.GothamBold
    b.TextSize=12
    b.Parent=page
    style(b,false)
    local connection=b.MouseButton1Click:Connect(function()
        b.Text="WORKING..."
        task.spawn(function()
            local ok, success, message=pcall(callback)
            if not ok then
                log("WARN", "[Action] "..tostring(text)..": "..tostring(success))
            elseif success==false then
                log("WARN", "[Action] "..tostring(text).." refused: "..tostring(message))
            end
            local msg=ok and message or "Action failed; check Console."
            if UI and UI.ShowPopup then UI:ShowPopup(tostring(msg),5) end
            if b and b.Parent then b.Text=text end
        end)
    end)
    if track then track(connection) else table.insert(connections,connection) end
    return b
end
function Community:Build(standPage, questPage, eventsPage, settingsPage, UI, section, style, track)
    self._pilotUI=UI
    section(questPage, "STAND PILOT - BETA")
    self._pilotToggle=UI:AddLabel(questPage, "Stand uses physical lower-body ground contact. Player floats 35 studs below on an AlignPosition tether; Stop/unsummon restores original physics.")
    self._pilotToggle.TextWrapped=true
    UI._buildCommunityPilotToggle(questPage, "Stand Pilot", function(on)
        if on then
            local ok,reason=self:StartPilot()
            if not ok then
                if self._pilotUI then self._pilotUI:SetToggleValue("Stand Pilot", false) end
                UI:ShowPopup(reason,5)
            else
                UI:ShowPopup(reason,4)
            end
        else
            local ok,reason=self:StopPilot()
            UI:ShowPopup(reason,3)
        end
    end)
    section(settingsPage,"AFK / STABILITY")
    button(settingsPage,"TOGGLE ANTI-AFK",function()
        return self:SetAntiAFK(not (config:Get("CommunityAntiAFK")==true))
    end,UI,style,track)
end
-- Historical coordinates from Xenon are used as map presets only. Each
-- destination is validated with a raycast before moving the character.
local teleportPresets={
    {"Newbie Giorno (Spawn)",Vector3.new(1,0,-697)},
    {"Train Station - Front",Vector3.new(-214,0,18)},
    {"Train Station - Back",Vector3.new(-265,-30,-447)},
    {"Arcade",Vector3.new(255,5,-239)},
    {"Pizza Place",Vector3.new(113,6,71)},
    {"Boss Cafe",Vector3.new(-544,-25,-174)},
    {"Diavolo Castle",Vector3.new(1126,116,-129)},
    {"DIO Part 3",Vector3.new(-44,0,-973)},
    {"Jotaro Part 3",Vector3.new(182,-25,578)},
    {"Jotaro Part 6",Vector3.new(784,-42,144)},
    {"Tallest Peak (JOE / Heaven)",Vector3.new(-237,284,305)},
    {"Hamon Trainer",Vector3.new(421,8,-287)},
    {"Boxing Trainer",Vector3.new(281,0,101)},
    {"Pluck Trainer",Vector3.new(125,-27,438)},
    {"Arrowsmith",Vector3.new(-667,16,-299)},
    {"Cosmetics Merchants",Vector3.new(512,2,22)},
    {"Leaky Eye Luca",Vector3.new(-382,0,-711)},
    {"Dracula",Vector3.new(-420,-34,-75)},
    {"Kars",Vector3.new(264,-33,112)},
    {"Homeless Man Jill",Vector3.new(-142,-31,-577)},
    {"Vampire Room",Vector3.new(391,-31,-166)},
    {"Enrico Pucci",Vector3.new(917,34,-17)},
}
local function findWorldPart(inst)
    if not inst or not inst:IsDescendantOf(workspace) then return nil end
    if inst:IsA("BasePart") then return inst end
    -- Prefer the NPC's actual character root over model pivots/roof markers.
    local humanoidRoot=inst:FindFirstChild("HumanoidRootPart",true)
    if humanoidRoot and humanoidRoot:IsA("BasePart") then return humanoidRoot end
    if inst:IsA("Model") and inst.PrimaryPart then return inst.PrimaryPart end
    return inst:FindFirstChildWhichIsA("BasePart",true)
end
-- Resolve interaction landmarks from live NPCs first. No unverified Merchant
-- or seasonal Jack coordinates are embedded in the script.
local function normalizeNPCName(value)
    local normalized=tostring(value or ""):lower()
    normalized=normalized:gsub("%s*%[lvl%.?%s*%d+%+?%]%s*","")
    return normalized:gsub("[^%w]","")
end

local function landmarkMatches(name, landmark)
    local n=normalizeNPCName(name)
    if landmark=="jack" then
        return n=="jackthecauldronspecter" or n=="halloweenevent"
            or (n:find("jack",1,true) and n:find("cauldron",1,true))
    elseif landmark=="merchant" then
        return n=="merchant" or n=="itemmerchant" or n=="itemseller"
            or n=="merchantnpc" or n=="shiftplox"
            or n:find("shiftplox",1,true)~=nil
            or n:find("travelingmerchant",1,true)~=nil
            or n:find("travellingmerchant",1,true)~=nil
    elseif landmark=="arcade" then
        -- Narancia is physically inside the Arcade. Never use the roof pivot.
        return n=="naranciaghirga" or n=="narancia" or n=="thearcade" or n=="arcade" or n=="itemmachine"
    end
    return false
end

local function liveLandmarkPosition(landmark)
    local roots
    if landmark=="arcade" then
        roots={
            workspace:FindFirstChild("Dialogues"),
            workspace:FindFirstChild("Living"),
            workspace:FindFirstChild("NPCs"),
        }
    else
        roots={
            workspace:FindFirstChild("Dialogues"),
            workspace:FindFirstChild("Living"),
            workspace:FindFirstChild("NPCs"),
            workspace:FindFirstChild("Locations"),
            workspace:FindFirstChild("Map"),
        }
    end
    for _,root in ipairs(roots) do
        if root then
            local nodes={root}
            local total=0
            for _,desc in ipairs(root:GetDescendants()) do
                total=total+1
                if total>2200 then break end
                if landmarkMatches(desc.Name,landmark) then nodes[#nodes+1]=desc end
            end
            for _,node in ipairs(nodes) do
                if landmarkMatches(node.Name,landmark) then
                    local part=findWorldPart(node)
                    if not part and node:IsA("ProximityPrompt") then
                        part=findWorldPart(node.Parent)
                    end
                    if part then return part.Position,node:GetFullName() end
                end
            end
        end
    end
    return nil
end

function Community:TeleportToLandmark(landmark,allowEventTrade)
    local label=landmark=="jack" and "Jack, The Cauldron Specter"
        or (landmark=="merchant" and "ShiftPlox / Merchant's Keep"
        or (landmark=="arcade" and "Arcade / Narancia" or tostring(landmark)))
    local live,path=liveLandmarkPosition(landmark)
    if not live then
        log("WARN","[Teleport] No streamed live NPC anchor for "..label.."; no guessed coordinate was used.")
        if landmark=="merchant" then
            return false,"ShiftPlox is not currently streamed. Approach Merchant's Keep, then retry."
        elseif landmark=="arcade" then
            return false,"Narancia's Arcade position is not currently streamed. Approach the Arcade, then retry."
        end
        return false,label.." is not currently streamed."
    end
    log("INFO","[Teleport] Global live anchor for "..label..": "..tostring(path))
    if landmark=="merchant" or landmark=="arcade" then
        -- NPC HumanoidRootPart is at character-root height; TeleportTo raycasts
        -- and validates the floor directly below it (never the roof/model pivot).
        return self:TeleportTo(live,label,false,"floor")
    end
    return self:TeleportTo(live+Vector3.new(4,0,0),label,landmark=="jack" and allowEventTrade)
end
-- StreamingEnabled can leave only 2-3 physical quest NPCs in Workspace.
-- Include the known quest catalogue so the picker is not artificially tiny.
-- Teleporting still requires a real, currently visible NPC position.
local questNamesForTeleport={
    "Officer Sam [Lvl. 1+]",
    "Deputy Bertrude [Lvl. 10+]",
    "Abbacchio's Partner [Lvl 15+]",
    "Homeless Man Jill [Lvl. 15+]",
    "Dracula [Lvl. 20+]",
    "William Zeppeli [Lvl. 25+]",
    "Doppio [Lvl. 30+]",
    "Dio [Lvl. 35+]",
    "Darius, The Executioner [Lvl. 20+]",
    "Kars [Lvl. 30+]",
    "Pucci [Lvl. 40+]",
    "Jotaro (Tallest Peak)",
}
local function liveQuestNames()
    local results, seen={},{}
    local function add(name)
        if type(name)=="string" and name~="" and not seen[name] then
            seen[name]=true
            results[#results+1]=name
        end
    end
    for _,name in ipairs(questNamesForTeleport) do add(name) end
    for _, folder in ipairs({workspace:FindFirstChild("Dialogues"),
        ReplicatedStorage:FindFirstChild("NewDialogue")}) do
        if folder then
            for _,inst in ipairs(folder:GetChildren()) do
                local n=inst.Name
                if n:lower():find("lvl",1,true) or n:lower():find("jotaro",1,true)
                    or n:lower():find("quest",1,true) then add(n) end
            end
        end
    end
    table.sort(results)
    return results
end
local function liveNPCNames()
    local folder=workspace:FindFirstChild("Living")
    local results={}
    local seen={}
    if folder then
        for _, inst in ipairs(folder:GetChildren()) do
            if not Players:FindFirstChild(inst.Name) and inst.Name~=""
                and not seen[inst.Name] and inst:FindFirstChild("HumanoidRootPart") then
                results[#results+1]=inst.Name
                seen[inst.Name]=true
            end
        end
    end
    table.sort(results)
    return results
end
local NPC_TELEPORT_ALIASES={
    jotarotallestpeak={"Jotaro Kujo (6)","Jotaro (6)","Jotaro"},
    pucci={"Enrico Pucci"},
    enricopucci={"Enrico Pucci"},
    enricopuccidiverdown={"Enrico Pucci (Diver Down)","Enrico Pucci"},
    enricopucciheavensplan={"Enrico Pucci (Heaven's Plan)","Enrico Pucci"},
    williamzeppeli={"Zeppeli"},
    isabelle={"Isabelle","Prestige Master Isabelle"},
}
local function findNamedNPC(folder, requestedName)
    if not folder then return nil end
    local wanted=normalizeNPCName(requestedName)
    local candidates={requestedName}
    for _,alias in ipairs(NPC_TELEPORT_ALIASES[wanted] or {}) do
        candidates[#candidates+1]=alias
    end
    for _,candidate in ipairs(candidates) do
        local direct=folder:FindFirstChild(candidate)
        if direct then return direct end
    end
    local wantedSet={[wanted]=true}
    for _,candidate in ipairs(candidates) do
        wantedSet[normalizeNPCName(candidate)]=true
    end
    for _,inst in ipairs(folder:GetChildren()) do
        if wantedSet[normalizeNPCName(inst.Name)] then return inst end
    end
    local scanned=0
    for _,inst in ipairs(folder:GetDescendants()) do
        scanned=scanned+1
        if scanned>1800 then break end
        if wantedSet[normalizeNPCName(inst.Name)] then
            local model=inst:IsA("Model") and inst or inst:FindFirstAncestorOfClass("Model")
            if model then return model end
        end
    end
    return nil
end
local function getNearbyNPCPosition(name, quest)
    local dialogueFolder=workspace:FindFirstChild("Dialogues")
    local livingFolder=workspace:FindFirstChild("Living")
    local firstFolder=quest and dialogueFolder or livingFolder
    local secondFolder=quest and livingFolder or dialogueFolder
    local inst=findNamedNPC(firstFolder,name) or findNamedNPC(secondFolder,name)
    local part=findWorldPart(inst)
    if not part then return nil end
    return part.Position
end
local function standFarmTeleportAuthorized(owner)
    if owner~="StandFarmAutoRequiem" and owner~="StandFarmAutoMIH" then return false end
    if not config or config:Get("StandFarmEnabled")~=true then return false end
    if owner=="StandFarmAutoRequiem" and config:Get("StandFarmAutoRequiem")~=true then return false end
    if owner=="StandFarmAutoMIH" and config:Get("StandFarmAutoMIH")~=true then return false end
    if config:Get("FarmEnabled")==true
        or config:Get("EventItemsFarmEnabled")==true
        or config:Get("QuestFarmEnabled")==true
        or config:Get("NPCFarmEnabled")==true
        or config:Get("AutoPrestige")==true then
        return false
    end

    local standFarm=modules and modules.StandFarm
    if not standFarm or type(standFarm.IsRunning)~="function" then return false end
    local farmOk,farmRunning=pcall(function() return standFarm:IsRunning() end)
    if not farmOk or farmRunning~=true then return false end

    local combat=modules and modules.CombatFarm
    if not combat or type(combat.IsRunning)~="function" then return false end
    local combatOk,combatRunning,combatMode=pcall(function() return combat:IsRunning() end)
    return combatOk and combatRunning==true and combatMode=="StandFarm"
end

function Community:TeleportTo(position, label, allowEventTrade, groundMode, owner)
    if game.PlaceId~=2809202155 then return false,"Teleport destinations are only configured for main YBA." end
    if self._pilotStarting or pilot then
        return false,"Turn off Stand Pilot first."
    end
    local busy,why=activeWorkers()
    local isOwnedStandFarm=standFarmTeleportAuthorized(owner)
    local isOwnedEventTrade=allowEventTrade==true and label=="Jack, The Cauldron Specter"
        and modules and modules.HalloweenExchange and modules.Farm
        and modules.HalloweenExchange:IsBusy()==true
        and modules.Farm.IsHalloweenTradeActive and modules.Farm:IsHalloweenTradeActive()
        and config and (why=="EventItemsFarmEnabled" or why=="FarmEnabled" or why=="Farm busy")
        and ((why=="EventItemsFarmEnabled" and config:Get("EventItemsFarmEnabled")==true
            and config:Get("FarmEnabled")~=true)
          or (why=="FarmEnabled" and config:Get("FarmEnabled")==true
            and config:Get("EventItemsFarmEnabled")~=true)
          or (why=="Farm busy" and config:Get("FarmEnabled")~=true
            and config:Get("EventItemsFarmEnabled")~=true))
        and config:Get("AutoPrestige")~=true
        and config:Get("StandFarmEnabled")~=true
        and config:Get("QuestFarmEnabled")~=true
        and config:Get("NPCFarmEnabled")~=true
    if busy and not isOwnedEventTrade and not isOwnedStandFarm then
        return false,"Stop running farms before teleporting: "..tostring(why)
    end
    local char,hum,hrp=charParts()
    if not char or not hum or not hrp or hum.Health<=0 then
        return false,"Character not ready for teleport."
    end
    if typeof(position)~="Vector3" then return false,"Invalid destination" end
    local params=RaycastParams.new()
    params.FilterType=Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances={char}
    params.IgnoreWater=false
    local floorMode=groundMode=="floor"
    local from=position+Vector3.new(0,floorMode and 1 or 18,0)
    local ray=workspace:Raycast(from,Vector3.new(0,floorMode and -9 or -65,0),params)
    if not ray or ray.Normal.Y<(floorMode and 0.7 or 0.5) or ray.Material==Enum.Material.Water then
        log("WARN","[Teleport] Unsafe or unverified surface: "..tostring(label))
        return false,"No safe ground at "..tostring(label)..". Destination may not be streamed."
    end
    local delta=position.Y-ray.Position.Y
    if floorMode then
        -- The saved point is a character root, usually ~3 studs above ground.
        -- Roofs or floors on a different level fail verification.
        if delta<1 or delta>6 then
            log("WARN","[Teleport] Saved floor mismatch at "..tostring(label)..": delta="..tostring(delta))
            return false,"Saved floor is not loaded or does not match; no teleport performed."
        end
    elseif math.abs(delta)>28 then
        return false,"Destination altitude changed too much; teleport skipped."
    end
    local safe=ray.Position+Vector3.new(0,floorMode and 3.25 or 4.5,0)
    self._lastTeleportPosition=hrp.Position
    local facing=hrp.CFrame.LookVector
    local horizontal=Vector3.new(facing.X,0,facing.Z)
    if horizontal.Magnitude<0.01 then horizontal=Vector3.new(0,0,-1) end
    local ok,err=pcall(function() hrp.CFrame=CFrame.lookAt(safe,safe+horizontal.Unit) end)
    if not ok then
        log("WARN","[Teleport] "..tostring(err))
        return false,"Could not move character."
    end
    log("INFO","[Teleport] Arrived near "..tostring(label))
    return true,"Teleported to "..tostring(label)
end
function Community:TeleportToPreset(label, owner)
    -- Arcade is a multilevel building: never reuse the legacy map-preset raycast.
    if label=="Arcade" then return self:TeleportToLandmark("arcade") end
    for _, row in ipairs(teleportPresets) do
        if row[1]==label then return self:TeleportTo(row[2],label,false,nil,owner) end
    end
    return false,"Place not found"
end
function Community:TeleportToNPC(name, quest, owner)
    if not name or name=="" then return false,"Select an NPC first." end
    local position=getNearbyNPCPosition(name,quest)
    if not position then
        return false,"This NPC has no visible world position. Try the nearby place preset."
    end
    return self:TeleportTo(position+Vector3.new(4,0,0),name,false,nil,owner)
end
function Community:ReturnFromTeleport()
    local pos=self._lastTeleportPosition
    if not pos then return false,"No previous teleport position recorded" end
    return self:TeleportTo(pos,"Previous location")
end
function Community:BuildTeleports(page,UI,section,style,track,dropdown)
    section(page,"QUICK TRAVEL")
    UI:AddLabel(page,"Merchant and Arcade resolve from live NPC anchors; Quest/NPC teleports use live map models. No per-device coordinates are saved.").TextWrapped=true
    button(page,"TELEPORT TO MERCHANT",function()
        return self:TeleportToLandmark("merchant")
    end,UI,style,track)
    button(page,"TELEPORT TO ARCADE",function()
        return self:TeleportToLandmark("arcade")
    end,UI,style,track)
    button(page,"TELEPORT TO HALLOWEEN JACK",function()
        return self:TeleportToLandmark("jack")
    end,UI,style,track)
    section(page,"PLACES / LANDMARKS")
    UI:AddLabel(page,"Presets from older YBA map; destinations require verified ground.").TextWrapped=true
    local places={}
    for _,v in ipairs(teleportPresets) do places[#places+1]=v[1] end
    local selectedPlace=places[1]
    dropdown(page,"Destination",places,function(name) selectedPlace=name end)
    button(page,"TELEPORT TO PLACE",function()
        return self:TeleportToPreset(selectedPlace)
    end,UI,style,track)

    section(page,"QUEST NPCS")
    local quests=liveQuestNames()
    local selectedQuest=quests[1]
    local _,updateQuests=dropdown(page,"Quest NPC",quests,function(name) selectedQuest=name end)
    UI:AddLabel(page, "Quest labels are matched to live NPC names, including level suffixes. Remote NPCs must be streamed in.").TextWrapped=true
    button(page,"TELEPORT TO QUEST NPC",function()
        return self:TeleportToNPC(selectedQuest,true)
    end,UI,style,track)

    section(page,"NPCS / BOSSES")
    local npcNames=liveNPCNames()
    local selectedNPC=npcNames[1]
    local _,updateNPCs=dropdown(page,"Target NPC",npcNames,function(name) selectedNPC=name end)
    button(page,"TELEPORT TO NPC",function()
        return self:TeleportToNPC(selectedNPC,false)
    end,UI,style,track)
    button(page,"REFRESH NPC LISTS",function()
        quests=liveQuestNames()
        npcNames=liveNPCNames()
        selectedQuest=quests[1]
        selectedNPC=npcNames[1]
        updateQuests(quests)
        updateNPCs(npcNames)
        return true,("Found %d quest entries and %d NPCs."):format(#quests,#npcNames)
    end,UI,style,track)
    button(page,"RETURN TO LAST POSITION",function()
        return self:ReturnFromTeleport()
    end,UI,style,track)
end

function Community:Init(all)
    modules,config,logger=all,all.Config,all.RuntimeLog
    if config:Get("CommunityAntiAFK")==true then self:SetAntiAFK(true) end
    log("INFO","Community features opt-in (Stand Pilot / Halloween scanner / AFK). DIO:OH deferred until quest is verified.")
end
function Community:Destroy()
    enabled=false
    self._eventWatchActive=false
    self:StopPilot()
    disconnect(afkConnection);afkConnection=nil
    for _,con in ipairs(connections) do disconnect(con) end
    connections={}
end
Bundle.CommunityFeatures = Community

end

do
-- BEGIN HalloweenExchange.lua; original module body retained.
-- WHITE HUB V5 SILVER - Halloween exchange beta.
-- Explicit opt-in; one action per request; no blind retries or purchases.
-- Independent from Inventory/Merchant, CombatFarm, StandFarm, and external diagnostic modules.
local Players=game:GetService("Players")
local ReplicatedStorage=game:GetService("ReplicatedStorage")
local VirtualInputManager=game:GetService("VirtualInputManager")
local Player=Players.LocalPlayer
local Trade={}
local modules,config,logger
local busy=false
local blockedUntilReload=false
local hiddenDialogue=nil
local hiddenConn=nil
local hiddenOriginallyEnabled=nil
-- The exact GUI opened through verified Jack options; do not close other NPC dialogues.
local activeJackGui=nil
local function restoreJackRendering()
    if hiddenConn then pcall(function() hiddenConn:Disconnect() end);hiddenConn=nil end
    if hiddenDialogue and hiddenDialogue.Parent and hiddenDialogue:IsA("ScreenGui") then
        pcall(function() hiddenDialogue.Enabled=hiddenOriginallyEnabled~=false end)
    end
    hiddenDialogue=nil
    hiddenOriginallyEnabled=nil
end
local boughtThisRuntime=false
local CANDIES={"Yellow Candy","Blue Candy","Green Candy","Red Candy"}
local SHOP={
    ["2026 Halloween Event Items"]={option="Option1",items={
        ["Boxing Blobs (Boxing Gloves Skin)"]={option="Option1",price=60},
        ["Spectral Marrow (Pluck Skin)"]={option="Option2",price=70},
        ["Jack-o-Ball (Steel Ball Skin)"]={option="Option3",price=45},
        ["Sanguine Veil (Umbrella Skin)"]={option="Option4",price=75},
    }},
    ["2022 Halloween Event Items"]={option="Option2",items={
        ["Eye of The Saint's Corpse (Steel Ball Skin)"]={option="Option1",price=45},
        ["Bone Gloves (Boxing Gloves Skin)"]={option="Option2",price=60},
        ["Cursed Scythe (Pluck Skin)"]={option="Option3",price=70},
    }},
    ["2021 Halloween Event Items"]={option="Option3",items={
        ["Stop Sign"]={option="Option1",price=45},
        ["Boxing Claws (Boxing Gloves Skin)"]={option="Option2",price=60},
        ["Scythe (Pluck Skin)"]={option="Option3",price=70},
        ["Random Halloween Cosmetic"]={option="Option4",price=25},
    }},
    ["Normal Items"]={option="Option4",items={
        ["Mysterious Arrow"]={option="Option1",price=2},
        ["Rokakaka"]={option="Option2",price=3},
        ["Rib Cage of The Saint's Corpse"]={option="Option3",price=5},
        ["DIO's Diary"]={option="Option4",price=10},
        ["Green Baby"]={option="Option5",price=15},
        ["Lucky Arrow"]={option="Option6",price=100},
    }},
}
local function log(level,message)
    if logger then pcall(logger.Write,logger,level,"Halloween",tostring(message)) end
end
local function candies()
    local counts,total={},0
    local roots={}
    local backpack=Player:FindFirstChild("Backpack")
    if backpack then roots[#roots+1]=backpack end
    if Player.Character then roots[#roots+1]=Player.Character end
    for _,name in ipairs(CANDIES) do
        local number=0
        for _,root in ipairs(roots) do
            if root then
                for _,tool in ipairs(root:GetChildren()) do
                    if tool:IsA("Tool") and tool.Name==name then number=number+1 end
                end
            end
        end
        counts[name]=number
        total=total+number
    end
    return total,counts
end
function Trade:GetCandyTotal() return candies() end
-- Only explicitly named event/candy point balances qualify; generic skill points do not.
-- Prefer a real event-specific numeric value; never confuse combat or skill points.
local function observedPoints()
    local roots={}
    for _,name in ipairs({"PlayerStats","leaderstats"}) do
        local root=Player:FindFirstChild(name)
        if root then roots[#roots+1]=root end
    end
    for _,root in ipairs(roots) do
        if root then
            for _,entry in ipairs(root:GetDescendants()) do
                local name=entry.Name:lower():gsub("[^%a]","")
                local p=entry.Parent
                local parentName=p and p.Name:lower():gsub("[^%a]","") or ""
                local eventNamed=name:find("halloween",1,true) or name:find("candy",1,true)
                    or name:find("event",1,true) or parentName:find("halloween",1,true)
                    or parentName:find("candy",1,true) or parentName:find("event",1,true)
                local currencyNamed=name:find("point",1,true) or name:find("currency",1,true)
                    or (name=="points" and eventNamed)
                if eventNamed and currencyNamed and
                    (entry:IsA("IntValue") or entry:IsA("NumberValue") or entry:IsA("StringValue")) then
                    local value=tonumber(entry.Value)
                    if value and value>=0 and value==math.floor(value) then
                        return value,entry:GetFullName()
                    end
                end
            end
        end
    end
    return nil
end
function Trade:GetPoints()
    return observedPoints()
end
-- Read-only gate for the user's one-time auto-buy authorization. Being armed
-- does not authorize guessing a balance or repeating an unresolved purchase.
function Trade:AutoBuyReadiness()
    if boughtThisRuntime or blockedUntilReload then return false,"Previous purchase/transaction completed or unresolved" end
    if not config then return false,"Halloween Exchange not initialized" end
    local category=SHOP[config:Get("HalloweenRewardCategory")]
    local selected=tostring(config:Get("HalloweenRewardTarget") or "")
    if not category then return false,"Select a valid Halloween reward category" end
    local price=nil
    for name,item in pairs(category.items) do
        if selected==name.." - "..tostring(item.price).." points" then
            price=item.price
            break
        end
    end
    if not price then return false,"Select a listed reward before enabling Auto Buy" end
    local points=self:GetPoints()
    if points==nil then return false,"Waiting for verified Halloween event points" end
    if points<price then
        return false,("Waiting for event points: %d/%d"):format(points,price)
    end
    return true,("Enough verified points: %d/%d"):format(points,price)
end
function Trade:InspectPoints()
    local found,path=self:GetPoints()
    if found then
        log("INFO","[Balance] Event points="..tostring(found).." source="..tostring(path))
        return true,("Verified event point balance: %d"):format(found)
    end
    local hints={}
    local roots={}
    for _,name in ipairs({"PlayerStats","leaderstats"}) do
        local root=Player:FindFirstChild(name)
        if root then roots[#roots+1]=root end
    end
    for _,root in ipairs(roots) do
        if root then
            local checked=0
            for _,entry in ipairs(root:GetDescendants()) do
                checked=checked+1
                if checked>300 then break end
                local n=tostring(entry.Name):lower()
                if (n:find("halloween",1,true) or n:find("candy",1,true)
                    or n:find("event",1,true) or n:find("point",1,true)) and
                    #hints<12 and (entry:IsA("ValueBase") or entry:IsA("Folder")) then
                    hints[#hints+1]=entry.Name.." ("..entry.ClassName..")"
                end
            end
        end
    end
    log("WARN","[Balance] No verified event-specific numeric points. Candidate stat labels: "..
        (#hints>0 and table.concat(hints,", ") or "none visible"))
    return false,"Event-point balance not verified (details in Console)"
end
local function clean(t)
    return tostring(t or ""):lower():gsub("[%c%p]"," "):gsub("%s+"," "):match("^%s*(.-)%s*$") or ""
end
local function actualVisible(object,gui)
    if not object or not object:IsDescendantOf(gui) then return false end
    local node=object
    while node do
        if node:IsA("GuiObject") and not node.Visible then return false end
        if node:IsA("ScreenGui") and not node.Enabled and node~=hiddenDialogue then return false end
        if node==gui then return true end
        node=node.Parent
    end
    return false
end
local function dialogue()
    local pg=Player:FindFirstChild("PlayerGui")
    local gui=pg and pg:FindFirstChild("DialogueGui")
    if gui and gui:IsA("ScreenGui") and not gui.Enabled and gui~=hiddenDialogue then return nil end
    return gui
end
local function hideJackRendering()
    if not config or config:Get("HalloweenFastDialogue")~=true then return false end
    if type(firesignal)~="function" and type(getconnections)~="function" then
        log("WARN","[Jack] Hidden dialogue unavailable: executor lacks internal click support")
        return false
    end
    local gui=dialogue()
    if not gui or not gui:IsA("ScreenGui") or gui~=Player.PlayerGui:FindFirstChild("DialogueGui") then
        return false
    end
    restoreJackRendering()
    hiddenDialogue=gui
    hiddenOriginallyEnabled=gui.Enabled
    hiddenConn=gui:GetPropertyChangedSignal("Enabled"):Connect(function()
        if hiddenDialogue==gui and gui.Enabled then gui.Enabled=false end
    end)
    gui.Enabled=false
    log("INFO","[Jack] Hidden dialogue active; underlying GUI kept for exact option checks")
    return true
end

-- Only a visible, exactly labelled OptionN is eligible for an automatic click.
local function findOption(wantedOption,wantedText)
    local gui=dialogue()
    if not gui then return nil end
    for _,node in ipairs(gui:GetDescendants()) do
        if node.Name==wantedOption and node:IsA("GuiObject") and actualVisible(node,gui) then
            local fragments={}
            if node:IsA("TextButton") and node.Text~="" then fragments[#fragments+1]=node.Text end
            for _,d in ipairs(node:GetDescendants()) do
                if (d:IsA("TextLabel") or d:IsA("TextButton")) and actualVisible(d,gui)
                    and type(d.Text)=="string" and d.Text~="" then
                    fragments[#fragments+1]=d.Text
                end
            end
            local matches=false
            for _,fragment in ipairs(fragments) do
                if clean(fragment)==clean(wantedText) then matches=true; break end
            end
            if matches then
                local button=node:IsA("GuiButton") and node
                    or node:FindFirstChildWhichIsA("GuiButton",true)
                if button and actualVisible(button,gui) then return button end
            end
        end
    end
    return nil
end
local function awaitOption(option,label,timeout)
    local deadline=tick()+(timeout or 6)
    while tick()<deadline and not blockedUntilReload do
        local candidate=findOption(option,label)
        if candidate then return candidate end
        task.wait(0.12)
    end
    return nil
end
local function clickOnce(button)
    if not button or not button.Parent then return false,"missing button" end
    local signal=button.MouseButton1Click
    if type(getconnections)=="function" then
        local ok,connections=pcall(getconnections,signal)
        if ok and type(connections)=="table" then
            for _,connection in ipairs(connections) do
                local fire,fn,active
                pcall(function() fire=connection.Fire end)
                pcall(function() fn=connection.Function end)
                pcall(function() active=connection.Enabled end)
                if active~=false and (type(fire)=="function" or type(fn)=="function") then
                    -- Dispatch one observed UI callback. Never invoke a guessed remote.
                    if type(fire)=="function" then
                        local dispatched=pcall(function() connection:Fire() end)
                        if dispatched then return true,"bound-connection" end
                    else
                        local dispatched=pcall(fn)
                        if dispatched then return true,"bound-function" end
                    end
                    return false,"bound callback failed"
                end
            end
        end
    end
    if type(firesignal)=="function" then
        local ok=pcall(firesignal,signal)
        if ok then return true,"firesignal" end
    end
    -- No internal callback: restore rendering before the compatibility click.
    if hiddenDialogue then
        log("WARN","[Jack] Internal click unsupported for option; switching back to visible mode")
        restoreJackRendering()
        task.wait()
    end
    if button.AbsoluteSize.X>0 and button.AbsoluteSize.Y>0 then
        local ok=pcall(function()
            local p,z=button.AbsolutePosition,button.AbsoluteSize
            local x,y=p.X+z.X/2,p.Y+z.Y/2
            VirtualInputManager:SendMouseButtonEvent(x,y,0,true,game,0)
            VirtualInputManager:SendMouseButtonEvent(x,y,0,false,game,0)
        end)
        if ok then return true,"rendered-click" end
    end
    return false,"no working click route"
end
local function safeToTrade(source)
    if blockedUntilReload then return false,"Previous Halloween result unresolved; reload to retry" end
    if not config then return false,"Halloween trade not initialized" end
    local auto=source=="event-farm" or source=="farm-checkpoint" or source=="auto-idle"
    if auto then
        if not (modules.Farm and modules.Farm.IsHalloweenTradeActive
            and modules.Farm:IsHalloweenTradeActive()) then
            return false,"Jack automation does not own movement"
        end
        if source=="event-farm" and
            (config:Get("EventItemsFarmEnabled")~=true or config:Get("FarmEnabled")==true) then
            return false,"Event Farm no longer owns collection"
        end
        if source=="farm-checkpoint" and
            (config:Get("FarmEnabled")~=true or config:Get("EventItemsFarmEnabled")==true) then
            return false,"Normal Farm no longer owns safe trade checkpoint"
        end
        if source=="auto-idle" and
            (config:Get("FarmEnabled")==true or config:Get("EventItemsFarmEnabled")==true) then
            return false,"Idle automation no longer has movement ownership"
        end
    else
        if config:Get("EventItemsFarmEnabled") or config:Get("FarmEnabled") then
            return false,"Disable Item Farm / Events Items Farm for manual trading"
        end
    end
    for _,flag in ipairs({"StandFarmEnabled","QuestFarmEnabled","NPCFarmEnabled","AutoPrestige"}) do
        if config:Get(flag)==true then return false,"Another farm is enabled: "..flag end
    end
    if modules.CommunityFeatures and modules.CommunityFeatures.IsPiloting
        and modules.CommunityFeatures:IsPiloting() then return false,"Stand Pilot active" end
    if not auto and modules.Farm and modules.Farm.IsBusy
        and modules.Farm:IsBusy() then return false,"Wait until Farm finishes movement/sale" end
    if modules.AutoPrestigeRuntime and modules.AutoPrestigeRuntime.IsBusy
        and modules.AutoPrestigeRuntime:IsBusy() then return false,"Prestige action pending" end
    return true
end
local JACK_NAMES={
    ["jack, the cauldron specter"]=true,
    ["halloween event"]=true,
}
local function jackPrompt()
    local root=workspace:FindFirstChild("Dialogues")
    if not root then return nil,"Workspace.Dialogues missing" end
    local best,count=nil,0
    -- Only prompts physically parented under a verified Jack/Halloween NPC.
    for _,obj in ipairs(root:GetDescendants()) do
        if obj:IsA("ProximityPrompt") then
            local parent=obj.Parent
            local isJack=false
            while parent and parent~=root do
                if JACK_NAMES[parent.Name:lower()] then isJack=true;break end
                parent=parent.Parent
            end
            if isJack then
                count=count+1
                best=obj
            end
        end
    end
    if count==1 then return best,best:GetFullName() end
    return nil,count>1 and ("ambiguous Jack prompts: "..tostring(count))
        or "Jack ProximityPrompt not currently streamed"
end
local function findDefinition()
    for _,rootName in ipairs({"NewDialogue","Dialogue"}) do
        local root=ReplicatedStorage:FindFirstChild(rootName)
        if root then
            for _,npcName in ipairs({"Jack, The Cauldron Specter","Halloween Event"}) do
                local target=root:FindFirstChild(npcName)
                if target then return target,target:GetFullName() end
            end
        end
    end
    return nil
end
local function waitForJackOptions(timeout)
    local deadline=tick()+timeout
    while tick()<deadline do
        if findOption("Option2","I want to turn in my candy.")
            and findOption("Option3","I want to use my points!") then
            return true
        end
        task.wait(0.12)
    end
    return false
end
local function openJack()
    -- Wait until previous dialogues finish, but do not overwrite other NPC conversations.
    local deadline=tick()+3
    while dialogue() and tick()<deadline do task.wait(0.12) end
    if dialogue() then return false,"Close any existing dialogue before using Jack" end
    restoreJackRendering()
    local prompt,path=jackPrompt()
    if prompt and type(fireproximityprompt)=="function" then
        log("INFO","[Jack] Opening via live ProximityPrompt: "..path)
        local ok,err=pcall(fireproximityprompt,prompt)
        if ok and waitForJackOptions(4.5) then
            activeJackGui=dialogue()
            hideJackRendering()
            return true,"Live Jack prompt confirmed"
        end
        -- A prompt that failed to open might be out of streaming/range.
        log("WARN","[Jack] Live prompt did not reveal expected options; checking exact dialogue definition")
        if dialogue() then return false,"Jack dialogue opened with unexpected options; no action sent" end
    end
    local definition,definitionPath=findDefinition()
    local char=Player.Character
    local remote=char and char:FindFirstChild("RemoteEvent")
    if not definition or not remote then
        local reason=not definition and "matching Jack definition missing" or "character RemoteEvent missing"
        log("WARN","[Jack] "..tostring(path or "no live prompt").."; "..reason)
        return false,"Jack dialogue not opened ("..reason.."); no candy spent"
    end
    log("INFO","[Jack] Opening via exact definition: "..definitionPath)
    local ok,err=pcall(function() remote:FireServer("PromptTriggered",definition) end)
    if not ok then
        log("WARN","[Jack] PromptTriggered failed: "..tostring(err))
        return false,"Jack dialogue request failed"
    end
    if waitForJackOptions(5) then
        activeJackGui=dialogue()
        hideJackRendering()
        return true,"Jack dialogue confirmed"
    end
    return false,"Jack did not show verified Turn-In/Shop options; no candy spent"
end
-- Jack's post-turn-in message is an ordinary CLICK TO CONTINUE page,
-- not an OptionN. The candy deduction is already confirmed at this point.
-- Only advance the exact GUI that our own openJack() recognized, and only on
-- the verified "You now have N points" result. No speculative purchases or
-- remote actions; bounded attempts prevent a stuck hidden dialogue.
-- Resolve the final Jack result using the candy deduction ALREADY verified
-- by TurnInCandy, not the visibility of a typewriter TextLabel. During the
-- Invisible Jack mode the ScreenGui is disabled and the visible() predicate
-- can suppress the terminal string even while the final dialogue exists.
-- Never guess the next dialogue option or create a purchase request.
local function jackFinalPageState(owned)
    local textVerified=false
    for _,node in ipairs(owned:GetDescendants()) do
        if (node:IsA("TextLabel") or node:IsA("TextButton")
            or node:IsA("TextBox")) and type(node.Text)=="string" then
            local t=clean(node.Text)
            if t:find("you now have",1,true) and t:find("point",1,true) then
                textVerified=true
                break
            end
        end
    end
    -- An option is never a confirmation page. Its actions could spend points;
    -- do not call any continuation callback while real options are active.
    local choices=owned:FindFirstChild("Options",true)
    if choices then
        for _,node in ipairs(choices:GetDescendants()) do
            if node:IsA("GuiButton") and actualVisible(node,owned) then
                return false,textVerified,nil,"visible options still active"
            end
        end
    end
    local control=owned:FindFirstChild("ClickContinue",true)
    local button=control and (control:IsA("GuiButton") and control
        or control:FindFirstChildWhichIsA("GuiButton",true))
    return button~=nil,textVerified,button,
        control and (button and "continue ready" or "continue is not a GuiButton")
            or "continue control missing"
end

local function closeConfirmedJackTurnInResult()
    local owned=activeJackGui
    if not owned then return false,"Jack dialogue identity missing" end
    local pg=Player:FindFirstChild("PlayerGui")
    local started=tick()
    local deadline=started+5.5
    local attempts=0
    local revealed=false
    local sawText=false
    local status="result not ready"
    -- TurnInCandy only invokes this after detecting inventory candy decrease.
    -- Wait briefly for the YBA dialogue to leave Option2 and show Continue.
    while tick()<deadline do
        local current=pg and pg:FindFirstChild("DialogueGui")
        if not current or not owned.Parent then
            log("INFO","[TurnIn][Close] Jack dialogue closed after "..tostring(attempts).." Continue dispatch(es)")
            return true,"closed"
        end
        if current~=owned then return false,"Jack dialogue replaced before cleanup" end
        local ready,terminal,button,reason=jackFinalPageState(owned)
        sawText=sawText or terminal
        status=reason
        local elapsed=tick()-started
        if not revealed and hiddenDialogue==owned and elapsed>=0.65
            and (not ready or not terminal) then
            -- Fallback only for the verified Jack dialogue. Some YBA clients
            -- suspend text/typewriter updates while ScreenGui.Enabled=false.
            restoreJackRendering()
            revealed=true
            log("INFO","[TurnIn][Close] Temporarily restored final Jack page for Continue recovery")
        end
        if ready and (terminal or elapsed>=0.55) then
            if attempts>=4 then break end
            local clicked,route=clickOnce(button)
            if not clicked then
                status="Continue dispatch failed: "..tostring(route)
                if not revealed and hiddenDialogue==owned then
                    restoreJackRendering()
                    revealed=true
                    task.wait(0.12)
                else
                    break
                end
            else
                attempts=attempts+1
                log("INFO",("[TurnIn][Close] Continue dispatched %d/4 via %s (pointsText=%s)"):
                    format(attempts,tostring(route),tostring(terminal)))
                local untilTime=math.min(deadline,tick()+0.65)
                while tick()<untilTime do
                    if not owned.Parent or not pg or pg:FindFirstChild("DialogueGui")~=owned then
                        log("INFO","[TurnIn][Close] Final Jack result dismissed")
                        return true,"closed"
                    end
                    task.wait(0.07)
                end
            end
        else
            task.wait(0.10)
        end
    end
    log("WARN",("[TurnIn][Close] Could not close final GUI; attempts=%d pointsText=%s lastState=%s"):
        format(attempts,tostring(sawText),tostring(status)))
    return false,"Jack final Continue unresolved ("..tostring(status)..")"
end

local function action(source,job,operation)
    if busy then return false,"Another Halloween transaction is pending" end
    local allowed,reason=safeToTrade(source)
    if not allowed then return false,reason end
    busy=true
    activeJackGui=nil
    local original,character,hrp=nil,nil,nil
    if source=="event-farm" or source=="farm-checkpoint" or source=="auto-idle" then
        character=Player.Character
        hrp=character and character:FindFirstChild("HumanoidRootPart")
        if not hrp then busy=false;return false,"Player root not available for Jack trip" end
        original=hrp.CFrame
        local moved,moveReason=modules.CommunityFeatures:TeleportToLandmark("jack",true)
        if not moved then
            busy=false
            log("WARN","[Jack] Automatic transaction could not reach Jack: "..tostring(moveReason))
            return false,"Unable to reach Jack for automatic trade; "..tostring(moveReason)
        end
        log("INFO","[Jack] Automatic exchange visited live Jack location; returning after transaction.")
        task.wait(0.35)
    end
    local ok,success,message=pcall(job)
    local stuckResult=false
    if ok and success and operation=="turn-in" then
        local closed,why=closeConfirmedJackTurnInResult()
        if not closed then
            blockedUntilReload=true
            stuckResult=true
            log("WARN","[TurnIn][Close] "..tostring(why)..
                "; candy delivery confirmed, further Jack automation blocked")
            message=tostring(message).."; final Jack dialogue still open: close it manually"
        end
    end
    -- Restore rendering only after attempting the verified final Continue.
    -- If cleanup fails, show the GUI so the user can manually dismiss it.
    restoreJackRendering()
    activeJackGui=nil
    if original and not stuckResult then
        local restored=Player.Character==character and hrp and hrp.Parent
            and modules.Movement and modules.Movement:Teleport(original)
        if not restored then
            blockedUntilReload=true
            log("WARN","[Jack] Return to original Safe Spot failed; automatic retries blocked.")
            success=false
            message="Jack transaction ended but character could not be restored; stop auto trade"
        else
            log("INFO","[Jack] Character restored to previous Event Farm position.")
        end
    end
    if stuckResult then
        log("WARN","[TurnIn][Close] Stayed near Jack for manual dialogue recovery")
    end
    busy=false
    if not ok then log("WARN","[Trade] "..tostring(success));return false,"Halloween transaction failed; check Console" end
    return success,message
end
function Trade:TurnInCandy(source)
    return action(source,function()
        local before=candies()
        if before<=0 then return false,"No event candy in Backpack/Character" end
        local beforePoints=self:GetPoints()
        local opened,info=openJack()
        if not opened then return false,info end
        local choice=awaitOption("Option2","I want to turn in my candy.",6)
        if not choice then return false,"Expected Jack Option2 not visible; no candy submitted" end
        local clicked,route=clickOnce(choice)
        if not clicked then return false,route end
        log("INFO",("[TurnIn] Option2 dispatched via %s; candy before=%d; points before=%s"):format(
            route,before,tostring(beforePoints)))
        local deadline=tick()+7
        local reduction=0
        while tick()<deadline do
            local after=candies()
            local points=self:GetPoints()
            if after<before then reduction=math.max(reduction,before-after) end
            if reduction>0 and (not beforePoints or not points or points>beforePoints) then
                local pointsNote=(beforePoints and points)
                    and ("; points "..tostring(beforePoints).." -> "..tostring(points))
                    or "; event-point counter not exposed"
                log("INFO",("[TurnIn] Inventory decreased by %d candy%s"):format(reduction,pointsNote))
                return true,"Candy count decreased by "..reduction..pointsNote
            end
            task.wait(0.16)
        end
        if reduction>0 then
            blockedUntilReload=true
            log("WARN","[TurnIn] Candy decreased but event point balance did not rise within 7s.")
            return false,"Candy decreased but points did not increase; inspect event currency before retrying"
        end
        blockedUntilReload=true
        log("WARN","[TurnIn] Option2 submitted but inventory not reduced; retry blocked.")
        return false,"Turn-In result unresolved; no automatic retry this runtime"
    end,"turn-in")
end
function Trade:BuySelectedReward(source)
    return action(source,function()
        if boughtThisRuntime then return false,"Only one purchase attempt per runtime (reload for another)" end
        local catName=config:Get("HalloweenRewardCategory")
        local itemSelection=tostring(config:Get("HalloweenRewardTarget") or "")
        local category=SHOP[catName]
        if not category then return false,"Choose a valid Halloween category" end
        local chosen,price,label
        for name,entry in pairs(category.items) do
            local full=name.." - "..tostring(entry.price).." points"
            if itemSelection==full then chosen=entry;price=entry.price;label=name;break end
        end
        if not chosen then return false,"Choose a reward from the verified preview first" end
        local points,path=self:GetPoints()
        if not points then
            log("WARN","[Buy] No verified Halloween point balance; abort before selecting an item")
            self:InspectPoints()
            return false,"Halloween point balance not exposed; purchase locked, no points spent"
        end
        if points<price then return false,("Not enough event points: %d/%d"):format(points,price) end
        local opened,info=openJack()
        if not opened then return false,info end
        local root=awaitOption("Option3","I want to use my points!",6)
        if not root then return false,"Shop Option3 not confirmed" end
        local selected,route=clickOnce(root)
        if not selected then return false,route end
        local catChoice=awaitOption(category.option,catName,6)
        if not catChoice then return false,"Category not confirmed; stopped without buying" end
        selected,route=clickOnce(catChoice)
        if not selected then return false,route end
        local itemChoice=awaitOption(chosen.option,label.." - "..tostring(price),6)
        if not itemChoice then return false,"Reward/price page changed; stopped without buying" end
        local currentPoints=self:GetPoints()
        if currentPoints~=points then return false,"Point balance changed during navigation; purchase cancelled" end
        -- This may spend points immediately. One explicit action; never press
        -- unknown confirmation screens and never retry an uncertain transaction.
        boughtThisRuntime=true
        selected,route=clickOnce(itemChoice)
        if not selected then
            blockedUntilReload=true
            return false,"Purchase callback failed; retry locked for this runtime"
        end
        log("INFO",("[Buy] Requested once: %s for %d points via %s"):format(label,price,route))
        local deadline=tick()+6
        while tick()<deadline do
            local after=self:GetPoints()
            if after and after<=points-price then
                log("INFO",("[Buy] Point deduction confirmed: %s -> %s, reward=%s"):format(points,after,label))
                return true,"Purchased "..label.."; point deduction confirmed"
            end
            task.wait(0.2)
        end
        blockedUntilReload=true
        log("WARN","[Buy] Item selection sent, but point deduction not verified. No retry or confirmation click.")
        return false,"Purchase result unresolved. Check inventory/points manually; no retry this runtime"
    end)
end
function Trade:IsBusy() return busy end
function Trade:Init(all)
    modules,config,logger=all,all.Config,all.RuntimeLog
    log("INFO","Halloween Exchange beta loaded; optional Turn-In and guarded one-shot Buy.")
end
function Trade:Destroy()
    restoreJackRendering()
    activeJackGui=nil
    blockedUntilReload=true
    config=nil
end
Bundle.HalloweenExchange = Trade

end

return Bundle
,'')
     if standName~='' and #standName<=100 then standByListId[list.id]=standName end
    end
   end
   if next(standByListId)==nil then error('no skin lists') end
   local cards=read('cards?fields=name,idList&limit=1000'); local titles,map={},{}
   if type(cards)~='table' or #cards>1000 then error('invalid cards') end
   for _,card in ipairs(cards) do
    local standName=type(card)=='table' and standByListId[card.idList]
    if standName and type(card.name)=='string' and card.name~='' then
     titles[#titles+1]=card.name
     map[card.name]=standName
    end
   end
   local clean=checked(titles); local cleanMap=checkedStandMap(map)
   if not clean or #clean==0 or not cleanMap or next(cleanMap)==nil then error('invalid skin/stand mapping') end
   return clean,cleanMap
  end)
  busy=false
  if token~=epoch or modules~=owner then return end
  if ok and alive() then
   names=result; skinStandByName=standMap; state='trello'
   if owner.Config then
    pcall(owner.Config.Set,owner.Config,'SkinCatalogCache',{
     schema=2,board='ROfFdASc',time=os.time(),names=names,standMap=skinStandByName
    })
   end
   log('Skin catalog updated automatically: '..tostring(#names)..' Trello names with explicit Stand ownership')
  else state='offline'; log('Skin catalog online refresh unavailable; local/fixed names retained; skin-to-Stand mapping unavailable') end
 end)
 return true
end
function Refresh:Init(all)
 epoch=epoch+1; modules=all; names={}; state='fallback'
 local cache=all.Config and all.Config:Get('SkinCatalogCache')
 local clean=type(cache)=='table' and cache.schema==1 and cache.board=='ROfFdASc' and checked(cache.names)
 local fresh=clean and type(cache.time)=='number' and cache.time<=os.time()+60 and os.time()-cache.time<TTL
 if clean then names=clean; state='cache' end
 if not fresh then self:Refresh() end
 local token=epoch
 local function scheduled()
  if token~=epoch or not modules then return end
  self:Refresh(); task.delay(TTL,scheduled)
 end
 task.delay(TTL,scheduled)
end
return Refresh

end)()
-- END OnlineCatalog

-- Facts-only Trello titles + owner-authorized Xenon name fallback, 2026-10-12.
-- No remote code, module require, HTTP at runtime or objective inference.
local Catalog={}
local skinNames={
 "..|.....|..|.",
 "ARHCP",
 "Aang",
 "Aang WR",
 "Ace",
 "Ace MR",
 "Action-Figure Platinum",
 "Actually Red Hot Chili Pepper",
 "Aero OH",
 "Aerosleigh",
 "Aerosmith Over Heaven",
 "All-Starsnake",
 "Alternate",
 "Anime WR",
 "Anti Umbral",
 "Anti-Umbral",
 "Arlong",
 "Arlong TW",
 "Arlong TWOH",
 "Astral Enigma",
 "Asuna",
 "BIBLICALY ACCURATE GE",
 "BLADE OF EXILE",
 "Baseball Platinum",
 "Bell Pepper",
 "Bell Pepper AU",
 "Bell Peppers",
 "Biblically Accurate Experience",
 "Bites The Ice",
 "Blade Of The Exile",
 "Blade of The Exile",
 "Bloodthirster",
 "Bloodthirster Anubis",
 "Bondrewd",
 "Booette",
 "Booette STW",
 "Bubblegum Diver Down",
 "Buggy D. Clown",
 "CHROMO TH",
 "CURSED AEROSMITH",
 "Candy Cane World",
 "Casull",
 "Charged Creeper Queen",
 "Charmy Green",
 "Chopper",
 "Chromo",
 "Chromo Hando",
 "Comic Venom",
 "Comic Venom Spider-Man",
 "Cornsake",
 "Cornsnake",
 "Cracked WORLD",
 "Cracked World",
 "Crazy Idol",
 "Crazy Idol Requiem",
 "Crazy Overseer",
 "Crazy Overseer CD",
 "Crazy Ruby",
 "Crazy Sapphire Requiem",
 "Cream Nog",
 "Creeper Queen",
 "Crimson Mist",
 "Cthulhu",
 "Cursed Aero Platinum",
 "Cursed Areosmith",
 "D4She",
 "DARK DETERMINATION TUSK",
 "DEVIL'S MOON",
 "DIGITAL SPTW",
 "Dark Determination",
 "Dead Experience",
 "Deadeye Drifter",
 "Deep Sea Diver",
 "Deimos Crimson",
 "Deimos Queen",
 "Deimos Snake",
 "Devil MIH",
 "Devil Moon",
 "Devil Pepper",
 "Devil Snake",
 "Devil4C",
 "Devil4c",
 "Diamondhead",
 "Digital Platinum",
 "Digital Star Platinum",
 "Diva Down",
 "Doing Well",
 "Doodelbop",
 "Doodle Bop",
 "DoodleBop",
 "ELDRITCH HG",
 "Eldritch Green",
 "Eldritch Hierophant",
 "Elf Pistol",
 "Elf Pistols",
 "Elizabeth Liones",
 "Elucidator & Dark Repulser",
 "Emperor",
 "Emperor OVA",
 "FEMALE HANDO",
 "FESTIVE PLATINUM",
 "FESTIVE SPTW",
 "FESTIVE THE WORLD",
 "FROSTBITE",
 "Female Hando",
 "Female The Hand",
 "Festive Free",
 "Festive Platinum",
 "Festive Platinum SPTW",
 "Festive Star Platinum",
 "Festive TWOH",
 "Festive World",
 "Forged By Hell",
 "Forged in Hell",
 "Frost HG",
 "FrostBite",
 "Frostbite KQ",
 "Frostbite KQ BTD",
 "Frozone",
 "Fused Zamasu",
 "Ghost Chariot",
 "Ghost Chariot Requiem",
 "Ghost Face",
 "Ghost TWOH",
 "Ghost The World",
 "Ghost World",
 "Ghost World TWOH",
 "Ghostface",
 "Ghostface SCR",
 "Gilded Diamond",
 "Glacier Trackstar",
 "Glock - 18 | Fade",
 "Glock-18",
 "Glock-18 Fade",
 "Go/Jo",
 "Goku Black",
 "Goku Black KCR",
 "Gold & Wet",
 "Gold Platinum",
 "Golden & Wet",
 "Golden Freiza",
 "Golden Frieza",
 "Golden Retribution",
 "Grim Reaper",
 "Grim Reaper KCR",
 "HEAVEN'S ACT 4",
 "HORSEMAN OF HEAVEN",
 "Haunted Jack-O-Platinum",
 "Haunted Jack-O-Platinum: The World",
 "Headhunter",
 "Heaven ACT 4",
 "Heaven Act 4",
 "Heaven Spirit",
 "Hexed Spirit Requiem",
 "Hidden Leaf Hero",
 "Hidden Leaf Hero LOVE TRAIN",
 "Hierophant Frost",
 "Holiday Tangle",
 "Holly's Sickness",
 "Horseman of Heaven",
 "Horsemen Of Heaven",
 "Ice Cold Chili Pepper",
 "Ice Cold Chili Pepper AU",
 "Ice Cold Chili Peppers",
 "Ice Cold Peppers",
 "Jack-O-Platinum",
 "Jack-O-Platinum SPTW",
 "Jack-o-Platinum",
 "Jacko SP",
 "Jacko SPTW",
 "Jade Peace",
 "Jade Serenity",
 "Jaguar Platinum",
 "Jester Crimson",
 "Joe Poopoo",
 "Joe Priduhh",
 "Joe's Poop",
 "Joe's Pride",
 "KING OF THE END (KCR)",
 "KING PEPPERMINT",
 "Kanshou & Bakuya",
 "Kars",
 "Kars Hair",
 "Kars Har",
 "Kars' hair",
 "Kikoku",
 "Killer Queen BTI",
 "Killer Queen: Bites The Ice",
 "Killer Queen: Bites the Ice",
 "Killer Reveal",
 "Killua",
 "Killua CPAU",
 "King Crampus",
 "King Krampus",
 "King Peppermint",
 "King of The End",
 "Korra",
 "Korra WR",
 "Krampus KCR",
 "LIGHTBRINGER",
 "LORD BOROS",
 "Light Bringer",
 "Linked Sword",
 "Linked Sword Anubis",
 "Lord Boros",
 "Lord Boros GER",
 "Luffy Gear 4",
 "Luffy Platinum",
 "MADE IN CHRISTMAS FUTURE",
 "MCU Spider-Man",
 "MIRAGE OF PHANTOMS",
 "MR JOESTAR",
 "Made in Christmas Future",
 "Made in Christmas Future MIH",
 "Made in Pibble",
 "Magellan",
 "Magician's Red Over Heaven",
 "Magician's Red: Over Heaven",
 "Magicians Red Over Heaven",
 "Manga Crimson",
 "Manga Diver Down",
 "Manga WR",
 "Manga/Anime WR",
 "Mecha Diamond",
 "Megumin",
 "Mermaid",
 "Merry",
 "Merry & Sweet",
 "Mintsnake",
 "Mirage Of Phantoms TWOH",
 "Mirage of Phantoms",
 "Misaka",
 "Misaka Mikoto",
 "Molted Chariot",
 "Moon of Christmas Present",
 "Mr Juke's Angel",
 "Mr Jukes Angel",
 "Mr Jukes Angels",
 "Mr Pekin",
 "Mr Tentacle",
 "Mr. Joestar",
 "Mr. Jukes Angels",
 "Mr. Pekin",
 "Mr. Tentacles",
 "Ms. Aerosmith",
 "Muffet",
 "NEON ASCENSION CD",
 "Nah I'd Win",
 "Nah Id Win",
 "Nah, I'd Lose",
 "Nah, I'd Stabilize",
 "Nah, I'd Win",
 "Nautilodaunt",
 "Neco Arc",
 "Neo WORLD",
 "Neo World",
 "Neon Ascension",
 "Neon Ascension Diamond",
 "Nerf Jolt",
 "Nocturne",
 "Nonosama Bo",
 "Noob TWOH",
 "ODM Gear",
 "ONE ABOVE ALL",
 "OVA Chariot",
 "OVA Chariot SCR",
 "OVA Emperor",
 "OVA Platinum",
 "OVA Silver Chariot",
 "OVA The World",
 "Old President",
 "One Above All",
 "Overseer CD",
 "PUMPKIN PATCH STONE FREE",
 "Peppermint KCR",
 "Pinky Fingers",
 "Polar President",
 "Pumpkin Patch",
 "Pumpkin Patch SF",
 "Pyro",
 "Pyro MR",
 "Queen Crimson",
 "RETRO THE WORLD: OVER HEAVEN",
 "Retro Scary Monsters",
 "Retro TWOH",
 "Retro The World Over Heaven",
 "Reverse Monsters",
 "Risotto",
 "Risotto Hairs",
 "Risotto's Hair",
 "Rock Unleashed",
 "Rogue Ninja",
 "SCP 049",
 "SCP 049 KQ:BTD",
 "SCP 2521",
 "SCP-049",
 "SCP-049 BTD",
 "SCP-2521",
 "SMTWAU",
 "SOCP MIH",
 "SPTW V2",
 "STW Alternate",
 "SUMO PLATINUM",
 "Sailor",
 "Sailor GB",
 "Sailor S&W",
 "Sakara",
 "Sakura",
 "Sasageyo",
 "Scarlet Queen",
 "Scary Monsters Retro The World",
 "Scary Monsters TWAU",
 "Scary Monsters: Retro The World",
 "Scary Monsters: The World",
 "Scary Monsters: The World Alternate Universe",
 "Shadow Killer Queen",
 "Shadow TW",
 "Shadow TWOH",
 "Shadow The Waifu",
 "Shadow The World",
 "Shadow The World OH",
 "Shadow The World STW",
 "Shadow The World: Alternate",
 "Shadow World",
 "Shadow World STW",
 "Shadow World TWOH",
 "Shanks",
 "Shanks SCR",
 "Sheared Snow Golem",
 "Sheared Snow Golem MR",
 "Shining Ruby",
 "Snake of Christmas Past",
 "Snow Golem",
 "Snow Golem MR",
 "Soft & Starry",
 "Soft and Starry",
 "Sorcerer's Ember",
 "Sorcerer's Red",
 "Spearmint Chariot",
 "Spider-Man",
 "Spirit Bomb Sword",
 "Spunch Bop",
 "SpunchBop",
 "SpunchBop GB",
 "Star Platinum OVA",
 "Star Platinum Stone Ocean",
 "Star Platinum: Stone Ocean",
 "Star Striped Eagle",
 "Star Striped Eagle MR",
 "Star Waifu",
 "Star Waifu: The World",
 "Stone Platinum",
 "Stormy",
 "Stormy WR",
 "Sukuna",
 "Sumo Platinum",
 "Sumo Platinum SPTW",
 "Sumo Platinum: SPTW",
 "Sumo SPTW",
 "Sumo TWOH",
 "Sumo The World",
 "Sumo World",
 "Sweet",
 "TAKOIZU DRAGON",
 "THE WAIFU ALTERNATE UNIVERSE",
 "THE WAIFU V1",
 "TOMB CRYPT TUSK",
 "TRAIN TO HELL",
 "TWAU Over Heaven",
 "TWAU:OH",
 "TWGH:OH",
 "Takoizu Dragon BB",
 "Tentacle Black",
 "Tentacle Purple",
 "Tentacle Yellow",
 "Thanos",
 "Thanos TH",
 "The Big Nut",
 "The Bunny Devil",
 "The Control Devil",
 "The Gifter",
 "The Grinch",
 "The Grinch C-MOON",
 "The Grinch CMOON",
 "The Grinch MIH",
 "The Noob",
 "The Noob Over Heaven",
 "The Nutcracker",
 "The Other Hand",
 "The Plague Doctor",
 "The Waifu",
 "The Waifu Alternate Universe",
 "The Waifu Over Heaven",
 "The Waifu TWOH",
 "The Waifu V2 OH",
 "The Waifu v2",
 "The Waifu: Alternate Universe",
 "The World 2",
 "The World OVA",
 "The World Ultimate",
 "The World Under Hell",
 "The World's Greatest High",
 "The World's Greatest High OH",
 "The World: Greatest High",
 "The World: Ultimate",
 "Tomb Crypt",
 "Tomb Crypt Tusk",
 "Toy Sticky Fingers",
 "Train To Hell",
 "Triangle Guard",
 "Triangle Guard D4C",
 "Triangle Guard D4C LT",
 "Triangle Guard LT",
 "Tsunade",
 "Tsunate",
 "Tusk Dark Determination",
 "Tyrant Crimson",
 "Tyrant Crimson KC",
 "Tyrant Crimson KCR",
 "Tyrant KC",
 "Tyrant KCR",
 "Tākoizu Dragon",
 "Uber Spy",
 "Undead Flare",
 "Undead Hand",
 "Vanilla Ice Cream",
 "Vela Nova",
 "Venom",
 "Vexus Crimson",
 "Vexus KC",
 "Vexus KCR",
 "Vinegar Crimson",
 "Virus Vessel",
 "Volcanic Diamond",
 "Volcanic Spirit Requiem",
 "WISPY CHARIOT",
 "Warhammer Titan",
 "Warhammer Titan WA",
 "Weather Reporter",
 "WeatherSnake",
 "Weathersnake",
 "Wendigo",
 "Whisper",
 "Yuji Itadori",
 "Yuji Itadori SF",
 "Yuki Cmoon",
 "Yuki MIH",
 "Yuki Tsukumo",
 "Yuki Tsukumo C-Moon",
 "Yuki Tsukumo Cmoon",
 "Yuki Tsukumo MIH",
 "Zenitsu",
 "Zenitsu CPAU",
 "Zenitzu",
 "Zeus (GOW)",
 "Zeus (OP)",
 "Zeus GOW",
 "Zeus God of War",
 "Zeus OP",
 "Zeus One Piece",
 "●●|●●●●●|●●|●",
    "Crazy Overseer Requiem",
    "SCP-106",
    "Hollow Ace",
    "The Doorman",
    "Revenant Diamond",
    "Fury Nautilodaunt",
    "Wispy Willow",
    "Helsing's Crossbow",
    "Autumn Vines",
    "Gummy Worm",
    "Smelter Chariot",
    "Pillage & Plunder",
    "O5 Keycard",
    "Xenoraptor",
    "Bride's Requiem",
    "Scary World",
    "Nether Report",
    "Pilgrim Platinum",
    "Roasted Turkey",
    "Electric Turkey",
    "Scarecrow",
}
local questNames={
 "Abbacchio's Partner",
 "Bruno Bucciarati #10",
 "Bruno Bucciarati #16",
 "Bruno Bucciarati #4.",
 "DIO (Quest)",
 "Darius, The Executioner [Cooldown]",
 "Deputy Bertrude",
 "Doppio",
 "Dracula",
 "Enrico Pucci (Diver Down)",
 "Enrico Pucci (Heaven's Plan)",
 "Enya The Hag",
 "Giorno Giovanna #1.",
 "Giorno Giovanna #17 (Final)",
 "Giorno Giovanna #3.",
 "Giorno Giovanna #5",
 "Guido Mista #14-15",
 "Guido Mista #7.",
 "Heaven's Plan Questline",
 "Homeless Man Jill",
 "Jesus",
 "Jotaro",
 "Jotaro Kujo (Weather Report)",
 "Kars",
 "Koichi Hirose #2.",
 "Leone Abbacchio #9",
 "Narancia Ghirga #8.",
 "Officer Sam",
 "Pannacotta Fugo #6.",
 "Prestige Master Rin (SBR Version)",
 "Suno The Arrowsmith",
 "The Arrowsmith (Crazy Diamond Requiem)",
 "Trish Una #11-13",
 "Will Anthonio Zeppeli",
}
local function valid(name)
 return type(name)=='string' and name~='' and name~='None' and #name<=100 and not name:find('%c')
end
local modules=nil
Catalog.Online=OnlineCatalog
function Catalog:Init(all) modules=all; OnlineCatalog:Init(all) end
function Catalog:Destroy() OnlineCatalog:Destroy(); modules=nil end
function Catalog:Names(values,selected)
 local out,seen={},{}
 for _,list in ipairs({values or {},selected or {}}) do
  if type(list)=='table' then
   for _,name in ipairs(list) do
    if valid(name) and not seen[name] then seen[name]=true; out[#out+1]=name end
   end
  end
 end
 table.sort(out); return out
end
local function children(root,limit,visit)
 if not root or type(root.GetChildren)~='function' then return end
 local ok,nodes=pcall(root.GetChildren,root)
 if not ok or type(nodes)~='table' then return end
 for i,node in ipairs(nodes) do if i>limit then break end; visit(node) end
end
local function child(root,name)
 if not root or type(root.FindFirstChild)~='function' then return nil end
 local ok,value=pcall(root.FindFirstChild,root,name); return ok and value or nil
end
function Catalog:GetSkins(saved)
 local names=self:Names(skinNames,saved)
 if modules then names=self:Names(names,OnlineCatalog:GetNames()) end
 if modules and modules.StandFarm then
  local ok,value=pcall(modules.StandFarm.GetStatus,modules.StandFarm)
  if ok and value and value.metrics and valid(value.metrics.lastSkin) then names[#names+1]=value.metrics.lastSkin end
 end
 local ok,rs=pcall(function() return game:GetService('ReplicatedStorage') end)
 if ok then
  local budget=256
  for _,parent in ipairs({rs,child(rs,'Objects') or false,child(rs,'Models') or false,child(rs,'Assets') or false}) do
   for _,key in ipairs({'StandSkins','Skins','Shinys','SkinModels','SkinData','SkinNames'}) do
    children(child(parent,key),128,function(node)
     if budget<=0 then return end; budget=budget-1
     if node:IsA('Folder') then
      children(node,64,function(leaf)
       if budget<=0 then return end; budget=budget-1
       local value=leaf.Name
       if leaf:IsA('StringValue') then local ok,v=pcall(function() return leaf.Value end); if ok and valid(v) then value=v end end
       if valid(value) then names[#names+1]=value end
      end)
     else
      local value=node.Name
      if node:IsA('StringValue') then local ok,v=pcall(function() return node.Value end); if ok and valid(v) then value=v end end
      if valid(value) then names[#names+1]=value end
     end
    end)
   end
  end
 end
 return self:Names(names)
end
function Catalog:GetQuests(supported)
 local options=self:Names(supported); local known={}
 for _,name in ipairs(options) do known[name]=true end
 local extras={}
 local function inspect(node)
  local name=node.Name
  if valid(name) and (name:lower():find('lvl',1,true) or name:find('Storyline#',1,true)) then extras[#extras+1]=name end
 end
 local ok,rs=pcall(function() return game:GetService('ReplicatedStorage') end)
 if ok then children(child(rs,'NewDialogue'),128,inspect) end
 children(child(workspace,'Dialogues'),128,inspect)
 if #extras==0 then for _,name in ipairs(questNames) do extras[#extras+1]=name end end
 for _,name in ipairs(self:Names(extras)) do if not known[name] then options[#options+1]='INFO | '..name end end
 return options
end
function Catalog:IsInfo(name) return type(name)=='string' and name:sub(1,7)=='INFO | ' end
Bundle.GameCatalog = Catalog

end

do
-- BEGIN CommunityFeatures.lua; original module body retained.
-- WHITE HUB V5 SILVER - community features (opt-in / fail closed)
-- Independent of Inventory, Merchant Zero Delay, XenonLock and external diagnostic modules.
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local VirtualUser = game:GetService("VirtualUser")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Player = Players.LocalPlayer

local Community = {}
local modules, config, logger
local pilot, afkConnection = nil, nil
local connections = {}
local enabled = true
local function log(level, message)
    if logger then pcall(logger.Write, logger, level, "Community", tostring(message)) end
end
local function disconnect(connection)
    if connection then pcall(function() connection:Disconnect() end) end
end
local function activeWorkers()
    if not config then return true end
    for _, name in ipairs({"FarmEnabled", "EventItemsFarmEnabled", "StandFarmEnabled", "QuestFarmEnabled", "NPCFarmEnabled", "AutoPrestige"}) do
        if config:Get(name) == true then return true, name end
    end
    if modules and modules.Farm and modules.Farm.IsBusy and modules.Farm:IsBusy() then
        return true, "Farm busy"
    end
    if modules and modules.AutoPrestigeRuntime and modules.AutoPrestigeRuntime:IsBusy() then
        return true, "Prestige busy"
    end
    return false
end
local function charParts()
    local c = Player.Character
    local h = c and c:FindFirstChildOfClass("Humanoid")
    local hrp = c and c:FindFirstChild("HumanoidRootPart")
    return c, h, hrp
end
local function probe(text)
    local matches = {}
    for _, root in ipairs({workspace:FindFirstChild("Dialogues"),
        ReplicatedStorage:FindFirstChild("NewDialogue"), ReplicatedStorage:FindFirstChild("Dialogue")}) do
        if root then
            local count = 0
            for _, obj in ipairs(root:GetDescendants()) do
                local n = obj.Name:lower()
                if n:find(text, 1, true) or
                    (text == "halloween" and (n:find("candy",1,true) or n:find("jack",1,true))) then
                    local path = obj:GetFullName()
                    if #path > 180 then path = path:sub(1,180) end
                    matches[#matches+1] = path
                    if #matches >= 12 then return matches end
                end
                count = count + 1
                if count >= 1200 then break end
            end
        end
    end
    return matches
end
local function candyCounts()
    local counts = {["Yellow Candy"]=0, ["Blue Candy"]=0, ["Green Candy"]=0, ["Red Candy"]=0}
    local sources = {Player:FindFirstChild("Backpack"), Player.Character}
    for _,root in ipairs(sources) do
        if root then
            for _,entry in ipairs(root:GetChildren()) do
                if counts[entry.Name]~=nil and entry:IsA("Tool") then
                    counts[entry.Name]=counts[entry.Name]+1
                end
            end
        end
    end
    return counts
end
function Community:ScanCandy()
    local found=candyCounts()
    local messages={}
    for _,name in ipairs({"Yellow Candy","Blue Candy","Green Candy","Red Candy"}) do
        messages[#messages+1]=name..": "..tostring(found[name])
    end
    local summary=table.concat(messages," | ")
    log("INFO", "[Halloween][Inventory] "..summary)
    return true,summary.." (Backpack + equipped only)"
end
function Community:ScanEvent()
    local found=probe("halloween")
    local candy=candyCounts()
    if #found == 0 then
        log("WARN","[Halloween] No loaded Halloween/Jack dialogue found. Exchange will require actual Jack dialogue.")
    else
        log("INFO", "[Halloween] Candidate nodes: " .. table.concat(found, " | "))
    end
    log("INFO",("[Halloween] Candy tools: Yellow=%d Blue=%d Green=%d Red=%d"):format(
        candy["Yellow Candy"],candy["Blue Candy"],candy["Green Candy"],candy["Red Candy"]))
    return #found>0,
        ("Event nodes: %d. Candy found: %d. Interact with Jack, then INSPECT EVENT DIALOGUE."):format(
        #found,candy["Yellow Candy"]+candy["Blue Candy"]+candy["Green Candy"]+candy["Red Candy"])
end
-- Inspect only the currently open game dialogue. We do not press buttons,
-- buy rewards or reveal private arguments; this supplies verified labels for a later release.
function Community:InspectEventDialogue()
    local pg = Player:FindFirstChild("PlayerGui")
    local gui = pg and pg:FindFirstChild("DialogueGui")
    if not gui then return false, "Open Jack's dialogue first, then inspect it." end
    local names = {}
    for _, d in ipairs(gui:GetDescendants()) do
        if d:IsA("TextButton") or d:IsA("TextLabel") then
            local textValue = tostring(d.Text or ""):gsub("[\\r\\n]", " ")
            if #textValue>0 then names[#names+1] = d.Name .. ":" .. textValue:sub(1,110) end
            if #names>=35 then break end
        end
    end
    log("INFO", "[Halloween][Dialogue] "..table.concat(names, " | "))
    -- Option names / visible state are needed to reconstruct the current
    -- event quest dialog safely. No callbacks are invoked by this inspector.
    for _,obj in ipairs(gui:GetDescendants()) do
        if obj.Name:match("^Option%d+$") then
            local labelText={}
            for _,label in ipairs(obj:GetDescendants()) do
                if (label:IsA("TextButton") or label:IsA("TextLabel")) and label.Text~="" then
                    labelText[#labelText+1]=label.Text:sub(1,140)
                end
                if #labelText>=8 then break end
            end
            log("INFO",("[Halloween][Option] %s visible=%s text=%s"):format(
                obj.Name,tostring(obj:IsA("GuiObject") and obj.Visible),
                table.concat(labelText," / ")))
        end
    end
    return true, "Event dialogue inspected (labels logged); no options clicked."
end
-- Read-only Story/NPC analyzer for Auto Prestige diagnosis.
-- Captures streamed quest NPCs, prompts, dialogue definitions and live UI changes.
-- It never fires remotes, clicks options, or changes quest state.
function Community:WatchStoryAnalyzer(seconds)
    if self._storyWatchActive then return false, "Story Analyzer capture is already running." end
    self._storyWatchActive = true
    local duration = math.clamp(tonumber(seconds) or 30, 5, 60)
    local expires = tick() + duration
    local function safePath(obj)
        local ok, path = pcall(function() return obj:GetFullName() end)
        return (ok and path or tostring(obj.Name)):sub(1, 180)
    end
    local function logTree(root, tag, predicate, limit)
        if not root then
            log("INFO", "[StoryAnalyzer]["..tag.."] root missing")
            return
        end
        local count = 0
        for _, obj in ipairs(root:GetDescendants()) do
            if predicate(obj) then
                local detail = obj.ClassName.." "..safePath(obj)
                if obj:IsA("ProximityPrompt") then
                    detail = detail .. (" enabled=%s action=%s object=%s distance=%s"):format(
                        tostring(obj.Enabled), tostring(obj.ActionText), tostring(obj.ObjectText),
                        tostring(obj.MaxActivationDistance))
                end
                local attrs = {}
                for key, value in pairs(obj:GetAttributes()) do
                    attrs[#attrs+1] = tostring(key).."="..tostring(value):sub(1,100)
                    if #attrs >= 8 then break end
                end
                if #attrs > 0 then detail = detail.." attrs={"..table.concat(attrs,",").."}" end
                log("INFO", "[StoryAnalyzer]["..tag.."] "..detail)
                count = count + 1
                if count >= limit then break end
            end
        end
        log("INFO", "[StoryAnalyzer]["..tag.."] listed="..tostring(count))
    end
    log("INFO", "[StoryAnalyzer] Started "..tostring(duration).."s read-only capture. Walk near/interact with Giorno and click dialogue choices normally.")
    local worldDialogues = workspace:FindFirstChild("Dialogues")
    logTree(worldDialogues, "WorldNPC", function(obj)
        return obj:IsA("Model") or obj:IsA("ProximityPrompt") or obj:IsA("ClickDetector")
            or obj:IsA("RemoteEvent") or obj:IsA("RemoteFunction")
    end, 100)
    for _, rootName in ipairs({"NewDialogue", "Dialogue"}) do
        local root = ReplicatedStorage:FindFirstChild(rootName)
        logTree(root, "Definition", function(obj)
            local n = obj.Name:lower()
            return n:find("giorno",1,true) or n:find("storyline",1,true)
                or n:find("dialogue",1,true) or n:find("security",1,true)
                or obj:IsA("ProximityPrompt")
        end, 80)
    end
    local pg = Player:FindFirstChild("PlayerGui")
    local questPanel = pg and pg:FindFirstChild("Quests", true)
    logTree(questPanel, "QuestUI", function(obj)
        return obj:IsA("GuiObject") or obj:IsA("UIListLayout")
            or obj:IsA("StringValue") or obj:IsA("ObjectValue")
    end, 70)
    local lastSignature, captured = nil, 0
    while self._storyWatchActive and enabled and tick() < expires do
        pg = Player:FindFirstChild("PlayerGui")
        local gui = pg and pg:FindFirstChild("DialogueGui")
        local entries = {}
        if gui then
            entries[#entries+1] = "guiEnabled="..tostring(gui:IsA("ScreenGui") and gui.Enabled)
            for _, obj in ipairs(gui:GetDescendants()) do
                if obj:IsA("TextLabel") or obj:IsA("TextButton") or obj:IsA("TextBox") then
                    local textValue = tostring(obj.Text or ""):gsub("[%c]", " "):sub(1,180)
                    if textValue ~= "" then
                        entries[#entries+1] = obj.ClassName..":"..obj.Name
                            ..":visible="..tostring(obj:IsA("GuiObject") and obj.Visible)
                            ..":text="..textValue
                    end
                elseif obj.Name:match("^Option%d+$") and obj:IsA("GuiObject") then
                    entries[#entries+1] = "OPTION:"..obj.Name..":visible="..tostring(obj.Visible)
                end
                if #entries >= 45 then break end
            end
        else
            entries[1] = "DialogueGui closed"
        end
        local currentQuestPanel = pg and pg:FindFirstChild("Quests", true)
        for _, obj in ipairs(currentQuestPanel and currentQuestPanel:GetChildren() or {}) do
            if not obj:IsA("UIListLayout") and not obj:IsA("UIPadding") then
                entries[#entries+1] = "QuestEntry:"..obj.Name
                for _, child in ipairs(obj:GetDescendants()) do
                    if child:IsA("TextLabel") or child:IsA("TextButton") then
                        local t = tostring(child.Text or ""):gsub("[%c]", " "):sub(1,140)
                        if t ~= "" then entries[#entries+1] = "QuestText:"..child.Name.."="..t end
                        if #entries >= 60 then break end
                    end
                end
            end
            if #entries >= 60 then break end
        end
        local signature = table.concat(entries, " | ")
        if signature ~= lastSignature then
            captured = captured + 1
            log("INFO", "[StoryAnalyzer][State "..captured.."] "..signature:sub(1,5000))
            lastSignature = signature
        end
        task.wait(0.25)
    end
    self._storyWatchActive = false
    log("INFO", "[StoryAnalyzer] Finished. Distinct UI states captured="..tostring(captured).."; no remotes fired and no options clicked.")
    return true, "Story capture finished; copy [StoryAnalyzer] lines from Console."
end

-- Timed, read-only discovery recorder. The user clicks Jack's options
-- normally while this watches *only* YBA's DialogueGui; no remote arguments,
-- purchases, or callbacks are fired by this feature.
function Community:WatchEventDialogue(seconds)
    if self._eventWatchActive then return false, "Jack dialogue capture is already running." end
    self._eventWatchActive=true
    local duration=math.clamp(tonumber(seconds) or 30,5,45)
    local expires=tick()+duration
    local lastSignature=nil
    local captured=0
    log("INFO","[Halloween][Watch] Started "..tostring(duration).."s capture. Interact with Jack; open turn-in (Option2) and points shop (Option3) manually.")
    while self._eventWatchActive and enabled and tick()<expires do
        local pg=Player:FindFirstChild("PlayerGui")
        local gui=pg and pg:FindFirstChild("DialogueGui")
        local entries={}
        if gui then
            for _,obj in ipairs(gui:GetDescendants()) do
                if obj.Name:match("^Option%d+$") and obj:IsA("GuiObject") and obj.Visible then
                    local fragments={}
                    for _,d in ipairs(obj:GetDescendants()) do
                        if (d:IsA("TextButton") or d:IsA("TextLabel")) and d.Text~="" then
                            local t=tostring(d.Text):gsub("[%c]"," "):sub(1,145)
                            if not table.find(fragments,t) then
                                fragments[#fragments+1]=t
                            end
                        end
                        if #fragments>=3 then break end
                    end
                    if #fragments>0 then
                        entries[#entries+1]=obj.Name.."="..table.concat(fragments," / ")
                    end
                end
                if #entries>=14 then break end
            end
            -- Reward pages often expose point balances in labels, not options.
            local extra=0
            for _,obj in ipairs(gui:GetDescendants()) do
                if obj:IsA("TextLabel") and obj.Visible then
                    local t=tostring(obj.Text or ""):gsub("[%c]"," "):sub(1,115)
                    local lower=t:lower()
                    if #t>3 and (lower:find("candy",1,true) or lower:find("point",1,true)
                        or lower:find("redeem",1,true) or lower:find("cost",1,true)) then
                        local tag="Info="..t
                        if not table.find(entries,tag) then
                            entries[#entries+1]=tag
                            extra=extra+1
                        end
                    end
                end
                if extra>=7 or #entries>=20 then break end
            end
        end
        table.sort(entries)
        local snapshot=gui and (#entries>0 and table.concat(entries," | ") or "Dialogue open; no visible options yet") or "Dialogue closed"
        if snapshot~=lastSignature then
            captured=captured+1
            log("INFO","[Halloween][Watch] state="..captured.." "..snapshot:sub(1,1800))
            lastSignature=snapshot
        end
        task.wait(0.28)
    end
    self._eventWatchActive=false
    log("INFO","[Halloween][Watch] Finished: "..captured.." distinct dialogue states captured. No purchases or candy turn-ins triggered by scanner.")
    return true, "Captured "..captured.." event dialogue states; copy the Console log."
end

function Community:OpenHalloweenDialogue()
    local dlg = ReplicatedStorage:FindFirstChild("NewDialogue")
    local npc = dlg and dlg:FindFirstChild("Halloween Event")
    local c = Player.Character
    local remote = c and c:FindFirstChild("RemoteEvent")
    if not npc or not remote then return false,"Current Halloween event dialogue is not available." end
    local ok, err = pcall(function() remote:FireServer("PromptTriggered", npc) end)
    if not ok then log("WARN", "[Halloween] "..tostring(err)); return false,"Event dialogue request failed" end
    log("INFO","[Halloween] Opened NPC dialogue only; no candy or money spent.")
    return true,"Halloween dialogue requested. Select an option manually."
end
-- Physics-based Stand Pilot: camera-relative Stand input + a collision-aware body tether.
-- No root CFrame loop, no Anchored body, no CanCollide changes, and no noclip pass.
-- Physics-preserving Stand Pilot. Keep YBA's native StandAttach constraints active;
-- raise only its character-side target so the Stand stays 35 studs above the player.
function Community:StopPilot()
    local state=pilot
    if not state then
        if self._pilotStarting then
            self._pilotStartCancelled=true
            return true,"Pilot activation cancelled."
        end
        return false,"Pilot not running"
    end

    pilot=nil
    for _,key in ipairs({"move","jump","bodyJump","respawn","unsummon","standGone","animation","running","stateChanged"}) do
        disconnect(state[key])
    end

    -- Remove the suspension force before moving the player back to a safe spot.
    if state.bodyFollow and state.bodyFollow.Parent then
        pcall(function() state.bodyFollow:Destroy() end)
    end
    if state.bodyAttachment and state.bodyAttachment.Parent then
        pcall(function() state.bodyAttachment:Destroy() end)
    end

    local currentCharacter=Player.Character==state.char
    local characterAlive=currentCharacter and state.hum and state.hum.Parent and state.hum.Health>0
    if state.hrp and state.hrp.Parent then
        pcall(function()
            if currentCharacter then
                local destination=state.originalBodyCFrame
                local standFrame=characterAlive and state.lastSafeStandCFrame or nil
                if standFrame then
                    local candidate=standFrame+Vector3.new(0,3,0)
                    local distance=(candidate.Position-state.originalBodyCFrame.Position).Magnitude
                    if candidate.Position.Y>(state.safeFloorY or -math.huge) and distance<=5000 then
                        destination=candidate
                    end
                end
                state.hrp.CFrame=destination
                state.hrp.AssemblyLinearVelocity=Vector3.zero
                state.hrp.AssemblyAngularVelocity=Vector3.zero
            end
            state.hrp.Anchored=state.originalBodyAnchored
        end)
    end

    -- Restore player collision/touch and Stand contact/anchoring exactly as captured.
    for part,previous in pairs(state.playerParts or {}) do
        if part and part.Parent then
            pcall(function()
                part.CanCollide=previous.CanCollide
                part.CanTouch=previous.CanTouch
                part.CanQuery=previous.CanQuery
            end)
        end
    end
    for part,previous in pairs(state.standParts or {}) do
        if part and part.Parent then
            pcall(function()
                part.CanCollide=previous.CanCollide
                part.Anchored=previous.Anchored
            end)
        end
    end
    for object,previous in pairs(state.constraints or {}) do
        if object and object.Parent then
            pcall(function() object.Enabled=previous end)
        end
    end

    local standHumanoid=state.controller
    if standHumanoid and standHumanoid.Parent then
        pcall(function()
            standHumanoid.WalkSpeed=state.standWalkSpeed
            standHumanoid.JumpPower=state.standJumpPower
            standHumanoid.JumpHeight=state.standJumpHeight
            standHumanoid.AutoRotate=state.standAutoRotate
            standHumanoid.PlatformStand=state.standPlatformStand
        end)
    end

    if state.focus and state.focus.Parent then
        if state.createdFocus then
            pcall(function() state.focus:Destroy() end)
        else
            pcall(function() state.focus.Value=state.oldFocus end)
        end
    end

    local camera=workspace.CurrentCamera
    if camera and camera==state.camera then
        pcall(function()
            if characterAlive then
                camera.CameraType=state.originalCameraType
                camera.CameraSubject=state.originalSubject
            else
                local current=Player.Character
                local currentHumanoid=current and current:FindFirstChildOfClass("Humanoid")
                camera.CameraType=Enum.CameraType.Custom
                if currentHumanoid then camera.CameraSubject=currentHumanoid end
            end
        end)
    end

    if self._pilotUI and self._pilotUI.SetToggleValue then
        pcall(function() self._pilotUI:SetToggleValue("Stand Pilot",false) end)
    end
    log("INFO","[Pilot] Stopped; suspension tether removed and original player/Stand physics restored.")
    return true,"Stand Pilot OFF. Player and Stand physics restored."
end

function Community:IsPiloting()
    return pilot~=nil or self._pilotStarting==true
end

function Community:StartPilot()
    if pilot or self._pilotStarting then
        return false,"Stand Pilot is already starting or active"
    end
    local busy,name=activeWorkers()
    if busy then return false,"Disable other farms first: "..tostring(name) end

    local c,h,hrp=charParts()
    if not c or not h or not hrp or h.Health<=0 then
        return false,"Character not ready"
    end
    if hrp.Anchored then
        return false,"Player root is already anchored; Pilot will not take movement ownership."
    end

    self._pilotStarting=true
    self._pilotStartCancelled=false
    local function abort(reason)
        self._pilotStarting=false
        self._pilotStartCancelled=false
        return false,reason
    end

    local stand=c:FindFirstChild("StandMorph")
    if not stand then
        local remote=c:FindFirstChild("RemoteEvent")
        if not remote then return abort("No Stand summoned and ToggleStand remote is unavailable.") end
        local requested,requestError=pcall(function()
            remote:FireServer("ToggleStand","Toggle")
        end)
        if not requested then
            return abort("Could not request Stand summon: "..tostring(requestError))
        end
        local waitOk,result=pcall(function() return c:WaitForChild("StandMorph",3) end)
        stand=waitOk and result or nil
    end

    if self._pilotStartCancelled then return abort("Pilot activation cancelled.") end
    if Player.Character~=c then return abort("Character changed while summoning Stand.") end
    if not stand or not stand:IsDescendantOf(c) then
        return abort("Stand did not summon; no character movement was changed.")
    end

    local controller=stand:FindFirstChild("AnimationController")
        or stand:WaitForChild("AnimationController",2)
    if not controller or not controller:IsA("Humanoid") then
        return abort("StandMorph.AnimationController (Humanoid) was not found.")
    end

    local root=stand:FindFirstChild("HumanoidRootPart") or stand.PrimaryPart
    if not root then root=stand:WaitForChild("HumanoidRootPart",2) end
    if not root or not root:IsA("BasePart") or not root:IsDescendantOf(c) then
        return abort("Stand root unavailable; Pilot remains OFF.")
    end
    if root.Anchored then
        return abort("Stand root is already anchored; Pilot will not fight another movement owner.")
    end

    local attach=root:FindFirstChild("StandAttach") or root:WaitForChild("StandAttach",2)
    if not attach then return abort("StandAttach not found; Pilot remains OFF.") end

    local constraints={}
    local alignPositions={}
    local alignOrientations={}
    for _,child in ipairs(attach:GetDescendants()) do
        if child:IsA("AlignPosition") then
            constraints[child]=child.Enabled
            alignPositions[#alignPositions+1]=child
        elseif child:IsA("AlignOrientation") then
            constraints[child]=child.Enabled
            alignOrientations[#alignOrientations+1]=child
        end
    end
    if #alignPositions~=1 or #alignOrientations==0 then
        return abort("Expected native StandAttach AlignPosition and AlignOrientation; Pilot remains OFF.")
    end

    local camera=workspace.CurrentCamera
    if not camera then return abort("Camera not ready.") end

    local bodyOffset=35
    local safeFloorY=workspace.FallenPartsDestroyHeight+80
    if root.Position.Y-bodyOffset<=safeFloorY then
        return abort("Not enough safe vertical space for the 35-stud player tether; Pilot was not started.")
    end

    for _,name in ipairs({"WhiteHubPilotBodyAttachment","WhiteHubPilotBodyFollow"}) do
        if c:FindFirstChild(name,true) then
            return abort("A previous Pilot suspension object remains ("..name.."); reload before retrying.")
        end
    end

    local focus=c:FindFirstChild("FocusCam")
    local createdFocus=false
    local previousFocus=focus and focus.Value or nil
    if not focus then
        focus=Instance.new("ObjectValue")
        focus.Name="FocusCam"
        focus.Parent=c
        createdFocus=true
    end

    local animator=controller:FindFirstChildOfClass("Animator")
        or controller:WaitForChild("Animator",1)
    local animateDriver=stand:FindFirstChild("Animate",true)
    local animationCount=0
    for _,item in ipairs(stand:GetDescendants()) do
        if item:IsA("Animation") then animationCount=animationCount+1 end
    end

    local state={
        char=c,stand=stand,root=root,controller=controller,hrp=hrp,hum=h,
        focus=focus,createdFocus=createdFocus,oldFocus=previousFocus,
        constraints=constraints,playerParts={},standParts={},
        camera=camera,originalCameraType=camera.CameraType,
        originalSubject=camera.CameraSubject,
        originalBodyCFrame=hrp.CFrame,originalBodyAnchored=hrp.Anchored,
        standWalkSpeed=controller.WalkSpeed,
        standJumpPower=controller.JumpPower,
        standJumpHeight=controller.JumpHeight,
        standAutoRotate=controller.AutoRotate,
        standPlatformStand=controller.PlatformStand,
        bodyOffset=bodyOffset,safeFloorY=safeFloorY,
        lastSafeStandCFrame=root.CFrame,
        animator=animator,animateDriver=animateDriver,animationCount=animationCount,
        lastJumpAt=0,walkReported=false,
    }
    pilot=state
    self._pilotStarting=false
    self._pilotStartCancelled=false

    local setupOk,setupError=pcall(function()
        -- Detach the Stand spatially from the underground player. Keep the
        -- constraints' original states in state and restore them on every exit.
        for object in pairs(constraints) do object.Enabled=false end

        -- The player is suspended below the Stand by a strong physics constraint.
        -- It is not anchored or moved by CFrame while Pilot is active.
        for _,part in ipairs(c:GetDescendants()) do
            if part:IsA("BasePart") and not part:IsDescendantOf(stand) then
                state.playerParts[part]={
                    CanCollide=part.CanCollide,
                    CanTouch=part.CanTouch,
                    CanQuery=part.CanQuery,
                }
                part.CanCollide=false
                part.CanTouch=false
                part.CanQuery=false
            end
        end

        -- Make the Stand rig independently physical. Only its lower visible rig
        -- parts become floor-contact parts; root/effects/accessories are excluded.
        local boxCFrame,boxSize=stand:GetBoundingBox()
        local bottomY=boxCFrame.Position.Y-boxSize.Y/2
        local contactLimit=bottomY+math.max(1,boxSize.Y*0.38)
        local contactParts={}
        local lowestPart=nil
        local lowestBottom=math.huge

        local function insideAccessory(part)
            local node=part.Parent
            while node and node~=stand do
                if node:IsA("Accessory") then return true end
                node=node.Parent
            end
            return false
        end

        for _,part in ipairs(stand:GetDescendants()) do
            if part:IsA("BasePart") and not insideAccessory(part) then
                state.standParts[part]={
                    CanCollide=part.CanCollide,
                    Anchored=part.Anchored,
                }
                part.Anchored=false

                if part~=root and part.Transparency<0.95 and part.Size.Magnitude>0.6 then
                    local partBottom=part.Position.Y-part.Size.Y/2
                    if partBottom<lowestBottom then
                        lowestBottom=partBottom
                        lowestPart=part
                    end
                    if partBottom<=contactLimit then
                        contactParts[#contactParts+1]=part
                    end
                end
            end
        end

        if #contactParts==0 and lowestPart then
            contactParts[1]=lowestPart
        end
        if #contactParts==0 then
            error("No visible lower Stand body part was found for ground contact; Pilot refused to fake physical contact.")
        end

        local contactNames={}
        for _,part in ipairs(contactParts) do
            part.CanCollide=true
            contactNames[#contactNames+1]=part.Name.."@"..tostring(part.CollisionGroup)
        end
        for part in pairs(state.standParts) do
            if part~=root and not table.find(contactParts,part) then
                part.CanCollide=false
            elseif part==root then
                part.CanCollide=false
            end
        end

        -- Do not let the player Humanoid fight Stand movement. Its movement input
        -- is still read below and forwarded to the Stand Humanoid.
        controller.PlatformStand=false
        controller.AutoRotate=true
        if controller.WalkSpeed<=0 then
            controller.WalkSpeed=math.max(16,h.WalkSpeed or 16)
        end
        if controller.UseJumpPower then
            if controller.JumpPower<=0 then controller.JumpPower=50 end
        elseif controller.JumpHeight<=0 then
            controller.JumpHeight=7.2
        end

        local bodyAttachment=Instance.new("Attachment")
        bodyAttachment.Name="WhiteHubPilotBodyAttachment"
        bodyAttachment.Position=Vector3.zero
        bodyAttachment.Parent=hrp
        state.bodyAttachment=bodyAttachment

        local follow=Instance.new("AlignPosition")
        follow.Name="WhiteHubPilotBodyFollow"
        follow.Mode=Enum.PositionAlignmentMode.OneAttachment
        follow.Attachment0=bodyAttachment
        follow.ApplyAtCenterOfMass=true
        follow.ReactionForceEnabled=false
        follow.RigidityEnabled=false
        follow.MaxForce=10000000
        follow.MaxVelocity=500
        follow.Responsiveness=100
        pcall(function() follow.ForceLimitMode=Enum.ForceLimitMode.Magnitude end)
        follow.Position=root.Position-Vector3.new(0,bodyOffset,0)
        follow.Parent=hrp
        state.bodyFollow=follow

        focus.Value=controller
        pcall(function() controller:ChangeState(Enum.HumanoidStateType.Running) end)

        local function jumpStand()
            if pilot~=state or not controller.Parent then return end
            local now=os.clock()
            if now-state.lastJumpAt<0.28 then return end
            state.lastJumpAt=now
            pcall(function()
                controller.Jump=true
                controller:ChangeState(Enum.HumanoidStateType.Jumping)
            end)
        end

        state.jump=UIS.JumpRequest:Connect(jumpStand)
        state.bodyJump=h:GetPropertyChangedSignal("Jump"):Connect(function()
            if h.Jump then jumpStand() end
        end)
        state.respawn=Player.CharacterAdded:Connect(function()
            self:StopPilot()
        end)

        local summoned=c:FindFirstChild("SummonedStand")
        if summoned and summoned:IsA("BoolValue") then
            state.unsummon=summoned:GetPropertyChangedSignal("Value"):Connect(function()
                if not summoned.Value then self:StopPilot() end
            end)
        end
        state.standGone=stand.AncestryChanged:Connect(function()
            if pilot==state and not stand:IsDescendantOf(c) then self:StopPilot() end
        end)

        if animator then
            state.animation=animator.AnimationPlayed:Connect(function(track)
                local animation=track and track.Animation
                local animationName=animation and animation.Name or (track and track.Name) or "unknown"
                log("INFO","[Pilot][Animation] Started "..tostring(animationName)..
                    " | id="..tostring(animation and animation.AnimationId or "unknown"))
            end)
        end
        state.running=controller.Running:Connect(function(speed)
            if speed>0.5 and not state.walkReported then
                state.walkReported=true
                log("INFO","[Pilot] Stand controller reports movement speed="..string.format("%.1f",speed))
            elseif speed<=0.1 then
                state.walkReported=false
            end
        end)
        state.stateChanged=controller.StateChanged:Connect(function(_,newState)
            if newState==Enum.HumanoidStateType.Jumping or newState==Enum.HumanoidStateType.Landed then
                log("INFO","[Pilot] Stand state="..tostring(newState))
            end
        end)

        state.move=RunService.Heartbeat:Connect(function()
            if pilot~=state then return end
            if Player.Character~=c or not root:IsDescendantOf(c)
                or not controller:IsDescendantOf(stand)
                or h.Health<=0 or not hrp.Parent
                or not follow.Parent or not follow.Enabled
                or root.Anchored
                or (summoned and summoned:IsA("BoolValue") and not summoned.Value) then
                self:StopPilot()
                return
            end

            local workerBusy,workerName=activeWorkers()
            if workerBusy then
                log("WARN","[Pilot] Movement ownership changed ("..tostring(workerName).."); stopping safely.")
                self:StopPilot()
                return
            end

            local targetPosition=root.Position-Vector3.new(0,bodyOffset,0)
            if targetPosition.Y<=safeFloorY then
                log("WARN","[Pilot] Underground follower reached the safe height limit; stopping before void destruction.")
                self:StopPilot()
                return
            end

            local currentCamera=workspace.CurrentCamera
            if not currentCamera then
                self:StopPilot()
                return
            end

            local moved,moveError=pcall(function()
                local direction=h.MoveDirection
                if direction.Magnitude<0.05 and not UIS.TouchEnabled then
                    local f=Vector3.new(currentCamera.CFrame.LookVector.X,0,currentCamera.CFrame.LookVector.Z)
                    local r=Vector3.new(currentCamera.CFrame.RightVector.X,0,currentCamera.CFrame.RightVector.Z)
                    if f.Magnitude>0.05 and r.Magnitude>0.05 then
                        f=f.Unit
                        r=r.Unit
                        direction=(UIS:IsKeyDown(Enum.KeyCode.W) and f or Vector3.zero)
                            -(UIS:IsKeyDown(Enum.KeyCode.S) and f or Vector3.zero)
                            +(UIS:IsKeyDown(Enum.KeyCode.D) and r or Vector3.zero)
                            -(UIS:IsKeyDown(Enum.KeyCode.A) and r or Vector3.zero)
                    end
                end

                local cameraRelative=currentCamera.CFrame:VectorToObjectSpace(direction)
                controller:Move(cameraRelative,true)
                follow.Position=targetPosition
                state.lastSafeStandCFrame=root.CFrame
            end)
            if not moved and pilot==state then
                log("WARN","[Pilot] Stand movement/suspension update failed; restoring safely: "..tostring(moveError))
                self:StopPilot()
            end
        end)

        state.lastStandContactNames=contactNames
    end)

    if not setupOk then
        if pilot==state then self:StopPilot() end
        self._pilotStarting=false
        return false,"Pilot setup failed; player tether, Stand contacts and original physics were restored: "..tostring(setupError)
    end

    local collidableStandParts=0
    for part in pairs(state.standParts) do
        if part.CanCollide then collidableStandParts=collidableStandParts+1 end
    end
    log("INFO",("[Pilot] Stand ground physics active | floorContactParts=%d | contact=%s | StandRootAnchored=%s | playerSuspension=AlignPosition | playerOffset=%d below Stand | MaxForce=10000000"):format(
        #state.lastStandContactNames,table.concat(state.lastStandContactNames,","),
        tostring(root.Anchored),bodyOffset))
    log("INFO",("[Pilot] Player body floating via AlignPosition | CanCollide/CanTouch/CanQuery disabled on %d parts; Stand movement uses its Humanoid."):format(
        (function() local n=0;for _ in pairs(state.playerParts) do n=n+1 end;return n end)()))
    if not animator then
        log("WARN","[Pilot] Stand has no Animator; native walk/jump animations may not play.")
    elseif not animateDriver and animationCount==0 then
        log("WARN","[Pilot] No Stand Animate driver or Animation objects were found; custom locomotion animation cannot be inferred safely.")
    end
    return true,"Stand Pilot ON: Stand has physical lower-body ground contact; player floats 35 studs below on a strong physics tether."
end

function Community:SetAntiAFK(on)
    if config then config:Set("CommunityAntiAFK", on==true) end
    disconnect(afkConnection);afkConnection=nil
    if on then
        local ok, con=pcall(function()
            return Player.Idled:Connect(function()
                pcall(function()
                    VirtualUser:CaptureController()
                    VirtualUser:ClickButton2(Vector2.new())
                end)
                log("INFO","[Safety] AFK activity requested; kick protection not guaranteed.")
            end)
        end)
        if ok then afkConnection=con else return false,"Anti-AFK not supported by executor" end
    end
    return true,on and "Anti-AFK enabled" or "Anti-AFK disabled"
end
local function button(page, text, callback, UI, style, track)
    local b=Instance.new("TextButton")
    b.Name="CommunityAction"
    b.Size=UDim2.new(1,-4,0,34)
    b.Text=text
    b.Font=Enum.Font.GothamBold
    b.TextSize=12
    b.Parent=page
    style(b,false)
    local connection=b.MouseButton1Click:Connect(function()
        b.Text="WORKING..."
        task.spawn(function()
            local ok, success, message=pcall(callback)
            if not ok then
                log("WARN", "[Action] "..tostring(text)..": "..tostring(success))
            elseif success==false then
                log("WARN", "[Action] "..tostring(text).." refused: "..tostring(message))
            end
            local msg=ok and message or "Action failed; check Console."
            if UI and UI.ShowPopup then UI:ShowPopup(tostring(msg),5) end
            if b and b.Parent then b.Text=text end
        end)
    end)
    if track then track(connection) else table.insert(connections,connection) end
    return b
end
function Community:Build(standPage, questPage, eventsPage, settingsPage, UI, section, style, track)
    self._pilotUI=UI
    section(questPage, "STAND PILOT - BETA")
    self._pilotToggle=UI:AddLabel(questPage, "Stand uses physical lower-body ground contact. Player floats 35 studs below on an AlignPosition tether; Stop/unsummon restores original physics.")
    self._pilotToggle.TextWrapped=true
    UI._buildCommunityPilotToggle(questPage, "Stand Pilot", function(on)
        if on then
            local ok,reason=self:StartPilot()
            if not ok then
                if self._pilotUI then self._pilotUI:SetToggleValue("Stand Pilot", false) end
                UI:ShowPopup(reason,5)
            else
                UI:ShowPopup(reason,4)
            end
        else
            local ok,reason=self:StopPilot()
            UI:ShowPopup(reason,3)
        end
    end)
    section(settingsPage,"AFK / STABILITY")
    button(settingsPage,"TOGGLE ANTI-AFK",function()
        return self:SetAntiAFK(not (config:Get("CommunityAntiAFK")==true))
    end,UI,style,track)
end
-- Historical coordinates from Xenon are used as map presets only. Each
-- destination is validated with a raycast before moving the character.
local teleportPresets={
    {"Newbie Giorno (Spawn)",Vector3.new(1,0,-697)},
    {"Train Station - Front",Vector3.new(-214,0,18)},
    {"Train Station - Back",Vector3.new(-265,-30,-447)},
    {"Arcade",Vector3.new(255,5,-239)},
    {"Pizza Place",Vector3.new(113,6,71)},
    {"Boss Cafe",Vector3.new(-544,-25,-174)},
    {"Diavolo Castle",Vector3.new(1126,116,-129)},
    {"DIO Part 3",Vector3.new(-44,0,-973)},
    {"Jotaro Part 3",Vector3.new(182,-25,578)},
    {"Jotaro Part 6",Vector3.new(784,-42,144)},
    {"Tallest Peak (JOE / Heaven)",Vector3.new(-237,284,305)},
    {"Hamon Trainer",Vector3.new(421,8,-287)},
    {"Boxing Trainer",Vector3.new(281,0,101)},
    {"Pluck Trainer",Vector3.new(125,-27,438)},
    {"Arrowsmith",Vector3.new(-667,16,-299)},
    {"Cosmetics Merchants",Vector3.new(512,2,22)},
    {"Leaky Eye Luca",Vector3.new(-382,0,-711)},
    {"Dracula",Vector3.new(-420,-34,-75)},
    {"Kars",Vector3.new(264,-33,112)},
    {"Homeless Man Jill",Vector3.new(-142,-31,-577)},
    {"Vampire Room",Vector3.new(391,-31,-166)},
    {"Enrico Pucci",Vector3.new(917,34,-17)},
}
local function findWorldPart(inst)
    if not inst or not inst:IsDescendantOf(workspace) then return nil end
    if inst:IsA("BasePart") then return inst end
    -- Prefer the NPC's actual character root over model pivots/roof markers.
    local humanoidRoot=inst:FindFirstChild("HumanoidRootPart",true)
    if humanoidRoot and humanoidRoot:IsA("BasePart") then return humanoidRoot end
    if inst:IsA("Model") and inst.PrimaryPart then return inst.PrimaryPart end
    return inst:FindFirstChildWhichIsA("BasePart",true)
end
-- Resolve interaction landmarks from live NPCs first. No unverified Merchant
-- or seasonal Jack coordinates are embedded in the script.
local function normalizeNPCName(value)
    local normalized=tostring(value or ""):lower()
    normalized=normalized:gsub("%s*%[lvl%.?%s*%d+%+?%]%s*","")
    return normalized:gsub("[^%w]","")
end

local function landmarkMatches(name, landmark)
    local n=normalizeNPCName(name)
    if landmark=="jack" then
        return n=="jackthecauldronspecter" or n=="halloweenevent"
            or (n:find("jack",1,true) and n:find("cauldron",1,true))
    elseif landmark=="merchant" then
        return n=="merchant" or n=="itemmerchant" or n=="itemseller"
            or n=="merchantnpc" or n=="shiftplox"
            or n:find("shiftplox",1,true)~=nil
            or n:find("travelingmerchant",1,true)~=nil
            or n:find("travellingmerchant",1,true)~=nil
    elseif landmark=="arcade" then
        -- Narancia is physically inside the Arcade. Never use the roof pivot.
        return n=="naranciaghirga" or n=="narancia" or n=="thearcade" or n=="arcade" or n=="itemmachine"
    end
    return false
end

local function liveLandmarkPosition(landmark)
    local roots
    if landmark=="arcade" then
        roots={
            workspace:FindFirstChild("Dialogues"),
            workspace:FindFirstChild("Living"),
            workspace:FindFirstChild("NPCs"),
        }
    else
        roots={
            workspace:FindFirstChild("Dialogues"),
            workspace:FindFirstChild("Living"),
            workspace:FindFirstChild("NPCs"),
            workspace:FindFirstChild("Locations"),
            workspace:FindFirstChild("Map"),
        }
    end
    for _,root in ipairs(roots) do
        if root then
            local nodes={root}
            local total=0
            for _,desc in ipairs(root:GetDescendants()) do
                total=total+1
                if total>2200 then break end
                if landmarkMatches(desc.Name,landmark) then nodes[#nodes+1]=desc end
            end
            for _,node in ipairs(nodes) do
                if landmarkMatches(node.Name,landmark) then
                    local part=findWorldPart(node)
                    if not part and node:IsA("ProximityPrompt") then
                        part=findWorldPart(node.Parent)
                    end
                    if part then return part.Position,node:GetFullName() end
                end
            end
        end
    end
    return nil
end

function Community:TeleportToLandmark(landmark,allowEventTrade)
    local label=landmark=="jack" and "Jack, The Cauldron Specter"
        or (landmark=="merchant" and "ShiftPlox / Merchant's Keep"
        or (landmark=="arcade" and "Arcade / Narancia" or tostring(landmark)))
    local live,path=liveLandmarkPosition(landmark)
    if not live then
        log("WARN","[Teleport] No streamed live NPC anchor for "..label.."; no guessed coordinate was used.")
        if landmark=="merchant" then
            return false,"ShiftPlox is not currently streamed. Approach Merchant's Keep, then retry."
        elseif landmark=="arcade" then
            return false,"Narancia's Arcade position is not currently streamed. Approach the Arcade, then retry."
        end
        return false,label.." is not currently streamed."
    end
    log("INFO","[Teleport] Global live anchor for "..label..": "..tostring(path))
    if landmark=="merchant" or landmark=="arcade" then
        -- NPC HumanoidRootPart is at character-root height; TeleportTo raycasts
        -- and validates the floor directly below it (never the roof/model pivot).
        return self:TeleportTo(live,label,false,"floor")
    end
    return self:TeleportTo(live+Vector3.new(4,0,0),label,landmark=="jack" and allowEventTrade)
end
-- StreamingEnabled can leave only 2-3 physical quest NPCs in Workspace.
-- Include the known quest catalogue so the picker is not artificially tiny.
-- Teleporting still requires a real, currently visible NPC position.
local questNamesForTeleport={
    "Officer Sam [Lvl. 1+]",
    "Deputy Bertrude [Lvl. 10+]",
    "Abbacchio's Partner [Lvl 15+]",
    "Homeless Man Jill [Lvl. 15+]",
    "Dracula [Lvl. 20+]",
    "William Zeppeli [Lvl. 25+]",
    "Doppio [Lvl. 30+]",
    "Dio [Lvl. 35+]",
    "Darius, The Executioner [Lvl. 20+]",
    "Kars [Lvl. 30+]",
    "Pucci [Lvl. 40+]",
    "Jotaro (Tallest Peak)",
}
local function liveQuestNames()
    local results, seen={},{}
    local function add(name)
        if type(name)=="string" and name~="" and not seen[name] then
            seen[name]=true
            results[#results+1]=name
        end
    end
    for _,name in ipairs(questNamesForTeleport) do add(name) end
    for _, folder in ipairs({workspace:FindFirstChild("Dialogues"),
        ReplicatedStorage:FindFirstChild("NewDialogue")}) do
        if folder then
            for _,inst in ipairs(folder:GetChildren()) do
                local n=inst.Name
                if n:lower():find("lvl",1,true) or n:lower():find("jotaro",1,true)
                    or n:lower():find("quest",1,true) then add(n) end
            end
        end
    end
    table.sort(results)
    return results
end
local function liveNPCNames()
    local folder=workspace:FindFirstChild("Living")
    local results={}
    local seen={}
    if folder then
        for _, inst in ipairs(folder:GetChildren()) do
            if not Players:FindFirstChild(inst.Name) and inst.Name~=""
                and not seen[inst.Name] and inst:FindFirstChild("HumanoidRootPart") then
                results[#results+1]=inst.Name
                seen[inst.Name]=true
            end
        end
    end
    table.sort(results)
    return results
end
local NPC_TELEPORT_ALIASES={
    jotarotallestpeak={"Jotaro Kujo (6)","Jotaro (6)","Jotaro"},
    pucci={"Enrico Pucci"},
    enricopucci={"Enrico Pucci"},
    enricopuccidiverdown={"Enrico Pucci (Diver Down)","Enrico Pucci"},
    enricopucciheavensplan={"Enrico Pucci (Heaven's Plan)","Enrico Pucci"},
    williamzeppeli={"Zeppeli"},
    isabelle={"Isabelle","Prestige Master Isabelle"},
}
local function findNamedNPC(folder, requestedName)
    if not folder then return nil end
    local wanted=normalizeNPCName(requestedName)
    local candidates={requestedName}
    for _,alias in ipairs(NPC_TELEPORT_ALIASES[wanted] or {}) do
        candidates[#candidates+1]=alias
    end
    for _,candidate in ipairs(candidates) do
        local direct=folder:FindFirstChild(candidate)
        if direct then return direct end
    end
    local wantedSet={[wanted]=true}
    for _,candidate in ipairs(candidates) do
        wantedSet[normalizeNPCName(candidate)]=true
    end
    for _,inst in ipairs(folder:GetChildren()) do
        if wantedSet[normalizeNPCName(inst.Name)] then return inst end
    end
    local scanned=0
    for _,inst in ipairs(folder:GetDescendants()) do
        scanned=scanned+1
        if scanned>1800 then break end
        if wantedSet[normalizeNPCName(inst.Name)] then
            local model=inst:IsA("Model") and inst or inst:FindFirstAncestorOfClass("Model")
            if model then return model end
        end
    end
    return nil
end
local function getNearbyNPCPosition(name, quest)
    local dialogueFolder=workspace:FindFirstChild("Dialogues")
    local livingFolder=workspace:FindFirstChild("Living")
    local firstFolder=quest and dialogueFolder or livingFolder
    local secondFolder=quest and livingFolder or dialogueFolder
    local inst=findNamedNPC(firstFolder,name) or findNamedNPC(secondFolder,name)
    local part=findWorldPart(inst)
    if not part then return nil end
    return part.Position
end
local function standFarmTeleportAuthorized(owner)
    if owner~="StandFarmAutoRequiem" and owner~="StandFarmAutoMIH" then return false end
    if not config or config:Get("StandFarmEnabled")~=true then return false end
    if owner=="StandFarmAutoRequiem" and config:Get("StandFarmAutoRequiem")~=true then return false end
    if owner=="StandFarmAutoMIH" and config:Get("StandFarmAutoMIH")~=true then return false end
    if config:Get("FarmEnabled")==true
        or config:Get("EventItemsFarmEnabled")==true
        or config:Get("QuestFarmEnabled")==true
        or config:Get("NPCFarmEnabled")==true
        or config:Get("AutoPrestige")==true then
        return false
    end

    local standFarm=modules and modules.StandFarm
    if not standFarm or type(standFarm.IsRunning)~="function" then return false end
    local farmOk,farmRunning=pcall(function() return standFarm:IsRunning() end)
    if not farmOk or farmRunning~=true then return false end

    local combat=modules and modules.CombatFarm
    if not combat or type(combat.IsRunning)~="function" then return false end
    local combatOk,combatRunning,combatMode=pcall(function() return combat:IsRunning() end)
    return combatOk and combatRunning==true and combatMode=="StandFarm"
end

function Community:TeleportTo(position, label, allowEventTrade, groundMode, owner)
    if game.PlaceId~=2809202155 then return false,"Teleport destinations are only configured for main YBA." end
    if self._pilotStarting or pilot then
        return false,"Turn off Stand Pilot first."
    end
    local busy,why=activeWorkers()
    local isOwnedStandFarm=standFarmTeleportAuthorized(owner)
    local isOwnedEventTrade=allowEventTrade==true and label=="Jack, The Cauldron Specter"
        and modules and modules.HalloweenExchange and modules.Farm
        and modules.HalloweenExchange:IsBusy()==true
        and modules.Farm.IsHalloweenTradeActive and modules.Farm:IsHalloweenTradeActive()
        and config and (why=="EventItemsFarmEnabled" or why=="FarmEnabled" or why=="Farm busy")
        and ((why=="EventItemsFarmEnabled" and config:Get("EventItemsFarmEnabled")==true
            and config:Get("FarmEnabled")~=true)
          or (why=="FarmEnabled" and config:Get("FarmEnabled")==true
            and config:Get("EventItemsFarmEnabled")~=true)
          or (why=="Farm busy" and config:Get("FarmEnabled")~=true
            and config:Get("EventItemsFarmEnabled")~=true))
        and config:Get("AutoPrestige")~=true
        and config:Get("StandFarmEnabled")~=true
        and config:Get("QuestFarmEnabled")~=true
        and config:Get("NPCFarmEnabled")~=true
    if busy and not isOwnedEventTrade and not isOwnedStandFarm then
        return false,"Stop running farms before teleporting: "..tostring(why)
    end
    local char,hum,hrp=charParts()
    if not char or not hum or not hrp or hum.Health<=0 then
        return false,"Character not ready for teleport."
    end
    if typeof(position)~="Vector3" then return false,"Invalid destination" end
    local params=RaycastParams.new()
    params.FilterType=Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances={char}
    params.IgnoreWater=false
    local floorMode=groundMode=="floor"
    local from=position+Vector3.new(0,floorMode and 1 or 18,0)
    local ray=workspace:Raycast(from,Vector3.new(0,floorMode and -9 or -65,0),params)
    if not ray or ray.Normal.Y<(floorMode and 0.7 or 0.5) or ray.Material==Enum.Material.Water then
        log("WARN","[Teleport] Unsafe or unverified surface: "..tostring(label))
        return false,"No safe ground at "..tostring(label)..". Destination may not be streamed."
    end
    local delta=position.Y-ray.Position.Y
    if floorMode then
        -- The saved point is a character root, usually ~3 studs above ground.
        -- Roofs or floors on a different level fail verification.
        if delta<1 or delta>6 then
            log("WARN","[Teleport] Saved floor mismatch at "..tostring(label)..": delta="..tostring(delta))
            return false,"Saved floor is not loaded or does not match; no teleport performed."
        end
    elseif math.abs(delta)>28 then
        return false,"Destination altitude changed too much; teleport skipped."
    end
    local safe=ray.Position+Vector3.new(0,floorMode and 3.25 or 4.5,0)
    self._lastTeleportPosition=hrp.Position
    local facing=hrp.CFrame.LookVector
    local horizontal=Vector3.new(facing.X,0,facing.Z)
    if horizontal.Magnitude<0.01 then horizontal=Vector3.new(0,0,-1) end
    local ok,err=pcall(function() hrp.CFrame=CFrame.lookAt(safe,safe+horizontal.Unit) end)
    if not ok then
        log("WARN","[Teleport] "..tostring(err))
        return false,"Could not move character."
    end
    log("INFO","[Teleport] Arrived near "..tostring(label))
    return true,"Teleported to "..tostring(label)
end
function Community:TeleportToPreset(label, owner)
    -- Arcade is a multilevel building: never reuse the legacy map-preset raycast.
    if label=="Arcade" then return self:TeleportToLandmark("arcade") end
    for _, row in ipairs(teleportPresets) do
        if row[1]==label then return self:TeleportTo(row[2],label,false,nil,owner) end
    end
    return false,"Place not found"
end
function Community:TeleportToNPC(name, quest, owner)
    if not name or name=="" then return false,"Select an NPC first." end
    local position=getNearbyNPCPosition(name,quest)
    if not position then
        return false,"This NPC has no visible world position. Try the nearby place preset."
    end
    return self:TeleportTo(position+Vector3.new(4,0,0),name,false,nil,owner)
end
function Community:ReturnFromTeleport()
    local pos=self._lastTeleportPosition
    if not pos then return false,"No previous teleport position recorded" end
    return self:TeleportTo(pos,"Previous location")
end
function Community:BuildTeleports(page,UI,section,style,track,dropdown)
    section(page,"QUICK TRAVEL")
    UI:AddLabel(page,"Merchant and Arcade resolve from live NPC anchors; Quest/NPC teleports use live map models. No per-device coordinates are saved.").TextWrapped=true
    button(page,"TELEPORT TO MERCHANT",function()
        return self:TeleportToLandmark("merchant")
    end,UI,style,track)
    button(page,"TELEPORT TO ARCADE",function()
        return self:TeleportToLandmark("arcade")
    end,UI,style,track)
    button(page,"TELEPORT TO HALLOWEEN JACK",function()
        return self:TeleportToLandmark("jack")
    end,UI,style,track)
    section(page,"PLACES / LANDMARKS")
    UI:AddLabel(page,"Presets from older YBA map; destinations require verified ground.").TextWrapped=true
    local places={}
    for _,v in ipairs(teleportPresets) do places[#places+1]=v[1] end
    local selectedPlace=places[1]
    dropdown(page,"Destination",places,function(name) selectedPlace=name end)
    button(page,"TELEPORT TO PLACE",function()
        return self:TeleportToPreset(selectedPlace)
    end,UI,style,track)

    section(page,"QUEST NPCS")
    local quests=liveQuestNames()
    local selectedQuest=quests[1]
    local _,updateQuests=dropdown(page,"Quest NPC",quests,function(name) selectedQuest=name end)
    UI:AddLabel(page, "Quest labels are matched to live NPC names, including level suffixes. Remote NPCs must be streamed in.").TextWrapped=true
    button(page,"TELEPORT TO QUEST NPC",function()
        return self:TeleportToNPC(selectedQuest,true)
    end,UI,style,track)

    section(page,"NPCS / BOSSES")
    local npcNames=liveNPCNames()
    local selectedNPC=npcNames[1]
    local _,updateNPCs=dropdown(page,"Target NPC",npcNames,function(name) selectedNPC=name end)
    button(page,"TELEPORT TO NPC",function()
        return self:TeleportToNPC(selectedNPC,false)
    end,UI,style,track)
    button(page,"REFRESH NPC LISTS",function()
        quests=liveQuestNames()
        npcNames=liveNPCNames()
        selectedQuest=quests[1]
        selectedNPC=npcNames[1]
        updateQuests(quests)
        updateNPCs(npcNames)
        return true,("Found %d quest entries and %d NPCs."):format(#quests,#npcNames)
    end,UI,style,track)
    button(page,"RETURN TO LAST POSITION",function()
        return self:ReturnFromTeleport()
    end,UI,style,track)
end

function Community:Init(all)
    modules,config,logger=all,all.Config,all.RuntimeLog
    if config:Get("CommunityAntiAFK")==true then self:SetAntiAFK(true) end
    log("INFO","Community features opt-in (Stand Pilot / Halloween scanner / AFK). DIO:OH deferred until quest is verified.")
end
function Community:Destroy()
    enabled=false
    self._eventWatchActive=false
    self:StopPilot()
    disconnect(afkConnection);afkConnection=nil
    for _,con in ipairs(connections) do disconnect(con) end
    connections={}
end
Bundle.CommunityFeatures = Community

end

do
-- BEGIN HalloweenExchange.lua; original module body retained.
-- WHITE HUB V5 SILVER - Halloween exchange beta.
-- Explicit opt-in; one action per request; no blind retries or purchases.
-- Independent from Inventory/Merchant, CombatFarm, StandFarm, and external diagnostic modules.
local Players=game:GetService("Players")
local ReplicatedStorage=game:GetService("ReplicatedStorage")
local VirtualInputManager=game:GetService("VirtualInputManager")
local Player=Players.LocalPlayer
local Trade={}
local modules,config,logger
local busy=false
local blockedUntilReload=false
local hiddenDialogue=nil
local hiddenConn=nil
local hiddenOriginallyEnabled=nil
-- The exact GUI opened through verified Jack options; do not close other NPC dialogues.
local activeJackGui=nil
local function restoreJackRendering()
    if hiddenConn then pcall(function() hiddenConn:Disconnect() end);hiddenConn=nil end
    if hiddenDialogue and hiddenDialogue.Parent and hiddenDialogue:IsA("ScreenGui") then
        pcall(function() hiddenDialogue.Enabled=hiddenOriginallyEnabled~=false end)
    end
    hiddenDialogue=nil
    hiddenOriginallyEnabled=nil
end
local boughtThisRuntime=false
local CANDIES={"Yellow Candy","Blue Candy","Green Candy","Red Candy"}
local SHOP={
    ["2026 Halloween Event Items"]={option="Option1",items={
        ["Boxing Blobs (Boxing Gloves Skin)"]={option="Option1",price=60},
        ["Spectral Marrow (Pluck Skin)"]={option="Option2",price=70},
        ["Jack-o-Ball (Steel Ball Skin)"]={option="Option3",price=45},
        ["Sanguine Veil (Umbrella Skin)"]={option="Option4",price=75},
    }},
    ["2022 Halloween Event Items"]={option="Option2",items={
        ["Eye of The Saint's Corpse (Steel Ball Skin)"]={option="Option1",price=45},
        ["Bone Gloves (Boxing Gloves Skin)"]={option="Option2",price=60},
        ["Cursed Scythe (Pluck Skin)"]={option="Option3",price=70},
    }},
    ["2021 Halloween Event Items"]={option="Option3",items={
        ["Stop Sign"]={option="Option1",price=45},
        ["Boxing Claws (Boxing Gloves Skin)"]={option="Option2",price=60},
        ["Scythe (Pluck Skin)"]={option="Option3",price=70},
        ["Random Halloween Cosmetic"]={option="Option4",price=25},
    }},
    ["Normal Items"]={option="Option4",items={
        ["Mysterious Arrow"]={option="Option1",price=2},
        ["Rokakaka"]={option="Option2",price=3},
        ["Rib Cage of The Saint's Corpse"]={option="Option3",price=5},
        ["DIO's Diary"]={option="Option4",price=10},
        ["Green Baby"]={option="Option5",price=15},
        ["Lucky Arrow"]={option="Option6",price=100},
    }},
}
local function log(level,message)
    if logger then pcall(logger.Write,logger,level,"Halloween",tostring(message)) end
end
local function candies()
    local counts,total={},0
    local roots={}
    local backpack=Player:FindFirstChild("Backpack")
    if backpack then roots[#roots+1]=backpack end
    if Player.Character then roots[#roots+1]=Player.Character end
    for _,name in ipairs(CANDIES) do
        local number=0
        for _,root in ipairs(roots) do
            if root then
                for _,tool in ipairs(root:GetChildren()) do
                    if tool:IsA("Tool") and tool.Name==name then number=number+1 end
                end
            end
        end
        counts[name]=number
        total=total+number
    end
    return total,counts
end
function Trade:GetCandyTotal() return candies() end
-- Only explicitly named event/candy point balances qualify; generic skill points do not.
-- Prefer a real event-specific numeric value; never confuse combat or skill points.
local function observedPoints()
    local roots={}
    for _,name in ipairs({"PlayerStats","leaderstats"}) do
        local root=Player:FindFirstChild(name)
        if root then roots[#roots+1]=root end
    end
    for _,root in ipairs(roots) do
        if root then
            for _,entry in ipairs(root:GetDescendants()) do
                local name=entry.Name:lower():gsub("[^%a]","")
                local p=entry.Parent
                local parentName=p and p.Name:lower():gsub("[^%a]","") or ""
                local eventNamed=name:find("halloween",1,true) or name:find("candy",1,true)
                    or name:find("event",1,true) or parentName:find("halloween",1,true)
                    or parentName:find("candy",1,true) or parentName:find("event",1,true)
                local currencyNamed=name:find("point",1,true) or name:find("currency",1,true)
                    or (name=="points" and eventNamed)
                if eventNamed and currencyNamed and
                    (entry:IsA("IntValue") or entry:IsA("NumberValue") or entry:IsA("StringValue")) then
                    local value=tonumber(entry.Value)
                    if value and value>=0 and value==math.floor(value) then
                        return value,entry:GetFullName()
                    end
                end
            end
        end
    end
    return nil
end
function Trade:GetPoints()
    return observedPoints()
end
-- Read-only gate for the user's one-time auto-buy authorization. Being armed
-- does not authorize guessing a balance or repeating an unresolved purchase.
function Trade:AutoBuyReadiness()
    if boughtThisRuntime or blockedUntilReload then return false,"Previous purchase/transaction completed or unresolved" end
    if not config then return false,"Halloween Exchange not initialized" end
    local category=SHOP[config:Get("HalloweenRewardCategory")]
    local selected=tostring(config:Get("HalloweenRewardTarget") or "")
    if not category then return false,"Select a valid Halloween reward category" end
    local price=nil
    for name,item in pairs(category.items) do
        if selected==name.." - "..tostring(item.price).." points" then
            price=item.price
            break
        end
    end
    if not price then return false,"Select a listed reward before enabling Auto Buy" end
    local points=self:GetPoints()
    if points==nil then return false,"Waiting for verified Halloween event points" end
    if points<price then
        return false,("Waiting for event points: %d/%d"):format(points,price)
    end
    return true,("Enough verified points: %d/%d"):format(points,price)
end
function Trade:InspectPoints()
    local found,path=self:GetPoints()
    if found then
        log("INFO","[Balance] Event points="..tostring(found).." source="..tostring(path))
        return true,("Verified event point balance: %d"):format(found)
    end
    local hints={}
    local roots={}
    for _,name in ipairs({"PlayerStats","leaderstats"}) do
        local root=Player:FindFirstChild(name)
        if root then roots[#roots+1]=root end
    end
    for _,root in ipairs(roots) do
        if root then
            local checked=0
            for _,entry in ipairs(root:GetDescendants()) do
                checked=checked+1
                if checked>300 then break end
                local n=tostring(entry.Name):lower()
                if (n:find("halloween",1,true) or n:find("candy",1,true)
                    or n:find("event",1,true) or n:find("point",1,true)) and
                    #hints<12 and (entry:IsA("ValueBase") or entry:IsA("Folder")) then
                    hints[#hints+1]=entry.Name.." ("..entry.ClassName..")"
                end
            end
        end
    end
    log("WARN","[Balance] No verified event-specific numeric points. Candidate stat labels: "..
        (#hints>0 and table.concat(hints,", ") or "none visible"))
    return false,"Event-point balance not verified (details in Console)"
end
local function clean(t)
    return tostring(t or ""):lower():gsub("[%c%p]"," "):gsub("%s+"," "):match("^%s*(.-)%s*$") or ""
end
local function actualVisible(object,gui)
    if not object or not object:IsDescendantOf(gui) then return false end
    local node=object
    while node do
        if node:IsA("GuiObject") and not node.Visible then return false end
        if node:IsA("ScreenGui") and not node.Enabled and node~=hiddenDialogue then return false end
        if node==gui then return true end
        node=node.Parent
    end
    return false
end
local function dialogue()
    local pg=Player:FindFirstChild("PlayerGui")
    local gui=pg and pg:FindFirstChild("DialogueGui")
    if gui and gui:IsA("ScreenGui") and not gui.Enabled and gui~=hiddenDialogue then return nil end
    return gui
end
local function hideJackRendering()
    if not config or config:Get("HalloweenFastDialogue")~=true then return false end
    if type(firesignal)~="function" and type(getconnections)~="function" then
        log("WARN","[Jack] Hidden dialogue unavailable: executor lacks internal click support")
        return false
    end
    local gui=dialogue()
    if not gui or not gui:IsA("ScreenGui") or gui~=Player.PlayerGui:FindFirstChild("DialogueGui") then
        return false
    end
    restoreJackRendering()
    hiddenDialogue=gui
    hiddenOriginallyEnabled=gui.Enabled
    hiddenConn=gui:GetPropertyChangedSignal("Enabled"):Connect(function()
        if hiddenDialogue==gui and gui.Enabled then gui.Enabled=false end
    end)
    gui.Enabled=false
    log("INFO","[Jack] Hidden dialogue active; underlying GUI kept for exact option checks")
    return true
end

-- Only a visible, exactly labelled OptionN is eligible for an automatic click.
local function findOption(wantedOption,wantedText)
    local gui=dialogue()
    if not gui then return nil end
    for _,node in ipairs(gui:GetDescendants()) do
        if node.Name==wantedOption and node:IsA("GuiObject") and actualVisible(node,gui) then
            local fragments={}
            if node:IsA("TextButton") and node.Text~="" then fragments[#fragments+1]=node.Text end
            for _,d in ipairs(node:GetDescendants()) do
                if (d:IsA("TextLabel") or d:IsA("TextButton")) and actualVisible(d,gui)
                    and type(d.Text)=="string" and d.Text~="" then
                    fragments[#fragments+1]=d.Text
                end
            end
            local matches=false
            for _,fragment in ipairs(fragments) do
                if clean(fragment)==clean(wantedText) then matches=true; break end
            end
            if matches then
                local button=node:IsA("GuiButton") and node
                    or node:FindFirstChildWhichIsA("GuiButton",true)
                if button and actualVisible(button,gui) then return button end
            end
        end
    end
    return nil
end
local function awaitOption(option,label,timeout)
    local deadline=tick()+(timeout or 6)
    while tick()<deadline and not blockedUntilReload do
        local candidate=findOption(option,label)
        if candidate then return candidate end
        task.wait(0.12)
    end
    return nil
end
local function clickOnce(button)
    if not button or not button.Parent then return false,"missing button" end
    local signal=button.MouseButton1Click
    if type(getconnections)=="function" then
        local ok,connections=pcall(getconnections,signal)
        if ok and type(connections)=="table" then
            for _,connection in ipairs(connections) do
                local fire,fn,active
                pcall(function() fire=connection.Fire end)
                pcall(function() fn=connection.Function end)
                pcall(function() active=connection.Enabled end)
                if active~=false and (type(fire)=="function" or type(fn)=="function") then
                    -- Dispatch one observed UI callback. Never invoke a guessed remote.
                    if type(fire)=="function" then
                        local dispatched=pcall(function() connection:Fire() end)
                        if dispatched then return true,"bound-connection" end
                    else
                        local dispatched=pcall(fn)
                        if dispatched then return true,"bound-function" end
                    end
                    return false,"bound callback failed"
                end
            end
        end
    end
    if type(firesignal)=="function" then
        local ok=pcall(firesignal,signal)
        if ok then return true,"firesignal" end
    end
    -- No internal callback: restore rendering before the compatibility click.
    if hiddenDialogue then
        log("WARN","[Jack] Internal click unsupported for option; switching back to visible mode")
        restoreJackRendering()
        task.wait()
    end
    if button.AbsoluteSize.X>0 and button.AbsoluteSize.Y>0 then
        local ok=pcall(function()
            local p,z=button.AbsolutePosition,button.AbsoluteSize
            local x,y=p.X+z.X/2,p.Y+z.Y/2
            VirtualInputManager:SendMouseButtonEvent(x,y,0,true,game,0)
            VirtualInputManager:SendMouseButtonEvent(x,y,0,false,game,0)
        end)
        if ok then return true,"rendered-click" end
    end
    return false,"no working click route"
end
local function safeToTrade(source)
    if blockedUntilReload then return false,"Previous Halloween result unresolved; reload to retry" end
    if not config then return false,"Halloween trade not initialized" end
    local auto=source=="event-farm" or source=="farm-checkpoint" or source=="auto-idle"
    if auto then
        if not (modules.Farm and modules.Farm.IsHalloweenTradeActive
            and modules.Farm:IsHalloweenTradeActive()) then
            return false,"Jack automation does not own movement"
        end
        if source=="event-farm" and
            (config:Get("EventItemsFarmEnabled")~=true or config:Get("FarmEnabled")==true) then
            return false,"Event Farm no longer owns collection"
        end
        if source=="farm-checkpoint" and
            (config:Get("FarmEnabled")~=true or config:Get("EventItemsFarmEnabled")==true) then
            return false,"Normal Farm no longer owns safe trade checkpoint"
        end
        if source=="auto-idle" and
            (config:Get("FarmEnabled")==true or config:Get("EventItemsFarmEnabled")==true) then
            return false,"Idle automation no longer has movement ownership"
        end
    else
        if config:Get("EventItemsFarmEnabled") or config:Get("FarmEnabled") then
            return false,"Disable Item Farm / Events Items Farm for manual trading"
        end
    end
    for _,flag in ipairs({"StandFarmEnabled","QuestFarmEnabled","NPCFarmEnabled","AutoPrestige"}) do
        if config:Get(flag)==true then return false,"Another farm is enabled: "..flag end
    end
    if modules.CommunityFeatures and modules.CommunityFeatures.IsPiloting
        and modules.CommunityFeatures:IsPiloting() then return false,"Stand Pilot active" end
    if not auto and modules.Farm and modules.Farm.IsBusy
        and modules.Farm:IsBusy() then return false,"Wait until Farm finishes movement/sale" end
    if modules.AutoPrestigeRuntime and modules.AutoPrestigeRuntime.IsBusy
        and modules.AutoPrestigeRuntime:IsBusy() then return false,"Prestige action pending" end
    return true
end
local JACK_NAMES={
    ["jack, the cauldron specter"]=true,
    ["halloween event"]=true,
}
local function jackPrompt()
    local root=workspace:FindFirstChild("Dialogues")
    if not root then return nil,"Workspace.Dialogues missing" end
    local best,count=nil,0
    -- Only prompts physically parented under a verified Jack/Halloween NPC.
    for _,obj in ipairs(root:GetDescendants()) do
        if obj:IsA("ProximityPrompt") then
            local parent=obj.Parent
            local isJack=false
            while parent and parent~=root do
                if JACK_NAMES[parent.Name:lower()] then isJack=true;break end
                parent=parent.Parent
            end
            if isJack then
                count=count+1
                best=obj
            end
        end
    end
    if count==1 then return best,best:GetFullName() end
    return nil,count>1 and ("ambiguous Jack prompts: "..tostring(count))
        or "Jack ProximityPrompt not currently streamed"
end
local function findDefinition()
    for _,rootName in ipairs({"NewDialogue","Dialogue"}) do
        local root=ReplicatedStorage:FindFirstChild(rootName)
        if root then
            for _,npcName in ipairs({"Jack, The Cauldron Specter","Halloween Event"}) do
                local target=root:FindFirstChild(npcName)
                if target then return target,target:GetFullName() end
            end
        end
    end
    return nil
end
local function waitForJackOptions(timeout)
    local deadline=tick()+timeout
    while tick()<deadline do
        if findOption("Option2","I want to turn in my candy.")
            and findOption("Option3","I want to use my points!") then
            return true
        end
        task.wait(0.12)
    end
    return false
end
local function openJack()
    -- Wait until previous dialogues finish, but do not overwrite other NPC conversations.
    local deadline=tick()+3
    while dialogue() and tick()<deadline do task.wait(0.12) end
    if dialogue() then return false,"Close any existing dialogue before using Jack" end
    restoreJackRendering()
    local prompt,path=jackPrompt()
    if prompt and type(fireproximityprompt)=="function" then
        log("INFO","[Jack] Opening via live ProximityPrompt: "..path)
        local ok,err=pcall(fireproximityprompt,prompt)
        if ok and waitForJackOptions(4.5) then
            activeJackGui=dialogue()
            hideJackRendering()
            return true,"Live Jack prompt confirmed"
        end
        -- A prompt that failed to open might be out of streaming/range.
        log("WARN","[Jack] Live prompt did not reveal expected options; checking exact dialogue definition")
        if dialogue() then return false,"Jack dialogue opened with unexpected options; no action sent" end
    end
    local definition,definitionPath=findDefinition()
    local char=Player.Character
    local remote=char and char:FindFirstChild("RemoteEvent")
    if not definition or not remote then
        local reason=not definition and "matching Jack definition missing" or "character RemoteEvent missing"
        log("WARN","[Jack] "..tostring(path or "no live prompt").."; "..reason)
        return false,"Jack dialogue not opened ("..reason.."); no candy spent"
    end
    log("INFO","[Jack] Opening via exact definition: "..definitionPath)
    local ok,err=pcall(function() remote:FireServer("PromptTriggered",definition) end)
    if not ok then
        log("WARN","[Jack] PromptTriggered failed: "..tostring(err))
        return false,"Jack dialogue request failed"
    end
    if waitForJackOptions(5) then
        activeJackGui=dialogue()
        hideJackRendering()
        return true,"Jack dialogue confirmed"
    end
    return false,"Jack did not show verified Turn-In/Shop options; no candy spent"
end
-- Jack's post-turn-in message is an ordinary CLICK TO CONTINUE page,
-- not an OptionN. The candy deduction is already confirmed at this point.
-- Only advance the exact GUI that our own openJack() recognized, and only on
-- the verified "You now have N points" result. No speculative purchases or
-- remote actions; bounded attempts prevent a stuck hidden dialogue.
-- Resolve the final Jack result using the candy deduction ALREADY verified
-- by TurnInCandy, not the visibility of a typewriter TextLabel. During the
-- Invisible Jack mode the ScreenGui is disabled and the visible() predicate
-- can suppress the terminal string even while the final dialogue exists.
-- Never guess the next dialogue option or create a purchase request.
local function jackFinalPageState(owned)
    local textVerified=false
    for _,node in ipairs(owned:GetDescendants()) do
        if (node:IsA("TextLabel") or node:IsA("TextButton")
            or node:IsA("TextBox")) and type(node.Text)=="string" then
            local t=clean(node.Text)
            if t:find("you now have",1,true) and t:find("point",1,true) then
                textVerified=true
                break
            end
        end
    end
    -- An option is never a confirmation page. Its actions could spend points;
    -- do not call any continuation callback while real options are active.
    local choices=owned:FindFirstChild("Options",true)
    if choices then
        for _,node in ipairs(choices:GetDescendants()) do
            if node:IsA("GuiButton") and actualVisible(node,owned) then
                return false,textVerified,nil,"visible options still active"
            end
        end
    end
    local control=owned:FindFirstChild("ClickContinue",true)
    local button=control and (control:IsA("GuiButton") and control
        or control:FindFirstChildWhichIsA("GuiButton",true))
    return button~=nil,textVerified,button,
        control and (button and "continue ready" or "continue is not a GuiButton")
            or "continue control missing"
end

local function closeConfirmedJackTurnInResult()
    local owned=activeJackGui
    if not owned then return false,"Jack dialogue identity missing" end
    local pg=Player:FindFirstChild("PlayerGui")
    local started=tick()
    local deadline=started+5.5
    local attempts=0
    local revealed=false
    local sawText=false
    local status="result not ready"
    -- TurnInCandy only invokes this after detecting inventory candy decrease.
    -- Wait briefly for the YBA dialogue to leave Option2 and show Continue.
    while tick()<deadline do
        local current=pg and pg:FindFirstChild("DialogueGui")
        if not current or not owned.Parent then
            log("INFO","[TurnIn][Close] Jack dialogue closed after "..tostring(attempts).." Continue dispatch(es)")
            return true,"closed"
        end
        if current~=owned then return false,"Jack dialogue replaced before cleanup" end
        local ready,terminal,button,reason=jackFinalPageState(owned)
        sawText=sawText or terminal
        status=reason
        local elapsed=tick()-started
        if not revealed and hiddenDialogue==owned and elapsed>=0.65
            and (not ready or not terminal) then
            -- Fallback only for the verified Jack dialogue. Some YBA clients
            -- suspend text/typewriter updates while ScreenGui.Enabled=false.
            restoreJackRendering()
            revealed=true
            log("INFO","[TurnIn][Close] Temporarily restored final Jack page for Continue recovery")
        end
        if ready and (terminal or elapsed>=0.55) then
            if attempts>=4 then break end
            local clicked,route=clickOnce(button)
            if not clicked then
                status="Continue dispatch failed: "..tostring(route)
                if not revealed and hiddenDialogue==owned then
                    restoreJackRendering()
                    revealed=true
                    task.wait(0.12)
                else
                    break
                end
            else
                attempts=attempts+1
                log("INFO",("[TurnIn][Close] Continue dispatched %d/4 via %s (pointsText=%s)"):
                    format(attempts,tostring(route),tostring(terminal)))
                local untilTime=math.min(deadline,tick()+0.65)
                while tick()<untilTime do
                    if not owned.Parent or not pg or pg:FindFirstChild("DialogueGui")~=owned then
                        log("INFO","[TurnIn][Close] Final Jack result dismissed")
                        return true,"closed"
                    end
                    task.wait(0.07)
                end
            end
        else
            task.wait(0.10)
        end
    end
    log("WARN",("[TurnIn][Close] Could not close final GUI; attempts=%d pointsText=%s lastState=%s"):
        format(attempts,tostring(sawText),tostring(status)))
    return false,"Jack final Continue unresolved ("..tostring(status)..")"
end

local function action(source,job,operation)
    if busy then return false,"Another Halloween transaction is pending" end
    local allowed,reason=safeToTrade(source)
    if not allowed then return false,reason end
    busy=true
    activeJackGui=nil
    local original,character,hrp=nil,nil,nil
    if source=="event-farm" or source=="farm-checkpoint" or source=="auto-idle" then
        character=Player.Character
        hrp=character and character:FindFirstChild("HumanoidRootPart")
        if not hrp then busy=false;return false,"Player root not available for Jack trip" end
        original=hrp.CFrame
        local moved,moveReason=modules.CommunityFeatures:TeleportToLandmark("jack",true)
        if not moved then
            busy=false
            log("WARN","[Jack] Automatic transaction could not reach Jack: "..tostring(moveReason))
            return false,"Unable to reach Jack for automatic trade; "..tostring(moveReason)
        end
        log("INFO","[Jack] Automatic exchange visited live Jack location; returning after transaction.")
        task.wait(0.35)
    end
    local ok,success,message=pcall(job)
    local stuckResult=false
    if ok and success and operation=="turn-in" then
        local closed,why=closeConfirmedJackTurnInResult()
        if not closed then
            blockedUntilReload=true
            stuckResult=true
            log("WARN","[TurnIn][Close] "..tostring(why)..
                "; candy delivery confirmed, further Jack automation blocked")
            message=tostring(message).."; final Jack dialogue still open: close it manually"
        end
    end
    -- Restore rendering only after attempting the verified final Continue.
    -- If cleanup fails, show the GUI so the user can manually dismiss it.
    restoreJackRendering()
    activeJackGui=nil
    if original and not stuckResult then
        local restored=Player.Character==character and hrp and hrp.Parent
            and modules.Movement and modules.Movement:Teleport(original)
        if not restored then
            blockedUntilReload=true
            log("WARN","[Jack] Return to original Safe Spot failed; automatic retries blocked.")
            success=false
            message="Jack transaction ended but character could not be restored; stop auto trade"
        else
            log("INFO","[Jack] Character restored to previous Event Farm position.")
        end
    end
    if stuckResult then
        log("WARN","[TurnIn][Close] Stayed near Jack for manual dialogue recovery")
    end
    busy=false
    if not ok then log("WARN","[Trade] "..tostring(success));return false,"Halloween transaction failed; check Console" end
    return success,message
end
function Trade:TurnInCandy(source)
    return action(source,function()
        local before=candies()
        if before<=0 then return false,"No event candy in Backpack/Character" end
        local beforePoints=self:GetPoints()
        local opened,info=openJack()
        if not opened then return false,info end
        local choice=awaitOption("Option2","I want to turn in my candy.",6)
        if not choice then return false,"Expected Jack Option2 not visible; no candy submitted" end
        local clicked,route=clickOnce(choice)
        if not clicked then return false,route end
        log("INFO",("[TurnIn] Option2 dispatched via %s; candy before=%d; points before=%s"):format(
            route,before,tostring(beforePoints)))
        local deadline=tick()+7
        local reduction=0
        while tick()<deadline do
            local after=candies()
            local points=self:GetPoints()
            if after<before then reduction=math.max(reduction,before-after) end
            if reduction>0 and (not beforePoints or not points or points>beforePoints) then
                local pointsNote=(beforePoints and points)
                    and ("; points "..tostring(beforePoints).." -> "..tostring(points))
                    or "; event-point counter not exposed"
                log("INFO",("[TurnIn] Inventory decreased by %d candy%s"):format(reduction,pointsNote))
                return true,"Candy count decreased by "..reduction..pointsNote
            end
            task.wait(0.16)
        end
        if reduction>0 then
            blockedUntilReload=true
            log("WARN","[TurnIn] Candy decreased but event point balance did not rise within 7s.")
            return false,"Candy decreased but points did not increase; inspect event currency before retrying"
        end
        blockedUntilReload=true
        log("WARN","[TurnIn] Option2 submitted but inventory not reduced; retry blocked.")
        return false,"Turn-In result unresolved; no automatic retry this runtime"
    end,"turn-in")
end
function Trade:BuySelectedReward(source)
    return action(source,function()
        if boughtThisRuntime then return false,"Only one purchase attempt per runtime (reload for another)" end
        local catName=config:Get("HalloweenRewardCategory")
        local itemSelection=tostring(config:Get("HalloweenRewardTarget") or "")
        local category=SHOP[catName]
        if not category then return false,"Choose a valid Halloween category" end
        local chosen,price,label
        for name,entry in pairs(category.items) do
            local full=name.." - "..tostring(entry.price).." points"
            if itemSelection==full then chosen=entry;price=entry.price;label=name;break end
        end
        if not chosen then return false,"Choose a reward from the verified preview first" end
        local points,path=self:GetPoints()
        if not points then
            log("WARN","[Buy] No verified Halloween point balance; abort before selecting an item")
            self:InspectPoints()
            return false,"Halloween point balance not exposed; purchase locked, no points spent"
        end
        if points<price then return false,("Not enough event points: %d/%d"):format(points,price) end
        local opened,info=openJack()
        if not opened then return false,info end
        local root=awaitOption("Option3","I want to use my points!",6)
        if not root then return false,"Shop Option3 not confirmed" end
        local selected,route=clickOnce(root)
        if not selected then return false,route end
        local catChoice=awaitOption(category.option,catName,6)
        if not catChoice then return false,"Category not confirmed; stopped without buying" end
        selected,route=clickOnce(catChoice)
        if not selected then return false,route end
        local itemChoice=awaitOption(chosen.option,label.." - "..tostring(price),6)
        if not itemChoice then return false,"Reward/price page changed; stopped without buying" end
        local currentPoints=self:GetPoints()
        if currentPoints~=points then return false,"Point balance changed during navigation; purchase cancelled" end
        -- This may spend points immediately. One explicit action; never press
        -- unknown confirmation screens and never retry an uncertain transaction.
        boughtThisRuntime=true
        selected,route=clickOnce(itemChoice)
        if not selected then
            blockedUntilReload=true
            return false,"Purchase callback failed; retry locked for this runtime"
        end
        log("INFO",("[Buy] Requested once: %s for %d points via %s"):format(label,price,route))
        local deadline=tick()+6
        while tick()<deadline do
            local after=self:GetPoints()
            if after and after<=points-price then
                log("INFO",("[Buy] Point deduction confirmed: %s -> %s, reward=%s"):format(points,after,label))
                return true,"Purchased "..label.."; point deduction confirmed"
            end
            task.wait(0.2)
        end
        blockedUntilReload=true
        log("WARN","[Buy] Item selection sent, but point deduction not verified. No retry or confirmation click.")
        return false,"Purchase result unresolved. Check inventory/points manually; no retry this runtime"
    end)
end
function Trade:IsBusy() return busy end
function Trade:Init(all)
    modules,config,logger=all,all.Config,all.RuntimeLog
    log("INFO","Halloween Exchange beta loaded; optional Turn-In and guarded one-shot Buy.")
end
function Trade:Destroy()
    restoreJackRendering()
    activeJackGui=nil
    blockedUntilReload=true
    config=nil
end
Bundle.HalloweenExchange = Trade

end

return Bundle
