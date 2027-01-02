# Shared cached-build helper for the differential harness (krikri #121).
#
# compare/run.sh renders with a debug build and compare/fuzz_run.sh with a
# release build; both used to recompile compare/render.cr on every run (the
# former with `crystal run`, the latter with an unconditional `crystal build
# --release`). Sourcing this file and calling build_renderer puts the binary in
# .crystal-build-cache/compare and rebuilds it only when compare/render.cr or a
# library source is newer than the cached binary - the same source-timestamp
# dependency check `just bench` uses in the justfile - so the logic lives here
# once instead of being copied into both scripts. This is deliberately separate
# from the benchmark binary cache (#104).
#
#   build_renderer <debug|release>
#
# Builds the renderer for the given mode into .crystal-build-cache/compare and
# echoes that path on stdout. Build chatter goes to stderr so stdout carries
# only the path the caller captures.

# Every Crystal build must pass -Duse_pcre2: bigmath.cr's lookahead regex is
# rejected by the default Mica engine (AGENTS.md / README). Mirrors the
# justfile's regex_policy; never drop it.
_BUILD_RENDERER_REGEX_POLICY="-Duse_pcre2"

# Repo root, resolved from this file so the helper works from any cwd.
_BUILD_RENDERER_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

build_renderer() {
  local mode="$1"
  local cache_dir="$_BUILD_RENDERER_ROOT/.crystal-build-cache/compare"
  local src="$_BUILD_RENDERER_ROOT/compare/render.cr"
  local out
  local -a build_flags=()

  case "$mode" in
    debug)
      out="$cache_dir/render-debug"
      ;;
    release)
      out="$cache_dir/render-release"
      build_flags+=(--release)
      ;;
    *)
      echo "build_renderer: unknown mode '$mode' (want debug or release)" >&2
      return 2
      ;;
  esac

  mkdir -p "$cache_dir"
  # Reuse the cached binary unless it is missing or compare/render.cr or any
  # library source is newer than it: find the first .cr newer than the binary
  # and stop at the first hit, exactly like the justfile's bench recipe.
  if [ ! -x "$out" ] ||
     [ -n "$(find "$src" "$_BUILD_RENDERER_ROOT/src" -newer "$out" -name '*.cr' -print -quit)" ]; then
    echo "== building compare/render.cr ($mode)" >&2
    # crystal build's stdout is folded into stderr so the only thing on this
    # function's stdout is the binary path the caller captures.
    if ! crystal build "$_BUILD_RENDERER_REGEX_POLICY" "${build_flags[@]}" "$src" -o "$out" >&2; then
      echo "build_renderer: crystal build failed ($mode)" >&2
      return 1
    fi
  fi
  printf '%s\n' "$out"
}