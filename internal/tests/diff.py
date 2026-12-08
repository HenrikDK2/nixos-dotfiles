#!/usr/bin/env python3
"""Compare two fingerprints from internal/tests/fingerprint.nix.

    python3 internal/tests/diff.py before.json after.json

Prints one line per difference; no output means the systems match. The
toplevel, the per-user environment and Home Manager's fonts/files
derivations also change when only package order changes, so differences
there matter only when the sorted package lists differ too.
"""
import json
import sys


def walk(a, b, path=""):
    if isinstance(a, dict) and isinstance(b, dict):
        for key in sorted(set(a) | set(b)):
            sub = f"{path}/{key}"
            if key not in a:
                print("ADDED  ", sub, str(b[key])[:300])
            elif key not in b:
                print("REMOVED", sub, str(a[key])[:300])
            else:
                walk(a[key], b[key], sub)
    elif a != b:
        if isinstance(a, list) and isinstance(b, list):
            print("CHANGED", path)
            for item in a:
                if item not in b:
                    print("    -", str(item)[:300])
            for item in b:
                if item not in a:
                    print("    +", str(item)[:300])
        else:
            print("CHANGED", path, str(a)[:200], "=>", str(b)[:200])


with open(sys.argv[1]) as f:
    before = json.load(f)
with open(sys.argv[2]) as f:
    after = json.load(f)
walk(before, after)
