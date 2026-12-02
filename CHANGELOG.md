## Main R110 / CombatFarm R46 — Stop Auto MIH as soon as Made in Heaven replicates — 2026-12-01

- RunMIHFinal now exits before Heaven's Plan when PlayerStats.Stand already equals Made in Heaven, and rechecks after the corpse-shop stage to avoid starting redundant progression.
- Added a live authoritative Stand watcher during the MIH quest. If Made in Heaven replicates during a DIO OH/Jotaro fight, the Stand Farm combat owner is released so XenonLock stops instead of continuing boss attempts.
- After Pucci's final dialogue, the controller waits up to 25 seconds for PlayerStats.Stand replication before declaring failure and retrying.
- On confirmation, Heaven's Plan checkpoints are cleared and the DIO OH quest is not reacquired. Main R110 pins the new CombatFarm R46 marker; module order, loader, cache-buster, exports, and unrelated farm paths are unchanged.
- Static source validation only; live Volt/Roblox confirmation is still required.

## Main R109 / Inventory R7 / StandFarm R40 — Shared confirmed Tool equip for Green Baby — 2026-12-01

- Extracted Merchant's proven `Humanoid:EquipTool` + `Tool.Parent == Character` confirmation into shared `Inventory:EquipTool`.
- Merchant now uses that shared method in exact-only mode, preserving the rule that redeemed/alias items are never sold as ordinary stock.
- Green Baby evolution now uses the same shared equip method with a Stand Farm owner guard, then sends its single Tool activation click and advances the dialogue.
- Main R109 validates the new Inventory API and pins Inventory R7 / StandFarm R40. Existing Green Baby one-time respawn recovery, Auto MIH Diary protection, and CombatFarm R45 M1 pacing remain enabled.
- Static source validation only; not tested in a live Volt/Roblox session.

## Main R108 / StandFarm R39 / CombatFarm R45 — Green Baby equip recovery and paced M1 remotes — 2026-12-01

- Green Baby now waits until `EquipTool` is reflected by `Tool.Parent == Character` before sending its one activation click to open the evolution dialogue.
- After a Character reset, one bounded recovery click is allowed only if Green Baby remains in inventory, Whitesnake is still equipped, and no dialogue is already open. The item is never blindly re-activated or spammed.
- NPC `Attack,m1` RemoteFunction calls are now single-flight with a 0.12-second interval (about 8.3 requests/sec maximum); PvP keeps its previous 0.075-second cadence.
- Main R108 pins StandFarm R39 and CombatFarm R45, while retaining Inventory R6 Dio's Diary sale protection. Static source validation only; not tested in a live Volt/Roblox session.

## Main R107 / Inventory R6 — Protect Dio's Diary from Merchant sales during Auto MIH — 2026-12-01

- Added a hard Merchant sale exclusion for Dio's Diary whenever `StandFarmAutoMIH` is enabled, overriding the saved SellItems selection and manual Sell All.
- Protected Diary stock is excluded from `CountSellable`, so Auto MIH money farming and other sellable-only routines do not count it as cash-farming inventory.
- Logs an explicit Auto MIH protection message when a Diary is present. Other items and normal Merchant sale behavior remain unchanged.
- Main R107 pins Inventory R6 and retains StandFarm R38 / CombatFarm R44. Static source validation only; not tested in a live Volt/Roblox session.

## Main R106 / StandFarm R38 — Auto-use Green Baby and upgrade C-Moon Destructive Power — 2026-12-01

- Kept the inventory gate: Auto MIH only starts the Green Baby interaction after the item is confirmed in inventory, then confirms Whitesnake -> C-Moon through the authoritative Stand state.
- After C-Moon is confirmed, Stand Farm sends sequential `LearnSkill` requests for Destructive Power I-V through the Stand skill tree.
- Rejected skill nodes are logged without blocking the Made in Heaven quest; remote failures receive a guarded retry window.
- Main R106 pins StandFarm R38 and retains CombatFarm R44. Static source validation only; not tested in a live Volt/Roblox session.

## Main R105 / CombatFarm R44 / StandFarm R37 — Fast Pucci stage handoff — 2026-12-01

- On completed Pucci objectives, clear the stale local DialogueGui and fire a fresh Pucci prompt instead of spending up to 30 seconds adopting an orphaned dialogue page.
- Reduced the Pucci dialogue confirmation window to 6 seconds while preserving authoritative quest-progress / Green Baby confirmation.
- If a Pucci turn-in dialogue still fails, Stand Farm retries that specific handoff after 5 seconds instead of 15; other Auto MIH failures retain their existing retry delay.
- Main R105 pins CombatFarm R44 and StandFarm R37. Static source validation only; not tested in a live Volt/Roblox session.

## Main R104 / CombatFarm R43 — Use exact DIO's Diary shop item name — 2026-12-01

- Updated the Auto MIH shop request to send the exact server item name supplied from the in-game RemoteEvent: `1x DIO's Diary`.
- Keeps the $20,000 funding threshold, inventory confirmation, and duplicate-request guard.
- Main R104 now pins CombatFarm R43. Static source validation only; not tested in a live Volt/Roblox session.

