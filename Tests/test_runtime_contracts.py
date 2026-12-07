"""Release contracts and isolated tests; not live Roblox integration tests."""
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]

def source(name):
    return (ROOT / name).read_text(encoding="utf-8")

def run_luau(code):
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "fixture.luau"
        path.write_text(code, encoding="utf-8")
        subprocess.run(["luau", str(path)], check=True, timeout=30)

class RuntimeContracts(unittest.TestCase):
    def test_yba_place_guard(self):
        main = source("Main.lua")
        guard = "if game.PlaceId ~= 2809202155 then return end"
        self.assertIn(guard, main)
        for marker in ("repeat task.wait", "game:GetService(", "game:HttpGet(", "local bootLog"):
            self.assertLess(main.index(guard), main.index(marker))

    def test_custom_click_asset(self):
        import base64
        ui=source("Interface.lua")
        encoded=ui.split("local CUSTOM_CLICK_BASE64=[=[",1)[1].split("]=]",1)[0]
        data=base64.b64decode(encoded,validate=True)
        self.assertEqual(len(data),1536)
        self.assertEqual(hashlib.sha256(data).hexdigest(),"8d81cbfe9a05b30da6730f03c1976e59143cb425f8fa4d9e4129df6f65643b7a")
        self.assertIn('local custom=kind=="click" and self.pool.customClick',ui)
        self.assertIn('custom and custom.IsLoaded',ui)

    def test_pity_slider_contract(self):
        ui=source("Interface.lua")
        self.assertIn('buildPityControl(FarmPage,_config)', ui)
        self.assertIn('track.Name="PitySlider"', ui)
        self.assertIn('valueLabel.Name="PitySliderValue"', ui)
        self.assertIn('scroll.ScrollingEnabled=false', ui)
        self.assertIn('rail.Size=UDim2.new(1,0,0,10)', ui)
        self.assertIn('Color3.fromRGB(162,89,255)', ui)
        self.assertIn('pityDragValue(x,rail.AbsolutePosition.X,width,range)', ui)
        self.assertIn('render(preview,ratio)', ui)
        self.assertNotIn('local stepPixels=8', ui)
        self.assertIn('uiAudio:Tick(preview)', ui)
        self.assertIn('uiAudio:Destroy()', ui)
        self.assertIn('SettingsUISounds', source("CoreServices.lua"))
        self.assertIn('local function parsePityLimit(text)', ui)
        self.assertIn('config:Set("StandFarmPityLimit",count)', ui)

    @unittest.skipUnless(shutil.which("luau"), "luau not installed")
    def test_pity_parser_runtime(self):
        ui=source("Interface.lua")
        code=ui[ui.index("local function pityPercent("):ui.index("local function buildPityControl(")]
        run_luau(code + """
assert(pityDragValue(100,100,225,225)==0)
assert(pityDragValue(101,100,225,225)==1)
assert(pityDragValue(102,100,225,225)==2)
assert(pityDragValue(212.5,100,225,225)==113)
assert(pityDragValue(325,100,225,225)==225)
assert(pityDragValue(400,100,225,225)==225)
assert(pityDragValue(50,100,225,225)==0)
assert(pityDragValue(250,100,300,1000)==500)
local _,ratio=pityDragValue(150,100,200,225)
assert(ratio==0.25)
assert(parsePityLimit("10")==10)
assert(parsePityLimit("10 pity")==10)
assert(parsePityLimit("3%")==50)
assert(parsePityLimit("2,5%")==38)
assert(parsePityLimit("0")==0)
assert(parsePityLimit("off")==0)
assert(parsePityLimit("1%")==nil)
assert(parsePityLimit("10%")==225)
assert(parsePityLimit("11%")==nil)
assert(parsePityLimit("3.5")==nil)
assert(parsePityLimit("10001")==nil)
assert(parsePityLimit("-10")==nil)
assert(math.abs(pityPercent(10)-1.4)<1e-8)
""")

    def test_generated_release(self):
        subprocess.run([sys.executable, str(ROOT / "Tools/build_release.py"), "--check"], check=True)

    def test_snapshot_manifest(self):
        manifest = json.loads(source("latest.json"))
        self.assertEqual(manifest["schema"], 1)
        self.assertRegex(manifest["commit"], r"^[0-9a-f]{40}$")
        self.assertEqual(manifest["revision"], manifest["commit"][:12])
        self.assertEqual(set(manifest["modules"]), {
            "AutoPrestige.lua", "AutoPrestigeRuntime.lua", "CombatFarm.lua",
            "CoreServices.lua", "Farm.lua", "GameFeatures.lua", "Interface.lua",
            "Inventory.lua", "StandFarm.lua",
        })
        for file, revision in manifest["modules"].items():
            data = subprocess.check_output(["git", "show", manifest["commit"] + ":" + file], cwd=ROOT)
            header, body = data.split(b"\n", 1)
            self.assertEqual(header, ("-- REVISION: " + revision).encode(), file)
            self.assertEqual(hashlib.sha256(body).hexdigest(), revision, file)

    def test_release_reconciliation(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("build_release", ROOT / "Tools/build_release.py")
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        parts = [b"header\none\n", b"two\nthree\n", b"four\nend\n"]
        updated = b"header\none\ninsert\nTWO\nthree\nfour\nend\n"
        result = mod.split_root_edit(parts, updated)
        self.assertEqual(b"".join(result), updated)
        self.assertEqual(result[0], parts[0])
        self.assertEqual(result[-1], parts[-1])
        stamped = mod.stamp(updated)
        self.assertEqual(mod.stamp(stamped), stamped)
        self.assertEqual(mod.body(stamped), updated)
        self.assertEqual(mod.revision(stamped), hashlib.sha256(updated).hexdigest())
        with self.assertRaises(ValueError):
            mod.split_root_edit(parts, b"header\nreplacement\nend\n")

    def test_loader_snapshot_contract(self):
        main = source("Main.lua")
        self.assertIn('fetchSource("latest.json",attempt,BASE_URL)', main)
        self.assertIn('snapshotURL=REPOSITORY_URL..release.commit.."/"', main)
        self.assertIn('CACHE_DIRECTORY="WhiteHub/cache/"..release.commit.."/"', main)
        self.assertIn('local STRICT_BOOT = false', main)
        self.assertIn('local DEBUG_SHA256 = false', main)
        self.assertIn('if DEBUG_SHA256 then', main)
        self.assertIn('actual~=expected', main)
        self.assertNotIn('local RELEASE_SHA256', main)

    def test_services(self):
        core, main = source("CoreServices.lua"), source("Main.lua")
        for name in ("StateManager", "TaskManager"):
            self.assertIn("Bundle." + name + "=" + name, core)
        self.assertIn("Modules.TaskManager:Init(Modules)", main)
        for file in ("CoreServices", "Inventory", "Farm", "CombatFarm", "StandFarm", "Interface", "GameFeatures", "AutoPrestigeRuntime"):
            self.assertIn('local taskScope=nil', source(file + ".lua"))
        self.assertIn("Modules.AutoPrestigeUnavailable", main)

    def test_stand_farm_protection(self):
        stand = source("StandFarm.lua")
        self.assertIn('local replace, reason = shouldReplace(before, char, token)', stand)
        self.assertIn('if skin ~= "None" then return nil end', stand)
        self.assertIn("rec.abandoned", stand)
        self.assertIn("clearConfirmedPending()", stand)
        self.assertNotIn("waitActive(token, 0.8)", stand)
        self.assertEqual(stand.count("=collectSpawnedConsumables(token)"), 1)

    @unittest.skipUnless(shutil.which("luau"), "luau not installed")
    def test_stand_state_priority(self):
        inv=source("Inventory.lua")
        code=inv[inv.index("local function readStandSummonedState("):inv.index("function Inventory:GetStandSummonedState(")]
        run_luau(code + """
local fields={SummonedStand={Value=false},StandMorph={}}
local char={FindFirstChild=function(_,name) return fields[name] end}
local state,known=readStandSummonedState(char)
assert(known and not state)
fields.SummonedStand.Value=true
state,known=readStandSummonedState(char)
assert(known and state)
fields.SummonedStand=nil
state,known=readStandSummonedState(char)
assert(known and state)
fields.StandMorph=nil
state,known=readStandSummonedState(char)
assert(not known)
""")

    def test_stand_toggle(self):
        inv = source("Inventory.lua")
        self.assertIn("SendKeyEvent(true,Enum.KeyCode.Q", inv)
        self.assertIn("SendKeyEvent(false,Enum.KeyCode.Q", inv)
        self.assertIn("Previous Q toggle unresolved", inv)
        self.assertIn("if pressed then task.wait(0.15) end", inv)
        stand=source("StandFarm.lua")
        self.assertNotIn("pickupStandReady()", stand)
        self.assertNotIn("Restock waiting for confirmed desummon", stand)
        self.assertIn("Optional desummon unconfirmed; continuing", stand)
        self.assertIn("end,0.6)", stand)
        self.assertIn("local timeout=math.clamp(tonumber(confirmationTimeout) or 3,0,3)", inv)
        restock=stand[stand.index("local function ensureItem("):stand.index("local SPAWNED_STAND_CONSUMABLES")]
        self.assertNotIn("summonedStandState(",restock)
        self.assertNotIn("desummonAfterRoll(",restock)
        self.assertIn('itemFarm:Restock(name,ownerActive,"stand",1,onDry)',restock)

    def test_candy_contract(self):
        inv, features, core = map(source, ("Inventory.lua", "GameFeatures.lua", "CoreServices.lua"))
        self.assertIn("CANDY_BASE_CAP * (_has2x and 2 or 1)", inv)
        self.assertIn("local cap=self:GetCandyCap()", features)
        self.assertIn("return _candyInventory:GetCandyCap()", core)
        self.assertNotIn("POINTS_FILE", features)

    def test_catalog(self):
        data = source("GameFeatures.lua").split("local SKIN_TIER_DATA = [=[", 1)[1].split("]=]", 1)[0]
        rows = [line.split(";") for line in data.strip().splitlines()]
        self.assertEqual(len(rows), 255)
        self.assertTrue(all(len(row) == 10 for row in rows))
        self.assertEqual(len({row[0].casefold() for row in rows}), 255)

    def test_webhook_and_config(self):
        core = source("CoreServices.lua")
        self.assertIn("responseCode < 200 or responseCode >= 300", core)
        self.assertIn("allowed_mentions = {parse = {}}", core)
        self.assertIn("if encoded~=lastSavedConfig then", core)
        self.assertIn("rawTask.delay(0.35", core)

    @unittest.skipUnless(shutil.which("luau-compile"), "luau-compile not installed")
    def test_luau_syntax(self):
        for file in sorted(ROOT.glob("*.lua")):
            with self.subTest(file=file.name):
                subprocess.run(["luau-compile", str(file)], check=True, stdout=subprocess.DEVNULL, timeout=30)

    @unittest.skipUnless(shutil.which("luau"), "luau not installed")
    def test_sha256_runtime(self):
        main = source("Main.lua")
        code = main[main.index("local function sha256Pure("):main.index("local hashProvider")]
        vectors = ["", "abc", "White Hub ☃", "a" * 16385]
        checks = "\n".join(
            "assert(sha256Pure(" + json.dumps(v, ensure_ascii=False) + ") == " +
            json.dumps(hashlib.sha256(v.encode()).hexdigest()) + ")" for v in vectors
        )
        run_luau('local env={__WhiteHubRuntimeId="test"}\nlocal runtimeId="test"\nlocal task={wait=function() end}\n' + code + checks)

    @unittest.skipUnless(shutil.which("luau"), "luau not installed")
    def test_task_manager_runtime(self):
        code = source("Sources/CoreServices/80_TaskManager.lua").rsplit("return Bundle", 1)[0]
        run_luau('''
local Bundle={}
local taskScope
local queue={}
local rawTask={}
function rawTask.spawn(fn) fn();return coroutine.create(function() end) end
function rawTask.delay(seconds,fn) table.insert(queue,fn) end
function rawTask.defer(fn) table.insert(queue,fn) end
''' + code + '''
local m=Bundle.TaskManager
m:Init({})
local calls=0
local s=m:Scope("fixture")
s.spawn(function(a,b,c) assert(a==1 and b==nil and c==3);calls+=1 end,1,nil,3)
assert(calls==1 and m:GetStats().total==0)
s.delay(1,function() calls+=10 end)
assert(m:GetStats().queued==1 and m:GetStats().byModule.fixture==1)
queue[1]()
assert(calls==11 and m:GetStats().total==0)
s.defer(function() calls+=100 end)
m:Destroy()
queue[2]()
assert(calls==11 and m:GetStats().total==0)
m:Init({})
s.spawn(function() calls+=1000 end)
assert(calls==11)
''')

    @unittest.skipUnless(shutil.which("luau"), "luau not installed")
    def test_state_manager_runtime(self):
        code=source("Sources/CoreServices/70_StateManager.lua")
        run_luau('local Bundle={}\n'+code+'''
local state=Bundle.StateManager
local cfg={StandFarmEnabled=true}
state:Init({Config={Get=function(_,key) return cfg[key] end}})
assert(state:StandConflict()==nil)
cfg.EventItemsFarmEnabled=true
assert(state:StandConflict()=="Events Items Farm owns collection")
assert(state:GetSnapshot().intent.StandFarmEnabled==true)
cfg.EventItemsFarmEnabled=false
assert(state:StandConflict()==nil)
state:Destroy()
assert(state:StandConflict()=="Runtime configuration unavailable")
''')

    @unittest.skipUnless(shutil.which("luau"), "luau not installed")
    def test_config_debounce_runtime(self):
        code=source("Sources/CoreServices/10_Config.lua")
        run_luau('''
local Bundle={}
local queue={}
local rawTask={delay=function(_,fn) table.insert(queue,fn) end}
local writes=0
local HttpService={JSONEncode=function(_,d)
    return tostring(d.SettingsBlackScreen)..":"..tostring(d.SettingsLowGraphics)..":"..tostring(d.StandFarmEnabled)
end}
local game={GetService=function(_,name)
    if name=="HttpService" then return HttpService end
    return {LocalPlayer={UserId=123}}
end}
local function isfile() return false end
local function readfile() return nil end
local function writefile(path,data) assert(path=="WhiteHubConfig_123.json");writes+=1 end
local function warn(...) end
''' + code + '''
local c=Bundle.Config
c:Load()
c:Set("SettingsBlackScreen",true)
c:Set("SettingsLowGraphics",true)
assert(writes==0)
queue[1]()
assert(writes==0)
queue[2]()
assert(writes==1)
c:Set("StandFarmEnabled",true)
assert(writes==2)
c:Set("StandFarmEnabled",true)
assert(writes==2)
c:Set("SettingsBlackScreen",false)
c:Destroy()
assert(writes==3)
queue[3]()
assert(writes==3)
''')

if __name__ == "__main__":
    unittest.main()
