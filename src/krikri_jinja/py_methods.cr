require "big"

module KrikriJinja
  # Python's public methods and attributes of str, list, tuple, dict, int,
  # float and bytes as templates reach them through `value.name`, with
  # CPython's argument handling and error texts. `str.encode` and
  # `int.to_bytes` produce the runtime `bytes` value; `bytes.decode` and
  # `bytes.hex` convert it back to text or display it.
  module PyMethods
    alias Args = Array(AnyValue)
    alias Kwargs = Hash(String, AnyValue)

    # Widest string a padding method builds.
    MAX_WIDTH = 50_000_000

    # The attribute or bound method *name* of a built-in value, or nil.
    # Each type's method table (below, beside its dispatch case) feeds both
    # this guard and the dispatch (krikri #99).
    def self.lookup(obj : AnyValue, name : String) : AnyValue?
      case raw = obj.raw
      when Markup
        STR_DISPATCH[name]?.try do |action|
          bind(obj, "str", name) { |args, kwargs| str_call(raw.value, action, name, args, kwargs, true) }
        end
      when String
        STR_DISPATCH[name]?.try do |action|
          bind(obj, "str", name) { |args, kwargs| str_call(raw, action, name, args, kwargs) }
        end
      when BytesValue
        BYTES_DISPATCH[name]?.try do |action|
          bind(obj, "bytes", name) { |args, kwargs| bytes_call(raw, action, name, args, kwargs) }
        end
      when Array
        LIST_DISPATCH[name]?.try do |action|
          bind_ctx(obj, "list", name) { |args, kwargs, ctx| list_call(raw, action, name, args, kwargs, ctx) }
        end
      when TupleValue
        TUPLE_DISPATCH[name]?.try do |action|
          bind(obj, "tuple", name) { |args, kwargs| tuple_call(raw.items, action, args, kwargs) }
        end
      when Hash
        DICT_DISPATCH[name]?.try do |action|
          bind(obj, "dict", name) { |args, kwargs| dict_call(raw, action, name, args, kwargs) }
        end
      when Int64, BigIntValue then int_attribute(obj, obj, "int", name)
      when Bool               then int_attribute(obj, AnyValue.new(raw ? 1_i64 : 0_i64), "bool", name)
      when Float64            then float_attribute(obj, raw, name)
      when SimpleCallable
        type_method(obj, raw.name, name)
      end
    end

    # Class and static methods read off a built-in type value (`dict`).
    private def self.type_method(owner : AnyValue, type_name : String, name : String) : AnyValue?
      if type_name == "dict" && name == "fromkeys"
        bind(owner, "type", name) { |args, kwargs| dict_call(Kwargs.new, :fromkeys, name, args, kwargs) }
      end
    end

    # Class and static methods, whose Python owner is the type itself.
    TYPE_METHODS = Set{"fromhex", "fromkeys", "from_bytes", "maketrans"}

    private def self.bind(owner : AnyValue, type : String, name : String, &block : Args, Kwargs -> AnyValue) : AnyValue
      wrap(owner, type, name, SimpleCallable.new(name) { |args, kwargs, _ctx| block.call(args, kwargs) })
    end

    private def self.bind_ctx(owner : AnyValue, type : String, name : String, &block : Args, Kwargs, Context -> AnyValue) : AnyValue
      wrap(owner, type, name, SimpleCallable.new(name) { |args, kwargs, ctx| block.call(args, kwargs, ctx) })
    end

    private def self.wrap(owner : AnyValue, type : String, name : String, target : Callable) : AnyValue
      type = "type" if TYPE_METHODS.includes?(name)
      AnyValue.new(BoundMethod.new(owner, type, name, true, target))
    end

    private def self.fail(message : String) : NoReturn
      raise TemplateError.new(message, 0)
    end

    private def self.val(x) : AnyValue
      AnyValue.new(x)
    end

    private def self.none : AnyValue
      AnyValue.new(nil)
    end

    # --- argument handling ----------------------------------------------------

    private def self.plural(n : Int32) : String
      n == 1 ? "argument" : "arguments"
    end

    private def self.no_keywords(qual : String, kwargs : Kwargs) : Nil
      fail("#{qual}() takes no keyword arguments") unless kwargs.empty?
    end

    private def self.no_args(qual : String, args : Args, kwargs : Kwargs) : Nil
      no_keywords(qual, kwargs)
      fail("#{qual}() takes no arguments (#{args.size} given)") unless args.empty?
    end

    private def self.one_arg(qual : String, args : Args, kwargs : Kwargs) : AnyValue
      no_keywords(qual, kwargs)
      fail("#{qual}() takes exactly one argument (#{args.size} given)") unless args.size == 1
      args[0]
    end

    private def self.arity(qual : String, args : Args, kwargs : Kwargs, min : Int32, max : Int32) : Nil
      no_keywords(qual, kwargs)
      short = qual.partition('.')[2]
      if min == max && args.size != min
        fail("#{short} expected #{min} #{plural(min)}, got #{args.size}")
      end
      fail("#{short} expected at least #{min} #{plural(min)}, got #{args.size}") if args.size < min
      fail("#{short} expected at most #{max} #{plural(max)}, got #{args.size}") if args.size > max
    end

    # Positional-or-keyword binding (split, splitlines, expandtabs).
    private def self.bind_params(func : String, args : Args, kwargs : Kwargs, params : Array(String)) : Array(AnyValue?)
      total = args.size + kwargs.size
      fail("#{func}() takes at most #{params.size} #{plural(params.size)} (#{total} given)") if total > params.size
      bound = Array(AnyValue?).new(params.size) { |i| args[i]? }
      kwargs.each do |key, value|
        i = params.index(key)
        fail("#{func}() got an unexpected keyword argument '#{key}'") unless i
        fail("argument for #{func}() given by name ('#{key}') and position (#{i + 1})") if i < args.size
        bound[i] = value
      end
      bound
    end

    private def self.type_name(v : AnyValue) : String
      KrikriJinja.type_label(v)
    end

    private def self.arg_type_name(v : AnyValue) : String
      v.raw.nil? ? "None" : type_name(v)
    end

    # The text of a str (or str-subclass) argument, else nil. A strict
    # undefined reports what is missing.
    private def self.str_of(v : AnyValue) : String?
      case raw = v.raw
      when String then raw
      when Markup then raw.value
      when Undefined
        raise KrikriJinja.undefined_error(raw) if raw.strict?
      end
    end

    # An argument used as an integer (Python's __index__).
    private def self.int_arg(v : AnyValue) : Int64
      if n = KrikriJinja.as_int(v.raw)
        n
      elsif v.raw.is_a?(BigIntValue)
        fail("Python int too large to convert to C ssize_t")
      else
        str_of(v)
        raise KrikriJinja.index_error(v)
      end
    end

    # A start/end slice bound, clamped the way Python's slicing does.
    private def self.slice_bound(v : AnyValue?, size : Int32, default : Int64, none_ok : Bool = true) : Int64
      return default unless v
      n = case raw = v.raw
          when Int64       then raw
          when Bool        then raw ? 1_i64 : 0_i64
          when BigIntValue then raw.negative? ? Int64::MIN // 2 : Int64::MAX // 2
          when Nil
            return default if none_ok
            fail("slice indices must be integers or have an __index__ method")
          else
            fail("slice indices must be integers or #{none_ok ? "None or " : ""}have an __index__ method")
          end
      n += size if n < 0
      n < 0 ? 0_i64 : n
    end

    private def self.iterable(v : AnyValue) : Array(AnyValue)
      case v.raw
      when Array, String, Markup, TupleValue, Hash, GeneratorValue, Undefined then KrikriJinja.to_iterable(v)
      else                                                                         fail("'#{type_name(v)}' object is not iterable")
      end
    end

    private def self.hashable!(key : AnyValue) : AnyValue
      case key.raw
      when Array, Hash then fail("unhashable type: '#{type_name(key)}'")
      else                  key
      end
    end

    private def self.strings(parts : Array(String), markup : Bool = false) : AnyValue
      val(parts.map { |p| markup ? val(Markup.new(p)) : val(p) })
    end

    private def self.str_result(s : String, markup : Bool) : AnyValue
      markup ? val(Markup.new(s)) : val(s)
    end

    # --- str ------------------------------------------------------------------

    # The one str method table (krikri #99): feeds the lookup guard and the
    # dispatch case below, grouped by arm.
    STR_DISPATCH = {
      "upper" => :recase, "lower" => :recase, "casefold" => :recase,
      "swapcase" => :recase, "capitalize" => :recase, "title" => :recase,
      "isalnum" => :predicate, "isalpha" => :predicate, "isascii" => :predicate,
      "isdecimal" => :predicate, "isdigit" => :predicate, "isidentifier" => :predicate,
      "islower" => :predicate, "isnumeric" => :predicate, "isprintable" => :predicate,
      "isspace" => :predicate, "istitle" => :predicate, "isupper" => :predicate,
      "strip" => :strip, "lstrip" => :strip, "rstrip" => :strip,
      "split" => :split, "rsplit" => :split,
      "splitlines" => :splitlines,
      "find" => :search, "rfind" => :search, "index" => :search,
      "rindex" => :search, "count" => :search,
      "startswith" => :affix, "endswith" => :affix,
      "partition" => :partition, "rpartition" => :partition,
      "removeprefix" => :affix_trim, "removesuffix" => :affix_trim,
      "replace" => :replace, "join" => :join, "format" => :format,
      "format_map" => :format_map,
      "center" => :pad, "ljust" => :pad, "rjust" => :pad,
      "zfill" => :zfill, "expandtabs" => :expandtabs,
      "maketrans" => :maketrans, "translate" => :translate, "encode" => :encode,
    } of String => Symbol

    private def self.str_call(s : String, action : Symbol, name : String, args : Args, kwargs : Kwargs, markup : Bool = false) : AnyValue
      qual = "str.#{name}"
      case action
      when :recase
        no_args(qual, args, kwargs)
        str_result(recase(s, name), markup)
      when :predicate
        no_args(qual, args, kwargs)
        val(predicate(s, name))
      when :strip      then str_strip(s, name, args, kwargs, markup)
      when :split      then str_split(s, name, args, kwargs, markup)
      when :splitlines then str_splitlines(s, args, kwargs, markup)
      when :search
        str_search(s, name, args, kwargs)
      when :affix     then str_affix_test(s, name, args, kwargs)
      when :partition then str_partition(s, name, one_arg(qual, args, kwargs), markup)
      when :affix_trim
        arg = one_arg(qual, args, kwargs)
        affix = str_of(arg) || fail("#{name}() argument must be str, not #{arg_type_name(arg)}")
        affix = KrikriJinja.escape_html(affix) if markup && arg.raw.is_a?(String)
        if name == "removeprefix"
          str_result(s.starts_with?(affix) ? s[affix.size..] : s, markup)
        else
          str_result(s.ends_with?(affix) ? s[0, s.size - affix.size] : s, markup)
        end
      when :replace then str_replace(s, args, kwargs, markup)
      when :join    then str_join(s, one_arg(qual, args, kwargs), markup)
      when :format  then str_result(KrikriJinja.str_format(s, args, kwargs, markup), markup)
      when :format_map
        mapping = one_arg(qual, args, kwargs)
        str_result(StrFormat.new(s, Args.new, mapping.raw.as?(Hash) || Kwargs.new, mapping_only: true, markup: markup).run, markup)
      when :pad   then str_pad(s, name, args, kwargs, markup)
      when :zfill then str_zfill(s, one_arg(qual, args, kwargs), markup)
      when :expandtabs
        size = bind_params("expandtabs", args, kwargs, ["tabsize"])[0]
        str_expandtabs(s, size ? int_arg(size) : 8_i64, markup)
      when :maketrans then str_maketrans(args, kwargs)
      when :translate then str_translate(s, one_arg(qual, args, kwargs), markup)
      when :encode    then str_encode(s, args, kwargs)
      else                 fail("unknown method #{name}")
      end
    end

    private def self.recase(s : String, name : String) : String
      case name
      when "upper"    then s.upcase
      when "lower"    then s.downcase
      when "casefold" then s.downcase(Unicode::CaseOptions::Fold)
      when "swapcase"
        String.build do |io|
          s.each_char do |c|
            io << (c.uppercase? ? c.to_s.downcase : (c.lowercase? ? c.to_s.upcase : c.to_s))
          end
        end
      when "capitalize"
        s.empty? ? s : s[0].titlecase.to_s + s[1..].downcase
      else
        previous_cased = false
        String.build do |io|
          s.each_char do |c|
            io << (previous_cased ? c.to_s.downcase : c.titlecase.to_s)
            previous_cased = KrikriJinja.cased_char?(c)
          end
        end
      end
    end

    private def self.space?(c : Char) : Bool
      c.whitespace? || (0x1c <= c.ord <= 0x1f) || c.ord == 0x85
    end

    private def self.digit?(c : Char) : Bool
      return true if c.to_s.matches?(/\p{Nd}/)
      o = c.ord
      o == 0xB2 || o == 0xB3 || o == 0xB9 || o == 0x2070 || (0x2074 <= o <= 0x2079) ||
        (0x2080 <= o <= 0x2089) || (0x2460 <= o <= 0x2468) || (0x2776 <= o <= 0x277E)
    end

    private def self.numeric?(c : Char) : Bool
      c.number? || "〇一二三四五六七八九十百千万億兆零壹貳參肆伍陸柒捌玖拾佰仟萬".includes?(c)
    end

    private def self.predicate(s : String, name : String) : Bool
      case name
      when "isascii"     then s.ascii_only?
      when "isprintable" then !s.matches?(/(?!\x20)[\p{C}\p{Z}]/)
      when "isidentifier"
        s.matches?(/\A[\p{L}\p{Nl}_][\p{L}\p{Nl}\p{Mn}\p{Mc}\p{Nd}\p{Pc}]*\z/)
      when "islower" then KrikriJinja.py_is_lower?(s)
      when "isupper" then KrikriJinja.py_is_upper?(s)
      when "istitle" then title_cased?(s)
      else
        return false if s.empty?
        # One whole-string pass instead of a one-char string plus a regex
        # per character (krikri #100); the digit-property codepoints mirror
        # digit?'s explicit list.
        case name
        when "isdecimal" then !s.matches?(/[^\p{Nd}]/)
        when "isdigit"   then !s.matches?(/[^\p{Nd}\x{B2}\x{B3}\x{B9}\x{2070}\x{2074}-\x{2079}\x{2080}-\x{2089}\x{2460}-\x{2468}\x{2776}-\x{277E}]/)
        else
          s.each_char.all? do |c|
            case name
            when "isalpha"   then c.letter?
            when "isnumeric" then numeric?(c)
            when "isspace"   then space?(c)
            else                  c.letter? || numeric?(c) || digit?(c)
            end
          end
        end
      end
    end

    private def self.title_cased?(s : String) : Bool
      previous_cased = false
      seen = false
      s.each_char do |c|
        if c.uppercase? || c.titlecase?
          return false if previous_cased
          previous_cased = seen = true
        elsif c.lowercase?
          return false unless previous_cased
          seen = true
        else
          previous_cased = false
        end
      end
      seen
    end

    private def self.str_strip(s : String, name : String, args : Args, kwargs : Kwargs, markup : Bool = false) : AnyValue
      arity("str.#{name}", args, kwargs, 0, 1)
      chars = nil
      if (arg = args[0]?) && !arg.raw.nil?
        chars = str_of(arg) || fail("#{name} arg must be None or str")
        chars = KrikriJinja.escape_html(chars) if markup && arg.raw.is_a?(String)
      end
      strip = ->(c : Char) { chars ? chars.includes?(c) : space?(c) }
      first = 0
      last = s.size
      if name != "rstrip"
        while first < last && strip.call(s[first])
          first += 1
        end
      end
      if name != "lstrip"
        while last > first && strip.call(s[last - 1])
          last -= 1
        end
      end
      str_result(s[first...last], markup)
    end

    private def self.str_split(s : String, name : String, args : Args, kwargs : Kwargs, markup : Bool = false) : AnyValue
      sep_arg, max_arg = bind_params(name, args, kwargs, ["sep", "maxsplit"])
      max = max_arg ? int_arg(max_arg) : -1_i64
      sep = nil
      if sep_arg && !sep_arg.raw.nil?
        sep = str_of(sep_arg) || fail("must be str or None, not #{type_name(sep_arg)}")
        fail("empty separator") if sep.empty?
      end
      # A right split is a left split of the mirrored text.
      reverse = name == "rsplit"
      text = reverse ? s.reverse : s
      parts = sep ? split_on(text, reverse ? sep.reverse : sep, max) : split_on_space(text, max)
      parts = parts.map(&.reverse).reverse! if reverse
      strings(parts, markup)
    end

    private def self.split_on(s : String, sep : String, max : Int64) : Array(String)
      parts = [] of String
      pos = 0
      while (max < 0 || parts.size < max) && (idx = s.index(sep, pos))
        parts << s[pos...idx]
        pos = idx + sep.size
      end
      parts << s[pos..]
    end

    private def self.split_on_space(s : String, max : Int64) : Array(String)
      chars = s.chars
      parts = [] of String
      i = 0
      loop do
        while i < chars.size && space?(chars[i])
          i += 1
        end
        break if i >= chars.size
        if max >= 0 && parts.size >= max
          parts << chars[i..].join
          break
        end
        j = i
        while j < chars.size && !space?(chars[j])
          j += 1
        end
        parts << chars[i...j].join
        i = j
      end
      parts
    end

    private def self.str_splitlines(s : String, args : Args, kwargs : Kwargs, markup : Bool = false) : AnyValue
      keep_arg = bind_params("splitlines", args, kwargs, ["keepends"])[0]
      keep = keep_arg ? KrikriJinja.truthy?(keep_arg) : false
      chars = s.chars
      lines = [] of String
      start = 0
      i = 0
      while i < chars.size
        c = chars[i]
        if c.in?('\n', '\r', '\v', '\f', '\u001c', '\u001d', '\u001e', '\u0085', '\u2028', '\u2029')
          term = (c == '\r' && chars[i + 1]? == '\n') ? 2 : 1
          lines << chars[start...(keep ? i + term : i)].join
          i += term
          start = i
        else
          i += 1
        end
      end
      lines << chars[start..].join if start < chars.size
      strings(lines, markup)
    end

    # The start/stop bounds the search-style methods (find/index/count,
    # startswith/endswith and list/tuple index) share (krikri #99, #123):
    # strings take None bounds, sequences reject them.
    private def self.search_bounds(size : Int32, args : Args, none_ok : Bool = true) : Tuple(Int64, Int64)
      start = slice_bound(args[1]?, size, 0_i64, none_ok: none_ok)
      stop = Math.min(slice_bound(args[2]?, size, size.to_i64, none_ok: none_ok), size.to_i64)
      {start, stop}
    end

    private def self.str_search(s : String, name : String, args : Args, kwargs : Kwargs) : AnyValue
      arity("str.#{name}", args, kwargs, 1, 3)
      sub = str_of(args[0]) || fail("#{name}() argument 1 must be str, not #{arg_type_name(args[0])}")
      start, stop = search_bounds(s.size, args)
      region = start <= stop ? s[start.to_i...stop.to_i] : nil
      if name == "count"
        return val(0_i64) unless region
        return val((region.size + 1).to_i64) if sub.empty?
        n = 0_i64
        pos = 0
        while idx = region.index(sub, pos)
          n += 1
          pos = idx + sub.size
        end
        return val(n)
      end
      found = region && (name.starts_with?('r') ? region.rindex(sub) : region.index(sub))
      return val(start + found) if found
      fail("substring not found") if name.ends_with?("index")
      val(-1_i64)
    end

    private def self.str_affix_test(s : String, name : String, args : Args, kwargs : Kwargs) : AnyValue
      arity("str.#{name}", args, kwargs, 1, 3)
      affixes = if tuple = args[0].raw.as?(TupleValue)
                  tuple.items.map do |item|
                    str_of(item) || fail("tuple for #{name} must only contain str, not #{type_name(item)}")
                  end
                else
                  [str_of(args[0]) || fail("#{name} first arg must be str or a tuple of str, not #{type_name(args[0])}")]
                end
      start, stop = search_bounds(s.size, args)
      return val(false) if start > stop
      region = s[start.to_i...stop.to_i]
      val(affixes.any? { |a| name == "startswith" ? region.starts_with?(a) : region.ends_with?(a) })
    end

    private def self.str_partition(s : String, name : String, arg : AnyValue, markup : Bool = false) : AnyValue
      sep = str_of(arg) || fail("must be str, not #{type_name(arg)}")
      sep = KrikriJinja.escape_html(sep) if markup && arg.raw.is_a?(String)
      fail("empty separator") if sep.empty?
      from_left = name == "partition"
      idx = from_left ? s.index(sep) : s.rindex(sep)
      parts = if idx
                [s[0, idx], sep, s[(idx + sep.size)..]]
              else
                from_left ? [s, "", ""] : ["", "", s]
              end
      val(TupleValue.new(parts.map { |p| markup ? val(Markup.new(p)) : val(p) }))
    end

    private def self.str_replace(s : String, args : Args, kwargs : Kwargs, markup : Bool = false) : AnyValue
      fail("replace() takes at least 2 positional arguments (#{args.size} given)") if args.size < 2
      total = args.size + kwargs.size
      fail("replace() takes at most 3 arguments (#{total} given)") if total > 3
      kwargs.each_key { |k| fail("replace() got an unexpected keyword argument '#{k}'") unless k == "count" }
      old = str_of(args[0]) || fail("replace() argument 1 must be str, not #{arg_type_name(args[0])}")
      new = str_of(args[1]) || fail("replace() argument 2 must be str, not #{arg_type_name(args[1])}")
      if markup
        old = KrikriJinja.escape_html(old) if args[0].raw.is_a?(String)
        new = KrikriJinja.escape_html(new) if args[1].raw.is_a?(String)
      end
      count_arg = args[2]? || kwargs["count"]?
      count = count_arg ? int_arg(count_arg) : -1_i64
      return str_result(count == 0 ? s : s.gsub(old, new), markup) if count <= 0
      return str_result(KrikriJinja.replace_limited(s, old, new, count), markup) unless old.empty?
      result = String.build do |io|
        done = 0_i64
        s.each_char do |c|
          if done < count
            io << new
            done += 1
          end
          io << c
        end
        io << new if done < count
      end
      str_result(result, markup)
    end

    private def self.str_join(s : String, arg : AnyValue, markup : Bool = false) : AnyValue
      case arg.raw
      when Array, String, Markup, TupleValue, Hash, GeneratorValue, Undefined
        items = KrikriJinja.to_iterable(arg)
      else
        fail("can only join an iterable")
      end
      parts = if markup
                items.map do |item|
                  if (raw = item.raw).is_a?(Markup)
                    raw.value
                  else
                    KrikriJinja.escape_html(KrikriJinja.stringify(item))
                  end
                end
              else
                items.map_with_index do |item, i|
                  str_of(item) || fail("sequence item #{i}: expected str instance, #{type_name(item)} found")
                end
              end
      str_result(parts.join(s), markup)
    end

    private def self.width!(width : Int64) : Int32
      fail("memory error") if width > MAX_WIDTH
      width < 0 ? 0 : width.to_i
    end

    private def self.str_pad(s : String, name : String, args : Args, kwargs : Kwargs, markup : Bool = false) : AnyValue
      arity("str.#{name}", args, kwargs, 1, 2)
      width = width!(int_arg(args[0]))
      fill = ' '
      if arg = args[1]?
        text = str_of(arg) || fail("The fill character must be a unicode character, not #{type_name(arg)}")
        text = KrikriJinja.escape_html(text) if markup && arg.raw.is_a?(String)
        fail("The fill character must be exactly one character long") unless text.size == 1
        fill = text[0]
      end
      pad = width - s.size
      return str_result(s, markup) if pad <= 0
      left = case name
             when "ljust" then 0
             when "rjust" then pad
             else              KrikriJinja.center_left(pad, width)
             end
      str_result(fill.to_s * left + s + fill.to_s * (pad - left), markup)
    end

    private def self.str_zfill(s : String, arg : AnyValue, markup : Bool = false) : AnyValue
      pad = width!(int_arg(arg)) - s.size
      return str_result(s, markup) if pad <= 0
      sign = s.starts_with?('-') || s.starts_with?('+') ? 1 : 0
      str_result(s[0, sign] + "0" * pad + s[sign..], markup)
    end

    private def self.str_expandtabs(s : String, tabsize : Int64, markup : Bool = false) : AnyValue
      fail("memory error") if tabsize > 0 && tabsize > MAX_WIDTH // Math.max(1, s.count('\t'))
      col = 0_i64
      result = String.build do |io|
        s.each_char do |c|
          case c
          when '\t'
            next if tabsize <= 0
            spaces = tabsize - (col % tabsize)
            spaces.times { io << ' ' }
            col += spaces
          when '\n', '\r'
            io << c
            col = 0_i64
          else
            io << c
            col += 1
          end
        end
      end
      str_result(result, markup)
    end

    private def self.str_maketrans(args : Args, kwargs : Kwargs) : AnyValue
      arity("str.maketrans", args, kwargs, 1, 3)
      table = Kwargs.new
      if args.size == 1
        mapping = args[0].raw.as?(Hash) || fail("if you give only one argument to maketrans it must be a dict")
        mapping.each do |k, v|
          case key = KrikriJinja.decode_key(k).raw
          when String
            fail("string keys in translate table must be of length 1") unless key.size == 1
            table[KrikriJinja.dict_key(val(key[0].ord.to_i64))] = v
          when Int64, Bool, BigIntValue then table[k] = v
          else                               fail("keys in translate table must be strings or integers")
          end
        end
        return val(table)
      end
      to = str_of(args[1]) || fail("maketrans() argument 2 must be str, not #{arg_type_name(args[1])}")
      from = str_of(args[0]) || fail("first maketrans argument must be a string if there is a second argument")
      deleted = ""
      if third = args[2]?
        deleted = str_of(third) || fail("maketrans() argument 3 must be str, not #{arg_type_name(third)}")
      end
      fail("the first two maketrans arguments must have equal length") unless from.size == to.size
      targets = to.chars
      from.each_char_with_index do |c, i|
        table[KrikriJinja.dict_key(val(c.ord.to_i64))] = val(targets[i].ord.to_i64)
      end
      deleted.each_char { |c| table[KrikriJinja.dict_key(val(c.ord.to_i64))] = none }
      val(table)
    end

    private def self.str_translate(s : String, table : AnyValue, markup : Bool = false) : AnyValue
      lookup = case raw = table.raw
               when Hash   then ->(o : Int32) { KrikriJinja.dict_lookup(raw, val(o.to_i64)) }
               when Array  then ->(o : Int32) { raw[o]? }
               when String then ->(o : Int32) { raw[o]?.try { |c| val(c.to_s) } }
               else             fail("'#{type_name(table)}' object is not subscriptable")
               end
      result = String.build do |io|
        s.each_char do |c|
          entry = lookup.call(c.ord)
          next io << c unless entry
          case to = entry.raw
          when Nil then next
          when Int64, Bool
            code = int_arg(entry)
            fail("character mapping must be in range(0x110000)") unless 0 <= code < 0x110000
            io << code.to_i.unsafe_chr
          when String then io << to
          when Markup then io << to.value
          else             fail("character mapping must return integer, None or str")
          end
        end
      end
      str_result(result, markup)
    end

    # --- str.encode / bytes ---------------------------------------------------

    # The one bytes method table (krikri #99): feeds the lookup guard and
    # the dispatch case below.
    BYTES_DISPATCH = {
      "decode" => :decode, "hex" => :hex,
    } of String => Symbol

    # Supported Python codecs and their aliases. Anything else raises the
    # LookupError text CPython prints ("unknown encoding: X").
    private def self.codec_name(encoding : String) : String?
      key = encoding.downcase.gsub(/[-_ ]/, "")
      case key
      when "utf8", "u8", "utf"                 then "utf-8"
      when "ascii", "usascii", "646"           then "ascii"
      when "latin1", "latin", "l1", "iso88591" then "latin-1"
      else                                          nil
      end
    end

    private def self.encoding_arg(v : AnyValue, qual : String, param : String) : String
      str_of(v) || fail("#{qual}() argument '#{param}' must be str, not #{arg_type_name(v)}")
    end

    # encode/decode's shared binding (krikri #99): the encoding/errors
    # arguments resolved to a codec name and an error-handler name.
    private def self.codec_pair(qual : String, args : Args, kwargs : Kwargs) : Tuple(String, String)
      enc_arg, err_arg = bind_params(qual, args, kwargs, ["encoding", "errors"])
      encoding = enc_arg ? encoding_arg(enc_arg, qual, "encoding") : "utf-8"
      errors = err_arg ? encoding_arg(err_arg, qual, "errors") : "strict"
      codec = codec_name(encoding) || fail("unknown encoding: #{encoding}")
      {codec, errors}
    end

    private def self.str_encode(s : String, args : Args, kwargs : Kwargs) : AnyValue
      codec, errors = codec_pair("encode", args, kwargs)
      val(BytesValue.new(encode_text(s, codec, errors)))
    end

    # The replacement bytes the two error directions write in "replace"
    # mode: '?' for encode, U+FFFD for decode.
    ENCODE_REPLACEMENT = Bytes[0x3f_u8]
    DECODE_REPLACEMENT = Bytes[0xef_u8, 0xbf_u8, 0xbd_u8]

    # One offending position's errors policy, shared by encode and decode
    # (krikri #99): strict fails with *text*, ignore skips the position,
    # replace writes *replacement*, anything else is an unknown handler.
    private def self.codec_error(io : IO, errors : String, text : String, replacement : Bytes) : Nil
      case errors
      when "strict"  then fail(text)
      when "ignore"  then nil
      when "replace" then io.write(replacement)
      else                fail("unknown error handler name '#{errors}'")
      end
    end

    private def self.encode_text(s : String, codec : String, errors : String) : Bytes
      case codec
      when "utf-8"
        BytesValue.from_string(s).bytes
      when "ascii", "latin-1"
        limit = codec == "ascii" ? 0x80 : 0x100
        io = IO::Memory.new
        s.each_char_with_index do |c, i|
          if c.ord < limit
            io.write_byte(c.ord.to_u8)
          else
            codec_error(io, errors,
              "'#{codec}' codec can't encode character '#{KrikriJinja.py_codepoint_escape(c.ord)}' in position #{i}: ordinal not in range(#{limit})",
              ENCODE_REPLACEMENT)
          end
        end
        io.to_slice.dup
      else
        fail("unknown encoding: #{codec}")
      end
    end

    private def self.bytes_call(b : BytesValue, action : Symbol, name : String, args : Args, kwargs : Kwargs) : AnyValue
      case action
      when :decode
        codec, errors = codec_pair("decode", args, kwargs)
        val(decode_bytes(b.bytes, codec, errors))
      when :hex
        bytes_hex(b.bytes, args, kwargs)
      else
        fail("unknown method #{name}")
      end
    end

    private def self.decode_bytes(bytes : Bytes, codec : String, errors : String) : String
      case codec
      when "utf-8"
        decode_utf8(bytes, errors)
      when "ascii"
        decode_ascii(bytes, errors)
      when "latin-1"
        String.build do |io|
          bytes.each { |b| io << b.to_i32.unsafe_chr }
        end
      else
        fail("unknown encoding: #{codec}")
      end
    end

    private def self.decode_ascii(bytes : Bytes, errors : String) : String
      io = IO::Memory.new
      bytes.each_with_index do |b, i|
        if b < 0x80
          io.write_byte(b)
        else
          decode_error(bytes, i, "ascii", "ordinal not in range(128)", errors, io)
        end
      end
      String.new(io.to_slice)
    end

    private def self.decode_error(bytes : Bytes, i : Int32, codec : String, reason : String,
                                  errors : String, io : IO::Memory) : Nil
      codec_error(io, errors,
        "'#{codec}' codec can't decode byte 0x#{bytes[i].to_s(16).rjust(2, '0')} in position #{i}: #{reason}",
        DECODE_REPLACEMENT)
    end

    private def self.decode_utf8(bytes : Bytes, errors : String) : String
      io = IO::Memory.new
      i = 0
      while i < bytes.size
        b = bytes[i]
        if b < 0x80
          io.write_byte(b)
          i += 1
          next
        end
        len = utf8_seq_len(bytes, i)
        if len > 0
          len.times { |k| io.write_byte(bytes[i + k]) }
          i += len
        else
          reason = (b >= 0xc2_u8 && b <= 0xf4_u8 && i + 1 >= bytes.size) ? "unexpected end of data" : "invalid start byte"
          decode_error(bytes, i, "utf-8", reason, errors, io)
          i += 1
        end
      end
      String.new(io.to_slice)
    end

    # Length of the valid UTF-8 sequence starting at *i*, or 0 when invalid.
    private def self.utf8_seq_len(bytes : Bytes, i : Int32) : Int32
      b = bytes[i]
      need = case b
             when 0x00_u8..0x7f_u8                                     then return 1
             when 0xc2_u8..0xdf_u8                                     then 2
             when 0xe0_u8, 0xe1_u8..0xec_u8, 0xed_u8, 0xee_u8..0xef_u8 then 3
             when 0xf0_u8, 0xf1_u8..0xf3_u8, 0xf4_u8                   then 4
             else                                                           return 0
             end
      return 0 if i + need > bytes.size
      b1 = bytes[i + 1]
      if b == 0xe0_u8
        return 0 unless 0xa0_u8 <= b1 <= 0xbf_u8
      elsif b == 0xed_u8
        return 0 unless 0x80_u8 <= b1 <= 0x9f_u8
      elsif b == 0xf0_u8
        return 0 unless 0x90_u8 <= b1 <= 0xbf_u8
      elsif b == 0xf4_u8
        return 0 unless 0x80_u8 <= b1 <= 0x8f_u8
      else
        return 0 unless 0x80_u8 <= b1 <= 0xbf_u8
      end
      j = 2
      while j < need
        return 0 unless 0x80_u8 <= bytes[i + j] <= 0xbf_u8
        j += 1
      end
      need
    end

    private def self.bytes_hex(b : Bytes, args : Args, kwargs : Kwargs) : AnyValue
      sep_arg, bps_arg = bind_params("hex", args, kwargs, ["sep", "bytes_per_sep"])
      sep = ""
      if sep_arg
        text = str_of(sep_arg)
        fail("object of type '#{type_name(sep_arg)}' has no len()") unless text
        fail("sep must be length 1.") unless text.size == 1
        sep = text
      end
      bps = bps_arg ? int_arg(bps_arg) : 1_i64
      hex = String.build do |io|
        b.each_with_index do |byte, i|
          if i > 0 && !sep.empty? && bps != 0
            step = bps.abs
            boundary = bps > 0 ? ((b.size - i) % step == 0) : (i % step == 0)
            io << sep if boundary
          end
          io << KrikriJinja.py_hex_pair(byte)
        end
      end
      val(hex)
    end

    # --- list and tuple -------------------------------------------------------

    private def self.count_of(items : Args, needle : AnyValue) : AnyValue
      val(items.count { |x| KrikriJinja.values_equal(x, needle) }.to_i64)
    end

    private def self.position(items : Args, args : Args) : Int64?
      from, to = search_bounds(items.size, args, none_ok: false)
      i = from
      while i < to
        return i if KrikriJinja.values_equal(items[i.to_i], args[0])
        i += 1
      end
    end

    # The one list/tuple method tables (krikri #99): feed the lookup guard
    # and the dispatch cases below.
    LIST_DISPATCH = {
      "append" => :append, "clear" => :clear, "copy" => :copy,
      "count" => :count, "extend" => :extend, "index" => :index,
      "insert" => :insert, "pop" => :pop, "remove" => :remove,
      "reverse" => :reverse, "sort" => :sort,
    } of String => Symbol
    TUPLE_DISPATCH = {
      "count" => :count, "index" => :index,
    } of String => Symbol

    private def self.tuple_call(items : Args, action : Symbol, args : Args, kwargs : Kwargs) : AnyValue
      case action
      when :count
        count_of(items, one_arg("tuple.count", args, kwargs))
      else
        arity("tuple.index", args, kwargs, 1, 3)
        val(position(items, args) || fail("tuple.index(x): x not in tuple"))
      end
    end

    private def self.list_call(a : Args, action : Symbol, name : String, args : Args, kwargs : Kwargs, ctx : Context) : AnyValue
      qual = "list.#{name}"
      case action
      when :append
        a << one_arg(qual, args, kwargs)
      when :clear
        no_args(qual, args, kwargs)
        a.clear
      when :copy
        no_args(qual, args, kwargs)
        return val(a.dup)
      when :count
        return count_of(a, one_arg(qual, args, kwargs))
      when :extend
        a.concat(iterable(one_arg(qual, args, kwargs)).dup)
      when :index
        arity(qual, args, kwargs, 1, 3)
        return val(position(a, args) || fail("#{KrikriJinja.stringify_repr(args[0])} is not in list"))
      when :insert
        arity(qual, args, kwargs, 2, 2)
        i = int_arg(args[0])
        i += a.size if i < 0
        a.insert(i.clamp(0_i64, a.size.to_i64).to_i, args[1])
      when :pop
        arity(qual, args, kwargs, 0, 1)
        i = args[0]? ? int_arg(args[0]) : -1_i64
        fail("pop from empty list") if a.empty?
        i += a.size if i < 0
        fail("pop index out of range") unless 0 <= i < a.size
        return a.delete_at(i.to_i)
      when :remove
        needle = one_arg(qual, args, kwargs)
        idx = a.index { |x| KrikriJinja.values_equal(x, needle) }
        fail("list.remove(x): x not in list") unless idx
        a.delete_at(idx)
      when :reverse
        no_args(qual, args, kwargs)
        a.reverse!
      else
        list_sort(a, args, kwargs, ctx)
      end
      none
    end

    private def self.list_sort(a : Args, args : Args, kwargs : Kwargs, ctx : Context) : Nil
      total = args.size + kwargs.size
      fail("sort() takes at most 2 arguments (#{total} given)") if total > 2
      fail("sort() takes no positional arguments") unless args.empty?
      kwargs.each_key { |k| fail("sort() got an unexpected keyword argument '#{k}'") unless k.in?("key", "reverse") }
      reverse = kwargs["reverse"]?.try { |r| KrikriJinja.truthy?(r) } || false
      key = kwargs["key"]?
      key = nil if key && key.raw.nil?
      if key && (undefined = key.raw.as?(Undefined))
        raise KrikriJinja.undefined_error(undefined)
      end
      if key
        unless a.empty?
          func = key.raw.as?(Callable) || fail("'#{type_name(key)}' object is not callable")
          pairs = a.map { |item| {func.call([item], Kwargs.new, ctx), item} }
          # The shared stable sort (krikri #99) keeps equal items in their input
          # order and leaves the list intact when a comparison fails.
          a.replace(KrikriJinja.stable_sort(pairs, reverse: reverse) { |x, y| KrikriJinja.compare_values(x[0], y[0]) }.map { |p| p[1] })
        end
      else
        a.replace(KrikriJinja.stable_sort(a, reverse: reverse) { |x, y| KrikriJinja.compare_values(x, y) })
      end
    end

    # --- dict -----------------------------------------------------------------

    # The one dict method table (krikri #99): feeds the lookup guard and the
    # dispatch case below.
    DICT_DISPATCH = {
      "keys" => :keys, "values" => :values, "items" => :items,
      "copy" => :copy, "clear" => :clear, "get" => :get,
      "pop" => :pop, "popitem" => :popitem, "setdefault" => :setdefault,
      "fromkeys" => :fromkeys, "update" => :update,
    } of String => Symbol

    private def self.dict_call(raw : Kwargs, action : Symbol, name : String, args : Args, kwargs : Kwargs) : AnyValue
      qual = "dict.#{name}"
      case action
      when :keys
        no_args(qual, args, kwargs)
        val(raw.keys.map { |k| KrikriJinja.decode_key(k) })
      when :values
        no_args(qual, args, kwargs)
        val(raw.values)
      when :items
        no_args(qual, args, kwargs)
        val(KrikriJinja.decoded_pair_values(raw))
      when :copy
        no_args(qual, args, kwargs)
        val(raw.dup)
      when :clear
        no_args(qual, args, kwargs)
        raw.clear
        none
      when :get
        arity(qual, args, kwargs, 1, 2)
        KrikriJinja.dict_lookup(raw, hashable!(args[0])) || args[1]? || none
      when :pop
        arity(qual, args, kwargs, 1, 2)
        if stored = KrikriJinja.dict_lookup_key(raw, hashable!(args[0]))
          raw.delete(stored) || none
        else
          args[1]? || fail(KrikriJinja.stringify_repr(args[0]))
        end
      when :popitem
        no_args(qual, args, kwargs)
        # A KeyError's text is the repr of its argument.
        stored = raw.last_key? || fail("'popitem(): dictionary is empty'")
        value = raw.delete(stored) || none
        val(TupleValue.new([KrikriJinja.decode_key(stored), value]))
      when :setdefault
        arity(qual, args, kwargs, 1, 2)
        key = hashable!(args[0])
        KrikriJinja.dict_lookup(raw, key) ||
          (raw[KrikriJinja.dict_assign_key(raw, key)] = args[1]? || none)
      when :fromkeys
        arity(qual, args, kwargs, 1, 2)
        value = args[1]? || none
        result = Kwargs.new
        iterable(args[0]).each do |key|
          result[KrikriJinja.dict_assign_key(result, hashable!(key))] = value
        end
        val(result)
      else
        dict_update(raw, args, kwargs)
      end
    end

    private def self.dict_update(raw : Kwargs, args : Args, kwargs : Kwargs) : AnyValue
      fail("update expected at most 1 argument, got #{args.size}") if args.size > 1
      if other = args[0]?
        if mapping = other.raw.as?(Hash)
          mapping.each { |key, value| raw[key] = value }
        else
          iterable(other).each_with_index do |pair, i|
            elems = KrikriJinja.unpack_pair(pair) do |kind, _item, size|
              case kind
              when :undefined, :not_sequence
                fail("cannot convert dictionary update sequence element ##{i} to a sequence")
              else
                fail("dictionary update sequence element ##{i} has length #{size}; 2 is required")
              end
            end
            raw[KrikriJinja.dict_assign_key(raw, hashable!(elems[0]))] = elems[1]
          end
        end
      end
      kwargs.each { |key, value| raw[KrikriJinja.dict_key(val(key))] = value }
      none
    end

    # --- int and float --------------------------------------------------------

    # The one int/float method tables (krikri #99): feed the lookup guards
    # and the dispatch cases below.
    INT_DISPATCH = {
      "as_integer_ratio" => :as_integer_ratio, "bit_count" => :bit_count,
      "bit_length" => :bit_length, "conjugate" => :conjugate,
      "from_bytes" => :from_bytes, "is_integer" => :is_integer,
      "to_bytes" => :to_bytes,
    } of String => Symbol
    FLOAT_DISPATCH = {
      "as_integer_ratio" => :as_integer_ratio, "conjugate" => :conjugate,
      "fromhex" => :fromhex, "hex" => :hex, "is_integer" => :is_integer,
    } of String => Symbol

    private def self.int_of(n : BigInt) : AnyValue
      val(BigIntValue.parse(n.to_s))
    end

    private def self.int_attribute(owner : AnyValue, value : AnyValue, type : String, name : String) : AnyValue?
      case name
      when "real", "numerator" then value
      when "imag"              then val(0_i64)
      when "denominator"       then val(1_i64)
      else
        INT_DISPATCH[name]?.try do |action|
          bind(owner, type, name) { |args, kwargs| int_call(value, action, name, args, kwargs) }
        end
      end
    end

    private def self.int_call(value : AnyValue, action : Symbol, name : String, args : Args, kwargs : Kwargs) : AnyValue
      case action
      when :from_bytes then int_from_bytes(args, kwargs)
      when :to_bytes   then int_to_bytes(value, args, kwargs)
      when :conjugate
        no_args("int.#{name}", args, kwargs)
        value
      when :is_integer
        no_args("int.#{name}", args, kwargs)
        val(true)
      when :as_integer_ratio
        no_args("int.#{name}", args, kwargs)
        val(TupleValue.new([value, val(1_i64)]))
      else
        no_args("int.#{name}", args, kwargs)
        if n = value.raw.as?(Int64)
          mag = n < 0 ? (~n).to_u64 + 1_u64 : n.to_u64
          count = if name == "bit_count"
                    mag.popcount.to_i64
                  elsif mag == 0_u64
                    0_i64
                  else
                    (64 - mag.leading_zeros_count).to_i64
                  end
          val(count)
        else
          digits = BigInt.new(KrikriJinja.stringify(value)).abs.to_s(2)
          digits = "" if digits == "0"
          val((name == "bit_count" ? digits.count('1') : digits.size).to_i64)
        end
      end
    end

    # The binding preamble int.from_bytes/int.to_bytes share (krikri #99):
    # total and positional arity, in CPython's order.
    private def self.bytes_arity(qual : String, args : Args, kwargs : Kwargs) : Nil
      total = args.size + kwargs.size
      fail("#{qual}() takes at most 3 arguments (#{total} given)") if total > 3
      fail("#{qual}() takes at most 2 positional arguments (#{args.size} given)") if args.size > 2
    end

    # The 'byteorder' argument both share: a str, 'little' or 'big',
    # defaulting to big.
    private def self.byteorder_arg(qual : String, arg : AnyValue?) : String
      return "big" unless arg
      order = str_of(arg) || fail("#{qual}() argument 'byteorder' must be str, not #{arg_type_name(arg)}")
      fail("byteorder must be either 'little' or 'big'") unless order.in?("little", "big")
      order
    end

    private def self.signed_flag(kwargs : Kwargs) : Bool
      kwargs["signed"]?.try { |s| KrikriJinja.truthy?(s) } || false
    end

    private def self.int_from_bytes(args : Args, kwargs : Kwargs) : AnyValue
      bytes_arity("from_bytes", args, kwargs)
      source = args[0]? || kwargs["bytes"]? || fail("from_bytes() missing required argument 'bytes' (pos 1)")
      kwargs.each_key do |k|
        fail("from_bytes() got an unexpected keyword argument '#{k}'") unless k.in?("bytes", "byteorder", "signed")
      end
      order = byteorder_arg("from_bytes", args[1]? || kwargs["byteorder"]?)
      signed = signed_flag(kwargs)
      bytes = case source.raw
              when BytesValue then source.raw.as(BytesValue).bytes
              when String, Markup
                fail("cannot convert '#{type_name(source)}' object to bytes")
              when Array, TupleValue, GeneratorValue, Hash
                items = KrikriJinja.to_iterable(source)
                raw_bytes = Bytes.new(items.size, 0_u8)
                items.each_with_index do |item, i|
                  byte = int_arg(item)
                  fail("bytes must be in range(0, 256)") unless 0 <= byte <= 255
                  raw_bytes[i] = byte.to_u8
                end
                raw_bytes
              else
                fail("cannot convert '#{type_name(source)}' object to bytes")
              end
      ordered = order == "little" ? Bytes.new(bytes.size) { |i| bytes[bytes.size - 1 - i] } : bytes
      return val(0_i64) if ordered.empty?
      hex = String.build do |io|
        ordered.each { |b| io << KrikriJinja.py_hex_pair(b) }
      end
      n = BigInt.new(hex, 16)
      n -= BigInt.new(1) << (8 * ordered.size) if signed && ordered[0] >= 128
      int_of(n)
    end

    private def self.int_to_bytes(value : AnyValue, args : Args, kwargs : Kwargs) : AnyValue
      bytes_arity("to_bytes", args, kwargs)
      kwargs.each_key do |k|
        fail("to_bytes() got an unexpected keyword argument '#{k}'") unless k.in?("length", "byteorder", "signed")
      end
      length = 1_i64
      if arg = args[0]? || kwargs["length"]?
        length = int_arg(arg)
      end
      fail("length argument must be non-negative") if length < 0
      order = byteorder_arg("to_bytes", args[1]? || kwargs["byteorder"]?)
      signed = signed_flag(kwargs)
      fail("memory error") if length > MAX_WIDTH
      n = BigInt.new(KrikriJinja.stringify(value))
      zero = BigInt.new(0)
      minus_one = BigInt.new(-1)
      if length == 0
        if signed
          fail("int too big to convert") unless n == zero || n == minus_one
        elsif n < zero
          fail("can't convert negative int to unsigned")
        elsif n > zero
          fail("int too big to convert")
        end
        return val(BytesValue.new(Bytes.empty))
      end
      bits = 8 * length
      if n < zero
        fail("can't convert negative int to unsigned") unless signed
        fail("int too big to convert") if n < -(BigInt.new(1) << (bits - 1))
        n += BigInt.new(1) << bits
      else
        limit = signed ? (BigInt.new(1) << (bits - 1)) : (BigInt.new(1) << bits)
        fail("int too big to convert") if n >= limit
      end
      hex = n.to_s(16)
      hex = "0" + hex if hex.size.odd?
      result = Bytes.new(length.to_i32, 0_u8)
      count = hex.size // 2
      count.times do |i|
        result[length.to_i32 - count + i] = hex[i * 2, 2].to_u8(16)
      end
      result.reverse! if order == "little"
      val(BytesValue.new(result))
    end

    private def self.float_attribute(owner : AnyValue, f : Float64, name : String) : AnyValue?
      case name
      when "real" then val(f)
      when "imag" then val(0.0)
      else
        FLOAT_DISPATCH[name]?.try do |action|
          bind(owner, "float", name) { |args, kwargs| float_call(f, action, name, args, kwargs) }
        end
      end
    end

    private def self.float_call(f : Float64, action : Symbol, name : String, args : Args, kwargs : Kwargs) : AnyValue
      qual = "float.#{name}"
      case action
      when :fromhex
        float_fromhex(one_arg(qual, args, kwargs))
      when :conjugate
        no_args(qual, args, kwargs)
        val(f)
      when :is_integer
        no_args(qual, args, kwargs)
        val(f.finite? && f == f.trunc)
      when :hex
        no_args(qual, args, kwargs)
        val(float_hex(f))
      else
        no_args(qual, args, kwargs)
        float_ratio(f)
      end
    end

    private def self.float_ratio(f : Float64) : AnyValue
      fail("cannot convert NaN to integer ratio") if f.nan?
      fail("cannot convert Infinity to integer ratio") if f.infinite?
      fraction, exponent = Math.frexp(f)
      numerator = BigInt.new((fraction * 9007199254740992.0).to_i64)
      exponent -= 53
      denominator = BigInt.new(1)
      if numerator == 0
        exponent = 0
      else
        while numerator.even?
          numerator >>= 1
          exponent += 1
        end
      end
      exponent >= 0 ? (numerator <<= exponent) : (denominator <<= -exponent)
      val(TupleValue.new([int_of(numerator), int_of(denominator)]))
    end

    private def self.float_hex(f : Float64) : String
      return KrikriJinja.format_float(f) unless f.finite?
      bits = f.unsafe_as(UInt64)
      sign = bits >> 63 == 1 ? "-" : ""
      exponent = ((bits >> 52) & 0x7ff).to_i
      mantissa = bits & ((1_u64 << 52) - 1)
      return "#{sign}0x0.0p+0" if exponent == 0 && mantissa == 0
      lead = exponent == 0 ? 0 : 1
      power = exponent == 0 ? -1022 : exponent - 1023
      "#{sign}0x#{lead}.#{mantissa.to_s(16).rjust(13, '0')}p#{power < 0 ? "" : "+"}#{power}"
    end

    private def self.float_fromhex(arg : AnyValue) : AnyValue
      text = (str_of(arg) || fail("bad argument type for built-in operation")).strip
      case text.downcase
      when "inf", "+inf", "infinity", "+infinity" then return val(Float64::INFINITY)
      when "-inf", "-infinity"                    then return val(-Float64::INFINITY)
      when "nan", "+nan", "-nan"                  then return val(Float64::NAN)
      end
      m = text.match(/\A([-+])?(?:0[xX])?([0-9a-fA-F]*)(?:\.([0-9a-fA-F]*))?(?:[pP]([-+]?\d+))?\z/)
      digits = m ? "#{m[2]}#{m[3]?}" : ""
      fail("invalid hexadecimal floating-point string") if !m || digits.empty?
      mantissa = BigInt.new(digits, 16)
      exponent = (m[4]?.try(&.to_i64?) || (m[4]?.try(&.starts_with?('-')) ? -1_000_000_i64 : (m[4]? ? 1_000_000_i64 : 0_i64)))
      exponent = exponent.clamp(-1_000_000_i64, 1_000_000_i64) - 4 * (m[3]?.try(&.size) || 0)
      result = scaled_float(mantissa, exponent)
      fail("hexadecimal value too large to represent as a float") if result.infinite?
      val(m[1]? == "-" ? -result : result)
    end

    # mantissa * 2**exponent, rounded half to even.
    private def self.scaled_float(mantissa : BigInt, exponent : Int64) : Float64
      return 0.0 if mantissa == 0
      bits = mantissa.to_s(2).size.to_i64
      return Float64::INFINITY if bits + exponent > 1100
      return 0.0 if bits + exponent < -1100
      precision = Math.min(53_i64, bits + exponent + 1074)
      shift = bits - precision
      if shift > 0
        quotient = mantissa >> shift.to_i
        rest = mantissa - (quotient << shift.to_i)
        half = BigInt.new(1) << (shift.to_i - 1)
        quotient += 1 if rest > half || (rest == half && quotient.odd?)
        mantissa = quotient
        exponent += shift
      end
      Math.ldexp(mantissa.to_u64.to_f64, exponent.to_i)
    end
  end
end