## Main R103 / CombatFarm R42 — Correct Dio's Diary shop price to $20,000 — 2026-12-01

- Corrected Auto MIH's Dio's Diary purchase budget from $2,500 to $20,000, matching the in-game shop price reported by the user.
- The existing money-funding flow, PurchaseShopItem request, inventory confirmation, and 60-second duplicate-request guard remain unchanged.
- Main R103 now pins CombatFarm R42. Static source validation only; not tested in a live Volt/Roblox session.

## Main R102 / CombatFarm R41 — Buy missing Dio's Diary before Pucci Green Baby quest — 2026-12-01

- Added a preflight to Auto MIH's Pucci Green Baby chain: if the account does not own Dio's Diary, the worker funds the shop purchase and requests `PurchaseShopItem` before opening Pucci.
- Uses the existing inventory count and money farm, confirms the Diary appears in inventory before proceeding, and applies a 60-second duplicate-request guard when the shop result is uncertain.
- Main R102 pins CombatFarm R41. Existing Pucci dialogue callback handling and MIH progression logic remain intact.
- Static source validation only; not tested in a live Volt/Roblox session.

## Main R101 / CombatFarm R40 — Pucci Option1 callback invocation and quest-state confirmation — 2026-12-01

- Fixed a dialogue-driver defect: the old Option1 injection changed the callback's captured selection value but returned success without invoking the callback. The controller could report an option advance even though it had only modified an upvalue.
- Option1 handling now invokes the actual mapped button callback after selecting the first option; if that route is unavailable, it falls back to the button event handler. Each unchanged option page is throttled and retried only after a bounded delay; new pages are handled immediately.
- ClickContinue is throttled as a page advance instead of being fired every 30 ms. This prevents repeated inputs from consuming or skipping dialogue pages while the same page is still visible.
- Pucci Green Baby dialogue now adopts an already-open DialogueGui instead of unnecessarily firing the Pucci remote again, uses the observed `Character.RemoteEvent:FireServer("PromptTriggered", ReplicatedStorage.Dialogue.Pucci)` route, and allows up to 30 seconds for the quest's authoritative PlayerStats state to confirm.
- Pucci turn-ins now wait for QuestProgress/QuestMaxProgress to change or Green Baby to appear; merely closing/replacing DialogueGui is no longer treated as a completed turn-in.
- Added bounded diagnostic logs for each Option1/ClickContinue callback route and count. This distinguishes an invoked local callback from actual quest acceptance, which remains confirmed only by live quest state.
- Main R101 pins CoreServices R11 and CombatFarm R40. Original loader URL, `?whv3=` cache-buster, module order, and initialization order remain unchanged.
- Source checks only; not yet tested in Volt/Roblox.

## Main R100 / CoreServices R11 / CombatFarm R39 — account-safe MIH checkpoint recovery — 2026-12-01

- UserId-scoped settings profiles no longer import unscoped Heaven's Plan progression checkpoints from the former shared config. Legacy preferences still migrate once, while account-specific MIH stage markers are rebuilt from live inventory and quest-tracker state.
- Added a one-time profile schema upgrade that clears ambiguous legacy MIH flags and saved Bone/Disc baselines from profiles created by the first multi-instance migration. The new profile version is persisted per Roblox UserId.
- Heaven's Plan recovery now recognizes Jotaro's Disc, Jotaro Kujo [6], Path to Heaven, Heaven Ascension DIO, Heaven Dimension, Dio's Bone, and the live inventory of both required items as proof that Pucci's start dialogue has already been completed.
- Dio's Bone and Jotaro's Disc are now considered complete whenever at least one copy is actually owned. The automation no longer captures a baseline after the item may already have been obtained, which could make an existing item appear missing and trigger a duplicate farm.
- Added a live checkpoint diagnostic reporting the exact Bone/Disc counts and whether each is missing or owned. When the checkpoint is recovered, Auto MIH skips the redundant Pucci start dialogue and continues through Jotaro's Tallest Peak / Heaven Dimension path when the Bone is still missing.
- Main R100 pins CoreServices R11 and CombatFarm R39. Original public loader URL, cache-buster, module order, and initialization order remain unchanged.
- Source and remote marker checks only; runtime behavior still requires a fresh Volt/Roblox test.

## Main R99 / CoreServices R10 / CombatFarm R38 — multi-instance profile isolation and Pucci dialogue recovery — 2026-12-01

- Persistent config now uses a per-account `WhiteHubConfig_<UserId>.json` file. When that profile does not exist, the legacy shared `WhiteHubConfig.json` is imported once; all subsequent writes are account-scoped.
- Server-hop history now uses `NotSameServers_<UserId>.json`, seeded from the legacy history when available, so concurrent clients do not overwrite one another's visited-server list.
- Stand Farm transfer state now uses `WHITE_STAND_TRANSFER_<UserId>.json`, preventing one account's restock transfer from replacing the other account's record.
- Pucci dialogue acceptance now gets a 12-second confirmation window instead of 5 seconds. After a completed objective, the controller waits up to 12 seconds for the next quest state or Green Baby replication and records before/after progress plus a short tracker snapshot if the transition is still unconfirmed.
- Main R99 pins the CoreServices R10 and CombatFarm R38 markers. Original `main` loader URL, runtime cache-buster, module ordering, and initialization order are preserved.
- Source and marker checks only; the new build has not yet been tested in Volt/Roblox.

