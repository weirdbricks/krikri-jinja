require "json"

module KrikriJinja
  # Token types for the two-level lexer.
  #
  # Level 1: the raw template is split into text, {{ ... }}, {% ... %} and
  # {# ... #} segments.
  #
  # Level 2: the contents of {{ }} and {% %} are tokenized as expressions
  # using the same token stream type (identifiers, literals, operators).
  enum TokenType
    Text
    VarStart
    VarEnd
    BlockStart
    BlockEnd
    Ident
    Int
    Float
    String
    Op
    Eof
    # A lexing failure, holding its message: the parser raises it on reaching
    # it, so an earlier syntax error is reported first, as Jinja2 does.
    Error
  end

  struct Token
    property type : TokenType
    property value : String
    property line : Int32

    def initialize(@type : TokenType, @value : String, @line : Int32)
    end

    def to_s(io : IO)
      io << "#{@type}(#{value.inspect})@#{line}"
    end
  end

  enum ErrorKind
    Syntax
    Runtime
    Undefined
    Type
    Loader
    Conversion
  end

  class TemplateError < Exception
    property line : Int32
    property column : Int32?
    property kind : ErrorKind
    property operation : String?
    property template_name : String?
    property operand_types : Array(String)?
    property undefined_name : String?
    property object_type : String?
    property attribute : String?
    property key : String?

    def initialize(message : String, @line : Int32, @column : Int32? = nil,
                   @kind : ErrorKind = ErrorKind::Runtime, @operation : String? = nil,
                   @template_name : String? = nil,
                   @operand_types : Array(String)? = nil,
                   @undefined_name : String? = nil,
                   @object_type : String? = nil,
                   @attribute : String? = nil,
                   @key : String? = nil,
                   left_type : String? = nil,
                   right_type : String? = nil,
                   object_type_name : String? = nil,
                   attribute_name : String? = nil,
                   item_key : String? = nil)
      if @operand_types.nil? && (left_type || right_type)
        types = [] of String
        if lt = left_type
          types << lt
        end
        if rt = right_type
          types << rt
        end
        @operand_types = types
      end
      @object_type ||= object_type_name
      @attribute ||= attribute_name
      @key ||= item_key
      @raw_message = message
      super("line #{@line}: #{message}")
    end

    def raw_message : String
      @raw_message
    end

    def left_type : String?
      @operand_types.try(&.[0]?)
    end

    def right_type : String?
      @operand_types.try(&.[1]?)
    end

    def object_type_name : String?
      @object_type
    end

    def attribute_name : String?
      @attribute
    end

    def item_key : String?
      @key
    end

    def to_json : String
      JSON.build do |json|
        json.object do
          json.field "kind", @kind.to_s.downcase
          json.field "message", @raw_message
          json.field "line", @line
          if column = @column
            json.field "column", column
          end
          if operation = @operation
            json.field "operation", operation
          end
          if template_name = @template_name
            json.field "template", template_name
          end
          if operand_types = @operand_types
            json.field "operand_types", operand_types
          end
          if undefined_name = @undefined_name
            json.field "undefined_name", undefined_name
          end
          if object_type = @object_type
            json.field "object_type", object_type
          end
          if attribute = @attribute
            json.field "attribute", attribute
          end
          if key = @key
            json.field "key", key
          end
        end
      end
    end
  end

  def self.syntax_error(message : String, line : Int32) : TemplateError
    TemplateError.new(message, line, kind: ErrorKind::Syntax)
  end

  # Jinja2's two wordings for a missing filter or test: a compile (syntax)
  # error, or, where it defers the check (`soft`), a runtime one.
  def self.unknown_name_error(kind : String, name : String, line : Int32, soft : Bool = false) : TemplateError
    return TemplateError.new("No #{kind} named '#{name}' found.", line) if soft
    syntax_error("No #{kind} named '#{name}'.", line)
  end

  # Raised when template rendering nests past the clean abort limit: a
  # recursive include/import cycle, mutually recursive macros, or deeply
  # nested blocks. Real Jinja2's Python recursion guard surfaces as a
  # RecursionError that ansible words "Recursive loop detected in template:
  # maximum recursion depth exceeded"; the engine raises this clean error
  # instead of exhausting the Crystal stack or silently truncating.
  class TemplateRecursionError < TemplateError
    MESSAGE = "Recursive loop detected in template: maximum recursion depth exceeded"

    def initialize(line : Int32 = 0)
      super(MESSAGE, line)
    end
  end

  # Lexer configuration, matching the documented environment options.
  struct LexerOptions
    property block_start : String
    property block_end : String
    property var_start : String
    property var_end : String
    property comment_start : String
    property comment_end : String
    property trim_blocks : Bool
    property lstrip_blocks : Bool
    property keep_trailing_newline : Bool
    # Ansible's inline `{{ }}` templating doubles every backslash before
    # Jinja decodes string literals, so a literal's text survives exactly as
    # written. When set, string literals in `{{ }}` tags keep their escapes
    # verbatim; `{% %}` tag literals still decode.
    property verbatim_expression_strings : Bool

    def initialize(@block_start = "{%", @block_end = "%}",
                   @var_start = "{{", @var_end = "}}",
                   @comment_start = "{#", @comment_end = "#}",
                   @trim_blocks = false, @lstrip_blocks = false,
                   @keep_trailing_newline = false,
                   @verbatim_expression_strings = false)
    end
  end

  # The reserved words that are tokenized as idents but mean something
  # to the parser.
  KEYWORDS = %w[and or not in is if else true false True False none None
    recursive ignore missing context macro]

  class Lexer
    @source : String

    def self.id_start?(ch : Char) : Bool
      ch.letter? || ch == '_'
    end

    def self.id_cont?(ch : Char) : Bool
      ch.letter? || ch == '_' || ch.number?
    end

    def initialize(source : String, @options : LexerOptions = LexerOptions.new)
      src : String = source
      # jinja normalizes \r\n and \r to \n when reading the source.
      if src.includes?('\r')
        src = src.gsub("\r\n", "\n").gsub('\r', '\n')
      end
      # keep_trailing_newline: by default one trailing newline is removed,
      # matching the documented environment default.
      if !@options.keep_trailing_newline && src.ends_with?('\n')
        src = src.chomp
      end
      @source = src
    end

    # Byte-level comparison of `src` at byte offset `i` against `delim`.
    private def self.bytes_match?(src : UInt8*, src_size : Int32, i : Int32, delim : UInt8*, delim_size : Int32) : Bool
      return false if i + delim_size > src_size
      j = 0
      while j < delim_size
        return false unless src[i + j] == delim[j]
        j += 1
      end
      true
    end

    # Single forward byte scan for the earliest of the three tag openers.
    # Returns the char index of the opener and which opener matched, or nil
    # when none remains. Replaces three separate String#index scans plus an
    # array allocation per tag.
    def self.find_next_tag(src : String, pos : Int32, opts : LexerOptions) : {Int32, String}?
      vb = opts.var_start
      bb = opts.block_start
      cb = opts.comment_start
      return {pos, vb} if vb.empty?
      return {pos, bb} if bb.empty?
      return {pos, cb} if cb.empty?
      vp = vb.to_unsafe
      bp = bb.to_unsafe
      cp = cb.to_unsafe
      vsize = vb.bytesize
      bsize = bb.bytesize
      csize = cb.bytesize
      p = src.to_unsafe
      src_size = src.bytesize
      i = src.char_index_to_byte_index(pos)
      return unless i.is_a?(Int32)
      while i < src_size
        b = p[i]
        if b == vp[0] && bytes_match?(p, src_size, i, vp, vsize)
          return {src.byte_index_to_char_index(i).not_nil!, vb}
        elsif b == bp[0] && bytes_match?(p, src_size, i, bp, bsize)
          return {src.byte_index_to_char_index(i).not_nil!, bb}
        elsif b == cp[0] && bytes_match?(p, src_size, i, cp, csize)
          return {src.byte_index_to_char_index(i).not_nil!, cb}
        end
        i += 1
      end
      nil
    end

    # Finds the tag closer starting at `start`, skipping quoted strings and
    # balancing braces when the closer itself starts with "}".
    # Returns the tag's content end, whether it closed with a `-` strip
    # marker, and whether it closed with a `+` KEEP marker (Jinja2's
    # whitespace-control form that suppresses trim_blocks for that tag).
    #
    # `comment` marks a COMMENT body, which Jinja2 never scans for string
    # literals or balanced braces: its comment rule is
    # `\{#.*?(?:#\}|\Z)` with DOTALL, so the first `#}` closes it however
    # the text between reads. Running the quote-skipping loop below on a
    # comment made an apostrophe ("Jinja currently doesn't have...") open a
    # string that ran past the `#}`, and the whole comment then failed as
    # `unclosed "{#" tag` (ableton.sccache's templates/config.j2).
    def self.scan_tag_end(src : String, start : Int32, delim_end : String, comment : Bool = false) : Tuple(Int32?, Bool, Bool)
      p = src.to_unsafe
      src_size = src.bytesize
      d = delim_end.to_unsafe
      dsize = delim_end.bytesize
      d0 = dsize > 0 ? d[0] : 0u8
      depth = 0
      byte_start = src.char_index_to_byte_index(start)
      return {nil, false, false} unless byte_start.is_a?(Int32)
      if comment
        i = byte_start
        while i < src_size
          if bytes_match?(p, src_size, i, d, dsize)
            rs = i > byte_start && p[i - 1] == '-'.ord
            rp = !rs && i > byte_start && p[i - 1] == '+'.ord
            char_i = src.byte_index_to_char_index(i).not_nil!
            return {rs ? char_i - 1 : char_i, rs, rp}
          end
          i += 1
        end
        return {nil, false, false}
      end
      i = byte_start
      balance = d0 == '}'.ord
      while i < src_size
        c = p[i]
        if c == '\''.ord || c == '"'.ord
          quote = c
          i += 1
          while i < src_size && p[i] != quote
            i += p[i] == '\\'.ord ? 2 : 1
          end
          i += 1
        elsif c == '{'.ord
          depth += 1 if balance
          i += 1
        elsif c == '}'.ord
          if balance && depth > 0
            depth -= 1
            i += 1
          else
            if bytes_match?(p, src_size, i, d, dsize)
              rs = i > byte_start && p[i - 1] == '-'.ord
              rp = !rs && i > byte_start && p[i - 1] == '+'.ord
              char_i = src.byte_index_to_char_index(i).not_nil!
              return {rs ? char_i - 1 : char_i, rs, rp}
            end
            i += 1
          end
        elsif bytes_match?(p, src_size, i, d, dsize)
          rs = i > byte_start && p[i - 1] == '-'.ord
          rp = !rs && i > byte_start && p[i - 1] == '+'.ord
          char_i = src.byte_index_to_char_index(i).not_nil!
          return {rs ? char_i - 1 : char_i, rs, rp}
        else
          i += 1
        end
      end
      {nil, false, false}
    end

    def tokens : Array(Token)
      out_tokens = [] of Token
      begin
        scan_template(out_tokens)
      rescue error : TemplateError
        out_tokens << Token.new(TokenType::Error, error.raw_message, error.line)
      end
      out_tokens
    end

    # The tokens of a bare expression, with no surrounding tag.
    def expression_tokens : Array(Token)
      toks = [] of Token
      begin
        tokenize_expression(toks, @source, 1, 0, @options.verbatim_expression_strings, bare: true)
        toks << Token.new(TokenType::Eof, "", toks.last?.try(&.line) || 1)
      rescue error : TemplateError
        toks << Token.new(TokenType::Error, error.raw_message, error.line)
      end
      toks
    end

    private def scan_template(out_tokens : Array(Token)) : Nil # ameba:disable Metrics/CyclomaticComplexity
      line = 1
      src = @source
      pos = 0
      opts = @options
      # Source offset just past the most recently emitted Text token, or nil
      # when the last thing emitted was a tag/comment or whitespace was
      # consumed by trim_blocks/right-strip. A `{%-` may only strip the text
      # token that directly abuts the tag (real Jinja2's lexer matches the
      # text and the tag in one regex, stripping "all whitespace between the
      # text and the tag"); when a previous tag already ate the intervening
      # whitespace, reaching back further would eat unrelated content - e.g.
      # a `{%- endif %}` whose preceding newline was already eaten by
      # trim_blocks after `{% endfor %}` would otherwise strip the loop
      # body's own trailing newline, joining all iterations onto one line.
      prev_text_end : Int32? = nil

      while pos < src.size
        found = Lexer.find_next_tag(src, pos, opts)
        if found.nil?
          text = src[pos..]
          out_tokens << Token.new(TokenType::Text, text, line) unless text.empty?
          break
        end
        next_delim, opening = found

        if next_delim > pos
          text = src[pos...next_delim]
          out_tokens << Token.new(TokenType::Text, text, line)
          prev_text_end = next_delim
          line += text.count('\n')
        end

        delim_end = case opening
                    when opts.var_start   then opts.var_end
                    when opts.block_start then opts.block_end
                    else                       opts.comment_end
                    end

        content_start = next_delim + 2
        # whitespace control marker directly after the opener: "{%-", "{{-"
        # and "+{%"-style plus markers that disable whitespace control
        left_strip = false
        plus_left = false
        case src[content_start]?
        when '-' then left_strip = true
        when '+' then plus_left = true
        end
        content_start += 1 if left_strip || plus_left

        # find the closer, skipping string literals and (for "}}" closers)
        # balancing braces so dict literals with "}}" endings work - a
        # COMMENT body is the exception, scanned as plain text
        close_idx, right_strip, plus_right = Lexer.scan_tag_end(src, content_start, delim_end, opening == opts.comment_start)
        unless close_idx
          if opening == opts.comment_start
            # Jinja2 drops a comment opener that ends the template.
            raise KrikriJinja.syntax_error("Missing end of comment tag", line) if content_start < src.size
            strip_text_before(out_tokens) if left_strip && prev_text_end == next_delim
            break
          end
          # Like Jinja2, read the rest as the tag's expression: the lexer or
          # the parser then names what is wrong with it.
          var = opening == opts.var_start
          out_tokens << Token.new(var ? TokenType::VarStart : TokenType::BlockStart, opening, line)
          tokenize_expression(out_tokens, src[content_start..], line, content_start,
            var && opts.verbatim_expression_strings)
          break
        end

        text_count_before = out_tokens.size
        content = src[content_start...close_idx]
        # A trailing `+` KEEP marker sits between the tag body and its closer.
        content = content.rchop if plus_right && content.ends_with?('+')
        case opening
        when opts.var_start
          out_tokens << Token.new(TokenType::VarStart, opts.var_start, line)
          tokenize_expression(out_tokens, content, line, content_start, opts.verbatim_expression_strings, opts.var_end)
          out_tokens << Token.new(TokenType::VarEnd, opts.var_end, line + content.count('\n'))
        when opts.block_start
          stripped = content.strip
          if stripped.starts_with?("raw") && stripped.gsub(/[-\s]/, "") == "raw"
            # {% raw %} ... {% endraw %}: emit everything up to endraw as text
            # Jinja2 drops an opening raw tag that ends the template.
            if close_idx + delim_end.size + (right_strip ? 1 : 0) >= src.size
              strip_text_before(out_tokens) if left_strip && prev_text_end == next_delim
              break
            end
            end_idx = src.index(opts.block_start, close_idx + delim_end.size)
            unless end_idx
              raise KrikriJinja.syntax_error("Missing end of raw directive", line)
            end
            # find the {% endraw %} block: scan block tags until one whose
            # content (ignoring - markers) is exactly "endraw"
            end_idx = nil
            end_inner = 0
            end_left_strip = false
            end_right_strip = false
            search_from = close_idx + delim_end.size + (right_strip ? 1 : 0)
            while idx2 = src.index(opts.block_start, search_from)
              c2 = idx2 + opts.block_start.size
              l2 = src[c2]? == '-'
              c2 += 1 if l2
              if i2 = src.index(opts.block_end, c2)
                r2 = c2 < i2 && src[i2 - 1]? == '-'
                i2_eff = r2 ? i2 - 1 : i2
                if src[c2...i2_eff].strip.gsub(/[-\s]/, "") == "endraw"
                  end_idx = idx2
                  end_inner = i2_eff
                  end_left_strip = l2
                  end_right_strip = r2
                  break
                end
                search_from = idx2 + opts.block_start.size
              else
                break
              end
            end
            raise KrikriJinja.syntax_error("Missing end of raw directive", line) unless end_idx
            open_text_start = close_idx + delim_end.size + (right_strip ? 1 : 0)
            end_text_start = end_inner + opts.block_end.size + (end_right_strip ? 1 : 0)
            raw_text = src[open_text_start...end_idx]
            if right_strip
              raw_text = raw_text.sub(/\A\s+/, "")
            end
            if left_strip && prev_text_end == next_delim
              if text_count_before > 0 && out_tokens[text_count_before - 1].type == TokenType::Text
                stripped_prev = out_tokens[text_count_before - 1].value.sub(/\s+\Z/, "")
                out_tokens[text_count_before - 1] = Token.new(TokenType::Text, stripped_prev, out_tokens[text_count_before - 1].line)
              end
            elsif opts.lstrip_blocks && !plus_left
              if text_count_before > 0 && out_tokens[text_count_before - 1].type == TokenType::Text
                stripped_prev = out_tokens[text_count_before - 1].value.sub(/[ \t]+\Z/, "")
                out_tokens[text_count_before - 1] = Token.new(TokenType::Text, stripped_prev, out_tokens[text_count_before - 1].line)
                out_tokens.delete_at(text_count_before - 1) if stripped_prev.empty?
              end
            end
            raw_text = raw_text.sub(/\s+\Z/, "") if end_left_strip
            if raw_text.empty?
              prev_text_end = nil
            else
              out_tokens << Token.new(TokenType::Text, raw_text, line)
              prev_text_end = end_idx
            end
            line += raw_text.count('\n')
            after = end_text_start
            if end_right_strip
              if ws_match = src[after..].match(/\A\s+/)
                after += ws_match[0].size
              end
            end
            if opts.trim_blocks && src[after]? == '\n' && !end_right_strip
              after += 1
              line += 1
            end
            line += src[next_delim...after].count('\n')
            pos = after
            next
          end
          out_tokens << Token.new(TokenType::BlockStart, opts.block_start, line)
          tokenize_expression(out_tokens, content, line, content_start, closer: opts.block_end)
          out_tokens << Token.new(TokenType::BlockEnd, opts.block_end, line + content.count('\n'))
        else
          # comment: drop entirely
        end

        after = right_strip ? close_idx + 1 + delim_end.size : close_idx + delim_end.size
        line += src[next_delim...after].count('\n')

        # trim_blocks: a block tag eats the newline that immediately follows
        # it (var and comment tags do not; comments included per jinja).
        if opts.trim_blocks && (opening == opts.block_start || opening == opts.comment_start) && !plus_right
          if src[after]? == '\n'
            after += 1
            line += 1
          elsif src[after, 2]? == "\r\n"
            after += 2
            line += 1
          end
        end

        # lstrip_blocks: strip spaces/tabs from the end of the text token
        # that precedes a block tag, but only up to the line start.
        if opts.lstrip_blocks && (opening == opts.block_start || opening == opts.comment_start) && !plus_left
          idx = text_count_before > 0 ? text_count_before - 1 : nil
          if idx && out_tokens[idx].type == TokenType::Text
            tok = out_tokens[idx]
            nl = tok.value.rindex('\n')
            tail = nl ? tok.value[(nl + 1)..] : tok.value
            if !tail.empty? && tail.matches?(/^[ \t]+$/)
              stripped_text = nl ? tok.value[0..nl] : ""
              out_tokens[idx] = Token.new(TokenType::Text, stripped_text, tok.line)
              out_tokens.delete_at(idx) if stripped_text.empty?
            end
          end
        end

        # whitespace control markers. The `{%-` strip only applies when the
        # preceding text token still abuts this tag (see prev_text_end).
        if left_strip && prev_text_end == next_delim
          idx = out_tokens.rindex { |t| t.type == TokenType::Text }
          if idx
            stripped = out_tokens[idx].value.sub(/\s+\Z/, "")
            out_tokens[idx] = Token.new(TokenType::Text, stripped, out_tokens[idx].line)
            out_tokens.delete_at(idx) if stripped.empty?
          end
        end
        if right_strip
          rest = src[after..]
          if ws_match = rest.match(/\A\s+/)
            ws = ws_match[0]
            after += ws.size
            line += ws.count('\n')
          end
        end

        # A tag (or consumed whitespace after one) breaks the adjacency of
        # whatever text token preceded it.
        prev_text_end = nil

        pos = after
      end

      # Jinja2 reports an end-of-template error on the last token's line.
      out_tokens << Token.new(TokenType::Eof, "", out_tokens.last?.try(&.line) || 1)
    end

    private def strip_text_before(out_tokens : Array(Token)) : Nil
      last = out_tokens.last?
      return unless last && last.type == TokenType::Text
      out_tokens[-1] = Token.new(TokenType::Text, last.value.rstrip, last.line)
    end

    # Appends the tokens of `src`, found at char `offset` of the template.
    # `closer` is the tag's end delimiter when it was found. A `bare`
    # expression has none, but `}}` still ends it, as in Jinja2.
    private def tokenize_expression(toks : Array(Token), src : String, base_line : Int32, offset : Int32,
                                    verbatim_strings : Bool = false, closer : String? = nil, bare : Bool = false) : Nil
      # The closing bracket each open one is waiting for.
      brackets = [] of Char
      i = 0
      line = base_line
      n = src.size

      # Tracks that the previous token was a `.` operator, so a number
      # directly after it lexes as an integer (Jinja2's float pattern is
      # `(?<!\.)`-anchored). This is what makes `a.0.0` parse as two
      # integer subscripts rather than `a` followed by the float `0.0`.
      prev_was_dot = false

      while i < n
        ch = src[i]

        if ch == '\n'
          line += 1
          i += 1
          prev_was_dot = false
          next
        end
        if ch.whitespace?
          i += 1
          next
        end

        if bare && brackets.empty? && ch == '}' && src[i + 1]? == '}'
          toks << Token.new(TokenType::VarEnd, "}}", line)
          return
        end

        case ch
        when '(', ')', '[', ']', '{', '}', ',', ':', '.', ';', '%', '~'
          balance_bracket(brackets, ch, line)
          toks << Token.new(TokenType::Op, ch.to_s, line)
          i += 1
          prev_was_dot = ch == '.'
        when '+', '-', '*', '/', '>', '<', '=', '!', '|'
          unexpected_char(ch, offset + i, line) if ch == '!' && src[i + 1]? != '='
          i = read_operator(src, i, toks, line)
          prev_was_dot = false
        when '"', '\''
          unexpected_char(ch, offset + i, line) unless string_closed?(src, i)
          start = i
          i = verbatim_strings ? read_verbatim_string(src, i, toks, line) : read_string(src, i, toks, line)
          line += src[start...i].count('\n')
          prev_was_dot = false
        when .number?
          i = read_number(src, i, toks, line, after_dot: prev_was_dot)
          prev_was_dot = false
        when .letter?, '_'
          i = read_ident(src, i, toks, line)
          prev_was_dot = false
        else
          unexpected_char(ch, offset + i, line)
        end
      end

      # A tag closed with brackets still open: its "}" is the unexpected one.
      return if brackets.empty? || !closer
      closer.each_char do |char|
        balance_bracket(brackets, char, line)
        toks << Token.new(TokenType::Op, char.to_s, line)
      end
    end

    private def balance_bracket(brackets : Array(Char), ch : Char, line : Int32) : Nil
      case ch
      when '(' then brackets << ')'
      when '[' then brackets << ']'
      when '{' then brackets << '}'
      when ')', ']', '}'
        expected = brackets.pop?
        return if expected == ch
        wanted = expected ? ", expected '#{expected}'" : ""
        raise KrikriJinja.syntax_error("unexpected '#{ch}'#{wanted}", line)
      end
    end

    # The position is the char offset in the whole template, as in Jinja2.
    private def unexpected_char(ch : Char, at : Int32, line : Int32) : NoReturn
      shown = case ch
              when '\'' then %("'")
              when '\\' then %('\\\\')
              else           "'#{ch}'"
              end
      raise KrikriJinja.syntax_error("unexpected char #{shown} at #{at}", line)
    end

    private def string_closed?(src : String, start : Int32) : Bool
      quote = src[start]
      i = start + 1
      while i < src.size
        return true if src[i] == quote
        i += src[i] == '\\' ? 2 : 1
      end
      false
    end

    private def read_operator(src, i, toks, line) : Int32
      a = src[i]
      b = src[i + 1]?
      c = src[i + 2]?
      if a == '/' && b == '/' && c == '='
        toks << Token.new(TokenType::Op, "//=", line); i + 3
      elsif a == '*' && b == '*' && c == '='
        toks << Token.new(TokenType::Op, "**=", line); i + 3
      elsif a == '/' && b == '/'
        toks << Token.new(TokenType::Op, "//", line); i + 2
      elsif a == '*' && b == '*'
        toks << Token.new(TokenType::Op, "**", line); i + 2
      elsif a == '=' && b == '='
        toks << Token.new(TokenType::Op, "==", line); i + 2
      elsif a == '!' && b == '='
        toks << Token.new(TokenType::Op, "!=", line); i + 2
      elsif a == '>' && b == '='
        toks << Token.new(TokenType::Op, ">=", line); i + 2
      elsif a == '<' && b == '='
        toks << Token.new(TokenType::Op, "<=", line); i + 2
      elsif a == '+' && b == '='
        toks << Token.new(TokenType::Op, "+=", line); i + 2
      elsif a == '-' && b == '='
        toks << Token.new(TokenType::Op, "-=", line); i + 2
      elsif a == '*' && b == '='
        toks << Token.new(TokenType::Op, "*=", line); i + 2
      elsif a == '/' && b == '='
        toks << Token.new(TokenType::Op, "/=", line); i + 2
      else
        toks << Token.new(TokenType::Op, a.to_s, line)
        i + 1
      end
    end

    # A backslash still pairs with the next character, so an escaped quote
    # does not end the literal, but both characters are kept as written.
    private def read_verbatim_string(src, i, toks, line) : Int32
      quote = src[i]
      i += 1
      buf = String::Builder.new
      while i < src.size
        ch = src[i]
        if ch == '\\' && i + 1 < src.size
          buf << ch << src[i + 1]
          i += 2
        elsif ch == quote
          i += 1
          break
        else
          buf << ch
          i += 1
        end
      end
      toks << Token.new(TokenType::String, buf.to_s, line)
      i
    end

    private def read_string(src, i, toks, line) : Int32
      quote = src[i]
      i += 1
      buf = String::Builder.new
      while i < src.size
        ch = src[i]
        if ch == '\\' && i + 1 < src.size
          i = read_escape(src, i + 1, buf, line)
        elsif ch == quote
          i += 1
          break
        else
          buf << ch
          i += 1
        end
      end
      toks << Token.new(TokenType::String, buf.to_s, line)
      i
    end

    # Decodes the escape whose letter is at `i`, with Python's rules; an
    # unknown one keeps its backslash. Returns where the string goes on.
    private def read_escape(src : String, i : Int32, buf : String::Builder, line : Int32) : Int32
      case ch = src[i]
      when '\n'            then nil # a backslash joins the lines
      when '\\', '"', '\'' then buf << ch
      when 'a'             then buf << '\a'
      when 'b'             then buf << '\b'
      when 'f'             then buf << '\f'
      when 'n'             then buf << '\n'
      when 'r'             then buf << '\r'
      when 't'             then buf << '\t'
      when 'v'             then buf << '\v'
      when 'x'             then return read_hex_escape(src, i, 2, "\\xXX", buf, line)
      when 'u'             then return read_hex_escape(src, i, 4, "\\uXXXX", buf, line)
      when 'U'             then return read_hex_escape(src, i, 8, "\\UXXXXXXXX", buf, line)
      when 'N'
        # The engine has no table of Unicode names, so a well-formed
        # `\N{name}` stays as written.
        unless src[i + 1]? == '{' && (close = src.index('}', i + 2)) && close > i + 2
          raise KrikriJinja.syntax_error("malformed \\N character escape", line)
        end
        buf << "\\N"
      when '0'..'7'
        code = 0
        stop = Math.min(i + 3, src.size)
        while i < stop && '0' <= src[i] <= '7'
          code = code * 8 + src[i].to_i
          i += 1
        end
        buf << code.chr
        return i
      else
        buf << '\\' << ch
      end
      i + 1
    end

    private def read_hex_escape(src : String, i : Int32, digits : Int32, form : String,
                                buf : String::Builder, line : Int32) : Int32
      hex = src[i + 1, digits]? || ""
      unless hex.size == digits && hex.each_char.all?(&.hex?)
        raise KrikriJinja.syntax_error("truncated #{form} escape", line)
      end
      code = hex.to_u32(16)
      raise KrikriJinja.syntax_error("illegal Unicode character", line) if code > Char::MAX_CODEPOINT
      # not `chr`, which refuses the lone surrogates Python allows
      buf << code.to_i32.unsafe_chr
      i + 1 + digits
    end

    private def read_number(src, i, toks, line, after_dot = false) : Int32 # ameba:disable Metrics/CyclomaticComplexity
      start = i
      # After a `.` operator the literal is always an integer subscript
      # target, never a float - `a.0.0` is two subscripts, not `a.0.0`
      # the float. The hex/octal/binary forms stay valid there.
      if src[i] == '0' && i + 2 < src.size && radix_digit?(src[i + 1], src[i + 2])
        kind = src[i + 1].downcase.to_s
        i += 2
        allowed = case kind
                  when "x" then "0123456789abcdefABCDEF"
                  when "o" then "01234567"
                  else          "01"
                  end
        while i < src.size && allowed.includes?(src[i])
          i += 1
        end
        text = src[start...i]
        value = case kind
                when "x" then text[2..].to_i64(16)
                when "o" then text[2..].to_i64(8)
                else          text[2..].to_i64(2)
                end
        toks << Token.new(TokenType::Int, value.to_s, line)
        return i
      end
      while i < src.size && (src[i].number? || src[i] == '_')
        i += 1
      end
      if !after_dot && i < src.size && (src[i] == 'e' || src[i] == 'E')
        j = i + 1
        j += 1 if j < src.size && (src[j] == '+' || src[j] == '-')
        if j < src.size && src[j].number?
          while j < src.size && src[j].number?
            j += 1
          end
          toks << Token.new(TokenType::Float, src[start...j], line)
          return j
        end
      end
      if !after_dot && i < src.size && src[i] == '.' && i + 1 < src.size && src[i + 1].number?
        i += 1
        while i < src.size && src[i].number?
          i += 1
        end
        # scientific notation: 1e3, 2.5E-2
        if i < src.size && (src[i] == 'e' || src[i] == 'E')
          j = i + 1
          j += 1 if j < src.size && (src[j] == '+' || src[j] == '-')
          if j < src.size && src[j].number?
            while j < src.size && src[j].number?
              j += 1
            end
            i = j
          end
        end
        toks << Token.new(TokenType::Float, src[start...i], line)
      else
        i = integer_end(src, start)
        toks << Token.new(TokenType::Int, src[start...i].delete('_'), line)
      end
      i
    end

    private def radix_digit?(radix : Char, digit : Char) : Bool
      case radix.downcase
      when 'x' then digit.hex?
      when 'o' then '0' <= digit <= '7'
      when 'b' then digit == '0' || digit == '1'
      else          false
      end
    end

    # Jinja2's integer literal is `[1-9](_?\d)*|0(_?0)*`: what follows starts
    # the next token, so `01` is two integers.
    private def integer_end(src : String, start : Int32) : Int32
      zero = src[start] == '0'
      i = start + 1
      loop do
        j = src[i]? == '_' ? i + 1 : i
        ch = src[j]?
        break unless ch && (zero ? ch == '0' : ch.number?)
        i = j + 1
      end
      i
    end

    private def read_ident(src, i, toks, line) : Int32
      start = i
      while i < src.size && Lexer.id_cont?(src[i])
        i += 1
      end
      toks << Token.new(TokenType::Ident, src[start...i], line)
      i
    end
  end
end
