require "./evaluator"

module KrikriJinja
  # Mutable namespace object for {% set ns.attr = ... %} across scopes.
  class Namespace < Callable
    property data : Hash(String, AnyValue)

    def initialize(@data = {} of String => AnyValue)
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
    def initialize(@sep : String)
      @first = true
    end

    def call(args : Array(AnyValue), kwargs : Hash(String, AnyValue), ctx : Context) : AnyValue
      if @first
        @first = false
        AnyValue.new("")
      else
        AnyValue.new(@sep)
      end
    end
  end

  BUILTIN_GLOBALS = {} of String => AnyValue

  BUILTIN_GLOBALS["range"] = AnyValue.new(SimpleCallable.new("range") do |args, _kwargs, _ctx|
    raise TemplateError.new("range expects 1-3 arguments", 0) unless args.size.in?(1..3)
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
    raise TemplateError.new("range step cannot be zero", 0) if step == 0
    result = [] of AnyValue
    if step > 0
      i = start
      while i < stop
        result << AnyValue.new(i)
        i += step
      end
    else
      i = start
      while i > stop
        result << AnyValue.new(i)
        i += step
      end
    end
    AnyValue.new(result)
  end)

  BUILTIN_GLOBALS["random"] = AnyValue.new(SimpleCallable.new("random") do |args, kwargs, ctx|
    sequence = args[0]?.try(&.raw)
    is_sequence = sequence.is_a?(Array) || sequence.is_a?(String) || sequence.is_a?(Hash) ||
                  sequence.is_a?(TupleValue) || sequence.is_a?(GeneratorValue)
    if args.size == 1 && is_sequence
      random_sequence(args[0], kwargs, ctx)
    else
      random_integer(args, kwargs)
    end
  end)

  def self.dict_sequence_items(value : AnyValue, index : Int32) : Array(AnyValue)
    case raw = value.raw
    when Array          then raw
    when TupleValue     then raw.items
    when String         then raw.chars.map { |c| AnyValue.new(c.to_s) }
    when Markup         then raw.value.chars.map { |c| AnyValue.new(c.to_s) }
    when Hash           then raw.keys.map { |k| KrikriJinja.decode_key(k) }
    when GeneratorValue then raw.materialize
    when Undefined
      raise KrikriJinja.undefined_error(raw) if raw.strict?
      [] of AnyValue
    else
      label = KrikriJinja.type_label(value)
      raise TemplateError.new("cannot convert dictionary update sequence element ##{index} to a sequence", 0,
        kind: ErrorKind::Type, operand_types: [label])
    end
  end

  BUILTIN_GLOBALS["dict"] = AnyValue.new(SimpleCallable.new("dict") do |args, kwargs, _ctx|
    h = {} of String => AnyValue
    args.each do |arg|
      case raw = arg.raw
      when Hash then raw.each { |k, v| h[k] = v }
      when Array, TupleValue, String, Markup, GeneratorValue, Undefined
        items = if raw.is_a?(Array)
                  raw
                elsif raw.is_a?(TupleValue)
                  raw.items
                elsif raw.is_a?(String)
                  raw.chars.map { |c| AnyValue.new(c.to_s) }
                elsif raw.is_a?(Markup)
                  raw.value.chars.map { |c| AnyValue.new(c.to_s) }
                elsif raw.is_a?(GeneratorValue)
                  raw.materialize
                elsif raw.is_a?(Undefined)
                  raise KrikriJinja.undefined_error(raw) if raw.strict?
                  [] of AnyValue
                else
                  [] of AnyValue
                end
        items.each_with_index do |pair, idx|
          ppair = KrikriJinja.dict_sequence_items(pair, idx)
          unless ppair.size == 2
            raise TemplateError.new("dictionary update sequence element ##{idx} has length #{ppair.size}; 2 is required", 0)
          end
          h[KrikriJinja.dict_key_literal(ppair[0])] = ppair[1]
        end
      else
        label = KrikriJinja.type_label(arg)
        raise TemplateError.new("'#{label}' object is not iterable", 0,
          kind: ErrorKind::Type, operand_types: [label])
      end
    end
    kwargs.each { |k, v| h[k] = v }
    AnyValue.new(h)
  end)

  BUILTIN_GLOBALS["namespace"] = AnyValue.new(SimpleCallable.new("namespace") do |args, kwargs, _ctx|
    ns = Namespace.new
    args.each do |arg|
      if arg.raw.is_a?(Hash)
        arg.raw.as(Hash).each { |k, v| ns.data[k] = v }
      end
    end
    kwargs.each { |k, v| ns.data[k] = v }
    AnyValue.new(ns)
  end)

  BUILTIN_GLOBALS["lipsum"] = AnyValue.new(SimpleCallable.new("lipsum") do |_args, _kwargs, _ctx|
    AnyValue.new(Markup.new("<p>lorem ipsum dolor sit amet...</p>"))
  end)

  BUILTIN_GLOBALS["cycler"] = AnyValue.new(SimpleCallable.new("cycler") do |args, _kwargs, _ctx|
    AnyValue.new(Cycler.new(args))
  end)

  BUILTIN_GLOBALS["joiner"] = AnyValue.new(SimpleCallable.new("joiner") do |args, _kwargs, _ctx|
    sep = args[0]?.try(&.raw.as?(String)) || ", "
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