## Main R98 / StandFarm R36 / Interface R23 / Settings R10 — persistent Stand Farm intent and Low GFX startup retry — 2026-12-01

- Stand Farm now treats `StandFarmEnabled` as the player's persistent intent, not as the transient worker-running flag. Accepted Server Hops and CleanHop teardown leave the saved toggle ON.
- Added a fault-tolerant resume supervisor. Invalid/missing/expired transfer records, delayed Character replication, item-restock failures, temporary farm conflicts, startup failures and worker exceptions do not clear the saved ON choice; the supervisor waits for safe ownership and retries.
- A pending restock marker from an older build can restore the saved Stand Farm intent on arrival. A failed owned-transfer resume falls back to the persistent session supervisor instead of telling the player to enable the beta manually.
- Other user-selected automation modes and Stand Farm selector/protection/restock setting edits pause the Stand Farm worker through `Pause()`; the visible toggle stays ON and resumes after the conflict clears. Only the Stand Farm OFF toggle calls `Stop()`.
- Persistent ON is cleared only after a configured completion/protection condition: selected target, protected valuable/shiny skin requiring manual storage, or the configured pity limit. Errors, restock failures and temporary unavailability are not completion conditions.
- Manual storage verification is allowed while the saved toggle remains ON, provided the Stand Farm worker itself is idle.
- Low GFX now waits up to 40 seconds for YBA's native Settings menu, button and inspectable click handler during startup. When any are still unavailable, it re-probes automatically every five seconds while Low Graphics remains enabled; local graphics reductions stay active in the meantime.
- Main R98 pins Interface R23 and StandFarm R36. The original public loader URL, module order, exports, initialization order and `?whv3=<runtimeId>` cache-buster remain unchanged.
- Static source/contract checks only. The persistent rejoin behavior, conflict pause/resume, target/protection completion, and native Low GFX action still require live Volt/Roblox validation.

## Main R94 / Inventory R5 — Redeemed Rokakaka counts as normal stock — 2026-12-01

- Inventory canonicalization now recognizes Redeemed Rokakaka variants in either word order, as well as the shorter Redeemed Roka naming form.
- `Inventory:Count("Rokakaka")`, `HasMax`, and the shared Farm restock confirmation count normal and Redeemed Rokakaka together, preventing Auto Restock from requesting an ordinary Rokakaka when a Redeemed one is already owned.
- `FindConsumableTool("Rokakaka")` now prefers the Redeemed Rokakaka tool when both variants are present; both remain usable through the same Rokakaka interaction.
- Pure Rokakaka is deliberately excluded from the Redeemed normal-Roka alias. Merchant `CountSellable` remains exact-name only, so Redeemed items are not newly treated as sellable.
- Main R94 pins Inventory R5 and retains the prior StandFarm R32 MIH selection-protection change, the original public loader, and the runtime cache-buster.
- Static source checks only. Actual redeemed tool names and Auto Restock behavior still require Volt/Roblox validation.

## Main R93 / StandFarm R32 — selection-based Made in Heaven preservation — 2026-12-01

- Removed the unconditional Stand Farm stop after Auto MIH completes. An equipped Made in Heaven now goes through the normal replacement decision and may be Rokakaka'd / rerolled.
- Protect Made in Heaven only when its Stand name is selected, its currently equipped skin is selected, its skin is classified A-tier or higher with Keep Valuable Skin enabled, or Keep Any Shiny is enabled.
- An unselected low-tier or unclassified MIH skin is not protected by the generic unknown-skin fallback; it remains eligible for Rokakaka and the selected roll consumables.
- Auto MIH still intercepts Whitesnake and C-Moon while the evolution progression is pending. The automation toggle alone no longer permanently reserves the completed Made in Heaven.
- Main R93 pins StandFarm R32. The original public loader, runtime cache-buster, module order, exports, and initialization order remain unchanged.
- Static source/contract checks only. Selection persistence, the exact live skin classification, and actual Rokakaka/roll behavior require Volt/Roblox validation.

## Main R92 / Inventory R4 / CombatFarm R37 / StandFarm R31 / GameFeatures R17 — verified Stand toggling and MIH Tallest Peak — 2026-12-01

- Added one shared `Inventory:SetStandSummoned(desired, character, guard)` controller using `Character.RemoteFunction:InvokeServer("ToggleStand","Toggle")`.
- The controller checks `SummonedStand` and `StandMorph` before toggling, treats a live `StandMorph` as stronger than a stale false flag, waits for server state confirmation, and blocks overlapping/pending ToggleStand requests.
- Stand Pilot now uses the same RemoteFunction controller instead of the incorrect `RemoteEvent:FireServer` path.
- Stand Farm post-roll desummon now calls the shared controller and confirms the resulting state.
- After both Heaven's Plan items are confirmed, Auto MIH teleports to Tallest Peak, explicitly desummons C-Moon if it is currently summoned, then summons it and verifies both state transitions before the final Pucci dialogue.
- CombatFarm's automatic summon state detection now recognizes a live StandMorph even when the BoolValue has not replicated correctly.
- Main R92 pins all updated module markers. The original `Main.lua` loader and `?whv3=<runtimeId>` cache-buster remain unchanged.
- Static source/contract checks only. RemoteFunction behavior, Stand Pilot activation, post-roll desummon, the Tallest Peak cycle and final Made in Heaven confirmation still require live Volt/Roblox validation.

