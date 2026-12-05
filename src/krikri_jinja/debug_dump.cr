module KrikriJinja
  # Renders the `{% debug %}` payload in the shape Python's pprint gives it:
  # a dict with the `context` variables, the `filters` and the `tests` the
  # template can use. A container stays on one line when it fits the 80-column
  # width; otherwise it breaks one entry per line, with continuation lines
  # aligned just past the opening bracket.
  #
  # Real Jinja2 dumps the same three keys, but its bytes are never reproducible
  # (callables print as `<function lipsum at 0x7f...>`, and the filter/test
  # lists are its own inventory), so this dump is deterministic instead of
  # byte-identical: value reprs follow Python's rules, callables print as
  # `<callable name>`.
  module DebugDump
    WIDTH = 80

    abstract class Entry
      abstract def flat : String
    end

    class Scalar < Entry
      getter text : String

      def initialize(@text : String)
      end

      def flat : String
        @text
      end
    end

    class Sequence < Entry
      getter items : Array(Entry)
      getter open_char : String
      getter close_char : String

      def initialize(@items : Array(Entry), @open_char : String, @close_char : String)
      end

      def flat : String
        return @open_char + @close_char if @items.empty?
        body = @items.map(&.flat).join(", ")
        body += "," if singleton_tuple?
        @open_char + body + @close_char
      end

      # A one-item tuple needs its comma even when the line breaks.
      def singleton_tuple? : Bool
        @open_char == "(" && @items.size == 1
      end
    end

    class Mapping < Entry
      getter entries : Array(Tuple(String, Entry))

      def initialize(@entries : Array(Tuple(String, Entry)))
      end

      def flat : String
        return "{}" if @entries.empty?
        "{" + @entries.map { |(key, value)| "#{key}: #{value.flat}" }.join(", ") + "}"
      end
    end

    # `variables` is the context a template sees, already flattened across
    # scopes; filter and test names arrive sorted.
    def self.render(variables : Hash(String, AnyValue), filters : Array(String), tests : Array(String)) : String
      payload = Mapping.new([
        {"'context'", mapping_entry(variables)},
        {"'filters'", string_list(filters)},
        {"'tests'", string_list(tests)},
      ] of Tuple(String, Entry))
      format(payload, 0)
    end

    private def self.string_list(names : Array(String)) : Entry
      Sequence.new(names.map { |name| Scalar.new(KrikriJinja.py_repr_string(name)).as(Entry) }, "[", "]")
    end

    private def self.mapping_entry(variables : Hash(String, AnyValue)) : Entry
      entries = variables.map { |key, value| {KrikriJinja.decode_key(key), key, value} }
      entries.sort! do |a, b|
        begin
          KrikriJinja.compare_values(a[0], b[0])
        rescue TemplateError
          # Unorderable mixes (Python's TypeError): pprint falls back to a
          # type-then-repr ordering; repr text is close enough here.
          KrikriJinja.stringify_repr(a[0]) <=> KrikriJinja.stringify_repr(b[0])
        end
      end
      Mapping.new(entries.map { |(_decoded, key, value)| {KrikriJinja.dict_key_repr(key), entry_for(value)} })
    end

    private def self.entry_for(value : AnyValue) : Entry
      case raw = value.raw
      when Array
        Sequence.new(raw.map { |item| entry_for(item) }, "[", "]")
      when TupleValue
        Sequence.new(raw.items.map { |item| entry_for(item) }, "(", ")")
      when Hash
        mapping_entry(raw)
      else
        Scalar.new(KrikriJinja.stringify_repr(value))
      end
    end

    # `reserve` is room the caller still needs on the last line of this entry:
    # a separating comma, a closing bracket, both.
    private def self.format(entry : Entry, col : Int32, reserve : Int32 = 0) : String
      return entry.flat if col + entry.flat.size + reserve <= WIDTH
      case entry
      when Mapping
        indent = col + 1
        last = entry.entries.size - 1
        body = String.build do |io|
          entry.entries.each_with_index do |(key, value), i|
            if i > 0
              io << ",\n" << " " * indent
            end
            io << key << ": "
            io << format(value, indent + key.size + 2, i == last ? reserve + 1 : 1)
          end
        end
        "{" + body + "}"
      when Sequence
        indent = col + 1
        last = entry.items.size - 1
        body = String.build do |io|
          if entry.items.all?(&.is_a?(Scalar))
            # pprint packs as many short items per line as the width allows.
            column = indent
            entry.items.each_with_index do |item, i|
              text = item.flat
              needed = 2 + text.size + (i == last ? reserve + 1 : 1)
              if i == 0
                io << text
                column += text.size
              elsif column + needed <= WIDTH
                io << ", " << text
                column += 2 + text.size
              else
                io << ",\n" << " " * indent << text
                column = indent + text.size
              end
            end
          else
            entry.items.each_with_index do |item, i|
              unless i == 0
                io << ",\n" << " " * indent
              end
              io << format(item, indent, i == last ? reserve + 1 : 1)
            end
          end
        end
        entry.open_char + body + (entry.singleton_tuple? ? "," : "") + entry.close_char
      else
        entry.flat
      end
    end
  end
end
