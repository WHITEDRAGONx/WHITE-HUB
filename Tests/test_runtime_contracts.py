"""Static regression checks for the published WHITE HUB Lua contracts.

Run: python3 -m unittest discover -s Tests -p 'test_*.py'
If luau-compile is installed, the optional syntax check runs as well.
These tests do not simulate Roblox replication or live transactions.
"""
from pathlib import Path
import re
import shutil
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]

def source(name):
    return (ROOT / name).read_text(encoding="utf-8")

class RuntimeContracts(unittest.TestCase):
    def test_loader_markers(self):
        main = source("Main.lua")
        entries = re.findall(r'file = "([^"]+)",\s*expectedMarker = "([^"]+)"', main)
        self.assertGreaterEqual(len(entries), 8)
        for file, marker in entries:
            self.assertIn(marker, source(file), file)

    def test_services(self):
        core, main = source("CoreServices.lua"), source("Main.lua")
        for name in ("StateManager", "TaskManager"):
            self.assertIn("Bundle." + name + "=" + name, core)
        self.assertIn('local initOrder = {"StateManager", "TaskManager"', main)

    def test_stand_farm_protection(self):
        stand = source("StandFarm.lua")
        self.assertIn('local replace, reason = shouldReplace(before, char, token)', stand)
        self.assertIn('if skin ~= "None" then return nil end', stand)
        self.assertIn("rec.abandoned", stand)
        self.assertIn("clearConfirmedPending()", stand)
        self.assertNotIn("waitActive(token, 0.8)", stand)
        self.assertEqual(stand.count("=collectSpawnedConsumables(token)"), 1)

    def test_stand_toggle(self):
        inv = source("Inventory.lua")
        self.assertIn("SendKeyEvent(true,Enum.KeyCode.Q", inv)
        self.assertIn("SendKeyEvent(false,Enum.KeyCode.Q", inv)
        self.assertIn("Previous Q toggle unresolved", inv)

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

    @unittest.skipUnless(shutil.which("luau-compile"), "luau-compile not installed")
    def test_luau_syntax(self):
        for file in sorted(ROOT.glob("*.lua")):
            with self.subTest(file=file.name):
                subprocess.run(["luau-compile", str(file)], check=True, stdout=subprocess.DEVNULL)

if __name__ == "__main__":
    unittest.main()
