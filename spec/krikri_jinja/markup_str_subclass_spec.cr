require "../spec_helper"
require "../../src/krikri_jinja"

# markupsafe.Markup is a str subclass, so str methods, indexing, slicing and
# concatenation/multiplication work on it, with Markup's escaping and return
# types. Expected outputs were verified against Jinja2 3.1.6 / markupsafe 2.1.5.
private def markup_autoescape_render(source : String) : String
  engine = KrikriJinja::Engine.new(nil, {} of String => KrikriJinja::AnyV,
    KrikriJinja::LexerOptions.new, true)
  engine.render_string(source, {} of String => KrikriJinja::AnyValue)
end

describe KrikriJinja do
  describe "Markup as a str subclass: methods" do
    it "dispatches str methods on Markup" do
      assert_equal("A<B>", KrikriJinja.render("{{ ('a<b>'|safe).upper() }}"))
      assert_equal("1", KrikriJinja.render("{{ ('a<b>'|safe).count('<') }}"))
      assert_equal("True", KrikriJinja.render("{{ ('a<b>'|safe).startswith('a') }}"))
      assert_equal("[Markup('a'), Markup('b>c')]", KrikriJinja.render("{{ ('a<b>c'|safe).split('<') }}"))
      assert_equal("[Markup('a'), Markup('b')]", KrikriJinja.render("{{ ('a\\nb'|safe).splitlines() }}"))
      assert_equal("(Markup('a<'), Markup('b'), Markup('>c'))",
        KrikriJinja.render("{{ ('a<b>c'|safe).partition('b') }}"))
    end

    it "returns Markup from string-returning methods and Markup containers" do
      {
        "{{ ('<a>'|safe).upper() is escaped }}",
        "{{ ('<a>'|safe).lower() is escaped }}",
        "{{ ('<a>'|safe).capitalize() is escaped }}",
        "{{ ('<a>'|safe).title() is escaped }}",
        "{{ ('<a>'|safe).swapcase() is escaped }}",
        "{{ ('<a>'|safe).casefold() is escaped }}",
        "{{ ('<a>'|safe).strip() is escaped }}",
        "{{ ('<a>'|safe).lstrip() is escaped }}",
        "{{ ('<a>'|safe).rstrip() is escaped }}",
        "{{ ('x<a>x'|safe).strip('x') is escaped }}",
        "{{ ('<a>'|safe).replace('a', 'b') is escaped }}",
        "{{ ('<a>'|safe).center(9) is escaped }}",
        "{{ ('<a>'|safe).ljust(9) is escaped }}",
        "{{ ('<a>'|safe).rjust(9) is escaped }}",
        "{{ ('<a>'|safe).zfill(9) is escaped }}",
        "{{ ('a\\tb'|safe).expandtabs() is escaped }}",
        "{{ ('x<a>'|safe).removeprefix('x') is escaped }}",
        "{{ ('<a>x'|safe).removesuffix('x') is escaped }}",
        "{{ ('<a>'|safe).translate({'a': 98}) is escaped }}",
        "{{ ('<a>'|safe).join(['<b>']) is escaped }}",
        "{{ ('<x>{}'|safe).format('a') is escaped }}",
        "{{ ('a,b'|safe).split(',')[0] is escaped }}",
        "{{ ('a\\nb'|safe).splitlines()[0] is escaped }}",
        "{{ ('a<b>c'|safe).partition('b')[0] is escaped }}",
        "{{ ('a<b>c'|safe).rpartition('b')[2] is escaped }}",
      }.each do |template|
        assert_equal("True", KrikriJinja.render(template), template)
      end
      assert_equal("False", KrikriJinja.render("{{ ('a'|safe).split('a') is escaped }}"))
      assert_equal("False", KrikriJinja.render("{{ ('a'|safe).partition('a') is escaped }}"))
    end

    it "escapes plain str arguments the way markupsafe does" do
      assert_equal("&lt;b&gt;", KrikriJinja.render("{{ ('a'|safe).replace('a', '<b>') }}"))
      assert_equal("<a>", KrikriJinja.render("{{ ('<a>'|safe).replace('<', 'X') }}"))
      assert_equal("&lt;b&gt;", KrikriJinja.render("{{ ('x'|safe).replace('x', '<b>') }}"))
      assert_equal("<a>", KrikriJinja.render("{{ ('x<a>x'|safe).strip('x') }}"))
      assert_equal("<a>", KrikriJinja.render("{{ ('<a>'|safe).strip('<') }}"))
      assert_equal("<a>", KrikriJinja.render("{{ ('x<a>'|safe).removeprefix('x') }}"))
      assert_equal("<a>", KrikriJinja.render("{{ ('<a>'|safe).removeprefix('<') }}"))
      assert_equal("(Markup('a<b>c'), Markup(''), Markup(''))",
        KrikriJinja.render("{{ ('a<b>c'|safe).partition('<') }}"))
      assert_equal("[Markup('a'), Markup('b>c')]",
        KrikriJinja.render("{{ ('a<b>c'|safe).split('<') }}"))
      assert_raises(KrikriJinja::TemplateError) do
        KrikriJinja.render("{{ ('<x>'|safe).center(9, '<') }}")
      end
      # A Markup argument is already safe and is used unescaped.
      assert_equal("(Markup('a'), Markup('<'), Markup('b>c'))",
        KrikriJinja.render("{{ ('a<b>c'|safe).partition(('<')|safe) }}"))
      assert_equal("Xa>", KrikriJinja.render("{{ ('<a>'|safe).replace(('<')|safe, 'X') }}"))
      assert_equal("a>", KrikriJinja.render("{{ ('<a>'|safe).removeprefix(('<')|safe) }}"))
    end

    it "implements Markup.join with escaping and non-str items" do
      assert_equal("&lt;a&gt;<x><b>", KrikriJinja.render("{{ ('<x>'|safe).join(['<a>', '<b>'|safe]) }}"))
      assert_equal("1<x>None<x>True", KrikriJinja.render("{{ ('<x>'|safe).join([1, none, true]) }}"))
      assert_equal("k", KrikriJinja.render("{{ ('<x>'|safe).join({'k': '<v>'}) }}"))
    end

    it "implements Markup.format escaping" do
      assert_equal("<x>&lt;y&gt;", KrikriJinja.render("{{ ('<x>{}'|safe).format('<y>') }}"))
      assert_equal("<x><y>", KrikriJinja.render("{{ ('<x>{}'|safe).format(('<y>')|safe) }}"))
      assert_equal("<x>&#39;&lt;y&gt;&#39;", KrikriJinja.render("{{ ('<x>{!r}'|safe).format('<y>') }}"))
      assert_equal("<x>   &lt;y&gt;", KrikriJinja.render("{{ ('<x>{:>6}'|safe).format('<y>') }}"))
      assert_equal("<x>&lt;y", KrikriJinja.render("{{ ('<x>{:.2}'|safe).format('<y>') }}"))
      assert_raises(KrikriJinja::TemplateError) do
        KrikriJinja.render("{{ ('<x>{:>6}'|safe).format(('<y>')|safe) }}")
      end
      assert_equal("<b>&lt;x&gt;", KrikriJinja.render("{{ ('<b>%s'|safe) | format('<x>') }}"))
      assert_equal("<b><x>", KrikriJinja.render("{{ ('<b>%s'|safe) | format(('<x>')|safe) }}"))
    end

    it "keeps Markup %-formatting escaped and applied to escaped args" do
      assert_equal("<x>&lt;y&gt;", KrikriJinja.render("{{ ('<x>%s'|safe) % '<y>' }}"))
      assert_equal("<x><y>", KrikriJinja.render("{{ ('<x>%s'|safe) % ('<y>'|safe) }}"))
      assert_equal("<x> &lt;y&gt;", KrikriJinja.render("{{ ('<x>%10s'|safe) % '<y>' }}"))
      assert_equal("<x>&l", KrikriJinja.render("{{ ('<x>%.2s'|safe) % '<y>' }}"))
      assert_equal("<x>&#39;&lt;y&gt;&#39;", KrikriJinja.render("{{ ('<x>%r'|safe) % '<y>' }}"))
      assert_equal("<x>Markup(&#39;&lt;y&gt;&#39;)", KrikriJinja.render("{{ ('<x>%r'|safe) % ('<y>'|safe) }}"))
      assert_equal("True", KrikriJinja.render("{{ ((('<x>%s'|safe) % '<y>') is escaped) }}"))
    end
  end

  describe "Markup as a str subclass: indexing and slicing" do
    it "indexes to Markup characters" do
      assert_equal("a", KrikriJinja.render("{{ ('a'|safe)[0] }}"))
      assert_equal("a", KrikriJinja.render("{{ ('<a>'|safe)[1] }}"))
      assert_equal(">", KrikriJinja.render("{{ ('<a>'|safe)[-1] }}"))
      assert_equal("True", KrikriJinja.render("{{ ('a'|safe)[0] is escaped }}"))
      assert_equal("", KrikriJinja.render("{{ ('a'|safe)[5] }}"))
      assert_equal("False", KrikriJinja.render("{{ ('a'|safe)[5] is escaped }}"))
    end

    it "slices to Markup" do
      assert_equal("a", KrikriJinja.render("{{ ('ab'|safe)[0:1] }}"))
      assert_equal("True", KrikriJinja.render("{{ ('ab'|safe)[0:1] is escaped }}"))
      assert_equal("ab", KrikriJinja.render("{{ ('<ab>'|safe)[1:3] }}"))
      assert_equal(">ba<", KrikriJinja.render("{{ ('<ab>'|safe)[::-1] }}"))
      assert_equal("True", KrikriJinja.render("{{ ('<ab>'|safe)[::-1] is escaped }}"))
      assert_equal("|False", KrikriJinja.render("{{ ('ab'|safe)[::1.5] }}|{{ ('ab'|safe)[::1.5] is escaped }}"))
    end
  end

  describe "Markup as a str subclass: operators" do
    it "concatenates with + preserving Markup and escaping plain operands" do
      assert_equal("True", KrikriJinja.render("{{ (('a'|safe) + 'b') is escaped }}"))
      assert_equal("a&lt;b&gt;", KrikriJinja.render("{{ (('a'|safe) + '<b>') }}"))
      assert_equal("&lt;a&gt;<b>", KrikriJinja.render("{{ ('<a>' + ('<b>'|safe)) }}"))
      assert_equal("a<b>", KrikriJinja.render("{{ ('a'|safe) + ('<b>'|safe) }}"))
      assert_equal("True", KrikriJinja.render("{{ (('a'|safe) + ('<b>'|safe)) is escaped }}"))
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ ('a'|safe) + 1 }}") }
    end

    it "leaves ~ concatenation a plain str" do
      assert_equal("<a><b>|False", KrikriJinja.render("{{ '<a>'|safe ~ '<b>' }}|{{ ('<a>'|safe ~ '<b>') is escaped }}"))
      assert_equal("&lt;a&gt;&lt;b&gt;", markup_autoescape_render("{{ '<a>'|safe ~ '<b>' }}"))
    end

    it "repeats Markup with * into Markup" do
      assert_equal("aa", KrikriJinja.render("{{ ('a'|safe) * 2 }}"))
      assert_equal("True", KrikriJinja.render("{{ (('a'|safe) * 2) is escaped }}"))
      assert_equal("True", KrikriJinja.render("{{ (2 * ('a'|safe)) is escaped }}"))
      assert_equal("True", KrikriJinja.render("{{ (('a'|safe) * true) is escaped }}"))
      assert_equal("True", KrikriJinja.render("{{ (true * ('a'|safe)) is escaped }}"))
      assert_equal("True|", KrikriJinja.render("{{ (('a'|safe) * 0) is escaped }}|{{ ('a'|safe) * 0 }}"))
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ ('a'|safe) * ('b'|safe) }}") }
    end

    it "renders autoescaped Markup method results without double escaping" do
      assert_equal("<A>", markup_autoescape_render("{{ ('<a>'|safe).upper() }}"))
      assert_equal("[Markup(&#39;&#39;), Markup(&#39;&#39;)]", markup_autoescape_render("{{ ('a'|safe).split('a') }}"))
    end
  end
end
