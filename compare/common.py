#!/usr/bin/env python3
"""Shared load/compare rules for the differential harness (krikri #79).

`compare.py`, `fuzz_compare.py` and `render.py` import from here so the
JSONL loading, the compatibility rules and the address-skipping regex
exist exactly once instead of drifting between copies.
"""
import json
import os
import re

# The one address regex shared by render.py (normalizes real-Jinja2 object
# addresses before printing) and fuzz_compare.py (skips cases whose output
# still carries an address). Python renders lazy generators/reverse-iterators
# and bound methods as '<... object at 0x...>'. Group 1 captures the "at 0x"
# prefix so render.py can zero the address digits without clobbering the
# case a template filter applied to the whole repr.
ADDR = re.compile(r"(?i)(at 0x)[0-9a-f]+")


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


def pair_kind(p, c, normalize=None):
    """Classifies one python/crystal record pair.

    Returns "both-error" (compatible: the engines have different exception
    vocabularies), "error-mismatch", "output" or "identical". `normalize`,
    when given, is applied to both outputs before the byte comparison
    (fuzz_compare.py uses it for address normalization).
    """
    perr, cerr = p.get("error"), c.get("error")
    if perr and cerr:
        return "both-error"
    if perr or cerr:
        return "error-mismatch"
    pout = p.get("output")
    cout = c.get("output")
    if normalize is not None:
        pout = normalize(pout)
        cout = normalize(cout)
    return "identical" if pout == cout else "output"