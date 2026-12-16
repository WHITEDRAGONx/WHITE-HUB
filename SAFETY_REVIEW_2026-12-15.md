# WHITE HUB — 20-Pass Safety Review
Date: 2026-12-15
Branch: `safety-hardening-2026-12-15`
Status: maintenance hold; public loader remains disabled.

## Scope and limitation

This is a static review of the tracked Lua source modules, generated module bundles, release manifest, Discord manager and validation workflow. It is not a Roblox/Volt runtime test and cannot identify the exact cause of a reported ban. No client-side script modification can guarantee immunity from an anti-cheat or make unauthorized automation safe.

The `main` branch was not changed. The public loader URL and existing files are retained. `Main.lua` still stops before module initialization.

## Review 1 — Loader and initialization

**Finding:** the loader contains a maintenance warning followed immediately by `return`; module downloads, compilation, initialization and workers are not reached.

**Action:** retained the kill switch. Do not remove it until the game owner has confirmed an authorized integration path and the reported bans are understood.

## Review 2 — Hooks and metatable manipulation

**Finding:** the current active source no longer contains operational `hookmetamethod`, `getrawmetatable`, `setreadonly` or equivalent metatable patches. The older Farm hook/crash-bypass code was already removed in the earlier maintenance commit. Remaining mentions are comments/diagnostics, not active hook calls.

**Action:** no replacement hook was added. Passive RemoteAudit remains observational; it does not patch metamethods.

## Review 3 — Downloaded code and queued execution

**Finding:** the previous transfer paths could queue a client script for the next server and compile downloaded code with `loadstring`.

**Action:** Stand Transfer `Issue` now fails closed. Auto Prestige's queued-loader builder was removed, and its transfer/start entry points are blocked. ServerHop initialization, public-server prefetch, CleanHop, Hop and automatic Rejoin are also blocked. The remaining Main loader download/compile code is unreachable behind Review 1's early return.

## Review 4 — Character movement and physics

**Finding:** Tweening a local character root is still a client-directed transform; changing TP to Tween does not make it intrinsically safe. Noclip, BodyVelocity freezing and direct root-CFrame displacement can also violate normal game movement.

**Action:** movement compatibility calls now delegate to Roblox's native `Humanoid:MoveTo` and a walkable-surface raycast. Noclip is rejected; the movement service no longer creates a BodyVelocity freeze or writes the character root CFrame. This is ordinary walking, not a bypass, and may fail when a path is blocked.

## Review 5 — Combat and player targeting

**Finding:** the legacy combat worker includes direct attack/input remote calls and direct Stand positioning.

**Action:** public NPC/Quest/Player Target and special quest/dialogue entry points now fail closed. The old internal code is retained for audit/history but cannot be started through the public APIs during maintenance.

## Review 6 — Item Farm and inventory transactions

**Finding:** automatic item collection, remote-backed restocking, sell and purchase operations depend on scripted prompt/remote actions.

**Action:** Item/Event Farm Start, Restock, money farming, script selling, Inventory SellAll and Lucky Arrow buying are blocked. The player can still use YBA's normal in-game item and Merchant interfaces manually.

## Review 7 — Stand Farm and session restoration

**Finding:** Stand Farm's normal worker can consume items and call game remotes; transfer recovery can resume a saved ON intent in a new runtime.

**Action:** Stand Farm Start, transfer recovery and saved-session auto-resume now fail closed. Saved settings and protection data are not deleted or rewritten by these guards. Automatic resume is suspended; manual in-game Stand actions remain available.

## Review 8 — Prompts, GUI callbacks and synthetic input

**Finding:** the old Stand Farm and Inventory dialogue paths used executor-only callback inspection, upvalue mutation, synthetic clicks and prompt firing. These techniques were not reliable substitutes for normal player interaction.

**Action:** Inventory dialogue/selling code was replaced with manual Merchant instructions; Stand Farm dialogue dispatch and synthetic storage clicks now return manual-interaction errors. Stand Pilot and synthetic Anti-AFK remain disabled. Low GFX no longer inspects or fires native game callbacks. CombatFarm's legacy helper bodies remain in the compiled module for audit history, but all public worker/progression entry points are held by explicit early returns; no runtime claim is made for those dormant internals.

## Review 9 — Event, Auto Prestige and server automation

**Finding:** Halloween turn-in/purchase, Auto Prestige progression and public-server/rejoin helpers include scripted game interactions or automatic transfers.

**Action:** Halloween turn-in, rewards and Lucky Arrow purchases are manual-only. Auto Prestige Start and transfer are blocked. ServerHop and automatic Rejoin are blocked; use Roblox's own server menu.

## Review 10 — Discord remote control, bundles and release integrity

