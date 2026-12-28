require "../spec_helper"
require "../../src/krikri_jinja"

# TF-030: an integer subscript must not hit a string key "1" via the legacy
# plain-string fallback that exists for host dicts whose YAML integer keys
# were flattened by the JSON round trip. Real Jinja2/ansible fail with
# "dict object has no element 1" / "object of type 'dict' has no attribute 1".
describe "dict key type fidelity" do
  it "does not let an integer key match the literal string key '1' (TF-030)" do
    assert_equal("", KrikriJinja.render("{{ {'1': 'str-key'}[1] }}"))
    engine = KrikriJinja::Engine.new(undefined: KrikriJinja::StrictUndefined.new)
    err = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string("{{ {'1': 'str-key'}[1] }}", {} of String => KrikriJinja::AnyValue)
    end
    assert_equal("dict object has no element 1", err.raw_message)
  end

  it "still lets default consume that failed subscript" do
    assert_equal("d", KrikriJinja.render("{{ {'1': 'str-key'}[1] | default('d') }}"))
  end

  it "still resolves the string key itself" do
    assert_equal("str-key", KrikriJinja.render("{{ {'1': 'str-key'}['1'] }}"))
    assert_equal("str-key", KrikriJinja.render("{% set d = {'1': 'str-key'} %}{{ d['1'] }}"))
  end

  it "keeps engine literal int keys working and rendering natively (TF-013..TF-016)" do
    assert_equal("a", KrikriJinja.render("{{ {1: 'a'}[1] }}"))
    assert_equal("{1: 'a', 2: 'b'}", KrikriJinja.render("{{ {1: 'a', 2: 'b'} }}"))
    assert_equal("{'a': 1, 2: 'b'}", KrikriJinja.render("{{ {'a': 1, 2: 'b'} }}"))
    assert_equal("False", KrikriJinja.render("{{ '1' in {1: 'a'} }}"))
    assert_equal("False", KrikriJinja.render("{{ 1 in {'1': 'a'} }}"))
    assert_equal("True", KrikriJinja.render("{{ '1' in {'1': 'a'} }}"))
  end

  it "does not match host plain string keys by an integer subscript (issue #25)" do
    host = KrikriJinja::AnyValue.new({
      "7"  => KrikriJinja::AnyValue.new("seven"),
      "10" => KrikriJinja::AnyValue.new("ten"),
    } of String => KrikriJinja::AnyValue)
    assert_equal("|miss|x", KrikriJinja.render("{{ d[10] }}|{{ d.get(10, 'miss') }}|{{ d[10] | default('x') }}",
      {"d" => host}))
    assert_equal("seven|ten", KrikriJinja.render("{{ d['7'] }}|{{ d['10'] }}", {"d" => host}))
    strict = KrikriJinja::Engine.new(undefined: KrikriJinja::StrictUndefined.new)
    err = assert_raises(KrikriJinja::TemplateError) do
      strict.render_string("{{ d[10] }}", {"d" => host})
    end
    assert_equal("dict object has no element 10", err.raw_message)
  end

  it "matches host typed keys encoded like YAML vars by value" do
    ten = KrikriJinja.dict_key(KrikriJinja::AnyValue.new(10_i64))
    seven_str = KrikriJinja.dict_key(KrikriJinja::AnyValue.new("7"))
    host = KrikriJinja::AnyValue.new({
      seven_str => KrikriJinja::AnyValue.new("seven"),
      ten       => KrikriJinja::AnyValue.new("ten"),
    } of String => KrikriJinja::AnyValue)
    assert_equal("ten|ten|ten", KrikriJinja.render("{{ d[10] }}|{{ d.get(10) }}|{{ d[10] | default('x') }}",
      {"d" => host}))
    assert_equal("seven", KrikriJinja.render("{{ d['7'] }}", {"d" => host}))
    assert_equal("", KrikriJinja.render("{{ d['10'] }}", {"d" => host}))
    assert_equal("False", KrikriJinja.render("{{ d['10'] is defined }}", {"d" => host}))
  end

  it "keeps int, float, bool and string keys distinct from literals and vars (issue #25)" do
    assert_equal("a|D|a", KrikriJinja.render("{{ {1: 'a'}[1] }}|{{ {'1': 'a'}[1] | default('D') }}|{{ {'1': 'a'}['1'] }}"))
    assert_equal("a|a|a|D", KrikriJinja.render("{{ {8.0: 'a'}[8.0] }}|{{ {8.0: 'a'}[8] }}|{{ {'8.0': 'a'}['8.0'] }}|{{ {'8.0': 'a'}[8.0] | default('D') }}"))
    assert_equal("a|a|D", KrikriJinja.render("{{ {true: 'a'}[true] }}|{{ {true: 'a'}[1] }}|{{ {true: 'a'}['true'] | default('D') }}"))

    d_str = KrikriJinja::AnyValue.new({"1" => KrikriJinja::AnyValue.new("str1")} of String => KrikriJinja::AnyValue)
    d_int = KrikriJinja::AnyValue.new({
      KrikriJinja.dict_key(KrikriJinja::AnyValue.new(1_i64)) => KrikriJinja::AnyValue.new("int1"),
    } of String => KrikriJinja::AnyValue)
    assert_equal("D|False|str1", KrikriJinja.render("{{ d[iv] | default('D') }}|{{ d[iv] is defined }}|{{ d['1'] }}",
      {"d" => d_str, "iv" => KrikriJinja::AnyValue.new(1_i64)}))
    assert_equal("int1|True|D", KrikriJinja.render("{{ d[iv] }}|{{ d[iv] is defined }}|{{ d['1'] | default('D') }}",
      {"d" => d_int, "iv" => KrikriJinja::AnyValue.new(1_i64)}))
  end

  it "does not leak the literal-key encoding into rendering, iteration or JSON" do
    assert_equal("1", KrikriJinja.render("{% for k in {'1': 'x'} %}{{ k }}{% endfor %}"))
    assert_equal("1", KrikriJinja.render("{{ {'1': 'x'} | dictsort | map('first') | join(',') }}"))
    assert_equal("1", KrikriJinja.render("{{ {'1': 'x'} | list | join(',') }}"))
    assert_equal("{\"1\": \"x\"}", KrikriJinja.render("{{ {'1': 'x'} | tojson }}"))
    assert_equal("{\"1\":\"x\"}", KrikriJinja.evaluate_expression("{'1': 'x'}").not_nil!.to_json)
  end

  it "allows popping a literal numeric string key" do
    assert_equal("x|0", KrikriJinja.render("{% set d = {'1': 'x'} %}{{ d.pop('1') }}|{{ d | length }}"))
  end
end
