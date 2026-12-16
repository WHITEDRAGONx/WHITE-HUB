"""Offline Stand Farm regression tests. No network, player or Discord account."""
from pathlib import Path
import re
import shutil
import unittest

from test_runtime_contracts import run_luau, source

def fixture():
    template = Path(__file__).with_name("stand_storage.luau").read_text(encoding="utf-8")
    return (template.replace("-- INSERT CATALOG", source("Sources/GameFeatures/10_GameCatalog.lua"))
                    .replace("-- INSERT STAND FARM", source("StandFarm.lua")))

class StandStorage(unittest.TestCase):
    def test_plain_stand_names(self):
        picker = source("Interface.lua").split("local availableStands = {", 1)[1].split("}", 1)[0]
        allowed = source("StandFarm.lua").split("local standByLabel={}", 1)[1].split("}", 1)[0]
        self.assertEqual(re.findall(r'"([^"]+)"', picker), re.findall(r'"([^"]+)"', allowed))

    def test_keep_store_is_manual_only(self):
        stand = source("StandFarm.lua")
        store = stand.split("function StandFarm:StoreProtectedStand", 1)[1].split(
            "function StandFarm:GetResumeSupport", 1
        )[0]
        click = stand.split("local function clickStorage", 1)[1].split(
            "local function readSelection", 1
        )[0]
        self.assertIn("Automated storage clicks are disabled", store)
        self.assertIn("Synthetic GUI input is disabled", click)
        for forbidden in ("VirtualInputManager", "SendMouseButtonEvent", "fireproximityprompt", "firesignal"):
            self.assertNotIn(forbidden, store + click)

    @unittest.skipUnless(shutil.which("luau"), "luau not installed")
    def test_studio_inspector(self):
        nodes = source("Tests/stand_storage.luau")
        nodes = nodes[nodes.index("local function node("):nodes.index("local function run(")]
        run_luau(nodes + """
local player=node(nil,"Player","PrivateName")
local gui=node(player,"PlayerGui","PlayerGui")
local hud=node(gui,"ScreenGui","HUD")
local panel=node(hud,"Frame","Stands")
local row=node(panel,"Frame","Row")
node(row,"TextLabel","Caption","SLOT 1: Cream")
node(row,"ImageButton","Clickable")
node(panel,"TextButton","Submit","Equip Stand")
node(panel,"TextBox","Private","SECRET")
local run={IsStudio=function() return true end,IsClient=function() return true end}
local services={RunService=run,Players={LocalPlayer=player}}
local game={GetService=function(_,name) return assert(services[name]) end}
local task={wait=function() end}
local message
local function print(value) message=value end
do
""" + source("Tools/inspect_stands_ui.luau") + """
end
assert(message:find("SLOT 1: Cream",1,true))
assert(message:find("PlayerGui.HUD.Stands.Row.Clickable",1,true))
assert(message:find("Equip Stand",1,true))
assert(not message:find("PrivateName",1,true) and not message:find("SECRET",1,true))
""")
