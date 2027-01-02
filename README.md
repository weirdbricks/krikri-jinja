# krikri-jinja

A from-scratch Jinja2 template engine in Crystal, written as a clean-room
reimplementation for the [krikri-playbook](https://github.com/weirdbricks/krikri)
project.

## Clean-room basis

This implementation is written **from the Jinja2 Template Designer
Documentation and the Jinja2 Template Developer Documentation** - the public
specifications of what Jinja2 templates must mean - not from the source code
of any existing Jinja2 implementation. No implementation source was read or
referenced while writing the lexer, parser, or evaluator. Behavior is verified
against the documented semantics and against expected-output examples written
from the docs.

## Status (v1.5.1)

Implemented:

- Lexer for `{{ ... }}`, `{% ... %}`, `{# ... #}` with configurable delimiters
- Full expression grammar: arithmetic (`+ - * / // % **`), comparisons
  (including chained), `in` / `not in`, `is` / `is not` tests, `~` concat,
  filters with args/kwargs, attribute/item access, slicing (incl. step),
  calls with positional/keyword arguments and `*args` / `**kwargs` expansion,
  conditional expressions (`a if b else c`), list / dict / tuple literals,
  adjacent string concatenation
- Statements: `if/elif/else`, `for` (with `if` filter, `else`, unpacking),
  `set` (incl. `namespace` attribute assignment), `block` (incl. `super()`,
  `required`, and `scoped` modifiers), `macro` (with defaults), `call` (with
  `caller()`), `filter`, `with`, `include` (`ignore missing`, `with/without
  context`), `extends`, `import`/`from ... import`, `do`, `autoescape`
- `loop` variable: `index`, `index0`, `revindex`, `revindex0`, `first`,
  `last`, `length`, `previtem`, `nextitem`, `depth`, `depth0`
- 54 built-in filters (upper, lower, sort, map, select, groupby, batch,
  slice, join, default, tojson, ...) and 39 built-in tests
- Globals: `range`, `dict`, `namespace`, `cycler`, `joiner`, `lipsum`,
  `random`
- Template inheritance (multi-level `extends` + block override), includes,
  imports; `DictLoader` / `FileSystemLoader`
- Python-style semantics: truthiness, `True == 1`, floor division/modulo
  sign behavior, `None` stringification, CPython string repr, and
  arbitrary-precision integer arithmetic beyond `Int64`

Additional compatibility features:

- `{% raw %}` blocks (including `{%- raw -%}` marker forms)
- Whitespace control: `{{- -}}`, `{%- -%}` markers, `trim_blocks`,
  `lstrip_blocks`, `keep_trailing_newline` (default false, matching the
  documented environment default)
- Custom delimiters per engine (`block_start/end`, `var_start/end`,
  `comment_start/end`)
- Recursive `{% for %}` with `{{ loop(children) }}` recursion and
  `loop.depth`; `loop.cycle(...)` and `loop.changed(...)`
- Macro introspection: `varargs`, `kwargs`, `name`, `caller`
- `*`/`**` unpacking in filter and block-`filter` arguments as well as
  bare calls
- `dict.pop(key[, default])` through attribute access, with Python's own
  `KeyError`/`TypeError` wording on the failure paths
- Arithmetic and unary operators on an undefined value fail with that
  value's own message (`'name' is undefined`), not a generic type error
- `{% call(x, y) macro() %}` caller-body parameters
- `{% set x %}...{% endset %}` block form
- `{% include ['a.html', 'b.html'] %}` fallback lists
- `not` binds looser than comparisons (`not x in y` == `not (x in y)`)
- Hex/octal/binary integer literals
- Filters: `dictsort`, `filesizeformat`, `forceescape`, `center`, `random`
  (sequence choice plus Ansible-compatible `random(n)`, `random(start, stop)`,
  `random(start, stop, step)` ranges and deterministic `seed=`), `pprint`,
  `urlize`, `int(base=)`, `unique(attribute=)`, `format` with full
  %-conversion support, `Markup`-aware `safe`/`escape` under autoescape
- Tests: `escaped`, `filter`, `test`, `sameas`
- Recursion/cycle guard: self and mutual `{% include %}` / `{% import %}`
  cycles and infinitely recursive macros abort with a clean
  `TemplateRecursionError` ("Recursive loop detected in template: maximum
  recursion depth exceeded"), matching ansible/Jinja2 instead of silently
  truncating or overflowing the stack. Finite recursion keeps working; a
  missing required macro parameter fails with ansible's "parameter 'x' was
  not provided".
- Python-equivalent argument validation for built-in filters and tests:
  unknown keywords, extra positional arguments, missing required arguments
  and non-integer counts raise the matching `TypeError` wording (e.g.
  `sync_do_join() got an unexpected keyword argument 'sep'`) instead of
  silently ignoring them.
- Native block rendering: `Engine#render_value` / `render_parsed_value`
  return the native container/scalar when a template emits exactly one
  output chunk with no literal text, and `{% set x %}...{% endset %}` stores
  that chunk natively (ansible's native_concat typing). The string render
  API still returns text and `Engine#finalize` still receives each
  pre-stringify output value.
- Literal dict keys that look numeric are stored distinctly from integer
  keys, so `{'1': 'x'}[1]` misses instead of matching the string key `"1"`.
  Numeric/bool keys still match by Python value, but there is no plain-string
  fallback: an int/float subscript never matches a string key.
- `Engine#render(name)` for loader-based rendering, engine-level
  `autoescape`, `StrictUndefined`, structured expression evaluation, and
  engine-local filter/test/global/function registration
- `{% spaceless %}` and `{% debug %}`. Neither is plain Jinja2: `spaceless`
  is Django's documented "remove the whitespace between HTML tags" rule (no
  Jinja2 release ships the tag, so `compare/render.py` shims the same rule),
  while `debug` is Jinja2's optional `jinja2.ext.debug` extension (added in
  2.11, off by default). The debug dump is pprint-shaped and deterministic,
  so its bytes differ from real Jinja2's, which embeds object addresses and
  its own builtin inventory
- `{% trans %}` / `{% pluralize %}`, the documented i18n extension tag
  (parsed unconditionally, where real Jinja2 needs the extension enabled),
  including the `trimmed`/`notrimmed` modifiers, bare-name bindings and the
  `pgettext` context string. No gettext backend is installed, so a block
  renders its own text (and picks the plural form by the same count rule
  `ngettext` applies). `Engine#i18n_trimmed` turns on the documented
  `ext.i18n.trimmed` policy, which trims every block unless it is marked
  `notrimmed`. A configured `finalize` runs once over the composed message,
  not over its substitutions

Known gaps: translation backends and the `gettext`/`ngettext`/`_` globals
(out of scope),
`truncate` `nowrap`, `groupby` secondary sort guarantees,
`wordwrap` `break_long_words` tuning, and complex results from negative
fractional powers such as `-5 ** 2.5`. Lazy filter generators are iterated by
templates but do not reproduce Python's process-specific `<generator ... at
0x...>` repr. Integers beyond `Int64` use a dedicated runtime value type, so
digit-shaped strings remain ordinary strings.

## Usage

```crystal
require "krikri-jinja"

KrikriJinja.render("Hello {{ name | upper }}!", {"name" => "world"})
# => "Hello WORLD!"

engine = KrikriJinja::Engine.new(KrikriJinja::FileSystemLoader.new("templates"))
engine.render_string("{% extends 'base.html' %}")
```

## Structured expressions and extensions

Expression evaluation returns a typed `JSON::Any` value instead of rendered
text. JSON `null` remains distinct from an undefined expression result:
lenient undefined is returned as `nil`, while strict undefined raises a
`TemplateError`.

```crystal
vars = {"items" => JSON.parse(%([{"name": "a"}, {"name": "b"}]))}
result = KrikriJinja.evaluate_expression("items | map(attribute='name')", vars)
result.to_json
# => ["a","b"]
```

Use an engine to configure strict undefined and register extensions locally.
The `register_json_*` APIs accept only JSON-compatible values, so callers do
not need to construct internal `AnyValue` instances.

```crystal
engine = KrikriJinja::Engine.new(
  KrikriJinja::DictLoader.new({"partial.html" => "hello"}),
  undefined: KrikriJinja::StrictUndefined.new
)
engine.register_json_filter("exclaim") do |value, _args, _kwargs|
  JSON::Any.new("#{value.as_s}!")
end
engine.register_json_test("text") do |value, _args, _kwargs|
  value.raw.is_a?(String)
end
engine.register_json_function("identity") do |args, _kwargs|
  args[0]
end
engine.register_global("answer", JSON::Any.new(42))
engine.register_loader_function("partial", "partial.html")
engine.render_string("{{ 'hello' | exclaim }} {{ 'hello' is text }} {{ identity([1, true]) | tojson }} {{ partial() }}")
# => "hello! True [1,true] hello"
```

`register_filter`, `register_test`, and `register_function` expose the native
value API for extensions that need `AnyValue`; `register_global` accepts plain
values and deep-converts nested arrays and hashes. `known_filter?` and
`known_test?` support compile-time feature checks. `TemplateError#to_json`
returns a structured error object containing its kind, message, line, and
optional operation or template metadata.

### Shared default engine

Callers that do not want to build and pass an engine at every call site can
register extensions once on the engine shared by the module-level `render`,
`evaluate_expression`, and `evaluate_expression_result` helpers:

```crystal
KrikriJinja.register_default_json_filter("exclaim") do |value, _args, _kwargs|
  JSON::Any.new("#{value.as_s}!")
end
KrikriJinja.render("{{ 'hello' | exclaim }}") # => "hello!"
```

`register_default_test`, `register_default_filter`, `register_default_json_test`,
`register_default_json_function`, `register_default_function`, `register_default_global`,
and `register_default_loader_function` mirror their `Engine` counterparts;
`default_known_filter?` / `default_known_test?` and `reset_default_engine` round
out the surface. Each call to `evaluate_expression` still gets its own engine,
derived from the default one, so per-call `strict:` and `loader:` arguments keep
working and cannot leak state into the shared engine.

### Host context

Hosts that need controller-side state inside a registration (variable scope,
role paths, plugin runners) subclass `KrikriJinja::HostContext` and hand an
instance to the call:

```crystal
class AnsibleContext < KrikriJinja::HostContext
  getter vars : Hash(String, JSON::Any)
  def initialize(@vars)
  end
end

KrikriJinja.register_default_function("lookup") do |args, kwargs, ctx|
  host = ctx.host_context.as(AnsibleContext)
  # ... call out to the controller's lookup plugin with host.vars ...
end

KrikriJinja.render(template, vars, host_context: AnsibleContext.new(vars))
```

`render`, `evaluate_expression`, `evaluate_expression_result`, and
`evaluate_expression_value` all accept `host_context:`; the engine passes it to
every registered filter, test, and function it invokes, including inside
includes, imports, and macros.

### Undefined versus null

Explicit `{%+ ... +%}` KEEP markers are supported: a tag closed with `+%}`
does not eat the newline that follows it, even with `trim_blocks` enabled.

A `{%-`/`-%}` marker strips only the whitespace that directly abuts its tag.
When `trim_blocks` (or a preceding `-%}`) has already consumed the whitespace
between a tag and a following `{%-`, the `{%-` has nothing left to strip and
does not reach back into earlier content: a `{% for ... -%} ... {% endfor %}
{%- endif %}` block keeps each iteration's own trailing newline even though
`trim_blocks` ate the newline between `{% endfor %}` and `{%- endif %}`.

`x in list` never raises for an undefined left operand; it reports False,
matching Python and real Ansible.

`KrikriJinja.ansible_strict_undefined` is Ansible's own strict undefined:
it raises when an undefined value is used, and chains through attribute and
subscript access on the way there, so `x | default(other.thing.y)` stays lazy
when `x` is defined. Plain `StrictUndefined` keeps Jinja2's non-chaining
behavior.

Strict-undefined failures now name the variable that was missing
("'missing_thing' is undefined"), matching real Ansible's own message.

`evaluate_expression` returns `nil` both for a JSON `null` result and for an
undefined expression under lenient undefined. Callers that must tell those
apart (for strict-conditional semantics) use `evaluate_expression_result`:

```crystal
KrikriJinja.evaluate_expression_result("missing").undefined? # => true
KrikriJinja.evaluate_expression_result("none").undefined?    # => false
KrikriJinja.evaluate_expression_result("none").value.to_json # => "null"
```

### Settings for hosts with stricter undefined values

All of these are off by default, so ordinary rendering keeps Jinja's behaviour.

- `undefined_propagation`: an undefined value or argument makes a filter call
  return that undefined without running, and so does one inside a container the
  filter reads. `undefined_value_filters` and `undefined_argument_filters` name
  the filters that handle undefined values themselves.
- `undefined_hook`: called before each filter or test with its value and
  arguments, for hosts whose containers have members to resolve first.
- `strict_subscripts`: an index past the end of a list is always an error.

### Error details

A `TemplateError` carries Python's wording in `raw_message`, a `kind` (`Type`
for a `TypeError`) and, where they apply, the fields `operand_types`,
`undefined_name`, `object_type`, `attribute` and `key`.

