#!/usr/bin/env python3
"""Shared load/compare rules for the differential harness (krikri #79).

`compare.py`, `fuzz_compare.py` and `render.py` import from here so the
JSONL loading, the compatibility rules, the classify loop and the mismatch
printer exist exactly once instead of drifting between copies.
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

# Stand-in record for a name missing from one side of the diff; the error
# makes the pair classify as a mismatch unless the other side errored too.
MISSING = {"output": None, "error": "MISSING"}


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


def classify(py, cr, names=None, normalize=None, expected=None, skip_addr=False):
    """Classifies every python/crystal record pair (krikri #103).

    Sweeps the union of both sides' names unless `names` restricts it
    (fuzz_compare.py only sweeps the python side). Pairs whose python output
    still carries a generator address are counted as skipped when `skip_addr`
    is set. Pairs whose name is in `expected` are recorded as known
    trade-offs instead of mismatches (compare.py). Returns
    (mismatches, known, stats): each entry is (name, kind, p, c) and stats
    counts the identical and both-error pairs plus any address skips.
    """
    mismatches, known = [], []
    stats = {"identical": 0, "both_error": 0, "skipped": 0}
    swept = sorted(names if names is not None else set(py) | set(cr))
    for name in swept:
        p = py.get(name, MISSING)
        c = cr.get(name, MISSING)
        if skip_addr and ADDR.search(p.get("output") or ""):
            stats["skipped"] += 1
            continue
        kind = pair_kind(p, c, normalize=normalize)
        if kind == "both-error":
            stats["both_error"] += 1
        elif kind == "identical":
            stats["identical"] += 1
        else:
            entry = (name, kind, p, c)
            (known if name in (expected or {}) else mismatches).append(entry)
    return mismatches, known, stats


def print_entry(name, kind, p, c, expected=None, truncate=None):
    """Prints one mismatched pair (krikri #103).

    `expected` adds the known-divergence note under the header (compare.py);
    `truncate` caps the printed output at that many characters
    (fuzz_compare.py keeps fuzz diffs to one line each).
    """
    print(f"\n=== {name} ({kind})")
    if expected:
        print(f"  expected: {expected}")
    perr, cerr = p.get("error"), c.get("error")
    if perr:
        print(f"  python error: {perr}")
    if cerr:
        print(f"  crystal error: {cerr}")
    pout, cout = p.get("output"), c.get("output")
    if truncate is not None:
        pout = pout[:truncate] if pout is not None else None
        cout = cout[:truncate] if cout is not None else None
    if pout is not None:
        print(f"  python: {pout!r}")
    if cout is not None:
        print(f"  crystal: {cout!r}")