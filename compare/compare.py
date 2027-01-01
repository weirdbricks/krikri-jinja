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

The load rules, the compatibility rules, the classify loop and the mismatch
printer live in compare/common.py, shared with fuzz_compare.py and render.py
(krikri #79, #103).
"""
import os
import sys

from common import classify, load, load_expected, print_entry

py = load(sys.argv[1] if len(sys.argv) > 1 else "/tmp/krikri-jinja-py.jsonl")
cr = load(sys.argv[2] if len(sys.argv) > 2 else "/tmp/krikri-jinja-cr.jsonl")
here = os.path.dirname(os.path.abspath(__file__))
expected = load_expected(sys.argv[3] if len(sys.argv) > 3 else os.path.join(here, "cases.json"))

mismatches, known, stats = classify(py, cr, expected=expected)

print(f"total: {len(set(py) | set(cr))}  identical: {stats['identical']}  "
      f"both-error: {stats['both_error']}  known: {len(known)}  divergent: {len(mismatches)}")
for name, kind, p, c in mismatches:
    print_entry(name, kind, p, c)
if known:
    print("\nknown divergences (expected; marked in compare/gen_cases.py):")
    for name, kind, p, c in known:
        print_entry(name, kind, p, c, expected=expected[name])
sys.exit(1 if mismatches else 0)
