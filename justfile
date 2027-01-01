abs_spec_bin := justfile_directory() + "/.crystal-build-cache/spec_bin"

# Regex-engine policy: src/krikri_jinja/bigmath.cr uses a lookahead that the
# default Mica regex engine rejects, so every build of the library - specs and
# benches alike - must pass -Duse_pcre2.
regex_policy := "-Duse_pcre2"

# Run the spec suite in parallel across up to 4 real OS threads.
#
# minitest.cr's --parallel needs Crystal's multi-thread scheduler
# (-Dpreview_mt) to actually use more than one core - without it,
# --parallel just interleaves fibers on one thread and buys nothing.
# Engine/Context are RWLock/Mutex-guarded for exactly this (see
# src/krikri_jinja/evaluator.cr, src/krikri_jinja/context.cr); anything
# that adds a new module-level mutable singleton needs the same care,
# and any spec exercising one needs the same serialization as
# spec/krikri_jinja/default_engine_spec.cr.
test: build-spec
    CRYSTAL_WORKERS=4 {{abs_spec_bin}} --parallel 4

# Single-threaded run (no -Dpreview_mt) - use this to bisect whether a
# failure is a real bug or a parallel-run race like the one above.
test-serial:
    crystal spec {{regex_policy}}

build-spec:
    mkdir -p .crystal-build-cache
    crystal build -Dpreview_mt {{regex_policy}} spec/krikri_jinja/*.cr -o {{abs_spec_bin}}

# Build and run every benchmark. Same -Duse_pcre2 policy as build-spec;
# --error-on-warnings turns each build into a gate, so a deprecated API
# (e.g. Time.monotonic) fails the recipe instead of just printing.
bench:
    @echo "== bench_globals"
    crystal run --error-on-warnings {{regex_policy}} bench/bench_globals.cr
    @echo "== bench_groupby"
    crystal run --error-on-warnings {{regex_policy}} bench/bench_groupby.cr
    @echo "== bench_include"
    crystal run --error-on-warnings {{regex_policy}} bench/bench_include.cr
    @echo "== bench_lexer"
    crystal run --error-on-warnings {{regex_policy}} bench/bench_lexer.cr
    @echo "== bench_parse"
    crystal run --error-on-warnings {{regex_policy}} bench/bench_parse.cr
    @echo "== bench_percent_encode"
    crystal run --error-on-warnings {{regex_policy}} bench/bench_percent_encode.cr
    @echo "== bench_undefined_miss"
    crystal run --error-on-warnings {{regex_policy}} bench/bench_undefined_miss.cr
    @echo "== bench_value_helpers"
    crystal run --error-on-warnings {{regex_policy}} bench/bench_value_helpers.cr

# Differential test vs real Jinja2 (2,967 cases); exits nonzero on unmarked divergence.
compare:
    ./compare/run.sh

# ameba lints the whole repo; `just lint` builds the binary first because
# `shards install` only fetches ameba's source stub (its own shard.yml has no
# postinstall), so lib/ameba/bin/ameba does not exist after installing. The
# build carries the same -Duse_pcre2 policy: ameba 1.7.0's own formatter uses
# a lookahead regex the default Mica engine rejects.
lint:
    crystal build {{regex_policy}} lib/ameba/bin/ameba.cr -o lib/ameba/bin/ameba
    lib/ameba/bin/ameba

format:
    crystal tool format

format-check:
    crystal tool format --check
