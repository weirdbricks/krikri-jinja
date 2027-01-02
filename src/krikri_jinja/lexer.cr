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
                   @key : String? = nil)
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

  # The `map`/`select`/`reject`/`selectattr`/`rejectattr` family resolves a
  # filter/test name passed as a *runtime* string argument, so real Jinja2
  # raises a TemplateRuntimeError there (not a compile error) with the plain
  # "No X named 'Y'." wording - no "found." suffix. Single source for that
  # runtime wording so the filter bodies do not each hardcode it.
  def self.unknown_name_runtime_error(kind : String, name : String, line : Int32 = 0) : TemplateError
    TemplateError.new("No #{kind} named '#{name}'.", line)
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

  class Lexer
    @source : String

    def self.id_cont?(ch : Char) : Bool
      ch.letter? || ch == '_' || ch.number?
    end

    def initialize(source : String, @options : LexerOptions = LexerOptions.new)
      src : String = source
      # jinja normalizes \r\n and \r to \n when reading the source.
      src = src.gsub(/\r\n?/, "\n") if src.includes?('\r')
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

    # Byte offset of the first occurrence of `delim` at or after byte offset
    # `from`, or nil. Byte-oriented like find_next_tag (krikri #106): the raw
    # directive scan uses it instead of String#index, whose char-index start
    # makes every probe walk the template from the head again.
    def self.byte_index_of(src : String, from : Int32, delim : String) : Int32?
      return from if delim.empty?
      p = src.to_unsafe
      n = src.bytesize
      d = delim.to_unsafe
      dsize = delim.bytesize
      return unless from >= 0 && from <= n - dsize
      i = from
      while i <= n - dsize
        return i if bytes_match?(p, n, i, d, dsize)
        i += 1
      end
      nil
    end

    # Single forward byte scan for the earliest of the three tag openers.
    # `pos` is a byte offset into `src`; returns the byte offset of the
    # opener and which opener matched, or nil when none remains. Byte-based
    # throughout (krikri #106): no char<->byte conversion per tag, so the
    # outer scan stays linear on non-ASCII templates. Replaces three
    # separate String#index scans plus an array allocation per tag.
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
      i = pos
      while i < src_size
        b = p[i]
        if b == vp[0] && bytes_match?(p, src_size, i, vp, vsize)
          return {i, vb}
        elsif b == bp[0] && bytes_match?(p, src_size, i, bp, bsize)
          return {i, bb}
        elsif b == cp[0] && bytes_match?(p, src_size, i, cp, csize)
          return {i, cb}
        end
        i += 1
      end
      nil
    end

    # The character at byte offset `b` of `src`, decoded exactly like
    # String#[] decodes the matching char index: ASCII bytes directly,
    # everything else through Char::Reader (invalid sequences become
    # U+FFFD). Lets the expression scanners walk byte offsets - linear on
    # non-ASCII templates (krikri #88) - while still dispatching on whole
    # characters.
    private def char_at_byte(src : String, b : Int32) : Char
      byte = src.to_unsafe[b]
      byte < 0x80 ? byte.unsafe_chr : Char::Reader.new(src, pos: b).current_char
    end

    # The one quoted-string scanner: the opening quote sits at byte offset
    # `i` of `src`; returns the byte offset of the closing quote, or nil
    # when the literal is never closed. A backslash escapes the next byte,
    # so an escaped quote does not end the literal. Byte-level throughout:
    # a UTF-8 continuation byte never equals an ASCII quote or backslash,
    # so the scan is linear on non-ASCII templates and the byte-level tag
    # scan hands its offset over without converting.
    def self.scan_quoted_string(src : String, i : Int32) : Int32?
      p = src.to_unsafe
      n = src.bytesize
      quote = p[i]
      j = i + 1
      while j < n
        b = p[j]
        if b == '\\'.ord && j + 1 < n
          j += 2
        elsif b == quote
          return j
        else
          j += 1
        end
      end
      nil
    end

    # Finds the tag closer starting at byte offset `start`, skipping quoted
    # strings and balancing braces when the closer itself starts with "}".
    # All offsets are bytes (krikri #106), including the returned content
    # end: no char<->byte conversion per tag. Returns the tag's content end,
    # whether it closed with a `-` strip marker, and whether it closed with a
    # `+` KEEP marker (Jinja2's whitespace-control form that suppresses
    # trim_blocks for that tag).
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
      # The closer-found result at byte index `i`: the content end, dropping a
      # `-` strip marker that sits directly before the closer (one byte), plus
      # the strip and KEEP marker flags.
      found = ->(i : Int32) {
        rs = i > start && p[i - 1] == '-'.ord
        rp = !rs && i > start && p[i - 1] == '+'.ord
        {rs ? i - 1 : i, rs, rp}
      }
      if comment
        i = start
        while i < src_size
          if bytes_match?(p, src_size, i, d, dsize)
            return found.call(i)
          end
          i += 1
        end
        return {nil, false, false}
      end
      i = start
      balance = d0 == '}'.ord
      while i < src_size
        c = p[i]
        if c == '\''.ord || c == '"'.ord
          close = scan_quoted_string(src, i)
          if close
            i = close + 1
          else
            i = src_size
          end
        elsif c == '{'.ord
          depth += 1 if balance
          i += 1
        elsif c == '}'.ord
          if balance && depth > 0
            depth -= 1
            i += 1
          else
            if bytes_match?(p, src_size, i, d, dsize)
              return found.call(i)
            end
            i += 1
          end
        elsif bytes_match?(p, src_size, i, d, dsize)
          return found.call(i)
        else
          i += 1
        end
      end
      {nil, false, false}
    end

    # Byte width of the PCRE2-`\s` character starting at byte offset `i`, or
    # 0 when no whitespace starts there. PCRE2's `\s` under Unicode mode
    # (probed on this build) matches exactly these codepoints: the ASCII
    # control whitespace, plus U+0085, U+00A0, U+1680, U+180E,
    # U+2000..U+200A, U+2028, U+2029, U+202F, U+205F and U+3000.
    # `Char#whitespace?` is *not* equivalent - it omits U+0085 and
    # U+180E - so the set is spelled out as UTF-8 byte sequences to keep
    # strip-marker whitespace identical to `/\A\s+/` while the scan stays
    # byte-oriented (krikri #106), linear on non-ASCII templates.
    private def ws_byte_width(p : UInt8*, n : Int32, i : Int32) : Int32
      b = p[i]
      if (b >= 0x09_u8 && b <= 0x0D_u8) || b == 0x20_u8
        return 1
      elsif b == 0xC2_u8
        return 2 if i + 1 < n && (p[i + 1] == 0x85_u8 || p[i + 1] == 0xA0_u8)
      elsif b == 0xE1_u8
        return 3 if i + 2 < n && ((p[i + 1] == 0x9A_u8 && p[i + 2] == 0x80_u8) ||
                    (p[i + 1] == 0xA0_u8 && p[i + 2] == 0x8E_u8))
      elsif b == 0xE2_u8 && i + 2 < n
        b1 = p[i + 1]
        b2 = p[i + 2]
        if b1 == 0x80_u8
          return 3 if (0x80_u8..0x8A_u8).includes?(b2) ||
                      b2 == 0xA8_u8 || b2 == 0xA9_u8 || b2 == 0xAF_u8
        elsif b1 == 0x81_u8 && b2 == 0x9F_u8
          return 3
        end
      elsif b == 0xE3_u8
        return 3 if i + 2 < n && p[i + 1] == 0x80_u8 && p[i + 2] == 0x80_u8
      end
      0
    end

    # Advances the byte offset `pos` past the run of PCRE2-`\s` whitespace
    # at the head of `src`, scanning bytes in place (krikri #106: the
    # char-index `src[pos]` walk was quadratic on non-ASCII templates).
    # Replaces `src[pos..].match(/\A\s+/)`, whose slice copied the whole
    # remainder of the template on every strip marker.
    private def skip_ws(src : String, pos : Int32) : Int32
      p = src.to_unsafe
      n = src.bytesize
      i = pos
      while i < n
        w = ws_byte_width(p, n, i)
        break if w == 0
        i += w
      end
      i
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
      # Byte offset into `src` (krikri #106): every scan in this loop is
      # byte-oriented, so no char<->byte conversion happens per tag.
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

      while pos < src.bytesize
        found = Lexer.find_next_tag(src, pos, opts)
        if found.nil?
          text = src.byte_slice(pos, src.bytesize - pos)
          out_tokens << Token.new(TokenType::Text, text, line) unless text.empty?
          break
        end
        next_delim, opening = found

        if next_delim > pos
          text = src.byte_slice(pos, next_delim - pos)
          out_tokens << Token.new(TokenType::Text, text, line)
          prev_text_end = next_delim
          line += text.count('\n')
        end

        delim_end = case opening
                    when opts.var_start   then opts.var_end
                    when opts.block_start then opts.block_end
                    else                       opts.comment_end
                    end

        content_start = next_delim + opening.bytesize
        # whitespace control marker directly after the opener: "{%-", "{{-"
        # and "+{%"-style plus markers that disable whitespace control
        left_strip = false
        plus_left = false
        if content_start < src.bytesize
          case src.to_unsafe[content_start]
          when '-'.ord then left_strip = true
          when '+'.ord then plus_left = true
          end
        end
        content_start += 1 if left_strip || plus_left

        # find the closer, skipping string literals and (for "}}" closers)
        # balancing braces so dict literals with "}}" endings work - a
        # COMMENT body is the exception, scanned as plain text
        close_idx, right_strip, plus_right = Lexer.scan_tag_end(src, content_start, delim_end, opening == opts.comment_start)
        unless close_idx
          if opening == opts.comment_start
            # Jinja2 drops a comment opener that ends the template.
            raise KrikriJinja.syntax_error("Missing end of comment tag", line) if content_start < src.bytesize
            strip_text_before(out_tokens) if left_strip && prev_text_end == next_delim
            break
          end
          # Like Jinja2, read the rest as the tag's expression: the lexer or
          # the parser then names what is wrong with it.
          var = opening == opts.var_start
          out_tokens << Token.new(var ? TokenType::VarStart : TokenType::BlockStart, opening, line)
          tokenize_expression(out_tokens, src, line, 0,
            var && opts.verbatim_expression_strings, start: content_start)
          break
        end

        text_count_before = out_tokens.size
        content = src.byte_slice(content_start, close_idx - content_start)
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
            if close_idx + delim_end.bytesize + (right_strip ? 1 : 0) >= src.bytesize
              strip_text_before(out_tokens) if left_strip && prev_text_end == next_delim
              break
            end
            # find the {% endraw %} block: scan block tags until one whose
            # content (ignoring - markers) is exactly "endraw"
            end_idx : Int32? = nil
            end_inner = 0
            end_left_strip = false
            end_right_strip = false
            search_from = close_idx + delim_end.bytesize + (right_strip ? 1 : 0)
            raw_p = src.to_unsafe
            raw_n = src.bytesize
            while idx2 = Lexer.byte_index_of(src, search_from, opts.block_start)
              c2 = idx2 + opts.block_start.bytesize
              l2 = c2 < raw_n && raw_p[c2] == '-'.ord
              c2 += 1 if l2
              if i2 = Lexer.byte_index_of(src, c2, opts.block_end)
                r2 = c2 < i2 && raw_p[i2 - 1] == '-'.ord
                i2_eff = r2 ? i2 - 1 : i2
                if src.byte_slice(c2, i2_eff - c2).strip.gsub(/[-\s]/, "") == "endraw"
                  end_idx = idx2
                  end_inner = i2_eff
                  end_left_strip = l2
                  end_right_strip = r2
                  break
                end
                search_from = idx2 + opts.block_start.bytesize
              else
                break
              end
            end
            unless end_idx
              raise KrikriJinja.syntax_error("Missing end of raw directive", line)
            end
            open_text_start = close_idx + delim_end.bytesize + (right_strip ? 1 : 0)
            end_text_start = end_inner + opts.block_end.bytesize + (end_right_strip ? 1 : 0)
            raw_text = src.byte_slice(open_text_start, end_idx - open_text_start)
            # Raw-specific rules: `{% raw -%}` strips leading raw whitespace
            # and `{%- endraw %}` strips trailing raw whitespace.
            raw_text = raw_text.sub(/\A\s+/, "") if right_strip
            raw_text = raw_text.sub(/\s+\Z/, "") if end_left_strip
            # The shared tail runs before the raw text token exists: its
            # `{%-` strip searches the last text token, which would
            # otherwise be the raw body itself.
            tail = tag_tail(out_tokens, src, next_delim, end_text_start, line, text_count_before,
              trim_ok: !end_right_strip, lstrip_ok: !plus_left,
              left_strip: left_strip, prev_text_end: prev_text_end, strip_after: end_right_strip)
            line = tail[:line]
            after = tail[:after]
            if raw_text.empty?
              prev_text_end = nil
            else
              out_tokens << Token.new(TokenType::Text, raw_text, line)
              prev_text_end = end_idx
            end
            pos = after
            next
          end
          out_tokens << Token.new(TokenType::BlockStart, opts.block_start, line)
          tokenize_expression(out_tokens, content, line, content_start, closer: opts.block_end)
          out_tokens << Token.new(TokenType::BlockEnd, opts.block_end, line + content.count('\n'))
        else
          # comment: drop entirely
        end

        after = right_strip ? close_idx + 1 + delim_end.bytesize : close_idx + delim_end.bytesize
        block_like = opening == opts.block_start || opening == opts.comment_start
        tail = tag_tail(out_tokens, src, next_delim, after, line, text_count_before,
          trim_ok: block_like && !plus_right, lstrip_ok: block_like && !plus_left,
          left_strip: left_strip, prev_text_end: prev_text_end, strip_after: right_strip)
        line = tail[:line]
        after = tail[:after]

        # A tag (or consumed whitespace after one) breaks the adjacency of
        # whatever text token preceded it.
        prev_text_end = nil

        pos = after
      end

      # Jinja2 reports an end-of-template error on the last token's line.
      out_tokens << Token.new(TokenType::Eof, "", out_tokens.last?.try(&.line) || 1)
    end

    # The whitespace rules that follow a tag, in one place (krikri #86): the
    # span line count, trim_blocks, lstrip_blocks, the `{%-` strip and the
    # `-%}` trailing strip. The raw branch reuses this with its endraw's
    # markers: its span runs to the end of `{% endraw %}`, trim_blocks applies
    # to the whole block (an endraw `-%}` standing in for a `+%}` KEEP marker),
    # and endraw's own `-%}` is the trailing strip. The caller sets
    # prev_text_end afterwards; the tail always breaks the adjacency.
    private def tag_tail(out_tokens : Array(Token), src : String, next_delim : Int32,
                         after : Int32, line : Int32, text_count_before : Int32,
                         trim_ok : Bool, lstrip_ok : Bool, left_strip : Bool,
                         prev_text_end : Int32?, strip_after : Bool) : NamedTuple(line: Int32, after: Int32)
      line += count_newlines(src, next_delim, after)

      # trim_blocks: a block tag eats the newline that immediately follows
      # it (var and comment tags do not; comments included per jinja).
      if @options.trim_blocks && trim_ok
        n = src.bytesize
        p = src.to_unsafe
        if after < n && p[after] == '\n'.ord
          after += 1
          line += 1
        elsif after + 1 < n && p[after] == '\r'.ord && p[after + 1] == '\n'.ord
          after += 2
          line += 1
        end
      end

      # lstrip_blocks: strip spaces/tabs from the end of the text token
      # that precedes a block tag, but only up to the line start.
      if @options.lstrip_blocks && lstrip_ok && text_count_before > 0
        idx = text_count_before - 1
        if out_tokens[idx].type == TokenType::Text
          tok = out_tokens[idx]
          nl = tok.value.rindex('\n')
          ws_tail = nl ? tok.value[(nl + 1)..] : tok.value
          if !ws_tail.empty? && ws_tail.matches?(/^[ \t]+$/)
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
      if strip_after
        ws_end = skip_ws(src, after)
        if ws_end > after
          line += count_newlines(src, after, ws_end)
          after = ws_end
        end
      end

      {line: line, after: after}
    end

    # Newlines in a byte range, counted without slicing the template.
    private def count_newlines(src : String, from : Int32, to : Int32) : Int32
      p = src.to_unsafe
      count = 0
      from.upto(to - 1) { |j| count += 1 if p[j] == '\n'.ord }
      count
    end

    private def strip_text_before(out_tokens : Array(Token)) : Nil
      last = out_tokens.last?
      return unless last && last.type == TokenType::Text
      out_tokens[-1] = Token.new(TokenType::Text, last.value.rstrip, last.line)
    end

    # Appends the tokens of `src` from byte `start`; `src` is found at byte
    # `offset` of the template, so a raise at byte `i` of `src` is reported
    # at the char offset of `offset + i` in the whole template.
    # `closer` is the tag's end delimiter when it was found. A `bare`
    # expression has none, but `}}` still ends it, as in Jinja2. The scan
    # runs on byte offsets of `src` (linear on non-ASCII templates); the
    # byte-space `offset` only leaves the scan through the raising
    # `unexpected_char` path, which converts it back to a char offset.
    private def tokenize_expression(toks : Array(Token), src : String, base_line : Int32, offset : Int32,
                                    verbatim_strings : Bool = false, closer : String? = nil, bare : Bool = false,
                                    start : Int32 = 0) : Nil
      # The closing bracket each open one is waiting for.
      brackets = [] of Char
      p = src.to_unsafe
      i = start
      line = base_line
      n = src.bytesize

      # Tracks that the previous token was a `.` operator, so a number
      # directly after it lexes as an integer (Jinja2's float pattern is
      # `(?<!\.)`-anchored). This is what makes `a.0.0` parse as two
      # integer subscripts rather than `a` followed by the float `0.0`.
      prev_was_dot = false

      while i < n
        ch = char_at_byte(src, i)

        if ch == '\n'
          line += 1
          i += 1
          prev_was_dot = false
          next
        end
        if ch.whitespace?
          i += ch.bytesize
          next
        end

        if bare && brackets.empty? && ch == '}' && i + 1 < n && p[i + 1] == '}'.ord
          toks << Token.new(TokenType::VarEnd, "}}", line)
          return
        end

        case ch
        when '(', ')', '[', ']', '{', '}', ',', ':', '.', '%', '~'
          balance_bracket(brackets, ch, line)
          toks << Token.new(TokenType::Op, op_string(ch), line)
          i += 1
          prev_was_dot = ch == '.'
        when '+', '-', '*', '/', '>', '<', '=', '!', '|'
          unexpected_char(ch, char_offset(offset, i), line) if ch == '!' && !(i + 1 < n && p[i + 1] == '='.ord)
          i = read_operator(src, i, toks, line)
          prev_was_dot = false
        when '"', '\''
          if close = Lexer.scan_quoted_string(src, i)
            raw = src.byte_slice(i + 1, close - i - 1)
            value = verbatim_strings ? raw : KrikriJinja.decode_literal(raw, strict: true, line: line)
            end_i = close + 1
            line += count_newlines(src, i, end_i)
            toks << Token.new(TokenType::String, value, line)
            i = end_i
          else
            unexpected_char(ch, char_offset(offset, i), line)
          end
          prev_was_dot = false
        when .number?
          i = read_number(src, i, toks, line, after_dot: prev_was_dot)
          prev_was_dot = false
        when .letter?, '_'
          i = read_ident(src, i, toks, line)
          prev_was_dot = false
        else
          unexpected_char(ch, char_offset(offset, i), line)
        end
      end

      # A tag closed with brackets still open: its "}" is the unexpected one.
      return if brackets.empty? || !closer
      closer.each_char do |char|
        balance_bracket(brackets, char, line)
        toks << Token.new(TokenType::Op, op_string(char), line)
      end
    end

    # Jinja2 reports error positions as char offsets in the whole template;
    # the scanners walk byte offsets, so convert on the raising error path
    # only - the conversion is linear, but an error ends the scan at once.
    # `offset` is the byte offset in the template where `src` starts.
    private def char_offset(offset : Int32, b : Int32) : Int32
      @source.byte_index_to_char_index(offset + b).not_nil!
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

    # The interned string for a single-character operator token: Char#to_s
    # would allocate a fresh String per token.
    private def op_string(ch : Char) : String
      case ch
      when '(' then "("
      when ')' then ")"
      when '[' then "["
      when ']' then "]"
      when '{' then "{"
      when '}' then "}"
      when ',' then ","
      when ':' then ":"
      when '.' then "."
      when '%' then "%"
      when '~' then "~"
      when '+' then "+"
      when '-' then "-"
      when '*' then "*"
      when '/' then "/"
      when '>' then ">"
      when '<' then "<"
      when '=' then "="
      when '!' then "!"
      when '|' then "|"
      else          ch.to_s
      end
    end

    private def read_operator(src, i, toks, line) : Int32
      p = src.to_unsafe
      n = src.bytesize
      a = p[i]
      b = i + 1 < n ? p[i + 1] : 0u8
      if a == '/'.ord && b == '/'.ord
        toks << Token.new(TokenType::Op, "//", line); i + 2
      elsif a == '*'.ord && b == '*'.ord
        toks << Token.new(TokenType::Op, "**", line); i + 2
      elsif a == '='.ord && b == '='.ord
        toks << Token.new(TokenType::Op, "==", line); i + 2
      elsif a == '!'.ord && b == '='.ord
        toks << Token.new(TokenType::Op, "!=", line); i + 2
      elsif a == '>'.ord && b == '='.ord
        toks << Token.new(TokenType::Op, ">=", line); i + 2
      elsif a == '<'.ord && b == '='.ord
        toks << Token.new(TokenType::Op, "<=", line); i + 2
      else
        toks << Token.new(TokenType::Op, op_string(a.unsafe_chr), line)
        i + 1
      end
    end

    private def read_number(src, i, toks, line, after_dot = false) : Int32
      p = src.to_unsafe
      n = src.bytesize
      start = i
      # After a `.` operator the literal is always an integer subscript
      # target, never a float - `a.0.0` is two subscripts, not `a.0.0`
      # the float. The hex/octal/binary forms stay valid there.
      if p[i] == '0'.ord && i + 2 < n && (info = KrikriJinja.radix_info(char_at_byte(src, i + 1))) &&
         info[1].includes?(char_at_byte(src, i + 2))
        digits = info[1]
        i += 2
        while i < n
          ch = char_at_byte(src, i)
          break unless digits.includes?(ch)
          i += ch.bytesize
        end
        # Pass the raw text through untouched: converting here with
        # to_i64 would raise a bare ArgumentError on literals wider than
        # Int64. The parser funnels every int literal through
        # BigIntValue.parse / parse_radix instead.
        toks << Token.new(TokenType::Int, src.byte_slice(start, i - start), line)
        return i
      end
      # One walk records both ends: `run_end` is where digits/underscores
      # stop (what the exponent/fraction checks consult), `valid_end` is the
      # Jinja2-valid integer span (`[1-9](_?\d)*|0(_?0)*`: `01` is two
      # integers, and once the valid span stops - a bad digit or an
      # underscore not followed by one - it never resumes, so `1__0` lexes
      # as `1` plus the name `__0`).
      zero = p[start] == '0'.ord
      i = start + 1
      run_end = i
      valid_end = i
      valid_open = true
      while i < n
        ch = char_at_byte(src, i)
        break unless ch.number? || ch == '_'
        run_end = i + ch.bytesize
        if valid_open
          if ch == '_'
            nxt = i + 1 < n ? char_at_byte(src, i + 1) : '\0'
            if nxt.number? && (!zero || nxt == '0')
              valid_end = i + 1 + nxt.bytesize
            else
              valid_open = false
            end
          elsif !zero || ch == '0'
            valid_end = run_end
          else
            valid_open = false
          end
        end
        i += ch.bytesize
      end
      if !after_dot && (exp = exponent_end(src, run_end))
        toks << Token.new(TokenType::Float, src.byte_slice(start, exp - start), line)
        return exp
      end
      if !after_dot && run_end < n && p[run_end] == '.'.ord && run_end + 1 < n && char_at_byte(src, run_end + 1).number?
        i = run_end + 1
        while i < n
          ch = char_at_byte(src, i)
          break unless ch.number?
          i += ch.bytesize
        end
        # scientific notation: 1e3, 2.5E-2
        i = exponent_end(src, i) || i
        toks << Token.new(TokenType::Float, src.byte_slice(start, i - start), line)
      else
        toks << Token.new(TokenType::Int, src.byte_slice(start, valid_end - start).delete('_'), line)
        i = valid_end
      end
      i
    end

    # End of a valid exponent (`e12`, `E+3`, `e-3`) starting at byte `i`,
    # or nil when no exponent follows.
    private def exponent_end(src : String, i : Int32) : Int32?
      p = src.to_unsafe
      n = src.bytesize
      return unless i < n && (p[i] == 'e'.ord || p[i] == 'E'.ord)
      j = i + 1
      j += 1 if j < n && (p[j] == '+'.ord || p[j] == '-'.ord)
      return unless j < n && char_at_byte(src, j).number?
      while j < n
        ch = char_at_byte(src, j)
        break unless ch.number?
        j += ch.bytesize
      end
      j
    end

    private def read_ident(src, i, toks, line) : Int32
      start = i
      n = src.bytesize
      while i < n
        ch = char_at_byte(src, i)
        break unless Lexer.id_cont?(ch)
        i += ch.bytesize
      end
      toks << Token.new(TokenType::Ident, src.byte_slice(start, i - start), line)
      i
    end
  end
end