## Main R91 / CombatFarm R36 — MIH Jotaro NPC Farm integration — 2026-12-01

- The Jotaro's Disc stage now resolves Jotaro through the same live NPC catalogue used by the regular NPC Farm UI: direct `Workspace.Living` children that contain a `Spawn` object.
- The resolver accepts the canonical `Jotaro Kujo` name as well as the Part 6 aliases, including level-suffixed NPC names.
- The selected live NPC is passed into the same shared NPC Farm XenonLock attack entry used by normal NPC Farm. No separate combat/attack implementation is introduced.
- The MIH worker does not enable the standalone NPC Farm toggle concurrently, because Stand Farm and NPC Farm are mutually exclusive movement owners. It reuses the normal NPC Farm target discovery and combat engine within the existing Stand Farm owner.
- If no live matching entry is found, diagnostics report the names currently present in the normal NPC Farm catalogue instead of silently waiting.
- Main R91 pins CombatFarm R36. Static source/contract checks only; the Jotaro spawn name, live NPC targeting, defeat, and Jotaro's Disc drop still require Volt/Roblox validation.

## Main R90 / CombatFarm R35 — MIH Jotaro NPC resolution — 2026-12-01

- CombatFarm's MIH target resolver now keeps the original fast lookup in direct `Workspace.Living` children and adds bounded exact-name fallbacks for nested `Workspace.Living` models, `Workspace.Dialogues`, and `Workspace.NPCs`.
- Candidate models must match an explicitly supplied normalized alias and expose the same HumanoidRootPart/Humanoid rig required by XenonLock; unrelated NPC names are not guessed.
- Jotaro target confirmation now logs the resolved folder and full model path to make future spawn/streaming failures diagnosable.
- Main R90 pins CombatFarm R35. The GameFeatures R16 catalog correction and original public loader/cache-buster remain unchanged.
- Static source checks only. Actual Jotaro spawn hierarchy, combat behavior, and Jotaro's Disc drop must still be confirmed in Volt/Roblox.

## Main R89 / GameFeatures R16 — official tier catalog row validation — 2026-12-01

- GameFeatures now uses one normalization function for both tier-catalog indexing and all public skin lookups. The symbol-only official skin name receives a stable `raw:` key instead of being dropped or becoming unreachable.
- The v1.81 parser counts non-empty source rows, parsed records, malformed rows, duplicate keys, empty keys, indexed entries, and unreachable entries. Boot fails with those diagnostics if any row is dropped or cannot be retrieved.
- The catalog is checked against the expected 255 processed rows only after indexing and lookup consistency checks pass.
- Main R89 pins the GameFeatures R16 marker. The original public loader URL, runtime cache-buster, module order, exports, and initialization order are preserved.
- Static parser checks only. Volt/Roblox boot validation is still required.
- Scope note: the GameFeatures R16 source supplied for this release still contains the previous Stand Pilot implementation that disables native StandAttach constraints and creates `WhiteHubPilotBodyFollow`. The separate attachment-preserving Pilot change is not included in this R16 file and is not claimed by this release entry.

## Scoped reports / Stand Pilot compatibility status — 2026-12-01

- Console COPY FULL REPORT is a compact 18,000-character report with recent key events; WHITE SPY / RemoteAudit payloads and the expanded sale-timing section are excluded.
- WHITE SPY has a separate COPY SPY REPORT action containing only its own map and captured activity.
- The attachment-preserving Stand Pilot redesign is NOT included in the GameFeatures R16 source published here. The current R16 implementation still disables YBA's native StandAttach constraints and creates `WhiteHubPilotBodyFollow`; it retains the previous C.1 Pilot behavior.
- Do not treat the attachment-preserving Pilot redesign as implemented until its code is separately updated and verified. Actual Volt/YBA physics, animation, jump, ledge and clipboard behavior still require live validation.

# Changelog

## Etapa C.1 — Physical Stand Pilot — 2026-12-01

- Replaced the anchored/teleported player body with an unanchored AlignPosition physics tether targeting 35 studs below the Stand.
- Preserved existing character CanCollide values and gravity; no noclip pass or per-frame body/Stand CFrame writer is used.
- Routed JumpRequest to the Stand Humanoid and added animation/state diagnostics for the Stand Animator/Animate driver.
- Restores physics tether, Stand movement settings, FocusCam and StandAttach constraint states on stop/respawn/error.
- A collision-aware tether can be blocked by floors/walls; exact underground offset, remote invisibility and invulnerability are not guaranteed.
- Static review only. Volt/Roblox physics, animation, ledge, collision and respawn validation is required.

## Etapa C — Xenon V3 Stand Pilot rebuild — 2026-12-01

