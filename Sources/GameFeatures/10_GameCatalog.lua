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
    if all.TaskManager and type(all.TaskManager.Scope)=="function" then taskScope=all.TaskManager:Scope("GameFeatures") end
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
    -- 2026 Christmas event fallback names (Trello may sync these separately).
    "Regal Aurora",
    "Red-Nosed Monster",
    "Pine Experience",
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

-- Official YBA Trading Tier List v1.81: all 255 skin rows from the supplied PDF.
-- Columns: skin;original stand;stand #;stand points;rarity;rarity points;event bonus;limited value;post-v1.3 bonus;total.
-- The sheet's colored score bands establish these floors: S+ 1762.5, S 1337.5,
-- A 925, B 650, C 450, D 237.5, F below 237.5. Keep Valuable Skin uses A and above.
local SKIN_TIER_DATA = [=[
-- Christmas 2026 estimates use the existing v1.81 component weights; these are provisional until the official Trello tier sheet is updated.
Regal Aurora;The World Over Heaven;40;1200;Legendary;600;150;700;450;3100
Crazy Overseer Requiem;Crazy Diamond Requiem;41;1100;Legendary;600;150;700;450;3000
Wendigo;Tusk Act 4;35;900;Legendary;600;150;700;450;2800
Made in Christmas Future;Made in Heaven;31;800;Legendary;600;150;700;450;2700
Go/Jo;Shadow The World;39;1100;Legendary;450;112.5;700;337.5;2700
Mirage of Phantoms;The World Over Heaven;40;1200;Epic;400;100;700;300;2700
Bride's Requiem;Crazy Diamond Requiem;41;1200;Epic;400;100;700;300;2700
Revenant Diamond;Crazy Diamond Requiem;41;1100;Epic;400;100;700;300;2600
The Waifu;The World;8;250;Epic;400;100;1750;0;2500
Shadow The World;The World;8;250;Epic;400;100;1750;0;2500
Aang;Weather Report;28;600;Legendary;600;150;700;450;2500
SCP-106;Diver Down;29;600;Legendary;600;150;700;450;2500
Candy Cane World;Shadow The World;39;1100;Epic;300;75;700;225;2400
The Bunny Devil;Chariot Requiem;24;350;Legendary;600;150;700;450;2250
Ghostface;Chariot Requiem;24;350;Legendary;600;150;700;450;2250
Horseman of Heaven;Made in Heaven;31;800;Legendary;600;150;700;0;2250
The Waifu Over Heaven;The World Over Heaven;40;1200;Legendary;600;0;0;450;2250
Fused Zamasu;The World Over Heaven;40;1200;Legendary;600;0;0;450;2250
Crazy Overseer;Crazy Diamond;10;250;Legendary;600;150;700;450;2150
Chopper;Crazy Diamond Requiem;41;1100;Legendary;600;0;0;450;2150
Crazy Idol Requiem;Crazy Diamond Requiem;41;1100;Legendary;600;0;0;450;2150
Fury Nautilodaunt;Diver Down;29;600;Epic;400;100;700;300;2100
Xenoraptor;Scary Monsters;32;150;Legendary;600;150;700;450;2050
Bloodthirster;Anubis;6;100;Legendary;600;150;700;450;2000
The Doorman;Mr. President;20;0;Legendary;600;150;700;450;1900
Nah I'd Win;Shadow The World;39;1100;Legendary;450;0;0;337.5;1887.5
Booette;Shadow The World;39;1100;Legendary;450;0;0;337.5;1887.5
Scarecrow;Chariot Requiem;24;350;Epic;400;100;700;300;1850
Snake of Christmas Past;Whitesnake;27;250;Legendary;450;112.5;700;337.5;1850
The Grinch;Whitesnake;27;250;Legendary;450;112.5;700;337.5;1850
Light Bringer;The World Over Heaven;40;1200;Legendary;600;0;0;0;1800
Mecha Diamond;Crazy Diamond Requiem;41;1100;Epic;400;0;0;300;1800
Diamondhead;Crazy Diamond Requiem;41;1100;Epic;400;0;0;300;1800
Grim Reaper;King Crimson Requiem;43;500;Legendary;300;75;700;225;1800
Haunted Jack-O-Platinum;Star Platinum: The World;9;500;Legendary;450;112.5;700;0;1762.5
Nether Report;Weather Report;28;600;Uncommon;200;50;700;150;1700
Red-Nosed Monster;Scary Monsters;32;150;Epic;400;100;700;300;1650
Korra;Weather Report;28;600;Legendary;600;0;0;450;1650
Zeus (GOW);Weather Report;28;600;Legendary;600;0;0;450;1650
Bondrewd;Diver Down;29;600;Legendary;600;0;0;450;1650
Diva Down;Diver Down;29;600;Legendary;600;0;0;450;1650
Scary TWAU;The World Alternate Universe;36;150;Epic;400;100;700;300;1650
Buggy D. Clown;Shadow The World;39;1100;Epic;300;0;0;225;1625
Shadow The Waifu;Shadow The World;39;1100;Epic;300;0;0;225;1625
Snow Golem;Magician's Red;2;100;Epic;400;100;700;300;1600
Sheared Snow Golem;Magician's Red;2;100;Epic;400;100;700;300;1600
Roasted Turkey;Magician's Red;2;100;Epic;400;100;700;300;1600
Helsing's Crossbow;Sex Pistols;17;100;Epic;400;100;700;300;1600
Retro The World Over Heaven;The World Over Heaven;40;1200;Epic;400;0;0;0;1600
Ghost World;The World;8;250;Legendary;600;0;700;0;1550
Devil's Moon;C-Moon;30;600;Epic;200;50;700;0;1550
Merry & Sweet;Soft & Wet;37;150;Epic;400;0;700;300;1550
Wispy Willow;Gold Experience Requiem;25;500;Epic;300;0;700;0;1500
Tomb Crypt Tusk;Tusk Act 4;35;900;Legendary;600;0;0;0;1500
Jack-o-Platinum;Star Platinum;1;250;Epic;400;100;700;0;1450
Pilgrim Platinum;Star Platinum;1;250;Epic;400;100;700;0;1450
Festive World;The World;8;250;Epic;400;100;700;0;1450
Festive Platinum;Star Platinum: The World;9;500;Epic;200;50;700;0;1450
FrostBite;Killer Queen;13;250;Epic;400;100;700;0;1450
Crazy Sapphire Requiem;Crazy Diamond Requiem;41;1100;Uncommon;200;0;0;150;1450
Gilded Diamond;Crazy Diamond Requiem;41;1100;Uncommon;200;0;0;150;1450
Bell Pepper;Chili Pepper Alternate Universe;42;450;Epic;300;0;700;0;1450
Electric Turkey;Red Hot Chili Pepper;12;100;Epic;300;75;700;225;1400
Shanks;Chariot Requiem;24;350;Legendary;600;0;0;450;1400
Mr Jukes Angels;Made in Heaven;31;800;Legendary;600;0;0;0;1400
The World Under Hell;The World Over Heaven;40;1200;Uncommon;200;0;0;0;1400
Killer Queen: Bites the Ice;Killer Queen: Bites the Dust;14;500;Uncommon;150;0;700;0;1350
King Peppermint;King Crimson;23;250;Epic;400;0;700;0;1350
Tyrant Crimson;King Crimson;23;250;Epic;400;0;700;0;1350
Jester Crimson;King Crimson;23;250;Uncommon;200;50;700;150;1350
Pumpkin Patch;Stone Free;26;250;Uncommon;200;50;700;150;1350
Festive Free;Stone Free;26;250;Uncommon;200;50;700;150;1350
Pine Experience;Gold Experience;15;250;Uncommon;200;50;700;150;1350
King Krampus;King Crimson Requiem;43;500;Uncommon;150;0;700;0;1350
Moon of Christmas Present;C-Moon;30;600;Common;37.5;0;700;0;1337.5
Spirit Bomb Sword;Anubis;6;100;Epic;400;100;700;0;1300
Arlong;The World;8;250;Legendary;600;0;0;450;1300
Neon Ascension Diamond;Crazy Diamond;10;250;Legendary;600;0;0;450;1300
Weather Reporter;Weather Report;28;600;Epic;400;0;0;300;1300
Zeus (OP);Weather Report;28;600;Epic;400;0;0;300;1300
Nautilodaunt;Diver Down;29;600;Epic;400;0;0;300;1300
Cthulhu;Diver Down;29;600;Epic;400;0;0;300;1300
Tusk Dark Determination;Tusk Act 4;35;900;Epic;400;0;0;0;1300
Hollow Ace;Cream;7;100;Legendary;450;0;700;0;1250
The Noob Over Heaven;The World Over Heaven;40;1200;-;50;0;0;0;1250
Spearmint Chariot;Silver Chariot;5;100;Epic;400;0;700;0;1200
Sumo World;The World;8;250;Uncommon;200;50;700;0;1200
The Gifter;The Hand;11;100;Epic;400;0;700;0;1200
Vexus Crimson;King Crimson;23;250;Uncommon;200;50;700;0;1200
One Above All;Made in Heaven;31;800;Epic;400;0;0;0;1200
Jade Serenity;Crazy Diamond Requiem;41;1100;Common;50;0;0;37.5;1187.5
Volcanic Diamond;Crazy Diamond Requiem;41;1100;Common;50;0;0;37.5;1187.5
Undead Flare;Magician's Red;2;100;Uncommon;200;0;700;150;1150
Blade of The Exile;Anubis;6;100;Legendary;600;0;0;450;1150
Joe's Pride;Anubis;6;100;Legendary;600;0;0;450;1150
Headhunter;Sex Pistols;17;100;Legendary;600;0;0;450;1150
Whisper;Sex Pistols;17;100;Legendary;600;0;0;450;1150
Aerosleigh;Aerosmith;18;100;Epic;200;0;700;150;1150
STW Alternate;Shadow The World;39;1100;Common;50;0;0;0;1150
Sumo Platinum;Star Platinum;1;250;Uncommon;150;37.5;700;0;1137.5
Cornsnake;Whitesnake;27;250;Uncommon;150;37.5;700;0;1137.5
Polar President;Mr. President;20;0;Epic;400;0;700;0;1100
Golden Retribution;Tusk Act 4;35;900;Uncommon;200;0;0;0;1100
The Nutcracker;Sticky Fingers;0;100;Epic;300;0;700;0;1100
Holiday Tangle;Hermit Purple;3;50;Epic;300;0;700;0;1050
Astral Enigma;Gold Experience Requiem;25;500;Legendary;300;0;0;225;1025
Sukuna;King Crimson Requiem;43;500;Legendary;300;0;0;225;1025
Rouge Ninja;King Crimson Requiem;43;500;Legendary;300;0;0;225;1025
Ice Cold Chilli Pepper;Red Hot Chili Pepper;12;100;Uncommon;200;0;700;0;1000
Cursed Aero Platinum;Aerosmith;18;100;Epic;200;0;700;0;1000
Made in Pibble;Made in Heaven;31;800;Uncommon;200;0;0;0;1000
Dead Experience;Gold Experience;15;250;Common;25;0;700;18.75;993.75
Crimson Mist;Purple Haze;19;100;Uncommon;100;0;700;75;975
Zenitsu;Chili Pepper Alternate Universe;42;450;Legendary;300;0;0;225;975
Killua;Chili Pepper Alternate Universe;42;450;Legendary;300;0;0;225;975
Autumn Vines;Hermit Purple;3;50;Uncommon;100;25;700;75;950
Cream Nog;Cream;7;100;Uncommon;150;0;700;0;950
Crazy Idol;Crazy Diamond;10;250;Epic;400;0;0;300;950
Elizabeth Liones;Crazy Diamond;10;250;Epic;400;0;0;300;950
Sakara;Crazy Diamond;10;250;Epic;400;0;0;300;950
Glacier Trackstar;White Album;22;100;Uncommon;150;0;700;0;950
●●|●●●●●|●●|●;Stone Free;26;250;Epic;400;0;0;300;950
Stormy;Weather Report;28;600;Uncommon;200;0;0;150;950
Weathersnake;Weather Report;28;600;Uncommon;200;0;0;150;950
Mermaid;Diver Down;29;600;Uncommon;200;0;0;150;950
Deep Sea Diver;Diver Down;29;600;Uncommon;200;0;0;150;950
Heaven ACT 4;Tusk Act 4;35;900;Common;50;0;0;0;950
Smelter Chariot;Silver Chariot;5;100;Uncommon;100;25;700;0;925
Hierophant Frost;Hierophant Green;4;100;Common;50;12.5;700;37.5;900
Tākoizu Dragon;Beach Boy;21;0;Epic;200;0;700;0;900
Yuki Tsukumo;C-Moon;30;600;Legendary;300;0;0;0;900
TWAU Over Heaven;The World Alternate Universe;36;150;Common;50;0;700;0;900
Doodle Bop;Soft & Wet: Go Beyond;38;600;Legendary;300;0;0;0;900
Undead Hand;The Hand;11;100;Common;32.5;0;700;24.375;856.875
Shadow Killer Queen;Killer Queen;13;250;Legendary;600;0;0;0;850
Elf Pistol;Sex Pistols;17;100;Common;50;0;700;0;850
Comic Venom Spider-Man;Stone Free;26;250;Legendary;600;0;0;0;850
Forged by Hell;Made in Heaven;31;800;Common;50;0;0;0;850
Goku Black;King Crimson Requiem;43;500;Epic;200;0;0;150;850
Pyro;Magician's Red;2;100;Epic;400;0;0;300;800
SCP-049;Killer Queen: Bites the Dust;14;500;Legendary;300;0;0;0;800
Casull;Sex Pistols;17;100;Epic;400;0;0;300;800
Gummy Worm;Beach Boy;21;0;Uncommon;100;0;700;0;800
Lord Boros;Gold Experience Requiem;25;500;Legendary;300;0;0;0;800
Vela Nova;C-Moon;30;600;Epic;200;0;0;0;800
The Control Devil;Chariot Requiem;24;350;Epic;400;0;0;0;750
Scary Monsters: The World Alternate Universe;Scary Monsters;32;150;Legendary;600;0;0;0;750
Hidden Leaf Hero;D4C;33;150;Legendary;600;0;0;0;750
Neco Arc;D4C: Love Train;34;450;Legendary;300;0;0;0;750
Deadeye Drifter;The World Alternate Universe;36;150;Legendary;600;0;0;0;750
Spunch Bop;Soft & Wet;37;150;Legendary;600;0;0;0;750
Luffy Gear 4;Star Platinum;1;250;Legendary;450;0;0;0;700
Ace;Magician's Red;2;100;Legendary;600;0;0;0;700
Mr. Tentacles;Hierophant Green;4;100;Legendary;600;0;0;0;700
Elucidator & Dark Repulser;Anubis;6;100;Legendary;600;0;0;0;700
Star Waifu: The World;Star Platinum: The World;9;500;Epic;200;0;0;0;700
Digital Star Platinum;Star Platinum: The World;9;500;Epic;200;0;0;0;700
Golden Frieza;Red Hot Chili Pepper;12;100;Legendary;600;0;0;0;700
Charged Creeper Queen;Killer Queen: Bites the Dust;14;500;Epic;200;0;0;0;700
King of The End;King Crimson;23;250;Legendary;450;0;0;0;700
Sailor S&W;Soft & Wet: Go Beyond;38;600;Uncommon;100;0;0;0;700
Deimos Crimson;King Crimson Requiem;43;500;Epic;200;0;0;0;700
Anime WR;Weather Report;28;600;Common;50;0;0;37.5;687.5
Manga WR;Weather Report;28;600;Common;50;0;0;37.5;687.5
Bubblegum Diver Down;Diver Down;29;600;Common;50;0;0;37.5;687.5
Manga Diver Down;Diver Down;29;600;Common;50;0;0;37.5;687.5
The World's Greatest High;The World;8;250;Epic;400;0;0;0;650
The Waifu v2;The World;8;250;Epic;400;0;0;0;650
Venom;Stone Free;26;250;Epic;400;0;0;0;650
Tsunate;Crazy Diamond;10;250;Uncommon;200;0;0;150;600
Mr. Pekin;Mr. President;20;0;Legendary;600;0;0;0;600
Hexed Spirit Requiem;Gold Experience Requiem;25;500;Uncommon;100;0;0;0;600
Volcanic Spirit Requiem;Gold Experience Requiem;25;500;Uncommon;100;0;0;0;600
Asuna;Silver Chariot;5;100;Legendary;450;0;0;0;550
Thanos;The Hand;11;100;Legendary;450;0;0;0;550
Biblically Accurate Experience;Gold Experience;15;250;Legendary;300;0;0;0;550
Molted Chariot;Chariot Requiem;24;350;Uncommon;200;0;0;0;550
Scary Monsters: Retro The World;Scary Monsters;32;150;Epic;400;0;0;0;550
D4She;D4C;33;150;Epic;400;0;0;0;550
Train To Hell;D4C: Love Train;34;450;Uncommon;100;0;0;0;550
The Waifu Alternate Universe;The World Alternate Universe;36;150;Epic;400;0;0;0;550
Pillage & Plunder;Soft & Wet;37;150;Epic;400;0;0;0;550
Star Platinum: Stone Ocean;Star Platinum: The World;9;500;Common;25;0;0;0;525
Magician's Red Over Heaven;Magician's Red;2;100;Epic;400;0;0;0;500
Muffet;Hierophant Green;4;100;Epic;400;0;0;0;500
Kanshou & Bakuya;Anubis;6;100;Epic;400;0;0;0;500
Kikoku;Anubis;6;100;Epic;400;0;0;0;500
Glock - 18 | Fade;Sex Pistols;17;100;Epic;400;0;0;0;500
Devil Pepper;Chili Pepper Alternate Universe;42;450;Common;25;0;0;18.75;493.75
The Plague Doctor;Chili Pepper Alternate Universe;42;450;Common;25;0;0;18.75;493.75
OVA The World;The World;8;250;Uncommon;200;0;0;0;450
Jade Peace;Crazy Diamond;10;250;Uncommon;200;0;0;0;450
Deimos Queen;Killer Queen;13;250;Uncommon;200;0;0;0;450
Creeper Queen;Killer Queen;13;250;Uncommon;200;0;0;0;450
OVA Emperor;Sex Pistols;17;100;Uncommon;200;0;0;150;450
Stone Platinum;Stone Free;26;250;Uncommon;200;0;0;0;450
Deimos Snake;Whitesnake;27;250;Epic;200;0;0;0;450
OVA Platinum;Star Platinum;1;250;Uncommon;150;0;0;0;400
Baseball Platinum;Star Platinum;1;250;Uncommon;150;0;0;0;400
Star Waifu;Star Platinum;1;250;Uncommon;150;0;0;0;400
Misaka Mikoto;Red Hot Chili Pepper;12;100;Epic;300;0;0;0;400
Yuji Itadori;Sticky Fingers;16;100;Legendary;300;0;0;0;400
O5 Keycard;Mr. President;20;0;Epic;400;0;0;0;400
Warhammer Titan;White Album;22;100;Legendary;300;0;0;0;400
Manga Crimson;King Crimson;23;250;Uncommon;150;0;0;0;400
Scarlet Queen;King Crimson;23;250;Uncommon;150;0;0;0;400
Ghost Chariot;Chariot Requiem;24;350;Common;50;0;0;0;400
Scary Monsters: The World;Scary Monsters;32;150;Uncommon;200;0;0;0;350
Triangle Guard;D4C;33;150;Uncommon;200;0;0;0;350
Neo WORLD;The World Alternate Universe;36;150;Uncommon;200;0;0;0;350
Soft & Starry;Soft & Wet;37;150;Uncommon;200;0;0;0;350
Sorcerer's Red;Magician's Red;2;100;Uncommon;200;0;0;0;300
Eldritch Green;Hierophant Green;4;100;Uncommon;200;0;0;0;300
Sasageyo;Anubis;6;100;Uncommon;200;0;0;0;300
Nocturne;Cream;7;100;Epic;200;0;0;0;300
The World 2;The World;8;250;Common;50;0;0;0;300
Shining Ruby;Crazy Diamond;10;250;Common;50;0;0;0;300
Killer Reveal;Killer Queen;13;250;Common;50;0;0;0;300
Nerf Jolt;Sex Pistols;17;100;Uncommon;200;0;0;0;300
Aerosmith Over Heaven;Aerosmith;18;100;Epic;200;0;0;0;300
Rock Unleashed;Stone Free;26;250;Common;50;0;0;0;300
Gold Platinum;Star Platinum;1;250;Common;32.5;0;0;0;282.5
Action Figure Platinum;Star Platinum;1;250;Common;32.5;0;0;0;282.5
Charmy Green;Star Platinum;1;250;Common;32.5;0;0;0;282.5
Vinegar Crimson;King Crimson;23;250;Common;32.5;0;0;0;282.5
Heaven Spirit;Gold Experience;15;250;Common;25;0;0;0;275
All-Starsnake;Whitesnake;27;250;Common;25;0;0;0;275
Mintsnake;Whitesnake;27;250;Common;25;0;0;0;275
Uber Spy;Silver Chariot;5;100;Uncommon;150;0;0;0;250
Chromo Hando;The Hand;11;100;Uncommon;150;0;0;0;250
Female Hando;The Hand;11;100;Uncommon;150;0;0;0;250
The World: Ultimate;The World Alternate Universe;36;150;Common;50;0;0;37.5;237.5
Magellan;Purple Haze;19;100;Uncommon;100;0;0;0;200
Mr. Joestar;Mr. President;20;0;Uncommon;200;0;0;0;200
Reverse Monsters;Scary Monsters;31;150;Common;50;0;0;0;200
Devil4C;D4C;33;150;Common;50;0;0;0;200
Cracked WORLD;The World Alternate Universe;36;150;Common;50;0;0;0;200
Golden & Wet;Soft & Wet;37;150;Common;50;0;0;0;200
Emperor;Sex Pistols;17;100;Common;50;0;0;37.5;187.5
Star Striped Eagle;Magician's Red;2;100;Common;50;0;0;0;150
Anti Umbral;Hermit Purple;3;50;Uncommon;100;0;0;0;150
Tentacle Purple;Hierophant Green;4;100;Common;50;0;0;0;150
Tentacle Yellow;Hierophant Green;4;100;Common;50;0;0;0;150
Tentacle Black;Hierophant Green;4;100;Common;50;0;0;0;150
Linked Sword;Anubis;6;100;Common;50;0;0;0;150
Glock-18;Sex Pistols;17;100;Common;50;0;0;0;150
OVA Silver Chariot;Silver Chariot;5;100;Common;32.5;0;0;0;132.5
The Other Hand;The Hand;11;100;Common;32.5;0;0;0;132.5
Actually Red Hot Chili Pepper;Red Hot Chili Pepper;12;100;Common;32.5;0;0;0;132.5
Vanilla Ice Cream;Cream;7;100;Common;25;0;0;0;125
Toy Sticky Fingers;Sticky Fingers;16;100;Common;25;0;0;0;125
Pinky Fingers;Sticky Fingers;16;100;Common;25;0;0;0;125
Ms. Aerosmith;Aerosmith;18;100;Common;25;0;0;0;125
Virus Vessel;Purple Haze;19;100;Common;25;0;0;0;125
Frozone;White Album;22;100;Common;25;0;0;0;125
Holly’s Sickness;Hermit Purple;3;50;Common;25;0;0;0;75
Old President;Mr. President;20;0;Common;50;0;0;0;50
Nonosama Bo;Beach Boy;21;0;Common;12.5;0;0;0;12.5
]=]
-- One normalization for catalog construction AND every later lookup. "%w" is
-- ASCII-only in Luau, so a name made only of symbols (the "●●|●●●●●|●●|●" skin)
-- normalizes to "". Such names fall back to their lowercase whitespace-free raw
-- bytes under a "raw:" prefix, which no alphanumeric key can ever equal. The
-- parentheses keep gsub's second return value (the count) out of the result.
local function normalizeTierSkin(name)
    local raw=tostring(name or "")
    local key=(raw:lower():gsub("[^%w]",""))
    if key=="" then
        local rawKey=(raw:lower():gsub("%s+",""))
        if rawKey~="" then key="raw:"..rawKey end
    end
    return key
