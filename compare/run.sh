#!/bin/bash
# Differential test harness: renders compare/cases.json with both real
# Jinja2 (python) and krikri-jinja (crystal), then diffs the results.
#
#   ./compare/run.sh            # run everything, print divergences
# Exits nonzero on any divergence that is not marked as an expected one
# (the `expected_divergence` markers in gen_cases.py; see compare.py).
set -e
cd "$(dirname "$0")/.."

# The Crystal renderer is built once into .crystal-build-cache/compare and
# reused until a source changes (krikri #121), instead of recompiling with
# `crystal run` on every run. The shared helper keeps the -Duse_pcre2 policy
# and the staleness check in one place (compare/build_renderer.sh).
source compare/build_renderer.sh

python3 compare/gen_cases.py > /dev/null
python3 compare/render.py compare/cases.json > /tmp/krikri-jinja-py.jsonl
renderer=$(build_renderer debug)
"$renderer" compare/cases.json > /tmp/krikri-jinja-cr.jsonl 2>/dev/null
python3 compare/compare.py /tmp/krikri-jinja-py.jsonl /tmp/krikri-jinja-cr.jsonl compare/cases.json
