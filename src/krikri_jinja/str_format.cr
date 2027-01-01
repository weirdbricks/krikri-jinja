module KrikriJinja
  # Python's str.format / str.format_map: replacement fields with automatic,
  # positional and keyword names, `.attr` and `[key]` access, `!r`/`!s`/`!a`
  # conversions and the format specification mini-language. This backs the
  # `.format` METHOD on strings (py_methods.cr); the `format` FILTER is a
  # different, %-style feature implemented next to its registration in
  # filters.cr (krikri #73) - the two never share code.
  class StrFormat
    SPEC = /\A(?:(.)?([<>=^]))?([-+ ])?(z)?(#)?(0)?(\d+)?([,_])?(?:\.(\d+))?(.)?\z/m

    MAX_WIDTH = 50_000_000

    private record Spec, fill : Char, align : Char?, sign : Char?, zero_negative : Bool,
      alternate : Bool, width : Int32, grouping : Char?, precision : Int32?, type : Char?

    @auto = 0
    @manual = false

    def initialize(@fmt : String, @args : Array(AnyValue), @kwargs : Hash(String, AnyValue),
                   @mapping_only : Bool = false, @markup : Bool = false)
    end

    def run(depth : Int32 = 2) : String
      render(@fmt, depth)
    end

    private def fail(message : String) : NoReturn
      raise TemplateError.new(message, 0)
    end

    private def render(fmt : String, depth : Int32) : String
      # Scanned by byte: '{' and '}' are ASCII, so UTF-8 continuation bytes
      # (>= 0x80) can never match them, and the field spec boundaries are
      # byte-exact. Literal bytes are written raw, never re-encoded.
      bytes = fmt.to_slice
      size = bytes.size
      lb = '{'.ord.to_u8
      rb = '}'.ord.to_u8
      String.build do |io|
        i = 0
        while i < size
          c = bytes[i]
          if c == lb || c == rb
            if i + 1 < size && bytes[i + 1] == c
              io << c.chr
              i += 2
              next
            end
            fail("Single '}' encountered in format string") if c == rb
            close = closing_brace(bytes, i)
            io << field(fmt.byte_slice(i + 1, close - i - 1), depth)
            i = close + 1
          else
            io.write_byte(c)
            i += 1
          end
        end
      end
    end

    private def closing_brace(bytes : Slice(UInt8), open : Int32) : Int32
      level = 0
      size = bytes.size
      i = open
      while i < size
        case bytes[i]
        when '{'.ord.to_u8
          level += 1
        when '}'.ord.to_u8
          level -= 1
          return i if level == 0
        end
        i += 1
      end
      fail(open == size - 1 ? "Single '{' encountered in format string" : "expected '}' before end of string")
    end

    private def field(source : String, depth : Int32) : String
      fail("Max string recursion exceeded") if depth == 0
      m = source.match(/\A((?:\[[^\]]*\]|[^\[!:])*)(?:!(.))?(?::(.*))?\z/m)
      fail("expected ':' after conversion specifier") unless m
      value = resolve(m[1])
      spec = m[3]? || ""
      spec = render(spec, depth - 1) if spec.includes?('{')
      case conversion = m[2]?
      when nil then format_field(value, spec)
      when "s" then markup_escape(format_value(AnyValue.new(KrikriJinja.stringify(value)), spec))
      when "r" then markup_escape(format_value(AnyValue.new(KrikriJinja.stringify_repr(value)), spec))
      when "a" then markup_escape(format_value(AnyValue.new(ascii_only(KrikriJinja.stringify_repr(value))), spec))
      else          fail("Unknown conversion specifier #{conversion}")
      end
    end

    # A `Markup.format` replacement field: str values are formatted as given
    # and HTML-escaped afterwards, while a Markup value passes through raw
    # (and only accepts an empty format spec, as markupsafe does).
    private def format_field(value : AnyValue, spec : String) : String
      unless @markup
        return format_value(value, spec)
      end
      if (raw = value.raw).is_a?(Markup)
        fail("Unsupported format specification for Markup.") unless spec.empty?
        return raw.value
      end
      markup_escape(format_value(value, spec))
    end

    private def markup_escape(text : String) : String
      @markup ? KrikriJinja.escape_html(text) : text
    end

    private def ascii_only(s : String) : String
      String.build do |io|
        s.each_char do |c|
          case c.ord
          when .< 0x80    then io << c
          when .<= 0xff   then io << "\\x" << c.ord.to_s(16).rjust(2, '0')
          when .<= 0xffff then io << "\\u" << c.ord.to_s(16).rjust(4, '0')
          else                 io << "\\U" << c.ord.to_s(16).rjust(8, '0')
          end
        end
      end
    end

    private def resolve(name : String) : AnyValue
      head = name.match!(/\A[^.\[]*/)[0]
      value = argument(head)
      rest = name[head.size..]
      until rest.empty?
        if m = rest.match(/\A\.([^.\[]*)/)
          fail("Empty attribute in format string") if m[1].empty?
          value = KrikriJinja.python_get_attr(value, m[1]) ||
                  fail("'#{KrikriJinja.type_label(value)}' object has no attribute '#{m[1]}'")
        elsif m = rest.match(/\A\[([^\]]*)\]/)
          value = item(value, m[1])
        else
          fail("Only '.' or '[' may follow ']' in format field specifier")
        end
        rest = rest[m[0].size..]
      end
      value
    end

    private def argument(head : String) : AnyValue
      if head.empty? || head.each_char.all?(&.ascii_number?)
        fail("Format string contains positional fields") if @mapping_only
        if head.empty?
          fail("cannot switch from manual field specification to automatic field numbering") if @manual
          index = @auto
          @auto += 1
        else
          fail("cannot switch from automatic field numbering to manual field specification") if @auto > 0
          @manual = true
          index = head.to_i? || Int32::MAX
        end
        @args[index]? || fail("Replacement index #{index} out of range for positional args tuple")
      else
        KrikriJinja.dict_lookup(@kwargs, AnyValue.new(head)) || fail(KrikriJinja.py_repr_string(head))
      end
    end

    private def item(value : AnyValue, key : String) : AnyValue
      number = key.to_i64? if !key.empty? && key.each_char.all?(&.ascii_number?)
      wrapped = AnyValue.new(number || key)
      case raw = value.raw
      when Hash
        KrikriJinja.dict_lookup(raw, wrapped) || fail(KrikriJinja.stringify_repr(wrapped))
      when Array, TupleValue, String
        label = KrikriJinja.type_label(value)
        fail("#{label} indices must be integers#{raw.is_a?(String) ? "" : " or slices"}, not str") unless number
        if (str = raw.as?(String))
          # Index the string directly instead of building a per-character
          # AnyValue array for every lookup.
          if (c = str[number]?)
            AnyValue.new(c.to_s)
          else
            fail("string index out of range")
          end
        else
          items = KrikriJinja.to_iterable(value)
          items[number]? || fail("#{label} index out of range")
        end
      else
        fail("'#{KrikriJinja.type_label(value)}' object is not subscriptable")
      end
    end

    private def format_value(value : AnyValue, spec : String) : String
      return KrikriJinja.stringify(value) if spec.empty?
      case raw = value.raw
      when String      then format_string(raw, parse(spec, "str"))
      when Markup      then format_string(raw.value, parse(spec, "str"))
      when Int64       then format_int(BigInt.new(raw), parse(spec, "int"))
      when Bool        then format_int(BigInt.new(raw ? 1 : 0), parse(spec, "bool"))
      when BigIntValue then format_int(BigInt.new(raw.value), parse(spec, "int"))
      when Float64     then format_float(raw, parse(spec, "float"))
      when Undefined   then format_string(KrikriJinja.stringify(value), parse(spec, "str"))
      else                  fail("unsupported format string passed to #{KrikriJinja.type_label(value)}.__format__")
      end
    end

    private def parse(spec : String, type_name : String) : Spec
      m = spec.match(SPEC)
      fail("Invalid format specifier '#{spec}' for object of type '#{type_name}'") unless m
      width = m[7]?.try { |w| w.to_i? || Int32::MAX } || 0
      precision = m[9]?.try { |p| p.to_i? || Int32::MAX }
      fail("memory error") if width > MAX_WIDTH || (precision && precision > 10_000)
      fill = m[1]?.try(&.[0]) || (m[6]? ? '0' : ' ')
      Spec.new(fill, m[2]?.try(&.[0]), m[3]?.try(&.[0]), !m[4]?.nil?, !m[5]?.nil?, width,
        m[8]?.try(&.[0]), precision, m[10]?.try(&.[0])).tap do |parsed|
        # "0" alone puts the padding between sign and digits, numbers only.
        if m[6]? && !parsed.align && type_name != "str"
          return parsed.copy_with(align: '=')
        end
      end
    end

    private def pad(sign : String, body : String, spec : Spec, default_align : Char) : String
      align = spec.align || default_align
      room = spec.width - sign.size - body.size
      return sign + body if room <= 0
      fill = spec.fill.to_s
      case align
      when '<' then sign + body + fill * room
      when '>' then fill * room + sign + body
      when '=' then sign + fill * room + body
      else          fill * (room // 2) + sign + body + fill * (room - room // 2)
      end
    end

    private def format_string(s : String, spec : Spec) : String
      if (type = spec.type) && type != 's'
        fail("Unknown format code '#{type}' for object of type 'str'")
      end
      fail("Sign not allowed in string format specifier") if spec.sign
      fail("Negative zero coercion (z) not allowed in string format specifier") if spec.zero_negative
      fail("Alternate form (#) not allowed in string format specifier") if spec.alternate
      fail("'=' alignment not allowed in string format specifier") if spec.align == '='
      if grouping = spec.grouping
        fail("Cannot specify '#{grouping}' with 's'.")
      end
      if precision = spec.precision
        s = s[0, precision]
      end
      pad("", s, spec, '<')
    end

    private def sign_for(negative : Bool, spec : Spec) : String
      return "-" if negative
      case spec.sign
      when '+' then "+"
      when ' ' then " "
      else          ""
      end
    end

    private def group(digits : String, separator : Char, size : Int32) : String
      String.build do |io|
        digits.each_char_with_index do |c, i|
          io << separator if i > 0 && (digits.size - i) % size == 0
          io << c
        end
      end
    end

    # Lays out sign, prefix, integer digits and the rest, grouping the integer
    # digits (zero padding is grouped too, as CPython does).
    private def layout(sign : String, prefix : String, digits : String, rest : String,
                       spec : Spec, size : Int32) : String
      if grouping = spec.grouping
        if spec.fill == '0' && spec.align == '='
          # Zero padding shifts group boundaries, so the padded digit count
          # is solved up front (grouped size n + separators(n) grows with n)
          # and the digits are grouped once, instead of re-grouping the whole
          # digit string per added zero.
          room = spec.width - sign.size - prefix.size - rest.size
          n = digits.size
          if n < room
            grouped_size = ->(k : Int32) { k > 0 ? k + (k - 1) // size : 0 }
            lo, hi = n, room
            while lo < hi
              mid = lo + (hi - lo) // 2
              if grouped_size.call(mid) >= room
                hi = mid
              else
                lo = mid + 1
              end
            end
            digits = "0" * (lo - n) + digits
          end
        end
        digits = group(digits, grouping, size)
      end
      pad(sign + prefix, digits + rest, spec, '>')
    end

    private def format_int(n : BigInt, spec : Spec) : String
      type = spec.type || 'd'
      return format_float(n.to_f64, spec) if type.in?('e', 'E', 'f', 'F', 'g', 'G', '%')
      fail("Unknown format code '#{type}' for object of type 'int'") unless type.in?('b', 'c', 'd', 'o', 'x', 'X', 'n')
      fail("Precision not allowed in integer format specifier") if spec.precision
      fail("Negative zero coercion (z) not allowed in integer format specifier") if spec.zero_negative
      if (grouping = spec.grouping) && (type == 'n' || type == 'c' || (grouping == ',' && type != 'd'))
        fail("Cannot specify '#{grouping}' with '#{type}'.")
      end
      if type == 'c'
        fail("Sign not allowed with integer format specifier 'c'") if spec.sign
        fail("Alternate form (#) not allowed with integer format specifier 'c'") if spec.alternate
        fail("%c arg not in range(0x110000)") unless 0 <= n < 0x110000
        return pad("", n.to_i.unsafe_chr.to_s, spec, '>')
      end
      base = case type
             when 'b'      then 2
             when 'o'      then 8
             when 'x', 'X' then 16
             else               10
             end
      digits = n.abs.to_s(base)
      digits = digits.upcase if type == 'X'
      prefix = spec.alternate && base != 10 ? "0#{type}" : ""
      layout(sign_for(n < 0, spec), prefix, digits, "", spec, base == 10 ? 3 : 4)
    end

    private def format_float(f : Float64, spec : Spec) : String
      type = spec.type
      if type && !type.in?('e', 'E', 'f', 'F', 'g', 'G', 'n', '%')
        fail("Unknown format code '#{type}' for object of type 'float'")
      end
      if (grouping = spec.grouping) && type == 'n'
        fail("Cannot specify '#{grouping}' with 'n'.")
      end
      negative = !f.nan? && (f < 0 || (f == 0.0 && 1.0 / f < 0))
      magnitude = type == '%' ? f.abs * 100 : f.abs
      text = if !magnitude.finite?
               name = magnitude.nan? ? "nan" : "inf"
               type && type.in?('E', 'F', 'G') ? name.upcase : name
             else
               float_digits(magnitude, type, spec)
             end
      text += "%" if type == '%'
      negative = false if spec.zero_negative && text.matches?(/\A[0.]+(?:[eE][-+]?\d+)?%?\z/)
      digits = text.match(/\A\d+/).try(&.[0]) || ""
      return pad(sign_for(negative, spec), text, spec, '>') if digits.empty?
      layout(sign_for(negative, spec), "", digits, text[digits.size..], spec, 3)
    end

    private def c_format(conversion : Char, precision : Int32, alternate : Bool, value : Float64) : String
      ::sprintf("%#{alternate ? "#" : ""}.#{precision}#{conversion}", value)
    end

    private def float_digits(value : Float64, type : Char?, spec : Spec) : String
      case type
      when 'e', 'E', 'f', 'F', 'g', 'G'
        c_format(type.not_nil!, spec.precision || 6, spec.alternate, value)
      when 'n' then c_format('g', spec.precision || 6, spec.alternate, value)
      when '%' then c_format('f', spec.precision || 6, spec.alternate, value)
      else
        precision = spec.precision
        unless precision
          text = KrikriJinja.format_float(value)
          text = text.sub("e", ".e") if spec.alternate && !text.includes?('.')
          return text
        end
        # No presentation type: like 'g', but fixed notation keeps a digit
        # after the point and gives way to exponents one place earlier.
        precision = 1 if precision == 0
        scientific = c_format('e', precision - 1, spec.alternate, value)
        exponent = scientific.partition('e')[2].to_i
        if -4 <= exponent < precision - 1
          text = c_format('g', precision, spec.alternate, value)
          text.includes?('.') ? text : "#{text}.0"
        else
          mantissa, _, power = scientific.partition('e')
          mantissa = mantissa.rstrip('0').rstrip('.') if !spec.alternate && mantissa.includes?('.')
          "#{mantissa}e#{power}"
        end
      end
    end
  end

  def self.str_format(fmt : String, args : Array(AnyValue), kwargs : Hash(String, AnyValue) = {} of String => AnyValue,
                      markup : Bool = false) : String
    StrFormat.new(fmt, args, kwargs, markup: markup).run
  end
end
