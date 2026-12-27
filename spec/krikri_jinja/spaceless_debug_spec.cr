require "../spec_helper"
require "../../src/krikri_jinja"

describe "{% spaceless %}" do
  it "removes the whitespace between adjacent tags" do
    assert_equal("<div><p>a</p><span>b</span></div>",
      KrikriJinja.render("{% spaceless %}<div>  <p>a</p>\n\n  <span>b</span>  </div>{% endspaceless %}"))
  end

  it "leaves whitespace inside text and inside a tag alone" do
    assert_equal("<div>  a b  </div>", KrikriJinja.render("{% spaceless %}<div>  a b  </div>{% endspaceless %}"))
    assert_equal("<div class=\"a  b\"><p></p></div>",
      KrikriJinja.render(%({% spaceless %}<div class="a  b"> <p></p> </div>{% endspaceless %})))
  end

  it "leaves the whitespace outside the block alone" do
    assert_equal("a <b>x</b> c", KrikriJinja.render("a{% spaceless %} <b>x</b> {% endspaceless %}c"))
  end

  it "collapses around output that renders a closing angle bracket" do
    assert_equal("<div> ><p></p></div>",
      KrikriJinja.render("{% spaceless %}<div> {{ '>' }} <p></p> </div>{% endspaceless %}"))
  end

  it "honours whitespace-control markers on its own tags" do
    assert_equal("x<div><p>a</p></div>", KrikriJinja.render("x\n  {%- spaceless -%}\n<div> <p>a</p> </div>{%- endspaceless -%}\n  "))
  end

  it "spaces collapse after autoescaping, not before" do
    engine = KrikriJinja::Engine.new(nil, autoescape: true)
    assert_equal("<div> &lt;i&gt; <p></p></div>",
      engine.render_string("{% spaceless %}<div> {{ x }} <p></p> </div>{% endspaceless %}", KrikriJinja.context({"x" => "<i>"})))
  end

  it "nests" do
    assert_equal("<a><b><c></c></b></a>",
      KrikriJinja.render("{% spaceless %}<a> {% spaceless %} <b> <c></c> </b> {% endspaceless %} </a>{% endspaceless %}"))
  end

  it "reports an unclosed block" do
    assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{% spaceless %}<div></div>") }
  end
end

describe "{% debug %}" do
  it "dumps the context, the filters and the tests" do
    dump = KrikriJinja.render("{% debug %}", {"name" => "world", "n" => 3, "items" => [1, 2]})
    assert(dump.starts_with?("{'context': {"), dump)
    assert(dump.includes?("'items': [1, 2]"), dump)
    assert(dump.includes?("'n': 3"), dump)
    assert(dump.includes?("'name': 'world'"), dump)
    assert(dump.includes?("'filters': ["), dump)
    assert(dump.includes?("'tests': ["), dump)
    assert(dump.includes?("'upper'"), dump)
    assert(dump.includes?("'defined'"), dump)
  end

  it "wraps every line at 80 columns" do
    dump = KrikriJinja.render("{% debug %}")
    dump.each_line { |line| assert(line.size <= 80, "#{line.size}: #{line}") }
  end

  it "is deterministic" do
    # Not the shared default engine: another spec may be adding globals to it.
    engine = KrikriJinja::Engine.new
    vars = {"a" => KrikriJinja::AnyValue.new(1_i64)}
    assert_equal(engine.render_string("{% debug %}", vars), engine.render_string("{% debug %}", vars))
  end

  it "orders mapping keys the way Python does" do
    dump = KrikriJinja.render("{% set d = {10: 'b', 2: 'a'} %}{% debug %}")
    assert(dump.includes?("'d': {2: 'a', 10: 'b'}"), dump)
  end

  it "keeps the comma of a one-item tuple that breaks across lines" do
    items = (1..30).map { |i| KrikriJinja::AnyValue.new(i.to_i64) }
    tuple = KrikriJinja::AnyValue.new(KrikriJinja::TupleValue.new([KrikriJinja::AnyValue.new(items)]))
    dump = KrikriJinja::DebugDump.render({"t" => tuple}, [] of String, [] of String)
    assert(dump.includes?("],)"), dump)
    dump.each_line { |line| assert(line.size <= 80, "#{line.size}: #{line}") }
  end

  it "keeps engine-internal bindings out of the dump" do
    dump = KrikriJinja.render("{% filter lower %}{% debug %}{% endfilter %}")
    refute(dump.includes?("__"))
  end

  it "escapes the dump when autoescaping" do
    dump = KrikriJinja::Engine.new(nil, autoescape: true).render_string("{% debug %}", KrikriJinja.context({"x" => 1}))
    assert(dump.starts_with?("{&#39;context&#39;: {"), dump)
  end
end
