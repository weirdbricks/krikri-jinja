require "../spec_helper"
require "../../src/krikri_jinja"

private def gap_strict_render(source : String, vars = {} of String => String) : String
  engine = KrikriJinja::Engine.new(nil, {} of String => KrikriJinja::AnyV,
    KrikriJinja::LexerOptions.new, false, KrikriJinja::StrictUndefined.new)
  engine.render_string(source, KrikriJinja.context(vars))
end

private def gap_error(source : String, strict = false, vars = {} of String => String) : KrikriJinja::TemplateError
  begin
    if strict
      gap_strict_render(source, vars)
    else
      KrikriJinja.render(source, KrikriJinja.context(vars))
    end
  rescue err : KrikriJinja::TemplateError
    return err
  end
  raise "expected TemplateError for #{source.inspect}"
end

describe KrikriJinja do
  describe "call block parameters" do
    it "supports defaults, keyword overrides and caller arguments" do
      assert_equal("5", KrikriJinja.render(
        "{% macro m() %}{{ caller() }}{% endmacro %}{% call(a=5) m() %}{{ a }}{% endcall %}"))
      assert_equal("7-3", KrikriJinja.render(
        "{% macro m() %}{{ caller(7) }}{% endmacro %}{% call(a, b=3) m() %}{{ a }}-{{ b }}{% endcall %}"))
      assert_equal("-3", KrikriJinja.render(
        "{% macro m() %}{{ caller() }}{% endmacro %}{% call(a, b=3) m() %}{{ a }}-{{ b }}{% endcall %}"))
      assert_equal("1-2", KrikriJinja.render(
        "{% macro m() %}{{ caller() }}{% endmacro %}{% call(a=1, b=2) m() %}{{ a }}-{{ b }}{% endcall %}"))
      assert_equal("1-7", KrikriJinja.render(
        "{% macro m() %}{{ caller(1) }}{% endmacro %}{% call(a, b=x) m() %}{{ a }}-{{ b }}{% endcall %}", {"x" => 7}))
    end

    it "rejects a caller keyword argument in the call tag at parse time" do
      err = gap_error("{% macro m() %}{{ caller() }}{% endmacro %}{% call m(caller=1) %}x{% endcall %}")
      assert_equal("keyword argument repeated: caller", err.raw_message)
      err2 = gap_error("{% macro m() %}{{ caller() }}{% endmacro %}{% call m(a=1, caller=2) %}x{% endcall %}")
      assert_equal("keyword argument repeated: caller", err2.raw_message)
    end
  end

  describe "tuple arguments to tests" do
    it "keeps variable tuples as one argument while expanding parenthesised arg lists" do
      assert_equal("True", KrikriJinja.render("{{ x is eq y }}", {"x" => KrikriJinja.wrap_value([1, 2]), "y" => KrikriJinja.wrap_value([1, 2])}))
      assert_equal("False", KrikriJinja.render("{{ 1 is eq ((1,2)) }}"))
      assert_equal("False", KrikriJinja.render("{{ x is eq ((1,2)) }}", {"x" => KrikriJinja.wrap_value([1, 2])}))
      assert_equal("True", KrikriJinja.render("{{ 1 is eq (1,) }}"))
      assert_equal("False", KrikriJinja.render("{{ 1 is sameas y }}", {"y" => KrikriJinja.wrap_value([1, 2])}))
      assert_equal("False", KrikriJinja.render("{% macro m(a,b) %}{% endmacro %}{{ x is sameas m.arguments }}", {"x" => KrikriJinja.wrap_value([1, 2])}))
      assert_equal("True", KrikriJinja.render("{% macro m(a,b) %}{% endmacro %}{{ m.arguments is sameas m.arguments }}"))
      assert_equal("test_in() takes 2 positional arguments but 3 were given", gap_error("{{ 1 is in (1,2) }}").raw_message)
      assert_equal("eq expected 2 arguments, got 3", gap_error("{{ x is eq (1,2) }}", vars: {"x" => KrikriJinja.wrap_value([1, 2])}).raw_message)
    end
  end

  describe "urlize host validation" do
    it "leaves implausible hosts unlinked and links valid ones" do
      assert_equal("x http://a.b", KrikriJinja.render("{{ u | urlize }}", {"u" => "x http://a.b"}))
      assert_equal(%(x <a href="http://a.bc" rel="noopener">http://a.bc</a>),
        KrikriJinja.render("{{ u | urlize }}", {"u" => "x http://a.bc"}))
      assert_equal("x foo.bar", KrikriJinja.render("{{ u | urlize }}", {"u" => "x foo.bar"}))
      assert_equal("x <a href=\"http://localhost\" rel=\"noopener\">http://localhost</a>",
        KrikriJinja.render("{{ u | urlize }}", {"u" => "x http://localhost"}))
      assert_equal("x <a href=\"https://example.com\" rel=\"noopener\">example.com</a>",
        KrikriJinja.render("{{ u | urlize }}", {"u" => "x example.com"}))
      assert_equal("x example.co", KrikriJinja.render("{{ u | urlize }}", {"u" => "x example.co"}))
      assert_equal("x ftp://example.com", KrikriJinja.render("{{ u | urlize }}", {"u" => "x ftp://example.com"}))
    end

    it "matches punctuation, bracket balance and mailto details" do
      assert_equal("(<a href=\"http://example.com\" rel=\"noopener\">http://example.com</a>)",
        KrikriJinja.render("{{ u | urlize }}", {"u" => "(http://example.com)"}))
      assert_equal("[http://example.com]",
        KrikriJinja.render("{{ u | urlize }}", {"u" => "[http://example.com]"}))
      assert_equal("&lt;<a href=\"http://example.com\" rel=\"noopener\">http://example.com</a>&gt;",
        KrikriJinja.render("{{ u | urlize }}", {"u" => "<http://example.com>"}))
      assert_equal("http://example.com!",
        KrikriJinja.render("{{ u | urlize }}", {"u" => "http://example.com!"}))
      assert_equal("<a href=\"http://x.com?a=&lt;b&gt;\" rel=\"noopener\">http://x.com?a=&lt;b&gt;</a>",
        KrikriJinja.render("{{ u | urlize }}", {"u" => "http://x.com?a=<b>"}))
      assert_equal("<a href=\"mailto:user:pass@example.com\">user:pass@example.com</a>",
        KrikriJinja.render("{{ u | urlize }}", {"u" => "mailto:user:pass@example.com"}))
      assert_equal("user:pass@example.com",
        KrikriJinja.render("{{ u | urlize }}", {"u" => "user:pass@example.com"}))
    end
  end

  describe "membership errors" do
    it "rejects non-container right operands regardless of left undefined" do
      assert_equal("argument of type 'NoneType' is not iterable", gap_error("{{ 1 in none }}").raw_message)
      assert_equal("argument of type 'NoneType' is not iterable", gap_error("{{ x in none }}").raw_message)
      assert_equal("argument of type 'bool' is not iterable", gap_error("{{ 1 in true }}").raw_message)
      assert_equal("argument of type 'int' is not iterable", gap_error("{{ x in 5 }}", strict: true).raw_message)
      assert_equal("argument of type 'float' is not iterable", gap_error("{{ 1 in 1.5 }}").raw_message)
    end

    it "reports unhashable dict keys and names the right strict undefined" do
      assert_equal("unhashable type: 'list'", gap_error("{{ [1] in {} }}").raw_message)
      assert_equal("unhashable type: 'dict'", gap_error("{{ {} in {} }}").raw_message)
      assert_equal("unhashable type: 'list'", gap_error("{{ (1,[2]) in {} }}").raw_message)
      assert_equal("'y' is undefined", gap_error("{{ x in y }}", strict: true).raw_message)
      assert_equal("'x' is undefined", gap_error("{{ x in [1] }}", strict: true).raw_message)
      assert_equal("'x' is undefined", gap_error("{{ x in {} }}", strict: true).raw_message)
      assert_equal("False", KrikriJinja.render("{{ x in [] }}"))
      assert_equal("False", gap_strict_render("{{ x in [] }}"))
    end
  end

  describe "divisibleby, dict slices and out-of-range indexing" do
    it "raises the undefined error from divisibleby on either side" do
      assert_equal("'x' is undefined", gap_error("{{ x is divisibleby 2 }}").raw_message)
      assert_equal("'x' is undefined", gap_error("{{ 4 is divisibleby x }}").raw_message)
      assert_equal("'x' is undefined", gap_error("{{ x is divisibleby 2 }}", strict: true).raw_message)
    end

    it "raises a runtime slice error for dict slices in both undefined modes" do
      err = gap_error("{{ {'a':1}[0:1] }}")
      assert_equal("slice(0, 1, None)", err.raw_message)
      assert_equal(KrikriJinja::ErrorKind::Runtime, err.kind)
      err2 = gap_error("{{ {'a':1}[-1:] }}")
      assert_equal("slice(-1, None, None)", err2.raw_message)
      assert_equal(KrikriJinja::ErrorKind::Runtime, err2.kind)
      err3 = gap_error("{{ {'a':1}[0:1] | default('d') }}", strict: true)
      assert_equal("slice(0, 1, None)", err3.raw_message)
      assert_equal(KrikriJinja::ErrorKind::Runtime, err3.kind)
      err4 = gap_error("{{ {'a':1}[0:1] | default('d') }}")
      assert_equal("slice(0, 1, None)", err4.raw_message)
    end

    it "handles negative and out-of-range indexes for lists, tuples, strings and ranges" do
      assert_equal("3|c|4", KrikriJinja.render("{{ [1,2,3][-1] }}|{{ 'abc'[-1] }}|{{ range(5)[-1] }}"))
      ["{{ [1,2,3][-5] }}", "{{ [1,2,3][5] }}", "{{ (1,2,3)[-5] }}", "{{ (1,2,3)[5] }}",
       "{{ 'abc'[-5] }}", "{{ 'abc'[5] }}", "{{ range(5)[-9] }}", "{{ range(5)[9] }}"].each do |t|
        assert_equal("", KrikriJinja.render(t))
        assert_equal("d", KrikriJinja.render("#{t[0..-3]} | default('d') }}"))
      end
      assert_equal("list object has no element 5", gap_error("{{ [1,2,3][5] }}", strict: true).raw_message)
      assert_equal("range object has no element 9", gap_error("{{ range(5)[9] }}", strict: true).raw_message)
    end
  end

  describe "globals used without a call" do
    it "renders Python's class/function representations" do
      assert_equal("<class 'range'>|<class 'dict'>|<class 'jinja2.utils.Cycler'>|<class 'jinja2.utils.Joiner'>|<class 'jinja2.utils.Namespace'>",
        KrikriJinja.render("{{ range }}|{{ dict }}|{{ cycler }}|{{ joiner }}|{{ namespace }}"))
      assert_equal("<function generate_lorem_ipsum at 0x0>", KrikriJinja.render("{{ lipsum }}"))
    end

    it "stringifies, lists, callable-tests and compares them" do
      assert_equal("<class 'range'>|[<class 'range'>]|True|True|False",
        KrikriJinja.render("{{ range | string }}|{{ [range] }}|{{ range is callable }}|{{ range == range }}|{{ range == dict }}"))
      assert_equal("True|True|False", KrikriJinja.render("{{ range is sameas range }}|{{ dict == dict }}|{{ cycler is sameas joiner }}"))
    end
  end

  describe "range values" do
    it "supports equality, membership_in, truth, errors and slicing" do
      assert_equal("True|True|False|False|True", KrikriJinja.render(
        "{{ range(3) == range(0,3,1) }}|{{ range(0,3,2) == range(0,4,2) }}|{{ range(3) == range(4) }}|{{ range(0,4,2) == range(0,5,2) }}|{{ range(0) == range(5,1) }}"))
      assert_equal("True|range(0, 0)", KrikriJinja.render("{{ range(0) == range(5,1) }}|{{ range(0) }}"))
      assert_equal("True|False|True|True|False|False", KrikriJinja.render(
        "{{ 2 in range(3) }}|{{ 3 in range(3) }}|{{ 2.0 in range(3) }}|{{ false in range(3) }}|{{ 'a' in range(3) }}|{{ [1] in range(3) }}"))
      assert_equal("empty|range(0, 1)", KrikriJinja.render("{{ range(0) or 'empty' }}|{{ range(1) or 'empty' }}"))
      assert_equal("unsupported operand type(s) for +: 'range' and 'range'", gap_error("{{ range(3) + range(2) }}").raw_message)
      assert_equal("unsupported operand type(s) for *: 'range' and 'int'", gap_error("{{ range(3) * 2 }}").raw_message)
      assert_equal("range(2, 5)|range(2, 8, 2)|range(9, -1, -1)|range(2, 5, 3)|range(-1, -1, -1)|range(9, -3, -3)|range(1, 13, 3)",
        KrikriJinja.render("{{ range(10)[2:5] }}|{{ range(10)[2:8:2] }}|{{ range(10)[::-1] }}|{{ range(10)[2:5:3] }}|{{ range(0)[::-1] }}|{{ range(0,10,3)[::-1] }}|{{ range(10,0,-3)[::-1] }}"))
    end

    it "iterates, unpacks and works in built-in filters/tests" do
      assert_equal("1:0,3,True,False;2:1,3,False,False;3:2,3,False,True;", KrikriJinja.render(
        "{% for i in range(3) %}{{ loop.index }}:{{ i }},{{ loop.length }},{{ loop.first }},{{ loop.last }};{% endfor %}"))
      assert_equal("010", KrikriJinja.render(
        "{% for i in range(2) recursive %}{{ i }}{% if i > 0 %}{{ loop(range(i)) }}{% endif %}{% endfor %}"))
      assert_equal("01", KrikriJinja.render("{% set a, b = range(2) %}{{ a }}{{ b }}"))
      assert_equal("[0, 1, 2]|0,1,2|0|2|3|0|2|range(0, 3)|True|range(0, 3)",
        KrikriJinja.render("{{ range(3)|list }}|{{ range(3)|join(',') }}|{{ range(3)|first }}|{{ range(3)|last }}|{{ range(3)|sum }}|{{ range(3)|min }}|{{ range(3)|max }}|{{ range(3)|string }}|{{ range(3) is sequence }}|{{ range(3) is defined and range(3) }}"))
      assert_equal("[0, 1, 2]", KrikriJinja.render("{{ range(3)|map('string')|map('int')|list }}"))
      assert_equal("[1]", KrikriJinja.render("{{ range(3)|select('odd')|list }}"))
      assert_equal("[range(0, 3)]|{'a': range(0, 3)}", KrikriJinja.render("{{ [range(3)] }}|{{ {'a': range(3)} }}"))
      assert_equal("0|3|1|1|1|0", KrikriJinja.render(
        "{{ range(3).start }}|{{ range(3).stop }}|{{ range(3).step }}|{{ range(3).index(1) }}|{{ range(3).count(1) }}|{{ range(3).count(5) }}"))
      assert_equal("5 is not in range", gap_error("{{ range(3).index(5) }}").raw_message)
      assert_equal("Object of type range is not JSON serializable", gap_error("{{ range(3)|tojson }}").raw_message)
    end

    it "handles huge ranges without materializing them" do
      assert_equal("1000000000000|True|999999999999|0|999999999999|range(5, 10)|range(0, 1000000000000, 1000000000)",
        KrikriJinja.render("{{ range(10**12)|length }}|{{ 5 in range(10**12) }}|{{ range(10**12)[-1] }}|{{ range(10**12)|first }}|{{ range(10**12)|last }}|{{ range(10**12)[5:10] }}|{{ range(10**12)[::1000000000] }}"))
      assert_equal("1000000000000|True", KrikriJinja.render("{{ range(10**12)|count }}|{{ 5 in range(10**12) }}"))
    end

    it "validates range arguments with Python's messages" do
      assert_equal("range expected at least 1 argument, got 0", gap_error("{{ range() }}").raw_message)
      assert_equal("range expected at most 3 arguments, got 4", gap_error("{{ range(1,2,3,4) }}").raw_message)
      assert_equal("'float' object cannot be interpreted as an integer", gap_error("{{ range(1.5) }}").raw_message)
      assert_equal("range() arg 3 must not be zero", gap_error("{{ range(2, 10, 0) }}").raw_message)
    end
  end

  describe "opaque values in render_parsed_result and to_json_any" do
    let(engine) { KrikriJinja::Engine.new }

    it "keeps opaque values native at the top level and nested in containers" do
      entries = [
        {"{{ range(3) }}", "{{ [range(3)] }}", "{{ {'a': range(3)} }}", KrikriJinja::RangeValue, "range"},
        {"{% set ns = namespace(a=1) %}{{ ns }}", "{% set ns = namespace(a=1) %}{{ [ns] }}", "{% set ns = namespace(a=1) %}{{ {'a': ns} }}", KrikriJinja::Namespace, "Namespace"},
        {"{% set c = cycler('a','b') %}{{ c }}", "{% set c = cycler('a','b') %}{{ [c] }}", "{% set c = cycler('a','b') %}{{ {'a': c} }}", KrikriJinja::Cycler, "Cycler"},
        {"{% set j = joiner('-') %}{{ j }}", "{% set j = joiner('-') %}{{ [j] }}", "{% set j = joiner('-') %}{{ {'a': j} }}", KrikriJinja::Joiner, "Joiner"},
        {"{% macro m() %}{% endmacro %}{{ m }}", "{% macro m() %}{% endmacro %}{{ [m] }}", "{% macro m() %}{% endmacro %}{{ {'a': m} }}", KrikriJinja::MacroCallable, "Macro"},
        {"{% for i in [1] %}{{ loop }}{% endfor %}", "{% for i in [1] %}{{ [loop] }}{% endfor %}", "{% for i in [1] %}{{ {'a': loop} }}{% endfor %}", KrikriJinja::LoopObject, "LoopContext"},
      ]
      entries.each do |(top_template, list_template, dict_template, klass, type_name)|
        result = engine.render_result(top_template)
        assert(result.value.raw.class == klass, "expected #{klass} for #{top_template}, got #{result.value.raw.class}")
        top_err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.to_json_any(result.value) }
        assert(top_err.raw_message.includes?("'#{type_name}'"), top_err.raw_message)

        list_result = engine.render_result(list_template)
        assert(list_result.value.raw.as(Array)[0].raw.class == klass)
        assert_raises(KrikriJinja::TemplateError) { KrikriJinja.to_json_any(list_result.value) }

        dict_result = engine.render_result(dict_template)
        assert(dict_result.value.raw.as(Hash)["a"].raw.class == klass)
        assert_raises(KrikriJinja::TemplateError) { KrikriJinja.to_json_any(dict_result.value) }
      end
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.evaluate_expression_result("range(3)") }
      assert(err.raw_message.includes?("'range'"), err.raw_message)
    end
  end
end
