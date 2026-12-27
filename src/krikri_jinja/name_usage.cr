module KrikriJinja
  # Jinja2 decides from a macro body whether the macro takes `caller`,
  # `varargs` and `kwargs`: it does when the body (nested macros and call
  # blocks included, `{% block %}` and parameter defaults not) reads the name
  # before assigning it.
  class NameUsage
    @reads : Bool? = nil

    private def initialize(@name : String)
    end

    def self.reads?(name : String, body : Array(Nodes::Node)) : Bool
      usage = new(name)
      usage.nodes(body)
      usage.@reads == true
    end

    protected def nodes(list : Array(Nodes::Node)?) : Nil
      list.try(&.each { |n| node(n) })
    end

    # The first mention of the name decides.
    private def read(name : String) : Nil
      @reads = true if @reads.nil? && name == @name
    end

    private def store(name : String) : Nil
      @reads = false if @reads.nil? && name == @name
    end

    private def store(target : TargetSpec) : Nil
      if children = target.children
        children.each { |child| store(child) }
      else
        store(target.name)
      end
    end

    private def node(n : Nodes::Node) : Nil
      return unless @reads.nil?
      case n
      when Nodes::OutputNode then expr(n.expr)
      when Nodes::DoNode     then expr(n.expr)
      when Nodes::IfNode
        n.branches.each do |(cond, body)|
          expr(cond)
          nodes(body)
        end
        nodes(n.orelse)
      when Nodes::ForNode
        expr(n.iter)
        n.targets.each { |t| store(t) }
        expr(n.test)
        nodes(n.body)
        nodes(n.orelse)
      when Nodes::SetNode        then set_node(n)
      when Nodes::MacroNode      then macro_body(n.name, n.params, n.body)
      when Nodes::CallNode       then call_node(n)
      when Nodes::WithNode       then with_node(n)
      when Nodes::TransNode      then trans_node(n)
      when Nodes::IncludeNode    then expr(n.template)
      when Nodes::ExtendsNode    then expr(n.template)
      when Nodes::ImportNode     then import_node(n)
      when Nodes::SpacelessNode  then nodes(n.body)
      when Nodes::AutoescapeNode then nodes(n.body)
      when Nodes::FilterBlockNode
        nodes(n.body)
        expr(n.filter)
      end
    end

    private def set_node(n : Nodes::SetNode) : Nil
      if body = n.body
        nodes(body)
        n.filter_args.each { |a| expr(a) }
        n.filter_kwargs.each { |(_, v)| expr(v) }
      else
        expr(n.expr)
      end
      if target = n.attr_target
        expr(target)
      else
        n.targets.each { |t| store(t) }
      end
    end

    private def macro_body(name : String?, params : Array(Tuple(String, ExprNode?)), body : Array(Nodes::Node)) : Nil
      store(name) if name
      nodes(body) unless params.any? { |(pname, _)| pname == @name }
    end

    private def call_node(n : Nodes::CallNode) : Nil
      expr(n.macro_expr)
      n.args.each { |a| expr(a) }
      n.kwargs.each { |(_, v)| expr(v) }
      nodes(n.body) unless n.call_params.includes?(@name)
    end

    private def with_node(n : Nodes::WithNode) : Nil
      n.bindings.each { |(_, value)| expr(value) }
      n.bindings.each { |(bound, _)| store(bound) }
      nodes(n.body)
    end

    private def trans_node(n : Nodes::TransNode) : Nil
      n.args.each { |(_, value)| expr(value) }
      nodes(n.body)
      nodes(n.plural)
    end

    private def import_node(n : Nodes::ImportNode) : Nil
      expr(n.template)
      n.names.each { |(_, bound)| store(bound) }
    end

    private def exprs(list : Array(ExprNode)) : Nil
      list.each { |e| expr(e) }
    end

    private def pairs(list : Array(Tuple(String, ExprNode))) : Nil
      list.each { |(_, e)| expr(e) }
    end

    protected def expr(e : ExprNode?) : Nil
      return unless e && @reads.nil?
      case e
      when Nodes::NameNode      then read(e.name)
      when Nodes::ListExprNode  then exprs(e.items)
      when Nodes::TupleExprNode then exprs(e.items)
      when Nodes::DictExprNode
        exprs(e.keys)
        exprs(e.values)
      when Nodes::BinOpNode
        expr(e.left)
        expr(e.right)
      when Nodes::UnaryOpNode then expr(e.operand)
      when Nodes::CompareNode
        expr(e.left)
        exprs(e.comparators)
      when Nodes::FilterNode
        expr(e.target)
        exprs(e.args)
        pairs(e.kwargs)
      when Nodes::TestNode
        expr(e.target)
        exprs(e.args)
        pairs(e.kwargs)
      when Nodes::GetattrNode then expr(e.obj)
      when Nodes::GetitemNode
        expr(e.obj)
        expr(e.key)
      when Nodes::SliceNode
        expr(e.obj)
        expr(e.start)
        expr(e.stop)
        expr(e.step)
      when Nodes::CallExprNode
        expr(e.func)
        exprs(e.args)
        pairs(e.kwargs)
      when Nodes::CondExprNode
        expr(e.test)
        expr(e.truthy)
        expr(e.falsy)
      when Nodes::ConcatNode then exprs(e.parts)
      end
    end
  end
end
