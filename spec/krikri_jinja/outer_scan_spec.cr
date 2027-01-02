require "../spec_helper"

# krikri #106: the outer template scan (find_next_tag, scan_tag_end,
# skip_ws) carries byte offsets end to end, so multibyte text and many tags
# no longer cost a char<->byte conversion per step. Character-based error
# positions, the full PCRE2 Unicode whitespace set and line accounting stay.
describe "linear outer scan" do
  it "renders many tags over multibyte text" do
    tpl = "{% for i in range(400) %}é{% if i %}{{ i }}é{% endif %}{% endfor %}ü"
    expected = String.build do |io|
      io << "é"
      1.upto(399) { |i| io << "é#{i}é" }
      io << "ü"
    end
    assert_equal(expected, KrikriJinja.render(tpl))
  end

  it "strips the whole PCRE2 unicode whitespace set after a right-strip marker" do
    # U+180E is in PCRE2's Unicode \s but not Python's re \s - the engine
    # keeps the PCRE2 set (krikri #89); the differential case carrying it is
    # marked expected_divergence in gen_cases.py.
    ws = "\u0085\u00a0\u1680\u180e\u2000\u2007\u200a\u2028\u2029\u202f\u205f\u3000 \t\r\n"
    assert_equal("x", KrikriJinja.render("{% if true -%}#{ws}x{% endif %}"))
  end

  it "reports char offsets in errors after multibyte text" do
    tpl = "é" * 50 + "\n{{ $ }}"
    err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(tpl) }
    assert_equal({KrikriJinja::ErrorKind::Syntax, {2, "unexpected char '$' at 54"}},
      {err.kind, {err.line, err.raw_message}})
  end

  it "keeps the scan linear on a large multibyte template" do
    tpl = String.build do |io|
      12000.times { io << "héllo wörld {{ value }}ü " }
    end
    elapsed = Time.measure { KrikriJinja::Lexer.new(tpl).tokens }
    assert elapsed < 5.seconds,
      "outer scan took #{elapsed.total_milliseconds}ms on a #{tpl.bytesize}-byte template"
  end
end
