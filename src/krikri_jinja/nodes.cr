require "big"

module KrikriJinja
  # Render-time values: a JSON::Any-style wrapper so arrays/hashes can hold
  # arbitrary values (Crystal cannot express recursive type aliases).
  class AnyValue
    getter raw : AnyV

    def initialize(@raw : AnyV)
    end

    def self.wrap(x : AnyV | AnyValue) : AnyValue
      x.is_a?(AnyValue) ? x : AnyValue.new(x)
    end
  end

  # A Python tuple value (produced by dictsort/items); stringifies with
  # parentheses and supports iteration/unpacking/indexing like an array.
  class TupleValue
    getter items : Array(AnyValue)
    # Attribute names of the items, in order, for a named tuple
    # (`groupby`'s `grouper` and `list`); nil for a plain tuple.
    getter field_names : Array(String)?

    def initialize(@items, @field_names : Array(String)? = nil)
    end

    # The item called *name*, or nil when there is no such field.
    def field(name : String) : AnyValue?
      @field_names.try(&.index(name)).try { |i| @items[i]? }
    end
  end

  # A Python `bytes` value (an immutable byte sequence), produced by
  # `str.encode`, `int.to_bytes` and bytes methods. `repr`/`str` render as
  # `b'...'`; iteration and indexing yield ints like Python 3.
  class BytesValue
    getter bytes : Bytes

    def initialize(@bytes : Bytes)
    end

    def self.from_string(s : String) : BytesValue
      new(s.to_slice.dup)
    end
  end

  # Base class for an opaque, caller-supplied context handed to registered
  # filters, tests, and functions. Hosts that need controller-side state
  # (variable scope, role paths, plugin runners) subclass this and read it
  # back from `ctx.host_context` inside their registrations.
  abstract class HostContext
  end

  # Supplies variables on demand, for hosts whose variable scope is large or
  # whose values need host-side preparation before the engine can use them.
  # A context consults its resolver for a name that no scope defines, before
  # falling back to globals. Returning nil leaves the name to the globals and
  # then to the engine's undefined value.
  abstract class VariableResolver
    abstract def resolve(name : String) : AnyValue?
  end

  # Marker for undefined variables, mirroring Jinja's Undefined behavior:
  # stringifies to "", is falsy, fails `is none`, and raises on operations.
  class Undefined
    property name : String?
    # Ansible's own Undefined is CHAINABLE: reaching an attribute or item of
    # an undefined value yields another undefined instead of raising, so
    # `x | default(other.thing.y)` stays lazy when `x` is defined. Jinja2's
    # own default is not chainable and raises on the spot.
    property chainable : Bool
    # Jinja's undefined hint: the whole error message when the value is
    # undefined for a more specific reason than a missing name (a missing
    # attribute or key).
    property hint : String?
    # Structured details for a miss, surfaced on TemplateError when the
    # undefined value is consumed.
    property object_type : String?
    property attribute : String?
    property key : String?

    def initialize(@name : String? = nil, @chainable : Bool = false)
    end

    def strict? : Bool
      false
    end

    def ==(other : Undefined) : Bool
      true
    end

    def ==(other) : Bool
      false
    end

    # The one construction path for undefined miss markers: the concrete class
    # follows the resolved strictness (*base*'s unless +strict+ overrides it, so
    # a lenient engine stays lenient, a strict chain stays strict, and a
    # propagated marker is promoted), chainability is carried from *base* unless
    # overridden, and the miss metadata is stamped in one place. Every miss site
    # (Context name/attribute/element misses, the empty-sequence and
    # item-attribute filters, evaluator propagation and chaining) routes through
    # here so the strict/lenient branch and the metadata fields cannot drift.
    def self.build(base : Undefined? = nil, name : String? = nil, strict : Bool? = nil,
                   chainable : Bool? = nil, hint : String? = nil,
                   object_type : String? = nil, attribute : String? = nil,
                   key : String? = nil) : Undefined
      default_strict = base.nil? ? false : base.strict?
      default_chainable = base.nil? ? false : base.chainable
      is_strict = strict.nil? ? default_strict : strict
      is_chainable = chainable.nil? ? default_chainable : chainable
      value = is_strict ? StrictUndefined.new(name, is_chainable) : Undefined.new(name, is_chainable)
      value.hint = hint
      value.object_type = object_type
      value.attribute = attribute
      value.key = key
      value
    end
  end

  # The base Undefined an else-less inline conditional yields; a distinct
  # class so a host can tell it from an unresolved name's marker.
  class CondExprUndefined < Undefined
  end

  class StrictUndefined < Undefined
    def strict? : Bool
      true
    end
  end

  # Ansible's strict undefined: raises when an undefined value is USED, and
  # chains through attribute/subscript access on the way there.
  def self.ansible_strict_undefined : StrictUndefined
    StrictUndefined.new(nil, chainable: true)
  end

  # The message real Jinja2/Ansible reports names the variable that was
  # missing; fall back to a generic word when the name is unknown.
  def self.undefined_message(value : Undefined) : String
    value.hint || "'#{value.name || "missing"}' is undefined"
  end

  # Jinja's own message for an attribute miss on a resolved container
  # ("'dict object' has no attribute 'x'", or the 'None' variant), shared by
  # Context#missing_attribute and the min/max filters' item-attribute miss so
  # both word it identically.
  def self.attribute_miss_hint(obj : AnyValue, name : String) : String
    if obj.raw.nil?
      "'None' has no attribute '#{name}'"
    else
      "'#{type_label(obj)} object' has no attribute '#{name}'"
    end
  end

  # One structured undefined error, carrying the missing name and any
  # attribute/item-miss context the undefined value accumulated.
  def self.undefined_error(value : Undefined, line : Int32 = 0, operation : String? = nil) : TemplateError
    TemplateError.new(undefined_message(value), line, kind: ErrorKind::Undefined,
      operation: operation, undefined_name: value.name,
      object_type: value.object_type, attribute: value.attribute, key: value.key)
  end

  def self.copy_undefined_meta(target : AnyValue, source : Undefined) : AnyValue
    if undefined = target.raw.as?(Undefined)
      undefined.object_type = source.object_type
      undefined.attribute = source.attribute
      undefined.key = source.key
    end
    target
  end

  # Lazily-evaluated filter results (map/select/selectattr and friends);
  # iterable like an array but has no length, matching Python generators.
  class GeneratorValue
    getter items : Array(AnyValue)
    getter fail : String?

    def initialize(@items, @fail = nil)
    end

    def materialize : Array(AnyValue)
      if f = @fail
        raise TemplateError.new(f, 0)
      end
      @items
    end
  end

  # Python's range object: a lazy arithmetic sequence. It stringifies as
  # "range(start, stop[, step])" (unlike a list) but supports length,
  # indexing, iteration and membership.
  class RangeValue
    getter start : Int64
    getter stop : Int64
    getter step : Int64

    def initialize(@start : Int64, @stop : Int64, @step : Int64)
    end

    def length : Int64
      count = if @step > 0
                @stop <= @start ? 0i128 : (@stop.to_i128 - @start.to_i128 - 1i128) // @step.to_i128 + 1i128
              else
                @stop >= @start ? 0i128 : (@start.to_i128 - @stop.to_i128 - 1i128) // (-@step.to_i128) + 1i128
              end
      count > Int64::MAX ? Int64::MAX : count.to_i64
    end

    def at(index : Int64) : Int64?
      len = length
      pos = index < 0 ? len + index : index
      return if pos < 0 || pos >= len
      value = @start.to_i128 + pos.to_i128 * @step.to_i128
      value.clamp(Int64::MIN, Int64::MAX).to_i64
    end

    def includes?(value : Int64) : Bool
      return false if @step > 0 ? (value < @start || value >= @stop) : (value > @start || value <= @stop)
      (@start.to_i128 - value.to_i128) % @step.to_i128 == 0
    end

    def equals?(other : RangeValue) : Bool
      len = length
      return false unless len == other.length
      return true if len == 0
      return @start == other.start if len == 1
      @start == other.start && @step == other.step
    end

    def first_value : Int64?
      length == 0 ? nil : @start
    end

    def last_value : Int64?
      len = length
      return if len == 0
      (@start.to_i128 + (len - 1).to_i128 * @step.to_i128).clamp(Int64::MIN, Int64::MAX).to_i64
    end

    # Python's range[start:stop:step]: the slice of a range is another range.
    def slice(slice_start : Int64?, slice_stop : Int64?, slice_step : Int64) : RangeValue
      len = length
      lower = slice_step < 0 ? -1i128 : 0i128
      upper = slice_step < 0 ? len.to_i128 - 1 : len.to_i128
      s = slice_start.nil? ? (slice_step < 0 ? upper : lower) : slice_start.to_i128
      if slice_start
        if s < 0
          s += len
          s = lower if s < lower
        elsif s > upper
          s = upper
        end
      end
      e = slice_stop.nil? ? (slice_step < 0 ? lower : upper) : slice_stop.to_i128
      if slice_stop
        if e < 0
          e += len
          e = lower if e < lower
        elsif e > upper
          e = upper
        end
      end
      new_start = @start.to_i128 + s * @step.to_i128
      new_stop = @start.to_i128 + e * @step.to_i128
      new_step = @step.to_i128 * slice_step.to_i128
      RangeValue.new(new_start.clamp(Int64::MIN, Int64::MAX).to_i64,
        new_stop.clamp(Int64::MIN, Int64::MAX).to_i64,
        new_step.clamp(Int64::MIN, Int64::MAX).to_i64)
    end

    def to_a : Array(AnyValue)
      len = length
      raise TemplateError.new("range too large to materialize", 0) if len > 10_000_000_i64
      Array(AnyValue).new(len.to_i32) do |i|
        AnyValue.new(@start.to_i128.+(i.to_i128 * @step.to_i128).clamp(Int64::MIN, Int64::MAX).to_i64)
      end
    end

    def repr : String
      if @step == 1
        "range(#{@start}, #{@stop})"
      else
        "range(#{@start}, #{@stop}, #{@step})"
      end
    end

    def to_s(io : IO) : Nil
      io << repr
    end
  end

  # Loop assignment target: a plain name or a nested tuple pattern like
  # (a, (b, c)).
  class TargetSpec
    property name : String
    property children : Array(TargetSpec)?

    def initialize(@name, @children = nil)
    end

    # The leaf names in document order: a parenthesized group contributes its
    # children's names, left to right. Recursion appends into a caller-owned
    # array so no intermediate arrays are allocated; the default argument is
    # the caller-facing entry point.
    def leaf_names(names = [] of String) : Array(String)
      if kids = @children
        kids.each { |kid| kid.leaf_names(names) }
      else
        names << @name
      end
      names
    end

    # Early-exit membership check for a leaf name, avoiding the array build
    # of `leaf_names` (krikri #96/L13).
    def contains_leaf?(name : String) : Bool
      if kids = @children
        kids.any? { |kid| kid.contains_leaf?(name) }
      else
        @name == name
      end
    end
  end

  # Canonical decimal form of a big integer, shared by BigIntValue's
  # validation and the wire-format decode in KrikriJinja.from_json_any.
  BIGINT_DECIMAL_REGEX = /\A-?(0|[1-9]\d*)\z/

  # Radix literal prefixes: the base and digit alphabet per prefix character,
  # the single place the lexer's scan and the parser's conversion consult.
  def self.radix_info(prefix : Char) : Tuple(Int32, String)?
    case prefix.downcase
    when 'x' then {16i32, "0123456789abcdefABCDEF"}
    when 'o' then {8i32, "01234567"}
    when 'b' then {2i32, "01"}
    end
  end

  class BigIntValue
    getter value : String

    def self.parse(value : String) : Int64 | BigIntValue
      value.to_i64? || new(value)
    end

    # Digit text of a 0x/0o/0b literal (prefix stripped) in *radix*: an
    # Int64 when it fits, otherwise a BigIntValue - the single conversion
    # point for radix integer literals.
    def self.parse_radix(digits : String, radix : Int32) : Int64 | BigIntValue
      digits.to_i64?(radix) || new(BigInt.new(digits, radix).to_s)
    end

    def initialize(@value : String)
      unless @value.matches?(BIGINT_DECIMAL_REGEX)
        raise TemplateError.new("invalid big integer: #{@value}", 0, kind: ErrorKind::Type)
      end
    end

    def to_s : String
      @value
    end

    def to_f64 : Float64
      @value.to_f64
    end

    def negative? : Bool
      @value.starts_with?('-')
    end

    def zero? : Bool
      @value == "0"
    end

    def digits : String
      @value.lstrip('-')
    end

    def negated : BigIntValue
      BigIntValue.new(negative? ? digits : "-#{digits}")
    end

    def absolute : BigIntValue
      BigIntValue.new(digits)
    end
  end

  # Anything a filter/test/global function may return.
  alias AnyV = Bool? | Int64 | Float64 | String | BigIntValue | Array(AnyValue) |
               Hash(String, AnyValue) | Callable | Markup | LoopObject | LoopCallable | LoopRange | Undefined | TupleValue | GeneratorValue | RangeValue |
               BytesValue | HostObject

  # A host-defined value type (a date, a duration, ...) taking part in
  # templates through Python-style hooks. Every hook has a default that
  # means "not supported", so a host implements only what its type does.
  abstract class HostObject
    # Python's str(): what `{{ value }}` renders.
    abstract def to_s(io : IO) : Nil

    # Python's repr(), used inside list/dict output. Defaults to str().
    def repr : String
      to_s
    end

    # Attribute or method lookup (`value.days`, `value.strftime(...)`);
    # nil when the object has no such attribute.
    def get_attr(name : String) : AnyValue?
      nil
    end

    # A binary arithmetic operator with *other*. *reflected* is true when
    # this object is the right-hand operand (Python's __radd__ and
    # friends). Nil means unsupported for that operand.
    def binary_op(op : String, other : AnyValue, reflected : Bool) : AnyValue?
      nil
    end

    # Ordering against *other* (-1, 0, 1), or nil when incomparable.
    def compare(other : AnyValue) : Int32?
      nil
    end

    def truthy? : Bool
      true
    end

    # Python's type name for this host value in error messages. A host type
    # may override it; generic host objects report ``object`` so no Crystal
    # class name leaks into a template error.
    def python_type_name : String
      "object"
    end

    # How the value crosses into JSON (tojson, host conversions).
    def to_json_any : JSON::Any
      JSON::Any.new(to_s)
    end
  end

  # Marker for callable values (macros and host-provided functions).
  abstract class Callable
    # ansible-core 2.19 materializes plugin outputs at the call boundary but
    # NOT jinja-core builtins (range/dict/lipsum/cycler/... stay unmaterialized:
    # `{% set r = range(3) %}{{ r + [9] }}` fails in real with "unsupported
    # operand type(s) for +: 'range' and 'list'"). BUILTIN_GLOBALS marks its
    # entries so the evaluator wraps only everything else.
    property? jinja_builtin : Bool = false

    abstract def call(args : Array(AnyValue), kwargs : Hash(String, AnyValue), ctx : Context) : AnyValue
  end

  module Nodes
    abstract class Node
      property line : Int32

      def initialize(@line : Int32)
      end
    end

    # --- template-level nodes -------------------------------------------------

    class TemplateNode < Node
      property body : Array(Node)

      def initialize(@body : Array(Node), line : Int32)
        super(line)
      end
    end

    class TextNode < Node
      property text : String

      def initialize(@text : String, line : Int32)
        super(line)
      end
    end

    class OutputNode < Node
      property expr : ExprNode

      def initialize(@expr : ExprNode, line : Int32)
        super(line)
      end
    end

    class IfNode < Node
      property branches : Array(Tuple(ExprNode, Array(Node)))
      property orelse : Array(Node)?

      def initialize(@branches, @orelse, line : Int32)
        super(line)
      end
    end

    class ForNode < Node
      property targets : Array(TargetSpec)
      property iter : ExprNode
      property body : Array(Node)
      property orelse : Array(Node)?
      property test : ExprNode? # {% for x in y if cond %}
      property recursive : Bool

      def initialize(@targets, @iter, @body, @orelse, @test, @recursive, line : Int32)
        super(line)
      end
    end

    class SetNode < Node
      property targets : Array(String)
      property expr : ExprNode
      property attr_target : ExprNode?    # {% set ns.attr = x %}
      property target_spec : TargetSpec?  # {% set a, (b, c) = x %}
      property body : Array(Nodes::Node)? # {% set x %}...{% endset %}
      property filter_name : String?
      property filter_args : Array(ExprNode)?
      property filter_kwargs : Array(Tuple(String, ExprNode))?

      def initialize(@targets, @expr, @attr_target, line : Int32)
        super(line)
      end
    end

    class BlockNode < Node
      property name : String
      property body : Array(Node)

      def initialize(@name, @body, line : Int32)
        super(line)
      end
    end

    class MacroNode < Node
      property name : String
      property params : Array(Tuple(String, ExprNode?)) # name + default
      property body : Array(Node)
      getter catch_kwargs : Bool
      getter catch_varargs : Bool
      getter accesses_caller : Bool

      def initialize(@name, @params, @body, line : Int32)
        super(line)
        @catch_kwargs = catches?("kwargs")
        @catch_varargs = catches?("varargs")
        @accesses_caller = NameUsage.reads?("caller", @body)
      end

      private def catches?(name : String) : Bool
        !@params.any? { |(pname, _)| pname == name } && NameUsage.reads?(name, @body)
      end
    end

    class CallNode < Node
      property macro_expr : ExprNode
      property args : Array(ExprNode)
      property kwargs : Array(Tuple(String, ExprNode))
      property body : Array(Node)?
      property call_params : Array(Tuple(String, ExprNode?))?
      getter catch_kwargs : Bool
      getter catch_varargs : Bool
      getter accesses_caller : Bool

      def initialize(@macro_expr, @args, @kwargs, @body, @call_params, line : Int32)
        super(line)
        if body = @body
          params = @call_params || [] of Tuple(String, ExprNode?)
          @catch_kwargs = !params.any? { |(pname, _)| pname == "kwargs" } && NameUsage.reads?("kwargs", body)
          @catch_varargs = !params.any? { |(pname, _)| pname == "varargs" } && NameUsage.reads?("varargs", body)
          @accesses_caller = NameUsage.reads?("caller", body)
        else
          @catch_kwargs = false
          @catch_varargs = false
          @accesses_caller = false
        end
      end
    end

    class FilterBlockNode < Node
      property filter : ExprNode # FilterExpr
      property body : Array(Node)

      def initialize(@filter, @body, line : Int32)
        super(line)
      end
    end

    # The legacy `{% spaceless %}` tag: renders its body, then drops the
    # whitespace that sits between adjacent HTML tags.
    class SpacelessNode < Node
      property body : Array(Node)

      def initialize(@body, line : Int32)
        super(line)
      end
    end

    # `{% debug %}`: dumps the variables in scope plus the filter and test
    # inventory available to the template.
    class DebugNode < Node
      def initialize(line : Int32)
        super(line)
      end
    end

    class WithNode < Node
      property bindings : Array(Tuple(String, ExprNode))
      property body : Array(Node)

      def initialize(@bindings, @body, line : Int32)
        super(line)
      end
    end

    class IncludeNode < Node
      property template : ExprNode
      property ignore_missing : Bool
      property with_context : Bool

      def initialize(@template, @ignore_missing, @with_context, line : Int32)
        super(line)
      end
    end

    class ExtendsNode < Node
      property template : ExprNode

      def initialize(@template, line : Int32)
        super(line)
      end
    end

    class ImportNode < Node
      property template : ExprNode
      property names : Array(Tuple(String, String)) # (source name, bound alias)
      property context : Bool
      property from_import : Bool

      def initialize(@template, @names, @context, @from_import = false, line : Int32 = 0)
        super(line)
      end
    end

    class DoNode < Node
      property expr : ExprNode

      def initialize(@expr, line : Int32)
        super(line)
      end
    end

    class PrintNode < Node
      property exprs : Array(ExprNode)

      def initialize(@exprs, line : Int32)
        super(line)
      end
    end

    class AutoescapeNode < Node
      property enabled : Bool
      property body : Array(Node)

      def initialize(@enabled, @body, line : Int32)
        super(line)
      end
    end

    # `{% trans %}...{% pluralize %}...{% endtrans %}` from the documented
    # i18n extension. With no translation backend installed the block renders
    # its own body, so the tag parses and renders without gettext.
    class TransNode < Node
      # The pgettext context string, `{% trans "fruit" %}`. Parsed and kept
      # for a translation backend; with none installed it changes nothing.
      property context : ExprNode?
      property args : Array(Tuple(String, ExprNode)) # {% trans name=expr %}
      property body : Array(Node)                    # singular form
      property plural : Array(Node)?                 # after {% pluralize %}
      property plural_count : String?                # {% pluralize count %}
      property count_var : String?                   # default plural selector
      property trimmed : Bool?                       # trimmed/notrimmed

      def initialize(@context, @args, @body, @plural, @plural_count, @count_var,
                     @trimmed, line : Int32)
        super(line)
      end
    end

    # --- expression nodes ------------------------------------------------------

    abstract class ExprNode < Node
    end

    class ConstNode < ExprNode
      property value : AnyV

      def initialize(@value, line : Int32)
        super(line)
      end
    end

    class NameNode < ExprNode
      property name : String

      def initialize(@name, line : Int32)
        super(line)
      end
    end

    class ListExprNode < ExprNode
      property items : Array(ExprNode)

      def initialize(@items, line : Int32)
        super(line)
      end
    end

    class TupleExprNode < ExprNode
      property items : Array(ExprNode)

      def initialize(@items, line : Int32)
        super(line)
      end
    end

    class DictExprNode < ExprNode
      property keys : Array(ExprNode)
      property values : Array(ExprNode)

      def initialize(@keys, @values, line : Int32)
        super(line)
      end
    end

    class BinOpNode < ExprNode
      property op : String
      property left : ExprNode
      property right : ExprNode

      def initialize(@op, @left, @right, line : Int32)
        super(line)
      end
    end

    class UnaryOpNode < ExprNode
      property op : String
      property operand : ExprNode

      def initialize(@op, @operand, line : Int32)
        super(line)
      end
    end

    class CompareNode < ExprNode
      property left : ExprNode
      property ops : Array(String)
      property comparators : Array(ExprNode)

      def initialize(@left, @ops, @comparators, line : Int32)
        super(line)
      end
    end

    # A filter or test node, looked up by name.
    module Feature
      # Set inside an `if`: an unknown name then only fails when reached.
      property? soft : Bool = false
    end

    class FilterNode < ExprNode
      include Feature
      property name : String
      property args : Array(ExprNode)
      property kwargs : Array(Tuple(String, ExprNode))
      property target : ExprNode

      def initialize(@name, @args, @kwargs, @target, line : Int32)
        super(line)
      end
    end

    class TestNode < ExprNode # `x is divisibleby 3`
      include Feature
      property name : String
      property args : Array(ExprNode)
      property kwargs : Array(Tuple(String, ExprNode))
      property target : ExprNode
      property negated : Bool

      def initialize(@name, @args, @kwargs, @target, @negated, line : Int32)
        super(line)
      end
    end

    class GetattrNode < ExprNode
      property obj : ExprNode
      property attr : String

      def initialize(@obj, @attr, line : Int32)
        super(line)
      end
    end

    class GetitemNode < ExprNode
      property obj : ExprNode
      property key : ExprNode

      def initialize(@obj, @key, line : Int32)
        super(line)
      end
    end

    class SliceNode < ExprNode
      property obj : ExprNode
      property start : ExprNode?
      property stop : ExprNode?
      property step : ExprNode?

      def initialize(@obj, @start, @stop, @step, line : Int32)
        super(line)
      end
    end

    class CallExprNode < ExprNode
      property func : ExprNode
      property args : Array(ExprNode)
      property kwargs : Array(Tuple(String, ExprNode))

      def initialize(@func, @args, @kwargs, line : Int32)
        super(line)
      end
    end

    class CondExprNode < ExprNode
      property test : ExprNode
      property truthy : ExprNode
      property falsy : ExprNode?

      def initialize(@test, @truthy, @falsy, line : Int32)
        super(line)
      end
    end

    class ConcatNode < ExprNode
      property parts : Array(ExprNode)

      def initialize(@parts, line : Int32)
        super(line)
      end
    end
  end

  alias ExprNode = Nodes::ExprNode
  alias Node = Nodes::Node
end
