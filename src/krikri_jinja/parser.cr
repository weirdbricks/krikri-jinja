module KrikriJinja
  # Recursive-descent parser over the lexer's token stream.
  #
  # Written against the Jinja2 Template Designer Documentation (the public
  # spec of what templates must mean), not against any implementation.
  class Parser
    # Placeholder names shared with the evaluator: the set-block form stores a
    # ConstNode under this value, and the filter-block form binds its rendered
    # body to a context variable with this name.
    SET_BLOCK_SENTINEL    = "__set_block__"
    FILTER_BLOCK_SENTINEL = "__filter_block__"

    # Jinja's keyword constants in both capitalizations - the single place the
    # six spellings are listed. parse_autoescape deliberately carries only the
    # true/false pair.
    private TRUE_WORDS  = {"true", "True"}
    private FALSE_WORDS = {"false", "False"}
    private NONE_WORDS  = {"none", "None"}
    private CONST_WORDS = TRUE_WORDS + FALSE_WORDS + NONE_WORDS

    # The block tags the parser knows - the single place they are listed. The
    # unknown-tag check runs before `advance` so a later lexing error does not
    # win (#8); the dispatch below is exhaustive because of it.
    private KNOWN_BLOCK_TAGS = {"if", "for", "set", "block", "macro", "call", "filter", "spaceless",
                                "debug", "with", "include", "extends", "import", "from", "do",
                                "autoescape", "trans", "print"}

    @tokens : Array(Token)
    @pos = 0
    # The open block tags, with the tags each is currently looking for.
    @blocks = [] of Tuple(String, Array(String))
    @block_names = Set(String).new
    # Filter and test nodes that an enclosing `if` may still mark as soft.
    @features = [] of Nodes::Feature
    # Whether the macro body being parsed reads or has assigned `caller`.
    @caller_loaded = false
    @caller_stored = false

    def initialize(@tokens : Array(Token))
      check_lex_error
    end

    def self.parse(source : String, options : LexerOptions = LexerOptions.new) : Nodes::TemplateNode
      new(Lexer.new(source, options).tokens).parse_template
    end

    def self.parse_expression(source : String, options : LexerOptions = LexerOptions.new) : Nodes::ExprNode
      parser = new(Lexer.new(source, options).expression_tokens)
      expr = parser.parse_expression
      unless parser.current.type == TokenType::Eof
        raise KrikriJinja.syntax_error("chunk after expression", parser.current.line)
      end
      expr
    end

    def parse_template : Nodes::TemplateNode
      body, _tag, _line = parse_until(nil)
      Nodes::TemplateNode.new(body, 1)
    end

    # Parses nodes until a tag in `end_tags` is found (the tag token is
    # consumed and its name returned), or EOF when `end_tags` is nil.
    # `repeatable_name` may follow the end tag, as in `{% endblock name %}`.
    private def parse_until(end_tags : Array(String)?, opener : String = "",
                            repeatable_name : String? = nil) : Tuple(Array(Nodes::Node), String, Int32)
      @blocks << {opener, end_tags} if end_tags
      result = parse_body(end_tags, repeatable_name)
      @blocks.pop if end_tags
      result
    end

    private def parse_body(end_tags : Array(String)?, repeatable_name : String?) : Tuple(Array(Nodes::Node), String, Int32)
      body = [] of Nodes::Node
      loop do
        tok = current
        if tok.type == TokenType::Eof
          unexpected_end if end_tags
          return body, "", tok.line
        end
        if end_tags && tok.type == TokenType::BlockStart
          name_tok = peek(1)
          tag_name = name_tok.type == TokenType::Ident ? name_tok.value : ""
          if end_tags.includes?(tag_name)
            advance # block start
            advance # tag name
            # `{% else: %}` - real Jinja2 skips the colon where a body follows
            accept_python_compat_colon if tag_name == "else"
            accept_ident(repeatable_name) if repeatable_name
            expect_block_end unless tag_name == "elif"
            return body, tag_name, tok.line
          end
        end
        body << parse_body_step
      end
    end

    # The node the next text, output or block tag makes.
    private def parse_body_step : Nodes::Node
      tok = current
      case tok.type
      when TokenType::Eof
        unexpected_end
      when TokenType::Text
        advance
        Nodes::TextNode.new(tok.value, tok.line)
      when TokenType::VarStart
        advance
        expect_expression
        expr = parse_tuple
        expect_var_end
        Nodes::OutputNode.new(expr, tok.line)
      when TokenType::BlockStart
        parse_block_tag
      else
        fail_unexpected(tok)
      end
    end

    private def fail(message : String, line : Int32) : NoReturn
      raise KrikriJinja.syntax_error(message, line)
    end

    # The "unexpected token" failure in the shape every site writes by hand.
    private def fail_unexpected(tok : Token) : NoReturn
      fail("unexpected '#{describe(tok)}'", tok.line)
    end

    private def quoted_tags(tags : Array(String)) : String
      tags.join(" or ") { |tag| "'#{tag}'" }
    end

    private def unexpected_end : NoReturn
      opener, expected = @blocks.last
      fail("Unexpected end of template. Jinja was looking for the following tags: #{quoted_tags(expected)}. " \
           "The innermost block that needs to be closed is '#{opener}'.", current.line)
    end

    private def unknown_tag(tag : String, line : Int32) : NoReturn
      message = "Encountered unknown tag '#{tag}'."
      if innermost = @blocks.last?
        opener, expected = innermost
        message += if @blocks.any? { |(_, tags)| tags.includes?(tag) }
                     " You probably made a nesting mistake. Jinja is expecting this tag, " \
                     "but currently looking for #{quoted_tags(expected)}."
                   else
                     " Jinja was looking for the following tags: #{quoted_tags(expected)}."
                   end
        message += " The innermost block that needs to be closed is '#{opener}'."
      end
      fail(message, line)
    end

    # How Jinja2 names a token in its messages.
    private def describe(tok : Token) : String
      case tok.type
      in .text?                 then "template data / text"
      in .var_start?            then "begin of print statement"
      in .var_end?              then "end of print statement"
      in .block_start?          then "begin of statement block"
      in .block_end?            then "end of statement block"
      in .int?                  then "integer"
      in .float?                then "float"
      in .string?               then "string"
      in .eof?                  then "end of template"
      in .ident?, .op?, .error? then tok.value
      end
    end

    private def expected_token(wanted : String) : NoReturn
      tok = current
      if tok.type == TokenType::Eof
        fail("unexpected end of template, expected '#{wanted}'.", tok.line)
      end
      fail("expected token '#{wanted}', got '#{describe(tok)}'", tok.line)
    end

    # Where Jinja2 reads a tuple, finding nothing has its own message.
    private def expect_expression
      tok = current
      return unless tok.type.var_end? || tok.type.block_end?
      fail("Expected an expression, got '#{describe(tok)}'", tok.line)
    end

    # The next token as a name.
    private def expect_name : String
      tok = current
      expected_token("name") unless tok.type == TokenType::Ident
      advance
      tok.value
    end

    # A comma, unless `closer` follows.
    private def expect_separator(closer : String) : Bool
      return true if accept_op(",")
      expected_token(",") unless current.type == TokenType::Op && current.value == closer
      false
    end

    private def parse_block_tag : Nodes::Node
      advance # consume block start
      tag_tok = current
      unless tag_tok.type == TokenType::Ident
        fail("tag name expected", tag_tok.line)
      end
      tag = tag_tok.value
      line = tag_tok.line
      # checked before reading on, so a later lexing error does not win
      unless tag.in?(KNOWN_BLOCK_TAGS)
        unknown_tag(tag, line)
      end
      advance

      case tag
      when "if"             then parse_if(line)
      when "for"            then parse_for(line)
      when "set"            then parse_set(line)
      when "block"          then parse_block(line)
      when "macro"          then parse_macro(line)
      when "call"           then parse_call(line)
      when "filter"         then parse_filter_block(line)
      when "spaceless"      then parse_spaceless(line)
      when "debug"          then parse_debug(line)
      when "with"           then parse_with(line)
      when "include"        then parse_include(line)
      when "extends"        then parse_extends(line)
      when "import", "from" then parse_import(tag, line)
      when "do"             then parse_do(line)
      when "print"          then parse_print(line)
      when "autoescape"     then parse_autoescape(line)
      when "trans"          then parse_trans(line)
      else
        unknown_tag(tag, line)
      end
    end

    # One if/elif branch: the condition, the body up to the branch's closing
    # tag, and that tag's name.
    private def parse_if_branch : Tuple(ExprNode, Array(Node), String)
      expect_expression
      cond = parse_tuple(cond: false)
      accept_python_compat_colon
      expect_block_end
      body, tag, _ = parse_until(["elif", "else", "endif"], "if")
      {cond, body, tag}
    end

    private def parse_if(line : Int32) : Nodes::IfNode
      branches = [] of Tuple(ExprNode, Array(Node))
      mark = @features.size
      cond, body, tag = parse_if_branch
      branches << {cond, body}
      while tag == "elif"
        cond, body, tag = parse_if_branch
        branches << {cond, body}
      end
      orelse = nil
      if tag == "else"
        orelse, _tag, _ = parse_until(["endif"], "if")
      end
      mark_soft(mark)
      Nodes::IfNode.new(branches, orelse, line)
    end

    private def parse_for(line : Int32) : Nodes::ForNode
      mark = @features.size
      targets = parse_target_list
      fail("Can't assign to special loop variable in for-loop target", line) if targets.any?(&.contains_leaf?("loop"))
      expect_ident("in")
      expect_expression
      iter = parse_tuple(cond: false, stop: "recursive")
      test = nil
      if accept_ident("if")
        test = parse_expression
      end
      recursive = !!accept_ident("recursive")
      accept_python_compat_colon
      expect_block_end
      body, tag, _ = parse_until(["endfor", "else"], "for")
      orelse = nil
      if tag == "else"
        orelse, _tag, _ = parse_until(["endfor"], "for")
      end
      keep_hard(mark)
      Nodes::ForNode.new(targets, iter, body, orelse, test, recursive, line)
    end

    private def parse_set(line : Int32) : Nodes::SetNode
      # Try `set ns.attr = expr` vs `set a, b = expr` vs `set a = expr`
      mark = @features.size
      return parse_set_value([parse_target_spec], line) if current.type == TokenType::Op && current.value == "("
      first_name = parse_target_name
      if accept_op(".")
        target = Nodes::GetattrNode.new(Nodes::NameNode.new(first_name, line), expect_name, line)
        expected_token("end of statement block") unless accept_op("=")
        expect_expression
        value = parse_tuple
        expect_block_end
        Nodes::SetNode.new([first_name], value, target, line)
      elsif accept_op("|")
        filter_name = expect_name
        fargs = [] of ExprNode
        fkwargs = [] of Tuple(String, ExprNode)
        if accept_op("(")
          # The same argument grammar a bare call and a `|` filter use, so a
          # starred argument unpacks here too.
          fargs, fkwargs = parse_call_args_until_close
        end
        expect_block_end
        node = parse_set_block(first_name, line, mark)
        node.filter_name = filter_name
        node.filter_args = fargs
        node.filter_kwargs = fkwargs
        node
      elsif accept_block_end
        # block form: {% set x %}...{% endset %}
        parse_set_block(first_name, line, mark)
      else
        parse_set_value([TargetSpec.new(first_name)], line)
      end
    end

    # The `{% set x %}...{% endset %}` block form: the body, then the
    # sentinel SetNode. The `| filter` form adds its filter name and arguments
    # on top of this node.
    private def parse_set_block(first_name : String, line : Int32, mark : Int32) : Nodes::SetNode
      body, _tag, _ = parse_until(["endset"], "set")
      keep_hard(mark)
      value = Nodes::ConstNode.new(SET_BLOCK_SENTINEL, line)
      node = Nodes::SetNode.new([first_name], value, nil, line)
      node.body = body
      node
    end

    # The `, b = value` that follows the first target of a `set`.
    private def parse_set_value(targets : Array(TargetSpec), line : Int32) : Nodes::SetNode
      while accept_op(",")
        targets << parse_target_spec
      end
      spec = targets.size == 1 ? targets.first : TargetSpec.new("", targets)
      expected_token("end of statement block") unless accept_op("=")
      expect_expression
      value = parse_tuple
      expect_block_end
      node = Nodes::SetNode.new(spec.leaf_names, value, nil, line)
      node.target_spec = spec if spec.children
      node
    end

    private def parse_block(line : Int32) : Nodes::BlockNode
      mark = @features.size
      block_name = expect_name
      if current.type == TokenType::Op && current.value == "-"
        fail("Block names in Jinja have to be valid Python identifiers and may not contain hyphens, " \
             "use an underscore instead.", line)
      end
      fail("block '#{block_name}' defined twice", line) unless @block_names.add?(block_name)
      # `scoped` / `required` modifiers are accepted; scoping semantics
      # are not observable without includes-over-blocks and are ignored.
      accept_ident("scoped")
      required = !!accept_ident("required")
      accept_python_compat_colon
      expect_block_end
      body, _tag, _ = parse_until(["endblock"], "block", repeatable_name: block_name)
      keep_hard(mark)
      if required && body.any? { |n| !(n.is_a?(Nodes::TextNode) && n.text.strip.empty?) }
        fail("Required blocks can only contain comments or whitespace", line)
      end
      Nodes::BlockNode.new(block_name, body, line)
    end

    private def parse_macro(line : Int32) : Nodes::MacroNode
      mark = @features.size
      macro_name = expect_name
      params = parse_param_list
      accept_python_compat_colon
      expect_block_end
      outer_loaded, outer_stored = @caller_loaded, @caller_stored
      @caller_loaded = @caller_stored = false
      body, _tag, _ = parse_until(["endmacro"], "macro")
      keep_hard(mark)
      if @caller_loaded && params.any? { |(name, default)| name == "caller" && default.nil? }
        fail("When defining macros or call blocks the special \"caller\" argument " \
             "must be omitted or be given a default.", line)
      end
      @caller_loaded = outer_loaded || @caller_loaded
      @caller_stored = outer_stored
      Nodes::MacroNode.new(macro_name, params, body, line)
    end

    private def parse_param_list : Array(Tuple(String, ExprNode?))
      expect_op("(")
      params = [] of Tuple(String, ExprNode?)
      parse_comma_list(")") do
        tok = current
        pname = expect_name
        default = nil
        if accept_op("=")
          default = parse_expression
        elsif params.any? { |(_, value)| value }
          fail("non-default argument follows default argument", tok.line)
        end
        params << {pname, default}
      end
      params
    end

    private def parse_call(line : Int32) : Nodes::CallNode
      call_params = nil.as(Array(Tuple(String, ExprNode?))?)
      if current.type == TokenType::Op && current.value == "("
        # {% call(x, y=1) macro() %} - caller body parameter names/defaults
        call_params = parse_param_list
      end
      mark = @features.size
      parsed = parse_expression
      fail("expected call", line) unless parsed.is_a?(Nodes::CallExprNode) || current.value == "("
      args, kwargs = if parsed.is_a?(Nodes::CallExprNode)
                       macro_expr = parsed.func
                       call_args = parsed.args
                       call_kwargs = parsed.kwargs
                       if call_kwargs.any? { |(key, _)| key == "caller" }
                         fail("keyword argument repeated: caller", line)
                       end
                       {call_args, call_kwargs}
                     else
                       macro_expr = parsed
                       parse_arg_list
                     end
      body = nil
      accept_python_compat_colon
      if accept_block_end
        inner, _tag, _ = parse_until(["endcall"], "call")
        keep_hard(mark)
        body = inner
      else
        expect_block_end
      end
      Nodes::CallNode.new(macro_expr, args, kwargs, body, call_params, line)
    end

    private def parse_filter_block(line : Int32) : Nodes::FilterBlockNode
      mark = @features.size
      filter = parse_filter_expr
      while accept_op("|")
        filter = parse_filter_expr(filter)
      end
      accept_python_compat_colon
      expect_block_end
      body, _tag, _ = parse_until(["endfilter"], "filter")
      keep_hard(mark)
      Nodes::FilterBlockNode.new(filter, body, line)
    end

    private def parse_spaceless(line : Int32) : Nodes::SpacelessNode
      expect_block_end
      body, _tag, _ = parse_until(["endspaceless"], "spaceless")
      Nodes::SpacelessNode.new(body, line)
    end

    private def parse_debug(line : Int32) : Nodes::DebugNode
      expect_block_end
      Nodes::DebugNode.new(line)
    end

    private def parse_with(line : Int32) : Nodes::WithNode
      bindings = [] of Tuple(String, ExprNode)
      mark = @features.size
      loop do
        tok = current
        unless tok.type == TokenType::Ident
          break
        end
        name = tok.value
        advance
        expect_op("=")
        bindings << {name, parse_expression}
        break if current.type == TokenType::BlockEnd
        expected_token(",") unless accept_op(",")
      end
      expect_block_end
      body, _tag, _ = parse_until(["endwith"], "with")
      keep_hard(mark)
      Nodes::WithNode.new(bindings, body, line)
    end

    private def parse_include(line : Int32) : Nodes::IncludeNode
      template = parse_expression
      ignore = false
      with_ctx = true
      loop do
        if accept_ident_pair("ignore", "missing")
          ignore = true
        elsif accept_ident_pair("with", "context")
          with_ctx = true
        elsif accept_ident_pair("without", "context")
          with_ctx = false
        else
          break
        end
      end
      expect_block_end
      Nodes::IncludeNode.new(template, ignore, with_ctx, line)
    end

    private def parse_extends(line : Int32) : Nodes::ExtendsNode
      template = parse_expression
      expect_block_end
      Nodes::ExtendsNode.new(template, line)
    end

    private def parse_import(tag : String, line : Int32) : Nodes::ImportNode
      template = parse_expression
      names = [] of Tuple(String, String)
      with_context = false
      if tag == "from"
        expect_ident("import")
        loop do
          tok = current
          name = expect_name
          fail("names starting with an underline can not be imported", tok.line) if name.starts_with?('_')
          alias_name = name
          if accept_ident("as")
            alias_name = expect_name
          end
          names << {name, alias_name}
          break unless accept_op(",")
        end
      else
        expect_ident("as")
        alias_name = expect_name
        names << {alias_name, alias_name}
      end
      if accept_ident_pair("with", "context")
        with_context = true
      else
        accept_ident_pair("without", "context")
      end
      expect_block_end
      Nodes::ImportNode.new(template, names, with_context, tag == "from", line)
    end

    private def parse_do(line : Int32) : Nodes::DoNode
      expect_expression
      expr = parse_tuple
      expect_block_end
      Nodes::DoNode.new(expr, line)
    end

    private def parse_print(line : Int32) : Nodes::PrintNode
      exprs = [] of ExprNode
      unless current.type == TokenType::BlockEnd
        loop do
          expect_expression
          exprs << parse_expression
          break unless accept_op(",")
          if current.type == TokenType::BlockEnd
            fail_unexpected(current)
          end
        end
      end
      expect_block_end
      Nodes::PrintNode.new(exprs, line)
    end

    private def parse_autoescape(line : Int32) : Nodes::AutoescapeNode
      enabled = true
      tok = current
      fail_unexpected(tok) if tok.type == TokenType::BlockEnd
      if tok.type == TokenType::Ident
        if tok.value.in?(TRUE_WORDS)
          enabled = true
          advance
        elsif tok.value.in?(FALSE_WORDS)
          enabled = false
          advance
        end
      end
      accept_python_compat_colon
      expect_block_end
      mark = @features.size
      body, _tag, _ = parse_until(["endautoescape"], "autoescape")
      keep_hard(mark)
      Nodes::AutoescapeNode.new(enabled, body, line)
    end

    # `{% trans %}` from the documented i18n extension: an optional pgettext
    # context string, the `trimmed`/`notrimmed` whitespace modifiers, then
    # the substitution map of `name=expr` bindings, where a bare `name`
    # binds the variable of that name from the surrounding context.
    private def parse_trans(line : Int32) : Nodes::TransNode
      context = nil.as(ExprNode?)
      if current.type == TokenType::String
        context = Nodes::ConstNode.new(current.value, current.line)
        advance
      end
      # `trimmed`/`notrimmed` is the whitespace modifier only when it is not
      # being bound; `trimmed=x` is an ordinary substitution. At most one
      # marker is read: a second one is a bare binding, as Jinja2 reads it.
      trimmed = nil.as(Bool?)
      if current.type == TokenType::Ident &&
         (current.value == "trimmed" || current.value == "notrimmed") &&
         !(peek(1).type == TokenType::Op && peek(1).value == "=")
        trimmed = current.value == "trimmed"
        advance
      end
      args = [] of Tuple(String, ExprNode)
      seen = Set(String).new
      unless current.type == TokenType::BlockEnd
        loop do
          name_tok = current
          expect_name
          expr = accept_op("=") ? parse_expression : Nodes::NameNode.new(name_tok.value, name_tok.line)
          if seen.includes?(name_tok.value)
            fail("translatable variable '#{name_tok.value}' defined twice.", name_tok.line)
          end
          seen << name_tok.value
          args << {name_tok.value, expr}
          break unless accept_op(",")
        end
      end
      expect_block_end

      body, terminator = parse_trans_body
      plural = nil.as(Array(Nodes::Node)?)
      plural_count = nil.as(String?)
      if terminator == "pluralize"
        if current.type == TokenType::Ident
          plural_count = current.value
          advance
        end
        expect_block_end
        plural, terminator = parse_trans_body
        if terminator == "pluralize"
          fail("a translatable section can have only one pluralize section", line)
        end
      end
      expect_block_end

      # The plural selector defaults to the block's first variable: the tag's
      # own bindings first, then the names the singular body substitutes. The
      # set tracks membership while the array keeps document order.
      vars = [] of String
      known = Set(String).new
      args.each { |(name, _expr)| vars << name; known << name }
      body.each do |node|
        next unless node.is_a?(Nodes::OutputNode)
        name = node.expr.as(Nodes::NameNode).name
        next if known.includes?(name)
        known << name
        vars << name
      end
      plural_count = plural_count.try do |name|
        unless known.includes?(name)
          fail("unknown variable '#{name}' for pluralization", line)
        end
        name
      end
      if plural && vars.empty?
        fail("pluralize without variables", line)
      end

      Nodes::TransNode.new(context, args, body, plural, plural_count, vars.first?, trimmed, line)
    end

    # A `trans` body holds only text and `{{ name }}` substitutions; it ends
    # at `pluralize` or `endtrans`, whose tag name is consumed here.
    private def parse_trans_body : Tuple(Array(Nodes::Node), String)
      body = [] of Nodes::Node
      parts = [] of String
      text_line = 0
      flush_text = -> {
        unless parts.empty?
          body << Nodes::TextNode.new(parts.join, text_line)
          parts.clear
        end
      }
      loop do
        tok = current
        case tok.type
        when TokenType::Eof
          fail("unclosed translation block", tok.line)
        when TokenType::Text
          # Comments and raw blocks split the literal into adjacent text
          # tokens; keep one run of text so trimming sees the whole message.
          text_line = tok.line if parts.empty?
          parts << tok.value
          advance
        when TokenType::VarStart
          flush_text.call
          var_line = tok.line
          advance
          name_tok = current
          expr = Nodes::NameNode.new(expect_name, name_tok.line)
          expect_var_end
          body << Nodes::OutputNode.new(expr, var_line)
        when TokenType::BlockStart
          name_tok = peek(1)
          name = name_tok.type == TokenType::Ident ? name_tok.value : ""
          if name == "pluralize" || name == "endtrans"
            advance
            advance
            flush_text.call
            return body, name
          end
          fail("control structures in translatable sections are not allowed; saw `#{name}`", tok.line)
        else
          fail_unexpected(tok)
        end
      end
    end

    # --- targets --------------------------------------------------------------

    private def parse_target_list : Array(TargetSpec)
      targets = [parse_target_spec]
      while accept_op(",")
        targets << parse_target_spec
      end
      targets
    end

    private def parse_target_spec : TargetSpec
      if current.type == TokenType::Op && current.value == "("
        advance
        children = [] of TargetSpec
        until accept_op(")")
          children << parse_target_spec
          next if accept_op(",")
          expect_op(")")
          # `(a)` is only a parenthesized name
          return children.first if children.size == 1
          break
        end
        return TargetSpec.new("", children)
      end
      TargetSpec.new(parse_target_name)
    end

    private def parse_target_name : String
      expect_expression
      tok = current
      case tok.type
      when .int?, .float?, .string?
        fail("can't assign to 'const'", tok.line)
      when .ident?
        fail("can't assign to 'const'", tok.line) if tok.value.in?(CONST_WORDS)
      else
        fail("can't assign to 'list'", tok.line) if tok.value == "["
        fail_unexpected(tok)
      end
      advance
      @caller_stored = true if tok.value == "caller"
      tok.value
    end

    private def expect_ident(name : String)
      tok = current
      unless tok.type == TokenType::Ident && tok.value == name
        expected_token(name)
      end
      advance
    end

    private def accept_ident_pair(first : String, second : String) : Bool
      tok = current
      follow = peek(1)
      return false unless tok.type == TokenType::Ident && tok.value == first &&
                          follow.type == TokenType::Ident && follow.value == second
      advance
      advance
      true
    end

    private def accept_ident(name : String) : Bool
      tok = current
      if tok.type == TokenType::Ident && tok.value == name
        advance
        true
      else
        false
      end
    end

    # --- expressions ------------------------------------------------------------
    # Precedence (low to high), per the designer docs:
    #   cond (a if b else c)
    #   or
    #   and
    #   not
    #   comparisons (==, !=, <, >, <=, >=, in, not in, is, is not)
    #   + -
    #   ~ (concat)
    #   * / // %
    #   unary + - not is not applicable here
    #   **
    #   postfix: filters, calls, attributes, items

    def parse_expression : Nodes::ExprNode
      parse_cond
    end

    # An expression, or the tuple `a, b` wherever Jinja2 takes one without
    # parentheses. Without `cond` the items cannot be `a if b else c`, so
    # that a following `if` stays with the tag. `stop` is a tag's own keyword
    # that also ends a trailing comma.
    private def parse_tuple(cond = true, stop : String? = nil) : Nodes::ExprNode
      first = cond ? parse_expression : parse_or
      return first unless current.type == TokenType::Op && current.value == ","
      items = [first]
      while accept_op(",")
        break if at_tuple_end?(stop)
        items << (cond ? parse_expression : parse_or)
      end
      Nodes::TupleExprNode.new(items, first.line)
    end

    private def at_tuple_end?(stop : String?) : Bool
      tok = current
      tok.type.var_end? || tok.type.block_end? || (tok.type.op? && tok.value == ")") ||
        (tok.type.ident? && tok.value == stop)
    end

    private def parse_cond : Nodes::ExprNode
      mark = @features.size
      expr = parse_or
      if accept_ident("if")
        test = parse_or
        falsy = nil
        if accept_ident("else")
          falsy = parse_expression
        end
        mark_soft(mark)
        return Nodes::CondExprNode.new(test, expr, falsy, expr.line)
      end
      expr
    end

    private def parse_or : Nodes::ExprNode
      expr = parse_and
      while accept_ident("or")
        expr = Nodes::BinOpNode.new("or", expr, parse_and, expr.line)
      end
      expr
    end

    private def parse_and : Nodes::ExprNode
      expr = parse_not
      while accept_ident("and")
        expr = Nodes::BinOpNode.new("and", expr, parse_not, expr.line)
      end
      expr
    end

    private def parse_not : Nodes::ExprNode
      line = current.line
      if accept_ident("not")
        # `not` binds looser than comparisons: `not a in b` == not (a in b)
        return Nodes::UnaryOpNode.new("not", parse_not, line)
      end
      parse_compare
    end

    private def parse_compare : Nodes::ExprNode
      left = parse_add
      ops = nil.as(Array(String)?)
      comparators = nil.as(Array(ExprNode)?)
      loop do
        tok = current
        if tok.type == TokenType::Op && {"==", "!=", "<", ">", "<=", ">="}.includes?(tok.value)
          op = tok.value
          advance
        elsif tok.type == TokenType::Ident && tok.value == "in"
          op = "in"
          advance
        elsif tok.type == TokenType::Ident && tok.value == "not" &&
              peek(1).type == TokenType::Ident && peek(1).value == "in"
          op = "not in"
          advance
          advance
        else
          break
        end
        # The arrays are only needed once a comparator exists; a bare
        # expression stays allocation-free.
        if (existing = ops) && (rest = comparators)
          rest << parse_add
          existing << op
        else
          ops = [op]
          comparators = [parse_add]
        end
      end
      if (o = ops) && (c = comparators)
        Nodes::CompareNode.new(left, o, c, left.line)
      else
        left
      end
    end

    # A test's or filter's name: its dotted segments join into one name, as
    # Jinja2 does, so `x | first.to_s` is the single name "first.to_s" (#66/#67).
    private def expect_dotted_name : String
      segments = [expect_name]
      while accept_op(".")
        segments << expect_name
      end
      segments.join(".")
    end

    # `x is test [args]` / `x is not test`
    private def parse_test(left : ExprNode) : ExprNode
      negated = !!accept_ident("not")
      name = expect_dotted_name
      if current.type == TokenType::Ident && current.value == "is"
        fail("You cannot chain multiple tests with is", current.line)
      end
      # a single trailing argument without parens is allowed: `is divisibleby 3`;
      # it binds as a primary/postfix chain, so `1 is eq 1 + 1` is (1 is eq 1) + 1
      bare = nil.as(ExprNode?)
      if !at_block_or_var_end && !at_filter_or_paren_end && test_arg_start?
        bare = parse_unary_postfix(false, allow_filter: false, allow_test: false)
      end
      args, kwargs = parse_suffix_args(bare)
      node = Nodes::TestNode.new(name, args, kwargs, left, negated, left.line)
      @features << node
      node
    end

    private def test_arg_start? : Bool
      tok = current
      case tok.type
      when TokenType::Int, TokenType::Float, TokenType::String
        true
      when TokenType::Ident
        !{"else", "or", "and"}.includes?(tok.value)
      when TokenType::Op
        {"[", "{"}.includes?(tok.value)
      else
        false
      end
    end

    private def at_filter_or_paren_end : Bool
      tok = current
      tok.type == TokenType::Op && {"|", ")", ",", "]"}.includes?(tok.value)
    end

    private def at_block_or_var_end : Bool
      t = current.type
      t == TokenType::BlockEnd || t == TokenType::VarEnd || t == TokenType::Eof
    end

    private def parse_concat : Nodes::ExprNode
      first = parse_mul
      if current.type == TokenType::Op && current.value == "~"
        parts = [first]
        while accept_op("~")
          parts << parse_mul
        end
        return Nodes::ConcatNode.new(parts, first.line)
      end
      first
    end

    private def parse_add : Nodes::ExprNode
      expr = parse_concat
      loop do
        tok = current
        if tok.type == TokenType::Op && (tok.value == "+" || tok.value == "-")
          advance
          expr = Nodes::BinOpNode.new(tok.value, expr, parse_concat, tok.line)
        else
          break
        end
      end
      expr
    end

    private def parse_mul : Nodes::ExprNode
      expr = parse_pow
      loop do
        tok = current
        if tok.type == TokenType::Op && {"*", "/", "//", "%"}.includes?(tok.value)
          advance
          expr = Nodes::BinOpNode.new(tok.value, expr, parse_pow, tok.line)
        else
          break
        end
      end
      expr
    end

    private def parse_pow : Nodes::ExprNode
      expr = parse_unary_postfix(true)
      if expr.is_a?(Nodes::UnaryOpNode) && {"-", "+"}.includes?(expr.op) &&
         numeric_const?(expr.operand) && current.type == TokenType::Op && current.value == "**"
        # jinja folds -<literal> ** <constant> into a signed constant, then
        # left-folds the rest of the chain onto it: -2 ** 2 ** 3 is
        # ((-2)**2)**3; with a non-constant exponent the unary applies to the
        # first pow only (-2 ** p == -(2 ** p)) and later ** fold onto that
        # result (-2 ** p ** q == (-(2**p))**q)
        base = expr.not_nil!
        advance
        exp = parse_unary_postfix(true)
        if expr_constant?(exp)
          expr = Nodes::BinOpNode.new("**", base, exp, base.line)
        else
          inner = base.operand
          pow = Nodes::BinOpNode.new("**", inner, exp, base.line)
          expr = base.op == "-" ? Nodes::UnaryOpNode.new("-", pow, base.line).as(ExprNode) : pow.as(ExprNode)
        end
      end
      while current.type == TokenType::Op && current.value == "**"
        advance
        expr = Nodes::BinOpNode.new("**", expr, parse_unary_postfix(true), expr.line)
      end
      expr
    end

    private def numeric_const?(node : Nodes::ExprNode) : Bool
      node.is_a?(Nodes::ConstNode) && (v = node.value; v.is_a?(Int64) || v.is_a?(BigIntValue) || v.is_a?(Float64))
    end

    private def expr_constant?(node : Nodes::ExprNode) : Bool
      case node
      when Nodes::ConstNode     then true
      when Nodes::UnaryOpNode   then expr_constant?(node.operand)
      when Nodes::BinOpNode     then expr_constant?(node.left) && expr_constant?(node.right)
      when Nodes::ListExprNode  then node.items.all? { |i| expr_constant?(i) }
      when Nodes::TupleExprNode then node.items.all? { |i| expr_constant?(i) }
      when Nodes::DictExprNode
        node.keys.all? { |k| expr_constant?(k) } && node.values.all? { |v| expr_constant?(v) }
      when Nodes::FilterNode
        expr_constant?(node.target) &&
          node.args.all? { |a| expr_constant?(a) } &&
          node.kwargs.all? { |(_, v)| expr_constant?(v) }
      when Nodes::GetitemNode
        expr_constant?(node.obj) && expr_constant?(node.key)
      else false
      end
    end

    private def parse_unary_postfix(allow_unary : Bool, allow_filter : Bool = true,
                                    allow_test : Bool = true, keep_plus : Bool = true) : Nodes::ExprNode
      tok = current
      if allow_unary && tok.type == TokenType::Op && {"-", "+"}.includes?(tok.value)
        advance
        operand = parse_unary_postfix(true, allow_filter: false, allow_test: false, keep_plus: false)
        return operand if tok.value == "+" && !keep_plus
        expr = Nodes::UnaryOpNode.new(tok.value, operand, tok.line).as(ExprNode)
        # python: unary binds tighter than `is` tests and filters apply to
        # the negated value (-4.7|abs == abs(-4.7))
        return parse_postfix_from(expr, expr.line, allow_filter: allow_filter, allow_test: allow_test)
      end
      expr = parse_primary
      parse_postfix_from(expr, expr.line, allow_filter: allow_filter, allow_test: allow_test)
    end

    private def parse_postfix_from(expr : ExprNode, line : Int32, allow_filter = true, allow_test = true) : ExprNode
      # Jinja2 parses filters and `is` tests in a layer above postfix
      # attribute/subscript access. Once a bare expression has been filtered
      # or tested, a following `[...]` or `.attr` ends the expression (and so
      # is a syntax error), while a trailing call `(...)` and further
      # filters/tests are still accepted. Parenthesizing the filtered value
      # `(a | f)['b']` starts a fresh primary, so its postfix access is valid
      # again.
      filtered = false
      loop do
        tok = current
        if tok.type == TokenType::Op && tok.value == "." && !filtered
          advance
          attr = current
          case attr.type
          when TokenType::Ident
            advance
            expr = Nodes::GetattrNode.new(expr, attr.value, line)
          when TokenType::Int
            # `a.0` is a subscript, not an attribute lookup - it is
            # exactly `a[0]`, so a dict keyed by the *string* "0" does
            # not match. Matches Jinja2.
            advance
            expr = Nodes::GetitemNode.new(expr,
              Nodes::ConstNode.new(int_literal_value(attr), attr.line), line)
          else
            fail("expected name or number", attr.line)
          end
        elsif tok.type == TokenType::Op && tok.value == "[" && !filtered
          advance
          if accept_op("]")
            # Jinja2 reads `a[]` as subscripting with an empty tuple
            expr = Nodes::GetitemNode.new(expr, Nodes::TupleExprNode.new([] of ExprNode, line), line)
            next
          end
          start, stop, step, is_slice = parse_slice_parts
          if is_slice
            expr = Nodes::SliceNode.new(expr, start, stop, step, line)
          else
            expr = Nodes::GetitemNode.new(expr, start.not_nil!, line)
          end
        elsif tok.type == TokenType::Op && tok.value == "("
          args, kwargs = parse_arg_list
          expr = Nodes::CallExprNode.new(expr, args, kwargs, line)
        elsif tok.type == TokenType::Ident && tok.value == "is" && allow_test
          advance
          expr = parse_test(expr)
          filtered = true
        elsif tok.type == TokenType::Op && tok.value == "|" && allow_filter
          advance
          expr = parse_filter(expr, line)
          filtered = true
        else
          break
        end
      end
      expr
    end

    private def filter_node(name : String, args : Array(ExprNode), kwargs : Array(Tuple(String, ExprNode)),
                            target : ExprNode, line : Int32) : Nodes::FilterNode
      node = Nodes::FilterNode.new(name, args, kwargs, target, line)
      @features << node
      node
    end

    # Jinja2 rejects an unknown filter or test when compiling, except inside
    # an `if` or conditional expression, where only reaching it fails. Nodes
    # since `mark` are in such a place...
    private def mark_soft(mark : Int32) : Nil
      @features.each(within: mark.., &.soft=(true))
    end

    # ...and these are in a body that no outer `if` softens.
    private def keep_hard(mark : Int32) : Nil
      @features.truncate(0, mark)
    end

    private def parse_slice_parts : Tuple(ExprNode?, ExprNode?, ExprNode?, Bool)
      start : ExprNode? = nil
      stop : ExprNode? = nil
      step : ExprNode? = nil
      is_slice = false

      unless current.type == TokenType::Op && current.value == ":"
        start = parse_expression
      end
      if accept_op(":")
        is_slice = true
        unless current.type == TokenType::Op && {"]", ":"}.includes?(current.value)
          stop = parse_expression
        end
        if accept_op(":")
          unless current.type == TokenType::Op && current.value == "]"
            step = parse_expression
          end
        end
      end
      # `a[b, c]` subscripts with a tuple
      if !is_slice && start && current.type == TokenType::Op && current.value == ","
        items = [start]
        while accept_op(",")
          break if current.type == TokenType::Op && current.value == "]"
          items << parse_expression
        end
        start = Nodes::TupleExprNode.new(items, start.line)
      end
      expected_token(",") unless accept_op("]")
      {start, stop, step, is_slice}
    end

    private def parse_arg_list : Tuple(Array(ExprNode), Array(Tuple(String, ExprNode)))
      expect_op("(")
      parse_call_args_until_close
    end

    private def parse_call_args_until_close : Tuple(Array(ExprNode), Array(Tuple(String, ExprNode)))
      args = [] of ExprNode
      kwargs = [] of Tuple(String, ExprNode)
      parse_comma_list(")") { parse_call_arg(args, kwargs) }
      {args, kwargs}
    end

    # The `(args, kwargs)` of a call-like suffix (`| filter`, `is test`): the
    # parens are optional, and a bare argument parsed before them - a test's
    # `is divisibleby 3` - goes first.
    private def parse_suffix_args(bare : ExprNode? = nil) : Tuple(Array(ExprNode), Array(Tuple(String, ExprNode)))
      kwargs = [] of Tuple(String, ExprNode)
      unless accept_op("(")
        args = [] of ExprNode
        args << bare.not_nil! if bare
        return {args, kwargs}
      end
      args, kwargs = parse_call_args_until_close
      args.unshift(bare) if bare
      {args, kwargs}
    end

    # One item of a call or test argument list: `*expr`/`**expr` unpacking, a
    # `name=expr` keyword, or a positional expression. Calls and tests share
    # the item grammar - positional-after-keyword guard included - because
    # real Jinja2 binds both with it (live-verified: `f(1, k=2, 3)` and
    # `1 is eq(1, k=2, 3)` fail alike with "invalid syntax for function call
    # expression", and `is divisibleby(*[3])` unpacks like a filter's).
    private def parse_call_arg(args : Array(ExprNode), kwargs : Array(Tuple(String, ExprNode))) : Nil
      if current.type == TokenType::Op && current.value == "*"
        advance
        args << Nodes::UnaryOpNode.new("*", parse_expression, current.line)
      elsif current.type == TokenType::Op && current.value == "**"
        advance
        args << Nodes::UnaryOpNode.new("**", parse_expression, current.line)
      elsif current.type == TokenType::Ident && peek(1).type == TokenType::Op && peek(1).value == "=" &&
            !CONST_WORDS.includes?(current.value)
        k = current.value
        advance
        advance
        kwargs << {k, parse_expression}
      elsif !kwargs.empty?
        fail("invalid syntax for function call expression", current.line)
      else
        args << parse_expression
      end
    end

    # The shared "comma-separated list up to a closer" loop: the block parses
    # each item, a trailing comma before the closer is allowed, and a missing
    # separator or closer is reported through `expect_separator`/`expect_op`
    # in Jinja2's wording. Parenthesized tuples in `parse_primary` keep their
    # own comma-first loop: real Jinja2 reports a missing separator there at
    # the closer (`{{ (1 2) }}` -> "expected token ')', got 'integer'", unlike
    # `{{ [1 2] }}` -> "expected token ',', got 'integer'").
    private def parse_comma_list(closer : String, &) : Nil
      loop do
        break if accept_op(closer)
        yield
        unless expect_separator(closer)
          expect_op(closer)
          break
        end
        break if accept_op(closer)
      end
    end

    # Int literal tokens carry their raw text: decimal digits, or a
    # 0x/0o/0b literal with its prefix. This is the single place that
    # turns such text into a value, so literals wider than Int64 become
    # a BigIntValue instead of raising.
    private def int_literal_value(tok : Token) : Int64 | BigIntValue
      text = tok.value
      if text.size > 2 && text[0] == '0' && (info = KrikriJinja.radix_info(text[1]))
        BigIntValue.parse_radix(text[2..], info[0])
      else
        BigIntValue.parse(text)
      end
    end

    private def parse_primary : ExprNode
      tok = current
      line = tok.line
      case tok.type
      when TokenType::Int
        advance
        # int literals beyond Int64 become BigIntValue
        Nodes::ConstNode.new(int_literal_value(tok), line)
      when TokenType::Float
        advance
        Nodes::ConstNode.new(tok.value.to_f64, line)
      when TokenType::String
        advance
        # adjacent string literals concatenate
        parts = [tok.value]
        while current.type == TokenType::String
          parts << current.value
          advance
        end
        Nodes::ConstNode.new(parts.join, line)
      when TokenType::Ident
        advance
        if tok.value.in?(TRUE_WORDS)
          Nodes::ConstNode.new(true, line)
        elsif tok.value.in?(FALSE_WORDS)
          Nodes::ConstNode.new(false, line)
        elsif tok.value.in?(NONE_WORDS)
          Nodes::ConstNode.new(nil, line)
        else
          @caller_loaded = true if tok.value == "caller" && !@caller_stored
          Nodes::NameNode.new(tok.value, line)
        end
      when TokenType::Op
        case tok.value
        when "("
          advance
          if accept_op(")")
            return Nodes::TupleExprNode.new([] of ExprNode, line)
          end
          first = parse_expression
          is_tuple = false
          closed = false
          # Only a comma makes this a tuple, so the item array is built on
          # the first comma rather than upfront.
          items = nil.as(Array(ExprNode)?)
          while accept_op(",")
            is_tuple = true
            if accept_op(")")
              closed = true
              break
            end
            if (existing = items)
              existing << parse_expression
            else
              items = [first, parse_expression]
            end
          end
          expect_op(")") unless closed
          if is_tuple
            return Nodes::TupleExprNode.new(items || [first], line)
          end
          first
        when "["
          advance
          items = [] of ExprNode
          parse_comma_list("]") { items << parse_expression }
          Nodes::ListExprNode.new(items, line)
        when "{"
          advance
          keys = [] of ExprNode
          values = [] of ExprNode
          parse_comma_list("}") do
            k = parse_expression
            expect_op(":")
            v = parse_expression
            keys << k
            values << v
          end
          Nodes::DictExprNode.new(keys, values, line)
        else
          fail_unexpected(tok)
        end
      else
        fail_unexpected(tok)
      end
    end

    # The single filter parser, shared by the postfix `|` loop and
    # `{% filter %}`. A filter name's dotted segments join into one name, as
    # Jinja2 does, so `x | first.to_s` looks up the filter "first.to_s" and
    # fails with "No filter named 'first.to_s'." instead of a syntax error.
    private def parse_filter(target : ExprNode, line : Int32) : Nodes::FilterNode
      name = expect_dotted_name
      args, kwargs = parse_suffix_args
      filter_node(name, args, kwargs, target, line)
    end

    private def parse_filter_expr(target : ExprNode? = nil) : ExprNode
      # For {% filter name(args) %} - build a FilterNode around a placeholder
      line = current.line
      expr = target || Nodes::NameNode.new(FILTER_BLOCK_SENTINEL, line).as(ExprNode)
      parse_filter(expr, line)
    end

    # --- token stream helpers ---------------------------------------------------

    def current : Token
      tok = @tokens[@pos]?
      fail("unexpected end of token stream", 0) unless tok
      tok
    end

    private def peek(offset : Int32) : Token
      idx = @pos + offset
      @tokens[idx]? || Token.new(TokenType::Eof, "", 0)
    end

    def advance
      return if at_eof?
      @pos += 1
      check_lex_error
    end

    private def check_lex_error : Nil
      tok = @tokens[@pos]?
      fail(tok.value, tok.line) if tok && tok.type == TokenType::Error
    end

    private def at_eof? : Bool
      @tokens[@pos]?.try(&.type) == TokenType::Eof
    end

    private def expect_op(op : String)
      tok = current
      unless tok.type == TokenType::Op && tok.value == op
        expected_token(op)
      end
      advance
    end

    private def accept_op(op : String) : Bool
      tok = current
      if tok.type == TokenType::Op && tok.value == op
        advance
        true
      else
        false
      end
    end

    private def expect_block_end
      tok = current
      unless tok.type == TokenType::BlockEnd || tok.type == TokenType::VarEnd
        expected_token("end of statement block")
      end
      advance
    end

    private def expect_var_end
      tok = current
      unless tok.type == TokenType::VarEnd
        expected_token("end of print statement")
      end
      advance
    end

    private def accept_block_end : Bool
      tok = current
      if tok.type == TokenType::BlockEnd
        advance
        true
      else
        false
      end
    end

    # Real Jinja2's parse_statements skips an optional ":" between a compound
    # statement's header and its body (Python-syntax compatibility), e.g.
    # `{% for x in seq: %}`. It applies only to body-bearing tags: if/elif/else,
    # for, block, macro, call, filter and autoescape - not to `with` (the colon
    # collides with its assignment list), not to bodyless tags, and not to
    # closing tags like `{% endif: %}`.
    private def accept_python_compat_colon : Nil
      accept_op(":")
    end
  end
end