end
local function tierForPoints(points)
    points=tonumber(points) or 0
    if points>=1762.5 then return "S+" end
    if points>=1337.5 then return "S" end
    if points>=925 then return "A" end
    if points>=650 then return "B" end
    if points>=450 then return "C" end
    if points>=237.5 then return "D" end
    return "F"
end
local skinTierEntries,skinTierByName={},{}
-- EXPECTED_TIER_ROWS is the size of the official v1.81 PDF table. It is checked
-- against rows actually parsed and indexed, never against the raw text alone.
local EXPECTED_TIER_ROWS=258
local tierRows={rawLines=0,parsed=0,malformed=0,duplicate=0,emptyKey=0}
local tierProblems={}
local function noteTierProblem(kind,lineNo,detail)
    if #tierProblems<5 then
        tierProblems[#tierProblems+1]=kind.."@"..tostring(lineNo)..":"..string.sub(tostring(detail),1,48)
    end
end
for line in SKIN_TIER_DATA:gmatch("[^\r\n]+") do
    tierRows.rawLines=tierRows.rawLines+1
    local lineNo=tierRows.rawLines
    local fields=string.split(line,";")
    if #fields~=10 or fields[1]=="" or fields[2]=="" then
        tierRows.malformed=tierRows.malformed+1
        noteTierProblem("malformed("..tostring(#fields).." fields)",lineNo,line)
    else
        local key=normalizeTierSkin(fields[1])
        if key=="" then
            tierRows.emptyKey=tierRows.emptyKey+1
            noteTierProblem("emptyKey",lineNo,fields[1])
        elseif skinTierByName[key] then
            tierRows.duplicate=tierRows.duplicate+1
            noteTierProblem("duplicate",lineNo,fields[1])
        else
            local info={
                name=fields[1],stand=fields[2],standNumber=tonumber(fields[3]) or nil,
                standPoints=tonumber(fields[4]) or 0,rarity=fields[5]~="-" and fields[5] or "",
                rarityValue=tonumber(fields[6]) or 0,eventBonus=tonumber(fields[7]) or 0,
                limitedValue=tonumber(fields[8]) or 0,postV13Bonus=tonumber(fields[9]) or 0,
                totalPoints=tonumber(fields[10]) or 0,
            }
            info.tier=tierForPoints(info.totalPoints)
            skinTierEntries[#skinTierEntries+1]=info
            skinTierByName[key]=info
            tierRows.parsed=tierRows.parsed+1
        end
    end
end
do
    local indexed,unreachable=0,0
    for _ in pairs(skinTierByName) do indexed=indexed+1 end
    for _,info in ipairs(skinTierEntries) do
        if skinTierByName[normalizeTierSkin(info.name)]~=info then unreachable=unreachable+1 end
    end
    local summary=("rawLines=%d parsed=%d malformed=%d duplicate=%d emptyKey=%d entries=%d indexed=%d unreachable=%d expected=%d%s")
        :format(tierRows.rawLines,tierRows.parsed,tierRows.malformed,tierRows.duplicate,tierRows.emptyKey,
            #skinTierEntries,indexed,unreachable,EXPECTED_TIER_ROWS,
            #tierProblems>0 and (" first="..table.concat(tierProblems,"|")) or "")
    -- Every non-empty raw line must become exactly one entry that the public
    -- lookup can find again; any silent drop or build/lookup mismatch is fatal.
    if tierRows.malformed>0 or tierRows.duplicate>0 or tierRows.emptyKey>0
        or tierRows.parsed~=tierRows.rawLines or #skinTierEntries~=tierRows.parsed
        or indexed~=#skinTierEntries or unreachable>0 then
        error("Official YBA tier catalog rows were dropped or unreachable: "..summary)
    end
    if tierRows.parsed~=EXPECTED_TIER_ROWS then
        error("Official YBA tier catalog row count mismatch: "..summary)
    end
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
-- Canonical names from the official v1.81 PDF; variants retain their own identity.
local skinAliasesRaw={
    ["ARHCP"]="Actually Red Hot Chili Pepper",
    ["Aang WR"]="Aang",
    ["Ace MR"]="Ace",
    ["Aero OH"]="Aerosmith Over Heaven",
    ["Bell Pepper AU"]="Bell Pepper",
    ["BIBLICALY ACCURATE GE"]="Biblically Accurate Experience",
    ["BLADE OF EXILE"]="Blade of The Exile",
    ["Bloodthirster Anubis"]="Bloodthirster",
    ["Booette STW"]="Booette",
    ["CHROMO TH"]="Chromo Hando",
    ["Comic Venom"]="Comic Venom Spider-Man",
    ["Cornsake"]="Cornsnake",
    ["Crazy Overseer CD"]="Crazy Overseer",
    ["Overseer CD"]="Crazy Overseer",
    ["DARK DETERMINATION TUSK"]="Tusk Dark Determination",
    ["DIGITAL SPTW"]="Digital Star Platinum",
    ["Digital Platinum"]="Digital Star Platinum",
    ["Devil Moon"]="Devil's Moon",
    ["Doodelbop"]="Doodle Bop",
    ["ELDRITCH HG"]="Eldritch Green",
    ["Eldritch Hierophant"]="Eldritch Green",
    ["Elf Pistols"]="Elf Pistol",
    ["Emperor OVA"]="OVA Emperor",
    ["Female The Hand"]="Female Hando",
    ["FESTIVE THE WORLD"]="Festive World",
    ["FESTIVE SPTW"]="Festive Platinum",
    ["Festive Platinum SPTW"]="Festive Platinum",
    ["Forged in Hell"]="Forged by Hell",
    ["Frost HG"]="Hierophant Frost",
    ["Frostbite KQ"]="FrostBite",
    ["Frostbite KQ BTD"]="Killer Queen: Bites the Ice",
    ["Bites The Ice"]="Killer Queen: Bites the Ice",
    ["Killer Queen BTI"]="Killer Queen: Bites the Ice",
    ["Ghostface SCR"]="Ghostface",
    ["Ghost The World"]="Ghost World",
    ["Goku Black KCR"]="Goku Black",
    ["Gold & Wet"]="Golden & Wet",
    ["Golden Freiza"]="Golden Frieza",
    ["Grim Reaper KCR"]="Grim Reaper",
    ["HEAVEN'S ACT 4"]="Heaven ACT 4",
    ["Haunted Jack-O-Platinum: The World"]="Haunted Jack-O-Platinum",
    ["Horsemen Of Heaven"]="Horseman of Heaven",
    ["Ice Cold Chili Pepper"]="Ice Cold Chilli Pepper",
    ["Ice Cold Chili Peppers"]="Ice Cold Chilli Pepper",
    ["Jacko SP"]="Jack-o-Platinum",
    ["Joe Priduhh"]="Joe's Pride",
    ["Killua CPAU"]="Killua",
    ["King Crampus"]="King Krampus",
    ["Krampus KCR"]="King Krampus",
    ["Korra WR"]="Korra",
    ["Linked Sword Anubis"]="Linked Sword",
    ["Lord Boros GER"]="Lord Boros",
    ["Made in Christmas Future MIH"]="Made in Christmas Future",
    ["Mirage Of Phantoms TWOH"]="Mirage of Phantoms",
    ["Misaka"]="Misaka Mikoto",
    ["Mr Juke's Angel"]="Mr Jukes Angels",
    ["Mr Jukes Angel"]="Mr Jukes Angels",
    ["Mr Tentacle"]="Mr. Tentacles",
    ["NEON ASCENSION CD"]="Neon Ascension Diamond",
    ["Neon Ascension"]="Neon Ascension Diamond",
    ["Noob TWOH"]="The Noob Over Heaven",
    ["OVA Chariot"]="OVA Silver Chariot",
    ["Pumpkin Patch SF"]="Pumpkin Patch",
    ["PUMPKIN PATCH STONE FREE"]="Pumpkin Patch",
    ["Pyro MR"]="Pyro",
    ["Retro TWOH"]="Retro The World Over Heaven",
    ["Retro Scary Monsters"]="Scary Monsters: Retro The World",
    ["Rogue Ninja"]="Rouge Ninja",
    ["SCP 049 KQ:BTD"]="SCP-049",
    ["SCP-049 BTD"]="SCP-049",
    ["SCP-2521"]="●●|●●●●●|●●|●",
    ["..|.....|..|."]="●●|●●●●●|●●|●",
    ["SMTWAU"]="Scary Monsters: The World Alternate Universe",
    ["Scary Monsters TWAU"]="Scary Monsters: The World Alternate Universe",
    ["Shadow TW"]="Shadow The World",
    ["Shadow World"]="Shadow The World",
    ["Shanks SCR"]="Shanks",
    ["Sheared Snow Golem MR"]="Sheared Snow Golem",
    ["Snow Golem MR"]="Snow Golem",
    ["Soft and Starry"]="Soft & Starry",
    ["Star Platinum OVA"]="OVA Platinum",
    ["Star Striped Eagle MR"]="Star Striped Eagle",
    ["Stormy WR"]="Stormy",
    ["Sumo The World"]="Sumo World",
    ["TAKOIZU DRAGON"]="Tākoizu Dragon",
    ["Takoizu Dragon BB"]="Tākoizu Dragon",
    ["TWAU:OH"]="TWAU Over Heaven",
    ["Thanos TH"]="Thanos",
    ["THE WAIFU V1"]="The Waifu",
    ["The Waifu TWOH"]="The Waifu Over Heaven",
    ["The World: Greatest High"]="The World's Greatest High",
    ["Tomb Crypt"]="Tomb Crypt Tusk",
    ["Triangle Guard D4C"]="Triangle Guard",
    ["Tsunade"]="Tsunate",
    ["Tyrant Crimson KC"]="Tyrant Crimson",
    ["Tyrant KC"]="Tyrant Crimson",
    ["Vexus KC"]="Vexus Crimson",
    ["Warhammer Titan WA"]="Warhammer Titan",
    ["Yuji Itadori SF"]="Yuji Itadori",
    ["Yuki Cmoon"]="Yuki Tsukumo",
    ["Yuki Tsukumo C-Moon"]="Yuki Tsukumo",
    ["Yuki Tsukumo Cmoon"]="Yuki Tsukumo",
    ["Zenitsu CPAU"]="Zenitsu",
    ["Zenitzu"]="Zenitsu",
    ["Zeus GOW"]="Zeus (GOW)",
    ["Zeus God of War"]="Zeus (GOW)",
    ["Zeus OP"]="Zeus (OP)",
    ["Zeus One Piece"]="Zeus (OP)",
    ["Tyrant Crimson KCR"]="Tyrant Crimson [King Crimson Requiem]",
    ["Tyrant KCR"]="Tyrant Crimson [King Crimson Requiem]",
    ["Vexus KCR"]="Vexus Crimson [King Crimson Requiem]",
    ["Ghost TWOH"]="Ghost World [The World Over Heaven]",
    ["Ghost World TWOH"]="Ghost World [The World Over Heaven]",
    ["Triangle Guard D4C LT"]="Triangle Guard [D4C: Love Train]",
    ["Triangle Guard LT"]="Triangle Guard [D4C: Love Train]",
    ["Hidden Leaf Hero LOVE TRAIN"]="Hidden Leaf Hero [D4C: Love Train]",
    ["Sumo Platinum SPTW"]="Sumo Platinum [Star Platinum: The World]",
    ["Sumo Platinum: SPTW"]="Sumo Platinum [Star Platinum: The World]",
    ["Sumo SPTW"]="Sumo Platinum [Star Platinum: The World]",
    ["Sumo TWOH"]="Sumo World [The World Over Heaven]",
    ["Jack-O-Platinum SPTW"]="Jack-o-Platinum [Star Platinum: The World]",
    ["Jacko SPTW"]="Jack-o-Platinum [Star Platinum: The World]",
    ["Peppermint KCR"]="King Peppermint [King Crimson Requiem]",
    ["The Grinch C-MOON"]="The Grinch [C-Moon]",
    ["The Grinch CMOON"]="The Grinch [C-Moon]",
    ["The Grinch MIH"]="The Grinch [Made in Heaven]",
    ["Yuki MIH"]="Yuki Tsukumo [Made in Heaven]",
    ["Yuki Tsukumo MIH"]="Yuki Tsukumo [Made in Heaven]",
    ["The Waifu V2 OH"]="The Waifu v2 [The World Over Heaven]",
    ["Shadow TWOH"]="Shadow The World [The World Over Heaven]",
    ["Shadow The World OH"]="Shadow The World [The World Over Heaven]",
    ["Shadow World TWOH"]="Shadow The World [The World Over Heaven]",
    ["Shadow The World STW"]="Shadow The World [Shadow The World]",
    ["Shadow World STW"]="Shadow The World [Shadow The World]",
    ["Arlong TWOH"]="Arlong [The World Over Heaven]",
    ["TWGH:OH"]="The World's Greatest High [The World Over Heaven]",
    ["The World's Greatest High OH"]="The World's Greatest High [The World Over Heaven]",
    ["SpunchBop GB"]="Spunch Bop [Soft & Wet: Go Beyond]",
}
local skinVariantPairs={
    {"Tyrant Crimson","King Crimson Requiem"},
    {"Vexus Crimson","King Crimson Requiem"},
    {"Ghost World","The World Over Heaven"},
    {"Triangle Guard","D4C: Love Train"},
    {"Hidden Leaf Hero","D4C: Love Train"},
    {"Sumo Platinum","Star Platinum: The World"},
    {"Sumo World","The World Over Heaven"},
    {"Jack-o-Platinum","Star Platinum: The World"},
    {"King Peppermint","King Crimson Requiem"},
    {"The Grinch","C-Moon"},
    {"The Grinch","Made in Heaven"},
    {"Yuki Tsukumo","Made in Heaven"},
    {"The Waifu v2","The World Over Heaven"},
    {"Shadow The World","The World Over Heaven"},
    {"Shadow The World","Shadow The World"},
    {"Arlong","The World Over Heaven"},
    {"The World's Greatest High","The World Over Heaven"},
    {"Spunch Bop","Soft & Wet: Go Beyond"},
}
local skinVariants,skinAliasKeys={},{}
local function variantKey(name,stand) return name.." ["..stand.."]" end
local function standKey(stand)
    return normalizeTierSkin(stand):gsub("chilli","chili")
end
for _,pair in ipairs(skinVariantPairs) do
    local base=skinTierByName[normalizeTierSkin(pair[1])]
    if base then
        local key=variantKey(base.name,pair[2])
        skinVariants[normalizeTierSkin(key)]={name=base.name,stand=pair[2],key=key,
            originalStand=base.stand,referenceTier=base.tier,referencePoints=base.totalPoints,variant=true}
    end
end
for alias,target in pairs(skinAliasesRaw) do
    skinAliasKeys[normalizeTierSkin(alias)]=normalizeTierSkin(target)
end
local function resolveSkin(skinName,standName)
    if type(skinName)~="string" or skinName=="" or skinName=="None" then return nil end
    local key=normalizeTierSkin(skinName)
    local mapped=skinAliasKeys[key]
    local info=skinTierByName[key] or skinVariants[key]
        or (mapped and (skinTierByName[mapped] or skinVariants[mapped]))
    if not info then return nil end
    if type(standName)=="string" and standName~="" and standName~="None"
        and standKey(info.stand)~=standKey(standName) then
        local base=skinTierByName[normalizeTierSkin(info.name)]
        if base and standKey(base.stand)==standKey(standName) then return base end
        local variant=skinVariants[normalizeTierSkin(variantKey(info.name,standName))]
        if variant then return variant end
        -- Never give another Stand's exact score to an unlisted evolved variant.
        return {name=info.name,stand=standName,key=variantKey(info.name,standName),
            originalStand=base and base.stand or info.stand,
            referenceTier=base and base.tier or info.referenceTier,
            referencePoints=base and base.totalPoints or info.referencePoints,variant=true}
    end
    return info
end
function Catalog:GetStandForSkin(skinName)
 local info=self:GetSkinInfo(skinName)
 return info and info.stand or OnlineCatalog:GetStandForSkin(skinName)
end
function Catalog:GetSkinInfo(skinName,standName)
 return resolveSkin(skinName,standName)
end
function Catalog:GetSkinTier(skinName,standName)
 local info=self:GetSkinInfo(skinName,standName)
 return info and info.tier or nil
end
function Catalog:IsValuableSkin(skinName,standName)
 local info=self:GetSkinInfo(skinName,standName)
 if not info or not info.tier then return nil end
 return info.tier=="A" or info.tier=="S" or info.tier=="S+"
end
function Catalog:GetSkinSelectionKey(skinName,standName)
 local info=resolveSkin(skinName,standName)
 return info and (info.key or info.name) or skinName
end
function Catalog:CanonicalSkinTargets(values)
 local out,seen={},{}
 for _,name in ipairs(type(values)=="table" and values or {}) do
    local key=self:GetSkinSelectionKey(name)
    local normalized=normalizeTierSkin(key)
    if valid(key) and not seen[normalized] then
        seen[normalized]=true; out[#out+1]=key
    end
 end
 table.sort(out)
 return out
end
function Catalog:SkinMatches(selection,skinName,standName)
 if not valid(selection) or not valid(skinName) then return false end
 return normalizeTierSkin(self:GetSkinSelectionKey(selection))==normalizeTierSkin(self:GetSkinSelectionKey(skinName,standName))
end
function Catalog:GetSkinDisplayName(skinName)
 local info=self:GetSkinInfo(skinName)
 if not info then return "[Unranked] "..tostring(skinName) end
 if info.variant then
    return "[Unranked variant] "..info.name.." | "..info.stand
 end
 return "["..info.tier.." | "..tostring(info.totalPoints).." pts] "..info.name.." | "..info.stand
end
function Catalog:GetTierCatalogInfo()
 return {version="v1.81",count=#skinTierEntries,valuableFloor=925,provisionalCount=3}
end
local skinListCache=nil
function Catalog:GetSkins(saved)
 local now=os.clock()
 if skinListCache and now-skinListCache.at<2 then
    return self:CanonicalSkinTargets(self:Names(skinListCache.names,saved))
 end
 local names=self:Names(skinNames)
 for _,info in ipairs(skinTierEntries) do names[#names+1]=info.name end
 for _,info in pairs(skinVariants) do names[#names+1]=info.key end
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
 local canonical=self:CanonicalSkinTargets(names)
 skinListCache={at=now,names=canonical}
 return self:CanonicalSkinTargets(self:Names(canonical,saved))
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

