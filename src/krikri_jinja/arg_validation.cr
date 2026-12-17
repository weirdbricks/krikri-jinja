module KrikriJinja
  # Python-equivalent argument binding for built-in filters and tests.
  #
  # Jinja2's built-ins are Python functions, so CPython rejects an unknown
  # keyword, a duplicate positional/keyword argument, or too many/few
  # positional arguments with a TypeError before the filter/test body runs.
  # The engine's FilterFn/TestFn shape receives already-split args/kwargs and
  # would otherwise silently ignore them (`join(sep=',')` rendered "ab",
  # `first(2)` rendered the first item). Signatures below describe the Python
  # function each filter/test stands for, so the error text matches what
  # Jinja2/ansible surface.
  module ArgValidation
    record Signature, func : String, min_total : Int32, max_total : Int32,
      implicit : Int32, keywords : Array(String), style : Symbol = :py,
      op_name : String? = nil, pos_names : Array(String) = [] of String

    private def self.py(func : String, min_total : Int32, max_total : Int32, implicit : Int32,
                        keywords : Array(String) = [] of String, pos : Array(String) = [] of String) : Signature
      Signature.new(func, min_total, max_total, implicit, keywords, :py, nil, pos)
    end

    private def self.builtin(func : String, min_total : Int32, max_total : Int32, implicit : Int32) : Signature
      Signature.new(func, min_total, max_total, implicit, [] of String, :builtin)
    end

    private def self.operator(op : String, implicit : Int32) : Signature
      Signature.new(op, 2, 2, implicit, [] of String, :operator, op)
    end

    FILTER_SIGS = {
      "upper"          => py("do_upper", 1, 1, 1),
      "lower"          => py("do_lower", 1, 1, 1),
      "capitalize"     => py("do_capitalize", 1, 1, 1),
      "title"          => py("do_title", 1, 1, 1),
      "trim"           => py("do_trim", 1, 2, 1, ["chars"], ["chars"]),
      "length"         => builtin("len", 1, 1, 1),
      "count"          => builtin("len", 1, 1, 1),
      "string"         => builtin("soft_str", 1, 1, 1),
      "escape"         => builtin("escape", 1, 1, 1),
      "e"              => builtin("escape", 1, 1, 1),
      "forceescape"    => py("do_forceescape", 1, 1, 1),
      "safe"           => py("do_mark_safe", 1, 1, 1),
      "int"            => py("do_int", 1, 3, 1, ["default", "base"], ["default", "base"]),
      "float"          => py("do_float", 1, 2, 1, ["default"], ["default"]),
      "list"           => py("sync_do_list", 1, 1, 1),
      "join"           => py("sync_do_join", 2, 4, 2, ["d", "attribute"], ["d", "attribute"]),
      "default"        => py("do_default", 1, 3, 1, ["default_value", "boolean"], ["default_value", "boolean"]),
      "d"              => py("do_default", 1, 3, 1, ["default_value", "boolean"], ["default_value", "boolean"]),
      "first"          => py("sync_do_first", 2, 2, 2),
      "last"           => py("do_last", 2, 2, 2),
      "reverse"        => py("do_reverse", 1, 1, 1),
      "unique"         => py("sync_do_unique", 2, 4, 2, ["case_sensitive", "attribute"], ["case_sensitive", "attribute"]),
      "min"            => py("do_min", 2, 4, 2, ["case_sensitive", "attribute"], ["case_sensitive", "attribute"]),
      "max"            => py("do_max", 2, 4, 2, ["case_sensitive", "attribute"], ["case_sensitive", "attribute"]),
      "sort"           => py("do_sort", 2, 5, 2, ["reverse", "case_sensitive", "attribute"], ["reverse", "case_sensitive", "attribute"]),
      "sum"            => py("sync_do_sum", 2, 4, 2, ["attribute", "start"], ["attribute", "start"]),
      "abs"            => builtin("abs", 1, 1, 1),
      "round"          => py("do_round", 1, 3, 1, ["precision", "method"], ["precision", "method"]),
      "replace"        => py("do_replace", 4, 5, 2, ["old", "new", "count"], ["old", "new", "count"]),
      "truncate"       => py("do_truncate", 2, 6, 2, ["length", "killwords", "end", "leeway"], ["length", "killwords", "end", "leeway"]),
      "wordcount"      => py("do_wordcount", 1, 1, 1),
      "indent"         => py("do_indent", 1, 4, 1, ["width", "first", "blank"], ["width", "first", "blank"]),
      "striptags"      => py("do_striptags", 1, 1, 1),
      "urlencode"      => py("do_urlencode", 1, 1, 1),
      "items"          => py("do_items", 1, 1, 1),
      "groupby"        => py("sync_do_groupby", 3, 5, 2, ["attribute", "default", "case_sensitive"], ["attribute", "default", "case_sensitive"]),
      "batch"          => py("do_batch", 2, 3, 1, ["linecount", "fill_with"], ["linecount", "fill_with"]),
      "slice"          => py("sync_do_slice", 2, 3, 1, ["slices", "fill_with"], ["slices", "fill_with"]),
      "attr"           => py("do_attr", 3, 3, 2, ["name"], ["name"]),
      "tojson"         => py("do_tojson", 2, 3, 2, ["indent"], ["indent"]),
      "xmlattr"        => py("do_xmlattr", 2, 3, 2, ["autospace"], ["autospace"]),
      "wordwrap"       => py("do_wordwrap", 2, 6, 2, ["width", "break_long_words", "wrapstring", "break_on_hyphens"], ["width", "break_long_words", "wrapstring", "break_on_hyphens"]),
      "dictsort"       => py("do_dictsort", 1, 4, 1, ["case_sensitive", "by", "reverse"], ["case_sensitive", "by", "reverse"]),
      "filesizeformat" => py("do_filesizeformat", 1, 2, 1, ["binary"], ["binary"]),
      "center"         => py("do_center", 1, 2, 1, ["width"], ["width"]),
      "pprint"         => py("do_pprint", 1, 1, 1),
      "urlize"         => py("do_urlize", 2, 7, 2, ["trim_url_limit", "nofollow", "target", "rel", "extra_schemes"], ["trim_url_limit", "nofollow", "target", "rel", "extra_schemes"]),
    } of String => Signature

    TEST_SIGS = {
      "defined"     => py("test_defined", 1, 1, 1),
      "undefined"   => py("test_undefined", 1, 1, 1),
      "none"        => py("test_none", 1, 1, 1),
      "even"        => py("test_even", 1, 1, 1),
      "odd"         => py("test_odd", 1, 1, 1),
      "divisibleby" => py("test_divisibleby", 2, 2, 1, ["num"], ["num"]),
      "string"      => py("test_string", 1, 1, 1),
      "number"      => py("test_number", 1, 1, 1),
      "integer"     => py("test_integer", 1, 1, 1),
      "float"       => py("test_float", 1, 1, 1),
      "boolean"     => py("test_boolean", 1, 1, 1),
      "mapping"     => py("test_mapping", 1, 1, 1),
      "sequence"    => py("test_sequence", 1, 1, 1),
      "iterable"    => py("test_iterable", 1, 1, 1),
      "callable"    => builtin("callable", 1, 1, 1),
      "sameas"      => py("test_sameas", 2, 2, 1, ["other"], ["other"]),
      "true"        => py("test_true", 1, 1, 1),
      "false"       => py("test_false", 1, 1, 1),
      "eq"          => operator("eq", 1),
      "equalto"     => operator("eq", 1),
      "=="          => operator("eq", 1),
      "ne"          => operator("ne", 1),
      "!="          => operator("ne", 1),
      "lt"          => operator("lt", 1),
      "lessthan"    => operator("lt", 1),
      "<"           => operator("lt", 1),
      "le"          => operator("le", 1),
      "<="          => operator("le", 1),
      "gt"          => operator("gt", 1),
      "greaterthan" => operator("gt", 1),
      ">"           => operator("gt", 1),
      "ge"          => operator("ge", 1),
      ">="          => operator("ge", 1),
      "in"          => py("test_in", 2, 2, 1, ["seq"], ["seq"]),
      "lower"       => py("test_lower", 1, 1, 1),
      "upper"       => py("test_upper", 1, 1, 1),
      "escaped"     => py("test_escaped", 1, 1, 1),
      "filter"      => py("test_filter", 2, 2, 2),
      "test"        => py("test_test", 2, 2, 2),
    } of String => Signature

    def self.validate_filter(name : String, args : Array(AnyValue), kwargs : Hash(String, AnyValue)) : Nil
      if sig = FILTER_SIGS[short_name(name)]?
        validate(sig, args, kwargs)
      end
    end

    def self.validate_test(name : String, args : Array(AnyValue), kwargs : Hash(String, AnyValue)) : Nil
      if sig = TEST_SIGS[short_name(name)]?
        validate(sig, args, kwargs)
      end
    end

    private def self.short_name(name : String) : String
      short = name.count('.') >= 2 ? name.rpartition('.')[2] : name
      short.downcase
    end

    private def self.validate(sig : Signature, args : Array(AnyValue), kwargs : Hash(String, AnyValue)) : Nil
      unless kwargs.empty?
        case sig.style
        when :builtin
          raise TemplateError.new("#{sig.func}() takes no keyword arguments", 0, kind: ErrorKind::Type)
        when :operator
          raise TemplateError.new("_operator.#{sig.op_name}() takes no keyword arguments", 0, kind: ErrorKind::Type)
        else
          if unknown = kwargs.keys.find { |key| !sig.keywords.includes?(key) }
            raise TemplateError.new("#{sig.func}() got an unexpected keyword argument '#{unknown}'", 0, kind: ErrorKind::Type)
          end
          sig.pos_names.each_with_index do |pname, index|
            if index < args.size && kwargs.has_key?(pname)
              raise TemplateError.new("#{sig.func}() got multiple values for argument '#{pname}'", 0, kind: ErrorKind::Type)
            end
          end
        end
      end
      explicit_min = sig.min_total - sig.implicit
      explicit_max = sig.max_total - sig.implicit
      missing = [] of String
      explicit_min.times do |index|
        pname = sig.pos_names[index]?
        next if index < args.size
        next if pname && kwargs.has_key?(pname)
        missing << (pname || "argument")
      end
      unless missing.empty?
        if sig.style == :operator
          raise TemplateError.new("#{sig.op_name} expected #{sig.max_total} arguments, got #{args.size + sig.implicit}", 0, kind: ErrorKind::Type)
        elsif sig.style == :builtin
          raise TemplateError.new("#{sig.func}() takes exactly one argument (#{args.size + sig.implicit} given)", 0, kind: ErrorKind::Type)
        end
        if missing.size == 1
          raise TemplateError.new("#{sig.func}() missing 1 required positional argument: '#{missing[0]}'", 0, kind: ErrorKind::Type)
        end
        quoted = missing.map { |name| "'#{name}'" }
        list = "#{quoted[0..-2].join(", ")} and #{quoted[-1]}"
        raise TemplateError.new("#{sig.func}() missing #{missing.size} required positional arguments: #{list}", 0, kind: ErrorKind::Type)
      end
      return if args.size <= explicit_max
      given = args.size + sig.implicit
      case sig.style
      when :builtin
        if sig.max_total == 1
          raise TemplateError.new("#{sig.func}() takes exactly one argument (#{given} given)", 0, kind: ErrorKind::Type)
        end
        raise TemplateError.new("#{sig.func}() takes at most #{sig.max_total} positional arguments (#{given} given)", 0, kind: ErrorKind::Type)
      when :operator
        raise TemplateError.new("#{sig.op_name} expected #{sig.max_total} arguments, got #{given}", 0, kind: ErrorKind::Type)
      else
        if sig.min_total == sig.max_total
          noun = sig.max_total == 1 ? "argument" : "arguments"
          raise TemplateError.new("#{sig.func}() takes #{sig.max_total} positional #{noun} but #{given} were given", 0, kind: ErrorKind::Type)
        end
        raise TemplateError.new("#{sig.func}() takes from #{sig.min_total} to #{sig.max_total} positional arguments but #{given} were given", 0, kind: ErrorKind::Type)
      end
    end
  end
end