- Replaced manual Stand-root CFrame movement with the Xenon V3 camera-relative AnimationController:Move model.
- Disabled only StandAttach AlignPosition/AlignOrientation during Pilot and restored their original states on every stop path.
- Anchored the player body 36 studs below the Stand with scoped collision restoration; removed map relocation and collision-group mutation.
- Added movement-feature exclusion in the UI and loader build-marker validation for GameFeatures.
- Setup failure before body relocation now restores the original player position instead of moving to the Stand.
- Static review only. Volt/Roblox movement, camera and respawn validation is still required.

## Etapa B — Silver UX refresh — 2026-12-01

- Expanded the main window and rebuilt the navigation proportions for clearer page hierarchy.
- Increased control sizes, typography and spacing across the standard feature pages; standardized the About page layout.
- Preserved the Console and WHITE SPY page internals and made no gameplay-module changes.
- Updated the Main.lua / Interface.lua build-marker contract as one paired release.
- Static source review only. Volt/Roblox visual and interaction validation is still required.

## Bundle consolidation — 2026-11-28

- Reduced the public package from 19 to 10 Lua files and boot downloads from 18 to 9 by grouping services, game features and interface code into three isolated bundles.
- Kept Inventory, CombatFarm, Farm, StandFarm, AutoPrestigeRuntime and AutoPrestige as standalone files; the Inventory/Merchant and pinned Vampire combat sources were not edited.
- Main.lua validates every exported module against the existing method contracts and maps the exports into the same runtime Modules table. The original Init order and public Main.lua loader URL remain unchanged.
- This is a packaging and request-count reduction only. Gameplay algorithms, item timing, combat positioning, quest progression and Merchant behavior were not changed.
- Static packaging checks only; live Roblox/Delta validation is still required. See MODULE_CONSOLIDATION.md.

## Module consolidation — 2026-10-19

- Reduced the public package from 24 to 18 Lua files and boot downloads from 21 to 17.
- Grouped UI helpers, integrated catalog refresh and scoped prestige dialogues.
- Removed unused legacy combat modules; preserved current gameplay and Merchant code.
- Updated loader initialization and transfer/reload cleanup for the new owners.
- See MODULE_CONSOLIDATION.md for checkpoint and live validation limits.

## Public synchronization audit — 2026-10-19

- Confirmed the existing Item Farm/Fast Pickup, Stand/Shiny/Rib restock,
  Halloween exchange and community compatibility changes against development.
- Retained guarded saved Stand Farm startup and one-use owned-hop continuation.
- Restock remains bounded to 25 seconds and eight attempts; skin, pity,
  inventory, cancellation and movement ownership checks remain intact.
- Classic server hop remains the default; Clean Hop is opt-in.
- Auto Turn-In can run with Item Farm OFF at serialized idle checkpoints.
  Terminal Jack dialogue recovery and one-shot verified-balance purchases remain.
- Removed development-only documentation references. No Merchant code or fallback,
  pickup timing, loader, combat or native graphics behavior changed in this audit.
- Static and offline simulation validation is recorded in RELEASE_AUDIT.md.
  Live Roblox/Delta validation and the separate sale-latency investigation remain pending.

## Arcade calibration failure & Merchant latency diagnostics — 2026-10-18

- Fix `canCalibrateHere` referencing nil `self._pilotStarting`.
  Arcade and Merchant floor save buttons now query the Community module state.
- Route old "Arcade" selection in TELEPORT TO PLACE through the safe
  saved Arcade floor instead of the old multistorey preset.
- Add passive `[Inventory][Latency]` timing per FINAL Merchant sale,
  splitting tool equip/prep, opening, stage wait, option injection,
  inventory confirmation, and cleanup.
- Preserve Option1 -> Option1 -> Option6, safety checks and existing
  inventory-based sale confirmation. Merchant callback pacing remains opt-in.
- Runtime validation in Delta is still required; diagnostics do not
  imply faster selling or bypass game enforcement.

## Floor-accurate Merchant / Arcade teleport — 2026-10-18

- Merchant: SAVE MERCHANT POSITION records the player's root at the actual
  standing floor, even when StreamingEnabled hides the NPC. The teleport
  reuses it without the old +4-stud horizontal offset.
- Arcade: Workspace.Locations.The Arcade can point to roof geometry. A
  SAVE ARCADE ENTRANCE calibration button stores a user-confirmed standing
  floor; otherwise TELEPORT TO ARCADE intentionally refuses an unknown
  rooftop destination instead of falsely claiming a safe arrival.
- Calibrated teleport casts from just above the saved player root downward,
  requires a level match of 1-6 studs, and never chooses surfaces 18 studs
  above or floors up to 28 studs away.
- Stand Pilot, Event Jack trading and combat teleports retain existing
  ground rules. No changes to Merchant Zero Delay/Inventory.

## FPS unlock & Merchant callback pacing diagnostics — 2026-10-18 (V5 Silver R4)

- Settings: added opt-in **Unlock FPS (BETA)**. Requests setfpscap(0),
  falling back to 999 if that call explicitly fails; the live FPS counter
  remains the ground truth, because the executor may silently clamp.