## Differential testing against real Jinja2

`compare/` renders a shared case corpus with **both** real Jinja2 (via
`python3` with the `jinja2` package installed) and this engine, then diffs
the outputs byte for byte:

```bash
./compare/run.sh
# total: 3,008 cases; a green run ends with "divergent: 0" and exits 0
# (the 12 marked trade-off cases print under "known divergences")
```

- `compare/gen_cases.py` generates `cases.json` (3,008 cases: literals,
  arbitrary-precision arithmetic, filters, tests, statements, string and
  integer methods, whitespace control, raw blocks, inheritance/includes/
  imports, autoescape, recursive loops, and fuzz-class regressions)
- `compare/render.py` renders with real Jinja2 (same environment defaults:
  `trim_blocks=false`, `keep_trailing_newline=false`, default `Undefined`)
- `compare/render.cr` renders with krikri-jinja
- Both renderers group cases by their exact `(env, templates)` configuration
  and reuse one Environment/Engine per group (krikri #120); data conversion
  and render contexts stay per case. A case carrying `"fresh_engine": true`
  gets a fresh Environment/Engine - the opt-out reserved for future stateful
  cases.
- `compare/common.py` holds the shared harness rules (krikri #79): JSONL
  loading, the compatibility rules and the single address-skipping regex,
  imported by `compare.py`, `fuzz_compare.py` and `render.py`
- `compare/compare.py` diffs; both-error counts as compatible (the two
  engines use different exception vocabularies), one-ok-one-error or any
  output difference is a divergence; cases carrying an `expected_divergence`
  note are reported as known, not divergent
- `compare/fuzz_run.sh` runs generated multi-round sweeps and reports each
  completed seed. Render timeouts are reported as failed rounds while the
  sweep continues; Python outputs containing generator memory addresses are
  skipped, and any remaining addresses are normalized before comparison.

Cases can carry an `expected_divergence` note in `gen_cases.py`; `compare.py`
still renders and diffs them and reports them under "known divergences", but
does not fail the run on them - that is the recorded baseline (krikri #32). A
marked case that starts matching again is simply counted as identical, so the
marker can be dropped. Two kinds are marked today:

- **ansible-parity laziness** (9 cases): the engine materializes lazy filter
  generators at the filter-call boundary for ansible-core 2.19 parity (see
  `spec/krikri_jinja/generator_materialization_spec.cr`), so `unique`/`batch`/
  `map`/`selectattr`/`rejectattr` results feed `| length` and `| last`
  directly; plain Jinja2 3.1.6 keeps them lazy and raises `TypeError` there.
- **markup oracle drift** (2 cases): the engine's `Markup` method-argument
  escaping was verified against markupsafe 2.1.5 (see
  `spec/krikri_jinja/markup_str_subclass_spec.cr`); markupsafe 3.x stopped
  escaping the `replace`/`partition` arguments, so these two cases only match
  a 2.1.5-era oracle.
- **pcre2 whitespace parity** (1 case): PCRE2's Unicode `\s` includes U+180E
  (Mongolian vowel separator) while Python's `re \s` does not, so the engine
  strips U+180E after a right-strip marker and real Jinja2 keeps it; the
  engine keeps the PCRE2 set on purpose (krikri #89, #106).

This harness found and fixed: undefined rendering as "" (not "None"),
filters binding tighter than unary minus, `map('filtername')` dispatch,
`min`/`max(attribute=)` returning the item, Python `round` semantics via
`sprintf`, string methods (`replace`, `split`, ...), tuple repr for
`dictsort`/`items`, Python-style `urlencode`, `slice` padding to the
longest column, `sum(start=)`, `indent(2, true)`, scientific-notation
literals, `{% raw %}` scanning past embedded `{%`, CPython string-repr
escaping, CPython `%`-format argument rules, lazy `slice` iteration,
deferred `slice(0)` errors and negative-count `slice` (krikri #32),
arbitrary-precision integer semantics, empty `Markup` falsiness, safe
out-of-range negative indexing, bare test-argument and chained-`is`
parsing, positional-after-keyword rejection in `is test(...)` arguments and
`*`/`**` unpacking there (krikri #67), and the constant-folding precedence
trap for negative-literal-base `**` expressions.

## Development

```bash
crystal spec -Duse_pcre2  # run the unit/integration suite (728 specs)
./compare/run.sh    # differential test against real Jinja2 (3,008 cases)
./compare/fuzz_run.sh 8 3000 1000  # 8 fuzz rounds, starting at seed 1001
just lint           # ameba over the whole repo (builds lib/ameba/bin/ameba first)
just format         # crystal tool format over the sources
```

Every Crystal build of this repo passes `-Duse_pcre2` (the justfile's
`regex_policy`, the pre-commit hook, `compare/run.sh`, `compare/fuzz_run.sh`):
`src/krikri_jinja/bigmath.cr` uses a lookahead regex that the default Mica
regex engine rejects at compile time. The engine policy is PCRE2 only — never
adapt the pattern to Mica; keep the flag in any new script or harness.

Commits are gated locally: enable the tracked hook once per clone with
`git config core.hooksPath .githooks`. It requires ameba to be clean and the
compiler to report no warnings (deprecations included) before a commit that
touches Crystal, shard or ameba config files goes through. The checks read the
working tree, so unstaged changes are what they see. Linting needs Crystal
1.19 or newer (ameba's own requirement), even though the shard runs on 1.10.
