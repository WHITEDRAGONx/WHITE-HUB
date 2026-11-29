# Module consolidation — 2026-10-19

Checkpoint before consolidation: `cbe7d8e589853fbff606cb10ef1f3051cda81512`. Revert the consolidation commit
for rollback; do not reset shared branch history.

- Shared visual layout, searchable choices and Stand controls now live inside
  UIComponents.lua, with isolated subcomponent state.
- GameCatalog.lua owns online refresh/cache scheduling and cancels it on teardown.
- AutoPrestigeRuntime.lua owns its scoped dialogue driver and restores it on teardown.
- Removed the two unreferenced legacy combat files; active combat stays in CombatFarm.lua.
- Loaders and Clean Hop teardown use the new module owners. Permanent entry URLs unchanged.
- Inventory/Merchant, pickup, combat, Stand consumption and progression worker unchanged.

Public Lua file count: 24 to 18. Public boot downloads: 21 to 17.
This is a packaging/lifecycle refactor, not a new speed or FPS claim.
Roblox/Delta validation remains required, especially reload, Clean Hop,
selector reopening, cached/online skins and Auto Prestige dialogue cleanup.

Validation: 74 focused existing UI/catalog/prestige simulations passed, plus
nine consolidation checks on each candidate (92 checks total). Checks cover
component-body preservation, Luau parsing, gameplay byte comparisons, selector
teardown, catalog timer cancellation and both loader contracts. Public isolation
was checked independently. These results do not prove live Roblox behavior.


## Bundle consolidation — 2026-11-28

Baseline: `main` commit `9317158fa5ba9404f7b87c3d084fda3fa0669a27`.
Backup created before the update: `backup/2026-11-28-before-module-bundling`.

The public root previously contained 19 Lua files and the loader fetched 18
module sources per boot. The new public layout contains 10 Lua files and fetches
9 module sources per boot:

- `CoreServices.lua`: Config, RemoteAudit, Webhook, Movement, ServerHop and StandTransfer.
- `GameFeatures.lua`: GameCatalog, CommunityFeatures and HalloweenExchange.
- `Interface.lua`: UIComponents, Settings and UI.
- Standalone files retained: Inventory, CombatFarm, Farm, StandFarm,
  AutoPrestigeRuntime and AutoPrestige, plus the Main entry point.

Each source module is placed in a separate lexical `do` scope and exported under
its existing key. Main validates every exported method contract before storing
it in the same `Modules` table. The original initialization and cleanup names,
order, loader URL, CombatFarm immutable revision/marker, and progression source
paths remain unchanged.

Validation performed: checked every grouped source's final module export,
verified each bundle's export mapping against Main's existing module names,
verified the loader retains the existing Init order and CombatFarm pin, and
confirmed the six protected standalone source files were not edited. No LuaU
runtime/compiler or live Roblox/Delta session was available for this packaging
change; therefore this record does not claim live startup or gameplay validation.
