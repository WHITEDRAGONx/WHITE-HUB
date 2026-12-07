# WHITE HUB source layout and snapshot publication

The public entry URL and root Lua filenames remain unchanged.

- Sources/bundles.json lists ordered fragments for six root modules. Fragments intentionally share lexical scope.
- Edit Sources or upload a root module directly. The build tool compares both against the last published snapshot: source-only edits rebuild the root; root-only edits are reconciled into fragments without changing their content. Conflicting edits or edits crossing a fragment boundary require explicit reconciliation.
- Each distributed file has a generated REVISION header (SHA-256 of its body, computed offline). This is metadata, not a change to the module API.
- latest.json contains the immutable snapshot commit, release revision, and nine module revisions. It points to the preceding validated snapshot, not to the commit containing latest.json itself.
- The main workflow prepares files, runs syntax/regression checks, and publishes the pointer after validation. Direct GitHub uploads also trigger it. A failed validation leaves the last good pointer in place. Do not manually edit latest.json.
- Boot downloads all files from that snapshot, checks headers, compilation and exports, and uses a commit-specific cache. DEBUG_SHA256 is off by default; it can independently hash source bodies for diagnosis.
- STRICT_BOOT defaults to false. The optional AutoPrestige worker can fail without stopping UI; missing required dependencies still stop safely rather than starting an inconsistent runtime.

## Local publication (if Actions cannot write to main)

Run python3 Tools/build_release.py, commit the prepared files, run python3 Tools/build_release.py --manifest, run python3 Tools/build_release.py --check and the tests, commit latest.json, and push both commits together. Never overwrite newer main commits. Use fetch-depth 0 when validating snapshots.

Install official luau and luau-compile for isolated syntax/runtime tests. Run python3 -m unittest discover -s Tests -p 'test_*.py' -v.

TaskManager cancellation remains cooperative. StateManager and feature-specific transaction guards remain authoritative. Static and isolated tests do not establish live Roblox or executor compatibility.
