# WHITE HUB — 10-Pass Safety Review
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

**Finding:** legacy internal routines still contain executor-only helpers such as `fireproximityprompt`, `getconnections`, `firesignal`, upvalue editing and synthetic input. These are not reliable substitutes for actual player interaction and may be incompatible with game updates.

**Action:** Low GFX no longer inspects or fires native game callbacks; it directs the player to YBA Settings. Dialogue, prompt and other action helpers are not reached through the locked farm/transaction entry points. Stand Pilot is disabled because it rewrites collision, touch, anchoring and physics. Anti-AFK no longer sends VirtualUser input.

## Review 9 — Event, Auto Prestige and server automation

**Finding:** Halloween turn-in/purchase, Auto Prestige progression and public-server/rejoin helpers include scripted game interactions or automatic transfers.

**Action:** Halloween turn-in, rewards and Lucky Arrow purchases are manual-only. Auto Prestige Start and transfer are blocked. ServerHop and automatic Rejoin are blocked; use Roblox's own server menu.

## Review 10 — Discord remote control, bundles and release integrity

**Finding:** Discord control could otherwise restore farm intents. A guard present only in a generated bundle would be lost at the next source rebuild.

**Action:** both `Sources/CoreServices/30_Webhook.lua` and `CoreServices.lua` reject remote states that attempt to start any farm/automation. The automatic Discord heartbeat/candy watcher is not started during module initialization. The online Trello catalog refresh is disabled; saved cache and local/fixed names remain available. The generated `GameFeatures.lua` bundle was rebuilt from its four source fragments, including the provisional Christmas catalog entries. Matching source and bundle entry points were checked before refreshing revision hashes and `latest.json`.

## What remains available

The configuration, UI, read-only inspection, logs, catalog and Discord status/notification plumbing remain in the repository. Gameplay-affecting automation and scripted transactions are held. Manual play uses the game's own controls.

## Verification

Static checks and regression tests were added for the loader kill switch, native movement implementation, transfer queue removal, public automation guards, Discord remote-start guard, disabled background HTTP, hooks, source/bundle parity and release hashes. The five source-built bundles (CoreServices, CombatFarm, StandFarm, Interface and Inventory) were compared against their compiled copies; GameFeatures was rebuilt from its four fragments. The test suite was not executed in Roblox/Volt, and no Luau runtime test was run in this session. No statement here guarantees that running an executor or any third-party script is ban-safe.
