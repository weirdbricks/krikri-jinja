require "./evaluator"

module KrikriJinja
  # Mutable namespace object for {% set ns.attr = ... %} across scopes.
  class Namespace < Callable
    property data : Hash(String, AnyValue)

    def initialize(@data = {} of String => AnyValue)
    end

    def repr : String
      "<Namespace #{KrikriJinja.stringify(AnyValue.new(@data))}>"
    end

    def call(args, kwargs, ctx) : AnyValue
      raise TemplateError.new("'namespace' object is not callable", 0, kind: ErrorKind::Type)
    end
  end

  class SimpleCallable < Callable
    getter name : String

    def initialize(@name : String, &@impl : Proc(Array(AnyValue), Hash(String, AnyValue), Context, AnyValue))
    end

    def call(args : Array(AnyValue), kwargs : Hash(String, AnyValue), ctx : Context) : AnyValue
      @impl.call(args, kwargs, ctx)
    end
  end

  class Cycler < Callable
    @pos = 0

    def initialize(@items : Array(AnyValue))
    end

    def next_item : AnyValue
      item = @items[@pos]
      @pos = (@pos + 1) % @items.size
      item
    end

    def reset : AnyValue
      @pos = 0
      AnyValue.new(nil)
    end

    def current_value : AnyValue
      @items[@pos]
    end

    def call(args : Array(AnyValue), kwargs : Hash(String, AnyValue), ctx : Context) : AnyValue
      method = (args[0]? || AnyValue.new("")).raw.as?(String) || ""
      case method
      when "next"    then next_item
      when "reset"   then reset
      when "current" then current_value
      else
        raise TemplateError.new("unknown cycler method #{method.inspect}", 0)
      end
    end
  end

  # Emits its separator on the first call and empty strings afterwards.
  class Joiner < Callable
    def initialize(@sep : AnyValue)
      @first = true
    end

    def call(args : Array(AnyValue), kwargs : Hash(String, AnyValue), ctx : Context) : AnyValue
      unless args.empty? && kwargs.empty?
        raise TemplateError.new("Joiner.__call__() takes 1 positional argument but more were given", 0, kind: ErrorKind::Type)
      end
      if @first
        @first = false
        AnyValue.new("")
      else
        @sep
      end
    end
  end

  BUILTIN_GLOBALS = {} of String => AnyValue

  BUILTIN_GLOBALS["range"] = AnyValue.new(SimpleCallable.new("range") do |args, kwargs, _ctx|
    raise TemplateError.new("range() takes no keyword arguments", 0, kind: ErrorKind::Type) unless kwargs.empty?
    raise TemplateError.new("range expected at least 1 argument, got 0", 0, kind: ErrorKind::Type) if args.empty?
    raise TemplateError.new("range expected at most 3 arguments, got #{args.size}", 0, kind: ErrorKind::Type) if args.size > 3
    values = args.map do |arg|
      case raw = arg.raw
      when Int64 then raw
      when Bool  then raw ? 1i64 : 0i64
      else
        label = KrikriJinja.type_label(arg)
        raise TemplateError.new("'#{label}' object cannot be interpreted as an integer", 0,
          kind: ErrorKind::Type, operand_types: [label])
      end
    end
    start, stop, step = if values.size == 1
                          {0i64, values[0], 1i64}
                        else
                          {values[0], values[1], values.size == 3 ? values[2] : 1i64}
                        end
    raise TemplateError.new("range() arg 3 must not be zero", 0, kind: ErrorKind::Runtime) if step == 0
    AnyValue.new(RangeValue.new(start, stop, step))
  end)

  BUILTIN_GLOBALS["random"] = AnyValue.new(SimpleCallable.new("random") do |args, kwargs, ctx|
    sequence = args[0]?.try(&.raw)
    is_sequence = sequence.is_a?(Array) || sequence.is_a?(String) || sequence.is_a?(Hash) ||
                  sequence.is_a?(TupleValue) || sequence.is_a?(GeneratorValue) || sequence.is_a?(RangeValue)
    if args.size == 1 && is_sequence
      random_sequence(args[0], kwargs, ctx)
    else
      random_integer(args, kwargs)
    end
  end)

  # Python's dict() constructor (also the update step of Namespace): at most
  # one positional mapping/iterable-of-pairs argument, plus keyword entries.
  def self.collect_dict_pairs(args : Array(AnyValue)) : Array(Tuple(String, AnyValue))
    if args.size > 1
      raise TemplateError.new("dict expected at most 1 argument, got #{args.size}", 0, kind: ErrorKind::Type)
    end
    pairs = [] of Tuple(String, AnyValue)
    return pairs if args.empty?
    arg = args[0]
    case raw = arg.raw
    when Hash
      raw.each { |k, v| pairs << {k, v} }
    when Undefined
      raise KrikriJinja.undefined_error(raw)
    when Nil
      raise TemplateError.new("'NoneType' object is not iterable", 0, kind: ErrorKind::Type)
    when Array, TupleValue, GeneratorValue, RangeValue, String, Markup
      items = KrikriJinja.to_iterable(arg)
      items.each_with_index do |pair, i|
        elems = case p = pair.raw
                when Array          then p
                when TupleValue     then p.items
                when String         then p.chars.map { |ch| AnyValue.new(ch.to_s) }
                when Markup         then p.value.chars.map { |ch| AnyValue.new(ch.to_s) }
                when Hash           then p.keys.map { |k| KrikriJinja.decode_key(k) }
                when GeneratorValue then p.materialize
                when RangeValue     then p.to_a
                when Undefined
                  raise KrikriJinja.undefined_error(p)
                else
                  raise TemplateError.new("cannot convert dictionary update sequence element ##{i} to a sequence", 0, kind: ErrorKind::Type)
                end
        unless elems.size == 2
          raise TemplateError.new("dictionary update sequence element ##{i} has length #{elems.size}; 2 is required", 0, kind: ErrorKind::Runtime)
        end
        pairs << {KrikriJinja.dict_key_literal(elems[0]), elems[1]}
      end
    else
      raise TemplateError.new("'#{KrikriJinja.type_label(arg)}' object is not iterable", 0, kind: ErrorKind::Type)
    end
    pairs
  end

  BUILTIN_GLOBALS["dict"] = AnyValue.new(SimpleCallable.new("dict") do |args, kwargs, _ctx|
    h = {} of String => AnyValue
    collect_dict_pairs(args).each { |k, v| h[k] = v }
    kwargs.each { |k, v| h[k] = v }
    AnyValue.new(h)
  end)

  BUILTIN_GLOBALS["namespace"] = AnyValue.new(SimpleCallable.new("namespace") do |args, kwargs, _ctx|
    ns = Namespace.new
    collect_dict_pairs(args).each { |k, v| ns.data[k] = v }
    kwargs.each { |k, v| ns.data[k] = v }
    AnyValue.new(ns)
  end)

  BUILTIN_GLOBALS["lipsum"] = AnyValue.new(SimpleCallable.new("lipsum") do |_args, _kwargs, _ctx|
    AnyValue.new(Markup.new("<p>lorem ipsum dolor sit amet...</p>"))
  end)

  BUILTIN_GLOBALS["cycler"] = AnyValue.new(SimpleCallable.new("cycler") do |args, kwargs, _ctx|
    unless kwargs.empty?
      raise TemplateError.new("Cycler() got an unexpected keyword argument '#{kwargs.first_key}'", 0, kind: ErrorKind::Type)
    end
    raise TemplateError.new("at least one item has to be provided", 0, kind: ErrorKind::Runtime) if args.empty?
    AnyValue.new(Cycler.new(args))
  end)

  BUILTIN_GLOBALS["joiner"] = AnyValue.new(SimpleCallable.new("joiner") do |args, kwargs, _ctx|
    if unknown = kwargs.keys.find { |k| k != "sep" }
      raise TemplateError.new("Joiner.__init__() got an unexpected keyword argument '#{unknown}'", 0, kind: ErrorKind::Type)
    end
    if args.size > 1
      raise TemplateError.new("Joiner.__init__() takes from 1 to 2 positional arguments but #{args.size + 1} were given", 0, kind: ErrorKind::Type)
    end
    if !args.empty? && kwargs.has_key?("sep")
      raise TemplateError.new("Joiner.__init__() got multiple values for argument 'sep'", 0, kind: ErrorKind::Type)
    end
    sep = args[0]? || kwargs["sep"]? || AnyValue.new(", ")
    AnyValue.new(Joiner.new(sep))
  end)

  # These are jinja-core builtins, not ansible plugins: real ansible-core does
  # NOT wrap their outputs at the call boundary (range/dict/lipsum/cycler/
  # joiner/namespace/random), so the evaluator must not materialize them.
  BUILTIN_GLOBALS.each_value do |value|
    value.raw.as?(Callable).try(&.jinja_builtin = true)
  end

  def self.default_globals : Hash(String, AnyValue)
    BUILTIN_GLOBALS.dup
  end
end
