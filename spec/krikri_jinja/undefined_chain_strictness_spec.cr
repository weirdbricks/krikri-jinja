require "../spec_helper"
require "../../src/krikri_jinja"

# krikri #30: a chain off a strict undefined must stay strict through EVERY
# access route (attribute, item, slice), even when the engine's own undefined
# is lenient - `strict_subscripts` and `undefined_propagation` both mint
# strict chainable undefineds in a lenient engine, and rebuilding the chain
# from the environment's undefined (the old getattr path) demoted it to the
# lenient sentinel: `{{ items[9].foo }}` rendered "" while
# `{{ items[9][0] }}` raised "list object has no element 9".
private def chain_strict_subscript_engine : KrikriJinja::Engine
  engine = KrikriJinja::Engine.new(nil, undefined: KrikriJinja::Undefined.new(chainable: true))
  engine.strict_subscripts = true
  engine
end

describe "undefined chain strictness" do
  it "keeps every access route off a strict subscript miss strict in a lenient chainable engine" do
    engine = chain_strict_subscript_engine
    vars = KrikriJinja.context({"items" => [1, 2, 3]})
    ["{{ items[9] }}", "{{ items[9].foo }}", "{{ items[9].foo.bar }}",
     "{{ items[9]['k'] }}", "{{ items[9][0] }}", "{{ items[9][0:1] }}"].each do |source|
      err = assert_raises(KrikriJinja::TemplateError) do
        engine.render_string(source, vars)
      end
      assert_equal("list object has no element 9", err.raw_message, source)
      assert_equal(KrikriJinja::ErrorKind::Undefined, err.kind, source)
    end
  end

  it "names the attribute a chain reached from when the miss carries no name" do
    engine = chain_strict_subscript_engine
    vars = KrikriJinja.context({"items" => [1, 2, 3]})
    err = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string("{{ items[9].foo }}", vars)
    end
    assert_equal("foo", err.undefined_name)
    err = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string("{{ items[9][0] }}", vars)
    end
    assert_equal("value", err.undefined_name)
  end

  it "keeps the chain lenient without strict_subscripts" do
    engine = KrikriJinja::Engine.new(nil, undefined: KrikriJinja::Undefined.new(chainable: true))
    vars = KrikriJinja.context({"items" => [1, 2, 3]})
    assert_equal("", engine.render_string("{{ items[9].foo }}", vars))
    assert_equal("D", engine.render_string("{{ items[9].foo | default('D') }}", vars))
  end

  it "keeps a propagated undefined strict through an attribute chain" do
    engine = KrikriJinja::Engine.new
    engine.undefined_propagation = true
    engine.undefined_hook = ->(_kind : String, name : String, value : KrikriJinja::AnyValue, _args : Array(KrikriJinja::AnyValue), _kwargs : Hash(String, KrikriJinja::AnyValue)) do
      if name == "strict"
        raise KrikriJinja::TemplateError.new("'hidden' is undefined", 0, kind: KrikriJinja::ErrorKind::Undefined)
      end
      value
    end
    engine.register_filter("strict") { |value, _args, _kwargs, _ctx| value }
    engine.register_filter("default") do |value, args, _kwargs, _ctx|
      value.raw.is_a?(KrikriJinja::Undefined) ? args[0] : value
    end
    engine.undefined_value_filters = Set{"default"}
    assert_equal("D", engine.render_string("{{ ('x' | strict).foo | default('D') }}"))
    err = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string("{{ ('x' | strict).foo }}")
    end
    assert_equal("'hidden' is undefined", err.raw_message)
    assert_equal(KrikriJinja::ErrorKind::Undefined, err.kind)
  end
end
