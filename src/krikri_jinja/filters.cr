require "uri"
require "big"
require "json"

module KrikriJinja
  # Built-in filters. Each filter receives (value, args, kwargs, ctx) where
  # all values are boxed AnyValue, and returns AnyValue. Signatures follow
  # the Jinja2 Template Designer Documentation's filter list.
  alias FilterFn = Proc(AnyValue, Array(AnyValue), Hash(String, AnyValue), Context, AnyValue)
  alias JsonFilterFn = Proc(JSON::Any, Array(JSON::Any), Hash(String, JSON::Any), JSON::Any)

  BUILTIN_FILTERS = {} of String => FilterFn

  private def self.register_filter(name : String, &block : FilterFn)
    BUILTIN_FILTERS[name] = block
  end

  # Option binding for the built-in filter bodies: the value of one named
  # option, taken from the positional slot ArgValidation::FILTER_SIGS gives
  # it (its index in the signature's pos_names) or from its keyword, so the
  # bodies never restate the slot mapping as a hand-written args[i].
  #
  # The slot mapping is derived once from FILTER_SIGS into
  # FILTER_OPTION_POSITIONS (krikri #114), so a multi-option filter no
  # longer rescans pos_names per option per invocation. bind_pair is the
  # canonical extraction; bind only layers *keyword_first* on top of it.
  # *keyword_first* keeps the reading order of the few bodies that consulted
  # the keyword before the positional slot; both orders answer the same on
  # every call that binds cleanly, since ArgValidation rejects a value given
  # both ways before any body runs.
  FILTER_OPTION_POSITIONS = begin
    table = {} of String => Hash(String, Int32)
    ArgValidation::FILTER_SIGS.each do |name, sig|
      positions = {} of String => Int32
      sig.pos_names.each_with_index { |pname, index| positions[pname] ||= index }
      table[name] = positions
    end
    table
  end

  # The positional-slot and keyword values for one option as a pair. Bodies
  # whose `||` chain treats a falsy raw as absent need the pair to keep that
  # chain's asymmetry: join renders a `false` separator keyword as "False"
  # but a `false` positional as absent, and trim type-checks only the
  # positional slot. Every other site uses bind.
  private def self.bind_pair(name : String, option : String, args : Array(AnyValue), kwargs : Hash(String, AnyValue)) : Tuple(AnyValue?, AnyValue?)
    positions = FILTER_OPTION_POSITIONS[name]?
    index = positions ? positions[option]? : nil
    {index ? args[index]? : nil, kwargs[option]?}
  end

  private def self.bind(name : String, option : String, args : Array(AnyValue), kwargs : Hash(String, AnyValue), keyword_first : Bool = false) : AnyValue?
    positional, keyword = bind_pair(name, option, args, kwargs)
    keyword_first ? keyword || positional : positional || keyword
  end

  register_filter("upper") do |v, _a, _k, _c|
    markup_wrap(v.raw.is_a?(Markup), stringify(v).upcase)
  end
  register_filter("lower") do |v, _a, _k, _c|
    markup_wrap(v.raw.is_a?(Markup), stringify(v).downcase)
  end
  register_filter("capitalize") do |v, _a, _k, _c|
    s = stringify(v)
    result = s.empty? ? s : s[0].upcase + s[1..].downcase
    markup_wrap(v.raw.is_a?(Markup), result)
  end
  register_filter("title") do |v, _a, _k, _c|
    s = stringify(v).split(/([-\s({\[<]+)/).map do |part|
      part.empty? ? part : part[0].upcase + part[1..].downcase
    end
    AnyValue.new(s.join)
  end
  register_filter("trim") do |v, args, kwargs, _c|
    chars_pos, chars_kw = bind_pair("trim", "chars", args, kwargs)
    if (c0 = chars_pos) && !c0.raw.is_a?(String) && !c0.raw.nil?
      raise TemplateError.new("strip arg must be None or str", 0, kind: ErrorKind::Type)
    end
    chars = (chars_pos || chars_kw).try(&.raw.as?(String)) || " \t\r\n"
    r = stringify(v).strip(chars)
    markup_wrap(v.raw.is_a?(Markup), r)
  end
  register_filter("length") { |v, _a, _k, _c| AnyValue.new(length_of(v)) }
  register_filter("count") { |v, _a, _k, _c| AnyValue.new(length_of(v)) }
  register_filter("string") do |v, _a, _k, _c|
    v.raw.is_a?(Markup) ? v : AnyValue.new(stringify(v))
  end
  escape_fn = ->(v : AnyValue, _a : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) {
    case v.raw
    when Markup then v
    else             AnyValue.new(Markup.new(escape_html(stringify(v))))
    end
  }
  register_filter("escape", &escape_fn)
  register_filter("e", &escape_fn)
  register_filter("forceescape") { |v, _a, _k, _c| AnyValue.new(Markup.new(escape_html(stringify(v)))) }
  register_filter("safe") do |v, _a, _k, _c|
    case v.raw
    when Markup then v
    else             AnyValue.new(Markup.new(stringify(v)))
    end
  end
  register_filter("int") do |v, args, kwargs, _c|
    raise KrikriJinja.undefined_error(v.raw.as(Undefined)) if v.raw.is_a?(Undefined)
    raw = v.raw
    if raw.is_a?(BigIntValue)
      v
    elsif raw.is_a?(String) && big_int_string?(raw)
      AnyValue.new(BigIntValue.parse(raw))
    else
      # Python's do_int(value, default=0, base=10) returns the default
      # VERBATIM, whatever its type: `'x' | int(default='nope')` is the
      # string, not 0.
      default = bind("int", "default", args, kwargs, keyword_first: true) || AnyValue.new(0i64)
      base = (bind("int", "base", args, kwargs, keyword_first: true) || AnyValue.new(10i64)).raw.as?(Int64) || 10i64
      parsed = to_int(raw, base)
      parsed ? AnyValue.new(parsed) : default
    end
  end
  register_filter("float") do |v, args, kwargs, _c|
    raise KrikriJinja.undefined_error(v.raw.as(Undefined)) if v.raw.is_a?(Undefined)
    # A wide integer (BigIntValue) can exceed Float64's range outright -
    # Python's float(int) raises OverflowError("int too large to convert
    # to float") there, and OverflowError is NOT one of the exceptions
    # Jinja2's do_float traps into the default (only TypeError/
    # ValueError are), so the failure propagates even when a default
    # argument was given.
    if (big = v.raw.as?(BigIntValue)) && big.value.to_f64?.nil?
      raise TemplateError.new("int too large to convert to float", 0)
    end
    default = bind("float", "default", args, kwargs, keyword_first: true) || AnyValue.new(0.0)
    if parsed = to_float(v.raw)
      AnyValue.new(parsed)
    else
      default
    end
  end
  register_filter("list") { |v, _a, _k, _c| AnyValue.new(to_iterable(v)) }
  register_filter("join") do |v, args, kwargs, c|
    d_pos, d_kw = bind_pair("join", "d", args, kwargs)
    sep = (d_pos.try(&.raw) || d_kw.try(&.raw)).try { |r| stringify(AnyValue.new(r)) } || ""
    attr = bind("join", "attribute", args, kwargs).try(&.raw.as?(String))
    parts = to_iterable(v).map do |item|
      item = c.adopt(item_attr_or_missing(item, attr, c.undefined)) if attr && !item.raw.nil?
      stringify(item)
    end
    AnyValue.new(parts.join(sep))
  end

  # Boolean filter options follow Python truthiness, like Jinja2's built-ins:
  # `unique(case_sensitive=1)`, `indent(2, first=1)` and
  # `filesizeformat(binary="x")` all take the truthy branch. Options whose
  # Jinja default is enabled (xmlattr's autospace, wordwrap's flags) pass
  # `default: true`.
  private def self.bool_option(value : AnyValue?, default : Bool = false) : Bool
    value ? truthy?(value) : default
  end

  # `indent` and `tojson` both turn a width argument into the string they
  # indent with (issue #63): int/BigInt widths become that many spaces
  # (non-positive collapses to ""), True becomes one space. `invalid`
  # builds the type error each filter raises for a width it can't use.
  private def self.indent_unit(value : AnyValue, &invalid : AnyValue -> TemplateError) : String
    case raw = value.raw
    when Int64          then raw <= 0 ? "" : " " * raw.to_i32
    when Bool           then raw ? " " : ""
    when BigIntValue    then (raw.negative? || raw.zero?) ? "" : " " * 64
    when String, Markup then stringify(value)
    else                     raise invalid.call(value)
    end
  end

  # The `attribute=` argument of the filters that read one attribute of each
  # item (min/max/sort/sum/unique/groupby/map): strings pass through, anything
  # else is stringified, since the item lookups key off the string form and
  # Jinja's getitem accepts any key.
  private def self.attribute_name(arg : AnyValue?) : String?
    arg.try { |a| a.raw.as?(String) || stringify(a) }
  end

  register_filter("default") do |v, args, kwargs, _c|
    boolean_default = bool_option(bind("default", "boolean", args, kwargs, keyword_first: true))
    if !v.raw.is_a?(Undefined) && !(boolean_default && !truthy?(v))
      v
    else
      bind("default", "default_value", args, kwargs) || AnyValue.new("")
    end
  end
  register_filter("d") { |v, args, kwargs, c| c.filter("default").not_nil!.call(v, args, kwargs, c) }

  # An aggregate over an empty sequence yields an undefined carrying the
  # reason Jinja itself attaches ("No aggregated item, sequence was
  # empty." / "No first|last item, sequence was empty."), not a bare one:
  # under Ansible's strict undefined that hint is the text the task failure
  # names, while a non-strict engine still renders "" and `| default` still
  # catches it (verified empirically vs Jinja2 3.1.6 + ansible-core 2.21.6).
  private def self.empty_sequence_undefined(c : Context, hint : String) : AnyValue
    AnyValue.new(Undefined.build(c.undefined, hint: hint))
  end

  private def self.missing_item_attr(item : AnyValue, name : String, base : Undefined) : AnyValue
    AnyValue.new(Undefined.build(base,
      hint: KrikriJinja.attribute_miss_hint(item, name),
      object_type: KrikriJinja.type_label(item), attribute: name))
  end

  # The one attribute lookup of an item for the filters that read
  # `attribute=` (krikri #99): the value when present, else the strict
  # undefined carrying the attribute-miss hint.
  private def self.item_attr_or_missing(item : AnyValue, attr : String, undefined : Undefined) : AnyValue
    item_attr(item, attr) || missing_item_attr(item, attr, undefined)
  end

  register_filter("first") do |v, _a, _k, c|
    if raw = v.raw.as?(RangeValue)
      next raw.first_value.try { |n| AnyValue.new(n) } ||
        empty_sequence_undefined(c, "No first item, sequence was empty.")
    end
    if str = v.raw.as?(String)
      next str.empty? ? empty_sequence_undefined(c, "No first item, sequence was empty.") : AnyValue.new(str[0].to_s)
    end
    if hash = v.raw.as?(Hash)
      if key = hash.each_key.first?
        next KrikriJinja.decode_key(key)
      end
      next empty_sequence_undefined(c, "No first item, sequence was empty.")
    end
    if bytes = v.raw.as?(BytesValue)
      b = bytes.bytes
      next b.empty? ? empty_sequence_undefined(c, "No first item, sequence was empty.") : AnyValue.new(b[0].to_i64)
    end
    to_iterable(v).first? || empty_sequence_undefined(c, "No first item, sequence was empty.")
  end
  register_filter("last") do |v, _a, _k, c|
    raise TemplateError.new("'generator' object is not reversible", 0) if v.raw.is_a?(GeneratorValue)
    if raw = v.raw.as?(Markup)
      next AnyValue.new(Markup.new(raw.value[-1].to_s)) unless raw.value.empty?
      next empty_sequence_undefined(c, "No last item, sequence was empty.")
    end
    raw = v.raw
    if str = raw.as?(String)
      next str.empty? ? empty_sequence_undefined(c, "No last item, sequence was empty.") : AnyValue.new(str[-1].to_s)
    end
    if range = raw.as?(RangeValue)
      next range.last_value.try { |n| AnyValue.new(n) } ||
        empty_sequence_undefined(c, "No last item, sequence was empty.")
    end
    if hash = raw.as?(Hash)
      key : String? = nil
      hash.each_key { |k| key = k }
      if key
        next KrikriJinja.decode_key(key)
      end
      next empty_sequence_undefined(c, "No last item, sequence was empty.")
    end
    if bytes = raw.as?(BytesValue)
      b = bytes.bytes
      next b.empty? ? empty_sequence_undefined(c, "No last item, sequence was empty.") : AnyValue.new(b[-1].to_i64)
    end
    unless raw.is_a?(Array) || raw.is_a?(String) || raw.is_a?(Markup) || raw.is_a?(Hash) ||
           raw.is_a?(TupleValue) || raw.is_a?(BytesValue) || raw.is_a?(RangeValue) || raw.is_a?(Undefined)
      label = KrikriJinja.type_label(v)
      raise TemplateError.new("'#{label}' object is not reversible", 0,
        kind: ErrorKind::Type, operand_types: [label])
    end
    to_iterable(v).last? || empty_sequence_undefined(c, "No last item, sequence was empty.")
  end
  register_filter("reverse") do |v, _a, _k, _c|
    case raw = v.raw
    when String then AnyValue.new(raw.reverse)
    when Markup then AnyValue.new(Markup.new(raw.value.reverse))
    when Undefined
      raise KrikriJinja.undefined_error(raw) if raw.strict?
      AnyValue.new(GeneratorValue.new([] of AnyValue))
    else
      unless raw.is_a?(Array) || raw.is_a?(TupleValue) || raw.is_a?(Hash) || raw.is_a?(GeneratorValue) || raw.is_a?(RangeValue)
        raise TemplateError.new("argument must be iterable", 0)
      end
      AnyValue.new(GeneratorValue.new(to_iterable(v).reverse))
    end
  end

  private def self.unique_hash_key(value : AnyValue) : AnyValue?
    raw = value.raw
    return if raw.is_a?(Float64) && (raw.as(Float64).nan? || raw.as(Float64).infinite?)
    case raw
    when String, Int64, BigIntValue, Float64, Bool, Nil, Undefined
      value
    when Markup
      AnyValue.new(raw.as(Markup).value)
    when TupleValue
      raw.items.all? { |i| !unique_hash_key(i).nil? } ? value : nil
    when BytesValue
      value
    else
      nil
    end
  end

  register_filter("unique") do |v, args, kwargs, c|
    case_sensitive = bool_option(bind("unique", "case_sensitive", args, kwargs))
    attr = attribute_name(bind("unique", "attribute", args, kwargs, keyword_first: true))
    result = [] of AnyValue
    seen = {} of String => AnyValue
    others = [] of AnyValue
    src = to_iterable(v)
    src.each do |item|
      key = attr ? item_attr_or_missing(item, attr, c.undefined) : item
      key = AnyValue.new(stringify(key).downcase) if !case_sensitive && key.raw.is_a?(String)
      if scalar = unique_hash_key(key)
        encoded = KrikriJinja.dict_key(scalar)
        alternate = KrikriJinja.dict_key_alt(scalar)
        duplicate = seen.has_key?(encoded) || (alternate ? seen.has_key?(alternate) : false)
        unless duplicate
          seen[encoded] = scalar
          seen[alternate] = scalar if alternate
          result << item
        end
      else
        case key.raw
        when Array, Hash, TupleValue
          raise TemplateError.new("unhashable type: '#{KrikriJinja.type_label(key)}'", 0, kind: ErrorKind::Type)
        end
        # Methods, macros, nan: hashable in Python, compared one by one here.
        next if others.any? { |other| KrikriJinja.values_equal(other, key) }
        others << key
        result << item
      end
    end
    AnyValue.new(GeneratorValue.new(result))
  end

  private def self.extreme_filter(v : AnyValue, args : Array(AnyValue), kwargs : Hash(String, AnyValue),
                                  c : Context, choose_max : Bool) : AnyValue
    name = choose_max ? "max" : "min"
    attr = attribute_name(bind(name, "attribute", args, kwargs, keyword_first: true))
    case_sensitive = bool_option(bind(name, "case_sensitive", args, kwargs))
    extreme(to_iterable(v), attr, case_sensitive, choose_max, c.undefined) ||
      empty_sequence_undefined(c, "No aggregated item, sequence was empty.")
  end

  register_filter("min") { |v, args, kwargs, c| extreme_filter(v, args, kwargs, c, false) }
  register_filter("max") { |v, args, kwargs, c| extreme_filter(v, args, kwargs, c, true) }

  private def self.extreme(items : Array(AnyValue), attr : String?, case_sensitive : Bool, choose_max : Bool,
                           undefined : Undefined = Undefined.new) : AnyValue?
    return if items.empty?
    best = items[0]
    best_key = sort_key(attr ? item_attr_or_missing(best, attr.not_nil!, undefined) : best, case_sensitive)
    items.each_with_index do |item, index|
      next if index == 0
      key = sort_key(attr ? item_attr_or_missing(item, attr.not_nil!, undefined) : item, case_sensitive)
      comparison = compare_values(key, best_key, choose_max ? ">" : "<")
      if (choose_max && comparison > 0) || (!choose_max && comparison < 0)
        best = item
        best_key = key
      end
    end
    AnyValue.wrap(best)
  end

  # Sort key applying case-insensitive lowering for strings (jinja's filters
  # default to case_sensitive=False).
  private def self.sort_key(v : AnyValue, case_sensitive : Bool) : AnyValue
    if !case_sensitive && v.raw.is_a?(String)
      AnyValue.new(v.raw.as(String).downcase)
    else
      v
    end
  end

  register_filter("sort") do |v, args, kwargs, c|
    reverse = bool_option(bind("sort", "reverse", args, kwargs))
    case_sensitive = bool_option(bind("sort", "case_sensitive", args, kwargs))
    attr = attribute_name(bind("sort", "attribute", args, kwargs))
    items = to_iterable(v)
    keys = items.map { |item| sort_key(attr ? item_attr_or_missing(item, attr, c.undefined) : item, case_sensitive) }
    if keys.any? { |k| k.raw.is_a?(Undefined) }
      if keys.any? { |k| !k.raw.is_a?(Undefined) }
        und = keys.find! { |k| k.raw.is_a?(Undefined) }.raw.as(Undefined)
        raise KrikriJinja.undefined_error(und)
      end
      next AnyValue.new(items)
    end
    # Neighbours first, in Python's order, so that mixed types are reported
    # with their operands the way Python reports them.
    ordered = reverse ? keys.reverse : keys
    ordered.each_cons_pair { |left, right| compare_values(right, left) }
    paired = items.zip(keys)
    sorted = stable_sort(paired, reverse: reverse) { |a, b| compare_values(a[1], b[1]) }
    AnyValue.new(sorted.map(&.[0]))
  end

  register_filter("sum") do |v, args, kwargs, c|
    attr = attribute_name(bind("sum", "attribute", args, kwargs))
    items = to_iterable(v)
    if attr
      items = items.map { |i| item_attr_or_missing(i, attr.not_nil!, c.undefined) }
    end
    start = (bind("sum", "start", args, kwargs, keyword_first: true) || AnyValue.new(0i64)).raw
    if start.is_a?(String) || start.is_a?(Markup)
      raise TemplateError.new("sum() can't sum strings [use ''.join(seq) instead]", 0, kind: ErrorKind::Type)
    end
    AnyValue.new(items.reduce(start) do |acc, item|
      if (missing = item.raw).is_a?(Undefined)
        raise KrikriJinja.undefined_error(missing)
      end
      numeric_add(acc, item.raw)
    end)
  end
  register_filter("abs") do |v, _a, _k, _c|
    case raw = v.raw
    when Int64       then AnyValue.new(raw.abs)
    when BigIntValue then AnyValue.new(raw.absolute)
    when Float64     then AnyValue.new(raw.abs)
    when true        then AnyValue.new(1i64)
    when false       then AnyValue.new(0i64)
    else
      label = KrikriJinja.type_label(v)
      raise TemplateError.new("bad operand type for abs(): '#{label}'", 0,
        kind: ErrorKind::Type, operand_types: [label])
    end
  end
  register_filter("round") do |v, args, kwargs, _c|
    p_raw = bind("round", "precision", args, kwargs).try(&.raw)
    precision = if p_raw.nil?
                  0i64
                elsif n = KrikriJinja.as_int(p_raw)
                  n
                elsif big = p_raw.as?(BigIntValue)
                  big.negative? ? -20i64 : 20i64
                elsif s = p_raw.as?(String)
                  big_int_string?(s) ? (s.starts_with?('-') ? -20i64 : 20i64) : raise(KrikriJinja.index_error(AnyValue.new(p_raw.as(AnyV))))
                else
                  raise KrikriJinja.index_error(AnyValue.new(p_raw.as(AnyV)))
                end
    method_arg = bind("round", "method", args, kwargs)
    method = method_arg ? stringify(method_arg) : "common"
    unless {"common", "ceil", "floor"}.includes?(method)
      raise TemplateError.new("method must be common, ceil or floor", 0)
    end
    if method == "common"
      if iv = v.raw.as?(Int64) || v.raw.as?(BigIntValue)
        if precision >= 0
          AnyValue.new(iv)
        elsif iv.is_a?(Int64)
          factor = 10.0 ** (-precision)
          AnyValue.new((sprintf("%.0f", iv / factor).to_f64 * factor).to_i64)
        else
          AnyValue.new(iv)
        end
      elsif v.raw.is_a?(Bool)
        AnyValue.new(v.raw.as(Bool) ? 1i64 : 0i64)
      else
        x = v.raw.as?(Float64) || raise TemplateError.new("type #{KrikriJinja.type_label(v)} doesn't define __round__ method", 0, kind: ErrorKind::Type)
        result = if precision >= 0
                   sprintf("%.*f", precision, x).to_f64
                 else
                   factor = 10.0 ** (-precision)
                   (sprintf("%.0f", x / factor).to_f64 * factor)
                 end
        AnyValue.new(result)
      end
    else
      x = KrikriJinja.numeric_f64(v.raw) || raise TemplateError.new("round expects a number", 0)
      factor = 10.0 ** precision
      scaled = x * factor
      result = (method == "ceil" ? scaled.ceil : scaled.floor) / factor
      AnyValue.new(result)
    end
  end
  register_filter("replace") do |v, args, kwargs, _c|
    s = stringify(v)
    old_arg = bind("replace", "old", args, kwargs)
    raise TemplateError.new("do_replace() missing 1 required positional argument: 'old'", 0, kind: ErrorKind::Type) unless old_arg
    new_arg = bind("replace", "new", args, kwargs)
    raise TemplateError.new("do_replace() missing 1 required positional argument: 'new'", 0, kind: ErrorKind::Type) unless new_arg
    old = stringify(old_arg)
    new = stringify(new_arg)
    count = Int64::MAX
    if count_arg = bind("replace", "count", args, kwargs)
      raw_count = count_arg.raw
      if raw_count.nil?
        count = Int64::MAX
      elsif n = KrikriJinja.as_int(raw_count)
        count = n < 0 ? Int64::MAX : n
      elsif big = raw_count.as?(BigIntValue)
        count = big.negative? ? Int64::MAX : (big.value.to_i64? || Int64::MAX)
      else
        raise KrikriJinja.index_error(count_arg)
      end
    end
    AnyValue.new(replace_limited(s, old, new, count))
  end

  # The six size formulas shared by truncate's length checks and the
  # length/count filters (krikri #123). Bytes/BigInt/Undefined handling
  # stays a deliberate per-caller difference, so only the common types
  # live here; callers keep their own miss messages.
  private def self.sized_len(raw : AnyV) : Int64?
    case raw
    when String     then raw.size.to_i64
    when Markup     then raw.value.size.to_i64
    when Array      then raw.size.to_i64
    when Hash       then raw.size.to_i64
    when TupleValue then raw.items.size.to_i64
    when RangeValue then raw.length
    else                 nil
    end
  end

  # len() shared by truncate's two length checks - the `end` operand and the
  # value itself (issue #63).
  private def self.truncate_len(value : AnyValue) : Int64
    if (n = sized_len(value.raw))
      n
    else
      label = KrikriJinja.type_label(value)
      raise TemplateError.new("object of type '#{label}' has no len()", 0, kind: ErrorKind::Type)
    end
  end

  register_filter("truncate") do |v, args, kwargs, _c|
    length_arg = bind("truncate", "length", args, kwargs)
    length_raw = length_arg ? length_arg.raw : 255i64
    end_raw = bind("truncate", "end", args, kwargs).try(&.raw)
    end_str = end_raw.as?(String) || "..."
    end_len = end_raw.nil? ? 3i64 : truncate_len(AnyValue.new(end_raw))
    leeway = (bind("truncate", "leeway", args, kwargs).try(&.raw.as?(Int64)) || 5i64)
    case length_raw
    when Int64
      raise TemplateError.new("expected length >= #{end_len}, got #{length_raw}", 0) if length_raw < end_len
    when Float64
      raise TemplateError.new("expected length >= #{end_len}, got #{format_float(length_raw)}", 0) if length_raw < end_len
    else
      label = KrikriJinja.type_label(AnyValue.new(length_raw))
      raise TemplateError.new("'>=' not supported between instances of '#{label}' and 'int'", 0,
        kind: ErrorKind::Type, operand_types: [label, "int"])
    end
    if (raw = v.raw).is_a?(Undefined)
      raise KrikriJinja.undefined_error(raw) if raw.strict?
      next AnyValue.new("")
    end
    body = case r = v.raw
           when String then r
           when Markup then r.value
           else             nil
           end
    vlen = truncate_len(v)
    s = body || stringify(v)
    killwords = bool_option(bind("truncate", "killwords", args, kwargs))
    result = if vlen <= length_raw.as(Int64 | Float64).to_i64 + leeway
               v.raw.is_a?(Markup) || body.nil? ? v.raw : s
             else
               li = length_raw.as?(Int64) || raise TemplateError.new("slice indices must be integers", 0)
               cut = s[0, (li - end_str.size).clamp(0, s.size)]
               if killwords
                 cut + end_str
               else
                 idx = cut.rindex(' ')
                 (idx ? cut[0, idx] : cut) + end_str
               end
             end
    AnyValue.new(result)
  end
  register_filter("wordcount") do |v, _a, _k, _c|
    count = 0
    stringify(v).scan(/[\p{L}\p{N}_]+/) { count += 1 }
    AnyValue.new(count.to_i64)
  end
  register_filter("indent") do |v, args, kwargs, _c|
    case raw = v.raw
    when String, Markup
    when Undefined  then raise KrikriJinja.undefined_error(raw)
    when Array      then raise TemplateError.new("'list' object has no attribute 'splitlines'", 0)
    when TupleValue then raise TemplateError.new("can only concatenate tuple (not \"str\") to tuple", 0, kind: ErrorKind::Type)
    else
      label = KrikriJinja.type_label(v)
      raise TemplateError.new("unsupported operand type(s) for +=: '#{label}' and 'str'", 0,
        kind: ErrorKind::Type, operand_types: [label, "str"])
    end
    markup = v.raw.is_a?(Markup)
    width_arg = bind("indent", "width", args, kwargs)
    unit = if w = width_arg
             indent_unit(w) { |bad| TemplateError.new("can't multiply sequence by non-int of type '#{KrikriJinja.type_label(bad)}'", 0, kind: ErrorKind::Type) }
           else
             "    "
           end
    first = bool_option(bind("indent", "first", args, kwargs) || kwargs["indentfirst"]?)
    blank = bool_option(bind("indent", "blank", args, kwargs))
    if unit.empty?
      next (markup ? v : AnyValue.new(stringify(v)))
    end
    lines = stringify(v).split('\n')
    lines_out = [first ? unit + lines[0] : lines[0]]
    lines_out.concat(lines[1..].map { |l| (!blank && l.empty?) ? l : (unit + l) })
    indented = lines_out.join('\n')
    markup_wrap(markup, indented)
  end
  # Tags and whitespace runs collapse in one pass and entities decode in a
  # second: the strip between them is semantic - `&lt;` only becomes `<`
  # after tags are gone, whitespace collapses before entities decode, and a
  # space decoded from `&nbsp;` must survive the strip (krikri #100).
  register_filter("striptags") do |v, _a, _k, _c|
    s = stringify(v).gsub(/<[^>]*>|\s+/) { $~[0][0]? == '<' ? "" : " " }.strip
    s = s.gsub(/&#(\d+);|&#x([0-9a-fA-F]+);|&lt;|&gt;|&quot;|&#39;|&nbsp;|&amp;/) do
      if (d = $~[1]?)
        d.to_i.chr.to_s
      elsif (h = $~[2]?)
        h.to_i(16).chr.to_s
      else
        case $~[0]
        when "&lt;"   then "<"
        when "&gt;"   then ">"
        when "&quot;" then "\""
        when "&#39;"  then "'"
        when "&nbsp;" then " "
        else               "&"
        end
      end
    end
    AnyValue.new(s)
  end

  # urlencode's per-item pair rendering, shared by the sequence-shaped
  # branches (krikri #99).
  private def self.urlencode_items(items : Array(AnyValue)) : String
    items.map do |item|
      pair = urlencode_pair!(item)
      "#{KrikriJinja.quote_plus(KrikriJinja.stringify(pair[0]))}=#{KrikriJinja.quote_plus(KrikriJinja.stringify(pair[1]))}"
    end.join("&")
  end

  register_filter("urlencode") do |v, _a, _k, _c|
    case raw = v.raw
    when String then AnyValue.new(KrikriJinja.percent_encode(raw, "/"))
    when Markup then AnyValue.new(KrikriJinja.percent_encode(raw.value, "/"))
    when Hash
      AnyValue.new(raw.map do |k, x|
        key = KrikriJinja.decode_key(k)
        "#{KrikriJinja.quote_plus(KrikriJinja.stringify(key))}=#{KrikriJinja.quote_plus(KrikriJinja.stringify(x))}"
      end.join("&"))
    when Array
      AnyValue.new(urlencode_items(raw))
    when RangeValue, GeneratorValue
      items = raw.is_a?(RangeValue) ? raw.to_a : raw.as(GeneratorValue).materialize
      AnyValue.new(urlencode_items(items))
    when TupleValue
      AnyValue.new(urlencode_items(raw.items))
    else AnyValue.new(KrikriJinja.percent_encode(stringify(v)))
    end
  end
  register_filter("items") do |v, _a, _k, _c|
    case raw = v.raw
    when Hash
      AnyValue.new(GeneratorValue.new(KrikriJinja.decoded_pair_values(raw)))
    when Undefined
      raise TemplateError.new(KrikriJinja.undefined_message(raw), 0, kind: ErrorKind::Undefined) if raw.strict?
      AnyValue.new(GeneratorValue.new([] of AnyValue))
    else
      AnyValue.new(GeneratorValue.new([] of AnyValue, "Can only get item pairs from a mapping."))
    end
  end

  # The control kwargs are not the inner test's/filter's; the stripped copy
  # is only needed when one of them is actually present (krikri #100).
  private def self.map_inner_kwargs(kwargs : Hash(String, AnyValue)) : Hash(String, AnyValue)
    kwargs.each_key do |k|
      if k == "attribute" || k == "default" || k == "test" || k == "filter"
        return kwargs.reject("attribute", "default", "test", "filter")
      end
    end
    kwargs
  end

  register_filter("map") do |v, args, kwargs, c|
    attr_s = attribute_name(kwargs["attribute"]?)
    result = if attr_s
               default = kwargs["default"]? || AnyValue.new(nil)
               has_default = !default.raw.nil? && !default.raw.is_a?(Undefined)
               soft_iterable(v).map do |item|
                 found = item_attr(item, attr_s)
                 if found.nil? || found.raw.is_a?(Undefined)
                   has_default ? default : missing_item_attr(item, attr_s, c.undefined)
                 else
                   c.adopt(found)
                 end
               end
             elsif tname = kwargs["test"]?.try(&.raw.as?(String))
               t = c.test(tname)
               raise KrikriJinja.unknown_name_runtime_error("test", tname) unless t
               # map's own control kwargs are not the inner test's; strip them so
               # the test binds against its real arguments (mirrors the filter
               # branch) and ArgValidation is the single source for its errors.
               inner_kwargs = map_inner_kwargs(kwargs)
               ArgValidation.validate_test(tname, args, inner_kwargs)
               soft_iterable(v).select { |item| t.call(item, args, inner_kwargs, c) }
             else
               fname = args[0]?.try(&.raw.as?(String))
               raise TemplateError.new("map requires a filter argument", 0) unless fname
               f = c.filter(fname)
               raise KrikriJinja.unknown_name_runtime_error("filter", fname) unless f
               inner_kwargs = map_inner_kwargs(kwargs)
               positional_args = args.size > 1 ? args[1..] : [] of AnyValue
               # bind the inner filter's arguments with the same CPython-style
               # rules as a direct filter call, so map('batch') surfaces
               # do_batch()'s missing-argument TypeError instead of a soft
               # message from the filter body
               ArgValidation.validate_filter(fname, positional_args, inner_kwargs)
               soft_iterable(v).map { |item| f.call(item, positional_args, inner_kwargs, c) }
             end
    AnyValue.new(GeneratorValue.new(result))
  end
  register_filter("select") do |v, args, kwargs, c|
    AnyValue.new(GeneratorValue.new(test_select(v, args, kwargs, c, keep: true)))
  end
  register_filter("reject") do |v, args, kwargs, c|
    AnyValue.new(GeneratorValue.new(test_select(v, args, kwargs, c, keep: false)))
  end
  register_filter("selectattr") do |v, args, kwargs, c|
    AnyValue.new(GeneratorValue.new(attr_select(v, args, kwargs, c, keep: true)))
  end
  register_filter("rejectattr") do |v, args, kwargs, c|
    AnyValue.new(GeneratorValue.new(attr_select(v, args, kwargs, c, keep: false)))
  end
  register_filter("groupby") do |v, args, kwargs, c|
    attr = attribute_name(bind("groupby", "attribute", args, kwargs))
    case_sensitive = bool_option(bind("groupby", "case_sensitive", args, kwargs))
    # An explicit default=None stays bound (unlike map's, which drops it):
    # a missing attribute groups under None instead of the undefined hint.
    default_arg = bind("groupby", "default", args, kwargs)
    items = to_iterable(v)
    if attr.nil?
      next AnyValue.new([] of AnyValue) if items.empty?
      raise TemplateError.new("groupby requires an attribute", 0, kind: ErrorKind::Type)
    end
    key_for = ->(item : AnyValue) { item_attr(item, attr.not_nil!) || default_arg || missing_item_attr(item, attr.not_nil!, c.undefined) }
    # The key is resolved once per item (krikri #91); the comparator and the
    # grouping index both reuse the stored comparison key (krikri #117), so a
    # String key is lowered exactly once - by sort_key - instead of a second
    # time while grouping. The emitted group keeps the original key object,
    # not the lowered comparison key, so `is sameas` still observes the
    # grouper's identity.
    keyed = items.map do |item|
      key = key_for.call(item)
      {sort_key(key, case_sensitive), key, item}
    end
    sorted = stable_sort(keyed) { |a, b| compare_values(a[0], b[0]) }
    groups = [] of Tuple(AnyValue, String, Array(AnyValue))
    group_index = {} of String => Int32
    sorted.each do |skey, key, item|
      gkey = stringify(skey)
      if (gi = group_index[gkey]?)
        groups[gi][2] << item
      else
        group_index[gkey] = groups.size
        groups << {key, gkey, [item]}
      end
    end
    field_names = ["grouper", "list"]
    grouped = groups.map do |k, _ck, group_items|
      AnyValue.new(TupleValue.new([k, AnyValue.new(group_items)], field_names))
    end
    AnyValue.new(grouped)
  end

  # batch/slice's `fill_with` argument: the value when given and not None,
  # nil otherwise (krikri #99).
  private def self.fill_with_arg(name : String, args : Array(AnyValue), kwargs : Hash(String, AnyValue)) : AnyValue?
    arg = bind(name, "fill_with", args, kwargs)
    return if arg.nil?
    return if arg.raw.nil?
    arg
  end

  register_filter("batch") do |v, args, kwargs, _c|
    size_raw = bind("batch", "linecount", args, kwargs)
    size = size_raw.try(&.raw.as?(Int64)) || raise TemplateError.new("batch requires a size", 0, kind: ErrorKind::Type)
    fill_with = fill_with_arg("batch", args, kwargs)
    items = to_iterable(v)
    out_arr = [] of AnyValue
    items.each_slice(size) do |slice|
      if slice.size < size && fill_with
        slice = slice + Array(AnyValue).new(size - slice.size) { fill_with }
      end
      out_arr << AnyValue.new(slice)
    end
    fill_with ? AnyValue.new(out_arr) : AnyValue.new(GeneratorValue.new(out_arr))
  end
  register_filter("slice") do |v, args, kwargs, _c|
    # ArgValidation guarantees sync_do_slice()'s required 'slices' argument is
    # present on every call path (direct filter calls and map's inner dispatch)
    a0 = bind("slice", "slices", args, kwargs).not_nil!
    count = a0.raw.as?(Int64)
    # python defers count problems until the generator is consumed
    unless count
      begin
        count = length_of(a0)
      rescue
        fill_with = fill_with_arg("slice", args, kwargs)
        next fill_with ? AnyValue.new([] of AnyValue) : AnyValue.new(GeneratorValue.new([] of AnyValue, "slice: count must be an integer"))
      end
    end
    if count < 0
      # python yields nothing for a negative count (its piece range is empty)
      next AnyValue.new(GeneratorValue.new([] of AnyValue))
    end
    if count == 0
      # python raises ZeroDivisionError when the generator is first consumed;
      # the deferred error stays lazy past the filter-call boundary (krikri #32)
      next AnyValue.new(GeneratorValue.new([] of AnyValue, "integer division or modulo by zero"))
    end
    fill_with = fill_with_arg("slice", args, kwargs)
    begin
      items = to_iterable(v)
    rescue
      next AnyValue.new(GeneratorValue.new([] of AnyValue, "object of type '#{KrikriJinja.type_label(v)}' is not iterable"))
    end
    if count > 4_000_000 && count > items.size
      # python would lazily emit trillions of empty slices; fail on touch
      next AnyValue.new(GeneratorValue.new([] of AnyValue, "slice count too large"))
    end
    out_arr = [] of AnyValue
    base = items.size // count
    extra = items.size % count
    offset = 0
    first_len = base + (extra > 0 ? 1 : 0)
    count.times do |i|
      n = base + (i < extra ? 1 : 0)
      part = offset < items.size ? items[offset, Math.min(n, items.size - offset)] : [] of AnyValue
      if fill_with && part.size < first_len
        part = part + Array(AnyValue).new(first_len - part.size) { fill_with }
      end
      out_arr << AnyValue.new(part)
      offset += n
    end
    AnyValue.new(GeneratorValue.new(out_arr))
  end
  register_filter("attr") do |v, args, kwargs, c|
    name_arg = bind("attr", "name", args, kwargs)
    name = name_arg ? name_arg.raw.as?(String) : nil
    raise TemplateError.new("attr requires a name", 0, kind: ErrorKind::Type) unless name
    case raw = v.raw
    when Undefined
      raise KrikriJinja.undefined_error(raw)
    when Hash
      c.missing_attribute(v, name)
    else
      if (raw.is_a?(Array) || raw.is_a?(String)) && (name == "first" || name == "last")
        c.missing_attribute(v, name)
      else
        c.adopt(get_attr(v, name) || c.missing_attribute(v, name))
      end
    end
  end
  register_filter("tojson") do |v, args, kwargs, _c|
    indent_arg = bind("tojson", "indent", args, kwargs)
    AnyValue.new(Markup.new(to_json_value(v, indent_arg)))
  end
  register_filter("xmlattr") do |v, args, kwargs, c|
    raw = v.raw
    raise TemplateError.new("xmlattr expects a mapping", 0, kind: ErrorKind::Type) unless raw.is_a?(Hash)
    autospace = bool_option(bind("xmlattr", "autospace", args, kwargs), true)
    pieces = [] of String
    raw.each do |k, x|
      key_val = KrikriJinja.decode_key(k)
      key = key_val.raw.as?(String) || raise TemplateError.new("expected string or bytes-like object, got '#{KrikriJinja.type_label(key_val)}'", 0, kind: ErrorKind::Type)
      next if x.raw.nil? || x.raw.is_a?(Undefined)
      raise TemplateError.new("Invalid character in attribute name: '#{key}'", 0, kind: ErrorKind::Runtime) unless key.matches?(/\A[A-Za-z0-9_:-]+\z/)
      pieces << "#{key}=\"#{escape_html(stringify(x))}\""
    end
    rendered = pieces.empty? ? "" : (autospace ? " " : "") + pieces.join(" ")
    markup_wrap(c.autoescape, rendered)
  end
  register_filter("wordwrap") do |v, args, kwargs, _c|
    case raw = v.raw
    when Undefined
      raise TemplateError.new(KrikriJinja.undefined_message(raw), 0, kind: ErrorKind::Undefined)
    when String, Markup
    else
      raise TemplateError.new("'#{KrikriJinja.type_label(v)}' object has no attribute 'splitlines'", 0, kind: ErrorKind::Type)
    end
    width_arg = bind("wordwrap", "width", args, kwargs)
    width_invalid : AnyValue? = nil
    width = if w = width_arg
              KrikriJinja.as_int(w.raw) ||
                begin
                  width_invalid = w
                  79i64
                end
            else
              79i64
            end
    break_long = bool_option(bind("wordwrap", "break_long_words", args, kwargs), true)
    wrap_arg = bind("wordwrap", "wrapstring", args, kwargs)
    wrapstring = if wr = wrap_arg
                   if wr.raw.nil?
                     "\n"
                   else
                     wr.raw.as?(String) || raise TemplateError.new("expected string for wrapstring", 0, kind: ErrorKind::Type)
                   end
                 else
                   "\n"
                 end
    # break_on_hyphens is accepted (documented argument); hyphen splitting is
    # not implemented (known gap).
    raise TemplateError.new("invalid width #{width} (must be > 0)", 0, kind: ErrorKind::Runtime) unless width > 0
    break_on_hyphens = bool_option(bind("wordwrap", "break_on_hyphens", args, kwargs), true)
    result = stringify(v).split('\n').map do |line|
      chunks = wordwrap_chunks(line, break_on_hyphens)
      if !chunks.empty? && (bad = width_invalid)
        raise TemplateError.new("'<=' not supported between instances of '#{KrikriJinja.type_label(bad)}' and 'int'", 0, kind: ErrorKind::Type)
      end
      # An index walks the chunks instead of Array#shift, which is O(n) per
      # call (krikri #100).
      lines = [] of String
      i = 0
      while i < chunks.size
        cur_line = [] of String
        cur_len = 0
        if !lines.empty? && chunks[i].strip.empty?
          i += 1
        end
        while i < chunks.size
          l = chunks[i].size
          if cur_len + l <= width
            cur_line << chunks[i]
            i += 1
            cur_len += l
          else
            break
          end
        end
        if i < chunks.size && chunks[i].size > width
          space_left = width - cur_len
          space_left = 1 if space_left < 1
          if break_long
            chunk = chunks[i]
            end_idx = Math.min(space_left, chunk.size)
            cur_line << chunk[0, end_idx]
            chunks[i] = chunk[end_idx..]
            i += 1 if chunks[i].empty?
          elsif cur_line.empty?
            cur_line << chunks[i]
            i += 1
          end
        end
        cur_line.pop if !cur_line.empty? && cur_line.last.strip.empty?
        lines << cur_line.join unless cur_line.empty?
      end
      lines.join(wrapstring)
    end
    AnyValue.new(result.join(wrapstring))
  end

  register_filter("dictsort") do |v, args, kwargs, _c|
    raw = v.raw
    raise KrikriJinja.undefined_error(raw) if raw.is_a?(Undefined)
    raise TemplateError.new("'#{KrikriJinja.type_label(v)}' object has no attribute 'items'", 0) unless raw.is_a?(Hash)
    case_sensitive = bool_option(bind("dictsort", "case_sensitive", args, kwargs))
    by_arg = bind("dictsort", "by", args, kwargs)
    by = by_arg ? stringify(by_arg) : "key"
    reverse = bool_option(bind("dictsort", "reverse", args, kwargs))
    index = by == "value" ? 1 : 0
    entries = KrikriJinja.decoded_pair_values(raw)
    # Each entry's sort key is computed once (krikri #91) instead of inside
    # every comparator call.
    paired = entries.map { |e| {sort_key(e.raw.as(TupleValue).items[index], case_sensitive), e} }
    sorted = stable_sort(paired, reverse: reverse) { |a, b| compare_values(a[0], b[0]) }
    AnyValue.new(sorted.map(&.[1]))
  end

  # Implementations of the `filesizeformat` and `format` filters, colocated
  # with their registrations below (krikri #73). The `format` filter renders
  # Python %-style formatting (`'%(x)s' | format`), a different feature from
  # the `.format` method on strings (PEP 3101 brace syntax): that one is
  # StrFormat in str_format.cr and stays separate.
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

  # The %-conversion fields the positional and mapping scanners match
  # (krikri #99): flags, star-or-digits width, optional precision,
  # conversion character. Defined once so both scanners' capture groups
  # stay in step; the mapping form prefixes the key group.
  PERCENT_FIELDS     = "([-+ #0]*)(\\*|\\d+)?(?:\\.(\\*|\\d+))?([sdicuxXoeEfFgGr%])"
  POSITIONAL_PERCENT = Regex.new("%" + PERCENT_FIELDS)
  NAMED_PERCENT      = Regex.new("%\\(([^)]+)\\)" + PERCENT_FIELDS)

  # A width/precision spec's digits as Int64; the star forms are handled by
  # whichever scanner owns the argument stream.
  private def self.spec_to_int(spec : String?) : Int64?
    spec.try(&.to_i?).try(&.to_i64)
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
    py_format_args(fmt, args, tuple_arg, markup)
  end

  def self.py_format(fmt : String, mapping : Hash(String, AnyValue), markup : Bool = false) : String
    return py_format_named(fmt, mapping, markup) if fmt.includes?("%(")
    py_format_args(fmt, [AnyValue.new(mapping)], false, markup)
  end

  private def self.py_format_args(fmt : String, args : Array(AnyValue), tuple_arg : Bool, markup : Bool) : String
    idx = 0
    conversions = 0
    # One validation pass both counts the conversions and rejects unsupported
    # conversion characters; the count decides the zero-conversion error
    # below, so an unsupported character is raised before any output (#21).
    fmt.scan(/%[-+ #0]*(?:\*|\d+)?(?:\.(?:\*|\d+))?([^%])/) do |m|
      char = m[1]
      if "sdicuxXoeEfFgGr".includes?(char)
        conversions += 1
      else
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
      fmt.scan(POSITIONAL_PERCENT) do |m|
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
          width = spec_to_int(width_spec)
        end
        if prec_spec == "*"
          pv = args[idx]? || raise TemplateError.new("not enough arguments for format string", 0, kind: ErrorKind::Type)
          idx += 1
          prec = pv.raw.as?(Int64)
        elsif prec_spec
          prec = spec_to_int(prec_spec)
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
    out = String.build do |io|
      pos = 0
      fmt.scan(NAMED_PERCENT) do |match|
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
        width = spec_to_int(width_spec)
        prec = spec_to_int(prec_spec)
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

  private def self.single_char?(s : String) : Bool
    s.bytesize > 0 && s[1]?.nil?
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
      raise TemplateError.new("%c requires int or char", 0, kind: ErrorKind::Type) unless single_char?(raw)
      raw
    when Markup
      raise TemplateError.new("%c requires int or char", 0, kind: ErrorKind::Type) unless single_char?(raw.value)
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

  private def self.percent_spec(flags : String, width : Int64?, prec : Int64?, conv : Char) : String
    "%#{flags}#{width ? width.to_s : ""}#{prec ? ".#{prec}" : ""}#{conv}"
  end

  # One %-conversion's rendered output, shared by py_format's positional
  # loop and py_format_named's mapping loop.
  private def self.write_format_conversion(io : String::Builder, conv : Char, flags : String, width : Int64?, prec : Int64?, arg : AnyValue, markup : Bool = false) : Nil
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
      int_fmt = percent_spec(flags, width, prec, conv == 'u' ? 'd' : conv)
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
      int_fmt = percent_spec(flags, width, prec, conv)
      if raw = arg.raw.as?(Int64)
        io << ::sprintf(int_fmt, raw)
      elsif raw = arg.raw.as?(BigIntValue)
        io << ::sprintf(int_fmt, BigInt.new(raw.value))
      elsif raw = arg.raw.as?(Bool)
        io << ::sprintf(int_fmt, raw ? 1_i64 : 0_i64)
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
      io << ::sprintf(percent_spec(flags, width, prec, conv), f)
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

  register_filter("filesizeformat") do |v, args, kwargs, _c|
    binary = bool_option(bind("filesizeformat", "binary", args, kwargs, keyword_first: true))
    base = binary ? 1024i64 : 1000i64
    prefixes = binary ? ["KiB", "MiB", "GiB", "TiB", "PiB", "EiB", "ZiB", "YiB"] : ["kB", "MB", "GB", "TB", "PB", "EB", "ZB", "YB"]
    AnyValue.new(KrikriJinja.filesizeformat(v.raw, base, prefixes, binary))
  end
  register_filter("format") do |v, args, kwargs, _c|
    # Jinja2's do_format: mixing the two forms is its own FilterArgumentError,
    # otherwise the operand is `kwargs or args` - keyword arguments form the
    # MAPPING operand, positional arguments a tuple.
    if !args.empty? && !kwargs.empty?
      raise TemplateError.new("can't handle positional and keyword arguments at the same time", 0)
    end
    markup = v.raw.is_a?(Markup)
    formatted = if kwargs.empty?
                  KrikriJinja.py_format(stringify(v), args, true, markup)
                else
                  KrikriJinja.py_format(stringify(v), kwargs, markup)
                end
    markup_wrap(markup, formatted)
  end
  register_filter("center") do |v, args, kwargs, _c|
    # A falsy raw (false/none) falls through to the 80 default: a `false`
    # positional is treated as absent, as before.
    width_arg = bind("center", "width", args, kwargs)
    width_raw = width_arg.try(&.raw) || 80i64
    width = KrikriJinja.as_int(width_raw) ||
            raise(KrikriJinja.index_error(width_arg || AnyValue.new(width_raw)))
    s = stringify(v)
    pad = width - s.size
    result = if pad <= 0
               s
             else
               left = center_left(pad, width)
               (" " * left) + s + (" " * (pad - left))
             end
    markup_wrap(v.raw.is_a?(Markup), result)
  end
  register_filter("pprint") { |v, _a, _k, _c| AnyValue.new(pprint_value(v)) }
  register_filter("urlize") do |v, args, kwargs, c|
    text = stringify(v)
    trim_arg = bind("urlize", "trim_url_limit", args, kwargs)
    nofollow = bool_option(bind("urlize", "nofollow", args, kwargs))
    target_arg = bind("urlize", "target", args, kwargs)
    target = target_arg.try(&.raw.as?(String))
    rel_arg = bind("urlize", "rel", args, kwargs)
    rel_explicit = if ra = rel_arg
                     if ra.raw.nil?
                       nil
                     else
                       ra.raw.as?(String) || raise TemplateError.new("urlize rel must be a string", 0, kind: ErrorKind::Type)
                     end
                   end
    extra_arg = bind("urlize", "extra_schemes", args, kwargs)
    extra_schemes = [] of String
    if es = extra_arg
      unless es.raw.nil?
        els = to_iterable(es).map do |item|
          s_es = item.raw.as?(String) || raise TemplateError.new("extra_schemes must be strings", 0, kind: ErrorKind::Type)
          raise TemplateError.new("'#{s_es}' is not a valid URI scheme prefix.", 0, kind: ErrorKind::Runtime) unless s_es.matches?(/\A[a-zA-Z][a-zA-Z0-9+.-]*:\/\/\z/)
          s_es
        end
        extra_schemes = els
      end
    end
    explicit_parts = rel_explicit ? rel_explicit.split(' ').reject(&.empty?) : [] of String
    rel_parts = [] of String
    rel_parts << "nofollow" if nofollow || explicit_parts.includes?("nofollow")
    rel_parts << "noopener"
    explicit_parts.each do |part|
      rel_parts << part unless part == "nofollow" || part == "noopener" || rel_parts.includes?(part)
    end
    rel = rel_parts.join(" ")
    target_attr = target && !target.empty? ? " target=\"#{escape_html(target)}\"" : ""
    input_markup = v.raw.is_a?(Markup)
    pieces = text.split(/(\s+)/)
    rendered = pieces.map do |word|
      if word.matches?(/^\s*$/) || word.empty?
        word
      else
        token = word
        lead = ""
        while !token.empty? && "(<".includes?(token[0])
          lead += token[0].to_s
          token = token[1..]
        end
        trail = ""
        gt_count = token.count('>')
        lt_count = token.count('<')
        while !token.empty? && ".,)>".includes?(token[-1])
          last = token[-1]
          if last == '>' && gt_count <= lt_count
            break
          end
          gt_count -= 1 if last == '>'
          trail = "#{last}#{trail}"
          token = token[0...-1]
        end
        href : String? = nil
        display = token
        link_kind = 0
        lowered = token.downcase
        mailto_body = token.starts_with?("mailto:") ? token[7..] : nil
        if mailto_body && urlize_email?(mailto_body, allow_colon: true)
          href = "mailto:#{mailto_body}"
          display = mailto_body
          link_kind = 1
        elsif extra_schemes.any? { |sc| token.starts_with?(sc) && token.size > sc.size }
          href = token
        elsif lowered.starts_with?("http://") || lowered.starts_with?("https://")
          prefix_len = lowered.starts_with?("https://") ? 8 : 7
          if urlize_host_valid?(token[prefix_len..], bare: false)
            href = (token.starts_with?("http://") || token.starts_with?("https://")) ? token : "https://#{token}"
          end
        end
        if href.nil? && lowered.starts_with?("www.")
          href = "https://#{token}" if urlize_host_valid?(token, bare: false)
        end
        if href.nil? && urlize_host_valid?(token, bare: true)
          href = "https://#{token}"
        end
        if href.nil? && !token.starts_with?("www.") && !lowered.starts_with?("http://") &&
           !lowered.starts_with?("https://") && urlize_email?(token)
          href = "mailto:#{token}"
          link_kind = 1
        end
        if href
          result_display = display
          if tl = trim_arg
            unless tl.raw.nil?
              limit = tl.raw.as?(Int64) || (tl.raw.as?(Bool).try { |_| 1i64 }) ||
                      raise TemplateError.new("'<' not supported between instances of '#{KrikriJinja.type_label(tl)}' and 'int'", 0, kind: ErrorKind::Type)
              if result_display.size > limit
                result_display = result_display[0, limit.to_i32.clamp(0, result_display.size)] + "..."
              end
            end
          end
          if link_kind == 1
            %(#{escape_html(lead)}<a href="#{escape_html(href.not_nil!)}">#{escape_html(result_display)}</a>#{escape_html(trail)})
          else
            %(#{escape_html(lead)}<a href="#{escape_html(href.not_nil!)}" rel="#{escape_html(rel)}"#{target_attr}>#{escape_html(result_display)}</a>#{escape_html(trail)})
          end
        else
          input_markup ? word : escape_html(word)
        end
      end
    end.join
    markup_wrap(c.autoescape, rendered)
  end

  private def self.urlize_valid_port?(s : String) : Bool
    !s.empty? && s.size <= 5 && s.each_char.all?(&.ascii_number?)
  end

  private def self.urlize_email?(s : String, allow_colon : Bool = false) : Bool
    idx = s.index('@')
    return false unless idx
    return false if !allow_colon && s[0...idx].includes?(':')
    s.matches?(/\A[\p{L}\p{N}._%+\-!#$&'*\/=?^`{|}~:#]+@[\p{L}\p{N}_][\p{L}\p{N}_.\-]*\.[\p{L}\p{N}_]+\z/)
  end

  private def self.urlize_ipv4?(s : String) : Bool
    s.matches?(/\A\d{1,3}(?:\.\d{1,3}){3}\z/)
  end

  private def self.urlize_ipv6?(s : String) : Bool
    s.matches?(/\A\[[0-9A-Fa-f]{0,4}(?::[0-9A-Fa-f]{0,4}){2,}\]\z/)
  end

  private def self.urlize_general_host?(host : String) : Bool
    return true if urlize_ipv4?(host)
    return false if host.empty?
    if host.includes?('.')
      return false if host.starts_with?('.') || host.ends_with?('.') || host.includes?("..")
      labels = host.split('.')
      return false if labels.any? { |l| !l.matches?(/\A[\p{L}\p{N}_-]+\z/) }
      last = labels[-1]
      last.matches?(/\A[A-Za-z]{2,}\z/) || last.matches?(/\A[xX][nN]--[A-Za-z0-9]{2,}\z/)
    else
      host.matches?(/\A[A-Za-z]{2,}\z/)
    end
  end

  private def self.urlize_bare_host?(host : String) : Bool
    return false unless host.includes?('.')
    return false if host.starts_with?('.') || host.ends_with?('.') || host.includes?("..")
    labels = host.split('.')
    return false if labels.size < 2
    tld = labels[-1].downcase
    return false unless {"com", "org", "net", "edu", "gov", "mil", "int", "info"}.includes?(tld)
    labels.all?(&.matches?(/\A[\p{L}\p{N}_-]{2,}\z/))
  end

  private def self.urlize_host_valid?(token : String, bare : Bool) : Bool
    end_idx = token.size
    token.each_char_with_index do |ch, i|
      if ch == '/' || ch == '?' || ch == '#'
        end_idx = i
        break
      end
    end
    authority = token[0, end_idx]
    return false if authority.empty?
    if authority.starts_with?('[')
      return false if bare
      close = authority.index(']')
      return false unless close
      bracket = authority[0..close]
      return false unless urlize_ipv6?(bracket)
      rest = authority[(close + 1)..]
      return true if rest.empty?
      return rest.starts_with?(':') && urlize_valid_port?(rest[1..])
    end
    colon_count = authority.count(':')
    return false if colon_count > 1
    host = authority
    if ci = authority.index(':')
      host = authority[0, ci]
      port = authority[(ci + 1)..]
      return false unless urlize_valid_port?(port)
    end
    if bare
      urlize_bare_host?(host)
    else
      urlize_general_host?(host)
    end
  end

  private def self.random_seed(kwargs)
    seed = kwargs["seed"]?.try(&.raw)
    unless seed.nil? || seed.is_a?(Int64) || seed.is_a?(Bool) || seed.is_a?(String)
      raise TemplateError.new("random seed must be an integer or string", 0, kind: ErrorKind::Type)
    end
    seed
  end

  private def self.random_index(seed, count : UInt64) : UInt64
    seed ? PythonRandom.for_seed(seed).rand(count) : Random.new.rand(count)
  end

  private def self.random_integer(values : Array(AnyValue), kwargs)
    unless values.size.in?(1..3)
      raise TemplateError.new("random expects 1-3 range arguments", 0, kind: ErrorKind::Type)
    end
    if unknown = kwargs.keys.find { |key| !%w[seed start step].includes?(key) }
      raise TemplateError.new("random got an unexpected keyword argument '#{unknown}'", 0, kind: ErrorKind::Type)
    end
    if values.size >= 2 && kwargs.has_key?("start")
      raise TemplateError.new("random got multiple values for argument 'start'", 0, kind: ErrorKind::Type)
    end
    if values.size == 3 && kwargs.has_key?("step")
      raise TemplateError.new("random got multiple values for argument 'step'", 0, kind: ErrorKind::Type)
    end
    values += [kwargs["start"]] if kwargs["start"]?
    values += [kwargs["step"]] if kwargs["step"]?

    numbers = values.map do |value|
      KrikriJinja.as_int(value.raw) || raise(KrikriJinja.index_error(value))
    end

    start, stop, step = case numbers.size
                        when 1 then {0i64, numbers[0], 1i64}
                        when 2 then {numbers[0], numbers[1], 1i64}
                        else        {numbers[0], numbers[1], numbers[2]}
                        end
    step = 1i64 if step == 0
    valid_range = step > 0 ? stop > start : stop < start
    raise TemplateError.new("random range is empty", 0, kind: ErrorKind::Type) unless valid_range

    start128 = start.to_i128
    step128 = step.to_i128
    distance = stop.to_i128 - start128
    count = (distance.abs + step128.abs - 1) // step128.abs
    index = random_index(random_seed(kwargs), count.to_u64)
    AnyValue.new((start128 + index.to_i128 * step128).to_i64)
  end

  private def self.random_sequence(sequence : AnyValue, kwargs, ctx)
    if unknown = kwargs.keys.find { |key| key != "seed" }
      raise TemplateError.new("random got an unexpected keyword argument '#{unknown}'", 0, kind: ErrorKind::Type)
    end

    # Ranges are picked lazily: length plus arithmetic indexing (with
    # Int128 intermediates) avoids materializing the sequence and its
    # ten-million-element guard.
    if range = sequence.raw.as?(RangeValue)
      len = range.length
      return AnyValue.new(ctx.undefined) if len == 0
      index = random_index(random_seed(kwargs), len.to_u64)
      return AnyValue.new(range.at(index.to_i64).not_nil!)
    end

    items = to_iterable(sequence)
    return AnyValue.new(ctx.undefined) if items.empty?
    items[random_index(random_seed(kwargs), items.size.to_u64)]
  end

  register_filter("random") do |v, args, kwargs, c|
    case v.raw
    when Int64, Bool
      integer_kwargs = kwargs.dup
      values = if args.empty?
                 if start = integer_kwargs["start"]?
                   integer_kwargs.delete("start")
                   [start, v]
                 else
                   [v]
                 end
               else
                 [args[0], v] + args[1..]
               end
      random_integer(values, integer_kwargs)
    when Nil, Undefined
      if (raw = v.raw).is_a?(Undefined) && args.empty? && kwargs.empty?
        raise KrikriJinja.undefined_error(raw) if raw.strict?
        next empty_sequence_undefined(c, "No random item, sequence was empty.")
      end
      random_integer(args, kwargs)
    else
      unless args.empty?
        raise TemplateError.new("random sequence selection does not accept range arguments", 0, kind: ErrorKind::Type)
      end
      random_sequence(v, kwargs, c)
    end
  end

  # Iteration used by the select/map family: falsy values (None, 0, false,
  # empty strings/collections) yield no items instead of raising.
  private def self.soft_iterable(v : AnyValue) : Array(AnyValue)
    return [] of AnyValue unless truthy?(v)
    to_iterable(v)
  end

  private def self.urlencode_pair!(item : AnyValue) : Array(AnyValue)
    unpack_pair(item) do |kind, entry, size|
      case kind
      when :undefined
        TemplateError.new(KrikriJinja.undefined_message(entry.raw.as(Undefined)), 0, kind: ErrorKind::Undefined)
      when :not_sequence
        label = KrikriJinja.type_label(entry)
        TemplateError.new("cannot unpack non-iterable #{label} object", 0, kind: ErrorKind::Type, operand_types: [label])
      when :too_few
        TemplateError.new("not enough values to unpack (expected 2, got #{size})", 0, kind: ErrorKind::Runtime)
      else
        TemplateError.new("too many values to unpack (expected 2)", 0, kind: ErrorKind::Runtime)
      end
    end
  end

  # The String/Markup payload pprint's key comparison shares (krikri #123):
  # Markup compares by its plain text, so all four pairings collapse to one
  # optional-string comparison.
  private def self.pprint_text(raw : AnyV) : String?
    case raw
    when String then raw
    when Markup then raw.value
    end
  end

  private def self.pprint_key_cmp(a : AnyValue, b : AnyValue) : Int32
    x = a.raw
    y = b.raw
    if x.is_a?(Int64) || x.is_a?(Float64) || x.is_a?(Bool) || x.is_a?(BigIntValue)
      if y.is_a?(Int64) || y.is_a?(Float64) || y.is_a?(Bool) || y.is_a?(BigIntValue)
        return compare_values(a, b)
      end
    end
    if (xt = pprint_text(x)) && (yt = pprint_text(y))
      return (xt <=> yt) || 0
    end
    if x.class == y.class
      begin
        return compare_values(a, b)
      rescue TemplateError
      end
    end
    (KrikriJinja.type_label(a) <=> KrikriJinja.type_label(b)) || 0
  end

  # pprint keeps its own container shapes (dict keys sorted, recursion so
  # nested containers sort too); every scalar goes through the shared
  # `stringify_repr` so the repr mapping lives in exactly one place.
  def self.pprint_value(value : AnyValue) : String
    case raw = value.raw
    when TupleValue
      if raw.items.size == 1
        "(#{pprint_value(raw.items[0])},)"
      else
        "(#{raw.items.map { |x| pprint_value(x) }.join(", ")})"
      end
    when Array
      "[#{raw.map { |x| pprint_value(x) }.join(", ")}]"
    when Hash
      ordered = stable_sort(KrikriJinja.decoded_pairs(raw)) { |a, b| pprint_key_cmp(a[0], b[0]) }
      "{" + ordered.map { |k, x| "#{pprint_value(k)}: #{pprint_value(x)}" }.join(", ") + "}"
    else
      stringify_repr(value)
    end
  end

  private def self.wordwrap_chunks(line : String, break_on_hyphens : Bool) : Array(String)
    chunks = [] of String
    i = 0
    chars = line.chars
    while i < chars.size
      ch = chars[i]
      if ch.whitespace?
        start = i
        i += 1
        while i < chars.size && chars[i].whitespace?
          i += 1
        end
        chunks << chars[start...i].join
      else
        start = i
        while i < chars.size && !chars[i].whitespace?
          i += 1
          if break_on_hyphens && chars[i - 1] == '-'
            break
          end
        end
        chunks << chars[start...i].join
      end
    end
    chunks
  end

  private def self.test_select(v, args, kwargs, ctx, keep : Bool) : Array(AnyValue)
    fname = args[0]?.try(&.raw.as?(String))
    if fname.nil?
      return soft_iterable(v).select { |item| truthy?(item) == keep }
    end
    test = ctx.test(fname)
    raise KrikriJinja.unknown_name_runtime_error("test", fname) unless test
    rest = args.size > 1 ? args[1..] : [] of AnyValue
    ArgValidation.validate_test(fname, rest, kwargs)
    soft_iterable(v).select do |item|
      result = test.call(item, rest, kwargs, ctx)
      keep ? result : !result
    end
  end

  private def self.attr_select(v, args, kwargs, ctx, keep : Bool) : Array(AnyValue)
    attr = args[0]?.try(&.raw.as?(String)) || raise TemplateError.new("selectattr/rejectattr requires an attribute", 0)
    fname = args[1]?.try(&.raw.as?(String)) || kwargs["test"]?.try(&.raw.as?(String))
    items = soft_iterable(v)
    if fname
      test = ctx.test(fname)
      raise KrikriJinja.unknown_name_runtime_error("test", fname) unless test
      rest = args.size > 2 ? args[2..] : [] of AnyValue
      # fname may arrive via kwargs["test"]; that control kwarg is not the
      # test's, so strip it before the test binds against its real arguments.
      inner_kwargs = kwargs.reject("test")
      ArgValidation.validate_test(fname, rest, inner_kwargs)
      items.select do |item|
        val = item_attr_or_missing(item, attr, ctx.undefined)
        result = test.call(val, rest, inner_kwargs, ctx)
        keep ? result : !result
      end
    else
      items.select do |item|
        val = item_attr_or_missing(item, attr, ctx.undefined)
        result = !undefined?(val) && truthy?(val)
        keep ? result : !result
      end
    end
  end

  def self.replace_limited(s : String, old : String, new : String, count : Int64) : String
    return s.gsub(old, new) if count == Int64::MAX
    pos = 0
    done = 0
    out = IO::Memory.new
    while done < count && (idx = s.index(old, pos))
      out << s[pos...idx] << new
      pos = idx + old.size
      done += 1
    end
    out << s[pos..]
    out.to_s
  end

  def self.length_of(v : AnyValue) : Int64
    case raw = v.raw
    when BytesValue  then raw.bytes.size.to_i64
    when BigIntValue then raise TemplateError.new("object of type 'int' has no len()", 0, kind: ErrorKind::Type)
    when Undefined
      raise KrikriJinja.undefined_error(raw) if raw.strict?
      0i64
    else
      if (n = sized_len(raw))
        n
      else
        label = KrikriJinja.type_label(v)
        raise TemplateError.new("object of type '#{label}' has no len()", 0,
          kind: ErrorKind::Type, operand_types: [label])
      end
    end
  end

  def self.to_iterable(v : AnyValue, line : Int32 = 0, unpack : Bool = false,
                       not_iterable : String? = nil) : Array(AnyValue)
    case raw = v.raw
    when Array          then raw
    when GeneratorValue then raw.materialize
    when String         then raw.chars.map { |c| AnyValue.new(c.to_s) }
    when BytesValue     then KrikriJinja.bytes_to_ints(raw.bytes)
    when BigIntValue    then raise TemplateError.new("'int' object is not iterable", line, kind: ErrorKind::Type)
    when BoundMethod
      raise TemplateError.new("'#{raw.type_name}' object is not iterable", line,
        kind: ErrorKind::Type, operand_types: [raw.type_name])
    when Markup     then raw.value.chars.map { |c| AnyValue.new(c.to_s) }
    when TupleValue then raw.items
    when RangeValue then raw.to_a
    when Hash       then raw.keys.map { |k| KrikriJinja.decode_key(k) }
    when Undefined
      raise KrikriJinja.undefined_error(raw, line) if raw.strict?
      [] of AnyValue
    else
      label = KrikriJinja.type_label(v)
      if msg = not_iterable
        raise TemplateError.new(msg, line, kind: ErrorKind::Type)
      elsif unpack
        raise TemplateError.new("cannot unpack non-iterable #{label} object", line,
          kind: ErrorKind::Type, operand_types: [label])
      else
        raise TemplateError.new("'#{label}' object is not iterable", line,
          kind: ErrorKind::Type, operand_types: [label])
      end
    end
  end

  private def self.to_int(v : AnyV, base : Int64 = 10i64) : Int64 | BigIntValue?
    case v
    when Int64       then v
    when BigIntValue then v
    when Float64     then v.nan? || v.infinite? ? nil : v.to_i64
    when Bool        then v ? 1i64 : 0i64
    when String
      s = v.strip
      return if s.empty?
      # An invalid base (outside 0/2..36) makes Python's int(str, base)
      # raise ValueError, which Jinja's do_int catches and answers with the
      # int(float(value)) fallback - so `'10' | int(base=1)` is 10, not the
      # default 0.
      if base == 0 || (2..36).includes?(base)
        if spelled = int_digits(s, base)
          digits, radix = spelled
          negative = digits.starts_with?('-')
          unsigned = negative ? digits[1..] : digits
          if parsed = unsigned.to_i64?(radix)
            return negative ? -parsed : parsed
          elsif unsigned.each_char.all? { |c| digit_value(c) < radix }
            big = unsigned.to_big_i(radix).to_s
            return BigIntValue.new(negative ? "-#{big}" : big)
          end
        end
      end
      # Python falls back to int(float(value)) (base ignored, and an
      # infinity/nan raises OverflowError, answered with the default).
      f = KrikriJinja.parse_python_float(s)
      return unless f
      return if f.nan? || f.infinite?
      f.to_i64
    else nil
    end
  end

  # A character's value as a base-36 digit (Python's int() digit set).
  private def self.digit_value(c : Char) : Int32
    if c >= '0' && c <= '9'
      (c - '0').to_i32
    elsif c >= 'a' && c <= 'z'
      10 + (c - 'a').to_i32
    elsif c >= 'A' && c <= 'Z'
      10 + (c - 'A').to_i32
    else
      36
    end
  end

  # The digits Python's int(str, base) would parse and the radix it uses, or
  # nil when the spelling is not an integer in *base*: optional sign, the
  # radix prefix only for the matching base (base 0 asks the prefix to
  # decide), underscores allowed between digits (PEP 515).
  private def self.int_digits(text : String, base : Int64) : Tuple(String, Int32)?
    body = text
    negative = false
    if body.starts_with?('-') || body.starts_with?('+')
      negative = body.starts_with?('-')
      body = body[1..]
    end
    lowered = body.downcase
    radix = if base == 0
              lowered.starts_with?("0x") ? 16 : lowered.starts_with?("0o") ? 8 : lowered.starts_with?("0b") ? 2 : 10
            else
              base.to_i32
            end
    if (radix == 16 && lowered.starts_with?("0x")) ||
       (radix == 8 && lowered.starts_with?("0o")) ||
       (radix == 2 && lowered.starts_with?("0b"))
      body = body[2..]
    end
    return if body.empty?
    return unless body.matches?(/\A[0-9A-Za-z]+(?:_[0-9A-Za-z]+)*\z/)
    body = body.delete('_')
    {negative ? "-#{body}" : body, radix}
  end

  private def self.to_float(v : AnyV) : Float64?
    if s = v.as?(String)
      KrikriJinja.parse_python_float(s)
    else
      KrikriJinja.numeric_f64(v)
    end
  end

  private def self.numeric_add(a : AnyV, b : AnyV) : AnyV
    return TupleValue.new(a.items + b.items) if a.is_a?(TupleValue) && b.is_a?(TupleValue)
    if a_big = a.as?(BigIntValue)
      case b
      when Int64       then return KrikriJinja.norm_decimal(KrikriJinja.big_add(a_big.value, b.to_s))
      when BigIntValue then return KrikriJinja.norm_decimal(KrikriJinja.big_add(a_big.value, b.value))
      when Float64     then return a_big.to_f64 + b
      when Bool        then return KrikriJinja.norm_decimal(KrikriJinja.big_add(a_big.value, b ? "1" : "0"))
      end
    end
    if b_big = b.as?(BigIntValue)
      case a
      when Int64   then return KrikriJinja.norm_decimal(KrikriJinja.big_add(a.to_s, b_big.value))
      when Float64 then return a + b_big.to_f64
      when Bool    then return KrikriJinja.norm_decimal(KrikriJinja.big_add(a ? "1" : "0", b_big.value))
      end
    end
    x = KrikriJinja.numeric_operand(a)
    y = KrikriJinja.numeric_operand(b)
    if x && y
      if x.is_a?(Int64) && y.is_a?(Int64)
        if (x > 0 && y > 0 && x > Int64::MAX - y) || (x < 0 && y < 0 && x < Int64::MIN - y)
          return KrikriJinja.norm_decimal(KrikriJinja.big_add(x.to_s, y.to_s))
        end
        return x + y
      end
      return x.to_f64 + y.to_f64
    end
    lt = KrikriJinja.type_label(a)
    rt = KrikriJinja.type_label(b)
    raise TemplateError.new("unsupported operand type(s) for +: '#{lt}' and '#{rt}'", 0,
      kind: ErrorKind::Type, operand_types: [lt, rt])
  end

  private def self.loop_method(obj : AnyValue, name : String, &block : Array(AnyValue) -> AnyValue) : AnyValue
    object_method(obj, "LoopContext", name, &block)
  end

  private def self.object_method(obj : AnyValue, type : String, name : String, &block : Array(AnyValue) -> AnyValue) : AnyValue
    target = SimpleCallable.new(name) { |args, _kwargs, _ctx| block.call(args) }
    AnyValue.new(BoundMethod.new(obj, type, name, false, target))
  end

  # The integral coercion range.index() and range.count() share (krikri
  # #123): nil when the target has no integral value, including floats
  # outside the Int64 window or off the integer grid.
  private def self.range_target(target : AnyValue) : Int64?
    case raw = target.raw
    when Int64       then raw
    when BigIntValue then raw.value.to_i64?
    when Bool        then raw ? 1i64 : 0i64
    when Float64
      (raw.finite? && raw == raw.trunc && raw >= Int64::MIN.to_f64 && raw < 9223372036854775808.0) ? raw.to_i64 : nil
    else nil
    end
  end

  def self.get_attr(obj : AnyValue, name : String?) : AnyValue? # ameba:disable Metrics/CyclomaticComplexity - flat value-type dispatch
    return unless name
    case raw = obj.raw
    when HostObject then raw.get_attr(name)
    when Hash       then PyMethods.lookup(obj, name) || raw[name]?
    when LoopObject, LoopCallable, LoopRange
      case name
      when "cycle"
        loop_method(obj, name) do |args|
          args[raw.index % args.size]
        end
      when "changed"
        loop_method(obj, name) do |args|
          current = args[0]?
          changed = raw.last_changed.nil? || !KrikriJinja.values_equal(raw.last_changed.not_nil!, current || AnyValue.new(nil))
          raw.last_changed = current
          AnyValue.new(changed)
        end
      else
        raw.get(name)
      end
    when Namespace     then raw.data[name]?
    when MacroCallable then raw.attribute(name)
    when BoundMethod   then AnyValue.new(raw.name) if name == "__name__"
    when Cycler
      case name
      when "next"
        object_method(obj, "Cycler", name) do |a|
          raise TemplateError.new("Cycler.#{name}() takes 1 positional argument but #{a.size + 1} were given", 0, kind: ErrorKind::Type) unless a.empty?
          raw.next_item
        end
      when "reset"
        object_method(obj, "Cycler", name) do |a|
          raise TemplateError.new("Cycler.#{name}() takes 1 positional argument but #{a.size + 1} were given", 0, kind: ErrorKind::Type) unless a.empty?
          raw.reset
        end
      when "current"
        raw.current_value
      else nil
      end
    when RangeValue
      case name
      when "start" then AnyValue.new(raw.start)
      when "stop"  then AnyValue.new(raw.stop)
      when "step"  then AnyValue.new(raw.step)
      when "index"
        object_method(obj, "range", name) do |a|
          raise TemplateError.new("range.index() takes exactly one argument (#{a.size} given)", 0, kind: ErrorKind::Type) unless a.size == 1
          target = a[0]
          if (n = range_target(target)) && raw.includes?(n)
            AnyValue.new(((n.to_i128 - raw.start.to_i128) // raw.step.to_i128).to_i64)
          else
            raise TemplateError.new("#{stringify(target)} is not in range", 0, kind: ErrorKind::Runtime)
          end
        end
      when "count"
        object_method(obj, "range", name) do |a|
          raise TemplateError.new("range.count() takes exactly one argument (#{a.size} given)", 0, kind: ErrorKind::Type) unless a.size == 1
          target = a[0]
          hit = (n = range_target(target)) ? raw.includes?(n) : false
          AnyValue.new(hit ? 1i64 : 0i64)
        end
      else nil
      end
    when TupleValue
      if idx = name.to_i64?
        (0 <= idx < raw.items.size) ? raw.items[idx] : nil
      else
        raw.field(name) || PyMethods.lookup(obj, name)
      end
    when BytesValue, Markup, Int64, BigIntValue, Bool, Float64, SimpleCallable
      PyMethods.lookup(obj, name)
    when Array, String
      case name
      when "first"
        case raw
        when Array  then raw.first?
        when String then raw.empty? ? nil : AnyValue.new(raw[0].to_s)
        else             nil
        end
      when "last"
        case raw
        when Array  then raw.last?
        when String then raw.empty? ? nil : AnyValue.new(raw[-1].to_s)
        else             nil
        end
      else PyMethods.lookup(obj, name)
      end
    else nil
    end
  end

  # Python's getattr(obj, name), with no Jinja mapping-key fallback and no
  # Jinja-only pseudo attributes (`first`, `last`, numeric tuple fields).
  # str.format's `.attr` fields use this: Python never consults `obj[key]`
  # for `.name`.
  def self.python_get_attr(obj : AnyValue, name : String) : AnyValue?
    case raw = obj.raw
    when Hash, Array, String
      PyMethods.lookup(obj, name)
    when TupleValue
      raw.field(name) || PyMethods.lookup(obj, name)
    else
      get_attr(obj, name)
    end
  end

  # The lookup behind a filter's `attribute=`: a dotted path whose numeric parts
  # are indexes. Like `value["name"]`, a mapping key comes before a method of
  # the same name.
  # Position of the `attribute` argument in the filters that read only that
  # attribute of each item, derived from FILTER_SIGS's positional names so
  # the binding signatures stay the single source of truth; `map` takes the
  # attribute only as a keyword, so its position is nil.
  ATTRIBUTE_FILTERS = begin
    positions = {} of String => Int32?
    ArgValidation::FILTER_SIGS.each do |name, sig|
      if (index = sig.pos_names.index("attribute"))
        positions[name] = index
      end
    end
    positions["map"] = nil
    positions
  end

  # The first undefined reachable through what filter *name* reads of
  # *value* - only the named attribute of each item when it is given one,
  # else the whole value - or nil. The attribute reads are not kept: the
  # filter body re-reads them with its own missing-attribute semantics, so
  # this probe only needs to stop at the first reachable undefined (krikri
  # #100). It runs before the filter body on purpose (#6): nested undefined
  # must propagate before any filter error.
  def self.filter_reads(name : String, value : AnyValue, args : Array(AnyValue), kwargs : Hash(String, AnyValue)) : AnyValue?
    position = ATTRIBUTE_FILTERS.fetch(name) { return nested_propagated_undefined(value) }
    unless (items = KrikriJinja.sequence_items(value))
      return nested_propagated_undefined(value)
    end
    given = kwargs["attribute"]? || position.try { |index| args[index]? }
    return nested_propagated_undefined(value) if given.nil? || given.raw.nil?
    attribute = attribute_name(given)
    items.each do |item|
      attr = item_attr(item, attribute)
      next if attr.nil?
      if found = direct_propagated_undefined(attr) || nested_propagated_undefined(attr)
        return found
      end
    end
    nil
  end

  def self.direct_propagated_undefined(value : AnyValue) : AnyValue?
    raw = value.raw
    raw.is_a?(Undefined) && !raw.is_a?(CondExprUndefined) ? value : nil
  end

  # The first undefined reachable inside a value's containers (list, dict
  # or tuple), skipping the container itself.
  def self.nested_propagated_undefined(value : AnyValue) : AnyValue?
    case raw = value.raw
    when Array          then first_propagated_undefined(raw.each)
    when Hash           then first_propagated_undefined(raw.each_value)
    when TupleValue     then first_propagated_undefined(raw.items.each)
    when GeneratorValue then first_propagated_undefined(raw.items.each)
    end
  end

  private def self.first_propagated_undefined(items : Iterator(AnyValue)) : AnyValue?
    items.each do |item|
      if (found = direct_propagated_undefined(item) || nested_propagated_undefined(item))
        return found
      end
    end
    nil
  end

  private def self.item_attr(obj : AnyValue, name : String) : AnyValue?
    return item_attr_step(obj, name) unless name.includes?('.')
    name.split('.').reduce(obj) { |current, part| item_attr_step(current, part) || return }
  end

  private def self.item_attr_step(obj : AnyValue, name : String) : AnyValue?
    case raw = obj.raw
    when Hash
      KrikriJinja.dict_lookup(raw, AnyValue.new(name.to_i64? || name)) || get_attr(obj, name)
    when Array, String, Markup
      index = name.to_i64?
      return get_attr(obj, name) unless index
      case raw
      when Array
        return unless 0 <= index < raw.size
        raw[index]
      when String
        return unless 0 <= index < raw.size
        AnyValue.new(raw[index].to_s)
      else
        return unless 0 <= index < raw.value.size
        AnyValue.new(Markup.new(raw.value[index].to_s))
      end
    else
      get_attr(obj, name)
    end
  end

  def self.to_json_value(v : AnyValue, indent : AnyValue? = nil) : String
    prefix : String? = nil
    if indent_arg = indent
      unless indent_arg.raw.nil?
        prefix = indent_unit(indent_arg) { TemplateError.new("indent must be int or str", 0, kind: ErrorKind::Type) }
      end
    end
    String.build do |io|
      json_write(io, v.raw, prefix, 0)
    end
  end

  # JSON string escaping with ensure_ascii (Python json.dumps default).
  private def self.json_string(io : IO, s : String)
    io << '"'
    s.each_char do |c|
      case c
      when '"'  then io << '\\' << c
      when '\\' then io << '\\' << '\\'
      when '\b' then io << '\\' << 'b'
      when '\f' then io << '\\' << 'f'
      when '\n' then io << '\\' << 'n'
      when '\r' then io << '\\' << 'r'
      when '\t' then io << '\\' << 't'
      else
        if c.ascii_control? || c.ord > 127 || {'<', '>', '&', '\''}.includes?(c)
          cp = c.ord
          if cp > 0xFFFF
            cp -= 0x10000
            hi = 0xD800 + (cp >> 10)
            lo = 0xDC00 + (cp & 0x3FF)
            io << '\\' << 'u' << hi.to_s(16).rjust(4, '0')
            io << '\\' << 'u' << lo.to_s(16).rjust(4, '0')
          else
            io << '\\' << 'u' << cp.to_s(16).rjust(4, '0')
          end
        else
          io << c
        end
      end
    end
    io << '"'
  end

  # The element loop json_write's array and object arms share (krikri #99):
  # one entry per line under *prefix*, or comma-space separated without one.
  private def self.json_write_items(io : IO, count : Int32, prefix : String?, depth : Int32, &)
    if prefix && count > 0
      indent = prefix.not_nil! * (depth + 1)
      closing = prefix.not_nil! * depth
      count.times do |i|
        io << "," if i > 0
        io << '\n' << indent
        yield i
      end
      io << '\n' << closing
    else
      count.times do |i|
        io << ", " if i > 0
        yield i
      end
    end
  end

  private def self.json_write(io : IO, v : AnyV, prefix : String?, depth : Int32)
    case v
    when Nil   then io << "null"
    when Bool  then io << (v ? "true" : "false")
    when Int64 then v.to_s(io)
    when BigIntValue
      check_int_str_limit(v.value)
      io << v.value
    when Float64 then format_float(v).to_s(io)
    when String  then json_string(io, v)
    when Markup
      json_string(io, v.value)
    when BytesValue
      raise KrikriJinja.json_serialization_error("bytes")
    when HostObject then json_write(io, KrikriJinja.from_json_any(v.to_json_any).raw, prefix, depth)
    when TupleValue then json_write(io, v.items, prefix, depth)
    when RangeValue
      raise KrikriJinja.json_serialization_error("range")
    when BoundMethod then json_write(io, KrikriJinja.from_json_any(v.to_json_any).raw, prefix, depth)
    when Array
      io << "["
      json_write_items(io, v.size, prefix, depth) { |i| json_write(io, v[i].raw, prefix, depth + 1) }
      io << "]"
    when Hash
      # Python json.dumps(sort_keys=True) as configured by Jinja's tojson.
      entries = KrikriJinja.decoded_pairs(v)
      entries.sort! do |a, b|
        compare_values(a[0], b[0])
      end
      key_str = ->(k : AnyValue) : String do
        case dec = k.raw
        when Int64       then dec.to_s
        when BigIntValue then dec.value
        when Bool        then dec ? "true" : "false"
        when Nil         then "null"
        when Float64     then KrikriJinja.format_float(dec)
        else                  stringify(k)
        end
      end
      io << "{"
      json_write_items(io, entries.size, prefix, depth) do |i|
        k, x = entries[i]
        json_string(io, key_str.call(k))
        io << ": "
        json_write(io, x.raw, prefix, depth + 1)
      end
      io << "}"
    when Undefined
      raise KrikriJinja.json_serialization_error("Undefined")
    else
      stringify(AnyValue.wrap(v)).to_json(io)
    end
  end
end