- Unlock FPS and Cap FPS at 30 are mutually exclusive. When disabling an
  unlock, the module restores the previously reported FPS cap where safe;
  if the old cap was unreadable it uses 60, with a warning.
- Items: added **Merchant Callback Pacing (BETA)**, OFF by default. When
  enabled, avoids firing ClickContinue more often than once per 75ms.
  Continues using the original FINAL Merchant dialogue/inventory verification
  and compatibility fallbacks, plus new per-stage loop and signal diagnostics.
- Benchmark logs on 2026-10-18 showed 0.543s versus 1.498s mean per type
  for two separate manual sales; this comparison DOES NOT prove the cause.
  Re-test both settings on the same server and with similar inventories.
- Does not change XenonLock, StandFarm or Merchant item selection.

## Pickup timing, Merchant calibration, Jack hidden mode & FPS — 2026-10-18 (V5 R3)

- Opt-in Fast Pickup (BETA): new spawn settle 1.00s -> 0.55s; pre-prompt
  settle 0.35s -> 0.26s; original inventory confirmation retained.
  Minimum 0.75s between prompts and revert to normal timings after 3
  unconfirmed attempts. This does NOT guarantee avoiding server kicks.
- Merchant teleport caches position from live streamed NPC or via one-time
  SAVE MERCHANT POSITION button while standing beside Merchant. On subsequent
  sessions it can use that point when the NPC is unstreamed; raycast-based
  ground safety checks remain in effect.
- Opt-in Invisible Jack Dialogue: uses internally fired GUI callbacks when
  available and hides only the dialogue ScreenGui, restoring it after each
  transaction. Unsupported paths revert to visible UI.
- Settings R5 records measured FPS via RenderStepped, updating at ~0.8s
  intervals in the Settings panel and on the visual Black Screen overlay.
- No modifications to Inventory.lua, Merchant Zero Delay, XenonLock or
  automatic kick recovery. Features require real Delta validation.

## Halloween Jack live dialogue fix — 2026-10-18 (V5 SILVER R2)

- Turn-In first resolves a real Jack ProximityPrompt under Workspace.Dialogues,
  then verifies the captured Option2/Option3 page. It no longer assumes
  ReplicatedStorage.NewDialogue["Halloween Event"] must exist.
- If a live prompt is absent/unusable, fallback only to an exact, observed
  Jack/Halloween dialogue definition in NewDialogue/Dialogue.
- Events Items Farm can travel to the real Jack with the existing raycast-validated
  landmark teleport during a serialized trade, then return to its original position.
- Selected dialogue option text matches one visible text fragment exactly instead
  of concatenating duplicated TextLabels / buttons.
- Missing event-point balances stay fail-closed. Console now lists candidate
  event/point statistic names for later verification; no blind purchase occurs.
- Main and private dev remain separate; real Delta/YBA behavior needs new logs.

## Halloween Exchange opt-in beta — 2026-10-18 (V5 Silver R2)

- User confirmed that Jack's "I want to turn in my candy." converts collected
  event candies into event points; previous scanner output showed the dialogue
  but did not capture pre/post point balances.
- HalloweenExchange.lua handles a single Jack Option2 turn-in with inventory
  before/after verification. When an event-specific points Value is exposed,
  also requires a points increase; unresolved outcomes lock retries this runtime.
- Events tab now has Auto Turn-In Candy (opt-in) at the next event-farm dry server
  checkpoint, and a TURN IN CANDY NOW one-shot button when farms are disabled.
- Explicit Auto Buy Selected Reward (once) or BUY SELECTED REWARD NOW: resolves
  exact 2026/2022/2021/normal items and observed prices, requires a validated
  event-specific numeric point balance, checks category/item option labels,
  dispatches only one selected item and verifies point deduction.
- Buy permission resets OFF on every load/server hop, a selected target is not
  spending authorization, and ambiguous buy results block repeats. No unknown
  purchase-confirmation pages are blindly advanced.
- Only the existing Events Farm worker runs automatic trades; no parallel movement
  worker and no changes to Inventory.lua or Merchant. Live Delta tests required.

## Events Items Farm and Halloween reward preview — 2026-10-18 (V5 Silver R1)

- Sidebar order: Farm, Events, Stand; Events toggle is "Events Items Farm".
- Opt-in event mode in the original Farm.lua worker collects only verified Yellow,
  Blue, Green and Red Candy. Uses existing ProximityPrompt, inventory confirmation,
  safe spot restoration and no-dry-item 20s server hop respecting private-server mode.
- Normal Farm and Event Farm are mutually exclusive. No automatic Merchant selling,
  Lucky purchases, normal farm phases, or unverified candy turn-ins in event mode.
- Persisted configurations with conflicting farms are normalized to safe OFF.
- Saved rewards preview: 2026, 2022, 2021 Halloween and normal shop items with
  prices observed in the owner's 39-state Jack dialogue capture. No purchases made.
- Candy exchange and post-purchase confirmation remain unverified; Auto Turn-In and
  Auto Buy are deliberately not activated.
- Preserves Inventory.lua Merchant Zero Delay, CombatFarm XenonLock, Settings Low GFX,
  StandFarm, and public package isolation. Requires Delta/YBA runtime validation.