**Finding:** Discord control could otherwise restore farm intents. A guard present only in a generated bundle would be lost at the next source rebuild.

**Action:** both `Sources/CoreServices/30_Webhook.lua` and `CoreServices.lua` reject remote states that attempt to start any farm/automation. The automatic Discord heartbeat/candy watcher is not started during module initialization. The online Trello catalog refresh is disabled; saved cache and local/fixed names remain available. The generated `GameFeatures.lua` bundle was rebuilt from its four source fragments, including the provisional Christmas catalog entries. Matching source and bundle entry points were checked before refreshing revision hashes and `latest.json`.

## Follow-up Review 11 — Inventory dialogue
**Finding:** Inventory still loaded connection enumeration and signal-firing helpers even though SellAll returned early.

**Action:** removed the legacy dialogue scanner/clicker. The retained helper only detects the standard DialogueGui; it installs no listeners and dispatches no callbacks.

## Follow-up Review 12 — Merchant selling internals
**Finding:** the previous seller read executor globals, scanned GC objects, edited callback upvalues/constants and used fireproximityprompt.

**Action:** replaced the entire seller fragment with a small manual-only Inventory:SellAll response. The compiled Inventory.lua was regenerated from its source fragments.

## Follow-up Review 13 — Stand summon input
**Finding:** SetStandSummoned generated synthetic Q key-down/key-up events.

**Action:** it now performs read-only state verification. If a change is needed, it instructs the player to press Q through YBA's normal controls; it sends no input. The unused VirtualInputManager service reference was removed from Inventory.

## Follow-up Review 14 — Protected Stand storage
**Finding:** the KEEP + STORE path generated mouse movement/click events against YBA's storage GUI.

**Action:** clickStorage and StoreProtectedStand now fail closed with a manual Stands-menu instruction. Read-only slot/status verification remains; no saved protection data is deleted.

## Follow-up Review 15 — Stand Farm dialogue callbacks
**Finding:** Stand Farm still had a hidden Continue inspection path and callback upvalue mutation/dispatch helpers.

**Action:** removed the hidden connection inspection, replaced synthetic click/fast-option/signal dispatch with manual-only stubs, and removed the upvalue reader/restorer. Normal YBA dialogue must be advanced by the player.

## Follow-up Review 16 — Stand Farm combat progression
**Finding:** the internal Stand Farm combat owner could still be acquired by direct calls to progression APIs even though ordinary NPC/Quest starts were held.

**Action:** startStandFarmCombat now rejects the request, and ExchangeRequiemArrow explicitly fails closed. DefeatStandFarmTarget cannot obtain a combat token.

## Follow-up Review 17 — Auto Prestige combat API
**Finding:** CombatFarm:DefeatTarget was a separate public entry point used by Auto Prestige and did not share the generic startMode guard.

**Action:** added an explicit early return to that entry point. Auto Prestige Start and transfer remain disabled, so no Auto Prestige worker can be started through the supported API.

## Follow-up Review 18 — Compiled module consistency
**Finding:** changing source fragments without rebuilding the root modules could leave the distributed code on the older implementation.

**Action:** regenerated Inventory.lua, StandFarm.lua and CombatFarm.lua from Sources/bundles.json order. Their revision hashes were recalculated from the exact concatenated source bodies.

## Follow-up Review 19 — Release manifest and regression coverage
**Finding:** the manifest had stale hashes after the source/module changes, and a movement test treated an old API name in a comment as active code.

**Action:** updated latest.json to the reviewed code snapshot and new module hashes. Fixed the movement test to check actual service acquisition/use, then added regression tests for Inventory executor helpers, Stand Farm GUI input and the separate combat progression entry points.

## Follow-up Review 20 — Branch validation and scope
**Finding:** the maintenance branch was not included in the workflow's push trigger, so subsequent commits could skip repository validation.

**Action:** added safety-hardening-2026-12-15 to the workflow's push branches. The branch remains separate from main; the public loader's maintenance return remains in place. A successful CI run is not claimed until GitHub Actions reports it.


## What remains available

The configuration, UI, read-only inspection, logs, catalog and Discord status/notification plumbing remain in the repository. Gameplay-affecting automation and scripted transactions are held. Manual play uses the game's own controls.

## Verification

Static checks and regression tests were added for the loader kill switch, native movement implementation, transfer queue removal, public automation guards, Discord remote-start guard, disabled background HTTP, hooks, source/bundle parity and release hashes. The five source-built bundles (CoreServices, CombatFarm, StandFarm, Interface and Inventory) were compared against their compiled copies; GameFeatures was rebuilt from its four fragments. The test suite was not executed in Roblox/Volt, and no Luau runtime test was run in this session. No statement here guarantees that running an executor or any third-party script is ban-safe.
