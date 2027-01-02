require "sync/rw_lock"

module KrikriJinja
  # Shared per-render nesting counter: include/import sub-contexts and macro
  # closures all point at the same state so a cycle across templates or
  # macros trips the guard instead of overflowing the stack.
  class CallDepth
    property depth : Int32 = 0
    # Nesting of `{% call %}` bodies, bounded separately from macros.
    property caller_depth : Int32 = 0
  end

  # Maximum nested template calls before a recursive cycle aborts. Real
  # ansible/Jinja2's Python recursion limit allows ~50 levels of recursive
  # macro comfortably (RC-007) while cycles trip long before a Crystal stack
  # overflow.
  MAX_TEMPLATE_NESTING = 100

  def self.with_call_depth(ctx : Context, line : Int32 = 0, & : -> T) : T forall T
    state = ctx.call_depth
    state.depth += 1
    if state.depth > MAX_TEMPLATE_NESTING
      state.depth -= 1
      raise TemplateRecursionError.new(line)
    end
    begin
      yield
    ensure
      state.depth -= 1
    end
  end

  # What one render has output so far, shared by every context of that render.
  class OutputCounts
    getter output_nodes : Int64 = 0_i64
    getter none_outputs : Int64 = 0_i64
    getter result_nodes : Int64 = 0_i64
    # Above zero while rendering into a buffer that an expression or
    # statement consumes (macro body, set block, ...).
    property capture_depth : Int32 = 0

    def note_output_node(none : Bool) : Nil
      @output_nodes += 1
      @none_outputs += 1 if none
      note_result_node
    end

    def note_result_node : Nil
      @result_nodes += 1 if @capture_depth == 0
    end
  end

  # What a render produced and what it output, from `Engine#render_result`.
  #
  # An output node is one evaluation of a `{{ }}`, or of a `{% trans %}`
  # block (its substitutions are part of that one message). A node inside a
  # loop counts once per iteration, and one in a branch not taken or in a
  # macro never called does not count.
  #
  # * `output_nodes` counts every output node evaluated anywhere: top level,
  #   blocks, loops, includes, and also macro bodies, `{% call %}` bodies, set
  #   blocks and filter blocks, whose text may never reach the result.
  # * `none_outputs` is how many of `output_nodes` had the value `None` before
  #   `finalize` (an undefined value is not `None`).
  # * `result_nodes` counts only what was written to the result itself: output
  #   nodes outside macro bodies, call bodies, set blocks and filter blocks,
  #   plus one for each `{% call %}` and `{% filter %}` statement there. A
  #   macro call `{{ m() }}` is one node however much the macro body does.
  #
  # So `result_nodes == 0` means nothing but literal text was output, while an
  # empty `text` with `result_nodes > 0` means an empty string was output.
  # `{% do %}`, `{% debug %}` and literal text are never counted.
  struct RenderResult
    # The rendered text, as from `render_parsed`.
    getter text : String
    # The native value or the text, as from `render_parsed_value`.
    getter value : AnyValue
    getter output_nodes : Int64
    getter none_outputs : Int64
    getter result_nodes : Int64

    def initialize(@text, @value, @output_nodes, @none_outputs, @result_nodes)
    end
  end

  # Runs the block with its output counted as captured, not as result output.
  def self.capturing_output(ctx : Context, & : -> T) : T forall T
    counts = ctx.output_counts
    counts.capture_depth += 1 if counts
    begin
      yield
    ensure
      counts.capture_depth -= 1 if counts
    end
  end

  # A saved `loop` binding: the value AND the scope index it was found in,
  # so every for-loop flavor can put it back exactly where it was (issue
  # #44). Shared by the plain loop, the recursive loop and the recursive
  # `loop(...)` callable via Context#save_loop_binding /
  # Context#restore_loop_binding.
  record LoopBinding, scope_index : Int32, value : AnyValue

  class Context
    getter scopes : Array(Hash(String, AnyValue))
    getter globals : Hash(String, AnyValue)
    property autoescape : Bool
    property undefined : Undefined
    getter loader : Loader?
    getter filters : Hash(String, FilterFn)
    getter tests : Hash(String, TestFn)
    property blocks : Hash(String, Array(Nodes::BlockNode))
    property hide_locals : Bool
    property hide_from : Int32
    property hide_loop_var : Bool
    property hide_super : Bool
    property loop_is_local : Bool
    # Opaque caller-supplied context handed to registered filters, tests,
    # and functions, for hosts that need controller-side state (variable
    # scope, role paths, plugin runners) that the engine cannot know about.
    property host_context : HostContext?
    # Lazy variable source consulted after every scope and before globals.
    property resolver : VariableResolver?
    # Pre-boxed shared undefined for this context.
    getter undefined_any : AnyValue
    # Shared with the owning Engine (see Engine#rwlock): @globals/@filters/
    # @tests below are the *same* Hash instances the engine mutates via
    # register_*, so reads here must take the same lock the engine's writes
    # take, not a private one.
    getter rwlock : Sync::RWLock
    property call_depth : CallDepth
    # The engine's bound method settings, stamped on methods read in templates.
    property bound_method_text : Proc(BoundMethod, String)?
    property bound_method_json : Proc(BoundMethod, JSON::Any)?

    def adopt(value : AnyValue) : AnyValue
      if method = value.raw.as?(BoundMethod)
        method.text_hook = @bound_method_text
        method.json_hook = @bound_method_json
      end
      value
    end

    # Runs the block with only the outermost *depth* scopes visible.
    def with_scope_depth(depth : Int32, & : -> T) : T forall T
      return yield if @scopes.size <= depth
      hidden = [] of Tuple(Hash(String, AnyValue), Bool)
      while @scopes.size > depth
        hidden << {@scopes.pop, @scope_is_local.pop}
      end
      begin
        yield
      ensure
        hidden.reverse_each do |(scope, local)|
          @scopes.push(scope)
          @scope_is_local.push(local)
        end
      end
    end

    # Set only for a render that reports what it output.
    property output_counts : OutputCounts?

    def initialize(@globals : Hash(String, AnyValue) = {} of String => AnyValue,
                   @loader : Loader? = nil,
                   @autoescape = false,
                   @undefined : Undefined = Undefined.new,
                   @filters : Hash(String, FilterFn) = BUILTIN_FILTERS.dup,
                   @tests : Hash(String, TestFn) = BUILTIN_TESTS.dup,
                   rwlock : Sync::RWLock? = nil)
      @rwlock = rwlock || Sync::RWLock.new
      @call_depth = CallDepth.new
      @scopes = [{} of String => AnyValue]
      @blocks = {} of String => Array(Nodes::BlockNode)
      @scope_is_local = [false]
      @hide_locals = false
      @hide_from = 0
      @hide_loop_var = false
      @hide_super = false
      @loop_is_local = true
      @host_context = nil.as(HostContext?)
      @resolver = nil.as(VariableResolver?)
      @undefined_any = AnyValue.new(@undefined)
    end

    # The one place a child context is built (include without context,
    # import): shares the engine-side state (globals, loader, autoescape,
    # undefined, filters, tests, rwlock) and the per-render state
    # (host_context, output_counts, and the SAME call_depth object so a
    # cycle across templates trips the shared recursion guard). Scopes and
    # blocks start empty; `resolver` is deliberately NOT inherited - only
    # `{% import ... with context %}` opts into it. New Context fields
    # belonging to the render must be copied here.
    def child_context : Context
      child = Context.new(@globals, @loader, @autoescape, @undefined, @filters, @tests, @rwlock)
      child.host_context = @host_context
      child.call_depth = @call_depth
      child.output_counts = @output_counts
      child
    end

    def [](name : String) : AnyValue
      (v = self[name]?) ? v : undefined_named(name)
    end

    # The engine's shared Undefined instance carries no name; a lookup miss
    # hands out a fresh copy tagged with the variable that was missing so
    # error messages can name it the way real Jinja2 does. Each miss is a
    # distinct value (like Ansible's undefined markers), so two `missing`
    # lookups inside a container comparison do not identity-short-circuit.
    def undefined_named(name : String, hint : String? = nil) : AnyValue
      KrikriJinja.note_miss
      AnyValue.new(Undefined.build(@undefined, name: name, hint: hint))
    end

    # An undefined for an attribute or key *name* that *obj* lacks, with
    # Jinja's own message ("'dict object' has no attribute 'x'").
    def missing_attribute(obj : AnyValue, name : String) : AnyValue
      label = KrikriJinja.type_label(obj)
      result = undefined_named(name, KrikriJinja.attribute_miss_hint(obj, name))
      if undefined = result.raw.as?(Undefined)
        undefined.object_type = label
        undefined.attribute = name
      end
      result
    end

    # An undefined for an item *key* that *obj* has no element for, with
    # Jinja's own message ("list object has no element 5"). strict_always
    # makes it strict even in a lenient environment
    # (`Engine#strict_subscripts`).
    def missing_element(obj : AnyValue, key_text : String, strict_always : Bool = false) : AnyValue
      label = KrikriJinja.type_label(obj)
      prefix = obj.raw.nil? ? "None" : "#{label} object"
      base = @undefined
      value = Undefined.build(base, strict: strict_always || base.strict?,
        hint: "#{prefix} has no element #{key_text}", object_type: label, key: key_text)
      AnyValue.new(value)
    end

    # Scopes hidden from template lookups: local scopes below hide_from
    # while hide_locals is set (block and import context). The single
    # hiding rule []?, save_loop_binding and visible_vars share, so the
    # three walks cannot drift apart (issue #44).
    private def scope_hidden?(i : Int32) : Bool
      @hide_locals && i < @hide_from && @scope_is_local[i]? == true
    end

    # Yields every scope visible to a template lookup, innermost first,
    # with its scope index - the walk []? and save_loop_binding share, so
    # a saved binding returns to the same scope []? would have found it.
    private def each_visible_scope(&) : Nil
      @scopes.reverse_each.with_index do |scope, rev_i|
        i = @scopes.size - 1 - rev_i
        next if scope_hidden?(i)
        yield i, scope
      end
    end

    def []?(name : String) : AnyValue?
      return if (@hide_loop_var && name == "loop") || (@hide_super && name == "super")
      each_visible_scope do |_, scope|
        if value = scope[name]?
          return value
        end
      end
      if (resolver = @resolver) && (value = resolver.resolve(name))
        return value
      end
      @rwlock.read { @globals[name]? }
    end

    # A fully-qualified collection name (`ansible.builtin.ternary`,
    # namespace.collection.name) resolves to the filter or test registered
    # under its trailing segment, the way Ansible resolves
    # `| ansible.builtin.ternary(...)` to `ternary`. A single dot is not a
    # collection name (`x | first.to_s` stays unknown, as in jinja). Names
    # are matched downcased, the way `Engine#register_filter` and
    # `Engine#register_test` store them, so `| ansible.builtin.Ternary`
    # finds the filter registered as `ternary`.
    def filter(name : String) : FilterFn?
      @rwlock.read do
        @filters[name]? || @filters[name.downcase]? || @filters[KrikriJinja.qualified_name_tail(name)]?
      end
    end

    def test(name : String) : TestFn?
      @rwlock.read do
        @tests[name]? || @tests[name.downcase]? || @tests[KrikriJinja.qualified_name_tail(name)]?
      end
    end

    def []=(name : String, value : AnyValue)
      @scopes.last[name] = value
    end

    def delete(name : String)
      @scopes[0].delete(name)
    end

    # Saves the currently visible `loop` binding, remembering the scope it
    # was found in (mirroring `[]?`'s hiding rules). Every for-loop flavor
    # uses this so its restore cannot drop a pre-existing `loop` value (a
    # top-level `{% set loop = ... %}`, say) or duplicate one into the
    # outermost scope (issue #44). Returns nil when no binding is visible,
    # in which case restore is a no-op.
    def save_loop_binding : LoopBinding?
      return if @hide_loop_var
      each_visible_scope do |index, scope|
        if value = scope["loop"]?
          return LoopBinding.new(index, value)
        end
      end
      nil
    end

    def restore_loop_binding(binding : LoopBinding?)
      return if binding.nil?
      @scopes[binding.scope_index]["loop"] = binding.value
    end

    def push_scope(local = false)
      @scopes.push({} of String => AnyValue)
      @scope_is_local.push(local)
    end

    def pop_scope
      @scopes.pop
      @scope_is_local.pop
    end

    def register_block(name : String, node : Nodes::BlockNode)
      (@blocks[name] ||= [] of Nodes::BlockNode) << node
    end

    # What a template can name right now: the globals shadowed by the scope
    # stack (innermost wins), with the same hiding `[]?` applies so a block or
    # an import does not leak locals into the dump. Engine-internal bindings
    # (`__caller__` and the like) stay out too. Variables a VariableResolver
    # would supply cannot be enumerated, so they are absent.
    def visible_vars : Hash(String, AnyValue)
      merged = {} of String => AnyValue
      @rwlock.read { @globals.each { |name, value| merged[name] = value } }
      @scopes.each_with_index do |scope, i|
        next if scope_hidden?(i)
        scope.each { |name, value| merged[name] = value }
      end
      merged.delete("loop") if @hide_loop_var
      merged.delete("super") if @hide_super
      merged.reject! { |name, _value| name.starts_with?("__") }
      merged
    end

    def filter_names : Array(String)
      @rwlock.read { @filters.keys.sort! }
    end

    def test_names : Array(String)
      @rwlock.read { @tests.keys.sort! }
    end
  end

  # Template source providers.
  abstract class Loader
    abstract def get_source(name : String) : String?
  end

  class DictLoader < Loader
    def initialize(@templates : Hash(String, String))
    end

    def get_source(name : String) : String?
      @templates[name]?
    end
  end

  class FileSystemLoader < Loader
    @@cache_limit = 4096

    @cache : Hash(String, {Time, String})
    @cache_lock = Sync::RWLock.new

    def initialize(@root : String)
      @root_path = File.expand_path(@root)
      @cache = {} of String => {Time, String}
    end

    # Caches file contents keyed by name, invalidated by mtime, so
    # repeated includes/imports of the same template do not re-read disk.
    # The cache is guarded by an RWLock (loaders are shared across threads)
    # and capped at @@cache_limit entries.
    def get_source(name : String) : String?
      path = File.expand_path(name, @root_path)
      return unless path == @root_path || path.starts_with?(@root_path + File::SEPARATOR)
      info = File.info?(path)
      return unless info
      mtime = info.modification_time
      cached = @cache_lock.read { @cache[name]? }
      return cached[1] if cached && cached[0] == mtime
      content = File.read(path)
      @cache_lock.write do
        @cache.clear if @cache.size >= @@cache_limit
        @cache[name] = {mtime, content}
      end
      content
    end
  end
end
