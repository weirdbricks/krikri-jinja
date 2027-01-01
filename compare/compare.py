#!/usr/bin/env python3
"""Compares the two renderer outputs line by line.

Compatibility rules:
- both ok: outputs must be byte-identical
- both error: compatible (error text intentionally differs; engines have
  different exception vocabularies)
- one ok, one error: DIVERGENCE

Cases carrying an `expected_divergence` note in cases.json (set in
gen_cases.py) are recorded engine-vs-oracle trade-offs - e.g. the engine
materializes filter generators at the filter-call boundary for ansible-core
parity while plain Jinja2 stays lazy. They are reported but never fail the
run; a marked case that starts matching again is simply counted as identical
(the marker can then be dropped). See krikri #32.
"""
import json
import os
import sys


def load(path):
    results = {}
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            r = json.loads(line)
            results[r["name"]] = r
    return results


def load_expected(cases_path):
    expected = {}
    if not os.path.exists(cases_path):
        return expected
    with open(cases_path) as f:
        for case in json.load(f):
            note = case.get("expected_divergence")
            if note:
                expected[case["name"]] = note
    return expected


py = load(sys.argv[1] if len(sys.argv) > 1 else "/tmp/krikri-jinja-py.jsonl")
cr = load(sys.argv[2] if len(sys.argv) > 2 else "/tmp/krikri-jinja-cr.jsonl")
here = os.path.dirname(os.path.abspath(__file__))
expected = load_expected(sys.argv[3] if len(sys.argv) > 3 else os.path.join(here, "cases.json"))

mismatches = []
known = []
both_error = 0
ok = 0
for name in sorted(set(py) | set(cr)):
    p = py.get(name, {"output": None, "error": "MISSING"})
    c = cr.get(name, {"output": None, "error": "MISSING"})
    if p["error"] and c["error"]:
        both_error += 1
        continue
    if p["error"] or c["error"] or p["output"] != c["output"]:
        entry = (name, "error-mismatch" if (p["error"] or c["error"]) else "output",
                 p["error"], c["error"], p["output"], c["output"])
        (known if name in expected else mismatches).append(entry)
        continue
    ok += 1

print(f"total: {len(set(py) | set(cr))}  identical: {ok}  both-error: {both_error}  "
      f"known: {len(known)}  divergent: {len(mismatches)}")
for name, kind, perr, cerr, pout, cout in mismatches:
    print(f"\n=== {name} ({kind})")
    if perr:
        print(f"  python error: {perr}")
    if cerr:
        print(f"  crystal error: {cerr}")
    if pout is not None:
        print(f"  python: {pout!r}")
    if cout is not None:
        print(f"  crystal: {cout!r}")
if known:
    print("\nknown divergences (expected; marked in compare/gen_cases.py):")
    for name, kind, perr, cerr, pout, cout in known:
        print(f"\n=== {name} ({kind})")
        print(f"  expected: {expected[name]}")
        if perr:
            print(f"  python error: {perr}")
        if cerr:
            print(f"  crystal error: {cerr}")
        if pout is not None:
            print(f"  python: {pout!r}")
        if cout is not None:
            print(f"  crystal: {cout!r}")
sys.exit(1 if mismatches else 0)
