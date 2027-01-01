require "../spec_helper"
require "../../src/krikri_jinja"

private def render_autoescape(source : String, vars = {} of String => String)
  engine = KrikriJinja::Engine.new(nil, {} of String => KrikriJinja::AnyV, KrikriJinja::LexerOptions.new, true)
  engine.render_string(source, KrikriJinja.context(vars))
end

private def render_strict(source : String)
  engine = KrikriJinja::Engine.new(nil, {} of String => KrikriJinja::AnyV, KrikriJinja::LexerOptions.new, false, KrikriJinja::StrictUndefined.new)
  engine.render_string(source, {} of String => KrikriJinja::AnyValue)
end

describe KrikriJinja do
  describe "parity: range values" do
    it "renders and acts like python range, not a list" do
      assert_equal("range(0, 3)|range(1, 5, 2)|range(0, 0)|range(5, 0, -1)",
        KrikriJinja.render("{{ range(3) }}|{{ range(1, 5, 2) }}|{{ range(0) }}|{{ range(5, 0, -1) }}"))
      assert_equal("3|0|2|True|RANGE(0, 3)",
        KrikriJinja.render("{{ range(3) | length }}|{{ range(3)[0] }}|{{ range(3)[-1] }}|{{ range(3) is sequence }}|{{ range(3) | upper }}"))
      assert_equal("range(0, 3)", KrikriJinja.render("{{ range(3) | truncate }}"))
    end

    it "rejects non-serializable range and keyword args" do
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ range(3) | tojson }}") }
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ range(stop=3) | list }}") }
    end
  end

  describe "parity: pprint" do
    it "formats python repr with sorted mapping keys" do
      assert_equal("''|'a\\nb'|Undefined",
        KrikriJinja.render("{{ '' | pprint }}|{{ 'a\nb' | pprint }}|{{ missing | pprint }}"))
      assert_equal("{'a': 2, 'b': 1}|[{'age': 30, 'name': 'a'}]",
        KrikriJinja.render("{{ {'b': 1, 'a': 2} | pprint }}|{{ [{'name': 'a', 'age': 30}] | pprint }}"))
      assert_equal("range(0, 3)|(1,)", KrikriJinja.render("{{ range(3) | pprint }}|{{ (1,) | pprint }}"))
    end
  end

  describe "parity: tojson" do
    it "honors indent positionally/keyword and returns Markup" do
      assert_equal("[\n  1,\n  2\n]", KrikriJinja.render("{{ [1, 2] | tojson(2) }}"))
      assert_equal("[\n1,\n2\n]", KrikriJinja.render("{{ [1, 2] | tojson(false) }}"))
      assert_equal("{\n  \"a\": 1\n}", KrikriJinja.render("{{ {'a': 1} | tojson(indent=2) }}"))
      assert_equal("{\"a\": \"\\u003cb\\u003e\"}", render_autoescape("{{ {'a': '<b>'} | tojson }}"))
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ {'a': 1, none: 'z'} | tojson }}") }
    end
  end

  describe "parity: urlize" do
    it "supports positional options, rel ordering, domains and markup input" do
      assert_equal("<a href=\"http://x.com\" rel=\"nofollow noopener\">http://x.com</a>",
        KrikriJinja.render("{{ 'http://x.com' | urlize(rel='nofollow') }}"))
      assert_equal("<a href=\"https://example.com\" rel=\"noopener\">example.com</a>",
        KrikriJinja.render("{{ 'example.com' | urlize }}"))
      assert_equal("<a href=\"mailto:a@b.com\">a@b.com</a>",
        KrikriJinja.render("{{ 'a@b.com' | urlize(target='_blank') }}"))
      assert_equal("<b> <a href=\"http://x.com\" rel=\"noopener\">http://x.com</a> hi</b>",
        KrikriJinja.render("{{ '<b> http://x.com hi</b>' | safe | urlize }}"))
      assert_equal("&lt;b&gt;hi&lt;/b&gt;",
        KrikriJinja.render("{{ '<b>hi</b>' | safe | urlize | escape }}"))
    end

    it "honors trim_url_limit and nofollow positionally" do
      assert_equal("<a href=\"http://example.com\" rel=\"nofollow noopener\" target=\"_blank\">http:...</a>",
        KrikriJinja.render("{{ 'http://example.com' | urlize(5, true, '_blank') }}"))
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ 'ftp://x' | urlize(extra_schemes=['bad']) }}") }
    end
  end

  describe "parity: xmlattr" do
    it "renders attributes, autospace, skipped values and escaping" do
      assert_equal(" a=\"1\" b=\"2\"", KrikriJinja.render("{{ {'a': 1, 'b': 2} | xmlattr }}"))
      assert_equal("a=\"1\" b=\"2\"", KrikriJinja.render("{{ {'a': 1, 'b': 2} | xmlattr(false) }}"))
      assert_equal(" b=\"1\"", KrikriJinja.render("{{ {'a': none, 'b': 1, 'c': missing} | xmlattr }}"))
      assert_equal(" a=\"&lt;b&gt;\"", render_autoescape("{{ {'a': '<b>'} | xmlattr }}"))
    end

    it "rejects invalid keys" do
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ {'a b': 1} | xmlattr }}") }
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ {1: 'x'} | xmlattr }}") }
    end
  end

  describe "parity: wordwrap" do
    it "wraps whitespace chunks and hyphens like textwrap" do
      assert_equal("  a   b", KrikriJinja.render("{{ '  a   b  ' | wordwrap }}"))
      assert_equal("a\nb", KrikriJinja.render("{{ '  a   b  ' | wordwrap(2) }}"))
      assert_equal(" -12", KrikriJinja.render("{{ ' -12 ' | wordwrap }}"))
      assert_equal("well-known\nsuper-\nlong-hyphe\nnated-word",
        KrikriJinja.render("{{ 'well-known super-long-hyphenated-word' | wordwrap(10) }}"))
      assert_equal("well-known\nsuper-long\n-hyphenate\nd-word",
        KrikriJinja.render("{{ 'well-known super-long-hyphenated-word' | wordwrap(10, break_on_hyphens=false) }}"))
      assert_equal("hello<br>world", KrikriJinja.render("{{ 'hello world' | wordwrap(5, true, '<br>') }}"))
    end

    it "raises on non-string input or bad width when wrapping" do
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ 42 | wordwrap(5) }}") }
      assert_equal("", KrikriJinja.render("{{ '' | wordwrap('x') }}"))
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ 'hello' | wordwrap('x') }}") }
    end
  end

  describe "parity: positional filter arguments" do
    it "binds positional arguments in documented order" do
      assert_equal("[3, 2, 1]|[3, 2, 1]", KrikriJinja.render("{{ [1, 2, 3] | sort(true) }}|{{ [1, 3, 2] | sort(true, false) }}"))
      assert_equal("['A', 'a', 'B']|['A', 'B']", KrikriJinja.render("{{ ['A', 'a', 'B'] | unique(true) | list }}|{{ ['A', 'a', 'B'] | unique(false) | list }}"))
      assert_equal("r|W", KrikriJinja.render("{{ 'Hello World' | max(true) }}|{{ 'Hello World' | max(false) }}"))
      assert_equal("13", KrikriJinja.render("{{ [{'a': 1}, {'a': 2}] | sum('a', 10) }}"))
      assert_equal("['a', 'B']",
        KrikriJinja.render("{{ [{'k': 'a', 'v': 1}, {'k': 'B', 'v': 2}] | groupby('k') | map('first') | list }}"))
      assert_equal("[[1, 2], [3, 4], [5, 0]]",
        KrikriJinja.render("{{ [1, 2, 3, 4, 5] | batch(linecount=2, fill_with=0) | list }}"))
      assert_equal("[[1, 2, 3], [4, 5, '-']]",
        KrikriJinja.render("{{ [1, 2, 3, 4, 5] | slice(slices=2, fill_with='-') | list }}"))
    end

    it "handles keyword/positional forms for attr, dictsort, indent, round, float" do
      assert_equal("|", KrikriJinja.render("{{ {'a': 1} | attr(name='a') }}|{{ [1, 2] | attr('first') }}"))
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ missing | attr('a') }}") }
      assert_equal("[('b', 1), ('a', 2)]", KrikriJinja.render("{{ {'b': 1, 'a': 2} | dictsort(false, 'value') }}"))
      assert_equal("a\n> b", KrikriJinja.render("{{ 'a\nb' | indent('> ') }}"))
      assert_equal("42.0|-7.0", KrikriJinja.render("{{ 42 | round(1, 'ceil') }}|{{ -7 | round(1, 'floor') }}"))
      assert_equal("d|None", KrikriJinja.render("{{ 'x' | float('d') }}|{{ 'x' | float(default=none) }}"))
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ {1: 'x', none: 'z'} | dictsort }}") }
    end
  end

  describe "parity: iteration and mapping filters" do
    it "treats falsy inputs as empty for select/map families" do
      assert_equal("[]|[]|[]", KrikriJinja.render("{{ none | select('odd') | list }}|{{ 0 | map('string') | list }}|{{ false | reject('odd') | list }}"))
      assert_equal("[]", KrikriJinja.render("{{ missing | items | list }}"))
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ none | items | list }}") }
    end

    it "decodes mapping keys for items/urlencode and rejects unhashable unique" do
      assert_equal("[(1, 'x'), (2, 'y')]", KrikriJinja.render("{{ {1: 'x', 2: 'y'} | items | list }}"))
      assert_equal("1=x&None=z", KrikriJinja.render("{{ {1: 'x', none: 'z'} | urlencode }}"))
      assert_equal("a=b", KrikriJinja.render("{{ [{'a': 1, 'b': 2}] | urlencode }}"))
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ [{'a': 1}] | unique | list }}") }
      assert_equal("[(1, 2), (2, 1)]", KrikriJinja.render("{{ [(1, 2), (1, 2), (2, 1)] | unique | list }}"))
    end
  end

  describe "parity: globals" do
    it "validates dict/namespace arguments and renders namespace repr" do
      assert_equal("{'a': 1, 'b': 2}", KrikriJinja.render("{{ dict([('a', 1)], b=2) }}"))
      assert_equal("<Namespace {}>|<Namespace {'a': 1, 'b': 2}>",
        KrikriJinja.render("{{ namespace() }}|{{ namespace({'a': 1}, b=2) }}"))
      ["{{ dict(1) }}", "{{ dict('ab') }}", "{{ dict({'a': 1}, {'b': 2}) }}",
       "{{ dict(missing) }}", "{{ namespace(1) }}", "{{ namespace(none) }}"].each do |t|
        assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(t) }
      end
    end

    it "validates cycler/joiner and accepts joiner sep keyword" do
      assert_equal("-", KrikriJinja.render("{% set j = joiner(sep='-') %}{{ j() }}{{ j() }}"))
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ cycler() }}") }
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ cycler('a').next(1) }}") }
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ joiner('a', 'b') }}") }
    end
  end

  describe "parity: tests" do
    it "matches python str.islower/isupper semantics" do
      assert_equal("False|False|True|False|False",
        KrikriJinja.render("{{ '' is lower }}|{{ '123' is lower }}|{{ 'a1' is lower }}|{{ [1, 2, 3] is lower }}|{{ '' is upper }}"))
    end

    it "agrees with .islower/.isupper on cased and titlecase characters" do
      assert_equal("True|False|False|False|True|True",
        KrikriJinja.render("{{ 'ß' is lower }}|{{ 'ß' is upper }}|{{ 'ǅ' is lower }}|{{ 'ǅ' is upper }}|{{ 'ß'.islower() }}|{{ 'ǅ'.istitle() }}"))
    end

    it "supports keyword test args and string-container in errors" do
      assert_equal("True|True", KrikriJinja.render("{{ 42 is in(seq=[42]) }}|{{ 'a' is in(seq='abc') }}"))
      assert_equal("True|True", KrikriJinja.render("{{ 4 is divisibleby(num=2) }}|{{ none is sameas(other=none) }}"))
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ 42 is in('abc') }}") }
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ [] is filter }}") }
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ {} is test }}") }
      assert_equal("True", KrikriJinja.render("{{ 'x' | safe is string }}"))
    end
  end

  describe "parity: Markup preservation" do
    it "keeps Markup safe through string filters" do
      assert_equal("<b>|&LT;B&GT;", render_autoescape("{{ '<b>' | safe | string }}|{{ '<b>' | escape | string | upper }}"))
      assert_equal("<b>hi</b>|<b>Hi</b>", render_autoescape("{{ '<b>Hi</b>' | safe | capitalize }}|{{ '<b>Hi</b>' | safe | indent }}"))
      assert_equal(">b/<iH>b<|>", render_autoescape("{{ '<b>Hi</b>' | safe | reverse }}|{{ '<b>Hi</b>' | safe | last }}"))
      assert_equal("[&#39;&lt;&#39;, &#39;b&#39;, &#39;&gt;&#39;, &#39;H&#39;, &#39;i&#39;, &#39;&lt;&#39;, &#39;/&#39;, &#39;b&#39;, &#39;&gt;&#39;]",
        render_autoescape("{{ '<b>Hi</b>' | safe | list }}"))
      assert_equal("<b>Hi</b>", render_autoescape("{{ '<b>Hi</b>' | safe | format }}"))
    end
  end

  describe "parity: filesizeformat and autoescape literals" do
    it "accepts numeric strings" do
      assert_equal("42 Bytes|-12 Bytes|1.0 KiB",
        KrikriJinja.render("{{ '42' | filesizeformat }}|{{ ' -12 ' | filesizeformat }}|{{ '1024' | filesizeformat(true) }}"))
    end

    it "escapes literal constants under autoescape" do
      assert_equal("&lt;b&gt;", render_autoescape("{{ '<b>' }}"))
    end
  end

  describe "parity: print tag" do
    it "renders comma separated expressions as consecutive output nodes" do
      assert_equal("12|a||(1, 2)x", KrikriJinja.render("{% print 1, 2 %}|{% print 'a' %}|{% print %}|{% print (1, 2), 'x' %}"))
      assert_equal("&lt;b&gt;|", render_autoescape("{% print '<b>' %}|{% print missing %}"))
      assert_raises(KrikriJinja::TemplateError) { render_strict("{% print missing %}") }
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{% print 1, %}") }
    end
  end
end
