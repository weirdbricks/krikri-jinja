require "sync/rw_lock"

module KrikriJinja
  alias FunctionFn = Proc(Array(AnyValue), Hash(String, AnyValue), Context, AnyValue)
  alias JsonFunctionFn = Proc(Array(JSON::Any), Hash(String, JSON::Any), JSON::Any)

  class LoopObject
    getter items : Array(AnyValue)
    property index : Int32
    getter depth : Int32
    property parent : LoopObject?
    property last_changed : AnyValue?
    property undefined : Undefined

    def initialize(@items, @index, @parent = nil, @depth = 1, @undefined : Undefined = Undefined.new)
    end

    def length : Int64
      @items.size.to_i64
    end

    def get(name : String) : AnyValue?
      case name
      when "index"     then AnyValue.new((@index + 1).to_i64)
      when "index0"    then AnyValue.new(@index.to_i64)
      when "revindex"  then AnyValue.new((@items.size - @index).to_i64)
      when "revindex0" then AnyValue.new((@items.size - @index - 1).to_i64)
      when "first"     then AnyValue.new(@index == 0)
      when "last"      then AnyValue.new(@index == @items.size - 1)
      when "length"    then AnyValue.new(length)
      when "depth"     then AnyValue.new(@depth.to_i64)
      when "depth0"    then AnyValue.new((@depth - 1).to_i64)
      when "previtem"  then @index > 0 ? @items[@index - 1] : AnyValue.new(@undefined)
      when "nextitem"  then @index < @items.size - 1 ? @items[@index + 1] : AnyValue.new(@undefined)
      end
    end

    def to_ctx_hash : Hash(String, AnyValue)
      h = {
        "index"     => AnyValue.new((@index + 1).to_i64),
        "index0"    => AnyValue.new(@index.to_i64),
        "revindex"  => AnyValue.new((@items.size - @index).to_i64),
        "revindex0" => AnyValue.new((@items.size - @index - 1).to_i64),
        "first"     => AnyValue.new(@index == 0),
        "last"      => AnyValue.new(@index == @items.size - 1),
        "length"    => AnyValue.new(length),
        "depth"     => AnyValue.new(@depth.to_i64),
        "depth0"    => AnyValue.new((@depth - 1).to_i64),
      } of String => AnyValue
      h["previtem"] = @index > 0 ? @items[@index - 1] : AnyValue.new(@undefined)
      h["nextitem"] = @index < @items.size - 1 ? @items[@index + 1] : AnyValue.new(@undefined)
      h
    end
  end

  # Callable `loop` for recursive for-loops: {{ loop(item.children) }}
  class LoopCallable < Callable
    getter items : Array(AnyValue)
    getter depth : Int32
    property parent : LoopCallable?
    property index : Int32 = 0
    property last_changed : AnyValue?
    property sink : ::IO
    property undefined : Undefined

    def initialize(@items, @body : Array(Nodes::Node), @ctx : Context, @engine : Engine,
                   @targets : Array(TargetSpec), @parent = nil, @depth = 1, @sink : IO = IO::Memory.new,
                   @undefined : Undefined = Undefined.new)
    end

    def length : Int64
      @items.size.to_i64
    end

    def get(name : String) : AnyValue?
      case name
      when "index"     then AnyValue.new((@index + 1).to_i64)
      when "index0"    then AnyValue.new(@index.to_i64)
      when "revindex"  then AnyValue.new((@items.size - @index).to_i64)
      when "revindex0" then AnyValue.new((@items.size - @index - 1).to_i64)
      when "first"     then AnyValue.new(@index == 0)
      when "last"      then AnyValue.new(@index == @items.size - 1)
      when "length"    then AnyValue.new(length)
      when "depth"     then AnyValue.new(@depth.to_i64)
      when "depth0"    then AnyValue.new((@depth - 1).to_i64)
      when "previtem"  then @index > 0 ? @items[@index - 1] : AnyValue.new(@undefined)
      when "nextitem"  then @index < @items.size - 1 ? @items[@index + 1] : AnyValue.new(@undefined)
      end
    end

    def to_ctx_hash : Hash(String, AnyValue)
      h = {
        "index"     => AnyValue.new((@index + 1).to_i64),
        "index0"    => AnyValue.new(@index.to_i64),
        "revindex"  => AnyValue.new((@items.size - @index).to_i64),
        "revindex0" => AnyValue.new((@items.size - @index - 1).to_i64),
        "first"     => AnyValue.new(@index == 0),
        "last"      => AnyValue.new(@index == @items.size - 1),
        "length"    => AnyValue.new(length),
        "depth"     => AnyValue.new(@depth.to_i64),
        "depth0"    => AnyValue.new((@depth - 1).to_i64),
      } of String => AnyValue
      h["previtem"] = @index > 0 ? @items[@index - 1] : AnyValue.new(@undefined)
      h["nextitem"] = @index < @items.size - 1 ? @items[@index + 1] : AnyValue.new(@undefined)
      h
    end

    def call(args : Array(AnyValue), kwargs : Hash(String, AnyValue), ctx : Context) : AnyValue
      first = args[0]?
      sub_items : Array(AnyValue) = if first.nil? || first.raw.is_a?(Undefined) || first.raw.nil?
        raise TemplateError.new("loop() argument is not iterable", 0)
      elsif first.raw.is_a?(Array)
        first.raw.as(Array)
      elsif first.raw.is_a?(String)
        first.raw.as(String).chars.map { |c| AnyValue.new(c.to_s) }
      elsif first.raw.is_a?(RangeValue)
        first.raw.as(RangeValue).to_a
      elsif first.raw.is_a?(TupleValue)
        first.raw.as(TupleValue).items
      elsif first.raw.is_a?(BytesValue)
        KrikriJinja.bytes_to_ints(first.raw.as(BytesValue).bytes)
      elsif first.raw.is_a?(Hash)
        first.raw.as(Hash).keys.map { |k| KrikriJinja.decode_key(k) }
      elsif first.raw.is_a?(GeneratorValue)
        first.raw.as(GeneratorValue).materialize
      else
        args
      end
      sub = LoopCallable.new(sub_items,
        @body, ctx, @engine, @targets, self, @depth + 1, @sink, ctx.undefined)
      old_loop = ctx["loop"]?
      sub_value = AnyValue.new(sub)
      sub_evaluator = Evaluator.new(ctx, @engine, @sink)
      ctx.push_scope
      begin
        KrikriJinja.with_call_depth(ctx) do
          sub.items.each_with_index do |item, i|
            sub.index = i
            KrikriJinja.assign_targets(ctx, @targets, item)
            ctx["loop"] = sub_value
            sub_evaluator.render_nodes(@body)
          end
        end
      ensure
        ctx.pop_scope
        if old_loop
          ctx.scopes[0]["loop"] = old_loop
        end
      end
      AnyValue.new(Markup.new(""))
    end
  end

  # A string produced by a macro call or `|safe`, exempt from escaping.
  class Markup
    getter value : String

    def initialize(@value)
    end
  end

  class MacroCallable < Callable
    getter name : String
    getter params : Array(Tuple(String, ExprNode?))
    getter body : Array(Nodes::Node)
    getter closure : Context
    # The engine of the render that defined the macro: its finalize, loader
    # lexer options and other settings apply to the body and the defaults,
    # however and wherever the macro is later called.
    getter engine : Engine?

    @catch_kwargs : Bool
    @catch_varargs : Bool
    @accesses_caller : Bool
    @arguments : AnyValue

    def initialize(@name, @params, @body, @closure, @engine : Engine? = nil)
      @catch_kwargs = catches?("kwargs")
      @catch_varargs = catches?("varargs")
      @accesses_caller = NameUsage.reads?("caller", @body)
      @arguments = AnyValue.new(TupleValue.new(@params.map { |(pname, _)| AnyValue.new(pname) }))
    end

    # Jinja2's `macro.catch_kwargs`, `catch_varargs` and `caller`.
    def catch_kwargs? : Bool
      @catch_kwargs
    end

    def catch_varargs? : Bool
      @catch_varargs
    end

    def accesses_caller? : Bool
      @accesses_caller
    end

    private def catches?(name : String) : Bool
      !param?(name) && NameUsage.reads?(name, @body)
    end

    private def param?(name : String) : Bool
      @params.any? { |(pname, _)| pname == name }
    end

    # The documented attributes of a macro object, or nil.
    def attribute(name : String) : AnyValue?
      case name
      when "name"          then AnyValue.new(macro_name)
      when "arguments"     then @arguments
      when "catch_kwargs"  then AnyValue.new(catch_kwargs?)
      when "catch_varargs" then AnyValue.new(catch_varargs?)
      when "caller"        then AnyValue.new(accesses_caller?)
      end
    end

    protected def macro_name : String?
      @name
    end

    def repr : String
      (name = macro_name) ? "<Macro '#{name}'>" : "<Macro anonymous>"
    end

    def references_special?(body : Array(Nodes::Node), name : String) : Bool
      NameUsage.reads?(name, body)
    end

    # Whether a parameter without a default must be passed.
    protected def require_parameters? : Bool
      true
    end

    def call(args : Array(AnyValue), kwargs : Hash(String, AnyValue), ctx : Context) : AnyValue
      work = @closure
      # A keyword names a parameter only when no positional argument filled it.
      extra = kwargs.dup
      @params.each_with_index { |(pname, _), i| extra.delete(pname) if i >= args.size }
      takes_caller = accesses_caller? && !param?("caller")
      passed_caller = takes_caller ? extra.delete("caller") : nil
      check_arguments(args, extra)
      work.push_scope
      begin
        if catch_varargs?
          rest = args.size > @params.size ? args[@params.size..] : [] of AnyValue
          work["varargs"] = AnyValue.new(TupleValue.new(rest))
        end
        work["kwargs"] = AnyValue.new(extra) if catch_kwargs?
        bind_parameters(args, kwargs, work)
        work["caller"] = passed_caller || work.undefined_named("caller", "No caller defined") if takes_caller
        # The caller's render counts the body's output nodes, also when the
        # macro came from an imported module or another scope.
        old_counts = work.output_counts
        work.output_counts = ctx.output_counts
        begin
          rendered = KrikriJinja.capturing_output(work) do
            render_body(work)
          end
        ensure
          work.output_counts = old_counts
        end
        work.autoescape ? AnyValue.new(Markup.new(rendered)) : AnyValue.new(rendered)
      ensure
        work.pop_scope
      end
    end

    protected def render_body(work : Context) : String
      KrikriJinja.with_call_depth(work) do
        Evaluator.new(work, @engine).render_nodes_to_string(@body)
      end
    end

    private def check_arguments(args : Array(AnyValue), extra : Hash(String, AnyValue)) : Nil
      label = macro_name ? "'#{@name}'" : "None"
      if !extra.empty? && !catch_kwargs?
        if extra.has_key?("caller")
          raise TemplateError.new("macro #{label} was invoked with two values for the special caller argument. " \
                                  "This is most likely a bug.", 0)
        end
        raise TemplateError.new("macro #{label} takes no keyword argument '#{extra.first_key}'", 0)
      end
      if args.size > @params.size && !catch_varargs?
        raise TemplateError.new("macro #{label} takes not more than #{@params.size} argument(s)", 0)
      end
    end

    private def bind_parameters(args : Array(AnyValue), kwargs : Hash(String, AnyValue), work : Context) : Nil
      # Ansible validates the macro's required parameters before running
      # its body and fails the task with "parameter '<name>' was not
      # provided" (live-verified vs ansible-core 2.21.6; plain Jinja2
      # leaves the parameter undefined instead).
      if require_parameters?
        @params.each_with_index do |(pname, default), i|
          # (`caller` only lacks a default when the body never reads it.)
          next if i < args.size || kwargs.has_key?(pname) || default || pname == "caller"
          raise TemplateError.new("parameter '#{pname}' was not provided", 0)
        end
      end
      @params.each_with_index do |(pname, default), i|
        work[pname] = if i < args.size
                        args[i]
                      elsif value = kwargs[pname]?
                        value
                      elsif default
                        Evaluator.new(@closure, @engine).eval(default.not_nil!)
                      else
                        work.undefined_named(pname, "parameter '#{pname}' was not provided")
                      end
      end
    end
  end

  # The body of a {% call %} block: an anonymous macro closed over the scope
  # of the call statement, passed to the called macro as `caller`.
  class CallerCallable < MacroCallable
    def initialize(body : Array(Nodes::Node), ctx : Context,
                   params : Array(Tuple(String, ExprNode?)) = [] of Tuple(String, ExprNode?),
                   engine : Engine? = nil)
      super("None", params, body, ctx, engine)
      @scope_depth = ctx.scopes.size
    end

    protected def macro_name : String?
      nil
    end

    protected def require_parameters? : Bool
      false
    end

    protected def render_body(work : Context) : String
      Evaluator.new(work, engine).render_nodes_to_string(body)
    end

    def call(args : Array(AnyValue), kwargs : Hash(String, AnyValue), ctx : Context) : AnyValue
      depth = closure.call_depth
      if depth.caller_depth >= MAX_TEMPLATE_NESTING
        raise TemplateRecursionError.new(0)
      end
      depth.caller_depth += 1
      begin
        closure.with_scope_depth(@scope_depth) { super }
      ensure
        depth.caller_depth -= 1
      end
    end
  end

  def self.assign_targets(ctx : Context, targets : Array(TargetSpec), value : AnyValue)
    if targets.size == 1 && targets[0].children.nil?
      ctx[targets[0].name] = value
    else
      assign_one(ctx, targets.size == 1 ? targets[0] : TargetSpec.new("", targets), value)
    end
  end

  def self.assign_one(ctx : Context, target : TargetSpec, value : AnyValue)
    if target.children.nil?
      ctx[target.name] = value
      return
    end
    if range = value.raw.as?(RangeValue)
      kids = target.children.not_nil!
      len = range.length
      if len > kids.size.to_i64
        raise TemplateError.new("too many values to unpack (expected #{kids.size})", 0)
      elsif len < kids.size.to_i64
        raise TemplateError.new("not enough values to unpack (expected #{kids.size}, got #{len})", 0)
      end
      kids.each_with_index do |t, i|
        assign_one(ctx, t, AnyValue.new(range.at(i.to_i64).not_nil!))
      end
      return
    end
    unpacked : Array(AnyValue) = case raw = value.raw
    when Array          then raw
    when TupleValue     then raw.items
    when BytesValue     then KrikriJinja.bytes_to_ints(raw.bytes)
    when RangeValue     then raw.to_a
    when String         then raw.chars.map { |c| AnyValue.new(c.to_s) }
    when Hash           then raw.keys.map { |k| KrikriJinja.decode_key(k) }
    when GeneratorValue then raw.materialize
    when Undefined
      raise KrikriJinja.undefined_error(raw) if raw.strict?
      [] of AnyValue
    else
      label = KrikriJinja.type_label(raw)
      raise TemplateError.new("cannot unpack non-iterable #{label} object", 0,
        kind: ErrorKind::Type, operand_types: [label])
    end
    kids = target.children.not_nil!
    if unpacked.size > kids.size
      raise TemplateError.new("too many values to unpack (expected #{kids.size})", 0)
    elsif unpacked.size < kids.size
      raise TemplateError.new("not enough values to unpack (expected #{kids.size}, got #{unpacked.size})", 0)
    end
    kids.each_with_index { |t, i| assign_one(ctx, t, unpacked[i]) }
  end

  class Engine
    getter loader : Loader?
    getter globals : Hash(String, AnyValue)
    getter options : LexerOptions
    getter autoescape : Bool
    getter undefined : Undefined
    property host_context : HostContext?
    # Jinja's `finalize`: applied to every `{{ }}` result before it is
    # written out (never to values flowing between expressions).
    property finalize : Proc(AnyValue, AnyValue)?
    # When set, `{% for k, v in some_dict %}` iterates the dict's (key,
    # value) pairs instead of failing to unpack its keys, a lenient form
    # some Ansible roles depend on.
    property dict_pair_unpacking : Bool = false
    # An index past the end of a list, tuple or range is a strict undefined
    # even where undefined names are lenient. Off by default, as in Jinja.
    property strict_subscripts : Bool = false
    # Jinja's `ext.i18n.trimmed` policy: when set, every `{% trans %}` block
    # trims its text unless the block itself says `notrimmed`.
    property i18n_trimmed : Bool = false
    # The text of a method read without calling it; Python's repr when nil.
    property bound_method_text : Proc(BoundMethod, String)?
    # What converting such a method to JSON gives (the hook may raise its own
    # error); nil raises Python's "not JSON serializable".
    property bound_method_json : Proc(BoundMethod, JSON::Any)?
    # Opt-in undefined propagation through filters: an undefined value or
    # argument makes the call return that undefined without running, and an
    # undefined found inside a container the filter reads propagates as the
    # call's result instead of being rendered as a placeholder. Off by
    # default so ordinary rendering keeps Jinja's behavior exactly.
    property undefined_propagation : Bool = false
    # Filter names whose undefined VALUE (or a container holding one) the
    # filter handles itself, leaving propagation to it.
    property undefined_value_filters : Set(String) = Set(String).new
    # Filter names whose undefined ARGUMENTS the filter handles itself.
    property undefined_argument_filters : Set(String) = Set(String).new
    # Called before a filter or test runs with
    # ("filter"/"test", name, value, args, kwargs), returning the value to
    # use. A host with lazy members can resolve them here or raise a
    # TemplateError with kind Undefined: filter calls turn that into a
    # propagated undefined, test calls re-raise it. The host decides which
    # names to skip.
    property undefined_hook : Proc(String, String, AnyValue, Array(AnyValue), Hash(String, AnyValue), AnyValue)?

    @@cache_limit = 4096
    @template_cache : Hash(String, Nodes::TemplateNode)
    @expression_cache : Hash(String, Nodes::ExprNode)
    @options_key : String
    getter filters : Hash(String, FilterFn)
    getter tests : Hash(String, TestFn)

    # Guards @template_cache/@expression_cache (mutated on every render/parse)
    # and @filters/@tests/@globals (read on every render, mutated by
    # register_*), since Crystal's Hash is not safe for concurrent access
    # across real OS threads (-Dpreview_mt). One engine instance is commonly
    # shared across fibers (e.g. KrikriJinja.default_engine), so this can't
    # rely on the single-fiber-at-a-time guarantee of the default scheduler.
    # An RWLock (not a Mutex) because filter/test/global lookups happen on
    # every evaluation and must run concurrently with each other; only
    # registration and cache inserts need exclusivity.
    getter rwlock = Sync::RWLock.new

    def initialize(@loader : Loader? = nil, user_globals : Hash(String, AnyV) = {} of String => AnyV,
                   @options : LexerOptions = LexerOptions.new, @autoescape : Bool = false,
                   @undefined : Undefined = Undefined.new, @host_context = nil.as(HostContext?))
      globals = KrikriJinja.default_globals
      user_globals.each { |k, v| globals[k] = KrikriJinja.wrap_value(v) }
      @globals = globals
      @filters = BUILTIN_FILTERS.dup
      @tests = BUILTIN_TESTS.dup
      @template_cache = {} of String => Nodes::TemplateNode
      @expression_cache = {} of String => Nodes::ExprNode
      @options_key = build_options_key
    end

    # The single place an Engine's feature set is copied: the properties
    # plus the registered globals/filters/tests hashes. New Engine properties
    # must be added here, or `with_undefined` and `KrikriJinja.derive_engine`
    # would silently drop them.
    def inherit_features_from(source : Engine) : Nil
      @finalize = source.finalize
      @dict_pair_unpacking = source.dict_pair_unpacking
      @strict_subscripts = source.strict_subscripts
      @i18n_trimmed = source.i18n_trimmed
      @bound_method_text = source.bound_method_text
      @bound_method_json = source.bound_method_json
      @undefined_propagation = source.undefined_propagation
      @undefined_value_filters = source.undefined_value_filters.dup
      @undefined_argument_filters = source.undefined_argument_filters.dup
      @undefined_hook = source.undefined_hook
      source.rwlock.read do
        source.globals.each { |key, value| @globals[key] = value }
        source.filters.each { |key, value| @filters[key] = value }
        source.tests.each { |key, value| @tests[key] = value }
      end
    end

    def with_undefined(undefined : Undefined) : Engine
      copy = Engine.new(@loader, {} of String => AnyV, @options, @autoescape, undefined, @host_context)
      copy.inherit_features_from(self)
      copy
    end

    # Derives an engine that hands `context` to every registered filter,
    # test, and function invoked while rendering or evaluating.
    def with_host_context(context : HostContext) : Engine
      copy = with_undefined(@undefined)
      copy.host_context = context
      copy
    end

    def register_filter(name : String, &block : FilterFn) : self
      @rwlock.write { @filters[name.downcase] = block }
      self
    end

    def register_test(name : String, &block : TestFn) : self
      @rwlock.write { @tests[name.downcase] = block }
      self
    end

    def register_global(name : String, value) : self
      @rwlock.write { @globals[name] = KrikriJinja.wrap_value(value) }
      self
    end

    def register_function(name : String, &block : FunctionFn) : self
      register_global(name, AnyValue.new(SimpleCallable.new(name, &block)))
    end

    def register_json_filter(name : String, &block : JsonFilterFn) : self
      register_filter(name) do |value, args, kwargs, _ctx|
        result = block.call(
          KrikriJinja.to_json_any(value),
          args.map { |arg| KrikriJinja.to_json_any(arg) },
          kwargs.transform_values { |arg| KrikriJinja.to_json_any(arg) }
        )
        KrikriJinja.from_json_any(result)
      end
    end

    def register_json_test(name : String, &block : JsonTestFn) : self
      register_test(name) do |value, args, kwargs, _ctx|
        block.call(
          KrikriJinja.to_json_any(value),
          args.map { |arg| KrikriJinja.to_json_any(arg) },
          kwargs.transform_values { |arg| KrikriJinja.to_json_any(arg) }
        )
      end
    end

    def register_json_function(name : String, &block : JsonFunctionFn) : self
      register_function(name) do |args, kwargs, _ctx|
        result = block.call(
          args.map { |arg| KrikriJinja.to_json_any(arg) },
          kwargs.transform_values { |arg| KrikriJinja.to_json_any(arg) }
        )
        KrikriJinja.from_json_any(result)
      end
    end

    def register_loader_function(name : String, template_name : String) : self
      register_function(name) do |args, kwargs, _ctx|
        variables = {} of String => AnyValue
        kwargs.each { |key, value| variables[key] = value }
        args.each_with_index { |value, index| variables[index.to_s] = value }
        AnyValue.new(render_string(load_source(template_name), variables))
      end
    end

    def known_filter?(name : String) : Bool
      @rwlock.read { @filters.has_key?(name.downcase) }
    end

    def known_test?(name : String) : Bool
      @rwlock.read { @tests.has_key?(name.downcase) }
    end

    def evaluate_expression(source : String, variables : Hash(String, AnyV) = {} of String => AnyV) : AnyValue
      evaluate_expression_value(source, variables)
    end

    def evaluate_expression(source : String, variables : Hash(String, AnyValue)) : AnyValue
      evaluate_expression_value(source, variables)
    end

    def evaluate_json(source : String, variables : Hash(String, JSON::Any) = {} of String => JSON::Any) : JSON::Any?
      value = evaluate_expression_value(source, variables.transform_values { |item| KrikriJinja.from_json_any(item) })
      return if value.raw.is_a?(Undefined) && !@undefined.strict?
      KrikriJinja.to_json_any(value)
    end

    private def evaluate_expression_value(source : String, variables) : AnyValue
      ctx = Context.new(@globals, @loader, @autoescape, @undefined, @filters, @tests, @rwlock)
      ctx.host_context = @host_context
      variables.each { |key, value| ctx[key] = KrikriJinja.wrap_value(value) }
      expression = parsed_expression(source)
      Evaluator.new(ctx, self).eval(expression)
    rescue error : TemplateError
      raise error
    rescue error
      raise TemplateError.new(error.message || "expression evaluation failed", 0, kind: ErrorKind::Runtime, operation: "evaluate")
    end

    def render_string(source : String, variables : Hash(String, AnyV) = {} of String => AnyV) : String
      render_variables(source, variables)
    end

    # Evaluates an already-parsed expression. `resolver` supplies any
    # variable that `variables` does not define, on first use. `undefined`
    # and `host_context` override the engine's own for this call only, so
    # one engine (and its registered features) serves every caller.
    def evaluate_parsed(expression : Nodes::ExprNode, variables : Hash(String, AnyValue) = {} of String => AnyValue,
                        resolver : VariableResolver? = nil,
                        undefined : Undefined = @undefined, host_context : HostContext? = @host_context) : AnyValue
      ctx = Context.new(@globals, @loader, @autoescape, undefined, @filters, @tests, @rwlock)
      ctx.host_context = host_context
      ctx.resolver = resolver
      variables.each { |key, value| ctx[key] = value }
      result = Evaluator.new(ctx, self).eval(expression)
      # A STRICT undefined reaching the top of an expression evaluation is
      # a real task failure (ansible-core's StrictUndefined raises on
      # render, and so does plain Jinja2 for the subscript-created
      # out-of-range undefined) - not a lenient "undefined" result. The
      # lenient undefined convention is unaffected: krikri's default
      # lenient environment only ever sees strict undefineds created for
      # specific hard failures (an out-of-range list/tuple subscript),
      # and a consuming `| default(...)` catches the value before it can
      # become the top-level result.
      if (raw = result.raw).is_a?(Undefined) && raw.strict?
        raise KrikriJinja.undefined_error(raw.as(Undefined), expression.line)
      end
      result
    rescue error : TemplateError
      raise error
    rescue error
      raise TemplateError.new(error.message || "expression evaluation failed", 0, kind: ErrorKind::Runtime, operation: "evaluate")
    end

    # Renders an already-parsed template. `resolver` supplies any variable
    # that `variables` does not define, on first use.
    def render_parsed(node : Nodes::TemplateNode, variables : Hash(String, AnyValue) = {} of String => AnyValue,
                      resolver : VariableResolver? = nil,
                      undefined : Undefined = @undefined, host_context : HostContext? = @host_context) : String
      ctx = Context.new(@globals, @loader, @autoescape, undefined, @filters, @tests, @rwlock)
      ctx.host_context = host_context
      ctx.resolver = resolver
      variables.each { |key, value| ctx[key] = value }
      Evaluator.new(ctx, self).render_template(node)
    end

    # Renders an already-parsed template and returns its NATIVE value when
    # the render emitted exactly one `{{ }}` output chunk with no literal
    # text (Ansible's native_concat rule, so `{% set x = [1, 2] %}{{ x }}`
    # is the list, not its repr string); otherwise returns the rendered text
    # as a String AnyValue. Finalize runs per output node as usual, so a
    # host's finalize hook still sees every value.
    def render_parsed_value(node : Nodes::TemplateNode, variables : Hash(String, AnyValue) = {} of String => AnyValue,
                            resolver : VariableResolver? = nil,
                            undefined : Undefined = @undefined, host_context : HostContext? = @host_context) : AnyValue
      ctx = Context.new(@globals, @loader, @autoescape, undefined, @filters, @tests, @rwlock)
      ctx.host_context = host_context
      ctx.resolver = resolver
      variables.each { |key, value| ctx[key] = value }
      Evaluator.new(ctx, self).render_template_value(node)
    end

    # `render_parsed` and `render_parsed_value` in one render, plus what the
    # render output; see `RenderResult` for what is counted. Arguments are
    # those of `render_parsed`.
    def render_parsed_result(node : Nodes::TemplateNode, variables : Hash(String, AnyValue) = {} of String => AnyValue,
                             resolver : VariableResolver? = nil,
                             undefined : Undefined = @undefined, host_context : HostContext? = @host_context) : RenderResult
      ctx = Context.new(@globals, @loader, @autoescape, undefined, @filters, @tests, @rwlock)
      ctx.host_context = host_context
      ctx.resolver = resolver
      variables.each { |key, value| ctx[key] = value }
      counts = OutputCounts.new
      ctx.output_counts = counts
      text, value = Evaluator.new(ctx, self).render_template_both(node)
      RenderResult.new(text, value, counts.output_nodes, counts.none_outputs, counts.result_nodes)
    end

    # `render_parsed_result` for a source string.
    def render_result(source : String, variables : Hash(String, AnyValue) = {} of String => AnyValue) : RenderResult
      render_parsed_result(parsed_template(source), variables)
    end

    # `render_parsed_value` for a source string: see the native-typing note
    # there. Useful for hosts that render block-tag templates (e.g.
    # lookup('template', ...)) and need the container/scalar value rather
    # than its text rendering.
    def render_value(source : String, variables : Hash(String, AnyV) = {} of String => AnyV) : AnyValue
      render_source_value(source, KrikriJinja.context(variables))
    end

    def render_value(source : String, variables : Hash(String, AnyValue)) : AnyValue
      render_source_value(source, variables)
    end

    private def render_source_value(source : String, variables : Hash(String, AnyValue)) : AnyValue
      ctx = Context.new(@globals, @loader, @autoescape, @undefined, @filters, @tests, @rwlock)
      ctx.host_context = @host_context
      ctx.autoescape = @autoescape
      variables.each { |key, value| ctx[key] = value }
      Evaluator.new(ctx, self).render_template_value(parsed_template(source))
    end

    def render_string(source : String, variables : Hash(String, AnyValue)) : String
      render_variables(source, variables)
    end

    # Loads a template by name from the loader and renders it.
    def render(name : String, variables : Hash(String, AnyV) = {} of String => AnyV) : String
      render_string(load_source(name), variables)
    end

    def load_source(name : String) : String
      source = @loader.try(&.get_source(name))
      raise TemplateError.new("template #{name.inspect} not found", 0, kind: ErrorKind::Loader, template_name: name) unless source
      source
    end

    private def render_variables(source : String, variables)
      ctx = Context.new(@globals, @loader, @autoescape, @undefined, @filters, @tests, @rwlock)
      ctx.host_context = @host_context
      ctx.autoescape = @autoescape
      variables.each { |k, v| ctx[k] = KrikriJinja.wrap_value(v) }
      node = parsed_template(source)
      Evaluator.new(ctx, self).render_template(node)
    end

    def load(name : String) : Nodes::TemplateNode
      parsed_template(load_source(name))
    end

    # Returns the parsed template for `source`, reusing the parse tree
    # across calls. Parsed nodes are shared, so evaluators must never
    # mutate them (see the **kwargs fix in `eval_call`).
    def parsed_template(source : String) : Nodes::TemplateNode
      key = "t\x1f#{@options_key}\x1f#{source}"
      cached = @rwlock.read { @template_cache[key]? }
      return cached if cached
      node = Parser.parse(source, @options)
      @rwlock.write do
        @template_cache.clear if @template_cache.size >= @@cache_limit
        @template_cache[key] = node
      end
      node
    end

    def parsed_expression(source : String) : Nodes::ExprNode
      key = "e\x1f#{@options_key}\x1f#{source}"
      cached = @rwlock.read { @expression_cache[key]? }
      return cached if cached
      node = Parser.parse_expression(source, @options)
      @rwlock.write do
        @expression_cache.clear if @expression_cache.size >= @@cache_limit
        @expression_cache[key] = node
      end
      node
    end

    private def build_options_key : String
      o = @options
      [o.block_start, o.block_end, o.var_start, o.var_end, o.comment_start,
       o.comment_end, o.trim_blocks, o.lstrip_blocks, o.keep_trailing_newline,
       o.verbatim_expression_strings].join("\x1e")
    end
  end

  @[Link("m")]
  lib PyLibM
    fun fmod(x : Float64, y : Float64) : Float64
  end

  class Evaluator
    @ctx : Context
    @engine : Engine
    @out : ::IO
    @macro_frames : Array(Hash(String, AnyValue)) = [] of Hash(String, AnyValue)
    # Set while composing a `trans` message, whose substitutions are escaped
    # individually and whose finalize runs once over the whole message.
    @suppress_finalize = false
    # Optional capture of `{{ }}` output values for native block/set/template
    # typing; nil during an ordinary text render.
    @capture_chunks : Array(AnyValue)? = nil
    @saw_literal_text : Bool = false

    def initialize(@ctx, engine : Engine? = nil, buf : ::IO? = nil)
      @engine = engine || Engine.new
      @out = buf.is_a?(::IO) ? buf : IO::Memory.new
      @ctx.bound_method_text = @engine.bound_method_text
      @ctx.bound_method_json = @engine.bound_method_json
    end

    def output : ::IO
      @out
    end

    # The one place that swaps the evaluator's render state — output buffer,
    # `{{ }}` chunk capture, literal-text marker and finalize suppression —
    # for the duration of a block. A parameter left nil keeps its current
    # value; passing chunks always starts a fresh capture with the
    # literal-text marker reset. The block returns nothing; results travel
    # through the caller's locals and buffer (a generic block return type
    # here would cycle the render_node/render_trans instantiation graph).
    private def with_render_state(
      buf : ::IO? = nil,
      chunks : Array(AnyValue)? = nil,
      suppress_finalize : Bool? = nil,
      & : -> Nil
    ) : Nil
      old_buf, old_chunks, old_literal, old_suppress = @out, @capture_chunks, @saw_literal_text, @suppress_finalize
      @out = buf unless buf.nil?
      if chunks
        @capture_chunks = chunks
        @saw_literal_text = false
      end
      @suppress_finalize = suppress_finalize unless suppress_finalize.nil?
      begin
        yield
      ensure
        @out = old_buf
        @capture_chunks = old_chunks
        @saw_literal_text = old_literal
        @suppress_finalize = old_suppress
      end
    end

    private def stringify(v : AnyValue, escape : Bool = false) : String
      KrikriJinja.stringify(v, escape)
    end

    private def truthy?(v : AnyValue) : Bool
      KrikriJinja.truthy?(v)
    end

    private def values_equal(a : AnyValue, b : AnyValue) : Bool
      KrikriJinja.values_equal(a, b)
    end

    private def compare_values(a : AnyValue, b : AnyValue, op : String = "<") : Int32
      KrikriJinja.compare_values(a, b, op)
    end

    private def contains?(a : AnyValue, b : AnyValue) : Bool
      KrikriJinja.contains?(a, b)
    end

    private def get_attr(obj : AnyValue, name : String?) : AnyValue?
      KrikriJinja.get_attr(obj, name)
    end

    # --- template-level rendering -----------------------------------------------

    def render_template(node : Nodes::TemplateNode) : String
      collect_blocks(node.body)
      has_extends = node.body.any?(Nodes::ExtendsNode)
      if has_extends
        # follow the inheritance chain to the root parent
        chain_bodies = [node.body]
        current_body = node.body
        while true # ameba:disable Style/WhileTrue
          parent_idx = current_body.index! { |n| n.is_a?(Nodes::ExtendsNode) }
          extends_node = current_body[parent_idx].as(Nodes::ExtendsNode)
          parent_name = eval(extends_node.template).raw.as?(String) ||
                        raise TemplateError.new("extends expects a template name", extends_node.line)
          parent = @engine.load(parent_name)
          collect_blocks(parent.body)
          break unless parent.body.any?(Nodes::ExtendsNode)
          current_body = parent.body
          chain_bodies << current_body
        end
        # Child/ancestor module-level statements (sets, macros, imports) run
        # even though only the root parent's markup renders.
        chain_bodies.each do |b|
          # top-level statements execute anywhere, but visible content only
          # before the extends tag renders (jinja drops the rest)
          limit = b.index { |n| n.is_a?(Nodes::ExtendsNode) } || b.size
          b.each_with_index do |n, i|
            case n
            when Nodes::SetNode, Nodes::MacroNode, Nodes::ImportNode, Nodes::DoNode
              render_node(n)
            when Nodes::TextNode, Nodes::OutputNode, Nodes::PrintNode
              render_node(n) if i < limit
            end
          end
        end
        render_nodes(parent.body)
      else
        render_nodes(node.body)
      end
      @out.to_s
    end

    # Renders the template and returns the native value when the runtime
    # output was exactly one `{{ }}` chunk with no literal text (ansible's
    # native_concat rule); otherwise returns the rendered string. Finalize is
    # applied per output node exactly as in render_template.
    def render_template_value(node : Nodes::TemplateNode) : AnyValue
      render_template_both(node)[1]
    end

    # The rendered text together with the value `render_template_value` gives.
    def render_template_both(node : Nodes::TemplateNode) : Tuple(String, AnyValue)
      chunks = [] of AnyValue
      text = ""
      captured : AnyValue? = nil
      with_render_state(chunks: chunks) do
        text = render_template(node)
        captured = native_captured_value(chunks, @saw_literal_text)
        nil
      end
      {text, captured || AnyValue.new(text)}
    end

    private def render_nodes_captured(body : Array(Nodes::Node)) : Tuple(String, Array(AnyValue), Bool)
      chunks = [] of AnyValue
      buf = IO::Memory.new
      text = ""
      literal = false
      with_render_state(buf: buf, chunks: chunks) do
        render_nodes(body)
        text = buf.to_s
        literal = @saw_literal_text
        nil
      end
      {text, chunks, literal}
    end

    # One output chunk's native value, or nil when the chunk is textual or
    # shares the render with literal text (then the result is a plain str).
    private def native_captured_value(chunks : Array(AnyValue), saw_literal : Bool) : AnyValue?
      return if saw_literal || chunks.size != 1
      value = chunks[0]
      case value.raw
      when Array, Hash, TupleValue, BytesValue, Int64, Float64, Bool, Nil, BigIntValue, BoundMethod,
           RangeValue, Namespace, Cycler, Joiner, MacroCallable, LoopObject, LoopCallable
        value
      else
        nil
      end
    end

    private def collect_blocks(body : Array(Nodes::Node), seen : Set(String)? = nil)
      names = seen || Set(String).new
      body.each do |n|
        case n
        when Nodes::BlockNode
          raise TemplateError.new("block '#{n.name}' defined twice", n.line) unless names.add?(n.name)
          @ctx.register_block(n.name, n)
          collect_blocks(n.body, names)
        when Nodes::IfNode
          n.branches.each { |_, b| collect_blocks(b) }
          collect_blocks(n.orelse || [] of Nodes::Node)
        when Nodes::ForNode
          collect_blocks(n.body)
          collect_blocks(n.orelse || [] of Nodes::Node)
        when Nodes::SpacelessNode
          collect_blocks(n.body)
        end
      end
    end

    def render_nodes_to_string(body : Array(Nodes::Node)) : String
      buf = IO::Memory.new
      with_render_state(buf: buf) do
        render_nodes(body)
        nil
      end
      buf.to_s
    end

    def render_nodes(body : Array(Nodes::Node))
      body.each { |n| render_node(n) }
    end

    def render_node(node : Nodes::Node)
      case node
      when Nodes::TextNode
        @saw_literal_text = true unless node.text.empty?
        @out << node.text
      when Nodes::OutputNode
        render_output(node)
      when Nodes::IfNode
        node.branches.each do |(cond, body)|
          if truthy?(eval(cond))
            @macro_frames.push({} of String => AnyValue)
            begin
              render_nodes(body)
            ensure
              @macro_frames.pop
            end
            return
          end
        end
        @macro_frames.push({} of String => AnyValue)
        begin
          render_nodes(node.orelse || [] of Nodes::Node)
        ensure
          @macro_frames.pop
        end
      when Nodes::ForNode
        render_for(node)
      when Nodes::SetNode
        render_set(node)
      when Nodes::BlockNode
        blocks = @ctx.blocks[node.name]?
        chain = blocks && !blocks.empty? ? blocks : [node]
        render_block_chain(chain, 0)
      when Nodes::MacroNode
        if @macro_frames.empty?
          @ctx[node.name] = AnyValue.new(MacroCallable.new(node.name, node.params, node.body, @ctx, @engine))
        else
          @macro_frames.last[node.name] = AnyValue.new(MacroCallable.new(node.name, node.params, node.body, @ctx, @engine))
        end
      when Nodes::CallNode
        render_call(node)
      when Nodes::FilterBlockNode
        render_filter_block(node)
      when Nodes::SpacelessNode
        render_spaceless(node)
      when Nodes::DebugNode
        render_debug(node)
      when Nodes::WithNode
        @ctx.push_scope
        node.bindings.each { |name, expr| @ctx[name] = eval(expr) }
        begin
          render_nodes(node.body)
        ensure
          @ctx.pop_scope
        end
      when Nodes::IncludeNode
        render_include(node)
      when Nodes::ExtendsNode
        # handled by render_template
      when Nodes::ImportNode
        render_import(node)
      when Nodes::DoNode
        eval(node.expr)
      when Nodes::PrintNode
        node.exprs.each { |expr| render_output(Nodes::OutputNode.new(expr, node.line)) }
      when Nodes::AutoescapeNode
        old = @ctx.autoescape
        @ctx.autoescape = node.enabled
        begin
          render_nodes(node.body)
        ensure
          @ctx.autoescape = old
        end
      when Nodes::TransNode
        render_trans(node)
      else
        raise TemplateError.new("cannot render template node", node.line)
      end
    end

    private def render_block_chain(chain : Array(Nodes::BlockNode), i : Int32)
      @ctx.push_scope
      old_hide = @ctx.hide_locals
      old_from = @ctx.hide_from
      @ctx.hide_locals = true
      @ctx.hide_from = old_hide ? old_from : @ctx.scopes.size - 1
      if i + 1 < chain.size
        @ctx["super"] = AnyValue.new(KrikriJinja::SimpleCallable.new("super") do |args, _k, _c|
          raise TemplateError.new("super() takes no arguments", 0) unless args.empty?
          render_block_chain(chain, i + 1)
          AnyValue.new(Markup.new(""))
        end)
      end
      begin
        render_nodes(chain[i].body)
      ensure
        @ctx.hide_locals = old_hide
        @ctx.hide_from = old_from
        @ctx.pop_scope
      end
    end

    private def render_output(node : Nodes::OutputNode)
      value = eval(node.expr)
      unless @suppress_finalize
        if counts = @ctx.output_counts
          counts.note_output_node(value.raw.nil?)
        end
        if finalize = @engine.finalize
          value = finalize.call(value)
        end
      end
      if chunks = @capture_chunks
        chunks << value
      end
      s = if value.raw.is_a?(Markup)
            value.raw.as(Markup).value
          else
            escape = @ctx.autoescape
            stringify(value, escape)
          end
      @out << s
    end

    private def pair_targets?(targets : Array(TargetSpec)) : Bool
      targets.size == 2 || (targets.size == 1 && targets[0].children.try(&.size) == 2)
    end

    private def render_for(node : Nodes::ForNode)
      iterable = eval(node.iter)
      items : Array(AnyValue) = case raw = iterable.raw
      when Array  then raw.dup
      when String then raw.chars.map { |c| AnyValue.new(c.to_s) }
      when Hash
        if @engine.dict_pair_unpacking && pair_targets?(node.targets)
          raw.map { |k, v| AnyValue.new(TupleValue.new([KrikriJinja.decode_key(k), v])) }
        else
          raw.keys.map { |k| KrikriJinja.decode_key(k) }
        end
      when TupleValue then raw.items
      when BytesValue then KrikriJinja.bytes_to_ints(raw.bytes)
      when RangeValue then raw.to_a
      when Undefined
        raise KrikriJinja.undefined_error(raw.as(Undefined), node.line) if raw.is_a?(Undefined) && raw.as(Undefined).strict?
        [] of AnyValue
      when GeneratorValue then raw.materialize
      else
        label = KrikriJinja.type_label(iterable)
        raise TemplateError.new("'#{label}' object is not iterable", node.line,
          kind: ErrorKind::Type, operand_types: [label])
      end

      if node.test
        items = items.select do |item|
          @ctx.push_scope
          begin
            assign_targets(node.targets, item)
            truthy?(eval(node.test.not_nil!))
          ensure
            @ctx.pop_scope
          end
        end
      end

      if items.empty?
        render_nodes(node.orelse || [] of Nodes::Node)
        return
      end

      if node.recursive
        parent_loop = @ctx["loop"]?.try(&.raw.as?(LoopCallable))
        loop_obj = LoopCallable.new(items, node.body, @ctx, @engine, node.targets, parent_loop, (parent_loop.try(&.depth) || 0) + 1, @out, @ctx.undefined)
        loop_value = AnyValue.new(loop_obj)
        old_lil = @ctx.loop_is_local
        @ctx.loop_is_local = false
        # This template's OWN for loop owns `loop` for its body, even when
        # an enclosing include hid the includer's loop var (real jinja2:
        # an included template never sees the includer's `loop`, but its
        # own loops always have one - martin-micimo.haproxy's
        # haproxy.cfg.j2 includes hit "'loop' is undefined" otherwise).
        old_hide_loop = @ctx.hide_loop_var
        @ctx.hide_loop_var = false
        @ctx.push_scope(false)
        begin
          items.each_with_index do |item, i|
            loop_obj.index = i
            assign_targets(node.targets, item)
            @ctx["loop"] = loop_value
            render_nodes(node.body)
          end
        ensure
          @ctx.pop_scope
          @ctx.loop_is_local = old_lil
          @ctx.hide_loop_var = old_hide_loop
          if parent_loop.nil?
            @ctx.delete("loop")
          else
            @ctx.scopes[0]["loop"] = AnyValue.new(parent_loop.not_nil!)
          end
        end
        return
      end

      parent_loop = @ctx["loop"]?.try(&.raw.as?(LoopObject))
      loop_obj = LoopObject.new(items, 0, parent: nil, depth: 1, undefined: @ctx.undefined)
      loop_value = AnyValue.new(loop_obj)
      old_lil = @ctx.loop_is_local
      @ctx.loop_is_local = true
      # Same own-loop visibility rule as the recursive path above: the
      # include-time hide_loop_var must not mask THIS loop's own `loop`
      # inside its body.
      old_hide_loop = @ctx.hide_loop_var
      @ctx.hide_loop_var = false
      @ctx.push_scope(true)
      begin
        items.each_with_index do |item, i|
          assign_targets(node.targets, item)
          @ctx["loop"] = loop_value
          @macro_frames.push({} of String => AnyValue)
          begin
            render_nodes(node.body)
          ensure
            @macro_frames.pop
          end
          loop_obj.index = i + 1
        end
      ensure
        @ctx.pop_scope
        @ctx.loop_is_local = old_lil
        @ctx.hide_loop_var = old_hide_loop
        if parent_loop.nil?
          @ctx.delete("loop")
        else
          @ctx.scopes[0]["loop"] = AnyValue.new(parent_loop.not_nil!)
        end
      end
    end

    private def assign_targets(targets : Array(TargetSpec), value : AnyValue)
      KrikriJinja.assign_targets(@ctx, targets, value)
    end

    private def render_set(node : Nodes::SetNode)
      if body = node.body
        rendered, chunks, saw_literal = KrikriJinja.capturing_output(@ctx) { render_nodes_captured(body) }
        if fname = node.filter_name
          f = @ctx.filter(fname) ||
              raise KrikriJinja.unknown_name_error("filter", fname, node.line)
          args, kwargs = eval_call_arguments(node.filter_args, node.filter_kwargs)
          rendered = stringify(f.call(AnyValue.new(Markup.new(rendered)), args, kwargs, @ctx))
          @ctx[node.targets.first] = @ctx.autoescape ? AnyValue.new(Markup.new(rendered)) : AnyValue.new(rendered)
        elsif native = native_captured_value(chunks, saw_literal)
          # ansible's native typing: a set block whose body is a single
          # output chunk (`{% set x %}{{ [1, 2] }}{% endset %}`) stores that
          # chunk's value, not its string rendering.
          @ctx[node.targets.first] = native
        else
          @ctx[node.targets.first] = @ctx.autoescape ? AnyValue.new(Markup.new(rendered)) : AnyValue.new(rendered)
        end
        return
      end
      value = eval(node.expr)
      if target = node.attr_target
        case target
        when Nodes::GetattrNode
          obj = eval(target.obj)
          if obj.raw.is_a?(Namespace)
            obj.raw.as(Namespace).data[target.attr] = value
          else
            raise TemplateError.new("cannot assign attribute on non-namespace object", node.line)
          end
        when Nodes::GetitemNode
          obj = eval(target.obj)
          key = eval(target.key)
          if obj.raw.is_a?(Hash)
            hash = obj.raw.as(Hash)
            hash[KrikriJinja.dict_assign_key(hash, key)] = value
          elsif obj.raw.is_a?(Array) && key.raw.is_a?(Int64)
            obj.raw.as(Array)[key.raw.as(Int64)] = value
          else
            label = KrikriJinja.type_label(obj)
            raise TemplateError.new("cannot set item on '#{label}' object", node.line, kind: ErrorKind::Type)
          end
        else
          raise TemplateError.new("invalid set target", node.line)
        end
      elsif spec = node.target_spec
        KrikriJinja.assign_one(@ctx, spec, value)
      else
        @ctx[node.targets[0]] = value
      end
    end

    private def render_call(node : Nodes::CallNode)
      @ctx.output_counts.try(&.note_result_node)
      caller_value = node.body.try { |body| AnyValue.new(CallerCallable.new(body, @ctx, node.call_params, @engine)) }
      call = Nodes::CallExprNode.new(node.macro_expr, node.args, node.kwargs, node.line)
      @out << stringify(eval_call(call, caller_value))
    end

    private def render_filter_block(node : Nodes::FilterBlockNode)
      @ctx.output_counts.try(&.note_result_node)
      rendered = KrikriJinja.capturing_output(@ctx) { render_nodes_to_string(node.body) }
      @ctx.push_scope
      @ctx["__filter_block__"] = AnyValue.new(Markup.new(rendered))
      begin
        @out << stringify(eval(node.filter))
      ensure
        @ctx.pop_scope
      end
    end

    private def render_spaceless(node : Nodes::SpacelessNode)
      @out << render_nodes_to_string(node.body).gsub(/>\s+</, "><")
    end

    # With no translation backend installed a `trans` block renders its own
    # text: the singular form, or the plural one when the count variable is
    # not 1, which is the rule gettext's ngettext applies.
    private def render_trans(node : Nodes::TransNode)
      # Bindings resolve in the surrounding context, before the block's own
      # scope exists, so a binding expression never sees another binding.
      bound = node.args.map { |(name, expr)| {name, eval(expr)} }
      @ctx.push_scope
      begin
        bound.each { |(name, value)| @ctx[name] = value }
        message = KrikriJinja.capturing_output(@ctx) { render_trans_message(trans_body(node)) }
        @ctx.output_counts.try(&.note_output_node(false))
        if finalize = @engine.finalize
          # A translation is one message, so finalize runs once over the
          # substituted text, then the result is escaped like any output
          # unless finalize returned markup.
          value = finalize.call(AnyValue.new(message))
          @out << (value.raw.is_a?(Markup) ? value.raw.as(Markup).value : stringify(value, @ctx.autoescape))
        else
          @out << message
        end
      ensure
        @ctx.pop_scope
      end
    end

    # Substitutions are escaped as they render, but not finalized: the whole
    # message is what a translator returns, so it is finalized as one string.
    private def render_trans_message(body : Array(Nodes::Node)) : String
      buf = IO::Memory.new
      with_render_state(buf: buf, suppress_finalize: true) do
        render_nodes(body)
        nil
      end
      buf.to_s
    end

    private def trans_body(node : Nodes::TransNode) : Array(Nodes::Node)
      body = node.body
      if (plural = node.plural) && (count_var = node.plural_count || node.count_var)
        count = @ctx[count_var]
        body = plural unless KrikriJinja.values_equal(count, AnyValue.new(1_i64), lenient_undefined: true)
      end
      trimmed = node.trimmed.nil? ? @engine.i18n_trimmed : node.trimmed.not_nil!
      trimmed ? trimmed_trans_body(body) : body
    end

    # A trimmed `trans` block replaces each linebreak and the whitespace
    # around it with one space, then drops the message's own leading and
    # trailing whitespace. Substituted values keep their whitespace, so the
    # rewrite touches text nodes only.
    private def trimmed_trans_body(body : Array(Nodes::Node)) : Array(Nodes::Node)
      parts = body.map do |node|
        if node.is_a?(Nodes::TextNode)
          Nodes::TextNode.new(node.text.gsub(/\s*\n\s*/, " "), node.line)
        else
          node
        end
      end
      if (first = parts.first?) && first.is_a?(Nodes::TextNode)
        parts[0] = Nodes::TextNode.new(first.text.sub(/\A\s+/, ""), first.line)
      end
      if (last = parts.last?) && last.is_a?(Nodes::TextNode)
        parts[-1] = Nodes::TextNode.new(last.text.sub(/\s+\Z/, ""), last.line)
      end
      parts
    end

    private def render_debug(node : Nodes::DebugNode)
      dump = DebugDump.render(@ctx.visible_vars, @ctx.filter_names, @ctx.test_names)
      @out << (@ctx.autoescape ? KrikriJinja.escape_html(dump) : dump)
    end

    private def render_include(node : Nodes::IncludeNode)
      chosen = eval(node.template)
      names : Array(String) = case raw = chosen.raw
      when String then [raw]
      when Array  then raw.compact_map { |n| n.raw.as?(String) }
      else             raise TemplateError.new("include expects a template name", node.line)
      end
      source : String? = nil
      name = ""
      names.each do |candidate|
        name = candidate
        source = @ctx.loader.try(&.get_source(candidate))
        break if source || names.size == 1
      end
      if source.nil?
        return if node.ignore_missing
        raise TemplateError.new("template #{name.inspect} not found", node.line, kind: ErrorKind::Loader, template_name: name)
      end
      sub_node = @engine.parsed_template(source)
      if node.with_context
        # Rendered with the surrounding context minus loop locals; sets and
        # macro definitions stay private to the included template.
        @ctx.push_scope
        old_noloop = @ctx.hide_loop_var
        old_nosuper = @ctx.hide_super
        old_blocks = @ctx.blocks
        @ctx.hide_loop_var = @ctx.loop_is_local
        @ctx.hide_super = true
        @ctx.blocks = {} of String => Array(Nodes::BlockNode)
        begin
          sub_eval = Evaluator.new(@ctx, @engine)
          KrikriJinja.with_call_depth(@ctx, node.line) do
            sub_eval.render_template(sub_node)
          end
          @out << sub_eval.output.to_s
        ensure
          @ctx.hide_loop_var = old_noloop
          @ctx.hide_super = old_nosuper
          @ctx.blocks = old_blocks
          @ctx.pop_scope
        end
      else
        sub_ctx = Context.new(@ctx.globals, @ctx.loader, @ctx.autoescape, @ctx.undefined, @ctx.filters, @ctx.tests, @ctx.rwlock)
        sub_ctx.host_context = @ctx.host_context
        sub_ctx.call_depth = @ctx.call_depth
        sub_ctx.output_counts = @ctx.output_counts
        sub_eval = Evaluator.new(sub_ctx, @engine)
        KrikriJinja.with_call_depth(@ctx, node.line) do
          sub_eval.render_template(sub_node)
        end
        @out << sub_eval.output.to_s
      end
    end

    # Templates whose exports are still being collected further up the
    # import chain. Real Jinja2 executes an imported template's body on
    # every import, so a cyclic import recurses until its recursion guard
    # stops it; we raise the same clean recursion error instead of binding
    # an empty namespace or exhausting the stack.
    property imports_in_progress : Set(String) = Set(String).new

    private def render_import(node : Nodes::ImportNode)
      bind_import(node, @ctx, @ctx)
    end

    # Binds an import's aliases into `target_ctx`, evaluating the template
    # name in `name_ctx` and, for `with context`, copying the visible
    # variables of `context_ctx` into the imported module's context.
    # The three contexts coincide for a top-level import; they differ when
    # an imported template imports in turn, where the aliases land in the
    # enclosing module's context and `with context` sees that module's
    # variables rather than the main template's.
    private def bind_import(node : Nodes::ImportNode, target_ctx : Context, context_ctx : Context, name_ctx : Context? = nil)
      name_ctx ||= target_ctx
      name = Evaluator.new(name_ctx, @engine).eval(node.template).raw.as?(String) ||
             raise TemplateError.new("import expects a template name", node.line)
      source = context_ctx.loader.try(&.get_source(name)) || target_ctx.loader.try(&.get_source(name))
      raise TemplateError.new("template #{name.inspect} not found", node.line, kind: ErrorKind::Loader, template_name: name) unless source
      if imports_in_progress.includes?(name)
        raise TemplateRecursionError.new(node.line)
      end
      sub_ctx = Context.new(context_ctx.globals, context_ctx.loader, context_ctx.autoescape, context_ctx.undefined, context_ctx.filters, context_ctx.tests, context_ctx.rwlock)
      sub_ctx.host_context = context_ctx.host_context
      sub_ctx.call_depth = context_ctx.call_depth
      sub_ctx.output_counts = context_ctx.output_counts
      if node.context
        sub_ctx.resolver = context_ctx.resolver
        # {% import ... with context %}: the imported module resolves names
        # against the importing template's visible (non-loop) variables.
        # The copy is a snapshot at the import point, matching Jinja2: a
        # later {% set %} in the importing body stays invisible to the
        # imported macros.
        context_ctx.scopes.reverse_each do |scope|
          scope.each { |k, v| sub_ctx.scopes[0][k] = v unless sub_ctx.scopes[0].has_key?(k) }
        end
      end
      sub_node = @engine.parsed_template(source)
      imports_in_progress << name
      begin
        KrikriJinja.with_call_depth(context_ctx, node.line) do
          collect_module_exports(sub_node.body, sub_ctx)
        end
      ensure
        imports_in_progress.delete(name)
      end
      mod = sub_ctx.scopes[0].dup
      if node.from_import
        node.names.each { |(src, alias_name)| target_ctx[alias_name] = mod[src]? || AnyValue.new(nil) }
      else
        node.names.each { |(_src, alias_name)| target_ctx[alias_name] = AnyValue.new(mod) }
      end
    end

    # An imported template's body still executes, so its own top-level
    # imports bind in body order alongside its macros and sets: a macro
    # closing over the module context must find the alias there, and a
    # {% set %} after the import may already reference it. Real Jinja2
    # keeps one namespace per imported template, so a set in the module
    # body also stays visible to the module's macros.
    private def collect_module_exports(body : Array(Nodes::Node), ctx : Context)
      body.each do |n|
        case n
        when Nodes::MacroNode
          ctx[n.name] = AnyValue.new(MacroCallable.new(n.name, n.params, n.body, ctx, @engine))
        when Nodes::SetNode
          if spec = n.target_spec
            KrikriJinja.assign_one(ctx, spec, Evaluator.new(ctx, @engine).eval(n.expr))
          else
            ctx[n.targets.first] = Evaluator.new(ctx, @engine).eval(n.expr)
          end
        when Nodes::ImportNode
          bind_import(n, ctx, ctx)
        end
      end
    end

    # --- expression evaluation ----------------------------------------------------

    def eval(expr : Nodes::ExprNode) : AnyValue
      case expr
      when Nodes::ConstNode
        AnyValue.new(expr.value)
      when Nodes::NameNode
        @macro_frames.reverse_each do |frame|
          if frame.has_key?(expr.name)
            return frame[expr.name]
          end
        end
        @ctx[expr.name]
      when Nodes::ListExprNode
        AnyValue.new(expr.items.map { |i| eval(i) })
      when Nodes::TupleExprNode
        AnyValue.new(TupleValue.new(expr.items.map { |i| eval(i) }))
      when Nodes::DictExprNode
        h = {} of String => AnyValue
        expr.keys.each_with_index do |k, i|
          key_v = eval(k)
          enc = KrikriJinja.dict_key_literal(key_v)
          alt = KrikriJinja.dict_key_alt(key_v)
          # python: 1 and True are the same dict key; first key form wins
          if alt && h.has_key?(alt)
            h[alt] = eval(expr.values[i])
          else
            h[enc] = eval(expr.values[i])
          end
        end
        AnyValue.new(h)
      when Nodes::BinOpNode
        eval_binop(expr)
      when Nodes::UnaryOpNode
        case expr.op
        when "not" then AnyValue.new(!truthy?(eval(expr.operand)))
        when "-"
          raw = eval(expr.operand).raw
          # Real Jinja2 raises the undefined value's own message for unary
          # +/- too (same Undefined hooks as the binary operators).
          raise undefined_operand_error(raw, expr.line) if raw.is_a?(Undefined)
          AnyValue.new(negate(raw, expr.line))
        when "+"
          raw = eval(expr.operand).raw
          raise undefined_operand_error(raw, expr.line) if raw.is_a?(Undefined)
          case raw
          when Bool                        then AnyValue.new(raw ? 1i64 : 0i64)
          when Int64, Float64, BigIntValue then AnyValue.new(raw)
          else
            label = KrikriJinja.type_label(raw)
            raise TemplateError.new("bad operand type for unary +: '#{label}'", expr.line,
              kind: ErrorKind::Type, operand_types: [label])
          end
        else eval(expr.operand)
        end
      when Nodes::CompareNode
        AnyValue.new(eval_compare(expr))
      when Nodes::ConcatNode
        AnyValue.new(expr.parts.map { |p| stringify(eval(p)) }.join)
      when Nodes::CondExprNode
        if truthy?(eval(expr.test))
          eval(expr.truthy)
        elsif falsy = expr.falsy
          eval(falsy)
        else
          # An else-less conditional (`{{ 'A' if false }}`) yields the BASE
          # Undefined class - real Jinja2's generated code binds
          # `cond_expr_undefined = Undefined` in every template module,
          # deliberately bypassing the environment's (possibly Strict)
          # undefined class - so it renders as "", is `is defined` ->
          # False, and feeds `| default(...)`, instead of raising the way
          # a failed variable lookup does. Base Undefined is NOT chainable:
          # attribute/item access on it raises, like Jinja2's own base
          # Undefined (_fail_with_undefined_error).
          undef = CondExprUndefined.new
          undef.hint = "the inline if-expression on line #{expr.line} evaluated to false and no else section was defined."
          AnyValue.new(undef)
        end
      when Nodes::FilterNode
        eval_filter(expr)
      when Nodes::TestNode
        AnyValue.new(eval_test(expr))
      when Nodes::GetattrNode
        eval_getattr(expr)
      when Nodes::GetitemNode
        eval_getitem(expr)
      when Nodes::SliceNode
        eval_slice(expr)
      when Nodes::CallExprNode
        eval_call(expr)
      else
        raise TemplateError.new("cannot evaluate expression node", expr.line)
      end
    end

    # The error an arithmetic operator raises for an Undefined operand:
    # the undefined value's own message (its missing-name text or the
    # attribute/key-miss hint it chains), with the engine's Undefined
    # error kind so hosts can route it like a failed variable lookup.
    private def undefined_operand_error(value : AnyV, line : Int32) : TemplateError
      KrikriJinja.undefined_error(value.as(Undefined), line)
    end

    # Python's TypeError for an unsupported binary operator.
    private def operand_error(a : AnyV, b : AnyV, op : String, line : Int32) : TemplateError
      lt = KrikriJinja.type_label(a)
      rt = KrikriJinja.type_label(b)
      TemplateError.new("unsupported operand type(s) for #{op}: '#{lt}' and '#{rt}'", line,
        kind: ErrorKind::Type, operand_types: [lt, rt])
    end

    private def concat_error(a : AnyV, b : AnyV, kind : String, line : Int32) : TemplateError
      lt = KrikriJinja.type_label(a)
      rt = KrikriJinja.type_label(b)
      TemplateError.new("can only concatenate #{kind} (not \"#{rt}\") to #{kind}", line,
        kind: ErrorKind::Type, operand_types: [lt, rt])
    end

    private def sequence_type(v : AnyV) : String?
      case v
      when String, Markup then "str"
      when Array          then "list"
      when TupleValue     then "tuple"
      when BytesValue     then "bytes"
      end
    end

    private def integer_operand?(v : AnyV) : Bool
      v.is_a?(Int64) || v.is_a?(Bool) || v.is_a?(BigIntValue)
    end

    private def eval_binop(expr : Nodes::BinOpNode) : AnyValue
      case expr.op
      when "and"
        left = eval(expr.left)
        return left unless truthy?(left)
        eval(expr.right)
      when "or"
        left = eval(expr.left)
        return left if truthy?(left)
        eval(expr.right)
      else
        left_value = eval(expr.left)
        right_value = eval(expr.right)
        left = left_value.raw
        right = right_value.raw
        if left.is_a?(HostObject) || right.is_a?(HostObject)
          result = left.as?(HostObject).try(&.binary_op(expr.op, right_value, false)) ||
                   right.as?(HostObject).try(&.binary_op(expr.op, left_value, true))
          return result if result
          raise operand_error(left, right, expr.op, expr.line)
        end
        # String % value is %-formatting in python; big-int decimal strings
        # are numeric and use numeric modulo instead; Markup formats too
        fmt_left : String? = case left
        when Markup then left.as(Markup).value
        when String then left.as(String)
        else             nil
        end
        if expr.op == "%" && (f = fmt_left)
          tuple_arg = right.is_a?(TupleValue)
          fmt_args = tuple_arg ? right.as(TupleValue).items : [AnyValue.new(right)]
          formatted = KrikriJinja.py_format(f, fmt_args, tuple_arg, left.is_a?(Markup))
          return AnyValue.new(left.is_a?(Markup) ? Markup.new(formatted) : formatted)
        end
        # Real Jinja2 fails every binary arithmetic operation that touches
        # an undefined value with the undefined value's OWN message
        # ("'x' is undefined", or the attribute/key-miss hint it carries) -
        # verified against real Jinja2 via compare/, including the
        # CHAINABLE undefined an environment sets: chaining only covers
        # attribute/subscript access, an operator consuming the value
        # still raises. The engine previously fell through to the generic
        # "unsupported operands for +" shape with Crystal class names
        # ("KrikriJinja::Undefined"), which left no path to the message
        # the host needs to report. The string %-format case above is the
        # one exception: real Jinja2 renders it through str(), which an
        # undefined value survives as "".
        if left.is_a?(Undefined) || right.is_a?(Undefined)
          offending = left.is_a?(Undefined) ? left : right.as(Undefined)
          raise undefined_operand_error(offending, expr.line)
        end
        result = case expr.op
                 when "+"  then add(left, right, expr.line)
                 when "-"  then subtract(left, right, expr.line)
                 when "*"  then multiply(left, right, expr.line)
                 when "/"  then divide(left, right, expr.line)
                 when "//" then floor_divide(left, right, expr.line)
                 when "%"  then modulo(left, right, expr.line)
                 when "**" then power(left, right, expr.line)
                 else           raise TemplateError.new("unknown operator #{expr.op}", expr.line)
                 end
        AnyValue.wrap(result)
      end
    end

    private def as_int(v : AnyV) : Int64?
      case v
      when Int64 then v
      when Bool  then v ? 1i64 : 0i64
      else            nil
      end
    end

    # Decimal string for int-valued operands: Int64s and BigIntValues.
    private def big_dec_str(v : AnyV) : String?
      v.as?(Int64).try(&.to_s) || v.as?(BigIntValue).try(&.value)
    end

    private def add(a : AnyV, b : AnyV, line : Int32 = 0) : AnyV # ameba:disable Metrics/CyclomaticComplexity
      case {a, b}
      when {Float64, Float64}         then a + b
      when {Int64, Float64}           then a.to_f64 + b
      when {Float64, Int64}           then a + b.to_f64
      when {Markup, String}           then Markup.new(a.value + KrikriJinja.escape_html(b))
      when {String, Markup}           then Markup.new(KrikriJinja.escape_html(a) + b.value)
      when {Markup, Markup}           then Markup.new(a.value + b.value)
      when {String, String}           then a + b
      when {BigIntValue, Int64}       then KrikriJinja.norm_decimal(KrikriJinja.big_add(a.value, b.to_s))
      when {Int64, BigIntValue}       then KrikriJinja.norm_decimal(KrikriJinja.big_add(a.to_s, b.value))
      when {BigIntValue, BigIntValue} then KrikriJinja.norm_decimal(KrikriJinja.big_add(a.value, b.value))
      when {BigIntValue, Float64}     then a.to_f64 + b
      when {Float64, BigIntValue}     then a + b.to_f64
      when {Array, Array}             then a + b
      when {TupleValue, TupleValue}   then TupleValue.new(a.items + b.items)
      when {BytesValue, BytesValue}   then BytesValue.new(concat_bytes(a.bytes, b.bytes))
      else
        x = as_int(a)
        y = as_int(b)
        if x && y
          if (x > 0 && y > 0 && x > Int64::MAX - y) || (x < 0 && y < 0 && x < Int64::MIN - y)
            KrikriJinja.norm_decimal(KrikriJinja.big_add(x.to_s, y.to_s))
          else
            x + y
          end
        elsif (x || a.is_a?(Float64)) && (y || b.is_a?(Float64))
          (x ? x.to_f64 : a.as(Float64)) + (y ? y.to_f64 : b.as(Float64))
        elsif (s1 = big_dec_str(a)) && (s2 = big_dec_str(b))
          KrikriJinja.norm_decimal(KrikriJinja.big_add(s1, s2))
        elsif (s1 = big_dec_str(a)) && (b.is_a?(Float64) || y)
          s1.to_f64 + (b.as?(Float64) || y.not_nil!.to_f64)
        elsif (s2 = big_dec_str(b)) && (a.is_a?(Float64) || x)
          s2.to_f64 + (a.as?(Float64) || x.not_nil!.to_f64)
        else
          if a.is_a?(String) || a.is_a?(Markup)
            raise concat_error(a, b, "str", line)
          elsif a.is_a?(Array)
            raise concat_error(a, b, "list", line)
          elsif a.is_a?(TupleValue)
            raise concat_error(a, b, "tuple", line)
          elsif a.is_a?(BytesValue)
            if b.is_a?(String) || b.is_a?(Markup)
              raise TemplateError.new("can't concat str to bytes", line, kind: ErrorKind::Type)
            end
            raise concat_error(a, b, "bytes", line)
          end
          raise operand_error(a, b, "+", line)
        end
      end
    end

    private def subtract(a : AnyV, b : AnyV, line : Int32 = 0) : AnyV
      x = as_int(a)
      y = as_int(b)
      if x && y
        begin
          x - y
        rescue OverflowError
          ny = y >= 0 ? -y : (y == Int64::MIN ? 9223372036854775808i128 : -y)
          KrikriJinja.norm_decimal(KrikriJinja.big_add(x.to_s, ny.to_s))
        end
      elsif (x || a.is_a?(Float64)) && (y || b.is_a?(Float64))
        (x ? x.to_f64 : a.as(Float64)) - (y ? y.to_f64 : b.as(Float64))
      elsif (s1 = big_dec_str(a)) && (s2 = big_dec_str(b))
        neg_s = s2.starts_with?('-') ? s2[1..] : "-#{s2}"
        KrikriJinja.norm_decimal(KrikriJinja.big_add(s1, neg_s))
      elsif (s1 = big_dec_str(a)) && (b.is_a?(Float64) || y)
        s1.to_f64 - (b.as?(Float64) || y.not_nil!.to_f64)
      elsif (s2 = big_dec_str(b)) && (a.is_a?(Float64) || x)
        (a.as?(Float64) || x.not_nil!.to_f64) - s2.to_f64
      else
        raise operand_error(a, b, "-", line)
      end
    end

    private def repeat_string(s : String, n : Int64) : String
      raise TemplateError.new("memory error", 0) if n > 0 && s.bytesize > 0 && n > (2_000_000_000 // s.bytesize)
      n <= 0 ? "" : s * n
    end

    private def repeat_array(items : Array(AnyValue), n : Int64) : Array(AnyValue)
      return [] of AnyValue if items.empty?
      raise TemplateError.new("memory error", 0) if n > 0 && n > (50_000_000 // Math.max(1, items.size))
      out_arr = [] of AnyValue
      (n > 0 ? n : 0).times { out_arr.concat(items) }
      out_arr
    end

    private def repeat_tuple(items : TupleValue, n : Int64) : TupleValue
      raise TemplateError.new("memory error", 0) if n > 0 && n > (50_000_000 // Math.max(1, items.items.size))
      out_items = [] of AnyValue
      (n > 0 ? n : 0).times { out_items.concat(items.items) }
      TupleValue.new(out_items)
    end

    private def concat_bytes(a : Bytes, b : Bytes) : Bytes
      result = Bytes.new(a.size + b.size, 0_u8)
      a.copy_to(result)
      b.copy_to(result[a.size, b.size])
      result
    end

    private def repeat_bytes(bytes : Bytes, n : Int64) : Bytes
      return Bytes.new(0) if n <= 0 || bytes.empty?
      raise TemplateError.new("memory error", 0) if n > 50_000_000 // bytes.size
      result = Bytes.new(bytes.size * n.to_i32, 0_u8)
      n.to_i32.times { |i| bytes.copy_to(result[i * bytes.size, bytes.size]) }
      result
    end

    private def multiply(a : AnyV, b : AnyV, line : Int32 = 0) : AnyV # ameba:disable Metrics/CyclomaticComplexity
      # big-int decimal strings are numbers, not strings: check before the
      # sequence-repeat cases so 9223372036854775808 * 2 multiplies
      if (sa = a.as?(BigIntValue))
        if (yb = as_int(b))
          return KrikriJinja.norm_decimal(KrikriJinja.big_mul(sa.value, yb.to_s))
        end
        if (sb = b.as?(BigIntValue))
          return KrikriJinja.norm_decimal(KrikriJinja.big_mul(sa.value, sb.value))
        end
        if (fb = b.as?(Float64))
          return sa.to_f64 * fb
        end
      end
      if (sb = b.as?(BigIntValue))
        if (xa = as_int(a))
          return KrikriJinja.norm_decimal(KrikriJinja.big_mul(xa.to_s, sb.value))
        end
        if (fa = a.as?(Float64))
          return fa * sb.to_f64
        end
      end
      case {a, b}
      when {String, Int64}
        repeat_string(a, b)
      when {String, Bool}
        repeat_string(a, b ? 1i64 : 0i64)
      when {Int64, String}
        repeat_string(b, a)
      when {Bool, String}
        repeat_string(b, a ? 1i64 : 0i64)
      when {Markup, Int64} then Markup.new(repeat_string(a.value, b))
      when {Markup, Bool}  then Markup.new(repeat_string(a.value, b ? 1i64 : 0i64))
      when {Int64, Markup} then Markup.new(repeat_string(b.value, a))
      when {Bool, Markup}  then Markup.new(repeat_string(b.value, a ? 1i64 : 0i64))
      when {Array, Int64}
        repeat_array(a, b)
      when {Array, Bool}
        repeat_array(a, b ? 1i64 : 0i64)
      when {Int64, Array}
        repeat_array(b, a)
      when {Bool, Array}
        repeat_array(b, a ? 1i64 : 0i64)
      when {TupleValue, Int64}
        repeat_tuple(a, b)
      when {TupleValue, Bool}
        repeat_tuple(a, b ? 1i64 : 0i64)
      when {Int64, TupleValue}
        repeat_tuple(b, a)
      when {Bool, TupleValue}
        repeat_tuple(b, a ? 1i64 : 0i64)
      when {BytesValue, Int64}
        BytesValue.new(repeat_bytes(a.bytes, b))
      when {BytesValue, Bool}
        BytesValue.new(repeat_bytes(a.bytes, b ? 1i64 : 0i64))
      when {Int64, BytesValue}
        BytesValue.new(repeat_bytes(b.bytes, a))
      when {Bool, BytesValue}
        BytesValue.new(repeat_bytes(b.bytes, a ? 1i64 : 0i64))
      else
        x = as_int(a)
        y = as_int(b)
        if x && y
          begin
            x * y
          rescue OverflowError
            KrikriJinja.norm_decimal(KrikriJinja.big_mul(x.to_s, y.to_s))
          end
        elsif a.is_a?(BigIntValue) && (y || b.is_a?(BigIntValue))
          KrikriJinja.norm_decimal(KrikriJinja.big_mul(a.value, y ? y.to_s : b.as(BigIntValue).value))
        elsif b.is_a?(BigIntValue) && x
          KrikriJinja.norm_decimal(KrikriJinja.big_mul(x.to_s, b.value))
        elsif (x || a.is_a?(Float64) || a.is_a?(BigIntValue)) &&
              (y || b.is_a?(Float64) || b.is_a?(BigIntValue))
          (x || (a.is_a?(Float64) ? a.as(Float64) : a.as(BigIntValue).to_f64)) *
            (y || (b.is_a?(Float64) ? b.as(Float64) : b.as(BigIntValue).to_f64))
        else
          if sequence_type(a) && !integer_operand?(b)
            lt = KrikriJinja.type_label(a)
            rt = KrikriJinja.type_label(b)
            raise TemplateError.new("can't multiply sequence by non-int of type '#{rt}'", line,
              kind: ErrorKind::Type, operand_types: [lt, rt])
          elsif sequence_type(b) && !integer_operand?(a)
            lt = KrikriJinja.type_label(a)
            rt = KrikriJinja.type_label(b)
            raise TemplateError.new("can't multiply sequence by non-int of type '#{lt}'", line,
              kind: ErrorKind::Type, operand_types: [lt, rt])
          end
          raise operand_error(a, b, "*", line)
        end
      end
    end

    private def numish(v : AnyV) : Float64?
      v.as?(Float64) || as_int(v).try(&.to_f64) || v.as?(BigIntValue).try(&.to_f64)
    end

    # CPython's ZeroDivisionError wording depends on the operand types:
    # int true division says "division by zero", a float operand says
    # "float division by zero"; `//` keeps "integer division or modulo by
    # zero" for ints and uses "float floor division by zero" with a float;
    # `%` uses "integer modulo by zero" for ints and "float modulo by zero"
    # with a float. Big-int values count as ints.
    private def divide(a : AnyV, b : AnyV, line : Int32 = 0) : AnyV
      x = numish(a)
      y = numish(b)
      raise operand_error(a, b, "/", line) unless x && y
      if y == 0.0
        float_operand = a.is_a?(Float64) || b.is_a?(Float64)
        raise TemplateError.new(float_operand ? "float division by zero" : "division by zero", 0)
      end
      x / y
    end

    private def floor_divide(a : AnyV, b : AnyV, line : Int32 = 0) : AnyV
      if (x = as_int(a)) && (y = as_int(b))
        raise TemplateError.new("integer division or modulo by zero", 0) if y == 0
        x // y
      elsif (s1 = big_dec_str(a)) && (s2 = big_dec_str(b))
        raise TemplateError.new("integer division or modulo by zero", 0) if s2 == "0" || s2 == "-0"
        q, _ = KrikriJinja.big_divmod(s1, s2)
        KrikriJinja.norm_decimal(q)
      else
        x = numish(a)
        y = numish(b)
        raise operand_error(a, b, "//", line) unless x && y
        raise TemplateError.new("float floor division by zero", 0) if y == 0.0
        r = PyLibM.fmod(x, y)
        q = ((x - r) / y).floor
        q -= 1.0 if r != 0.0 && (r < 0.0) != (y < 0.0)
        q = -0.0 if q == 0.0 && (1.0 / (x / y)) < 0.0
        q
      end
    end

    private def modulo(a : AnyV, b : AnyV, line : Int32 = 0) : AnyV
      if (x = as_int(a)) && (y = as_int(b))
        raise TemplateError.new("integer modulo by zero", 0) if y == 0
        r = x % y
        r = r + y.abs if r != 0 && (r < 0) != (y < 0)
        r
      elsif (s1 = big_dec_str(a)) && (s2 = big_dec_str(b))
        raise TemplateError.new("integer modulo by zero", 0) if s2 == "0" || s2 == "-0"
        _, r = KrikriJinja.big_divmod(s1, s2)
        KrikriJinja.norm_decimal(r)
      else
        x = numish(a)
        y = numish(b)
        raise operand_error(a, b, "%", line) unless x && y
        raise TemplateError.new("float modulo by zero", 0) if y == 0.0
        r = PyLibM.fmod(x, y)
        r = r + y if r != 0 && (r < 0) != (y < 0)
        r = 0.0 if r == 0
        r
      end
    end

    private def power(a : AnyV, b : AnyV, line : Int32 = 0) : AnyV
      if (x = as_int(a)) && (y = as_int(b))
        if y >= 0
          raise TemplateError.new("integer power result too large", 0) if y > 1 && x.to_s.size * y > 40_000
          begin
            return x ** y
          rescue OverflowError
            return KrikriJinja.norm_decimal(KrikriJinja.big_pow(x, y))
          end
        else
          raise TemplateError.new("0.0 cannot be raised to a negative power", 0) if x == 0
          return x.to_f64 ** y
        end
      end
      if (s1 = big_dec_str(a)) && (yb = as_int(b)) && yb >= 0
        raise TemplateError.new("integer power result too large", 0) if yb > 1 && s1.lstrip('-').size * yb > 40_000
        return KrikriJinja.norm_decimal(KrikriJinja.big_pow_str(s1, yb))
      end
      if (x = as_int(a)) && (big_exp = b.as?(BigIntValue))
        raise TemplateError.new("0.0 cannot be raised to a negative power", 0) if x == 0 && big_exp.negative?
        return x if x == 0 || x == 1
        return (big_exp.digits[-1] - '0') % 2 == 0 ? 1i64 : -1i64 if x == -1
      end
      af = numish(a)
      bf = numish(b)
      raise operand_error(a, b, "** or pow()", line) unless af && bf
      raise TemplateError.new("0.0 cannot be raised to a negative power", 0) if af == 0.0 && bf < 0
      r = af ** bf
      raise TemplateError.new("numerical result out of range", 0) if r.infinite? && !af.infinite? && !bf.infinite?
      r
    end

    private def negate(v : AnyV, line : Int32 = 0) : AnyV
      case v
      when Int64       then -v
      when Float64     then -v
      when Bool        then v ? -1i64 : 0i64
      when BigIntValue then v.negated
      else
        label = KrikriJinja.type_label(v)
        raise TemplateError.new("bad operand type for unary -: '#{label}'", line,
          kind: ErrorKind::Type, operand_types: [label])
      end
    end

    private def eval_compare(expr : Nodes::CompareNode) : Bool
      left = eval(expr.left)
      expr.ops.each_with_index do |op, i|
        right = eval(expr.comparators[i])
        ok = case op
             when "==" then values_equal(left, right)
             when "!=" then !values_equal(left, right)
             when "<"  then compare_values(left, right, "<") < 0
             when ">"  then compare_values(left, right, ">") > 0
             when "<=" then compare_values(left, right, "<=") <= 0
             when ">=" then compare_values(left, right, ">=") >= 0
               # Python's `x in list` never raises for an undefined LEFT
               # operand: membership simply reports False, which is what real
               # Ansible's own `{{ undefined_var in some_list }}` does. A
               # STRING container is the exception - Python raises there.
             when "in"
               contains?(right, left)
             when "not in"
               !contains?(right, left)
             else raise TemplateError.new("unknown comparison #{op}", expr.line)
             end
        return false unless ok
        left = right
      end
      true
    end

    # Built-in filters whose value is a container they never read: a
    # container holding an undefined still answers (length/count), while a
    # direct undefined value still propagates.
    CONTAINER_NON_CONSUMING_FILTERS = Set{"length", "count", "first", "last"}

    private def short_filter_name(name : String) : String
      (name.count('.') >= 2 ? name.rpartition('.')[2] : name).downcase
    end

    private def filter_accepts_undefined_value?(name : String) : Bool
      names = @engine.undefined_value_filters
      names.includes?(name.downcase) || names.includes?(short_filter_name(name))
    end

    private def filter_accepts_undefined_argument?(name : String) : Bool
      names = @engine.undefined_argument_filters
      names.includes?(name.downcase) || names.includes?(short_filter_name(name))
    end

    private def direct_propagated_undefined(value : AnyValue) : AnyValue?
      raw = value.raw
      raw.is_a?(Undefined) && !raw.is_a?(CondExprUndefined) ? value : nil
    end

    # The first undefined reachable inside a value's containers (list, dict
    # or tuple), skipping the container itself.
    private def nested_propagated_undefined(value : AnyValue) : AnyValue?
      case raw = value.raw
      when Array
        raw.each do |item|
          if (found = direct_propagated_undefined(item) || nested_propagated_undefined(item))
            return found
          end
        end
      when Hash
        raw.each_value do |item|
          if (found = direct_propagated_undefined(item) || nested_propagated_undefined(item))
            return found
          end
        end
      when TupleValue
        raw.items.each do |item|
          if (found = direct_propagated_undefined(item) || nested_propagated_undefined(item))
            return found
          end
        end
      when GeneratorValue
        raw.items.each do |item|
          if (found = direct_propagated_undefined(item) || nested_propagated_undefined(item))
            return found
          end
        end
      end
      nil
    end

    private def propagated_undefined_from(error : TemplateError) : AnyValue
      undefined = StrictUndefined.new(nil, chainable: true)
      undefined.hint = error.raw_message
      AnyValue.new(undefined)
    end

    # A propagated undefined must still fail when it reaches output without
    # being handled, so a lenient input marker is promoted to a strict one.
    private def strict_propagated_undefined(found : AnyValue) : AnyValue
      raw = found.raw
      return found if !raw.is_a?(Undefined) || raw.is_a?(StrictUndefined)
      undefined = StrictUndefined.new(raw.name, raw.chainable)
      undefined.hint = raw.hint
      AnyValue.new(undefined)
    end

    private def call_undefined_hook(kind : String, name : String, value : AnyValue,
                                    args : Array(AnyValue), kwargs : Hash(String, AnyValue)) : AnyValue
      hook = @engine.undefined_hook
      hook ? hook.call(kind, name, value, args, kwargs) : value
    end

    private def direct_filter_propagation(name : String, value : AnyValue,
                                          args : Array(AnyValue), kwargs : Hash(String, AnyValue)) : AnyValue?
      unless filter_accepts_undefined_value?(name)
        if found = direct_propagated_undefined(value)
          return found
        end
      end
      unless filter_accepts_undefined_argument?(name)
        args.each do |arg|
          if found = direct_propagated_undefined(arg)
            return found
          end
        end
        kwargs.each_value do |arg|
          if found = direct_propagated_undefined(arg)
            return found
          end
        end
      end
      nil
    end

    private def nested_filter_propagation(name : String, value : AnyValue,
                                          args : Array(AnyValue), kwargs : Hash(String, AnyValue)) : AnyValue?
      unless filter_accepts_undefined_value?(name) || CONTAINER_NON_CONSUMING_FILTERS.includes?(short_filter_name(name))
        if found = nested_propagated_undefined(KrikriJinja.filter_reads(short_filter_name(name), value, args, kwargs))
          return found
        end
      end
      unless filter_accepts_undefined_argument?(name)
        args.each do |arg|
          if found = nested_propagated_undefined(arg)
            return found
          end
        end
        kwargs.each_value do |arg|
          if found = nested_propagated_undefined(arg)
            return found
          end
        end
      end
      nil
    end

    private def eval_filter(expr : Nodes::FilterNode) : AnyValue
      value = eval(expr.target)
      f = @ctx.filter(expr.name) ||
          raise KrikriJinja.unknown_name_error("filter", expr.name, expr.line, expr.soft?)
      args, kwargs = eval_call_arguments(expr.args, expr.kwargs)
      ArgValidation.validate_filter(expr.name, args, kwargs)
      if @engine.undefined_propagation
        if found = direct_filter_propagation(expr.name, value, args, kwargs)
          return found
        end
        begin
          value = call_undefined_hook("filter", expr.name, value, args, kwargs)
        rescue e : TemplateError
          raise e unless e.kind == ErrorKind::Undefined
          return propagated_undefined_from(e)
        end
        if found = nested_filter_propagation(expr.name, value, args, kwargs)
          return strict_propagated_undefined(found)
        end
      end
      result = begin
        f.call(value, args, kwargs, @ctx)
      rescue e : TemplateError
        if @engine.undefined_propagation && e.kind == ErrorKind::Undefined &&
           !filter_accepts_undefined_value?(expr.name) && !filter_accepts_undefined_argument?(expr.name)
          return propagated_undefined_from(e)
        end
        raise e
      end
      # ansible-core 2.19 consumes the iterator/generator result of every
      # filter call at the call boundary (_wrap_plugin_output in
      # ansible/_internal/_templating/_jinja_bits.py), so `x | select(...)`
      # reaches the next operation (`| length`, `+ [9]`, `{% set %}`) as a real
      # list - including jinja-core builtin filters like batch/groupby/zip/
      # slice, whose generators real also consumes (live-verified vs 2.19.11).
      # Materialize the engine's lazy GeneratorValue results at this boundary;
      # jinja-core builtin GLOBAL functions stay unwrapped (see eval_call).
      raw = result.raw
      raw.is_a?(GeneratorValue) ? AnyValue.new(raw.materialize) : result
    end

    private def eval_test(expr : Nodes::TestNode) : Bool
      value = eval(expr.target)
      # ansible-core 2.19 raises on EVERY test applied to an undefined
      # value except the two undefined-introspection tests themselves
      # (live-verified matrix vs 2.19.11: `is none`, `is string`,
      # `is sequence`, `is match('x')`, ... all fail the task with the
      # undefined error; only `is defined`/`is undefined` answer
      # leniently). The lenient undefined keeps the old no-raise
      # behavior - only a STRICT undefined reaching a consuming test
      # raises.
      t = @ctx.test(expr.name) ||
          raise KrikriJinja.unknown_name_error("test", expr.name, expr.line, expr.soft?)
      # ansible-core 2.19 raises on EVERY test applied to an undefined
      # value except the two undefined-introspection tests themselves
      # (live-verified matrix vs 2.19.11: `is none`, `is string`,
      # `is sequence`, `is match('x')`, ... all fail the task with the
      # undefined error; only `is defined`/`is undefined` answer
      # leniently). The name check above stays first - real resolves
      # every test name at COMPILE time, so `nope is equal(1)` fails
      # with "No test named 'equal'." even though its operand is
      # undefined (live-verified). The lenient undefined keeps the old
      # no-raise behavior - only a STRICT undefined reaching a consuming
      # test raises.
      if (raw = value.raw).is_a?(Undefined) && raw.as(Undefined).strict? &&
         expr.name != "defined" && expr.name != "undefined"
        raise KrikriJinja.undefined_error(raw.as(Undefined), expr.line)
      end
      args = expr.args.map { |a| eval(a) }
      kwargs = eval_kwargs(expr.kwargs)
      ArgValidation.validate_test(expr.name, args, kwargs)
      if @engine.undefined_propagation
        value = call_undefined_hook("test", expr.name, value, args, kwargs)
      end
      result = t.call(value, args, kwargs, @ctx)
      expr.negated ? !result : result
    end

    # Ansible's own Undefined is CHAINABLE: reaching an attribute of an
    # undefined value yields another undefined rather than raising on the
    # spot, so a fallback like `x | default(other.thing.y)` stays lazy when
    # `x` is defined. Using the chain (stringify/compare/iterate) is what
    # raises, naming the variable the chain started from.
    private def eval_getattr(expr : Nodes::GetattrNode) : AnyValue
      obj = eval(expr.obj)
      if obj.raw.is_a?(Undefined)
        undefined = obj.raw.as(Undefined)
        if undefined.chainable
          return KrikriJinja.copy_undefined_meta(@ctx.undefined_named(undefined.name || expr.attr || "value", undefined.hint), undefined)
        end
        raise KrikriJinja.undefined_error(undefined, expr.line)
      end
      found = get_attr(obj, expr.attr)
      return @ctx.adopt(found) if found
      expr.attr ? @ctx.missing_attribute(obj, expr.attr.not_nil!) : @ctx.undefined_any
    end

    # One more link in a chainable undefined's attribute/item/slice chain.
    # A chain off a STRICT undefined stays strict (real Jinja2's chainable
    # strict undefined preserves both strictness and the original failure
    # message: `{{ [1,2][9][-1] }}` reports "list object has no element 9");
    # rebuilding it from the environment's undefined would demote that to the
    # lenient sentinel.
    private def chain_undefined(undefined : Undefined) : AnyValue
      if undefined.strict?
        chained = StrictUndefined.new(undefined.name || "value", chainable: true)
        chained.hint = undefined.hint
        chained.object_type = undefined.object_type
        chained.attribute = undefined.attribute
        chained.key = undefined.key
        return AnyValue.new(chained)
      end
      KrikriJinja.copy_undefined_meta(@ctx.undefined_named(undefined.name || "value", undefined.hint), undefined)
    end

    private def eval_getitem(expr : Nodes::GetitemNode) : AnyValue # ameba:disable Metrics/CyclomaticComplexity
      obj = eval(expr.obj)
      if obj.raw.is_a?(Undefined)
        undefined = obj.raw.as(Undefined)
        if undefined.chainable
          return chain_undefined(undefined)
        end
        raise KrikriJinja.undefined_error(undefined, expr.line)
      end
      key = eval(expr.key)
      # A lazy generator (`list | unique`) indexes like the list it
      # materializes to: the old fall-through treated it as an
      # unknown object and rendered the lenient undefined for ANY index,
      # including an out-of-range one the hand-rolled side (and real
      # Jinja2, whose generator subscript is a TypeError caught into a
      # strict undefined) hard-fails.
      if obj.raw.is_a?(GeneratorValue)
        obj = AnyValue.new(obj.raw.as(GeneratorValue).materialize)
      end
      result = case raw = obj.raw
               when Hash
                 # Shared lookup so the type-preserving key encodings
                 # (value_helpers.cr) stay in sync across every call site.
                 KrikriJinja.dict_lookup(raw, key) || method_subscript(obj, key) || dict_subscript_miss(obj, raw, key)
               when Array
                 k = key.raw.as?(Int64) || as_int(key.raw) || nil
                 return non_index_subscript(obj, key) unless k.is_a?(Int64)
                 idx = k
                 if idx < -raw.size.to_i64 || idx >= raw.size.to_i64
                   return @ctx.missing_element(obj, idx.to_s, strict_always: @engine.strict_subscripts)
                 else
                   pos = (idx < 0 ? raw.size.to_i64 + idx : idx)
                   (0 <= pos < raw.size) ? raw[pos.to_i32] : nil
                 end
               when BytesValue
                 k = key.raw.as?(Int64) || as_int(key.raw) || nil
                 return non_index_subscript(obj, key) unless k.is_a?(Int64)
                 idx = k
                 bytes = raw.as(BytesValue).bytes
                 if idx < -bytes.size.to_i64 || idx >= bytes.size.to_i64
                   return @ctx.missing_element(obj, idx.to_s, strict_always: @engine.strict_subscripts)
                 end
                 pos = (idx < 0 ? bytes.size.to_i64 + idx : idx)
                 (0 <= pos < bytes.size) ? AnyValue.new(bytes[pos.to_i32].to_i64) : nil
               when String
                 k = key.raw.as?(Int64) || as_int(key.raw) || nil
                 return non_index_subscript(obj, key) unless k.is_a?(Int64)
                 idx = k
                 if idx < -raw.size.to_i64 || idx >= raw.size.to_i64
                   return @ctx.missing_element(obj, idx.to_s)
                 end
                 pos = (idx < 0 ? raw.size.to_i64 + idx : idx)
                 (0 <= pos < raw.size) ? AnyValue.new(raw[pos.to_i32].to_s) : nil
               when Markup
                 k = key.raw.as?(Int64) || as_int(key.raw) || nil
                 return non_index_subscript(obj, key) unless k.is_a?(Int64)
                 idx = k
                 if idx < -raw.value.size.to_i64 || idx >= raw.value.size.to_i64
                   return @ctx.missing_element(obj, idx.to_s)
                 end
                 pos = (idx < 0 ? raw.value.size.to_i64 + idx : idx)
                 (0 <= pos < raw.value.size) ? AnyValue.new(Markup.new(raw.value[pos.to_i32].to_s)) : nil
               when RangeValue
                 k = key.raw.as?(Int64) || as_int(key.raw) || nil
                 return non_index_subscript(obj, key) unless k.is_a?(Int64)
                 if val = raw.at(k)
                   AnyValue.new(val)
                 else
                   return @ctx.missing_element(obj, k.to_s, strict_always: @engine.strict_subscripts)
                 end
               when TupleValue
                 k = key.raw.as?(Int64) || as_int(key.raw) || nil
                 unless k.is_a?(Int64)
                   if key.raw.is_a?(String)
                     if found = raw.field(key.raw.as(String))
                       return found
                     end
                   end
                   return non_index_subscript(obj, key)
                 end
                 idx = k
                 if idx < -raw.items.size.to_i64 || idx >= raw.items.size.to_i64
                   return @ctx.missing_element(obj, idx.to_s, strict_always: @engine.strict_subscripts)
                 else
                   pos = (idx < 0 ? raw.items.size.to_i64 + idx : idx)
                   (0 <= pos < raw.items.size) ? raw.items[pos] : nil
                 end
               when Nil
                 if (nil_k = key.raw.as?(Int64) || as_int(key.raw))
                   return @ctx.missing_element(obj, nil_k.to_s, strict_always: @engine.strict_subscripts)
                 elsif key.raw.is_a?(String) || key.raw.is_a?(Markup)
                   return @ctx.missing_attribute(obj, key.raw.is_a?(Markup) ? key.raw.as(Markup).value : key.raw.as(String))
                 else
                   return @ctx.missing_element(obj, stringify(key))
                 end
               else
                 if key.raw.is_a?(String) || key.raw.is_a?(Markup)
                   name = key.raw.is_a?(Markup) ? key.raw.as(Markup).value : key.raw.as(String)
                   return get_attr(obj, name) || @ctx.missing_attribute(obj, name)
                 end
                 return @ctx.missing_element(obj, stringify(key))
               end
      result ? @ctx.adopt(result) : @ctx.undefined_any
    end

    # Jinja2's `value['name']`: with no such item, the Python method or
    # attribute of that name.
    private def method_subscript(obj : AnyValue, key : AnyValue) : AnyValue?
      key.raw.as?(String).try { |name| PyMethods.lookup(obj, name).try { |found| @ctx.adopt(found) } }
    end

    private def non_index_subscript(obj : AnyValue, key : AnyValue) : AnyValue
      if key.raw.is_a?(String) || key.raw.is_a?(Markup)
        name = key.raw.is_a?(Markup) ? key.raw.as(Markup).value : key.raw.as(String)
        return method_subscript(obj, key) || @ctx.missing_attribute(obj, name)
      end
      @ctx.missing_element(obj, stringify(key))
    end

    # The miss for a dict subscript that found no entry: a string key keeps
    # Jinja's missing-attribute wording, any other key is an element miss.
    private def dict_subscript_miss(obj : AnyValue, raw : Hash(String, AnyValue), key : AnyValue) : AnyValue
      if key.raw.is_a?(String) || key.raw.is_a?(Markup)
        name = key.raw.is_a?(Markup) ? key.raw.as(Markup).value : key.raw.as(String)
        return @ctx.missing_attribute(obj, name)
      end
      @ctx.missing_element(obj, stringify(key))
    end

    private def eval_slice(expr : Nodes::SliceNode) : AnyValue
      obj = eval(expr.obj)
      if obj.raw.is_a?(Undefined)
        undefined = obj.raw.as(Undefined)
        return chain_undefined(undefined) if undefined.chainable
        raise KrikriJinja.undefined_error(undefined, expr.line)
      end
      raw_start = expr.start ? eval(expr.start.not_nil!).raw : nil
      raw_stop = expr.stop ? eval(expr.stop.not_nil!).raw : nil
      raw_step = expr.step ? eval(expr.step.not_nil!).raw : nil

      # Python 3.12+ slices are hashable, so a dict lookup with a slice key
      # raises KeyError(slice(...)); Jinja's direct subscript lets that escape
      # (so `| default`, `is defined`, truthiness and `when:` all fail).
      # Ansible words the template failure as "Error rendering template: slice(...)".
      # Dict hits are hashed, not index-validated: slice() accepts any bound
      # object, and only hashing a STRICT undefined raises its own message
      # while a lenient undefined lands in the KeyError's slice(...) text.
      if obj.raw.is_a?(Hash)
        {raw_start, raw_stop, raw_step}.each do |arg|
          if und = arg.as?(Undefined)
            raise KrikriJinja.undefined_error(und, expr.line) if und.strict?
          end
        end
        text = "slice(#{slice_arg_repr(raw_start)}, #{slice_arg_repr(raw_stop)}, #{slice_arg_repr(raw_step)})"
        raise TemplateError.new(text, expr.line, kind: ErrorKind::Runtime)
      end

      case raw = obj.raw
      when String, Markup, Array, TupleValue, RangeValue, BytesValue
        step = slice_int_arg(raw_step, expr.line) || 1i64
        raise TemplateError.new("slice step cannot be zero", expr.line) if step == 0
        start_i = slice_int_arg(raw_start, expr.line)
        stop_i = slice_int_arg(raw_stop, expr.line)
        case raw
        when String
          idxs = slice_indices(raw.size, start_i, stop_i, step)
          AnyValue.new(idxs.map { |i| raw[i].to_s }.join)
        when Markup
          idxs = slice_indices(raw.value.size, start_i, stop_i, step)
          AnyValue.new(Markup.new(idxs.map { |i| raw.value[i].to_s }.join))
        when Array
          idxs = slice_indices(raw.size, start_i, stop_i, step)
          AnyValue.new(idxs.map { |i| raw[i] })
        when TupleValue
          idxs = slice_indices(raw.items.size, start_i, stop_i, step)
          AnyValue.new(TupleValue.new(idxs.map { |i| raw.items[i] }))
        when BytesValue
          bytes = raw.bytes
          idxs = slice_indices(bytes.size, start_i, stop_i, step)
          result = Bytes.new(idxs.size, 0_u8)
          idxs.each_with_index { |i, j| result[j] = bytes[i] }
          AnyValue.new(BytesValue.new(result))
        else
          AnyValue.new(raw.as(RangeValue).slice(start_i, stop_i, step))
        end
      else
        label = KrikriJinja.type_label(obj)
        if @ctx.undefined.strict?
          raise TemplateError.new("'#{label}' object is not subscriptable", expr.line,
            kind: ErrorKind::Type, operand_types: [label])
        end
        @ctx.undefined_any
      end
    end

    private def slice_int_arg(raw : AnyV, line : Int32) : Int64?
      case raw
      when Nil   then nil
      when Int64 then raw
      when Bool  then raw ? 1i64 : 0i64
      when BigIntValue
        if raw.negative?
          KrikriJinja.big_cmp(raw.digits, "9223372036854775808") > 0 ? Int64::MIN : (raw.to_s.to_i64? || Int64::MIN)
        else
          KrikriJinja.big_cmp(raw.digits, "9223372036854775807") > 0 ? Int64::MAX : (raw.to_s.to_i64? || Int64::MAX)
        end
      else
        raise TemplateError.new("slice indices must be integers or None or have an __index__ method", line, kind: ErrorKind::Type)
      end
    end

    private def slice_arg_repr(raw : AnyV) : String
      case v = raw
      when Nil       then "None"
      when Bool      then v ? "True" : "False"
      when String    then KrikriJinja.py_repr_string(v)
      when Markup    then KrikriJinja.py_repr_string(v.value)
      when Undefined then "Undefined"
      else                stringify(AnyValue.new(v))
      end
    end

    private def slice_indices(size : Int32, start : Int64?, stop : Int64?, step : Int64) : Array(Int32)
      s = if start.nil?
            step > 0 ? 0i64 : (size - 1).to_i64
          elsif start < 0
            size.to_i64 + start
          else
            start
          end
      e = if stop.nil?
            step > 0 ? size.to_i64 : -1i64
          elsif stop < 0
            size.to_i64 + stop
          else
            stop
          end
      s = 0 if step > 0 && s < 0
      idxs = [] of Int32
      if step > 0
        i = s
        while i < e && i < size
          idxs << i.to_i32 if i >= 0
          i += step
        end
      else
        i = s >= size ? size - 1 : s
        while i > e && i >= 0
          idxs << i.to_i32 if i < size
          i += step
        end
      end
      idxs
    end

    # Jinja2's call-argument unpacking (`f(*seq)` / `f(**mapping)`) belongs
    # to every call form, not only a bare function call: a `|` filter and a
    # `{% set x | filter(...) %}` body filter are calls too, so
    # `x | replace(*['a', 'x'])` passes the sequence's elements as separate
    # positional arguments. Only eval_call implemented it, so a starred
    # filter argument arrived as ONE list argument instead
    # (kpg-playbook-generator's "Kpg star args" probes: ansible renders
    # x|a|b where this engine rendered x|['a', 'b']).
    private def eval_call_arguments(args : Array(ExprNode), kwargs : Array(Tuple(String, ExprNode))) : Tuple(Array(AnyValue), Hash(String, AnyValue))
      positional = [] of AnyValue
      kw_exprs = kwargs.dup
      args.each do |a|
        if a.is_a?(Nodes::UnaryOpNode) && a.op == "*"
          positional.concat(KrikriJinja.to_iterable(eval(a.operand)))
        elsif a.is_a?(Nodes::UnaryOpNode) && a.op == "**"
          item = eval(a.operand)
          if item.raw.is_a?(Hash)
            item.raw.as(Hash).each { |k, v| kw_exprs << {k, Nodes::ConstNode.new(v.raw, a.line)} }
          end
        else
          positional << eval(a)
        end
      end
      {positional, eval_kwargs(kw_exprs)}
    end

    private def eval_call(expr : Nodes::CallExprNode, caller_value : AnyValue? = nil) : AnyValue
      func = eval(expr.func)
      args, kwargs = eval_call_arguments(expr.args, expr.kwargs)
      kwargs["caller"] = caller_value if caller_value
      case raw = func.raw
      when Callable
        result = raw.call(args, kwargs, @ctx)
        # Global function calls: real materializes ansible PLUGIN outputs at
        # the call boundary but NOT jinja-core builtins - live-verified vs
        # 2.19.11: `{% set r = range(3) %}{{ r + [9] }}` fails in real with
        # "unsupported operand type(s) for +: 'range' and 'list'", while
        # `query`/`lookup`/`now` (host-registered, non-builtin) are plugin
        # outputs. So only non-builtin callables get their generator results
        # consumed here; builtin marks live in BUILTIN_GLOBALS (globals.cr).
        if !raw.jinja_builtin? && (gen = result.raw).is_a?(GeneratorValue)
          AnyValue.new(gen.materialize)
        else
          result
        end
      when LoopCallable
        raw.call(args, kwargs, @ctx)
      when Markup
        AnyValue.new(raw)
      when Undefined
        # Calling a missing name or attribute reports what was missing.
        raise KrikriJinja.undefined_error(raw, expr.line)
      else
        label = KrikriJinja.type_label(func)
        raise TemplateError.new("'#{label}' object is not callable", expr.line,
          kind: ErrorKind::Type, operand_types: [label])
      end
    end

    private def eval_kwargs(kwargs : Array(Tuple(String, ExprNode))) : Hash(String, AnyValue)
      h = {} of String => AnyValue
      kwargs.each { |k, e| h[k] = eval(e) }
      h
    end
  end
end
