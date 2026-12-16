import hashlib
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def read(path: str) -> str:
    return (ROOT / path).read_text(encoding="utf-8")


def body_between(source: str, start: str, end: str) -> str:
    a = source.index(start)
    b = source.index(end, a + len(start))
    return source[a:b]


class SafetyMaintenanceTests(unittest.TestCase):
    def test_public_loader_stops_before_network_or_compile(self):
        source = read("Main.lua")
        warning = source.index('[WHITE HUB] Temporarily disabled for maintenance')
        stop = source.index("return", warning)
        first_http = source.index("game:HttpGet")
        first_compile = source.index("loadstring")
        self.assertLess(warning, stop)
        self.assertLess(stop, first_http)
        self.assertLess(stop, first_compile)

    def test_movement_uses_tween_service_for_character_motion(self):
        source = read("Sources/CoreServices/40_Movement.lua")
        bundle = read("CoreServices.lua")
        marker = "-- =====================\\n-- Movement.lua (WHITE HUB V3)"
        end = "Bundle.Movement = Movement"
        self.assertEqual(body_between(source, marker, end), body_between(bundle, marker, end))
        active_source = re.sub(r"--[^\\n]*", "", source)
        self.assertIn('game:GetService("TweenService")', source)
        self.assertIn("TweenService:Create(", active_source)
        self.assertIn("tween.Completed:Wait()", source)
        self.assertIn("function Movement:TweenPart", source)
        self.assertNotIn("humanoid:MoveTo(destination)", active_source)
        self.assertNotRegex(active_source, r"\\bhumanoid\\s*:\\s*MoveTo\\s*\\(")
        self.assertNotRegex(active_source, r"\\b(?:hrp|root)\\.CFrame\\s*=")
        self.assertIn('return false, "Noclip is disabled', source)
        self.assertIn("function Movement:Freeze()\\n    return nil", source)

    def test_stand_morph_repositioning_uses_shared_tween_service(self):
        source = read("Sources/CombatFarm/10_helpers.lua")
        bundle = read("CombatFarm.lua")
        self.assertNotIn("standPart.CFrame = standCF", source)
        self.assertNotIn("standPart.CFrame = nextStandCF", source)
        self.assertIn("_movement:TweenPart(standPart, standCF, 0.12)", source)
        self.assertIn("_movement:TweenPart(standPart, nextStandCF, 0.12)", source)
        self.assertIn("_movement:TweenPart(standPart, standCF, 0.12)", bundle)
        self.assertIn("_movement:TweenPart(standPart, nextStandCF, 0.12)", bundle)

    def test_stand_transfer_cannot_queue_or_compile_code(self):
        source = read("Sources/CoreServices/60_StandTransfer.lua")
        bundle = read("CoreServices.lua")
        for content in (source, bundle):
            issue = body_between(content, "function Transfer:Issue", "function Transfer:Claim")
            self.assertIn("return false", issue)
            self.assertNotIn("queue_on_teleport", content)
            self.assertNotIn("loadstring", issue)
            available = body_between(content, "function Transfer:Available()", "local function check")
            self.assertIn("return false", available)

    def test_auto_prestige_transfer_and_start_are_held(self):
        source = read("AutoPrestigeRuntime.lua")
        start = body_between(source, "function Runtime:Start()", "function Runtime:Stop")
        transfer = body_between(source, "function Runtime:HopAndResume", "function Runtime:Watch")
        builder = body_between(source, "local function buildQueuedTransferLoader", "local function claimArrivalTransfer")
        self.assertIn("return false", start)
        self.assertIn("return false", transfer)
        self.assertNotIn("loadstring", builder)
        self.assertNotIn("game:HttpGet", builder)
        self.assertNotIn("queue_on_teleport", source)

    def test_farm_and_stand_farm_entry_points_are_held(self):
        farm = read("Farm.lua")
        stand = read("StandFarm.lua")
        self.assertIn("[SafetyReview] Automated Item/Event Farm is held", body_between(farm, "function Farm:Start()", "function Farm:Stop"))
        self.assertIn("[SafetyReview] Script-driven item restock is disabled", body_between(farm, "function Farm:Restock", "-- Jack exchange toggles"))
        self.assertIn("[SafetyReview] Automated Stand Farm is held", body_between(stand, "function StandFarm:Start", "local function"))
        self.assertIn("[SafetyReview] Automatic Stand Farm resume is disabled", body_between(stand, "function StandFarm:ResumeSavedSession", "function StandFarm:IsRunning"))
        self.assertIn("[SafetyReview] Automated storage verification/clicking is disabled", body_between(stand, "function StandFarm:ConfirmManualStorage", "local function finish"))
        self.assertIn("[SafetyReview] Automated storage clicks are disabled", body_between(stand, "function StandFarm:StoreProtectedStand", "function StandFarm:GetResumeSupport"))

    def test_combat_public_entry_points_are_held(self):
        source = read("Sources/CombatFarm/40_public_api.lua")
        bundle = read("CombatFarm.lua")
        for content in (source, bundle):
            self.assertIn("[SafetyReview] Automated combat/quest workers are disabled", body_between(content, "local function startMode", "function CombatFarm:GetRemoteTargetCatalog"))
            self.assertIn("[SafetyReview] Script-driven player targeting is disabled", body_between(content, "function CombatFarm:StartPlayerTarget", "function CombatFarm:"))
            self.assertIn("[SafetyReview] Auto Prestige combat is held", body_between(content, "function CombatFarm:DefeatTarget", "local function standFarmModeActive"))
            self.assertIn("[SafetyReview] Script-driven Stand Farm boss combat is disabled", body_between(content, "function CombatFarm:DefeatStandFarmTarget", "function CombatFarm:"))
            self.assertIn("[SafetyReview] Automated Requiem exchange is held", body_between(content, "function CombatFarm:ExchangeRequiemArrow", "function CombatFarm:"))
    
    def test_synthetic_afk_pilot_and_low_gfx_callback_dispatch_are_disabled(self):
        community = read("Sources/GameFeatures/20_CommunityFeatures.lua")
        settings = read("Sources/Interface/20_Settings.lua")
        self.assertIn("Stand Pilot changes character collision/physics and is disabled", community)
        self.assertIn("Synthetic AFK input is disabled", body_between(community, "function Community:SetAntiAFK(_on)", "local function button"))
        low_gfx = body_between(settings, "local function nativeInput", "local function fpsValue")
        self.assertNotIn("getconnections", low_gfx)
        self.assertNotIn("firesignal", low_gfx)

    def test_inventory_and_halloween_transactions_are_manual_only(self):
        inventory = read("Inventory.lua")
        trade = read("Sources/GameFeatures/30_HalloweenExchange.lua")
        self.assertIn("Script-driven selling is disabled", body_between(inventory, "function Inventory:SellAll", "function Inventory:BuyLucky"))
        self.assertIn("Manual action required: press Q in YBA", body_between(inventory, "function Inventory:SetStandSummoned", "function Inventory:SummonStand"))
        self.assertIn("Script-driven Lucky Arrow buying is disabled", body_between(inventory, "function Inventory:BuyLucky", "function Inventory:GetCurrentStand"))
        self.assertIn("Script-driven Jack turn-ins are disabled", body_between(trade, "function Trade:TurnInCandy", "function Trade:BuySelectedReward"))
        self.assertIn("Script-driven Jack purchases are disabled", body_between(trade, "function Trade:BuySelectedReward", "function Trade:BuyLuckyArrow"))
        self.assertIn("Script-driven Lucky Arrow purchases are disabled", body_between(trade, "function Trade:BuyLuckyArrow", "function Trade:IsBusy"))

    def test_serverhop_and_discord_remote_start_are_held(self):
        server_hop = read("Sources/CoreServices/50_ServerHop.lua")
        webhook = read("Sources/CoreServices/30_Webhook.lua")
        for name in ("Init", "Prepare", "CleanHop", "Hop", "Rejoin"):
            self.assertIn("disabled", body_between(server_hop, f"function ServerHop:{name}", "function ServerHop:"))
        remote = body_between(webhook, "local function applyRemoteControl", "startPresence =")
        self.assertIn("Remote starts are disabled during safety maintenance", remote)

    def test_catalog_refresh_uses_only_cache_and_local_fallbacks(self):
        source = read("Sources/GameFeatures/10_GameCatalog.lua")
        refresh = body_between(source, "function Refresh:Refresh()", "function Refresh:Init")
        init = body_between(source, "function Refresh:Init", "return Refresh")
        self.assertIn("return false", refresh)
        self.assertNotIn("game:HttpGet", refresh)
        self.assertNotIn("self:Refresh()", init)
        self.assertNotIn("task.delay(TTL", init)

    def test_webhook_init_does_not_start_background_http_polling(self):
        source = read("Sources/CoreServices/30_Webhook.lua")
        init = body_between(source, "function Webhook:Init", "function Webhook:Destroy")
        self.assertNotIn("startPresence(", init)
        self.assertNotIn("startCandyWatch(", init)

    def test_release_hashes_match_generated_module_bodies(self):
        manifest = json.loads(read("latest.json"))
        for filename in ("AutoPrestigeRuntime.lua", "CombatFarm.lua", "CoreServices.lua", "Farm.lua", "GameFeatures.lua", "Interface.lua", "Inventory.lua", "StandFarm.lua"):
            content = read(filename)
            match = re.match(r"-- REVISION: ([0-9a-f]+)\n", content)
            self.assertIsNotNone(match, filename)
            actual = hashlib.sha256(content[match.end():].encode("utf-8")).hexdigest()
            self.assertEqual(match.group(1), actual, filename)
            self.assertEqual(manifest["modules"][filename], actual, filename)

    def test_old_arrival_transfer_cannot_restore_auto_prestige(self):
        source = read("AutoPrestigeRuntime.lua")
        arrival = body_between(source, "local function claimArrivalTransfer()", "local Context=")
        self.assertIn("return nil", arrival)

    def test_discord_source_and_bundle_both_reject_automation_starts(self):
        source = read("Sources/CoreServices/30_Webhook.lua")
        bundle = read("CoreServices.lua")
        for content in (source, bundle):
            remote = body_between(content, "local function applyRemoteControl", "startPresence =")
            self.assertIn("Remote starts are disabled during safety maintenance", remote)

    def test_serverhop_entrypoints_are_held(self):
        source = read("Sources/CoreServices/50_ServerHop.lua")
        for name in ("Init", "Prepare", "CleanHop", "Hop", "Rejoin"):
            body = body_between(source, f"function ServerHop:{name}", "function ServerHop:")
            self.assertIn("disabled", body.lower(), name)

    def test_core_remote_audit_has_no_active_hook_registration(self):
        source = read("Sources/CoreServices/20_RemoteAudit.lua")
        code = "\n".join(line for line in source.splitlines() if not line.lstrip().startswith("--"))
        active_hook_refs = re.findall(r"\b(?:hookmetamethod|hookfunction|getrawmetatable|setreadonly|newcclosure)\b", code)
        self.assertEqual(active_hook_refs, [])



    def test_inventory_dialogue_selling_and_stand_input_are_manual_only(self):
        paths = (
            "Sources/Inventory/00_state.lua",
            "Sources/Inventory/30_dialogue.lua",
            "Sources/Inventory/40_sell.lua",
            "Sources/Inventory/50_buy.lua",
        )
        code = "\n".join(read(path) for path in paths)
        for forbidden in (
            "getgenv", "getconnections", "firesignal", "getgc",
            "setupvalue", "getupvalue", "getconstants", "setconstant",
            "fireproximityprompt", "VirtualInputManager", "SendKeyEvent",
        ):
            self.assertNotIn(forbidden, code)
        self.assertIn("Script-driven selling is disabled", read("Sources/Inventory/40_sell.lua"))
        self.assertIn("press Q in YBA", read("Sources/Inventory/50_buy.lua"))

    def test_stand_storage_has_no_synthetic_gui_input(self):
        source = read("Sources/StandFarm/40_lifecycle.lua")
        click = body_between(source, "local function clickStorage", "local function readSelection")
        self.assertIn("Synthetic GUI input is disabled", click)
        self.assertNotIn("VirtualInputManager", click)
        store = body_between(source, "function StandFarm:StoreProtectedStand", "function StandFarm:GetResumeSupport")
        self.assertIn("Automated storage clicks are disabled", store)
        dialogue = read("Sources/StandFarm/00_state_and_validation.lua")
        for forbidden in ("getconnections", "firesignal", "getupvalue", "setupvalue", "VirtualInputManager"):
            self.assertNotIn(forbidden, dialogue)

    def test_remaining_combat_progression_entrypoints_fail_closed(self):
        source = read("Sources/CombatFarm/40_public_api.lua")
        self.assertIn(
            "Auto Prestige combat is held",
            body_between(source, "function CombatFarm:DefeatTarget", "local function standFarmModeActive"),
        )
        self.assertIn(
            "Stand Farm combat progression is held",
            body_between(source, "local function startStandFarmCombat", "local function finishStandFarmCombat"),
        )
        self.assertIn(
            "Automated Requiem exchange is held",
            body_between(source, "function CombatFarm:ExchangeRequiemArrow", "function CombatFarm:RunMIHFinal"),
        )

    def test_generated_source_bundles_match_compiled_modules(self):
        layout = json.loads(read("Sources/bundles.json"))
        for module, fragments in layout.items():
            compiled = re.sub(r"^-- REVISION: [^\n]*\n", "", read(module), count=1)
            source = "".join(read(fragment) for fragment in fragments)
            self.assertEqual(compiled, source, module)


if __name__ == "__main__":
    unittest.main()
