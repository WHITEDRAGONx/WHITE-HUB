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

    @unittest.skipUnless(shutil.which("luau"), "luau not installed")
    def test_keep_store(self):
        run_luau(fixture())
