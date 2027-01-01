module KrikriJinja
  # Python-compatible lexical/value helpers shared by the engine and by host
  # filters registered on it.  Keeping one implementation here stops the host
  # (krikri-playbook) from growing a second, subtly different copy of Python's
  # string-literal, regex, float or sequence semantics.

  # Decode Python/Jinja backslash escapes in a string literal's body.
  #
  # *strict* is the lexer's mode: malformed \x/\u/\U/\N escapes raise a
  # template syntax error at *line*, a backslash-newline joins lines, and
  # octal escapes decode like Python source literals.  The lenient mode is
  # for host-side parsing of already-tokenized expression text: malformed
  # escapes keep their backslash and letter, octal escapes stay literal
  # (regex replacement templates rely on `\1` surviving), and only the
  # escapes the shared decoder knows are rewritten.
  #
  # *combine_surrogates* folds a JSON-style \uD800-\uDBFF followed by a
  # \uDC00-\uDFFF pair into one astral codepoint (the host's serialized
  # filter arguments need that); the lexer keeps Python source semantics
  # where the two code units remain separate.
  def self.decode_string_escapes(text : String, *, strict : Bool = true, line : Int32 = 0, # ameba:disable Metrics/CyclomaticComplexity
                                 combine_surrogates : Bool = false) : String
    String.build do |io|
      i = 0
      while i < text.size
        if text[i] == '\\' && i + 1 < text.size
          escape = text[i + 1]
          case escape
          when '\n'
            if strict
              i += 2
            else
              io << '\\' << escape
              i += 2
            end
          when '\\' then io << '\\'; i += 2
          when '\'' then io << '\''; i += 2
          when '"'  then io << '"'; i += 2
          when 'a'  then io << '\a'; i += 2
          when 'b'  then io << '\b'; i += 2
          when 'f'  then io << '\f'; i += 2
          when 'n'  then io << '\n'; i += 2
          when 'r'  then io << '\r'; i += 2
          when 't'  then io << '\t'; i += 2
          when 'v'  then io << '\v'; i += 2
          when 'x'
            if (digits = text[i + 2, 2]?) && digits.size == 2 && digits.each_char.all?(&.hex?)
              io << digits.to_i(16).unsafe_chr
              i += 4
            elsif strict
              raise KrikriJinja.syntax_error("truncated \\xXX escape", line)
            else
              io << '\\' << escape
              i += 2
            end
          when 'u', 'U'
            count = escape == 'u' ? 4 : 8
            digits = text[i + 2, count]?
            if digits && digits.size == count && digits.each_char.all?(&.hex?)
              code = digits.to_u32(16)
              if strict && code > Char::MAX_CODEPOINT
                raise KrikriJinja.syntax_error("illegal Unicode character", line)
              end
              i += 2 + count
              if combine_surrogates && escape == 'u' && code >= 0xD800 && code <= 0xDBFF &&
                 text[i]? == '\\' && text[i + 1]? == 'u'
                if (low_digits = text[i + 2, 4]?) && low_digits.size == 4 && low_digits.each_char.all?(&.hex?)
                  low = low_digits.to_i(16)
                  if low >= 0xDC00 && low <= 0xDFFF
                    code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                    i += 6
                  end
                end
              end
              io << code.to_i32.unsafe_chr if code <= Char::MAX_CODEPOINT
            elsif strict
              form = escape == 'u' ? "\\uXXXX" : "\\UXXXXXXXX"
              raise KrikriJinja.syntax_error("truncated #{form} escape", line)
            else
              io << '\\' << escape
              i += 2
            end
          when 'N'
            if strict
              unless text[i + 2]? == '{' && (close = text.index('}', i + 3)) && close > i + 3
                raise KrikriJinja.syntax_error("malformed \\N character escape", line)
              end
              io << "\\N"
            else
              io << '\\' << escape
            end
            i += 2
          when '0'..'7'
            if strict
              code = 0
              stop = Math.min(i + 4, text.size)
              while i + 1 < stop && '0' <= text[i + 1] <= '7'
                code = code * 8 + text[i + 1].to_i
                i += 1
              end
              io << code.unsafe_chr
              i += 1
            else
              io << '\\' << escape
              i += 2
            end
          else
            io << '\\' << escape
            i += 2
          end
        else
          io << text[i]
          i += 1
        end
      end
    end
  end

  # Optional host hook applied to every decoded string literal (krikri
  # #3855): the host's ingress escapes user-content characters, so dict
  # keys and values carry wire-escaped marker tokens - a template literal
  # like '\x00' must decode to the same escaped form to match them. Hosts
  # set this once at initialization, but nothing enforces that, so the
  # reference is Mutex-guarded (krikri #36) and safe to replace even while
  # renders run under -Dpreview_mt; the default (nil) is identity, keeping
  # standalone engine behavior unchanged.
  @@literal_escape : Proc(String, String)?
  @@literal_escape_mutex = Mutex.new

  def self.literal_escape=(hook : Proc(String, String)?)
    @@literal_escape_mutex.synchronize do
      @@literal_escape = hook
    end
  end

  # Decodes a template string literal: Python escapes first, then the
  # optional host hook. Only the lexer's literal paths use this; callers
  # decoding host-provided text must keep using decode_string_escapes.
  def self.decode_literal(text : String, *, strict : Bool = true, line : Int32 = 0) : String
    decoded = decode_string_escapes(text, strict: strict, line: line)
    hook = @@literal_escape_mutex.synchronize { @@literal_escape }
    hook ? hook.call(decoded) : decoded
  end

  # Python's re accepts \uXXXX / \UXXXXXXXX escapes in a str pattern while
  # PCRE2 rejects \u; translate them to PCRE2's \x{...} spelling, leaving
  # escaped backslashes (`\\u...`) untouched so a literal backslash + u still
  # matches.
  def self.python_regex_pattern(pattern : String) : String
    return pattern unless pattern.includes?("\\u") || pattern.includes?("\\U")
    chars = pattern.chars
    String.build do |io|
      i = 0
      while i < chars.size
        char = chars[i]
        if char == '\\' && i + 1 < chars.size
          next_char = chars[i + 1]
          if next_char == '\\'
            io << "\\\\"
            i += 2
          elsif next_char == 'u' && (digits = chars[i + 2, 4]?) && digits.size == 4 && digits.all?(&.hex?)
            io << "\\x{" << digits.join << "}"
            i += 6
          elsif next_char == 'U' && (digits = chars[i + 2, 8]?) && digits.size == 8 && digits.all?(&.hex?)
            io << "\\x{" << digits.join << "}"
            i += 10
          else
            io << char << next_char
            i += 2
          end
        else
          io << char
          i += 1
        end
      end
    end
  end

  # Python's float(str) parsing, including PEP 515 underscores between digits
  # (`1_000` -> 1000.0) and Python's inf/nan spellings.  Underscores anywhere
  # else (leading, trailing, doubled or next to `.`/`e`) make the string
  # invalid, matching Python.
  def self.parse_python_float(text : String) : Float64?
    stripped = text.strip
    return if stripped.empty?
    if stripped.includes?('_')
      chars = stripped.chars
      cleaned = String.build do |io|
        chars.each_with_index do |char, index|
          if char == '_'
            return if index == 0 || index + 1 >= chars.size
            prev = chars[index - 1]
            nxt = chars[index + 1]
            return unless '0' <= prev <= '9' && '0' <= nxt <= '9'
          else
            io << char
          end
        end
      end
      stripped = cleaned
    end
    stripped.to_f64?
  end

  # Python's str.islower()/str.isupper(): at least one cased character must
  # exist and every cased character must be lower/upper case.  Cased covers
  # the Unicode Lu, Ll and Lt categories, so a titlecase character counts as
  # cased but is neither lower nor upper.  The `is lower`/`is upper` tests and
  # the str methods share these so the two can never disagree.
  def self.py_is_lower?(s : String) : Bool
    has_cased = false
    s.each_char do |c|
      next unless cased_char?(c)
      has_cased = true
      return false unless c.lowercase?
    end
    has_cased
  end

  def self.py_is_upper?(s : String) : Bool
    has_cased = false
    s.each_char do |c|
      next unless cased_char?(c)
      has_cased = true
      return false unless c.uppercase?
    end
    has_cased
  end

  # Whether a character has a case at all (Unicode Lu, Ll or Lt).
  def self.cased_char?(c : Char) : Bool
    c.uppercase? || c.lowercase? || c.titlecase?
  end
end
