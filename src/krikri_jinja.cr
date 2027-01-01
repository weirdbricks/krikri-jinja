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

  # Per-fiber count of undefined VALUE creations (a missing variable name,
  # a missing attribute/key on a resolved container, an attribute on a
  # scalar) - the cheap "a miss happened somewhere in this evaluation"
  # signal krikri's strict-undefined probe gate reads as a before/after
  # delta. Monotonic by design (never reset): a caller captures the count
  # before evaluating an expression and compares after, so concurrent
  # fibers each see only their own increments and a missed reset can never
  # hide a signal. Keyed by fiber because substitution never yields.
  @@miss_signals = {} of Fiber => Int32
  @@miss_signals_mutex = Mutex.new

  def self.note_miss : Nil
    fiber = Fiber.current
    @@miss_signals_mutex.synchronize do
      @@miss_signals[fiber] = (@@miss_signals[fiber]? || 0) + 1
    end
  end

  def self.miss_count : Int32
    @@miss_signals_mutex.synchronize { @@miss_signals[Fiber.current]? || 0 }
  end

  @@quote_table : Array(Bool)?
  @@quote_table_mutex = Mutex.new

  private def self.quote_table : Array(Bool)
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
    extra = extra_safe.bytes
    String.build do |io|
      s.each_byte do |b|
        if table.unsafe_fetch(b) || (!extra.empty? && extra.includes?(b))
          io << b.chr
        else
          io << '%' << HEX[b >> 4] << HEX[b & 15]
        end
      end
    end
  end

  # Percent-encoding matching urllib.parse.quote_plus (space becomes +).
  def self.quote_plus(s : String) : String
    percent_encode(s).gsub("%20", "+")
  end

  # Python's str.center: the odd padding character goes left only when width is odd.
  def self.center_left(pad : Int, width : Int) : Int
    pad // 2 + ((pad & width) & 1)
  end

  def self.filesizeformat(bytes : AnyV, base : Int64, prefixes : Array(String), binary : Bool) : String
    # Match Python's filesizeformat: keep the original numeric value for the
    # singular/plural check (`bytes == 1`) and the unit loop; never truncate
    # a float to an integer before those. Exact integers (and big-ints) keep
    # their decimal text for the "Bytes" branch; floats truncate toward zero
    # there, as Python's "%d" does.
    byte_string : String? = nil
    value : Float64
    singular : Bool
    case raw = bytes
    when Int64
      byte_string = raw.to_s
      value = raw.to_f64
      singular = raw == 1
    when BigIntValue
      byte_string = raw.value
      value = raw.to_f64
      singular = raw.value == "1"
    when Float64
      value = raw
      singular = raw == 1.0
    when Bool
      byte_string = raw ? "1" : "0"
      value = raw ? 1.0 : 0.0
      singular = raw
    when String, Markup
      str = raw.is_a?(Markup) ? raw.value : raw
      stripped = str.strip
      if big_int_string?(stripped)
        return filesizeformat(BigIntValue.parse(stripped), base, prefixes, binary)
      elsif (f = stripped.to_f64?)
        value = f
        singular = f == 1.0
      else
        raise TemplateError.new("could not convert string to float: #{py_repr_string(stripped)}", 0, kind: ErrorKind::Runtime)
      end
    else
      raise TemplateError.new("float() argument must be a string or a real number, not '#{type_label(raw)}'", 0, kind: ErrorKind::Type)
    end

    return "1 Byte" if singular
    if value < base
      text = byte_string || value.trunc.to_i64.to_s
      return "#{text} Bytes"
    end

    units = ["Bytes"] + prefixes
    i = 0
    if value.nan?
      i = units.size - 1
      value /= base.to_f64 ** i
    else
      while value >= base && i < units.size - 1
        value /= base
        i += 1
      end
    end
    "#{sprintf("%.1f", value)} #{units[i]}"
  end

  # Python %-style formatting (the `format` filter). `tuple_arg` marks a
  # parenthesized right operand; CPython only errors on leftover args for
  # tuples and scalars, never for lists/dicts/undefined.
  def self.py_format(fmt : String, args : Array(AnyValue), tuple_arg : Bool = true, markup : Bool = false) : String
    if fmt.includes?("%(")
      # A format naming its keys needs a MAPPING operand. CPython only
      # accepts a bare mapping here - `'%(a)s' % ({'a': 1},)` is "format
      # requires a mapping", so a parenthesized (tuple) operand never
      # counts even when it holds a dict, and neither does an empty or
      # non-mapping one.
      mapping = (!tuple_arg && args.size == 1) ? args[0].raw.as?(Hash) : nil
      raise TemplateError.new("format requires a mapping", 0, kind: ErrorKind::Type) unless mapping
      return py_format_named(fmt, mapping, markup)
    end
    idx = 0
    conversions = 0
    fmt.scan(/%([-+ #0]*)(\*|\d+)?(?:\.(\*|\d+))?([sdicuxXoeEfFgGr%])/) { |m| conversions += 1 unless m[4] == "%" }
    fmt.scan(/%[-+ #0]*(?:\*|\d+)?(?:\.(?:\*|\d+))?([^%])/) do |m|
      char = m[1]
      unless "sdicuxXoeEfFgGr".includes?(char)
        raise TemplateError.new("unsupported format character '#{char}'", 0)
      end
    end
    if conversions == 0 && !tuple_arg && args.size == 1
      a = args[0].raw
      return fmt if a.is_a?(Array) || a.is_a?(Hash) || a.is_a?(Undefined) || a.is_a?(GeneratorValue)
      raise TemplateError.new("not all arguments converted during string formatting", 0, kind: ErrorKind::Type)
    end
    out = String.build do |io|
      pos = 0
      fmt.scan(/%([-+ #0]*)(\*|\d+)?(?:\.(\*|\d+))?([sdicuxXoeEfFgGr%])/) do |m|
        io << fmt[pos...m.begin(0)]
        pos = m.end(0)
        md = m
        flags = md[1]? || ""
        width_spec = md[2]?
        prec_spec = md[3]?
        conv = md[4]?.try(&.[-1]) || 's'
        if conv == '%'
          io << "%"
          next
        end
        width : Int64? = nil
        prec : Int64? = nil
        if width_spec == "*"
          w = args[idx]? || raise TemplateError.new("not enough arguments for format string", 0, kind: ErrorKind::Type)
          idx += 1
          width = w.raw.as?(Int64)
        elsif width_spec
          width = width_spec.try(&.to_i?).try(&.to_i64)
        end
        if prec_spec == "*"
          pv = args[idx]? || raise TemplateError.new("not enough arguments for format string", 0, kind: ErrorKind::Type)
          idx += 1
          prec = pv.raw.as?(Int64)
        elsif prec_spec
          prec = prec_spec.try(&.to_i?).try(&.to_i64)
        end
        arg = args[idx]? || raise TemplateError.new("not enough arguments for format string", 0, kind: ErrorKind::Type)
        idx += 1
        write_format_conversion(io, conv, flags, width, prec, arg, markup)
      end
      io << fmt[pos..]
    end
    if idx < args.size
      raise TemplateError.new("not all arguments converted during string formatting", 0, kind: ErrorKind::Type)
    end
    out
  end

  # %-formatting against a MAPPING operand (`'%(name)spec' | format(name=...)`,
  # `'%(name)s' % {'name': ...}`): each conversion names its key, `%%` is a
  # literal percent, and anything else CPython cannot take from a mapping
  # alone is an error with CPython's own wording.
  private def self.py_format_named(fmt : String, mapping : Hash(String, AnyValue), markup : Bool = false) : String
    spec = /%\(([^)]+)\)([-+ #0]*)(\*|\d+)?(?:\.(\*|\d+))?([sdicuxXoeEfFgGr%])/
    out = String.build do |io|
      pos = 0
      fmt.scan(spec) do |match|
        append_format_text(io, fmt[pos...match.begin(0)])
        pos = match.end(0)
        conv = match[5]?.try(&.[-1]) || 's'
        if conv == '%'
          io << "%"
          next
        end
        flags = match[2]? || ""
        width_spec = match[3]?
        prec_spec = match[4]?
        raise TemplateError.new("* wants int", 0, kind: ErrorKind::Type) if width_spec == "*" || prec_spec == "*"
        width = width_spec.try(&.to_i?).try(&.to_i64)
        prec = prec_spec.try(&.to_i?).try(&.to_i64)
        name = match[1]
        arg = mapping[name]? || raise TemplateError.new("'#{name}'", 0)
        write_format_conversion(io, conv, flags, width, prec, arg, markup)
      end
      append_format_text(io, fmt[pos..])
    end
    out
  end

  # Literal text between %-conversions: `%%` folds to a single `%`, and any
  # other percent sign is a conversion CPython cannot satisfy from a mapping
  # operand - judged with CPython's own wording.
  private def self.append_format_text(io : String::Builder, text : String) : Nil
    k = 0
    while k < text.size
      if text[k] != '%'
        io << text[k]
        k += 1
        next
      end
      if k + 1 < text.size && text[k + 1] == '%'
        io << '%'
        k += 2
        next
      end
      tail = text[(k + 1)..]
      if tail.match(/\A[-+ #0]*(?:\*|\d+)?(?:\.(?:\*|\d+))?([sdicuxXoeEfFgGr%])/)
        raise TemplateError.new("not enough arguments for format string", 0, kind: ErrorKind::Type)
      end
      stripped = tail.lstrip
      if stripped.starts_with?("(")
        closing = stripped.index(')')
        stripped = closing ? stripped[(closing + 1)..].lstrip : stripped
      end
      char = stripped[0]?
      raise TemplateError.new(char ? "unsupported format character '#{char}'" : "incomplete format", 0)
    end
  end

  # The one-character body of `%c`, rejecting non-int/single-char operands
  # and codepoints outside Python's Unicode range.
  private def self.percent_c_body(arg : AnyValue) : String
    case raw = arg.raw
    when Int64
      raise TemplateError.new("%c arg not in range(0x110000)", 0) unless 0 <= raw < 0x110000
      raw.unsafe_chr.to_s
    when Bool
      code = raw ? 1_i64 : 0_i64
      code.unsafe_chr.to_s
    when BigIntValue
      code = raw.value.to_i64?
      raise TemplateError.new("%c arg not in range(0x110000)", 0) unless code && 0 <= code < 0x110000
      code.unsafe_chr.to_s
    when String
      raise TemplateError.new("%c requires int or char", 0, kind: ErrorKind::Type) unless raw.chars.size == 1
      raw
    when Markup
      raise TemplateError.new("%c requires int or char", 0, kind: ErrorKind::Type) unless raw.value.chars.size == 1
      raw.value
    else
      raise TemplateError.new("%c requires int or char", 0, kind: ErrorKind::Type)
    end
  end

  # `%c` pads with spaces, honors left alignment and negative star width,
  # but ignores the zero flag and precision like CPython's PyUnicode_Format.
  private def self.write_percent_c(io : String::Builder, flags : String, width : Int64?, arg : AnyValue) : Nil
    body = percent_c_body(arg)
    w = width || 0_i64
    left = flags.includes?('-')
    if w < 0
      w = -w
      left = true
    end
    pad = w - 1
    if pad > 0
      padding = " " * pad.to_i
      io << (left ? body + padding : padding + body)
    else
      io << body
    end
  end

  # One %-conversion's rendered output, shared by py_format's positional
  # loop and py_format_named's mapping loop.
  private def self.write_format_conversion(io : String::Builder, conv : Char, flags : String, width : Int64?, prec : Int64?, arg : AnyValue, markup : Bool = false) : Nil
    cfmt = "%#{flags}#{width ? width.to_s : ""}#{prec ? ".#{prec}" : ""}#{conv}"
    case conv
    when 's'
      # Markup %-formatting escapes a plain argument before applying the
      # width/precision; a Markup argument already carries its own markup.
      body = if markup && !arg.raw.is_a?(Markup)
               escape_html(stringify(arg))
             else
               stringify(arg)
             end
      write_str_conversion(io, body, flags, width, prec)
    when 'r'
      body = if arg.raw.is_a?(String)
               py_repr_string(arg.raw.as(String))
             elsif arg.raw.is_a?(Markup)
               stringify_repr(arg)
             else
               stringify(arg)
             end
      body = escape_html(body) if markup
      write_str_conversion(io, body, flags, width, prec)
    when 'c'
      write_percent_c(io, flags, width, arg)
    when 'd', 'i', 'u'
      int_fmt = conv == 'u' ? cfmt.sub(/u\z/, "d") : cfmt
      if raw = arg.raw.as?(Int64)
        io << ::sprintf(int_fmt, raw)
      elsif raw = arg.raw.as?(BigIntValue)
        io << ::sprintf(int_fmt, BigInt.new(raw.value))
      elsif raw = arg.raw.as?(Float64)
        io << ::sprintf(int_fmt, raw.to_i64)
      elsif raw = arg.raw.as?(Bool)
        io << ::sprintf(int_fmt, raw ? 1_i64 : 0_i64)
      else
        raise TemplateError.new("%#{conv} format: a real number is required, not #{KrikriJinja.type_label(arg)}", 0, kind: ErrorKind::Type)
      end
    when 'x', 'X', 'o'
      if raw = arg.raw.as?(Int64)
        io << ::sprintf(cfmt, raw)
      elsif raw = arg.raw.as?(BigIntValue)
        io << ::sprintf(cfmt, BigInt.new(raw.value))
      elsif raw = arg.raw.as?(Bool)
        io << ::sprintf(cfmt, raw ? 1_i64 : 0_i64)
      else
        raise TemplateError.new("%#{conv} format: an integer is required, not #{KrikriJinja.type_label(arg)}", 0, kind: ErrorKind::Type)
      end
    when 'e', 'E', 'f', 'F', 'g', 'G'
      f = case raw = arg.raw
          when Float64 then raw
          when Int64   then raw.to_f64
          when BigIntValue
            raw.value.to_f64? || raise TemplateError.new("int too large to convert to float", 0)
          when Bool then raw ? 1.0 : 0.0
          else
            raise TemplateError.new("must be real number, not #{KrikriJinja.type_label(arg)}", 0, kind: ErrorKind::Type)
          end
      io << ::sprintf(cfmt, f)
    else
      io << stringify(arg)
    end
  end

  private def self.write_str_conversion(io : String::Builder, body : String, flags : String, width : Int64?, prec : Int64?) : Nil
    if prec && prec >= 0 && prec < body.size
      body = body[0, prec.to_i]
    end
    io << (width && body.size < width ? (flags.includes?('-') ? body.ljust(width) : body.rjust(width)) : body)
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

  def self.from_json_any(x : JSON::Any) : AnyValue
    raw = x.raw
    case raw
    when Nil  then AnyValue.new(nil)
    when Bool then AnyValue.new(raw)
    when String
      # A BIGINT_SENTINEL_PREFIX-marked string is the host's wire form of
      # an integer too wide for Int64 (see the constant's comment) -
      # templates, tests and comparisons must see a real int, not text.
      if raw.starts_with?(BIGINT_SENTINEL_PREFIX) &&
         (digits = raw[BIGINT_SENTINEL_PREFIX.size..]) &&
         digits.matches?(BIGINT_DECIMAL_REGEX)
        AnyValue.new(BigIntValue.new(digits))
      else
        AnyValue.new(raw)
      end
    when Int64, Float64 then AnyValue.new(raw)
    when Array          then AnyValue.new(raw.map { |e| from_json_any(e) })
    when Hash
      h = {} of String => AnyValue
      raw.each { |k, e| h[k] = from_json_any(e) }
      AnyValue.new(h)
    else
      raise TemplateError.new("JSON value of type '#{KrikriJinja.crystal_type_label(raw)}' is unsupported", 0, kind: ErrorKind::Conversion)
    end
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
    source = default_engine
    copy = Engine.new(loader, {} of String => AnyV, options, false, undefined, host_context)
    copy.inherit_features_from(source)
    copy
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

  # Like `derive_engine`, but picks StrictUndefined per `strict` and is used
  # by the module-level expression APIs. A loader-based call still derives
  # from the default engine, so registrations stay visible either way.
  private def self.default_expression_engine(strict : Bool, loader : Loader?, host_context : HostContext?) : Engine
    engine = if loader
               derive_engine(loader, undefined: strict ? StrictUndefined.new : Undefined.new)
             else
               default_engine.with_undefined(strict ? StrictUndefined.new : Undefined.new)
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
      .evaluate_expression(source, variables.transform_values { |item| from_json_any(item) })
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
      source, variables.transform_values { |item| from_json_any(item) }
    )
  end

  # Renders `source` with the default engine, or with an engine derived from
  # it (via `derive_engine`) when `loader` is given, so anything registered on
  # the default engine stays visible in both paths.
  def self.render(source : String, variables : Hash(String, V) = {} of String => String,
                  loader : Loader? = nil, host_context : HostContext? = nil) : String forall V
    engine = loader ? derive_engine(loader) : default_engine
    if host_context
      engine = engine.with_host_context(host_context)
    end
    engine.render_string(source, context(variables))
  end

  def self.render(source : String, variables : Hash(String, AnyValue),
                  loader : Loader? = nil, host_context : HostContext? = nil) : String
    engine = loader ? derive_engine(loader) : default_engine
    if host_context
      engine = engine.with_host_context(host_context)
    end
    engine.render_string(source, variables)
  end
end
