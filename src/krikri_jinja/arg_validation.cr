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
    # *forward* marks a filter that forwards its keyword arguments to an
    # inner callable (`map`/`select`/`format` pass them to the filter/test they
    # invoke), so unexpected keywords are the inner callable's binding error,
    # not this filter's.
    record Signature, func : String, min_total : Int32, max_total : Int32?,
      implicit : Int32, keywords : Array(String), style : Symbol = :py,
      op_name : String? = nil, pos_names : Array(String) = [] of String,
      keyword_owner : String? = nil, forward : Bool = false

    # One name list per signature (krikri #99): *names* serves as both the
    # accepted keyword set and the positional slot names, unless the
    # signature is keyword-only (*keyword_only*), which keeps the keyword
    # set but no positional slots.
    private def self.py(func : String, min_total : Int32, max_total : Int32, implicit : Int32,
                        names : Array(String) = [] of String, keyword_only : Bool = false) : Signature
      Signature.new(func, min_total, max_total, implicit, names, :py, nil,
        keyword_only ? [] of String : names)
    end

    private def self.builtin(func : String, min_total : Int32, max_total : Int32, implicit : Int32) : Signature
      Signature.new(func, min_total, max_total, implicit, [] of String, :builtin)
    end

    private def self.operator(op : String, implicit : Int32) : Signature
      Signature.new(op, 2, 2, implicit, [] of String, :operator, op)
    end

    # A kwargs-forwarding dispatcher: the piped value is the only implicit
    # argument, positional arguments are variadic (the inner callable binds
    # them), and keywords pass straight through to the inner callable.
    private def self.forwarded(func : String) : Signature
      Signature.new(func, 1, nil, 1, [] of String, :py, nil, [] of String, nil, true)
    end

    FILTER_SIGS = begin
      sigs = {
        "upper"          => py("do_upper", 1, 1, 1),
        "lower"          => py("do_lower", 1, 1, 1),
        "capitalize"     => py("do_capitalize", 1, 1, 1),
        "title"          => py("do_title", 1, 1, 1),
        "trim"           => py("do_trim", 1, 2, 1, ["chars"]),
        "length"         => builtin("len", 1, 1, 1),
        "count"          => builtin("len", 1, 1, 1),
        "string"         => builtin("soft_str", 1, 1, 1),
        "escape"         => builtin("escape", 1, 1, 1),
        "forceescape"    => py("do_forceescape", 1, 1, 1),
        "safe"           => py("do_mark_safe", 1, 1, 1),
        "int"            => py("do_int", 1, 3, 1, ["default", "base"]),
        "float"          => py("do_float", 1, 2, 1, ["default"]),
        "list"           => py("sync_do_list", 1, 1, 1),
        "join"           => py("sync_do_join", 2, 4, 2, ["d", "attribute"]),
        "default"        => py("do_default", 1, 3, 1, ["default_value", "boolean"]),
        "first"          => py("sync_do_first", 2, 2, 2),
        "last"           => py("do_last", 2, 2, 2),
        "reverse"        => py("do_reverse", 1, 1, 1),
        "unique"         => py("sync_do_unique", 2, 4, 2, ["case_sensitive", "attribute"]),
        "min"            => py("do_min", 2, 4, 2, ["case_sensitive", "attribute"]),
        "max"            => py("do_max", 2, 4, 2, ["case_sensitive", "attribute"]),
        "sort"           => py("do_sort", 2, 5, 2, ["reverse", "case_sensitive", "attribute"]),
        "sum"            => py("sync_do_sum", 2, 4, 2, ["attribute", "start"]),
        "abs"            => builtin("abs", 1, 1, 1),
        "round"          => py("do_round", 1, 3, 1, ["precision", "method"]),
        "replace"        => py("do_replace", 4, 5, 2, ["old", "new", "count"]),
        "truncate"       => py("do_truncate", 2, 6, 2, ["length", "killwords", "end", "leeway"]),
        "wordcount"      => py("do_wordcount", 1, 1, 1),
        "indent"         => py("do_indent", 1, 4, 1, ["width", "first", "blank"]),
        "striptags"      => py("do_striptags", 1, 1, 1),
        "urlencode"      => py("do_urlencode", 1, 1, 1),
        "items"          => py("do_items", 1, 1, 1),
        "groupby"        => py("sync_do_groupby", 3, 5, 2, ["attribute", "default", "case_sensitive"]),
        "batch"          => py("do_batch", 2, 3, 1, ["linecount", "fill_with"]),
        "slice"          => py("sync_do_slice", 2, 3, 1, ["slices", "fill_with"]),
        "attr"           => py("do_attr", 3, 3, 2, ["name"]),
        "tojson"         => py("do_tojson", 2, 3, 2, ["indent"]),
        "xmlattr"        => py("do_xmlattr", 2, 3, 2, ["autospace"]),
        "wordwrap"       => py("do_wordwrap", 2, 6, 2, ["width", "break_long_words", "wrapstring", "break_on_hyphens"]),
        "dictsort"       => py("do_dictsort", 1, 4, 1, ["case_sensitive", "by", "reverse"]),
        "filesizeformat" => py("do_filesizeformat", 1, 2, 1, ["binary"]),
        "center"         => py("do_center", 1, 2, 1, ["width"]),
        "pprint"         => py("do_pprint", 1, 1, 1),
        "urlize"         => py("do_urlize", 2, 7, 2, ["trim_url_limit", "nofollow", "target", "rel", "extra_schemes"]),
        # Dispatchers that forward their arguments to an inner filter/test;
        # their own binding is variadic and keyword arguments belong to the
        # inner callable, which validates them when it is invoked.
        "map"        => forwarded("sync_do_map"),
        "select"     => forwarded("select_or_reject"),
        "reject"     => forwarded("select_or_reject"),
        "selectattr" => forwarded("select_or_reject"),
        "rejectattr" => forwarded("select_or_reject"),
        "format"     => forwarded("do_format"),
        # krikri extends random beyond Jinja2's do_random(value): a seeded
        # pick and integer range selection (start/stop/step positionally or as
        # keywords).  Real Jinja2 rejects any keyword, 'bogus' included.
        "random" => py("do_random", 1, 3, 1, ["seed", "start", "step"], keyword_only: true),
      } of String => Signature
      # `d` and `e` are the documented aliases of `default` and `escape`:
      # one row, one binding each (krikri #99).
      sigs["d"] = sigs["default"]
      sigs["e"] = sigs["escape"]
      sigs
    end

    TEST_SIGS = begin
      sigs = {
        "defined"     => py("test_defined", 1, 1, 1),
        "undefined"   => py("test_undefined", 1, 1, 1),
        "none"        => py("test_none", 1, 1, 1),
        "even"        => py("test_even", 1, 1, 1),
        "odd"         => py("test_odd", 1, 1, 1),
        "divisibleby" => py("test_divisibleby", 2, 2, 1, ["num"]),
        "string"      => py("test_string", 1, 1, 1),
        "number"      => py("test_number", 1, 1, 1),
        "integer"     => py("test_integer", 1, 1, 1),
        "float"       => py("test_float", 1, 1, 1),
        "boolean"     => py("test_boolean", 1, 1, 1),
        "mapping"     => py("test_mapping", 1, 1, 1),
        "sequence"    => py("test_sequence", 1, 1, 1),
        "iterable"    => py("test_iterable", 1, 1, 1),
        "callable"    => builtin("callable", 1, 1, 1),
        "sameas"      => py("test_sameas", 2, 2, 1, ["other"]),
        "true"        => py("test_true", 1, 1, 1),
        "false"       => py("test_false", 1, 1, 1),
        "in"          => py("test_in", 2, 2, 1, ["seq"]),
        "lower"       => py("test_lower", 1, 1, 1),
        "upper"       => py("test_upper", 1, 1, 1),
        "escaped"     => py("test_escaped", 1, 1, 1),
        "filter"      => py("test_filter", 2, 2, 2),
        "test"        => py("test_test", 2, 2, 2),
      } of String => Signature
      # The comparison operators' aliases: one operator signature per
      # comparison, named again for each alias (krikri #99).
      {"eq" => "eq", "equalto" => "eq", "==" => "eq",
       "ne" => "ne", "!=" => "ne",
       "lt" => "lt", "lessthan" => "lt", "<" => "lt",
       "le" => "le", "<=" => "le",
       "gt" => "gt", "greaterthan" => "gt", ">" => "gt",
       "ge" => "ge", ">=" => "ge"}.each do |name, op|
        sigs[name] = operator(op, 1)
      end
      sigs
    end

    # Public signature builder for a host-registered filter/test (or one of
    # ansible-core's own filter plugins) whose CPython-style binding rules
    # should match Jinja2's.  *min*/*max* count the implicit piped value as
    # well as explicit arguments; pass *max* nil for a variadic positional
    # signature (`zip(*others)`).  *keywords* is the accepted keyword set;
    # *pos* names the positional slots in order so duplicate positional/
    # keyword bindings can be reported.  *keyword_owner* overrides the
    # function name used for an unexpected-keyword message when the host
    # delegates kwargs to an inner Python callable (e.g. `json.dumps`).
    def self.signature(func : String, *, min : Int32, max : Int32? = nil,
                       implicit : Int32 = 1, keywords : Array(String) = [] of String,
                       pos : Array(String) = [] of String, style : Symbol = :py,
                       op : String? = nil, keyword_owner : String? = nil) : Signature
      Signature.new(func, min, max, implicit, keywords, style, op, pos, keyword_owner)
    end

    # Shared, never-mutated keyword list for the overwhelmingly common call
    # that passes no keywords at all: `Hash#keys` would allocate a fresh
    # Array on every recognized filter/test call just to prove emptiness
    # (krikri #113).
    private EMPTY_KEYS = [] of String

    def self.validate_filter(name : String, args : Array(AnyValue), kwargs : Hash(String, AnyValue)) : Nil
      validate_in(FILTER_SIGS, name, args, kwargs)
    end

    def self.validate_test(name : String, args : Array(AnyValue), kwargs : Hash(String, AnyValue)) : Nil
      validate_in(TEST_SIGS, name, args, kwargs)
    end

    # The one table-parameterized binding entry point behind both validators
    # (krikri #113). The tables' keys are plain downcased names, so an exact
    # hit needs no qualified-name tail computation; only dotted/mixed-case
    # names fall through to the tail lookup (#46).
    private def self.validate_in(table : Hash(String, Signature), name : String,
                                 args : Array(AnyValue), kwargs : Hash(String, AnyValue)) : Nil
      sig = table[name]? || table[KrikriJinja.qualified_name_tail(name)]?
      return unless sig
      validate(sig, args.size, kwargs.empty? ? EMPTY_KEYS : kwargs.keys)
    end

    # Check *sig* against an argument count and keyword-name list, returning
    # CPython's binding error message or nil when the call binds cleanly.
    def self.error_for(sig : Signature, arg_count : Int32, kwargs_keys : Enumerable(String)) : String?
      unless kwargs_keys.empty? || sig.forward
        case sig.style
        when :builtin
          return "#{sig.func}() takes no keyword arguments"
        when :operator
          return "_operator.#{sig.op_name}() takes no keyword arguments"
        else
          if unknown = kwargs_keys.find { |key| !sig.keywords.includes?(key) }
            owner = sig.keyword_owner || sig.func
            return "#{owner}() got an unexpected keyword argument '#{unknown}'"
          end
          sig.pos_names.each_with_index do |pname, index|
            if index < arg_count && kwargs_keys.includes?(pname)
              return "#{sig.func}() got multiple values for argument '#{pname}'"
            end
          end
        end
      end
      explicit_min = sig.min_total - sig.implicit
      # A call that already supplies at least as many positional arguments
      # as the signature requires cannot be missing one: gate the list (and
      # its allocation) on the shortfall instead of looping to the same
      # empty result (krikri #113).
      if arg_count < explicit_min
        missing = [] of String
        (arg_count...explicit_min).each do |index|
          pname = sig.pos_names[index]?
          next if pname && kwargs_keys.includes?(pname)
          missing << (pname || "argument")
        end
        unless missing.empty?
          if sig.style == :operator
            return "#{sig.op_name} expected #{sig.max_total} arguments, got #{arg_count + sig.implicit}"
          elsif sig.style == :builtin
            return "#{sig.func}() takes exactly one argument (#{arg_count + sig.implicit} given)"
          end
          if missing.size == 1
            return "#{sig.func}() missing 1 required positional argument: '#{missing[0]}'"
          end
          quoted = missing.map { |name| "'#{name}'" }
          list = "#{quoted[0..-2].join(", ")} and #{quoted[-1]}"
          return "#{sig.func}() missing #{missing.size} required positional arguments: #{list}"
        end
      end
      max_total = sig.max_total
      return unless max_total
      explicit_max = max_total - sig.implicit
      return if arg_count <= explicit_max
      given = arg_count + sig.implicit
      case sig.style
      when :builtin
        if max_total == 1
          "#{sig.func}() takes exactly one argument (#{given} given)"
        else
          "#{sig.func}() takes at most #{max_total} positional arguments (#{given} given)"
        end
      when :operator
        "#{sig.op_name} expected #{max_total} arguments, got #{given}"
      else
        if sig.min_total == max_total
          noun = max_total == 1 ? "argument" : "arguments"
          "#{sig.func}() takes #{max_total} positional #{noun} but #{given} were given"
        else
          "#{sig.func}() takes from #{sig.min_total} to #{max_total} positional arguments but #{given} were given"
        end
      end
    end

    def self.validate(sig : Signature, arg_count : Int32, kwargs_keys : Enumerable(String)) : Nil
      if message = error_for(sig, arg_count, kwargs_keys)
        raise TemplateError.new(message, 0, kind: ErrorKind::Type)
      end
    end
  end
end