## Native Low GFX input compatibility — 2026-10-18 (Settings R4)

- Prefers one bound connection:Fire or Function input over firesignal for the
  known native button. Multiple handlers still require one signal dispatch.
- Reproduced offline: a no-op firesignal shadows a working bound connection in
  R3. This is compatible with the owner's symptom, not proof of Delta's cause.
- Logs route/handler count before the native request and prior state when a
  repeated request is blocked. Issued guards also survive module redownload for
  the same HUD. No automatic retry after a dispatched call.
- Native Delta activation remains unconfirmed. Only Settings runtime changed;
  Merchant, farms, combat and backend remain unchanged.
- 42 Settings and 9 public-packaging checks passed offline; live retest pending.

## Native YBA Low GFX beta — 2026-10-18 (Settings R3)

- Low graphics retains local quality/effect reduction and attempts the observed
  native Settings/List/ToggleLowGFX/Button action once per HUD.
- Requires the exact known button/label and an inspectable click binding; no
  guessed remotes. Bounded UI/result waits, OFF/reload guards, no retry after an
  issued action, and explicit unsupported/unconfirmed status.
- Native changes may persist after OFF and may require a rejoin to undo. A
  disappearing control acknowledges the UI action; it does not prove FPS gains.
- Runtime change is isolated to Settings.lua. Merchant, pickup, combat, Stand
  Farm, Auto Prestige, loaders and public package distribution are unchanged.
- 46 offline Settings/packaging checks passed on the identical module. Native
  activation through Delta is still pending; owner authorized this public beta.

## Pickup compatibility rollback / Auto Rejoin — 2026-10-14 (R2)

- Withdraws the faster pickup cadence after an owner-supplied tester screenshot
  showed a moderation kick during item teleport. Timing causality is unconfirmed.
- Restores 350 ms before one pickup prompt, 150 ms after return, one-second new
  spawn/normal-cycle cadence and the historical 20-second dry-server window.
  Inventory-only confirmation, character guards and cleanup remain.
- Auto Rejoin now waits for ErrorMessage construction and visible text, handles
  a prompt already present on reload, deduplicates attempts and cancels stale
  tasks on Destroy/reinit. One native request per runtime; no retry loop or
  automatic script replay. A rejected native request is logged.
- Auto Sell optimization, ServerHop list preparation, combat/Stand/Settings/UI
  remain intact. Farm build: PICKUP-COMPAT-20261014-R2.
- Offline checks only. This rollback does not establish that a game's kick
  condition or native rejoin behavior is resolved; live retest is required.

## Sale/pickup/hop performance beta — 2026-10-14 (R1)

- Retains the proven Merchant FINAL sequence, callback handling, restoration,
  GC backoff and inventory confirmation. Live dialogue button indexing preserves
  broad/renamed layouts while avoiding repeated walks through animated text.
- FINAL advancement yields one frame; the ready option lookup is reused.
- Ready item spawns are queued immediately; partial models have bounded retries.
  Pickup begins after 50 ms and can retry once at the old position-settle window.
  Inventory increase is required; another player's despawn is not our collection.
- Removes the fixed 150 ms post-pickup wait, uses 100 ms normal cycles and an
  eight-second normal dry-server timer. Restock interaction/time limits retained;
  each of its eight collection attempts can issue at most two prompt requests.
- A short-lived server-list cache is prepared during automatic sales and reused
  once by Hop, with cancellation, destination and duplicate-request guards.
- Preserves SELL NOW/SellPerf and public Console diagnostics, synchronized into
  dev. Builds: SALE-20261014-R1 and PICKUP-20261014-R1.
- Offline simulations only. Actual 0.70s-or-faster sale, Velocity prompt support
  and competitive pickup/hop performance are not established without live logs.

## Stand/Shiny/Rib webhook — 2026-10-13 (Stand R11)

- Reuses the configured Webhook URL for one terminal notification: desired Stand,
  any confirmed skin (including wishlist matches), or automatic stop/protection.
- Includes player, mode, consumable, Stand/skin, pity, confirmed rolls, elapsed
  time and stop reason. Unknown skin checks are never announced as shiny results.
- Asynchronous delivery; no per-roll spam, automatic retries, or messages for
  manual Stop/reload/ongoing restock transfers. Stale queued tasks are cancelled.
- HTTP errors are logged without the private URL or provider response body.
- Stand build: SF-WEBHOOK-20261013-R11. Offline validation only; actual Delta and
  Discord delivery require a live test. Merchant, combat and restock are unchanged.

## Black screen compatibility hotfix — 2026-10-13 (Settings R2)

- Removed native 3D renderer control after a tester reported delay/crash when
  enabling Black screen. The cause remains unconfirmed without a runtime trace.
- Black screen is now only a visual cover; SHOW GAME and hub controls remain
  accessible. It starts OFF each load, including previously saved ON values.
- FPS cap and low graphics remain separate saved options. No changes to Merchant,
  Auto Sell, restock, combat or consumable guards.
- Settings build: SETTINGS-BLACK-20261013-R2. Offline tests verify zero renderer
  calls, recovery, cleanup and saved-state handling; live Delta retest is pending.

