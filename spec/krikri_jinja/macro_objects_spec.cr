require "../spec_helper"

private class HostMethodError < KrikriJinja::TemplateError
  def initialize
    super("no methods in JSON", 0)
  end
end

private def hooked_engine
  engine = KrikriJinja::Engine.new
  engine.bound_method_text = ->(m : KrikriJinja::BoundMethod) { "<#{m.owner_type}.#{m.name} of #{KrikriJinja.stringify(m.owner)}>" }
  engine.bound_method_json = ->(_m : KrikriJinja::BoundMethod) : JSON::Any { raise HostMethodError.new }
  engine
end

describe "nested call blocks" do
  it "keeps each caller its own" do
    template = "{% macro c() %}{% for i in [1,2] %}{{ caller(i) }}{% endfor %}{% endmacro %}" \
               "{% call(v) c() %}{% call(q) c() %}{{ v }}{{ q }},{% endcall %}{% endcall %}"
    assert_equal("11,12,21,22,", KrikriJinja.render(template))
  end

  it "does not hand the caller on to macros called inside" do
    template = "{% macro p() %}{{ caller is defined }}{% endmacro %}{% macro c() %}{{ p() }}{{ caller() }}{% endmacro %}" \
               "{% call c() %}{{ p() }}{% endcall %}"
    assert_equal("FalseFalse", KrikriJinja.render(template))
  end

  it "gives endless recursion the recursion error" do
    ["{% macro m() %}{% call m() %}{{ caller() }}{% endcall %}{% endmacro %}{{ m() }}",
     "{% macro m() %}{{ caller() }}{% call m() %}x{% endcall %}{% endmacro %}{% call m() %}y{% endcall %}",
     "{% macro c() %}{{ caller(caller) }}{% endmacro %}{% call(f) c() %}{{ f(f) }}{% endcall %}"].each do |template|
      assert_includes(error_of(template).raw_message, "maximum recursion depth exceeded")
    end
  end

  it "does not spend the macro nesting limit on call bodies" do
    template = "{% macro w() %}{{ caller() }}{% endmacro %}" \
               "{% macro r(n) %}{% call w() %}{% if n %}{{ r(n - 1) }}{% endif %}.{% endcall %}{% endmacro %}{{ r(45) }}"
    assert_equal("." * 46, KrikriJinja.render(template))
  end

  it "reuses the parse-time flags when the call block renders repeatedly" do
    template = "{% macro m() %}[{{ caller(1, 2, k=3) }}]{% endmacro %}" \
               "{% for i in [1, 2] %}{% call(v) m() %}{{ v }}|{{ varargs }}|{{ kwargs }}{% endcall %}{% endfor %}"
    assert_equal("[1|(2,)|{'k': 3}][1|(2,)|{'k': 3}]", KrikriJinja.render(template))
  end
end

describe "macro arguments" do
  it "words argument errors like Jinja2" do
    assert_includes(error_of("{% macro m() %}{% endmacro %}{{ m(1) }}").raw_message, "macro 'm' takes not more than 0 argument(s)")
    assert_includes(error_of("{% macro m() %}{% endmacro %}{{ m(z=1) }}").raw_message, "macro 'm' takes no keyword argument 'z'")
    assert_includes(error_of("{% macro m() %}{% endmacro %}{% call m() %}{% endcall %}").raw_message,
      "macro 'm' was invoked with two values for the special caller argument.")
    assert_includes(error_of("{% macro c() %}{{ caller(1) }}{% endmacro %}{% call c() %}{% endcall %}").raw_message,
      "macro None takes not more than 0 argument(s)")
    assert_includes(error_of("{% macro m() %}{{ caller() }}{% endmacro %}{{ m() }}").raw_message, "No caller defined")
  end

  it "exposes the documented attributes of an imported macro" do
    loader = KrikriJinja::DictLoader.new({"l" => "{% macro m(a, b=1) %}{{ varargs }}{{ caller }}{% endmacro %}"})
    rendered = KrikriJinja::Engine.new(loader).render_string(
      "{% from 'l' import m %}{{ m.name }} {{ m.arguments }} {{ m.catch_kwargs }} {{ m.catch_varargs }} {{ m.caller }} {{ m }}")
    assert_equal("m ('a', 'b') False True True <Macro 'm'>", rendered)
  end
end

describe "bound methods" do
  it "prints Python's text with a fixed address" do
    assert_equal("<built-in method upper of str object at 0x0> <built-in method fromkeys of type object at 0x0>",
      KrikriJinja.render("{{ 'a'.upper }} {{ {}.fromkeys }}"))
  end

  it "carries its owner and name" do
    value = KrikriJinja::Engine.new.evaluate_expression("{'a': 1}.items")
    method = value.raw.as(KrikriJinja::BoundMethod)
    assert_equal({"dict", "items"}, {method.owner_type, method.name})
    assert_equal(1, method.owner.raw.as(Hash).size)
  end

  it "takes the host's text wherever a method is stringified" do
    rendered = hooked_engine.render_string("{{ 'a'.upper }} {{ 'a'['lower']|string }} {{ 'a'|attr('title') }} " \
                                           "{{ ['b']|map(attribute='upper')|list }} {{ 'a'.upper() }}")
    assert_equal("<str.upper of a> <str.lower of a> <str.title of a> [<str.upper of b>] A", rendered)
  end

  it "keeps the host settings in derived engines and macros" do
    engine = hooked_engine.with_undefined(KrikriJinja::Undefined.new)
    assert_equal("<str.upper of a>", engine.render_string("{% macro m() %}{{ 'a'.upper }}{% endmacro %}{{ m() }}"))
  end

  it "refuses JSON with Python's message or the host's" do
    assert_includes(error_of("{{ 'a'.upper|tojson }}").raw_message, "Object of type builtin_function_or_method is not JSON serializable")
    assert_includes(error_of("{% for i in [1] %}{{ loop.cycle|tojson }}{% endfor %}").raw_message, "Object of type method is not JSON serializable")
    ["{{ 'a'.upper|tojson }}", "{{ [{'k': 'a'.upper}]|tojson }}"].each do |template|
      assert_raises(HostMethodError) { hooked_engine.render_string(template) }
    end
    value = hooked_engine.evaluate_expression("'a'.upper")
    assert_raises(HostMethodError) { KrikriJinja.to_json_any(value) }
  end

  it "compares like Python" do
    assert_equal("True False True False False", KrikriJinja.render(
      "{% set l = [] %}{{ 'a'.upper == 'a'.upper }} {{ [].append == [].append }} {{ l.append == l.append }} " \
      "{{ 'a'.upper is sameas 'a'.upper }} {{ l.append is sameas l.append }}"))
    assert_includes(error_of("{{ ['b'.upper, 'a'.upper]|sort }}").raw_message,
      "'<' not supported between instances of 'builtin_function_or_method' and 'builtin_function_or_method'")
  end
end
