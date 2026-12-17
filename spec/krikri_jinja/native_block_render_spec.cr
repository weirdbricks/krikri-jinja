require "../spec_helper"
require "../../src/krikri_jinja"

# Ansible's native typing keys on the template's runtime output chunks: a
# render (or set block body) that emits exactly one `{{ }}` output node and
# no literal text keeps that chunk's native container/scalar type. The plain
# string render API still returns text, and a host's finalize hook is still
# called with the pre-stringify values (the krikri chunk-capture contract).
private def native_value_of(engine : KrikriJinja::Engine, template : String) : KrikriJinja::AnyValue
  engine.render_value(template)
end

describe "native block and set rendering" do
  let(engine) { KrikriJinja::Engine.new }

  it "renders a set-assignment container natively (BW-001, BW-002, BW-016)" do
    list = native_value_of(engine, "{% set x = [1, 2] %}{{ x }}").raw
    assert_equal([1_i64, 2_i64], list.as(Array).map { |v| v.raw.as(Int64) })

    dict = native_value_of(engine, "{% set x = {'a': 1} %}{{ x }}").raw.as(Hash)
    assert_equal(1_i64, dict[KrikriJinja.dict_key(KrikriJinja::AnyValue.new("a"))].raw.as(Int64))

    strings = native_value_of(engine, "{% set x = ['a', 'b'] %}{{ x }}").raw
    assert_equal(["a", "b"], strings.as(Array).map { |v| v.raw.as(String) })
  end

  it "renders a tuple natively, as a tuple or a list under host finalize (BW-003)" do
    tuple = native_value_of(engine, "{% set x = (1, 2) %}{{ x }}").raw
    assert_equal([1_i64, 2_i64], tuple.as(KrikriJinja::TupleValue).items.map { |v| v.raw.as(Int64) })

    finalizing = KrikriJinja::Engine.new
    finalizing.finalize = ->(value : KrikriJinja::AnyValue) do
      raw = value.raw
      if raw.is_a?(KrikriJinja::TupleValue)
        KrikriJinja::AnyValue.new(raw.items)
      elsif raw.nil?
        KrikriJinja::AnyValue.new("")
      else
        value
      end
    end
    list = native_value_of(finalizing, "{% set x = (1, 2) %}{{ x }}").raw
    assert_equal([1_i64, 2_i64], list.as(Array).map { |v| v.raw.as(Int64) })
  end

  it "keeps the string render API as text and calls finalize with raw containers" do
    seen = [] of KrikriJinja::AnyV
    hook_engine = KrikriJinja::Engine.new
    hook_engine.finalize = ->(value : KrikriJinja::AnyValue) do
      seen << value.raw
      value
    end
    assert_equal("[1, 2]", hook_engine.render_string("{% set x = [1, 2] %}{{ x }}"))
    assert(seen.any?(Array))
  end

  it "captures set-block containers natively (WS-025, WS-026)" do
    template = "{% set x %}{{ [1, 2] }}{% endset %}{{ x is string }}:{{ x | length }}"
    assert_equal("False:2", engine.render_string(template))

    full = "{% set x %}{{ [1, 2] }}{% endset %}{{ x }}"
    value = native_value_of(engine, full).raw
    assert_equal([1_i64, 2_i64], value.as(Array).map { |v| v.raw.as(Int64) })
  end

  it "keeps literal text in a set block a string" do
    value = native_value_of(engine, "{% set x %}A{% endset %}{{ x }}").raw
    assert_equal("A", value.as(String))
    joined = native_value_of(engine, "{% set x = [1, 2] %}{{ x }} tail").raw
    assert_equal("[1, 2] tail", joined.as(String))
  end

  it "returns rendered text when a template emits no output chunk" do
    value = native_value_of(engine, "{% set x = [1, 2] %}").raw
    assert_equal("", value.as(String))
  end

  it "exposes the same native typing on parsed templates" do
    node = KrikriJinja::Parser.parse("{% set x = [1, 2] %}{{ x }}", KrikriJinja::LexerOptions.new)
    value = engine.render_parsed_value(node, {} of String => KrikriJinja::AnyValue).raw
    assert_equal([1_i64, 2_i64], value.as(Array).map { |v| v.raw.as(Int64) })
  end
end
