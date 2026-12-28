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
              when LoopObject   then "<LoopContext #{raw.index + 1}/#{raw.length}>"
              when LoopCallable then "<LoopContext #{raw.index + 1}/#{raw.length}>"
              else                   "<jinja2.utils.#{@owner_type} object at 0x0>"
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

    # Python's `==`: the same method of the same object. Immutable scalars are
    # compared by value, containers by identity.
    def same_method?(other : BoundMethod) : Bool
      return false unless @name == other.name && @owner_type == other.owner_type
      mine = @owner.raw
      theirs = other.owner.raw
      case mine
      when Array      then theirs.is_a?(Array) && mine.same?(theirs)
      when Hash       then theirs.is_a?(Hash) && mine.same?(theirs)
      when TupleValue then theirs.is_a?(TupleValue) && mine.same?(theirs)
      when BytesValue then theirs.is_a?(BytesValue) && mine.bytes == theirs.bytes
      when LoopObject then theirs.is_a?(LoopObject) && mine.same?(theirs)
      when Callable   then theirs.is_a?(Callable) && mine.same?(theirs)
      else                 mine == theirs || (mine.is_a?(BigIntValue) && theirs.is_a?(BigIntValue) && mine.value == theirs.value)
      end
    end
  end
end