## Settings performance options — 2026-10-13 (Silver R4)

- New Settings tab: opt-in 30 FPS cap, low graphics and black screen; saved choices
  apply on load. Scrollable navigation keeps every tab accessible on mobile.
- Black screen has a SHOW GAME recovery button and reports a visual-only fallback
  when 3D rendering control is unavailable. Hub controls remain above its overlay.
- FPS and graphics restore the prior values on OFF/reload where supported.
  A missing FPS getter uses an explicit 60 FPS restore. Low mode reduces visual
  effects without deleting geometry or changing dialogue/consumable logic.
- 24 offline Settings simulations plus public-loader, syntax and UI checks.
  Actual Delta behavior, RAM usage and device temperature remain unverified.
- Existing Merchant, combat and farms preserved, including the latest public
  SELL NOW, Console Follow/Copy SALE and Merchant timing changes.

## Permanent WHITE HUB loader — 2026-10-12

Public installation now uses WHITE-HUB/main/Main.lua, the canonical public modular entry point. The owner renamed the current
repository to WHITE-HUB and the old repository to WHITE-HUB-Legacy. Both histories
are preserved. README requirements updated. 307 offline checks
passed, including the Quest/NPC invocation adapter and permanent loader routing.

## V5 beta combat invocation hotfix — 2026-10-12

- Quest/NPC Stand invocation requests are serialized while waiting for replicated
  confirmation, preventing duplicate ToggleStand requests under latency.
- A missing SummonedStand flag with no StandMorph no longer skips the request.
- Bounded retries, Stop/respawn guards and StandSummon diagnostics added.
- Combat positioning, attacks, kill credit and Merchant unchanged.
- 305 offline checks passed; actual Quest/NPC invocation needs Delta validation.

## V5 beta automatic catalog update — 2026-10-12 (Silver R3)

- Quests prioritize names detected in the game; NPC discovery stays live.
- Broader bounded read-only skin container discovery and confirmed-result names.
- Automatic names-only Trello refresh/cache every six hours. Offline fallback
  combines 461 distinct names/aliases, including the supplied Xenon skin list.
- No third-party code imported; no game modules executed to guess skin data.
- 290 offline checks passed. Actual YBA skin-container exposure and exact aliases
  remain unverified; offline availability or complete automatic discovery is not
  guaranteed. Every skin remains protected regardless of the wishlist.

## V5 beta UI/catalog update — 2026-10-12 (Silver R2)

- Replaced target edit/clear buttons with searchable multi-selection.
- Removed Reset Stats from the interface; live statistics remain.
- Replaced typed skin wishlist with a searchable 236-name Trello catalog, preserving
  saved and recognized client names. All skins remain protected.
- Added a quest catalog and bounded read-only client discovery. Unknown objectives
  are INFO only; no new automatic quest controllers or PvP behavior are claimed.
- Added Hermit Purple, Beach Boy and Red Hot Chili Pepper to Stand choices.
- No external code imported. Merchant, combat and consumption logic unchanged.
- 274 offline checks passed; native Delta selector/discovery validation pending.

## V5 beta hotfix — 2026-10-12 (Stand R10)

- Auto Sell may remain enabled during Stand/Shiny/Rib Farm when Item Farm is off.
- The same preference is accepted for local restock, owned hop and resume.
- Actual Item Farm work/sales still block Stand startup until they finish.
- Pending results, active competing farms, skin and pity safeguards remain.
- Merchant unchanged. Six new offline regression checks; 252 checks total.
  This hotfix still needs confirmation in Delta.

## V5 Public Beta — 2026-10-12

- Compact Silver UI with English labels, grouped switches/fields/actions and a
  dedicated Stand tab. Viewport-aware sizing and fixed-size text.
- Stand V2 beta: multiple targets, Shiny mode, Arrow/Rib sources, skin safeguards,
  pity/statistics, bounded restock and optional owned-hop resume.
- Quest/NPC compatibility improvements while retaining the combat core.
- Auto Prestige compatibility beta: modern multipage dialogue, tracked pending
  actions, cancellation, respawn recovery, existing Item Farm restock and
  delegation to the unchanged public Merchant.
- Public loader updated to include every new public dependency. Owned-hop
  continuation loads the public entry point.

Auto Prestige is included at the owner's request for beta testing. Complete live
progression remains unvalidated. The owner reports completion of other available
checks; those reports do not establish compatibility with all executors or game
updates. No storage integration or deliberate skin destruction is included.

Offline validation: 246 checks (56 backend/static plus 190 Lua/release simulations),
including 8 dedicated public-package checks. Boot is simulated with mock modules;
these checks do not reproduce Roblox, Delta, server responses or native rendering.

### Publication audit and rollback

Previous public commit: 718018dac21d9a51e1955f68b4a042f28a534ee1.
Experimental source: 02b391bc16b3e25b750fa92559d5efc0429bb993.
Public tree is selected by file whitelist on the existing main history. Merchant
Inventory.lua remains byte-identical to the previous public commit. Private
administration, backend and development records are excluded. No backend deploy.

If rollback is necessary, revert this release commit on main to restore the
previous public tree. Keep shared history; do not force-reset the branch.
