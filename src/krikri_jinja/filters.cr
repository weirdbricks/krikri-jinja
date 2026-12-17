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

  register_filter("upper") do |v, _a, _k, _c|
    r = stringify(v).upcase
    v.raw.is_a?(Markup) ? AnyValue.new(Markup.new(r)) : AnyValue.new(r)
  end
  register_filter("lower") do |v, _a, _k, _c|
    r = stringify(v).downcase
    v.raw.is_a?(Markup) ? AnyValue.new(Markup.new(r)) : AnyValue.new(r)
  end
  register_filter("capitalize") do |v, _a, _k, _c|
    s = stringify(v)
    AnyValue.new(s.empty? ? s : s[0].upcase + s[1..].downcase)
  end
  register_filter("title") do |v, _a, _k, _c|
    s = stringify(v).split(/([-\s({\[<]+)/).map do |part|
      part.empty? ? part : part[0].upcase + part[1..].downcase
    end
    AnyValue.new(s.join)
  end
  register_filter("trim") do |v, args, kwargs, _c|
    if (c0 = args[0]?) && !c0.raw.is_a?(String) && !c0.raw.nil?
      raise TemplateError.new("strip arg must be None or str", 0)
    end
    chars = args[0]?.try(&.raw.as?(String)) || kwargs["chars"]?.try(&.raw.as?(String)) || " \t\r\n"
    r = stringify(v).strip(chars)
    v.raw.is_a?(Markup) ? AnyValue.new(Markup.new(r)) : AnyValue.new(r)
  end
  register_filter("length") { |v, _a, _k, _c| AnyValue.new(length_of(v)) }
  register_filter("count") { |v, _a, _k, _c| AnyValue.new(length_of(v)) }
  register_filter("string") { |v, _a, _k, _c| AnyValue.new(stringify(v)) }
  register_filter("escape") do |v, _a, _k, _c|
    case v.raw
    when Markup then v
    else             AnyValue.new(Markup.new(escape_html(stringify(v))))
    end
  end
  register_filter("e") do |v, _a, _k, _c|
    case v.raw
    when Markup then v
    else             AnyValue.new(Markup.new(escape_html(stringify(v))))
    end
  end
  register_filter("forceescape") { |v, _a, _k, _c| AnyValue.new(Markup.new(escape_html(stringify(v)))) }
  register_filter("safe") do |v, _a, _k, _c|
    case v.raw
    when Markup then v
    else             AnyValue.new(Markup.new(stringify(v)))
    end
  end
  register_filter("int") do |v, args, kwargs, _c|
    raise TemplateError.new(KrikriJinja.undefined_message(v.raw.as(Undefined)), 0, kind: ErrorKind::Undefined) if v.raw.is_a?(Undefined)
    raw = v.raw
    if raw.is_a?(BigIntValue)
      v
    elsif raw.is_a?(String) && big_int_string?(raw)
      AnyValue.new(BigIntValue.parse(raw))
    else
      # Python's do_int(value, default=0, base=10) returns the default
      # VERBATIM, whatever its type: `'x' | int(default='nope')` is the
      # string, not 0.
      default = kwargs["default"]? || args[0]? || AnyValue.new(0i64)
      base = (kwargs["base"]? || args[1]? || AnyValue.new(10i64)).raw.as?(Int64) || 10i64
      parsed = to_int(raw, base)
      parsed ? AnyValue.new(parsed) : default
    end
  end
  register_filter("float") do |v, args, kwargs, _c|
    raise TemplateError.new(KrikriJinja.undefined_message(v.raw.as(Undefined)), 0, kind: ErrorKind::Undefined) if v.raw.is_a?(Undefined)
    # A wide integer (BigIntValue) can exceed Float64's range outright -
    # Python's float(int) raises OverflowError("int too large to convert
    # to float") there, and OverflowError is NOT one of the exceptions
    # Jinja2's do_float traps into the default (only TypeError/
    # ValueError are), so the failure propagates even when a default
    # argument was given.
    if (big = v.raw.as?(BigIntValue)) && big.value.to_f64?.nil?
      raise TemplateError.new("int too large to convert to float", 0)
    end
    default = (kwargs["default"]? || args[0]? || AnyValue.new(0.0)).raw.as?(Float64) || 0.0
    AnyValue.new(to_float(v.raw) || default)
  end
  register_filter("list") do |v, _a, _k, _c|
    items = case raw = v.raw
            when Array          then raw
            when GeneratorValue then raw.materialize
            when TupleValue     then raw.items
            when Undefined
              raise TemplateError.new(KrikriJinja.undefined_message(raw), 0, kind: ErrorKind::Undefined) if raw.strict?
              [] of AnyValue
            when String      then raw.chars.map { |c| AnyValue.new(c.to_s) }
            when BigIntValue then raise TemplateError.new("'int' object is not iterable", 0)
            when Hash        then raw.keys.map { |k| KrikriJinja.decode_key(k) }
            else
              raise TemplateError.new("cannot convert #{raw.class} to list", 0)
            end
    AnyValue.new(items)
  end
  register_filter("join") do |v, args, kwargs, c|
    sep = (args[0]?.try(&.raw) || kwargs["d"]?.try(&.raw)).try { |r| stringify(AnyValue.new(r)) } || ""
    attr = (args[1]? || kwargs["attribute"]?).try(&.raw.as?(String))
    parts = to_iterable(v).map do |item|
      item = get_attr(item, attr) || AnyValue.new(c.undefined) if attr && !item.raw.nil?
      stringify(item)
    end
    AnyValue.new(parts.join(sep))
  end
  register_filter("default") do |v, args, kwargs, _c|
    boolean_default = (kwargs["boolean"]? || args[1]? || AnyValue.new(false)).raw == true
    if !v.raw.is_a?(Undefined) && !(boolean_default && !truthy?(v))
      v
    else
      args[0]? || kwargs["default_value"]? || AnyValue.new("")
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
    base = c.undefined
    value = base.strict? ? StrictUndefined.new(nil, base.chainable) : Undefined.new(nil, base.chainable)
    value.hint = hint
    AnyValue.new(value)
  end

  register_filter("first") do |v, _a, _k, c|
    to_iterable(v).first? || empty_sequence_undefined(c, "No first item, sequence was empty.")
  end
  register_filter("last") do |v, _a, _k, c|
    raise TemplateError.new("'generator' object is not reversible", 0) if v.raw.is_a?(GeneratorValue)
    to_iterable(v).last? || empty_sequence_undefined(c, "No last item, sequence was empty.")
  end
  register_filter("reverse") do |v, _a, _k, _c|
    case raw = v.raw
    when String then AnyValue.new(raw.reverse)
    when Undefined
      raise TemplateError.new(KrikriJinja.undefined_message(raw), 0, kind: ErrorKind::Undefined) if raw.strict?
      AnyValue.new(GeneratorValue.new([] of AnyValue))
    else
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
    else
      nil
    end
  end

  register_filter("unique") do |v, _a, kwargs, c|
    attr = kwargs["attribute"]?.try(&.raw.as?(String))
    case_sensitive = (kwargs["case_sensitive"]? || AnyValue.new(false)).raw == true
    result = [] of AnyValue
    seen = {} of String => AnyValue
    unhashable = [] of AnyValue
    src = begin
      to_iterable(v)
    rescue
      next AnyValue.new(GeneratorValue.new([] of AnyValue, "object is not iterable"))
    end
    src.each do |item|
      key = attr ? (get_attr(item, attr) || AnyValue.new(c.undefined)) : item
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
      elsif !unhashable.any? { |existing| values_equal(existing, key) }
        unhashable << key
        result << item
      end
    end
    AnyValue.new(GeneratorValue.new(result))
  end
  register_filter("min") do |v, _args, kwargs, c|
    attr = kwargs["attribute"]?.try(&.raw.as?(String))
    case_sensitive = (kwargs["case_sensitive"]? || AnyValue.new(false)).raw == true
    extreme(to_iterable(v), attr, case_sensitive, false, c.undefined) ||
      empty_sequence_undefined(c, "No aggregated item, sequence was empty.")
  end
  register_filter("max") do |v, _args, kwargs, c|
    attr = kwargs["attribute"]?.try(&.raw.as?(String))
    case_sensitive = (kwargs["case_sensitive"]? || AnyValue.new(false)).raw == true
    extreme(to_iterable(v), attr, case_sensitive, true, c.undefined) ||
      empty_sequence_undefined(c, "No aggregated item, sequence was empty.")
  end

  private def self.extreme(items : Array(AnyValue), attr : String?, case_sensitive : Bool, choose_max : Bool,
                           undefined : Undefined = Undefined.new) : AnyValue?
    return if items.empty?
    best = items[0]
    best_key = sort_key(attr ? (get_attr(best, attr) || AnyValue.new(undefined)) : best, case_sensitive)
    items.each_with_index do |item, index|
      next if index == 0
      key = sort_key(attr ? (get_attr(item, attr) || AnyValue.new(undefined)) : item, case_sensitive)
      comparison = compare_values(key, best_key)
      if (choose_max && comparison >= 0) || (!choose_max && comparison <= 0)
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

  private def self.stable_sort(items : Array(AnyValue), &cmp : (AnyValue, AnyValue -> Int32)) : Array(AnyValue)
    decorated = items.map_with_index { |item, i| {item, i} }
    decorated.sort! do |a, b|
      c = cmp.call(a[0], b[0])
      c == 0 ? a[1] <=> b[1] : c
    end
    decorated.map(&.[0])
  end

  register_filter("sort") do |v, _args, kwargs, c|
    attr = kwargs["attribute"]?.try(&.raw.as?(String))
    reverse = (kwargs["reverse"]? || AnyValue.new(false)).raw == true
    case_sensitive = (kwargs["case_sensitive"]? || AnyValue.new(false)).raw == true
    items = to_iterable(v)
    decorated = items.map_with_index do |item, index|
      key = sort_key(attr ? (get_attr(item, attr) || AnyValue.new(c.undefined)) : item, case_sensitive)
      {item, key, index}
    end
    decorated.sort! do |a, b|
      comparison = compare_values(a[1], b[1])
      comparison == 0 ? a[2] <=> b[2] : comparison
    end
    sorted = decorated.map(&.[0])
    sorted.reverse! if reverse
    AnyValue.new(sorted)
  end

  register_filter("sum") do |v, args, kwargs, c|
    attr = kwargs["attribute"]?.try(&.raw.as?(String))
    items = to_iterable(v)
    if attr
      items = items.map { |i| get_attr(i, attr) || AnyValue.new(c.undefined) }
    end
    start = (kwargs["start"]? || args[0]? || AnyValue.new(0i64)).raw
    AnyValue.new(items.reduce(start) { |acc, item| numeric_add(acc, item.raw) })
  end
  register_filter("abs") do |v, _a, _k, _c|
    case raw = v.raw
    when Int64       then AnyValue.new(raw.abs)
    when BigIntValue then AnyValue.new(raw.absolute)
    when Float64     then AnyValue.new(raw.abs)
    when true        then AnyValue.new(1i64)
    when false       then AnyValue.new(0i64)
    else                  raise TemplateError.new("abs expects a number", 0)
    end
  end
  register_filter("round") do |v, args, kwargs, _c|
    p_raw = args[0]?.try(&.raw) || kwargs["precision"]?.try(&.raw)
    precision = if p_raw.nil?
                  0i64
                else
                  (p_raw.as?(Int64) || (p_raw.as?(Bool).try { |b| b ? 1i64 : 0i64 }) ||
                    (p_raw.as?(BigIntValue).try { |n| n.negative? ? -20i64 : 20i64 }) ||
                    (s = p_raw.as?(String); s && big_int_string?(s) ? (s.starts_with?('-') ? -20i64 : 20i64) : nil) ||
                    raise(TemplateError.new("round() cannot interpret the precision", 0))).to_i64
                end
    if iv = v.raw.as?(Int64) || v.raw.as?(BigIntValue)
      # python round(int, n) returns an int; n >= 0 leaves it unchanged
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
      method = kwargs["method"]?.try(&.raw.as?(String)) || args[1]?.try(&.raw.as?(String)) || "common"
      x = v.raw.as?(Float64) || raise TemplateError.new("round expects a number", 0)
      result = case method
               when "ceil"  then (x * 10.0 ** precision).ceil / 10.0 ** precision
               when "floor" then (x * 10.0 ** precision).floor / 10.0 ** precision
               else
                 if precision >= 0
                   sprintf("%.*f", precision, x).to_f64
                 else
                   factor = 10.0 ** (-precision)
                   (sprintf("%.0f", x / factor).to_f64 * factor)
                 end
               end
      AnyValue.new(result)
    end
  end
  register_filter("replace") do |v, args, kwargs, _c|
    s = stringify(v)
    old_arg = args[0]? || kwargs["old"]?
    raise TemplateError.new("do_replace() missing 1 required positional argument: 'old'", 0, kind: ErrorKind::Type) unless old_arg
    new_arg = args[1]? || kwargs["new"]?
    raise TemplateError.new("do_replace() missing 1 required positional argument: 'new'", 0, kind: ErrorKind::Type) unless new_arg
    old = stringify(old_arg)
    new = stringify(new_arg)
    count = Int64::MAX
    if count_arg = args[2]? || kwargs["count"]?
      case raw_count = count_arg.raw
      when Nil
        count = Int64::MAX
      when Bool
        count = raw_count ? 1i64 : 0i64
      when Int64
        count = raw_count < 0 ? Int64::MAX : raw_count
      when BigIntValue
        count = raw_count.negative? ? Int64::MAX : (raw_count.value.to_i64? || Int64::MAX)
      else
        raise TemplateError.new("'#{KrikriJinja.type_label(count_arg)}' object cannot be interpreted as an integer", 0, kind: ErrorKind::Type)
      end
    end
    AnyValue.new(replace_limited(s, old, new, count))
  end
  register_filter("truncate") do |v, args, kwargs, _c|
    length_raw = if a0 = args[0]?
                   a0.raw
                 elsif kl = kwargs["length"]?
                   kl.raw
                 else
                   255i64
                 end
    end_raw = if a2 = args[2]?
                a2.raw
              elsif ke = kwargs["end"]?
                ke.raw
              else
                nil
              end
    end_str = end_raw.as?(String) || "..."
    end_len = case r = end_raw
              when nil        then 3i64
              when String     then r.size.to_i64
              when Array      then r.size.to_i64
              when Hash       then r.size.to_i64
              when TupleValue then r.items.size.to_i64
              else                 raise TemplateError.new("object of type '#{r}' has no len()", 0)
              end
    leeway = (args[3]?.try(&.raw.as?(Int64)) || kwargs["leeway"]?.try(&.raw.as?(Int64)) || 5i64)
    case length_raw
    when Int64
      raise TemplateError.new("expected length >= #{end_len}, got #{length_raw}", 0) if length_raw < end_len
    when Float64
      raise TemplateError.new("expected length >= #{end_len}, got #{format_float(length_raw)}", 0) if length_raw < end_len
    else
      raise TemplateError.new("'>=' not supported between instances of 'int' and 'X'", 0)
    end
    if v.raw.is_a?(Undefined)
      next AnyValue.new("")
    end
    body = case r = v.raw
           when String then r
           when Markup then r.value
           else             nil
           end
    vlen = if body
             body.size.to_i64
           else
             case r = v.raw
             when Array      then r.size.to_i64
             when Hash       then r.size.to_i64
             when TupleValue then r.items.size.to_i64
             else                 raise TemplateError.new("object of type '#{r}' has no len()", 0)
             end
           end
    s = body || stringify(v)
    killwords = truthy?(args[1]? || AnyValue.new(false)) || truthy?(kwargs["killwords"]? || AnyValue.new(false))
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
    raise TemplateError.new("unsupported operand type(s) for +=: 'int' and 'str'", 0) unless v.raw.is_a?(String) || v.raw.is_a?(Markup)
    amount = (args[0]?.try(&.raw.as?(Int64)) || kwargs["width"]?.try(&.raw.as?(Int64)))
    if args[0]? && amount.nil?
      raise TemplateError.new("can't multiply sequence by non-int of type '#{args[0].raw.class}'", 0) unless args[0].raw.is_a?(String)
      next v if v.raw.is_a?(Markup)
      next AnyValue.new(stringify(v))
    end
    amount ||= 4i64
    first = (kwargs["first"]? || kwargs["indentfirst"]? || AnyValue.new(false)).raw == true || args[1]?.try(&.raw) == true
    blank = (kwargs["blank"]? || args[2]? || AnyValue.new(false)).raw == true
    if amount <= 0
      AnyValue.new(stringify(v))
    else
      prefix = first ? " " * amount : ""
      lines = stringify(v).split('\n')
      lines_out = [prefix + lines[0]]
      lines_out.concat(lines[1..].map { |l| (!blank && l.empty?) ? l : (" " * amount) + l })
      AnyValue.new(lines_out.join('\n'))
    end
  end
  register_filter("striptags") do |v, _a, _k, _c|
    s = stringify(v).gsub(/<[^>]*>/, "").gsub(/\s+/, " ").strip
    s = s.gsub(/&#(\d+);/) { $1.to_i.chr.to_s }
      .gsub(/&#x([0-9a-fA-F]+);/) { $1.to_i(16).chr.to_s }
      .gsub("&lt;", "<").gsub("&gt;", ">").gsub("&quot;", "\"")
      .gsub("&#39;", "'").gsub("&nbsp;", " ").gsub("&amp;", "&")
    AnyValue.new(s)
  end
  register_filter("urlencode") do |v, _a, kwargs, _c|
    raise TemplateError.new("do_urlencode() got an unexpected keyword argument '#{kwargs.first_key}'", 0) unless kwargs.empty?
    case raw = v.raw
    when String then AnyValue.new(KrikriJinja.percent_encode(raw, "/"))
    when Hash
      AnyValue.new(raw.map { |k, x| "#{KrikriJinja.quote_plus(k.to_s)}=#{KrikriJinja.quote_plus(KrikriJinja.stringify(x))}" }.join("&"))
    when Array
      parts = raw.map do |item|
        pair = item.raw.as?(Array) || item.raw.as?(TupleValue).try(&.items) ||
               raise TemplateError.new("too many values to unpack", 0)
        raise TemplateError.new("too many values to unpack", 0) unless pair.size == 2
        "#{KrikriJinja.quote_plus(KrikriJinja.stringify(pair[0]))}=#{KrikriJinja.quote_plus(KrikriJinja.stringify(pair[1]))}"
      end
      AnyValue.new(parts.join("&"))
    when TupleValue
      raise TemplateError.new("too many values to unpack", 0) unless raw.items.size == 2
      AnyValue.new("#{KrikriJinja.quote_plus(KrikriJinja.stringify(raw.items[0]))}=#{KrikriJinja.quote_plus(KrikriJinja.stringify(raw.items[1]))}")
    else AnyValue.new(KrikriJinja.percent_encode(stringify(v)))
    end
  end
  register_filter("items") do |v, _a, _k, _c|
    raw = v.raw
    unless raw.is_a?(Hash)
      raise TemplateError.new("items expects a mapping", 0)
    end
    AnyValue.new(raw.map { |k, x| AnyValue.new(TupleValue.new([AnyValue.new(k), x])) })
  end
  register_filter("map") do |v, args, kwargs, c|
    attr = kwargs["attribute"]?
    attr_s = attr ? (attr.raw.is_a?(String) ? attr.raw.as(String) : stringify(attr)) : nil
    result = if attr_s
               default = kwargs["default"]? || AnyValue.new(nil)
               has_default = !default.raw.nil? && !default.raw.is_a?(Undefined)
               to_iterable(v).map do |item|
                 found = get_attr(item, attr_s)
                 if found.nil? || found.raw.is_a?(Undefined)
                   has_default ? default : AnyValue.new(c.undefined)
                 else
                   found
                 end
               end
             elsif tname = kwargs["test"]?.try(&.raw.as?(String))
               t = c.test(tname)
               raise TemplateError.new("unknown test #{tname.inspect} in map", 0) unless t
               extra = args
               to_iterable(v).select { |item| t.call(item, extra, kwargs, c) }
             else
               fname = args[0]?.try(&.raw.as?(String))
               raise TemplateError.new("map requires a filter argument", 0) unless fname
               f = c.filter(fname)
               raise TemplateError.new("unknown filter #{fname.inspect} in map", 0) unless f
               inner_kwargs = kwargs.reject("attribute", "default", "test", "filter")
               if !inner_kwargs.empty? && !KWARG_FILTERS.includes?(fname)
                 raise TemplateError.new("#{fname}() got an unexpected keyword argument", 0)
               end
               positional_args = args.size > 1 ? args[1..] : [] of AnyValue
               max_args = MAX_POSITIONAL[fname]?
               if max_args && positional_args.size > max_args
                 raise TemplateError.new("#{fname}() takes at most #{max_args} positional argument(s)", 0)
               end
               to_iterable(v).map { |item| f.call(item, positional_args, inner_kwargs, c) }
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
    attr = args[0]?.try(&.raw.as?(String)) || raise TemplateError.new("groupby requires an attribute", 0)
    case_sensitive = (kwargs["case_sensitive"]? || AnyValue.new(false)).raw == true
    groups = [] of Tuple(AnyValue, String, Array(AnyValue))
    group_index = {} of String => Int32
    sorted_items = stable_sort(to_iterable(v)) do |a, b|
      compare_values(get_attr(a, attr) || kwargs["default"]? || AnyValue.new(c.undefined),
        get_attr(b, attr) || kwargs["default"]? || AnyValue.new(c.undefined))
    end
    sorted_items.each do |item|
      key = get_attr(item, attr) || kwargs["default"]? || AnyValue.new(c.undefined)
      gkey = !case_sensitive && key.raw.is_a?(String) ? key.raw.as(String).downcase : stringify(key)
      if (gi = group_index[gkey]?)
        groups[gi][2] << item
      else
        group_index[gkey] = groups.size
        groups << {key, gkey, [item]}
      end
    end
    # Real Jinja2 3.x's do_groupby yields _GroupTuple namedtuples
    # (fields grouper/list) - json.dumps (debug:/tojson) serializes them
    # as ARRAYS and item.0/item.1 indexing works; a {grouper: ..., list:
    # ...} hash renders as an object and breaks both.
    grouped = groups.map do |k, _ck, items|
      AnyValue.new([k, AnyValue.new(items)])
    end
    sorted_groups = stable_sort(grouped) do |a, b|
      ka = a.raw.as(Array)[0]
      kb = b.raw.as(Array)[0]
      compare_values(ka, kb)
    end
    AnyValue.new(sorted_groups)
  end
  register_filter("batch") do |v, args, _k, _c|
    size = args[0]?.try(&.raw.as?(Int64)) || raise TemplateError.new("batch requires a size", 0)
    fill_with = args[1]?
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
    a0 = args[0]? || raise TemplateError.new("slice requires a count", 0)
    count = a0.raw.as?(Int64)
    # python defers count problems until the generator is consumed
    unless count
      begin
        count = length_of(a0)
      rescue
        fill_with = args[1]? || kwargs["fill_with"]?
        next fill_with ? AnyValue.new([] of AnyValue) : AnyValue.new(GeneratorValue.new([] of AnyValue, "slice: count must be an integer"))
      end
    end
    if count <= 0
      next AnyValue.new(GeneratorValue.new([] of AnyValue, "integer division or modulo by zero"))
    end
    fill_with = args[1]? || kwargs["fill_with"]?
    begin
      items = to_iterable(v)
    rescue
      next AnyValue.new(GeneratorValue.new([] of AnyValue, "object of type '#{v.raw.class}' is not iterable"))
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
  register_filter("attr") do |v, args, _k, c|
    name = args[0]?.try(&.raw.as?(String)) || raise TemplateError.new("attr requires a name", 0)
    if v.raw.is_a?(Hash) || v.raw.is_a?(Undefined)
      if raw = v.raw
        raise TemplateError.new(KrikriJinja.undefined_message(raw.as(Undefined)), 0, kind: ErrorKind::Undefined) if raw.is_a?(Undefined) && raw.as(Undefined).strict?
      end
      AnyValue.new(c.undefined)
    else
      get_attr(v, name) || AnyValue.new(c.undefined)
    end
  end
  register_filter("tojson") do |v, _a, kwargs, _c|
    indent = kwargs["indent"]?.try(&.raw.as?(Int64))
    AnyValue.new(to_json_value(v, indent))
  end
  register_filter("format") do |v, args, kwargs, _c|
    # Jinja2's do_format: mixing the two forms is its own FilterArgumentError,
    # otherwise the operand is `kwargs or args` - keyword arguments form the
    # MAPPING operand, positional arguments a tuple.
    if !args.empty? && !kwargs.empty?
      raise TemplateError.new("can't handle positional and keyword arguments at the same time", 0)
    end
    if kwargs.empty?
      AnyValue.new(KrikriJinja.py_format(stringify(v), args))
    else
      AnyValue.new(KrikriJinja.py_format(stringify(v), [AnyValue.new(kwargs.dup)], false))
    end
  end
  register_filter("xmlattr") do |v, _a, _k, _c|
    raw = v.raw
    raise TemplateError.new("xmlattr is not supported", 0) unless raw.is_a?(Hash)
    AnyValue.new(raw.map { |k, x| "#{k}=\"#{escape_html(x.to_s)}\"" }.join(" "))
  end
  register_filter("wordwrap") do |v, args, kwargs, _c|
    width = (args[0]?.try(&.raw.as?(Int64)) || kwargs["width"]?.try(&.raw.as?(Int64)) || 79i64)
    break_long = (kwargs["break_long_words"]? || args[1]? || AnyValue.new(true)).raw != false
    wrapstring = kwargs["wrapstring"]?.try(&.raw.as?(String)) || args[2]?.try(&.raw.as?(String)) || "\n"
    raise TemplateError.new("invalid width #{width} (must be > 0)", 0) unless width > 0
    result = stringify(v).split('\n').map do |line|
      words = line.split(' ')
      out_buf = [] of String
      cur = ""
      words.each do |w|
        if cur.empty?
          if !break_long
            cur = w
          elsif break_long && w.size > width
            # break the long word into width-sized chunks
            while w.size > width
              out_buf << w[0, width]
              w = w[width..]
            end
            cur = w
          else
            cur = w
          end
        elsif cur.size + 1 + w.size <= width
          cur += " " + w
        elsif !break_long
          out_buf << cur unless cur.empty?
          cur = w
        elsif break_long && w.size > width
          space_left = width - cur.size - 1
          if space_left > 0
            cur += " " + w[0, space_left]
            out_buf << cur
            w = w[space_left..]
          else
            out_buf << cur
          end
          while w.size > width
            out_buf << w[0, width]
            w = w[width..]
          end
          cur = w
        else
          out_buf << cur
          cur = w
        end
      end
      out_buf << cur unless cur.empty?
      out_buf.join(wrapstring)
    end
    AnyValue.new(result.join(wrapstring))
  end

  register_filter("dictsort") do |v, _args, kwargs, _c|
    raw = v.raw
    raise TemplateError.new("dictsort expects a mapping", 0) unless raw.is_a?(Hash)
    by = kwargs["by"]?.try(&.raw.as?(String)) || "key"
    reverse = (kwargs["reverse"]? || AnyValue.new(false)).raw == true
    case_sensitive = (kwargs["case_sensitive"]? || AnyValue.new(false)).raw == true
    entries = raw.map { |k, x| AnyValue.new(TupleValue.new([KrikriJinja.decode_key(k), x])) }
    entries.sort! do |a, b|
      ka = a.raw.as(TupleValue).items[0]
      kb = b.raw.as(TupleValue).items[0]
      if by == "value"
        ka = a.raw.as(TupleValue).items[1]
        kb = b.raw.as(TupleValue).items[1]
      end
      ka = sort_key(ka, case_sensitive) unless ka.raw.is_a?(Int64) || ka.raw.is_a?(Float64)
      kb = sort_key(kb, case_sensitive) unless kb.raw.is_a?(Int64) || kb.raw.is_a?(Float64)
      cmp = begin
        compare_values(ka, kb)
      rescue TemplateError
        (case_sensitive ? stringify(ka) : stringify(ka).downcase) <=>
        (case_sensitive ? stringify(kb) : stringify(kb).downcase)
      end
      reverse ? -(cmp) : cmp
    end
    AnyValue.new(entries)
  end
  register_filter("filesizeformat") do |v, args, kwargs, _c|
    binary = (kwargs["binary"]? || args[0]? || AnyValue.new(false)).raw == true
    bytes = v.raw.as?(Int64) || v.raw.as?(Float64).try(&.to_i64) ||
            (v.raw.is_a?(Bool) ? (v.raw.as(Bool) ? 1i64 : 0i64) : nil) ||
            v.raw.as?(BigIntValue) ||
            (s = v.raw.as?(String); s && big_int_string?(s) ? s : nil) ||
            raise TemplateError.new("filesizeformat expects a number", 0)
    base = binary ? 1024i64 : 1000i64
    prefixes = binary ? ["KiB", "MiB", "GiB", "TiB", "PiB", "EiB", "ZiB", "YiB"] : ["kB", "MB", "GB", "TB", "PB", "EB", "ZB", "YB"]
    AnyValue.new(KrikriJinja.filesizeformat(bytes, base, prefixes, binary))
  end
  register_filter("format") do |v, args, kwargs, _c|
    # Jinja2's do_format: mixing the two forms is its own FilterArgumentError,
    # otherwise the operand is `kwargs or args` - keyword arguments form the
    # MAPPING operand, positional arguments a tuple.
    if !args.empty? && !kwargs.empty?
      raise TemplateError.new("can't handle positional and keyword arguments at the same time", 0)
    end
    if kwargs.empty?
      AnyValue.new(KrikriJinja.py_format(stringify(v), args))
    else
      AnyValue.new(KrikriJinja.py_format(stringify(v), [AnyValue.new(kwargs.dup)], false))
    end
  end
  register_filter("center") do |v, args, kwargs, _c|
    raise TemplateError.new("center() takes at most 1 positional argument(s)", 0) if args.size > 1
    width_raw = args[0]?.try(&.raw) || kwargs["width"]?.try(&.raw) || 80i64
    width = width_raw.as?(Int64) || (width_raw.as?(Bool).try { |b| b ? 1i64 : 0i64 }) ||
            raise TemplateError.new("object cannot be interpreted as an integer", 0)
    s = stringify(v)
    pad = width - s.size
    result = if pad <= 0
               s
             else
               # python str.center: left = pad // 2 + (pad & width & 1)
               left = pad // 2 + ((pad & width) & 1)
               (" " * left) + s + (" " * (pad - left))
             end
    AnyValue.new(result)
  end
  register_filter("pprint") { |v, _a, _k, _c| AnyValue.new(stringify(v)) }
  register_filter("urlize") do |v, _args, kwargs, _c|
    text = stringify(v)
    rel_arg = kwargs["rel"]?
    rel = if rel_arg
            rel_arg.raw.as?(String) || raise TemplateError.new("urlize rel must be a string", 0)
          else
            "noopener"
          end
    rel = rel.empty? ? rel : "#{rel} noopener" if rel_arg
    target = kwargs["target"]?.try(&.raw.as?(String))
    target_attr = target && !target.empty? ? " target=\"#{target}\"" : ""
    email_re = /^[\w.+-]+@[\w-]+(?:\.[\w-]+)+$/
    pieces = text.split(/(\s+)/)
    rendered = pieces.map do |word|
      if word.match(/^\s*$/) || word.empty?
        word
      else
        token = word
        trail = ""
        while !token.empty? && ".,;:!?)]}'\"".includes?(token[-1])
          trail = "#{token[-1]}#{trail}"
          token = token[0...-1]
        end
        href : String? = nil
        if token.starts_with?("http://") || token.starts_with?("https://")
          href = token
        elsif token.downcase.starts_with?("http://") || token.downcase.starts_with?("https://")
          href = "https://#{token}"
        elsif token.starts_with?("www.")
          href = "https://#{token}"
        end
        if href
          %(<a href="#{KrikriJinja.escape_html(href.not_nil!)}" rel="#{KrikriJinja.escape_html(rel)}"#{target_attr}>#{KrikriJinja.escape_html(token)}</a>#{KrikriJinja.escape_html(trail)})
        elsif email_re.matches?(token)
          %(<a href="mailto:#{KrikriJinja.escape_html(token)}"#{target_attr}>#{KrikriJinja.escape_html(token)}</a>#{KrikriJinja.escape_html(trail)})
        else
          KrikriJinja.escape_html(word)
        end
      end
    end.join
    AnyValue.new(Markup.new(rendered))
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

    numbers = [] of Int64
    values.each do |value|
      case raw = value.raw
      when Int64 then numbers << raw
      when Bool  then numbers << (raw ? 1i64 : 0i64)
      else
        raise TemplateError.new("'#{raw.class}' object cannot be interpreted as an integer", 0, kind: ErrorKind::Type)
      end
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
      random_integer(args, kwargs)
    else
      unless args.empty?
        raise TemplateError.new("random sequence selection does not accept range arguments", 0, kind: ErrorKind::Type)
      end
      random_sequence(v, kwargs, c)
    end
  end

  # Filters that accept keyword arguments in real Jinja2; map/filter passing
  # must raise for any others (Python raises TypeError instead).
  KWARG_FILTERS = %w[default dictsort filesizeformat float indent int join map
    max min reject rejectattr replace round select selectattr
    slice sort sum tojson trim truncate unique urlencode
    wordwrap groupby batch urlize wordcount format random]

  # Strict positional arity for filters python raises on when over-called.
  MAX_POSITIONAL = {"center" => 1, "trim" => 1, "indent" => 2, "round" => 2,
                    "batch" => 2, "slice" => 2, "join" => 1, "int" => 2,
                    "float" => 1, "default" => 2, "truncate" => 4,
                    "wordwrap" => 2, "filesizeformat" => 1, "sum" => 2}

  private def self.test_select(v, args, kwargs, ctx, keep : Bool) : Array(AnyValue)
    fname = args[0]?.try(&.raw.as?(String))
    if fname.nil?
      return to_iterable(v).select { |item| truthy?(item) == keep }
    end
    test = ctx.test(fname)
    raise TemplateError.new("unknown test #{fname.inspect}", 0) unless test
    rest = args.size > 1 ? args[1..] : [] of AnyValue
    to_iterable(v).select do |item|
      result = test.call(item, rest, kwargs, ctx)
      keep ? result : !result
    end
  end

  private def self.attr_select(v, args, kwargs, ctx, keep : Bool) : Array(AnyValue)
    attr = args[0]?.try(&.raw.as?(String)) || raise TemplateError.new("selectattr/rejectattr requires an attribute", 0)
    fname = args[1]?.try(&.raw.as?(String)) || kwargs["test"]?.try(&.raw.as?(String))
    items = to_iterable(v)
    if fname
      test = ctx.test(fname)
      raise TemplateError.new("unknown test #{fname.inspect}", 0) unless test
      rest = args.size > 2 ? args[2..] : [] of AnyValue
      items.select do |item|
        val = get_attr(item, attr) || AnyValue.new(ctx.undefined)
        result = test.call(val, rest, kwargs, ctx)
        keep ? result : !result
      end
    else
      items.select do |item|
        val = get_attr(item, attr) || AnyValue.new(ctx.undefined)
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

  # python str.istitle: each cased word starts upper, continues lower
  def self.istitle_check(s : String) : Bool
    prev_cased = false
    ok = true
    s.each_char do |ch|
      if ch.ascii_letter?
        if prev_cased
          ok = false unless ch.lowercase?
        else
          ok = false unless ch.uppercase?
        end
        prev_cased = true
      else
        prev_cased = false
      end
      break unless ok
    end
    ok
  end

  def self.length_of(v : AnyValue) : Int64
    case raw = v.raw
    when String      then raw.size.to_i64
    when BigIntValue then raise TemplateError.new("object of type Int has no length", 0)
    when Array       then raw.size.to_i64
    when Hash        then raw.size.to_i64
    when TupleValue  then raw.items.size.to_i64
    when Markup      then raw.value.size.to_i64
    when Undefined
      raise TemplateError.new(KrikriJinja.undefined_message(raw), 0, kind: ErrorKind::Undefined) if raw.strict?
      0i64
    else raise TemplateError.new("object of type #{raw.class} has no length", 0)
    end
  end

  def self.to_iterable(v : AnyValue) : Array(AnyValue)
    case raw = v.raw
    when Array          then raw
    when GeneratorValue then raw.materialize
    when String         then raw.chars.map { |c| AnyValue.new(c.to_s) }
    when BigIntValue    then raise TemplateError.new("'int' object is not iterable", 0)
    when Markup         then raw.value.chars.map { |c| AnyValue.new(c.to_s) }
    when TupleValue     then raw.items
    when Hash           then raw.keys.map { |k| KrikriJinja.decode_key(k) }
    when Undefined
      raise TemplateError.new(KrikriJinja.undefined_message(raw), 0, kind: ErrorKind::Undefined) if raw.strict?
      [] of AnyValue
    else raise TemplateError.new("#{raw.class} object is not iterable", 0)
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
      return if s.empty? || !(base == 0 || (2..36).includes?(base))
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
      # Python falls back to int(float(value)) (base ignored, and an
      # infinity/nan raises OverflowError, answered with the default).
      f = s.to_f64?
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
    case v
    when Int64       then v.to_f64
    when BigIntValue then v.to_f64
    when Bool        then v ? 1.0 : 0.0
    when Float64     then v
    when String
      v.strip.empty? ? nil : v.strip.to_f64?
    else nil
    end
  end

  private def self.digit_string_v(v : AnyV) : String?
    case v
    when Int64       then (v >= 0 ? v.to_s : nil)
    when BigIntValue then v.negative? ? nil : v.value
    else                  nil
    end
  end

  private def self.numeric_add(a : AnyV, b : AnyV) : AnyV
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
    x = a.as?(Int64) || a.as?(Float64) || (a.is_a?(Bool) ? (a ? 1i64 : 0i64) : nil)
    y = b.as?(Int64) || b.as?(Float64) || (b.is_a?(Bool) ? (b ? 1i64 : 0i64) : nil)
    if x && y
      if x.is_a?(Int64) && y.is_a?(Int64)
        if (x > 0 && y > 0 && x > Int64::MAX - y) || (x < 0 && y < 0 && x < Int64::MIN - y)
          return KrikriJinja.norm_decimal(KrikriJinja.big_add(x.to_s, y.to_s))
        end
        return x + y
      end
      return x.to_f64 + y.to_f64
    end
    raise TemplateError.new("unsupported operand type(s) for +", 0)
  end

  # Bound string methods (Python str.*), callable from templates.
  private def self.string_method(s : String, name : String) : AnyValue # ameba:disable Metrics/CyclomaticComplexity
    impl = case name
           when "replace"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               old = stringify(args[0])
               new = stringify(args[1]? || AnyValue.new(""))
               if count = args[2]?.try(&.raw.as?(Int64))
                 AnyValue.new(KrikriJinja.replace_limited(s, old, new, count))
               else
                 AnyValue.new(s.gsub(old, new))
               end
             end
           when "split", "rsplit"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               sep = args[0]?.try(&.raw.as?(String))
               raise TemplateError.new("empty separator", 0) if sep == ""
               parts = if sep.nil?
                         s.split(/[ \t\r\n]+/).reject(&.empty?)
                       elsif name == "rsplit"
                         # no native rsplit with maxsplit; approximate for maxsplit<=0
                         s.split(sep)
                       else
                         s.split(sep)
                       end
               maxsplit = args[1]?.try(&.raw.as?(Int64))
               if maxsplit && maxsplit >= 0 && sep && !sep.empty?
                 if name == "split"
                   parts = s.split(sep, (maxsplit + 1).to_i32)
                 else
                   # rsplit: split from the right, keeping left part whole
                   pieces = s.split(sep)
                   if pieces.size > maxsplit + 1
                     head = pieces[0...(pieces.size - maxsplit)].join(sep)
                     parts = [head] + pieces[(pieces.size - maxsplit)..]
                   end
                 end
               end
               AnyValue.new(parts.map { |p| AnyValue.new(p) })
             end
           when "startswith", "endswith"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               prefix = stringify(args[0])
               ok = name == "startswith" ? s.starts_with?(prefix) : s.ends_with?(prefix)
               AnyValue.new(ok)
             end
           when "strip", "lstrip", "rstrip"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               chars = args[0]?.try(&.raw.as?(String)) || " \t\r\n"
               r = case name
                   when "strip"  then s.strip(chars)
                   when "lstrip" then s.lstrip(chars)
                   else               s.rstrip(chars)
                   end
               AnyValue.new(r)
             end
           when "count"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               sub = stringify(args[0])
               start = args[1]?.try(&.raw.as?(Int64)) || 0i64
               stop = args[2]?.try(&.raw.as?(Int64)) || s.size.to_i64
               region = s[(start < 0 ? s.size + start : start)..(stop < 0 ? s.size + stop - 1 : stop - 1)].to_s
               if sub.empty?
                 n = region.size + 1
               else
                 n = 0
                 pos = 0
                 while (idx = region.index(sub, pos))
                   n += 1
                   pos = idx + sub.size
                 end
               end
               AnyValue.new(n.to_i64)
             end
           when "find", "index", "rfind"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               sub = stringify(args[0])
               start = args[1]?.try(&.raw.as?(Int64)) || 0i64
               stop = args[2]?.try(&.raw.as?(Int64)) || s.size.to_i64
               lo = (start < 0 ? s.size + start : start).clamp(0, s.size)
               hi = (stop < 0 ? s.size + stop : stop).clamp(0, s.size)
               region = lo <= hi ? s[lo...hi] : ""
               pos = name == "rfind" ? region.rindex(sub) : region.index(sub)
               offset = (start < 0 ? s.size + start : start)
               if name == "index"
                 raise TemplateError.new("substring not found", 0) unless pos
               end
               AnyValue.new(pos ? (offset + pos).to_i64 : -1i64)
             end
           when "join"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               items = to_iterable(args[0]? || AnyValue.new(nil))
               AnyValue.new(items.map { |i| stringify(i) }.join(s))
             end
           when "zfill"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               width = args[0]?.try(&.raw.as?(Int64)) || 0i64
               sign = s.starts_with?("-") ? "-" : (s.starts_with?("+") ? "+" : "")
               digits = s.lstrip('-').lstrip('+')
               AnyValue.new(sign + digits.rjust(width - sign.size, '0'))
             end
           when "ljust", "rjust"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               width = args[0]?.try(&.raw.as?(Int64)) || 0i64
               fill = args[1]?.try(&.raw.as?(String)) || " "
               raise TemplateError.new("The fill character must be exactly one character long", 0) if fill.size > 1
               fc = fill.empty? ? ' ' : fill[0]
               name == "ljust" ? AnyValue.new(s.ljust(width, fc)) : AnyValue.new(s.rjust(width, fc))
             end
           when "partition", "rpartition"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               sep = stringify(args[0])
               raise TemplateError.new("empty separator", 0) if sep.empty?
               parts = if name == "partition"
                         idx = s.index(sep)
                         idx ? [s[0, idx], sep, s[(idx + sep.size)..]] : [s, "", ""]
                       else
                         idx = s.rindex(sep)
                         idx ? [s[0, idx], sep, s[(idx + sep.size)..]] : ["", "", s]
                       end
               AnyValue.new(TupleValue.new(parts.map { |p| AnyValue.new(p) }))
             end
           when "splitlines"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               keepends = args[0]?.try(&.raw) == true
               if s.empty?
                 AnyValue.new([] of AnyValue)
               else
                 lines = [] of String
                 start = 0
                 i = 0
                 while i < s.size
                   if s[i] == '\r' || s[i] == '\n'
                     term = (s[i] == '\r' && s[i + 1]? == '\n') ? 2 : 1
                     lines << (keepends ? s[start..(i + term - 1)] : s[start...i])
                     i += term
                     start = i
                   else
                     i += 1
                   end
                 end
                 lines << s[start..] if start < s.size
                 AnyValue.new(lines.map { |l| AnyValue.new(l) })
               end
             end
           when "removeprefix", "removesuffix"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               affix = stringify(args[0])
               r = if name == "removeprefix"
                     s.starts_with?(affix) ? s[affix.size..] : s
                   else
                     s.ends_with?(affix) ? s[0, s.size - affix.size] : s
                   end
               AnyValue.new(r)
             end
           when "expandtabs"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               tabsize = args[0]?.try(&.raw.as?(Int64)) || 8i64
               if tabsize <= 0
                 AnyValue.new(s.gsub('\t', ""))
               else
                 col = 0i64
                 expanded = String.build do |io|
                   s.each_char do |ch|
                     if ch == '\t'
                       spaces = tabsize - (col % tabsize)
                       spaces.times { io << ' ' }
                       col += spaces
                     else
                       io << ch
                       col += 1
                     end
                   end
                 end
                 AnyValue.new(expanded)
               end
             end
           when "casefold"
             ->(_args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               AnyValue.new(s.downcase)
             end
           when "swapcase"
             ->(_args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               AnyValue.new(s.chars.map { |c| c.ascii_uppercase? ? c.downcase : c.upcase }.join)
             end
           when "isdigit"
             ->(_args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               AnyValue.new(!s.empty? && s.chars.all?(&.number?))
             end
           when "isalpha"
             ->(_args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               AnyValue.new(!s.empty? && s.chars.all?(&.letter?))
             end
           when "format"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               AnyValue.new(KrikriJinja.str_format(s, args))
             end
           when "center"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               width = args[0]?.try(&.raw.as?(Int64)) || 0i64
               fill = args[1]?.try(&.raw.as?(String)) || " "
               raise TemplateError.new("The fill character must be exactly one character long", 0) if fill.size > 1
               fc = fill.empty? ? ' ' : fill[0]
               rem = width - s.size
               if rem <= 0
                 AnyValue.new(s)
               else
                 # python: left = rem // 2 + (rem & width & 1)
                 left = rem // 2 + ((rem & width) & 1)
                 AnyValue.new((fc.to_s * left) + s + (fc.to_s * (rem - left)))
               end
             end
           when "islower"
             ->(_args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               letters = s.chars.select(&.ascii_letter?)
               AnyValue.new(letters.size > 0 && letters.all?(&.lowercase?))
             end
           when "isupper"
             ->(_args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               AnyValue.new(s.chars.count(&.ascii_letter?) > 0 && s.chars.select(&.ascii_letter?).all?(&.uppercase?))
             end
           when "istitle"
             ->(_args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               AnyValue.new(!s.empty? && s.chars.count(&.ascii_letter?) > 0 && istitle_check(s))
             end
           when "isspace"
             ->(_args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               AnyValue.new(!s.empty? && s.chars.all?(&.whitespace?))
             end
           when "isalnum"
             ->(_args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               AnyValue.new(!s.empty? && s.chars.all?(&.alphanumeric?))
             end
           when "title"
             ->(_args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               prev_alpha = false
               titled = String.build do |io|
                 s.each_char do |ch|
                   if ch.ascii_letter?
                     io << (prev_alpha ? ch.downcase : ch.upcase)
                     prev_alpha = true
                   else
                     io << ch
                     prev_alpha = false
                   end
                 end
               end
               AnyValue.new(titled)
             end
           else
             raise TemplateError.new("unknown method #{name}", 0)
           end
    AnyValue.new(KrikriJinja::SimpleCallable.new(name, &impl))
  end

  def self.get_attr(obj : AnyValue, name : String?) : AnyValue? # ameba:disable Metrics/CyclomaticComplexity
    return unless name
    case raw = obj.raw
    when HostObject then raw.get_attr(name)
    when Hash
      case name
      when "keys"
        AnyValue.new(KrikriJinja::SimpleCallable.new("keys") do |_a, _k, _c|
          AnyValue.new(raw.keys.map { |k| KrikriJinja.decode_key(k) })
        end)
      when "values"
        AnyValue.new(KrikriJinja::SimpleCallable.new("values") do |_a, _k, _c|
          AnyValue.new(raw.values)
        end)
      when "items"
        AnyValue.new(KrikriJinja::SimpleCallable.new("items") do |_a, _k, _c|
          AnyValue.new(raw.map { |k, x| AnyValue.new(TupleValue.new([KrikriJinja.decode_key(k), x])) })
        end)
      when "copy"
        AnyValue.new(KrikriJinja::SimpleCallable.new("copy") do |_a, _k, _c|
          AnyValue.new(raw.dup)
        end)
      when "update"
        # dict.update(other, **kwargs) mutates in place and returns None.
        AnyValue.new(KrikriJinja::SimpleCallable.new("update") do |args, kwargs, _c|
          if other = args[0]?
            case other_raw = other.raw
            when Hash then other_raw.each { |key, value| raw[key] = value }
            when Array
              other_raw.each do |pair|
                items = KrikriJinja.to_iterable(pair)
                raise TemplateError.new("dictionary update sequence element has length #{items.size}; 2 is required", 0) unless items.size == 2
                raw[KrikriJinja.dict_assign_key(raw, items[0])] = items[1]
              end
            else raise TemplateError.new("#{other_raw.class} object is not iterable", 0)
            end
          end
          kwargs.each { |key, value| raw[KrikriJinja.dict_key(AnyValue.new(key))] = value }
          AnyValue.new(nil)
        end)
      when "get"
        AnyValue.new(KrikriJinja::SimpleCallable.new("get") do |args, _k, _c|
          key = args[0]
          found = KrikriJinja.dict_lookup(raw, key)
          found || args[1]? || AnyValue.new(nil)
        end)
      when "pop"
        # dict.pop(key[, default]) removes and returns key's value. Python
        # raises KeyError when the key is missing and no default was given,
        # and its str() text is just the key's repr ("'missing'") - the
        # message ansible surfaces for a template render, not "KeyError: ..."
        # (verified against ansible-core 2.19.11 + Jinja2 3.1.6). Real
        # ansible's dicts are dict subclasses, so every .pop() call real
        # roles make works (mila.syslog_ng's sources.conf.j2 calls
        # dic.pop('comment'), krikri issue #791).
        AnyValue.new(KrikriJinja::SimpleCallable.new("pop") do |args, _k, _c|
          raise TemplateError.new("pop expected at least 1 argument, got 0", 0) if args.empty?
          raise TemplateError.new("pop expected at most 2 arguments, got #{args.size}", 0) if args.size > 2
          key = args[0]
          found_key = KrikriJinja.dict_lookup_key(raw, key)
          found = found_key ? raw[found_key]? : nil
          if found
            raw.delete(found_key.not_nil!)
            found
          elsif (default = args[1]?)
            default
          else
            raise TemplateError.new(KrikriJinja.stringify_repr(key), 0)
          end
        end)
      else raw[name]?
      end
    when LoopObject
      case name
      when "cycle"
        AnyValue.new(KrikriJinja::SimpleCallable.new("cycle") do |args, _k, _c|
          args[raw.index % args.size]
        end)
      when "changed"
        AnyValue.new(KrikriJinja::SimpleCallable.new("changed") do |args, _k, _c|
          current = args[0]?
          changed = raw.last_changed.nil? || !KrikriJinja.values_equal(raw.last_changed.not_nil!, current || AnyValue.new(nil))
          raw.last_changed = current
          AnyValue.new(changed)
        end)
      else
        raw.get(name)
      end
    when LoopCallable
      case name
      when "cycle"
        AnyValue.new(KrikriJinja::SimpleCallable.new("cycle") do |args, _k, _c|
          idx = raw.index % args.size
          args[idx]
        end)
      when "changed"
        AnyValue.new(KrikriJinja::SimpleCallable.new("changed") do |args, _k, _c|
          current = args[0]?
          changed = raw.last_changed.nil? || !KrikriJinja.values_equal(raw.last_changed.not_nil!, current || AnyValue.new(nil))
          raw.last_changed = current
          AnyValue.new(changed)
        end)
      else
        raw.get(name)
      end
    when Namespace then raw.data[name]?
    when Cycler
      case name
      when "next"
        AnyValue.new(KrikriJinja::SimpleCallable.new("next") { |_a, _k, _c| raw.next_item })
      when "reset"
        AnyValue.new(KrikriJinja::SimpleCallable.new("reset") { |_a, _k, _c| raw.reset })
      when "current"
        raw.current_value
      else nil
      end
    when TupleValue
      if raw.is_a?(TupleValue) && (idx = name.to_i64?)
        (0 <= idx < raw.items.size) ? raw.items[idx] : nil
      else
        nil
      end
    when Int64
      if name == "bit_length"
        AnyValue.new(KrikriJinja::SimpleCallable.new("bit_length") do |_a, _k, _c|
          AnyValue.new(raw.bit_length.to_i64)
        end)
      else
        nil
      end
    when Array, String
      case name
      when "grouper", "list"
        # Real Jinja2 3.x groupby yields _GroupTuple namedtuples - a pair
        # supporting BOTH .grouper/.list attribute access and tuple
        # indexing/serialization. The groupby filter emits a plain
        # 2-element array; resolving these two field names on a 2-element
        # array emulates the namedtuple (a plain list has no .grouper
        # attribute in real Jinja either - it renders as undefined - but
        # no real template does that).
        if raw.is_a?(Array) && raw.size == 2
          return raw[name == "grouper" ? 0 : 1]
        end
        nil
      when "upper"
        if raw.is_a?(String)
          val_up = AnyValue.new(raw.upcase)
          AnyValue.new(KrikriJinja::SimpleCallable.new("upper") do |_a, _k, _c|
            val_up.as(AnyValue)
          end)
        else
          nil
        end
      when "lower"
        if raw.is_a?(String)
          val_dn = AnyValue.new(raw.downcase)
          AnyValue.new(KrikriJinja::SimpleCallable.new("lower") do |_a, _k, _c|
            val_dn.as(AnyValue)
          end)
        else
          nil
        end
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
      when "append"
        if raw.is_a?(Array)
          AnyValue.new(KrikriJinja::SimpleCallable.new("append") do |args, _k, _c|
            raw << args[0]
            AnyValue.new(nil)
          end)
        else
          nil
        end
      when "items"
        if raw.is_a?(Hash)
          AnyValue.new(raw.map do |k, x|
            pair = Array(AnyValue).new(2)
            pair << AnyValue.new(k)
            pair << x
            AnyValue.new(pair)
          end)
        else
          nil
        end
      when "replace"
        raw.is_a?(String) ? string_method(raw, name) : nil
      when "index", "count", "extend", "insert", "pop", "remove", "reverse", "sort"
        # Python LIST methods real Jinja2 exposes through attribute access
        # (bilalcaliskan.zookeeper's zoo.cfg.j2 calls
        # groups['zookeepers'].index(inventory_hostname), round 5410000).
        # Real-wording probes: index(missing) -> TemplateError "'z' is not
        # in list" (Python's ValueError text); index/count take the value
        # (index also start/end slice bounds); extend/insert/pop/remove/
        # reverse/sort mutate in place and return None (sort with no
        # args - key= kwargs are not supported and raise).
        if raw.is_a?(String)
          string_method(raw, name)
        else
          array_method(raw, name)
        end
      when "split", "rsplit", "startswith", "endswith", "strip", "lstrip",
           "rstrip", "find", "join", "format", "zfill",
           "ljust", "rjust", "partition", "rpartition", "splitlines",
           "removeprefix", "removesuffix", "expandtabs", "casefold", "swapcase",
           "isdigit", "isalpha", "center", "rfind", "islower", "isupper",
           "istitle", "isspace", "isalnum", "title"
        raw.is_a?(String) ? string_method(raw, name) : nil
      when "keys"
        h = obj.raw.as?(Hash)
        if h
          keys = h.keys.map { |k| KrikriJinja.decode_key(k) }
          impl_keys = keys
          AnyValue.new(KrikriJinja::SimpleCallable.new("keys") do |_a, _k, _c|
            AnyValue.new(impl_keys)
          end)
        else
          nil
        end
      when "values"
        h2 = obj.raw.as?(Hash)
        if h2
          vals = h2.values
          impl_vals = vals
          AnyValue.new(KrikriJinja::SimpleCallable.new("values") do |_a, _k, _c|
            AnyValue.new(impl_vals)
          end)
        else
          nil
        end
      else nil
      end
    else nil
    end
  end

  # Python list methods behind Jinja attribute access (see the dispatch
  # arm in get_attr). Value equality is Jinja's own values_equal.
  private def self.array_method(a : Array(AnyValue), name : String) : AnyValue?
    impl = case name
           when "index"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               needle = args[0]
               from = args[1]?.try(&.raw.as?(Int64)) || 0
               to = args[2]?.try(&.raw.as?(Int64)) || a.size
               from += a.size if from < 0
               to += a.size if to < 0
               from.clamp(0, a.size)
               to.clamp(from, a.size)
               from.upto(to - 1).each do |i|
                 return AnyValue.new(i.to_i64) if KrikriJinja.values_equal(a[i], needle)
               end
               raise TemplateError.new("'#{KrikriJinja.stringify(needle)}' is not in list", 0)
             end
           when "count"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               needle = args[0]
               n = a.count { |x| KrikriJinja.values_equal(x, needle) }
               AnyValue.new(n.to_i64)
             end
           when "extend"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               KrikriJinja.to_iterable(args[0]).each { |x| a << x }
               AnyValue.new(nil)
             end
           when "insert"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               i = (args[0].raw.as?(Int64) || 0).clamp(-a.size, a.size)
               i += a.size if i < 0
               a.insert(i, args[1])
               AnyValue.new(nil)
             end
           when "pop"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               raise TemplateError.new("pop from empty list", 0) if a.empty?
               i = (args[0]?.try(&.raw.as?(Int64)) || -1)
               raise TemplateError.new("pop index out of range", 0) if i >= a.size || i < -a.size
               a.delete_at(i < 0 ? i + a.size : i)
             end
           when "remove"
             ->(args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               needle = args[0]
               idx = a.index { |x| KrikriJinja.values_equal(x, needle) }
               raise TemplateError.new("list.remove(x): x not in list", 0) unless idx
               a.delete_at(idx)
               AnyValue.new(nil)
             end
           when "reverse"
             ->(_args : Array(AnyValue), _k : Hash(String, AnyValue), _c : Context) do
               a.reverse!
               AnyValue.new(nil)
             end
           when "sort"
             ->(_args : Array(AnyValue), k : Hash(String, AnyValue), _c : Context) do
               raise TemplateError.new("'key' is an invalid keyword argument for sort()", 0) if k.has_key?("key") || k.has_key?("reverse")
               a.sort! { |x, y| (KrikriJinja.compare_values(x, y) || 0) }
               AnyValue.new(nil)
             end
           else nil
           end
    impl ? AnyValue.new(KrikriJinja::SimpleCallable.new(name) { |args, kwargs, c| impl.call(args, kwargs, c) }) : nil
  end

  def self.to_json_value(v : AnyValue, indent : Int64? = nil) : String
    String.build do |io|
      json_write(io, v.raw, indent, 0)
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

  private def self.json_write(io : IO, v : AnyV, indent : Int64?, depth : Int32)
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
    when HostObject then json_write(io, KrikriJinja.from_json_any(v.to_json_any).raw, indent, depth)
    when TupleValue
      io << "["
      v.items.each_with_index do |item, i|
        io << ", " if i > 0
        json_write(io, item.raw, indent, depth + 1)
      end
      io << "]"
    when Array
      io << "["
      if indent && !v.empty?
        v.each_with_index do |item, i|
          io << "," if i > 0
          io << '\n' << (" " * (indent * (depth + 1)))
          json_write(io, item.raw, indent, depth + 1)
        end
        io << '\n' << (" " * (indent * depth))
      else
        v.each_with_index do |item, i|
          io << ", " if i > 0
          json_write(io, item.raw, indent, depth + 1)
        end
      end
      io << "]"
    when Hash
      # Python json.dumps(sort_keys=True) as configured by Jinja's tojson.
      entries = v.to_a.sort! { |a, b| a[0] <=> b[0] }
      key_str = ->(k : String) : String do
        dec = KrikriJinja.decode_key(k).raw
        case dec
        when Int64       then dec.to_s
        when BigIntValue then dec.value
        when Bool        then dec ? "true" : "false"
        when Nil         then "null"
        when Float64     then KrikriJinja.format_float(dec)
        else                  dec.as(String)
        end
      end
      io << "{"
      if indent && !entries.empty?
        entries.each_with_index do |(k, x), i|
          io << "," if i > 0
          io << '\n' << (" " * (indent * (depth + 1)))
          json_string(io, key_str.call(k))
          io << ": "
          json_write(io, x.raw, indent, depth + 1)
        end
        io << '\n' << (" " * (indent * depth))
      else
        entries.each_with_index do |(k, x), i|
          io << ", " if i > 0
          json_string(io, key_str.call(k))
          io << ": "
          json_write(io, x.raw, indent, depth + 1)
        end
      end
      io << "}"
    when Undefined
      raise TemplateError.new("Object of type Undefined is not JSON serializable", 0)
    else
      stringify(AnyValue.wrap(v)).to_json(io)
    end
  end
end
