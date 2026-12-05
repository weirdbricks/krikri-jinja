require "../spec_helper"
require "../../src/krikri_jinja"

describe "{% trans %}" do
  it "renders the body when no translations are installed" do
    assert_equal("Hello", KrikriJinja.render("{% trans %}Hello{% endtrans %}"))
    assert_equal("", KrikriJinja.render("{% trans %}{% endtrans %}"))
  end

  it "substitutes variables bound in the tag" do
    assert_equal("Hi bob!", KrikriJinja.render("{% trans user=u %}Hi {{ user }}!{% endtrans %}", {"u" => "bob"}))
  end

  it "substitutes names the surrounding context provides" do
    assert_equal("Hi bob!", KrikriJinja.render("{% trans %}Hi {{ u }}!{% endtrans %}", {"u" => "bob"}))
  end

  it "binds a bare name from the surrounding context" do
    assert_equal("Hi bob!", KrikriJinja.render("{% trans u %}Hi {{ u }}!{% endtrans %}", {"u" => "bob"}))
  end

  it "binds more than one expression" do
    assert_equal("This is Dune by Herbert",
      KrikriJinja.render("{% trans b=book, a=author %}This is {{ b }} by {{ a }}{% endtrans %}",
        {"book" => "Dune", "author" => "Herbert"}))
  end

  it "evaluates bindings in the surrounding scope, not against each other" do
    assert_equal("19", KrikriJinja.render("{% trans a=1, b=a %}{{ a }}{{ b }}{% endtrans %}", {"a" => 9}))
  end

  it "renders a substitution as empty when it is undefined" do
    assert_equal("a ", KrikriJinja.render("{% trans %}a {{ missing }}{% endtrans %}"))
  end

  it "accepts a pgettext context string" do
    assert_equal("apple", KrikriJinja.render(%({% trans 'fruit' %}apple{% endtrans %})))
  end

  it "treats a modifier name followed by = as an ordinary binding" do
    assert_equal("7", KrikriJinja.render("{% trans trimmed=x %}{{ trimmed }}{% endtrans %}", {"x" => 7}))
    assert_equal("\n  a  \n", KrikriJinja.render("{% trans notrimmed=x %}\n  a  \n{% endtrans %}", {"x" => 7}))
    assert_equal("S", KrikriJinja.render(%({% trans 'fruit' trimmed=x %}S{% endtrans %})))
  end

  it "leaves percent signs alone" do
    assert_equal("100%% sure", KrikriJinja.render("{% trans %}100%% sure{% endtrans %}"))
    assert_equal("100%%1", KrikriJinja.render("{% trans c=1 %}100%%{{ c }}{% endtrans %}"))
  end

  it "escapes substitutions under autoescape" do
    engine = KrikriJinja::Engine.new(nil, autoescape: true)
    assert_equal("hi &lt;b&gt;",
      engine.render_string("{% trans x=v %}hi {{ x }}{% endtrans %}", KrikriJinja.context({"v" => "<b>"})))
  end

  it "sees loop variables from the surrounding template" do
    assert_equal("n=1n=2", KrikriJinja.render("{% for i in [1, 2] %}{% trans %}n={{ i }}{% endtrans %}{% endfor %}"))
  end

  describe "{% pluralize %}" do
    it "renders the singular form only for a count of 1" do
      plural = "{% trans count=n %}one{% pluralize %}many{% endtrans %}"
      assert_equal("one", KrikriJinja.render(plural, {"n" => 1}))
      assert_equal("one", KrikriJinja.render(plural, {"n" => 1.0}))
      assert_equal("one", KrikriJinja.render(plural, {"n" => true}))
      assert_equal("many", KrikriJinja.render(plural, {"n" => 5}))
      assert_equal("many", KrikriJinja.render(plural, {"n" => 0}))
      assert_equal("many", KrikriJinja.render(plural, {"n" => "1"}))
      assert_equal("many", KrikriJinja.render(plural))
    end

    it "defaults the count to the tag's first variable" do
      assert_equal("many", KrikriJinja.render("{% trans a=2 %}one {{ b }}{% pluralize %}many{% endtrans %}", {"b" => 1}))
      assert_equal("one 2", KrikriJinja.render("{% trans a=1 %}one {{ b }}{% pluralize %}many{% endtrans %}", {"b" => 2}))
    end

    it "takes an explicit count variable over the first one" do
      assert_equal("one", KrikriJinja.render("{% trans a=2, n=1 %}one{% pluralize n %}many{% endtrans %}"))
      assert_equal("many", KrikriJinja.render("{% trans a=1, n=2 %}one{% pluralize n %}many{% endtrans %}"))
    end

    it "computes the count from a filter argument" do
      plural = "{% trans count=n | length %}one{% pluralize %}many{% endtrans %}"
      assert_equal("one", KrikriJinja.render(plural, {"n" => [1]}))
      assert_equal("many", KrikriJinja.render(plural, {"n" => [1, 2]}))
    end
  end

  describe "whitespace" do
    it "keeps linebreaks by default" do
      assert_equal("a\nb", KrikriJinja.render("{% trans %}a\nb{% endtrans %}"))
    end

    it "collapses linebreaks and their surrounding whitespace when trimmed" do
      assert_equal("This is Dune. You should read it!",
        KrikriJinja.render("{% trans trimmed %}\n    This is {{ w }}.\n    You should read it!\n{% endtrans %}",
          {"w" => "Dune"}))
    end

    it "keeps the whitespace inside a substituted value when trimmed" do
      assert_equal("a x\ny b", KrikriJinja.render("{% trans trimmed %}\n  a {{ w }} b\n{% endtrans %}", {"w" => "x\ny"}))
    end

    it "strips leading and trailing whitespace when trimmed" do
      assert_equal("S", KrikriJinja.render("{% trans trimmed count=1 %}  S  {% pluralize %}  P  {% endtrans %}"))
    end

    it "keeps whitespace when notrimmed" do
      assert_equal("\n    a\n", KrikriJinja.render("{% trans notrimmed %}\n    a\n{% endtrans %}"))
    end

    it "composes with the trim markers on its own tags" do
      assert_equal("x a y", KrikriJinja.render("x\n  {%- trans %} a {% endtrans -%}\n  y"))
    end

    it "trims every block when the engine enables the policy" do
      engine = KrikriJinja::Engine.new
      engine.i18n_trimmed = true
      assert_equal("a b", engine.render_string("{% trans %}\n  a\n  b\n{% endtrans %}"))
      assert_equal("a", engine.render_string("{% trans %}  a  {% endtrans %}"))
      assert_equal("a b", engine.render_string("{% trans trimmed %}\n  a\n  b\n{% endtrans %}"))
    end

    it "keeps whitespace for a notrimmed block even when the policy is on" do
      engine = KrikriJinja::Engine.new
      engine.i18n_trimmed = true
      assert_equal("\n  a\n  b\n", engine.render_string("{% trans notrimmed %}\n  a\n  b\n{% endtrans %}"))
    end

    it "trims across comments and raw blocks in the body" do
      assert_equal("a b", KrikriJinja.render("{% trans trimmed %}a {# c #}\n b{% endtrans %}"))
      assert_equal("a", KrikriJinja.render("{% trans trimmed %}{% raw %} {% endraw %} a {% endtrans %}"))
      assert_equal("a", KrikriJinja.render("{% trans trimmed %} a {% raw %} {% endraw %}{% endtrans %}"))
      assert_equal("p p",
        KrikriJinja.render("{% trans trimmed n=2 %} s {# c #}\n s {% pluralize %} p {# c #}\n p {% endtrans %}"))
    end

    it "reads only the first whitespace modifier" do
      engine = KrikriJinja::Engine.new
      engine.i18n_trimmed = true
      assert_equal("a", engine.render_string("{% trans trimmed notrimmed %}  a  {% endtrans %}"))
      off = KrikriJinja::Engine.new
      assert_equal("  a  ", off.render_string("{% trans notrimmed trimmed %}  a  {% endtrans %}"))
    end
  end

  describe "finalize" do
    it "runs once over the whole message, not over each substitution" do
      assert_equal("[<b>hi a</b>]", wrap_engine.render_string("[{% trans %}hi {{ x }}{% endtrans %}]",
        KrikriJinja.context({"x" => "a"})))
      assert_equal("[<b>hi</b>]", wrap_engine.render_string("[{% trans %}hi{% endtrans %}]"))
      assert_equal("<b>b 2</b>",
        wrap_engine.render_string("{% trans %}a {{ x }}{% pluralize %}b {{ x }}{% endtrans %}",
          KrikriJinja.context({"x" => 2})))
    end

    it "escapes the finalized message under autoescape" do
      assert_equal("[&lt;b&gt;hi &amp;lt;i&amp;gt;&lt;/b&gt;]",
        autoescaping_wrap_engine.render_string("[{% trans %}hi {{ x }}{% endtrans %}]",
          KrikriJinja.context({"x" => "<i>"})))
      assert_equal("[<b>hi &lt;i&gt;</b>]", markup_wrap_engine.render_string("[{% trans %}hi {{ x }}{% endtrans %}]",
        KrikriJinja.context({"x" => "<i>"})))
    end

    it "leaves the message alone when the engine has no finalize" do
      engine = KrikriJinja::Engine.new(nil, autoescape: true)
      assert_equal("[hi &lt;i&gt;]", engine.render_string("[{% trans %}hi {{ x }}{% endtrans %}]",
        KrikriJinja.context({"x" => "<i>"})))
      assert_equal("[<i>&lt;</i>]", engine.render_string("[{% trans %}<i>{{ x }}</i>{% endtrans %}]",
        KrikriJinja.context({"x" => "<"})))
    end
  end

  describe "errors" do
    it "rejects statements inside the block" do
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{% trans %}a {% if x %}y{% endif %}{% endtrans %}") }
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{% trans %}{% trans %}a{% endtrans %}{% endtrans %}") }
    end

    it "rejects anything but a name in a substitution" do
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{% trans %}a {{ b.c }}{% endtrans %}") }
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{% trans %}a {{ b | upper }}{% endtrans %}") }
    end

    it "reports an unclosed block" do
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{% trans %}a") }
    end

    it "rejects pluralize without any variable to count" do
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{% trans %}a{% pluralize %}b{% endtrans %}") }
    end

    it "rejects an unknown pluralize variable" do
      assert_raises(KrikriJinja::TemplateError) do
        KrikriJinja.render("{% trans b=1 %}a{% pluralize nope %}b{% endtrans %}")
      end
    end

    it "rejects a second pluralize section" do
      assert_raises(KrikriJinja::TemplateError) do
        KrikriJinja.render("{% trans b=1 %}a{% pluralize %}b{% pluralize %}c{% endtrans %}")
      end
    end

    it "rejects a variable defined twice" do
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{% trans a=1, a=2 %}{{ a }}{% endtrans %}") }
    end

    it "rejects pluralize and endtrans outside a trans block" do
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{% endtrans %}") }
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{% pluralize %}") }
    end
  end
end

private def wrap_engine : KrikriJinja::Engine
  engine = KrikriJinja::Engine.new
  engine.finalize = ->(value : KrikriJinja::AnyValue) { KrikriJinja::AnyValue.new("<b>#{value.raw}</b>") }
  engine
end

private def autoescaping_wrap_engine : KrikriJinja::Engine
  engine = KrikriJinja::Engine.new(nil, autoescape: true)
  engine.finalize = ->(value : KrikriJinja::AnyValue) { KrikriJinja::AnyValue.new("<b>#{value.raw}</b>") }
  engine
end

private def markup_wrap_engine : KrikriJinja::Engine
  engine = KrikriJinja::Engine.new(nil, autoescape: true)
  engine.finalize = ->(value : KrikriJinja::AnyValue) do
    KrikriJinja::AnyValue.new(KrikriJinja::Markup.new("<b>#{value.raw}</b>"))
  end
  engine
end
