module KrikriJinja
  # A method read from a value without calling it (`'abc'.upper`, `loop.cycle`).
  # A host chooses its text and JSON conversion with `Engine#bound_method_text`
  # and `Engine#bound_method_json`.
  class BoundMethod < Callable
    getter owner : AnyValue
    # The owner's Python type name ("str", "dict", "LoopContext", ...); "type"
    # for class and static methods such as `dict.fromkeys`.
    getter owner_type : String
    getter name : String
    # Python's `builtin_function_or_method`, as opposed to `method`.
    getter? builtin : Bool
    property text_hook : Proc(BoundMethod, String)?
    property json_hook : Proc(BoundMethod, JSON::Any)?

    def initialize(@owner : AnyValue, @owner_type : String, @name : String, @builtin : Bool, @target : Callable)
    end

    def call(args : Array(AnyValue), kwargs : Hash(String, AnyValue), ctx : Context) : AnyValue
      @target.call(args, kwargs, ctx)
    end

    def type_name : String
      @builtin ? "builtin_function_or_method" : "method"
    end

    def text : String
      @text_hook.try(&.call(self)) || default_text
    end

    # Python's repr, with a fixed address.
    def default_text : String
      return "<built-in method #{@name} of #{@owner_type} object at 0x0>" if @builtin
      owner = case raw = @owner.raw
              when LoopBase then raw.context_repr
              else               "<jinja2.utils.#{@owner_type} object at 0x0>"
              end
      "<bound method #{@owner_type}.#{@name} of #{owner}>"
    end

    def to_s(io : IO) : Nil
      io << text
    end

    def to_json_any : JSON::Any
      if hook = @json_hook
        return hook.call(self)
      end
      raise TemplateError.new("Object of type #{type_name} is not JSON serializable", 0, kind: ErrorKind::Conversion)
    end

    # The one bound-method identity implementation, shared by Python's `==`
    # (values_equal in value_helpers.cr) and the `sameas` test (tests.cr) so
    # the two ladders cannot drift apart. Under `==` (`identity: false`),
    # methods match when the name and owner type match and the owners
    # compare like Python's bound-method selves: containers by identity,
    # immutable scalars and bytes by value. Under `is` (`identity: true`),
    # only the method object itself matches: every attribute read builds a
    # new BoundMethod, so two separate reads never match.
    def same_method?(other : BoundMethod, identity : Bool = false) : Bool
      return same?(other) if identity
      return false unless @name == other.name && @owner_type == other.owner_type
      mine = @owner.raw
      theirs = other.owner.raw
      case mine
      when Array      then theirs.is_a?(Array) && mine.same?(theirs)
      when Hash       then theirs.is_a?(Hash) && mine.same?(theirs)
      when TupleValue then theirs.is_a?(TupleValue) && mine.same?(theirs)
      when BytesValue then theirs.is_a?(BytesValue) && mine.bytes == theirs.bytes
      when LoopBase   then theirs.is_a?(LoopBase) && mine.same?(theirs)
      when Callable   then theirs.is_a?(Callable) && mine.same?(theirs)
      else                 mine == theirs || (mine.is_a?(BigIntValue) && theirs.is_a?(BigIntValue) && mine.value == theirs.value)
      end
    end
  end
end
