require "./krikri_jinja/python_compat"
require "./krikri_jinja/lexer"
require "./krikri_jinja/bigmath"
require "./krikri_jinja/python_random"
require "./krikri_jinja/nodes"
require "./krikri_jinja/parser"
require "./krikri_jinja/context"
require "./krikri_jinja/value_helpers"
require "./krikri_jinja/py_math"
require "./krikri_jinja/bound_method"
require "./krikri_jinja/name_usage"
require "./krikri_jinja/arg_validation"
require "./krikri_jinja/debug_dump"
require "./krikri_jinja/filters"
require "./krikri_jinja/py_methods"
require "./krikri_jinja/str_format"
require "./krikri_jinja/tests"
require "./krikri_jinja/evaluator"
require "./krikri_jinja/globals"

module KrikriJinja
  VERSION = "1.5.0"

  # Trailing segment of a (possibly collection-qualified) filter or test
  # name: `ansible.builtin.ternary` tails to `ternary`, the way Ansible
  # resolves `| ansible.builtin.ternary` to the registered `ternary`. A
  # name with fewer than two dots is not qualified, so the name itself is
  # returned. Downcased because filters and tests are registered downcased
  # (see Engine#register_filter / Engine#register_test), so lookups must
  # downcase too or `| ansible.builtin.Ternary` would miss.
  def self.qualified_name_tail(name : String) : String
    (name.count('.') >= 2 ? name.rpartition('.')[2] : name).downcase
  end

  # Prefix marking a string as the decimal text of an integer too wide
  # for Int64 (RSA moduli, EC coordinates, big certificate serial
  # numbers), carried through the JSON::Any world krikri's engine
  # boundary speaks. JSON::Any's raw union tops out at Int64, so a host
  # cannot hand the engine a real wide integer directly: the host stores
  # the value as this marked string instead, #from_json_any turns it into
  # a BigIntValue (so templates, tests and comparisons see a real int),
  # and #to_json_any turns a BigIntValue back into the marked string for
  # the return trip. The private-use control character makes a false
  # positive on real string data effectively impossible. krikri keeps a
  # byte-identical constant in Krikri::BIGINT_SENTINEL_PREFIX for the
  # plugin binaries, which link neither this shard nor the jinja engine
  # and so cannot reference it here.
  BIGINT_SENTINEL_PREFIX = "\u{E000}bigint:"

  # Per-fiber undefined-miss counters - the signal krikri's strict-undefined
  # probe gate reads as a before/after delta. A missing variable name, a
  # missing attribute/key on a resolved container, an attribute on a scalar
  # each count once (Context#undefined_named signals it).
  #
  # Monotonic by design (never reset): a caller captures the count before
  # evaluating an expression and compares after, so concurrent fibers each
  # see only their own increments and a missed reset can never hide a
  # signal. Keyed by fiber because substitution never yields.
  #
  # krikri #111: a short-lived render fiber that touched a missing name used
  # to pin its entry - and the Fiber object - for the life of the process.
  # Entries for finished fibers (Fiber#dead?) are now reclaimed lazily, so
  # fiber churn no longer accumulates. note/count keep the per-fiber
  # contract - a live fiber's count is never reset or dropped - and the
  # mutex keeps the hash and the sweep safe across fibers under
  # -Dpreview_mt (krikri #33).
  class MissSignals
    # Finished fibers' entries are reclaimed once the map holds this many
    # fibers. After a sweep the threshold grows with the live set (twice the
    # post-sweep size, never below this base), so a steady stream of live
    # fibers - nothing to reclaim - costs an amortized O(1) scan, while a
    # stream of finished fibers stays bounded near this base.
    SWEEP_BASE = 64

    @counts = {} of Fiber => Int32
    @mutex = Mutex.new
    @sweep_at = SWEEP_BASE

    def note(fiber : Fiber) : Nil
      @mutex.synchronize do
        @counts[fiber] = (@counts[fiber]? || 0) + 1
        reclaim_finished if @counts.size >= @sweep_at
      end
    end

    def count(fiber : Fiber) : Int32
      @mutex.synchronize { @counts[fiber]? || 0 }
    end

    # Fibers currently tracked. Reclamation keeps this bounded under fiber
    # churn; the specs assert it. Exposed for observability.
    def size : Int32
      @mutex.synchronize { @counts.size }
    end

    private def reclaim_finished : Nil
      @counts.reject! { |tracked, _| tracked.dead? }
      @sweep_at = Math.max(SWEEP_BASE, @counts.size * 2)
    end
  end

  @@miss_signals = MissSignals.new

  def self.note_miss : Nil
    @@miss_signals.note(Fiber.current)
  end

  def self.miss_count : Int32
    @@miss_signals.count(Fiber.current)
  end

  @@quote_table : Array(Bool)?
  @@quote_table_mutex = Mutex.new

  private def self.quote_table : Array(Bool)
    # Fast path: once built, the table is read-only and needs no mutex.
    if (table = @@quote_table)
      return table
    end
    @@quote_table_mutex.synchronize do
      @@quote_table ||= begin
        t = Array(Bool).new(256, false)
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-~".each_byte { |b| t[b] = true }
        t
      end
    end
  end

  private HEX = "0123456789ABCDEF"

  # Percent-encoding matching urllib.parse.quote (space becomes %20).
  def self.percent_encode(s : String, extra_safe : String = "") : String
    table = quote_table
    if extra_safe.empty?
      String.build do |io|
        s.each_byte do |b|
          if table.unsafe_fetch(b)
            io << b.chr
          else
            io << '%' << HEX[b >> 4] << HEX[b & 15]
          end
        end
      end
    else
      extra = extra_safe.bytes
      String.build do |io|
        s.each_byte do |b|
          if table.unsafe_fetch(b) || extra.includes?(b)
            io << b.chr
          else
            io << '%' << HEX[b >> 4] << HEX[b & 15]
          end
        end
      end
    end
  end

  # Percent-encoding matching urllib.parse.quote_plus (space becomes +).
  # One pass: every '%' in percent_encode's output starts a three-char
  # escape, and only byte 0x20 encodes to "%20", so mapping the space byte
  # to '+' here is byte-identical to encoding then gsub("%20", "+").
  def self.quote_plus(s : String) : String
    table = quote_table
    String.build do |io|
      s.each_byte do |b|
        if b === 0x20_u8
          io << '+'
        elsif table.unsafe_fetch(b)
          io << b.chr
        else
          io << '%' << HEX[b >> 4] << HEX[b & 15]
        end
      end
    end
  end

  # Python's str.center: the odd padding character goes left only when width is odd.
  def self.center_left(pad : Int, width : Int) : Int
    pad // 2 + ((pad & width) & 1)
  end

  # Deep-converts plain Crystal values (nested hashes/arrays of mixed types)
  # into boxed template values.
  def self.wrap_value(x) : AnyValue
    case v = x
    when AnyValue  then v
    when JSON::Any then from_json_any(v)
    when Bytes     then AnyValue.new(BytesValue.new(v.dup))
    when Array     then AnyValue.new(v.map { |e| wrap_value(e) })
    when Hash
      h = {} of String => AnyValue
      v.each { |k, e| h[k.to_s] = wrap_value(e) }
      AnyValue.new(h)
    when Nil, Bool, Int64, Float64, String then AnyValue.new(v)
    when Int32                             then AnyValue.new(v.to_i64)
    else
      raise KrikriJinja.json_compatibility_error(KrikriJinja.crystal_type_label(v))
    end
  end

  # Converts a JSON::Any value into a boxed template value.
  def self.to_json_any(value : AnyValue) : JSON::Any
    case raw = value.raw
    when Undefined
      raise KrikriJinja.undefined_error(raw) if raw.strict?
      JSON::Any.new(nil)
    when TupleValue then JSON::Any.new(raw.items.map { |item| to_json_any(item) })
    when BytesValue
      raise KrikriJinja.json_serialization_error("bytes")
    when GeneratorValue then JSON::Any.new(raw.materialize.map { |item| to_json_any(item) })
    when Array          then JSON::Any.new(raw.map { |item| to_json_any(item) })
    when Hash
      object = {} of String => JSON::Any
      raw.each { |key, item| object[KrikriJinja.dict_key_wire(key)] = to_json_any(item) }
      JSON::Any.new(object)
    when BoundMethod                       then raw.to_json_any
    when BigIntValue                       then JSON::Any.new(BIGINT_SENTINEL_PREFIX + raw.value)
    when HostObject                        then raw.to_json_any
    when Markup                            then JSON::Any.new(raw.value)
    when Nil, Bool, Int64, Float64, String then JSON::Any.new(raw)
    else
      raise KrikriJinja.json_compatibility_error(KrikriJinja.type_label(raw))
    end
  end

  # Converts a JSON::Any value into a boxed template value. Deep boxing is
  # delegated to .wrap_value; only the BIGINT sentinel wire form is special.
  def self.from_json_any(x : JSON::Any) : AnyValue
    raw = x.raw
    if raw.is_a?(String) &&
       raw.starts_with?(BIGINT_SENTINEL_PREFIX) &&
       (digits = raw[BIGINT_SENTINEL_PREFIX.size..]) &&
       digits.matches?(BIGINT_DECIMAL_REGEX)
      # A BIGINT_SENTINEL_PREFIX-marked string is the host's wire form of
      # an integer too wide for Int64 (see the constant's comment) -
      # templates, tests and comparisons must see a real int, not text.
      return AnyValue.new(BigIntValue.new(digits))
    end
    wrap_value(raw)
  end

  # Builds a boxed context hash from plain Crystal values.
  def self.context(h : Hash(String, V)) : Hash(String, AnyValue) forall V
    result = {} of String => AnyValue
    h.each { |k, v| result[k] = wrap_value(v) }
    result
  end

  # Distinguishes an undefined expression result from an expression that
  # legitimately evaluated to JSON null. `evaluate_expression` cannot make
  # that distinction on its own, because both surface as nil.
  struct ExpressionResult
    getter value : JSON::Any?
    getter undefined : Bool

    def initialize(@value : JSON::Any?, @undefined : Bool)
    end

    def undefined? : Bool
      @undefined
    end
  end

  # The engine used by the module-level convenience APIs (`render`,
  # `evaluate_expression`, ...). Callers that need Ansible-style filters,
  # tests, functions, or globals can register them once here instead of
  # building and configuring a private engine at every call site.
  @@default_engine : Engine? = nil
  # Guards the @@default_engine singleton itself (its lazy init and reset),
  # separately from the Engine-internal RWLock that guards one instance's
  # own filters/tests/globals/caches.
  @@default_engine_mutex = Mutex.new

  def self.default_engine : Engine
    @@default_engine_mutex.synchronize { @@default_engine ||= Engine.new }
  end

  # Builds an engine that inherits the shared default engine's registered
  # filters, tests, and globals, with the caller's loader, lexer options, and
  # undefined behavior. Use this instead of `Engine.new` when host extensions
  # must stay visible (for example a .j2 render with its own loader).
  def self.derive_engine(loader : Loader? = nil, options : LexerOptions = LexerOptions.new,
                         undefined : Undefined = Undefined.new,
                         host_context : HostContext? = nil) : Engine
    default_engine.derive_with(loader, options, false, undefined, host_context)
  end

  def self.reset_default_engine : Engine
    @@default_engine_mutex.synchronize { @@default_engine = Engine.new }
  end

  def self.register_default_filter(name : String, &block : FilterFn) : Engine
    default_engine.register_filter(name, &block)
  end

  def self.register_default_test(name : String, &block : TestFn) : Engine
    default_engine.register_test(name, &block)
  end

  def self.register_default_json_filter(name : String, &block : JsonFilterFn) : Engine
    default_engine.register_json_filter(name, &block)
  end

  def self.register_default_json_test(name : String, &block : JsonTestFn) : Engine
    default_engine.register_json_test(name, &block)
  end

  def self.register_default_function(name : String, &block : FunctionFn) : Engine
    default_engine.register_function(name, &block)
  end

  def self.register_default_json_function(name : String, &block : JsonFunctionFn) : Engine
    default_engine.register_json_function(name, &block)
  end

  def self.register_default_global(name : String, value) : Engine
    default_engine.register_global(name, value)
  end

  def self.register_default_loader_function(name : String, template_name : String) : Engine
    default_engine.register_loader_function(name, template_name)
  end

  def self.default_known_filter?(name : String) : Bool
    default_engine.known_filter?(name)
  end

  def self.default_known_test?(name : String) : Bool
    default_engine.known_test?(name)
  end

  # The engine a module-level expression call runs on. Like `derive_engine`,
  # it picks StrictUndefined per `strict`, and a loader-based call still
  # derives from the default engine so registrations stay visible either way.
  # When the caller brings no loader and no host context *and* the default
  # engine already carries the requested strictness, the default engine is
  # returned as-is, so its parsed-expression cache is reused across calls
  # instead of being rebuilt on every call (krikri #108). A call that does
  # need derivation gets a fresh engine that re-owns its mutable caches
  # (krikri #90/#92/#93); because each such module-level call derives a new
  # engine - and a new cache - a host that evaluates the same expressions
  # repeatedly should retain and reuse one derived engine (via `derive_engine`
  # or a private `Engine`) instead of re-deriving per call, and must not share
  # a derived engine's mutable cache across hosts.
  private def self.default_expression_engine(strict : Bool, loader : Loader?, host_context : HostContext?) : Engine
    base = default_engine
    return base if loader.nil? && host_context.nil? && strict == base.undefined.strict?
    engine = if loader
               derive_engine(loader, undefined: strict ? StrictUndefined.new : Undefined.new)
             else
               base.with_undefined(strict ? StrictUndefined.new : Undefined.new)
             end
    host_context ? engine.with_host_context(host_context) : engine
  end

  def self.parse_expression(source : String, options : LexerOptions = LexerOptions.new) : Nodes::ExprNode
    Parser.parse_expression(source, options)
  end

  def self.evaluate_expression(source : String, variables : Hash(String, JSON::Any) = {} of String => JSON::Any,
                               strict : Bool = false, loader : Loader? = nil,
                               host_context : HostContext? = nil) : JSON::Any?
    default_expression_engine(strict, loader, host_context).evaluate_json(source, variables)
  end

  # Like `evaluate_expression`, but reports undefined results explicitly so
  # callers can tell them apart from a JSON null value.
  def self.evaluate_expression_result(source : String, variables : Hash(String, JSON::Any) = {} of String => JSON::Any,
                                      strict : Bool = false, loader : Loader? = nil,
                                      host_context : HostContext? = nil) : ExpressionResult
    value = default_expression_engine(strict, loader, host_context)
      .evaluate_expression(source, boxed_variables(variables))
    if value.raw.is_a?(Undefined)
      ExpressionResult.new(nil, true)
    else
      ExpressionResult.new(to_json_any(value), false)
    end
  end

  def self.evaluate_expression_value(source : String, variables : Hash(String, JSON::Any) = {} of String => JSON::Any,
                                     strict : Bool = false, loader : Loader? = nil,
                                     host_context : HostContext? = nil) : AnyValue
    default_expression_engine(strict, loader, host_context).evaluate_expression(
      source, boxed_variables(variables)
    )
  end

  # Box JSON wire values into template values - the conversion the
  # module-level expression APIs share before handing variables to the
  # engine.
  private def self.boxed_variables(variables : Hash(String, JSON::Any)) : Hash(String, AnyValue)
    variables.transform_values { |item| from_json_any(item) }
  end

  # The engine a module-level render runs on: the shared default engine,
  # or one derived from it (so registrations stay visible either way) when
  # the caller brings a loader, with host_context stamped on when given.
  private def self.render_engine(loader : Loader?, host_context : HostContext?) : Engine
    engine = loader ? derive_engine(loader) : default_engine
    host_context ? engine.with_host_context(host_context) : engine
  end

  # Renders `source` with the default engine, or with an engine derived from
  # it (via `derive_engine`) when `loader` is given, so anything registered on
  # the default engine stays visible in both paths.
  def self.render(source : String, variables : Hash(String, V) = {} of String => String,
                  loader : Loader? = nil, host_context : HostContext? = nil) : String forall V
    render_engine(loader, host_context).render_string(source, context(variables))
  end

  def self.render(source : String, variables : Hash(String, AnyValue),
                  loader : Loader? = nil, host_context : HostContext? = nil) : String
    render_engine(loader, host_context).render_string(source, variables)
  end
end
