# WHITE HUB source layout and release checks

The existing root Lua files are the distribution files used by Main.lua. Their public paths remain unchanged.

- `Sources/bundles.json` lists ordered source fragments for CoreServices, GameFeatures, Interface, StandFarm, CombatFarm and Inventory.
- Edit the relevant source fragment, not the generated root bundle. The fragments intentionally share lexical scope when concatenated; they are not independently executable scripts.
- Other root modules (Farm, AutoPrestige, AutoPrestigeRuntime) remain single source files.
- After an edit, run `python3 Tools/build_release.py` and commit the source, generated root files and Main.lua together.
- Run `python3 Tools/build_release.py --check` and `python3 -m unittest discover -s Tests -p 'test_*.py'` before publishing.
- Install the official `luau` and `luau-compile` tools to enable the syntax and isolated runtime tests. CI builds these tools from the official Luau repository.

Main.lua verifies the exact UTF-8 bytes of all nine downloaded modules using its embedded SHA-256 manifest, including cache fallback. This detects mixed releases and unexpected changes; it is not a signature or protection against a compromised loader.

TaskManager records feature tasks and invalidates queued work on runtime teardown. Running actions retain module-specific cooperative cancellation and resource cleanup; an in-flight server action cannot be safely cancelled as if it never happened.

StateManager provides a shared conflict check and diagnostic snapshot. Existing transaction guards and feature-specific checks remain authoritative. Only presentation settings are debounced; progression checkpoints and automation settings remain synchronously persisted.

## Live validation

Static and isolated tests do not exercise Roblox replication, server dialogue timing, executor compatibility, or real inventory consumption. Validate those separately before calling a release production-ready.
