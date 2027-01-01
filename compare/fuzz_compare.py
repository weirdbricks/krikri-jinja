#!/usr/bin/env python3
"""Diffs fuzzed py/cr JSONL with generator-address normalization.

Python renders lazy generators/reverse-iterators as
'<... object at 0xADDR>' which no engine can byte-match, so cases whose
python output contains an address are counted as skipped, and any
remaining 0x... addresses are normalized before comparing.

The load rules, the compatibility rules, the classify loop and the mismatch
printer live in compare/common.py, shared with compare.py and render.py
(krikri #79, #103).
"""
import sys

from common import ADDR, classify, load, print_entry


def main():
    py = load(sys.argv[1])
    cr = load(sys.argv[2])
    seed = sys.argv[3] if len(sys.argv) > 3 else "?"
    divergences, _known, stats = classify(
        py, cr, names=py,
        normalize=lambda s: ADDR.sub("at ADDR", s or ""),
        skip_addr=True)
    compared = stats["identical"] + len(divergences)
    rate = 100.0 * len(divergences) / compared if compared else 0.0
    for name, kind, p, c in divergences[:12]:
        print_entry(name, kind, p, c, truncate=160)
    print(f"seed={seed} total={len(py)} skipped-addr={stats['skipped']} both-error={stats['both_error']} "
          f"compared-ok={compared} divergent={len(divergences)} divergence={rate:.2f}%")
    sys.exit(1 if divergences else 0)


if __name__ == "__main__":
    main()