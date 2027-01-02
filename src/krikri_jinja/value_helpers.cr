module KrikriJinja
  # The strict-undefined gate shared by the truthiness and stringification
  # entry points: raises the strict undefined error when *v* is strict and
  # is a no-op otherwise, so the check cannot drift between them.
  private def self.guard_strict_undefined(v : Undefined) : Nil
    raise KrikriJinja.undefined_error(v) if v.strict?
  end

  # Truthiness: Python-style (0, "", [], {}, nil are falsy).
  def self.truthy?(value : AnyValue) : Bool
    case v = value.raw
    when Undefined
      guard_strict_undefined(v)
      false
    when Nil         then false
    when Bool        then v
    when Int64       then v != 0
    when BigIntValue then !v.zero?
    when Float64     then v != 0.0
    when String      then !v.empty?
    when Array       then !v.empty?
    when Hash        then !v.empty?
    when TupleValue  then !v.items.empty?
    when BytesValue  then !v.bytes.empty?
    when RangeValue  then v.length > 0
    when Markup      then !v.value.empty?
    when HostObject  then v.truthy?
    else                  true
    end
  end

  # Python's type name for a value, as error messages report it.
  def self.type_label(value : AnyValue) : String
    type_label(value.raw)
  end

  def self.type_label(value) : String
    case value
    when Nil                                 then "NoneType"
    when Bool                                then "bool"
    when Int64, BigIntValue                  then "int"
    when Float64                             then "float"
    when String, Markup                      then "str"
    when Array                               then "list"
    when Hash                                then "dict"
    when TupleValue                          then "tuple"
    when BytesValue                          then "bytes"
    when RangeValue                          then "range"
    when Namespace                           then "Namespace"
    when Cycler                              then "Cycler"
    when Joiner                              then "Joiner"
    when StrictUndefined                     then "StrictUndefined"
    when Undefined                           then "Undefined"
    when GeneratorValue                      then "generator"
    when HostObject                          then value.python_type_name
    when SimpleCallable                      then %w[range dict].includes?(value.name) ? "type" : "function"
    when BoundMethod                         then value.type_name
    when MacroCallable                       then "Macro"
    when LoopObject, LoopCallable, LoopRange then "LoopContext"
    when Callable                            then "function"
    else                                          "object"
    end
  end

  def self.as_int(v : AnyV) : Int64?
    case v
    when Int64 then v
    when Bool  then v ? 1i64 : 0i64
    else            nil
    end
  end

  # The numeric-extraction step shared by the arithmetic ladders
  # (krikri #99): Python numbers as Int64 | Float64, bool counting as
  # 0/1, nil for anything else. Callers keep their own exact-arithmetic
  # paths (big integers, decimal strings) and error wording; only this
  # coercion is shared.
  def self.numeric_operand(v : AnyV) : Int64 | Float64?
    case v
    when Int64   then v
    when Float64 then v
    when Bool    then v ? 1_i64 : 0_i64
    else              nil
    end
  end

  # The same ladder's float step: Int64/Float64/bool/big-int as Float64,
  # nil for anything else.
  def self.numeric_f64(v : AnyV) : Float64?
    case v
    when Float64     then v
    when Int64       then v.to_f64
    when Bool        then v ? 1.0 : 0.0
    when BigIntValue then v.to_f64
    else                  nil
    end
  end

  def self.index_error(v : AnyValue) : TemplateError
    label = type_label(v)
    TemplateError.new("'#{label}' object cannot be interpreted as an integer", 0,
      kind: ErrorKind::Type, operand_types: [label])
  end

  def self.crystal_type_label(value) : String
    case value
    when Nil                                           then "NoneType"
    when Bool                                          then "bool"
    when Int32, Int64, Int128, UInt32, UInt64, UInt128 then "int"
    when Float32, Float64                              then "float"
    when String                                        then "str"
    when Bytes                                         then "bytes"
    when Array                                         then "list"
    when Hash                                          then "dict"
    else                                                    "object"
    end
  end

  # Python's ordering TypeError for two incomparable values.
  def self.comparison_error(a : AnyValue, b : AnyValue, op : String = "<") : TemplateError
    lt = type_label(a)
    rt = type_label(b)
    TemplateError.new("'#{op}' not supported between instances of '#{lt}' and '#{rt}'", 0,
      kind: ErrorKind::Type, operand_types: [lt, rt])
  end

  # Python's TypeError for a non-string left operand of `in <string>`.
  def self.string_in_error(item : AnyValue, line : Int32 = 0) : TemplateError
    label = type_label(item)
    TemplateError.new("'in <string>' requires string as left operand, not #{label}", line,
      kind: ErrorKind::Type, operand_types: [label])
  end

  # Python's json.dumps TypeError for values it cannot serialize.
  def self.json_serialization_error(type_name : String, kind : ErrorKind = ErrorKind::Type) : TemplateError
    TemplateError.new("Object of type #{type_name} is not JSON serializable", 0, kind: kind)
  end

  # The engine's error for values that cannot be boxed into JSON::Any.
  def self.json_compatibility_error(label : String) : TemplateError
    TemplateError.new("value of type '#{label}' is not JSON-compatible", 0, kind: ErrorKind::Conversion)
  end

  def self.undefined?(value : AnyValue) : Bool
    value.raw.is_a?(Undefined)
  end

  def self.stringify(value : AnyValue, escape : Bool = false) : String
    s = case v = value.raw
        when Undefined
          guard_strict_undefined(v)
          ""
        when Nil   then "None"
        when Bool  then v ? "True" : "False"
        when Int64 then v.to_s
        when BigIntValue
          check_int_str_limit(v.value)
          v.value
        when Float64 then format_float(v)
        when String  then v
        when Array   then "[" + v.map { |x| stringify_repr(x) }.join(", ") + "]"
        when TupleValue
          if v.items.size == 1
            "(" + stringify_repr(v.items[0]) + ",)"
          else
            "(" + v.items.map { |x| stringify_repr(x) }.join(", ") + ")"
          end
        when BytesValue    then py_repr_bytes(v.bytes)
        when RangeValue    then v.repr
        when Hash          then "{" + v.map { |k, x| "#{dict_key_repr(k)}: #{stringify_repr(x)}" }.join(", ") + "}"
        when BoundMethod   then v.text
        when MacroCallable then v.repr
        when Namespace     then v.repr
        when Cycler        then "<jinja2.utils.Cycler object at 0x0>"
        when Joiner        then "<jinja2.utils.Joiner object at 0x0>"
        when SimpleCallable
          case v.name
          when "range"     then "<class 'range'>"
          when "dict"      then "<class 'dict'>"
          when "lipsum"    then "<function generate_lorem_ipsum at 0x0>"
          when "cycler"    then "<class 'jinja2.utils.Cycler'>"
          when "joiner"    then "<class 'jinja2.utils.Joiner'>"
          when "namespace" then "<class 'jinja2.utils.Namespace'>"
          else                  "<callable>"
          end
        when Callable then "<callable>"
        when Markup   then v.value
        when LoopObject, LoopCallable, LoopRange
          v.context_repr
        when GeneratorValue
          # Real ansible-core 2.19 materializes a lazy filter generator
          # (`list | unique`, `list | map(...)`) into a real list before
          # it can be stringified - `{{ l | unique ~ 'x' }}` renders
          # "['b', 'a']x" (live-verified), not a leaked generator repr.
          # Plain Jinja2 leaks the generator repr here; Ansible is the
          # parity target.
          stringify(AnyValue.new(v.materialize), escape)
        else v.to_s
        end
    escape ? escape_html(s) : s
  end

  # Int64-overflowing decimal strings are the engine's big-int
  # representation; Python reprs them unquoted.
  def self.big_int_string?(s : String) : Bool
    s.matches?(/^-?\d+$/) && s.to_i64?.nil?
  end

  # CPython 3.11+ refuses int->str beyond 4300 digits.
  def self.check_int_str_limit(s : String)
    raise TemplateError.new("Exceeds the limit (4300 digits) for integer string conversion", 0) if s.size > 4300
  end

  # Python's escape for a non-printable code point: \xHH below 0x100,
  # \uXXXX below 0x10000, \UXXXXXXXX above, the digits lowercase hex
  # zero-padded to the escape's width. The repr paths, str.format's !a
  # conversion and the codec error paths share it.
  def self.py_codepoint_escape(cp : Int) : String
    if cp < 0x100
      "\\x#{py_hex_pair(cp)}"
    elsif cp < 0x10000
      "\\u#{cp.to_s(16).rjust(4, '0')}"
    else
      "\\U#{cp.to_s(16).rjust(8, '0')}"
    end
  end

  # Lowercase hex zero-padded to two digits - the \xHH escape digits and
  # bytes.hex() share it.
  def self.py_hex_pair(n : Int) : String
    n.to_s(16).rjust(2, '0')
  end

  # CPython str repr: single quotes preferred, double when the value
  # contains ' but not ", backslash/quote/control chars escaped.
  def self.py_repr_string(s : String) : String
    quote = s.includes?('\'') && !s.includes?('"') ? '"' : '\''
    String.build do |io|
      io << quote
      s.each_char do |c|
        case c
        when '\\'     then io << "\\\\"
        when '\n'     then io << "\\n"
        when '\r'     then io << "\\r"
        when '\t'     then io << "\\t"
        when quote    then io << "\\#{quote}"
        when '\u007f' then io << "\\x7f"
        else
          if c.ord < 0x20
            io << py_codepoint_escape(c.ord)
          else
            io << c
          end
        end
      end
      io << quote
    end
  end

  # CPython bytes repr: b'...' with single quotes preferred (double when
  # the value contains ' but not "), printable ASCII kept, everything else
  # escaped as \xHH except \n, \r, \t and backslash/quote.
  def self.py_repr_bytes(bytes : Bytes) : String
    single = '\''.ord.to_u8
    double = '"'.ord.to_u8
    quote = bytes.includes?(single) && !bytes.includes?(double) ? '"' : '\''
    qbyte = quote.ord.to_u8
    String.build do |io|
      io << 'b' << quote
      bytes.each do |b|
        case b
        when 0x5c_u8 then io << "\\"
        when 0x0a_u8 then io << "\\n"
        when 0x0d_u8 then io << "\\r"
        when 0x09_u8 then io << "\\t"
        else
          if b == qbyte
            io << '\\' << quote
          elsif 0x20_u8 <= b <= 0x7e_u8
            io << b.to_i32.unsafe_chr
          else
            io << py_codepoint_escape(b)
          end
        end
      end
      io << quote
    end
  end

  # repr-style for lists/dicts inside stringification.
  def self.stringify_repr(value : AnyValue) : String
    case v = value.raw
    when String then py_repr_string(v)
    when Undefined
      guard_strict_undefined(v)
      "Undefined"
    when Markup     then "Markup(#{py_repr_string(v.value)})"
    when HostObject then v.repr
    else                 stringify(value)
    end
  end

  # Dict keys are stored as strings; non-string Python keys get a marker
  # prefix so repr/lookup/json can recover their true type and value.
  KEY_MARKER = "\u0000"

  def self.dict_key(v : AnyValue) : String
    case k = v.raw
    when String      then k
    when BigIntValue then "#{KEY_MARKER}i:#{k.value}"
    when Bool        then "#{KEY_MARKER}b:#{k ? "true" : "false"}"
    when Int64       then "#{KEY_MARKER}i:#{k}"
    when Float64
      # python: 1.0 == 1 and hashes equal, so canonicalize integral floats
      if k == k.trunc && k.abs <= 9223372036854775807.0
        "#{KEY_MARKER}i:#{k.trunc.to_i64}"
      else
        "#{KEY_MARKER}f:#{format_float(k)}"
      end
    when Nil       then "#{KEY_MARKER}n"
    when Undefined then "#{KEY_MARKER}u"
    when TupleValue
      "#{KEY_MARKER}t:" + k.items.map { |i| dict_key(i) }.join("\u0001")
    when BytesValue
      hex = String.build do |io|
        k.bytes.each { |b| io << py_hex_pair(b) }
      end
      "#{KEY_MARKER}y:#{hex}"
    else "#{KEY_MARKER}s:#{stringify(v)}"
    end
  end

  # A dict LITERAL's string key that looks numeric is stored under the s:
  # encoding so it stays distinct from an int/float key with the same text
  # (Python keeps the string key "1" and int key 1 distinct), while host
  # keys that arrive as ordinary strings remain ordinary strings.
  def self.numeric_string_key?(s : String) : Bool
    s.matches?(/\A-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\z/)
  end

  def self.dict_key_literal(v : AnyValue) : String
    if (str = v.raw.as?(String)) && numeric_string_key?(str)
      "#{KEY_MARKER}s:#{str}"
    else
      dict_key(v)
    end
  end

  # The encoded form a dict literal stored for a numeric-looking string key,
  # tried when this key is itself a string.
  def self.dict_key_string_alt(v : AnyValue) : String?
    if (str = v.raw.as?(String)) && numeric_string_key?(str)
      "#{KEY_MARKER}s:#{str}"
    end
  end

  # Alternate encoding for python's 1 == True key equivalence, or nil.
  def self.dict_key_alt(v : AnyValue) : String?
    case k = v.raw
    when Bool        then "#{KEY_MARKER}i:#{k ? 1 : 0}"
    when Int64       then (k == 1 || k == 0) ? "#{KEY_MARKER}b:#{k == 1}" : nil
    when BigIntValue then (k.value == "1" || k.zero?) ? "#{KEY_MARKER}b:#{k.value == "1"}" : nil
    else                  nil
    end
  end

  # The stored key one lookup resolves to, in precedence order: the
  # type-preserving encoding, the True/1 equivalence alternate, then the
  # literal-string encoding for numeric-looking string keys. There is no
  # plain-string coercion of typed keys: host YAML keys already carry the
  # type-preserving encoding, and an int/float subscript must not hit an
  # ordinary string key ("1"/"8.0") the way Python/Ansible keep them
  # distinct. The ladder is tested one candidate at a time (no candidate
  # list is allocated per lookup), and contains?'s Hash branch resolves
  # through this same ladder, so the #25 precedence lives in one place.
  def self.dict_lookup_key(raw : Hash(String, AnyValue), key : AnyValue) : String?
    if (str = key.raw.as?(String))
      # Plain-string fast path: the stored key IS the string, so no candidate
      # array and no re-encoded key are built; the literal-string encoding of
      # numeric-looking keys stays the second candidate, in #25's precedence.
      if raw.has_key?(str)
        str
      elsif numeric_string_key?(str)
        marked = "#{KEY_MARKER}s:#{str}"
        raw.has_key?(marked) ? marked : nil
      end
    else
      stored = dict_key(key)
      return stored if raw.has_key?(stored)
      if alternate = dict_key_alt(key)
        return alternate if raw.has_key?(alternate)
      end
      if string_alt = dict_key_string_alt(key)
        return string_alt if raw.has_key?(string_alt)
      end
      nil
    end
  end

  # One dict lookup for every call site: the type-preserving encoding,
  # the True/1 equivalence alternate, then the literal-string encoding.
  def self.dict_lookup(raw : Hash(String, AnyValue), key : AnyValue) : AnyValue?
    if stored = dict_lookup_key(raw, key)
      raw[stored]?
    end
  end

  # The key to store when assigning into a hash: overwrite the existing
  # stored form when the key is already present, otherwise use the literal
  # encoding (so `d['1'] = x` on a fresh dict stays distinct from d[1]).
  def self.dict_assign_key(raw : Hash(String, AnyValue), key : AnyValue) : String
    dict_lookup_key(raw, key) || dict_key_literal(key)
  end

  # Keys crossing into JSON::Any: the literal-string marker is an internal
  # storage detail and must not leak into the wire object.
  def self.dict_key_wire(k : String) : String
    prefix = "#{KEY_MARKER}s:"
    k.starts_with?(prefix) ? k[prefix.size..] : k
  end

  def self.decode_key(k : String) : AnyValue
    return AnyValue.new(k) unless k.starts_with?(KEY_MARKER)
    body = k[1..]
    kind, _, val = body.partition(":")
    case kind
    when "b" then AnyValue.new(val == "true")
    when "i" then AnyValue.new(BigIntValue.parse(val))
    when "f" then AnyValue.new(val.to_f64)
    when "n" then AnyValue.new(nil)
    when "u" then AnyValue.new(Undefined.new)
    when "t"
      items = body[2..].split("\u0001").map { |item| decode_key(item) }
      AnyValue.new(TupleValue.new(items))
    when "y"
      hex = val
      raw = Bytes.new(hex.size // 2) { |i| hex[i * 2, 2].to_u8(16) }
      AnyValue.new(BytesValue.new(raw))
    else AnyValue.new(val)
    end
  end

  # The repr of a stored dict key: decode the marker encoding back to the
  # key's value and repr that with the same rules as a list item. An
  # undefined key reprs as "Undefined" - Python's dict repr reprs its keys,
  # and real Jinja2 renders `{{ {missing: 1} }}` as `{Undefined: 1}`
  # (differential case "undefined dict key repr").
  def self.dict_key_repr(k : String) : String
    stringify_repr(decode_key(k))
  end

  # A mapping's entries as (decoded key, value) pairs - the shape `pprint`
  # and `tojson` sort and render (krikri #99).
  def self.decoded_pairs(raw : Hash(String, AnyValue)) : Array(Tuple(AnyValue, AnyValue))
    raw.map { |k, x| {decode_key(k), x} }
  end

  # The same entries boxed as TupleValue elements for the APIs whose
  # result is a sequence of pairs (`items`, `dictsort`, `dict.items`).
  def self.decoded_pair_values(raw : Hash(String, AnyValue)) : Array(AnyValue)
    decoded_pairs(raw).map { |k, x| AnyValue.new(TupleValue.new([k, x])) }
  end

  # The items of a Python sequence whose list/tuple distinction does not
  # matter to a host or filter (`items` lookups, attribute reads).  Returns
  # nil for every non-sequence value, including str/dict/bytes; use
  # to_iterable when Python's general iteration protocol is wanted.
  def self.sequence_items(value : AnyValue) : Array(AnyValue)?
    case raw = value.raw
    when Array      then raw
    when TupleValue then raw.items
    end
  end

  # One entry of a two-element sequence (dict()/dict.update() pairs,
  # urlencode entries).  *error* receives the failure kind (:undefined,
  # :not_sequence, :too_few, :too_many), the item and the element count,
  # and returns the TemplateError to raise.
  def self.unpack_pair(item : AnyValue,
                       &error : Symbol, AnyValue, Int32 -> TemplateError) : Array(AnyValue)
    if item.raw.is_a?(Undefined)
      raise error.call(:undefined, item, 0)
    end
    elems = begin
      to_iterable(item)
    rescue TemplateError
      raise error.call(:not_sequence, item, 0)
    end
    case elems.size
    when 2 then elems
    else        raise error.call(elems.size < 2 ? :too_few : :too_many, item, elems.size)
    end
  end

  # Canonical Python str(float)/repr(float) spelling for hosts that format
  # floats outside the AnyValue world.
  def self.py_float_str(v : Float64) : String
    format_float(v)
  end

  def self.format_float(v : Float64) : String
    return "inf" if v.infinite? == 1
    return "-inf" if v.infinite? == -1
    return "nan" if v.nan?
    return "-0.0" if v == 0.0 && (1.0 / v) < 0
    # match Python's repr: integral floats get ".0"; scientific notation
    # thresholds and 2-digit exponents follow Python too.
    if v == v.trunc && v.abs < 1e16
      "#{v.trunc.to_i64}.0"
    else
      s = v.to_s
      e_pos = s.index('e')
      if e_pos && plain_float_mantissa?(s[0...e_pos]) && plain_float_exponent?(s[(e_pos + 1)..])
        mant = s[0...e_pos]
        mant = mant.chomp(".0") if mant.ends_with?(".0")
        mant = mant.chomp('.') if mant.ends_with?('.')
        exp = s[(e_pos + 1)..]
        sign = exp.starts_with?('-') ? '-' : '+'
        digits = exp.lstrip("+-").rjust(2, '0')
        "#{mant}e#{sign}#{digits}"
      else
        s
      end
    end
  end

  private def self.plain_float_mantissa?(s : String) : Bool
    return false if s.empty?
    has_digit = false
    s.each_char_with_index do |c, i|
      if c == '-'
        return false unless i == 0
      elsif c == '.'
      elsif c.ascii_number?
        has_digit = true
      else
        return false
      end
    end
    has_digit
  end

  private def self.plain_float_exponent?(s : String) : Bool
    return false if s.empty?
    body = (s.starts_with?('+') || s.starts_with?('-')) ? s[1..] : s
    return false if body.empty?
    body.each_char { |c| return false unless c.ascii_number? }
    true
  end

  # Box `s` as Markup when `keep` is set, otherwise as a plain string.
  def self.markup_wrap(keep : Bool, s : String) : AnyValue
    keep ? AnyValue.new(Markup.new(s)) : AnyValue.new(s)
  end

  def self.escape_html(s : String) : String
    needs_escape = false
    s.each_byte do |b|
      if b == 38 || b == 60 || b == 62 || b == 34 || b == 39
        needs_escape = true
        break
      end
    end
    return s unless needs_escape
    String.build do |io|
      s.each_char do |char|
        case char
        when '&'  then io << "&amp;"
        when '<'  then io << "&lt;"
        when '>'  then io << "&gt;"
        when '"'  then io << "&#34;"
        when '\'' then io << "&#39;"
        else           io << char
        end
      end
    end
  end

  # Python compares members of containers by identity first, so an undefined
  # or NaN member equals itself.
  private def self.items_equal(a : AnyValue, b : AnyValue, lenient_undefined : Bool = false) : Bool
    a.same?(b) || values_equal(a, b, lenient_undefined)
  end

  # Python-like equality/comparison across values. An undefined operand
  # trips equality the way Ansible's undefined marker does (even inside a
  # container comparison), except the base Undefined an else-less inline
  # conditional yields, which compares like Jinja2's base Undefined. The
  # lenient_undefined form preserves membership's non-raising behavior for
  # non-strict undefined values.
  def self.values_equal(a : AnyValue, b : AnyValue, lenient_undefined : Bool = false) : Bool # ameba:disable Metrics/CyclomaticComplexity
    x = a.raw
    y = b.raw
    if x.is_a?(HostObject) || y.is_a?(HostObject)
      return host_order(a, b) == 0
    end
    if x.is_a?(Undefined) || y.is_a?(Undefined)
      if lenient_undefined
        if (x.is_a?(Undefined) && x.strict?) || (y.is_a?(Undefined) && y.strict?)
          offending = x.is_a?(Undefined) ? x.as(Undefined) : y.as(Undefined)
          raise KrikriJinja.undefined_error(offending)
        end
        return x.is_a?(Undefined) && y.is_a?(Undefined)
      end
      if x.is_a?(CondExprUndefined) || y.is_a?(CondExprUndefined)
        return x.is_a?(Undefined) && y.is_a?(Undefined)
      end
      offending = x.is_a?(Undefined) ? x.as(Undefined) : y.as(Undefined)
      raise KrikriJinja.undefined_error(offending)
    end
    if x.nil? && y.nil?
      true
    elsif x.is_a?(BigIntValue) && y.is_a?(BigIntValue)
      x.value == y.value
    elsif x.is_a?(BigIntValue) && (y.is_a?(Int64) || y.is_a?(Bool))
      big_operand_order(x.value, y) == 0
    elsif x.is_a?(BigIntValue) && y.is_a?(Float64)
      !y.nan? && big_operand_order(x.value, y) == 0
    elsif (x.is_a?(Int64) || x.is_a?(Bool)) && y.is_a?(BigIntValue)
      big_operand_order(y.value, x) == 0
    elsif x.is_a?(Float64) && y.is_a?(BigIntValue)
      !x.nan? && big_operand_order(y.value, x) == 0
    elsif x.is_a?(Bool) && y.is_a?(Bool)
      x == y
    elsif x.is_a?(Int64) && y.is_a?(Int64)
      x == y
    elsif x.is_a?(Float64) && y.is_a?(Float64)
      x == y
    elsif (x.is_a?(Int64) && y.is_a?(Float64)) || (x.is_a?(Float64) && y.is_a?(Int64))
      if x.is_a?(Int64)
        xf, yf = x, y.as(Float64)
      else
        xf, yf = y.as(Int64), x.as(Float64)
      end
      # python int/float equality is exact; large integral floats are not
      # exactly representable, so compare through the float's exact value
      if yf == yf.trunc && yf.abs >= 9007199254740992.0
        xf == yf.to_i64 rescue false
      else
        xf.to_f64 == yf
      end
    elsif x.is_a?(String) && y.is_a?(String)
      x == y
    elsif x.is_a?(Array) && y.is_a?(Array)
      return false unless x.size == y.size
      x.each_with_index.all? { |p, i| items_equal(p, y[i], lenient_undefined) }
    elsif x.is_a?(Hash) && y.is_a?(Hash)
      return false unless x.size == y.size
      x.all? { |k, v| y.has_key?(k) && items_equal(v, y[k], lenient_undefined) }
    elsif x.is_a?(TupleValue) && y.is_a?(TupleValue)
      return false unless x.items.size == y.items.size
      x.items.each_with_index.all? { |p, i| items_equal(p, y.items[i], lenient_undefined) }
    elsif x.is_a?(BytesValue) && y.is_a?(BytesValue)
      x.bytes == y.bytes
    elsif x.is_a?(RangeValue) && y.is_a?(RangeValue)
      x.equals?(y)
    elsif x.is_a?(BoundMethod) && y.is_a?(BoundMethod)
      x.same_method?(y)
    elsif x.is_a?(Callable) && y.is_a?(Callable)
      x.same?(y)
    elsif (x.is_a?(Bool) && y.is_a?(Int64)) || (x.is_a?(Int64) && y.is_a?(Bool))
      (x.is_a?(Bool) ? (x ? 1 : 0) : x.as(Int64)) == (y.is_a?(Bool) ? (y ? 1 : 0) : y.as(Int64))
    elsif (x.is_a?(Markup) && y.is_a?(String))
      x.value == y
    elsif (x.is_a?(Markup) && y.is_a?(Markup))
      x.value == y.value
    elsif (x.is_a?(String) && y.is_a?(Markup))
      x == y.value
    elsif (x.is_a?(Bool) && y.is_a?(Float64))
      (x ? 1.0 : 0.0) == y
    elsif (x.is_a?(Float64) && y.is_a?(Bool))
      x == (y ? 1.0 : 0.0)
    else
      false
    end
  end

  # Ordering: returns -1, 0, 1. Raises on incomparable types (Python-like).
  def self.compare_values(a : AnyValue, b : AnyValue, op : String = "<") : Int32 # ameba:disable Metrics/CyclomaticComplexity
    x = a.raw
    y = b.raw
    if x.is_a?(HostObject) || y.is_a?(HostObject)
      order = host_order(a, b)
      return order if order
      raise KrikriJinja.comparison_error(a, b, op)
    end
    if x.is_a?(Undefined) || y.is_a?(Undefined)
      offending = x.is_a?(Undefined) ? x.as(Undefined) : y.as(Undefined)
      raise KrikriJinja.undefined_error(offending)
    end
    if x.is_a?(BigIntValue) && y.is_a?(BigIntValue)
      big_string_cmp(x.value, y.value)
    elsif x.is_a?(BigIntValue) && (y.is_a?(Int64) || y.is_a?(Bool) || y.is_a?(Float64))
      big_operand_order(x.value, y)
    elsif (x.is_a?(Int64) || x.is_a?(Bool) || x.is_a?(Float64)) && y.is_a?(BigIntValue)
      -big_operand_order(y.value, x)
    elsif x.is_a?(Int64) && y.is_a?(Int64)
      (x <=> y) || 0
    elsif x.is_a?(Float64) && y.is_a?(Float64)
      (x <=> y) || 0
    elsif (x.is_a?(Int64) && y.is_a?(Float64)) || (x.is_a?(Float64) && y.is_a?(Int64))
      if x.is_a?(Int64)
        xi, yf = x, y.as(Float64)
      else
        xi, yf = y.as(Int64), x.as(Float64)
      end
      # python int/float ordering is exact; large integral floats are not
      # exactly representable, so order through the float's exact value
      order = if yf == yf.trunc && yf.abs >= 9007199254740992.0
                begin
                  (xi <=> yf.to_i64) || 0
                rescue OverflowError
                  yf > 0 ? -1 : 1
                end
              else
                (xi.to_f64 <=> yf) || 0
              end
      x.is_a?(Int64) ? order : -order
    elsif x.is_a?(String) && y.is_a?(String)
      (x <=> y) || 0
    elsif x.is_a?(Markup) && y.is_a?(String)
      (x.value <=> y) || 0
    elsif x.is_a?(String) && y.is_a?(Markup)
      (x <=> y.value) || 0
    elsif x.is_a?(Bool) && y.is_a?(Bool)
      (x ? 1 : 0) <=> (y ? 1 : 0)
    elsif (x.is_a?(Bool) && y.is_a?(Int64)) || (x.is_a?(Int64) && y.is_a?(Bool))
      ((x.is_a?(Bool) ? (x ? 1 : 0) : x.as(Int64)) <=> (y.is_a?(Bool) ? (y ? 1 : 0) : y.as(Int64))) || 0
    elsif x.is_a?(Bool) && y.is_a?(Float64)
      ((x ? 1.0 : 0.0) <=> y) || 0
    elsif x.is_a?(Float64) && y.is_a?(Bool)
      (x <=> (y ? 1.0 : 0.0)) || 0
    elsif x.is_a?(Array) && y.is_a?(Array)
      i = 0
      while i < x.size && i < y.size
        c = compare_values(x[i], y[i], op)
        return c if c != 0
        i += 1
      end
      x.size <=> y.size
    elsif x.is_a?(TupleValue) && y.is_a?(TupleValue)
      i = 0
      while i < x.items.size && i < y.items.size
        c = compare_values(x.items[i], y.items[i], op)
        return c if c != 0
        i += 1
      end
      x.items.size <=> y.items.size
    elsif x.is_a?(BytesValue) && y.is_a?(BytesValue)
      bytes_cmp(x.bytes, y.bytes)
    else
      raise KrikriJinja.comparison_error(a, b, op)
    end
  end

  # The one stable sort shared by every ordering site (issue #63, moved
  # to the shared helpers for krikri #99): tagging each element with its
  # original index breaks ties, so equal keys keep their input order the
  # way Python's sorted() does.
  def self.stable_sort(items : Array(T), reverse : Bool = false, &cmp : (T, T -> Int32)) : Array(T) forall T
    decorated = items.map_with_index { |item, i| {item, i} }
    decorated.sort! do |a, b|
      comparison = cmp.call(a[0], b[0])
      comparison = -comparison if reverse
      comparison == 0 ? a[1] <=> b[1] : comparison
    end
    decorated.map(&.[0])
  end

  # Python iterates bytes as 0..255 ints; Slice#map would return a Slice.
  def self.bytes_to_ints(bytes : Bytes) : Array(AnyValue)
    Array(AnyValue).new(bytes.size) { |i| AnyValue.new(bytes[i].to_i64) }
  end

  # Unsigned lexicographic ordering of two byte sequences.
  def self.bytes_cmp(a : Bytes, b : Bytes) : Int32
    limit = Math.min(a.size, b.size)
    i = 0
    while i < limit
      c = a[i] <=> b[i]
      return c if c != 0
      i += 1
    end
    a.size <=> b.size
  end

  # Ordering of a host object against any other value: the host's own
  # compare when it is the left operand, otherwise the other side's compare
  # with the sign flipped. Nil means the host declared the pair
  # incomparable; equality treats that as not-equal, ordering raises.
  private def self.host_order(a : AnyValue, b : AnyValue) : Int32?
    if host = a.raw.as?(HostObject)
      host.compare(b)
    elsif host = b.raw.as?(HostObject)
      host.compare(a).try(&.-)
    end
  end

  # Exact ordering of a big-int decimal string against an Int64, Bool or
  # Float64 operand - the cross-type rungs values_equal and compare_values
  # share. A NaN float orders as 0, the total-order convention
  # big_string_float_cmp documents; equality checks NaN separately.
  private def self.big_operand_order(big : String, other : AnyV) : Int32
    case other
    when Int64   then big_string_int_cmp(big, other)
    when Bool    then big_string_int_cmp(big, other ? 1i64 : 0i64)
    when Float64 then big_string_float_cmp(big, other)
    else              0
    end
  end

  def self.big_string_cmp(a : String, b : String) : Int32
    aneg = a.starts_with?('-')
    bneg = b.starts_with?('-')
    return aneg ? -1 : 1 if aneg != bneg
    cmp = big_cmp(a.lstrip('-'), b.lstrip('-'))
    aneg ? -cmp : cmp
  end

  # Exact comparison of a decimal-string integer against an Int64.
  def self.big_string_int_cmp(s : String, i : Int64) : Int32
    sneg = s.starts_with?('-')
    ineg = i < 0
    return sneg ? -1 : 1 if sneg != ineg
    mag = KrikriJinja.big_cmp(s.lstrip('-'), (i >= 0 ? i : -i).to_s)
    sneg ? -mag : mag
  end

  # Exact comparison of a decimal-string integer against a Float64.
  # Python's int/float comparison is exact arithmetic; converting the
  # digits to Float64 instead both rounds and overflows past ~1.8e308
  # (an RSA modulus raises on the conversion outright). The float
  # decomposes EXACTLY as mantissa * 2^exponent (Math.frexp is exact for
  # IEEE doubles); both sides are scaled to plain integers by a power of
  # two - computed by repeated doubling with the big-multiplication
  # helper, since the exponent reaches +-1074 - and compared as decimal
  # strings. Returns 0 for a NaN operand only because a total order
  # cannot express Python's all-False NaN comparisons; equality checks
  # NaN separately.
  def self.big_string_float_cmp(s : String, f : Float64) : Int32
    return 0 if f.nan?
    sneg = s.starts_with?('-')
    return f > 0 ? -1 : 1 if f.infinite?
    mag = s.lstrip('-')
    return f > 0 ? -1 : (f < 0 ? 1 : 0) if mag == "0"
    return sneg ? -1 : 1 if f == 0.0
    combine_sign_magnitude(sneg, magnitude_cmp_float(mag, f.abs), f < 0)
  end

  # Applies the two operands' signs to a |a| <=> |b| result (the same
  # rule Krikri.bigint_cmp follows).
  private def self.combine_sign_magnitude(sneg : Bool, mag_cmp : Int32, fneg : Bool) : Int32
    if sneg && fneg
      -mag_cmp
    elsif sneg || fneg
      sneg ? -1 : 1
    else
      mag_cmp
    end
  end

  # |mag| <=> |af| for a nonzero unsigned decimal string and a finite
  # positive float - the exact part of big_string_float_cmp.
  private def self.magnitude_cmp_float(mag : String, af : Float64) : Int32
    frac, exp = Math.frexp(af)
    m53 = (frac * 9007199254740992.0).round.to_i64
    e = exp - 53
    if e >= 0
      KrikriJinja.big_cmp(mag, scale_pow2(m53.to_s, e))
    else
      KrikriJinja.big_cmp(scale_pow2(mag, -e), m53.to_s)
    end
  end

  # The decimal string of *dec* * 2^*exp* (exp >= 0): one multiplication by
  # 2^*exp* built by squaring. The exponent only ever comes from a Float64's
  # binary exponent, so at most 1126 doublings' worth (the smallest
  # subnormal's shift) of a short decimal string.
  private def self.scale_pow2(dec : String, exp : Int32) : String
    return dec if exp <= 0
    KrikriJinja.big_mul(dec, KrikriJinja.big_pow_str("2", exp))
  end

  # Containment (`in`).
  def self.contains?(container : AnyValue, item : AnyValue) : Bool
    case c = container.raw
    when Markup, String
      text = c.is_a?(Markup) ? c.as(Markup).value : c.as(String)
      i = item.raw
      if i.is_a?(String)
        text.includes?(i)
      elsif i.is_a?(Markup)
        text.includes?(i.value)
      else
        raise KrikriJinja.string_in_error(item)
      end
    when Array
      c.any? { |x| values_equal(x, item, lenient_undefined: true) }
    when TupleValue
      c.items.any? { |x| values_equal(x, item, lenient_undefined: true) }
    when BytesValue
      bytes_contains?(c.bytes, item)
    when GeneratorValue
      c.materialize.any? { |x| values_equal(x, item, lenient_undefined: true) }
    when RangeValue
      case it = item.raw
      when Undefined
        if it.strict?
          raise KrikriJinja.undefined_error(it) if c.length > 0
          return false
        end
        false
      when Int64
        c.includes?(it)
      when BigIntValue
        val = it.value.to_i64? || return false
        c.includes?(val)
      when Bool
        c.includes?(it ? 1i64 : 0i64)
      when Float64
        return false unless it.finite? && it == it.trunc
        return false unless it >= Int64::MIN.to_f64 && it < 9223372036854775808.0
        c.includes?(it.to_i64)
      else false
      end
    when Hash
      if ut = unhashable_type(item)
        raise TemplateError.new("unhashable type: '#{ut}'", 0, kind: ErrorKind::Type)
      end
      if (raw_item = item.raw).is_a?(Undefined) && raw_item.strict?
        raise KrikriJinja.undefined_error(raw_item)
      end
      !dict_lookup_key(c, item).nil?
    when Undefined
      raise KrikriJinja.undefined_error(c) if c.strict?
      false
    else
      raise TemplateError.new("argument of type '#{KrikriJinja.type_label(container)}' is not iterable", 0, kind: ErrorKind::Type)
    end
  end

  # Python's `x in bytes`: an int checks for that byte value (range-checked),
  # a bytes value checks for a subsequence; anything else is a TypeError.
  private def self.bytes_contains?(haystack : Bytes, item : AnyValue) : Bool
    case it = item.raw
    when Int64, Bool, BigIntValue
      n = it.is_a?(Int64) ? it : (it.is_a?(Bool) ? (it ? 1_i64 : 0_i64) : nil)
      unless n
        raise index_error(item)
      end
      raise TemplateError.new("byte must be in range(0, 256)", 0, kind: ErrorKind::Runtime) unless 0 <= n <= 255
      haystack.includes?(n.to_u8)
    when BytesValue
      needle = it.bytes
      return true if needle.empty?
      return false if needle.size > haystack.size
      i = 0
      while i <= haystack.size - needle.size
        return true if haystack[i, needle.size] == needle
        i += 1
      end
      false
    else
      raise TemplateError.new("a bytes-like object is required, not '#{type_label(item)}'", 0,
        kind: ErrorKind::Type, operand_types: [type_label(item)])
    end
  end

  def self.unhashable_type(v : AnyValue) : String?
    case raw = v.raw
    when Array then "list"
    when Hash  then "dict"
    when TupleValue
      raw.items.each do |item|
        if nested = unhashable_type(item)
          return nested
        end
      end
      nil
    else nil
    end
  end
end
