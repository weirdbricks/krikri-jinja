require "../spec_helper"
require "../../src/krikri_jinja"

# The literal-escape hook (krikri #3855) is process-wide mutable state
# like the default engine's registrations, so its specs serialize.
LITERAL_ESCAPE_MUTEX = Mutex.new

describe "KrikriJinja literal escape hook" do
  it "defaults to identity decoding" do
    LITERAL_ESCAPE_MUTEX.synchronize do
      KrikriJinja.literal_escape = nil
      assert_equal("\u{0}x", KrikriJinja.decode_literal("\\x00x"))
    end
  end

  it "applies the host hook to decode_literal" do
    LITERAL_ESCAPE_MUTEX.synchronize do
      KrikriJinja.literal_escape = ->(text : String) { text.gsub('\u{0}', "NUL>") }
      assert_equal("NUL>x", KrikriJinja.decode_literal("\\x00x"))
    end
  ensure
    KrikriJinja.literal_escape = nil
  end

  it "escapes string literals in rendered templates when a hook is set" do
    LITERAL_ESCAPE_MUTEX.synchronize do
      KrikriJinja.literal_escape = ->(text : String) { text.gsub('\u{0}', "NUL>") }
      # Unhooked, "\x00x" is 2 chars; hooked, the literal decodes to
      # "NUL>x" (5 chars) - the lexer path applies the hook.
      assert_equal("5", KrikriJinja.render(%({{ "\x00x" | length }})))
    end
  ensure
    KrikriJinja.literal_escape = nil
  end
end
