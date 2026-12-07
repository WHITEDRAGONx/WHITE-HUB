#!/usr/bin/env python3
"""Prepare revision-stamped modules and publish an immutable snapshot pointer.

python3 Tools/build_release.py          # prepare files (keeps root-only edits)
python3 Tools/build_release.py --check  # verify generated files
python3 Tools/build_release.py --manifest # AFTER committing: write latest.json
"""
import argparse
import difflib
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
MODULES = (
    "AutoPrestige.lua", "AutoPrestigeRuntime.lua", "CombatFarm.lua",
    "CoreServices.lua", "Farm.lua", "GameFeatures.lua", "Interface.lua",
    "Inventory.lua", "StandFarm.lua",
)
HEADER = re.compile(rb"^-- REVISION: [^\r\n]*\r?\n")
VALID_HEADER = re.compile(rb"^-- REVISION: ([0-9a-f]{64})\n")

def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT)

def body(data):
    return HEADER.sub(b"", data, count=1)

def stamp(data):
    data = body(data)
    return b"-- REVISION: " + hashlib.sha256(data).hexdigest().encode() + b"\n" + data

def revision(data):
    match = VALID_HEADER.match(data)
    if not match or stamp(data) != data:
        raise ValueError("Missing or stale REVISION header")
    return match[1].decode()

def read_pointer():
    path = ROOT / "latest.json"
    if not path.exists():
        return None
    value = json.loads(path.read_text(encoding="utf-8"))
    commit = value.get("commit")
    if value.get("schema") != 1 or not isinstance(commit, str) or not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("Invalid existing latest.json")
    return value

def split_root_edit(parts, new):
    """Map existing fragment boundaries through a line diff; reject ambiguous edits."""
    if any(p and not p.endswith(b"\n") for p in parts[:-1]):
        raise ValueError("Non-line-aligned source boundary; edit Sources explicitly")
    old = b"".join(parts)
    old_lines = old.splitlines(keepends=True)
    new_lines = new.splitlines(keepends=True)
    ops = difflib.SequenceMatcher(None, old_lines, new_lines, autojunk=False).get_opcodes()
    bounds = [0]
    for part in parts[:-1]:
        pos = bounds[-1] + len(part.splitlines(keepends=True))
        bounds.append(pos)
    mapped = [0]
    for pos in bounds[1:]:
        candidates = []
        for tag, i1, i2, j1, j2 in ops:
            if tag == "equal" and i1 <= pos <= i2:
                candidates.append(j1 + pos - i1)
            elif i1 < pos < i2:
                raise ValueError("Root edit crosses a source boundary; edit Sources explicitly")
            elif pos == i1:
                candidates.append(j1)
            elif pos == i2:
                candidates.append(j2)
        if not candidates:
            raise ValueError("Cannot reconcile source boundary")
        mapped.append(min(candidates))
    mapped.append(len(new_lines))
    if mapped != sorted(mapped):
        raise ValueError("Ambiguous source boundaries")
    result = [b"".join(new_lines[a:b]) for a,b in zip(mapped, mapped[1:])]
    if b"".join(result) != new or any(not p for p in result):
        raise ValueError("Invalid or empty reconciled source fragment")
    return result

def prepare(check=False):
    layout = json.loads((ROOT / "Sources/bundles.json").read_text(encoding="utf-8"))
    pointer = read_pointer()
    outputs = {}
    for name in MODULES:
        current = (ROOT / name).read_bytes()
        root_body = body(current)
        if name in layout:
            names = layout[name]
            parts = [(ROOT / part).read_bytes() for part in names]
            combined = b"".join(parts)
            if root_body != combined:
                if check:
                    raise ValueError(f"{name}: root and source fragments differ")
                if not pointer:
                    raise ValueError(f"{name}: no published baseline for reconciling edits")
                previous = body(git("show", f"{pointer['commit']}:{name}"))
                if root_body == previous:
                    root_body = combined  # source-only edit
                elif combined == previous:
                    # A manual root upload is authoritative when Sources are unchanged.
                    for part, data in zip(names, split_root_edit(parts, root_body)):
                        outputs[part] = data
                else:
                    raise ValueError(f"{name}: root and Sources both changed differently; resolve explicitly")
        outputs[name] = stamp(root_body)
    dirty = [name for name, data in outputs.items() if (ROOT / name).read_bytes() != data]
    if check and dirty:
        raise ValueError("Generated files out of sync: " + ", ".join(dirty))
    if not check:
        for name in dirty:
            (ROOT / name).write_bytes(outputs[name])
    print("Release verified" if check else "Prepared: " + (", ".join(dirty) or "already current"))

def make_manifest():
    # A Git commit cannot contain its own SHA. Point at the committed snapshot,
    # then publish latest.json in a separate, pointer-only commit.
    if git("status", "--porcelain", "--untracked-files=no").strip():
        raise ValueError("Commit prepared source files before generating latest.json")
    commit = git("rev-parse", "HEAD").decode().strip()
    previous = read_pointer()
    if previous:
        same = subprocess.run(
            ["git", "diff", "--quiet", previous["commit"], commit, "--", ".", ":(exclude)latest.json"],
            cwd=ROOT,
        )
        if same.returncode == 0:
            commit = previous["commit"]
        elif same.returncode != 1:
            raise ValueError("Unable to compare published snapshot")
    modules = {name: revision(git("show", f"{commit}:{name}")) for name in MODULES}
    value = {"schema": 1, "commit": commit, "revision": commit[:12], "modules": modules}
    (ROOT / "latest.json").write_text(json.dumps(value, separators=(",", ":")) + "\n", encoding="utf-8")
    print("Snapshot: " + commit)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--check", action="store_true")
    group.add_argument("--manifest", action="store_true")
    args = parser.parse_args()
    try:
        if args.manifest:
            make_manifest()
        else:
            prepare(args.check)
    except (ValueError, OSError, subprocess.CalledProcessError) as err:
        print(str(err), file=sys.stderr)
        return 1
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
