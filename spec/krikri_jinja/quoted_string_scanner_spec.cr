require "../spec_helper"

# The lexer used to carry four hand-rolled quoted-string scanners that
# disagreed on byte- vs char-level indexing (krikri #68); they now share
# Lexer.scan_quoted_string. These cases pin the behaviour each call site
# relied on: the tag-end scan skipping strings that contain the closer,
# escaped quotes not ending literals, and multibyte literals staying whole.
describe "KrikriJinja quoted-string scanning" do
  it "skips a tag string that contains the closer" do
    assert_equal("Y", KrikriJinja.render(%({% if x == "}" %}Y{% endif %}), {"x" => "}"}))
    assert_equal("%}", KrikriJinja.render(%({% set a = "%}" %}{{ a }})))
  end

  it "does not let an escaped quote end the literal" do
    assert_equal(%(say "hi"), KrikriJinja.render(%q({% set a = "say \"hi\"" %}{{ a }})))
  end

  it "scans multibyte literals by character, not by byte" do
    assert_equal("café", KrikriJinja.render(%({% if x == "café" %}{{ x }}{% endif %}), {"x" => "café"}))
    assert_equal("é", KrikriJinja.render(%({{ "é" }})))
  end

  it "keeps a backslash pair before a multibyte character intact" do
    assert_equal("x\\é", KrikriJinja.render(%q({% set a = "x\\é" %}{{ a }})))
  end

  it "reports an unclosed string literal as a syntax error" do
    assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(%({{ "abc }})) }
  end

  it "keeps expression escapes verbatim under Ansible-style options" do
    opts = KrikriJinja::LexerOptions.new(verbatim_expression_strings: true)
    engine = KrikriJinja::Engine.new(nil, {} of String => KrikriJinja::AnyV, opts)
    assert_equal("a\\\\b", engine.render_string(%q({{ "a\\b" }}), KrikriJinja.context({} of String => String)))
    assert_equal("a\\b", KrikriJinja.render(%q({{ "a\\b" }})))
  end
end
