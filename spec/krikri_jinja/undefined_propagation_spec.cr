require "../spec_helper"
require "../../src/krikri_jinja"

describe KrikriJinja do
  it "compares members of containers by identity first" do
    undefined = KrikriJinja::AnyValue.new(KrikriJinja::StrictUndefined.new("nope"))
    list = KrikriJinja::AnyValue.new([undefined, KrikriJinja::AnyValue.new("b")])
    assert KrikriJinja.values_equal(list, list)
    refute KrikriJinja.values_equal(list, KrikriJinja::AnyValue.new([] of KrikriJinja::AnyValue))
    other = KrikriJinja::AnyValue.new([KrikriJinja::AnyValue.new("a"), KrikriJinja::AnyValue.new("b")])
    assert_raises(KrikriJinja::TemplateError) { KrikriJinja.values_equal(list, other) }
  end

  describe "undefined propagation setting" do
    it "stays off by default" do
      engine = KrikriJinja::Engine.new
      assert_equal(false, engine.undefined_propagation)
      assert_equal("[Undefined, 'b']", engine.render_string("{{ [missing, 'b'] | string }}"))
      assert_equal("", engine.render_string("{{ missing | upper }}"))
    end

    it "propagates an undefined container member through a filter" do
      engine = KrikriJinja::Engine.new
      engine.undefined_propagation = true
      engine.register_filter("default") do |value, args, _kwargs, _ctx|
        value.raw.is_a?(KrikriJinja::Undefined) ? args[0] : value
      end
      engine.undefined_value_filters = Set{"default"}
      engine.undefined_argument_filters = Set{"default"}
      assert_equal("D", engine.render_string("{{ [missing, 'b'] | string | default('D') }}"))
      error = assert_raises(KrikriJinja::TemplateError) do
        engine.render_string("{{ [missing, 'b'] | string }}")
      end
      assert_equal(KrikriJinja::ErrorKind::Undefined, error.kind)
      assert_equal("'missing' is undefined", error.raw_message)
    end

    it "reads only the named attribute of each item" do
      engine = KrikriJinja::Engine.new
      engine.undefined_propagation = true
      rows = "[{'n': 1, 'v': missing}, {'n': 2, 'v': 5}]"
      assert_equal("3", engine.render_string("{{ #{rows} | sum(attribute='n') }}"))
      assert_equal("2", engine.render_string("{{ (#{rows} | max(attribute='n')).n }}"))
      assert_raises(KrikriJinja::TemplateError) { engine.render_string("{{ #{rows} | sum(attribute='v') }}") }
    end

    it "propagates a direct undefined value and argument without running the filter" do
      engine = KrikriJinja::Engine.new
      engine.undefined_propagation = true
      engine.register_filter("default") do |value, args, _kwargs, _ctx|
        value.raw.is_a?(KrikriJinja::Undefined) ? args[0] : value
      end
      engine.undefined_value_filters = Set{"default"}
      engine.undefined_argument_filters = Set{"default"}
      ran = false
      engine.register_filter("probe") do |value, _args, _kwargs, _ctx|
        ran = true
        value
      end
      assert_equal("D", engine.render_string("{{ missing | probe | default('D') }}"))
      assert_equal(false, ran)
      assert_equal("D", engine.render_string("{{ 'x' | probe(missing) | default('D') }}"))
      assert_equal(false, ran)
      assert_equal("D", engine.render_string("{{ 'x' | probe(k=missing) | default('D') }}"))
      assert_equal(false, ran)
    end

    it "honors the host's value and argument tolerant filter names" do
      engine = KrikriJinja::Engine.new
      engine.undefined_propagation = true
      ran = false
      engine.register_filter("keep") do |value, _args, _kwargs, _ctx|
        ran = true
        value
      end
      engine.undefined_value_filters = Set{"keep"}
      assert_equal("", engine.render_string("{{ missing | keep }}"))
      assert_equal(true, ran)
      ran = false
      engine.undefined_value_filters = Set(String).new
      assert_equal("", engine.render_string("{{ missing | keep }}"))
      assert_equal(false, ran)
    end

    it "reads nested undefined through a filter that inspects a container" do
      engine = KrikriJinja::Engine.new
      engine.undefined_propagation = true
      error = assert_raises(KrikriJinja::TemplateError) do
        engine.render_string("{{ {'k': missing} | string }}")
      end
      assert_equal(KrikriJinja::ErrorKind::Undefined, error.kind)
      assert_equal("'missing' is undefined", error.raw_message)
      error = assert_raises(KrikriJinja::TemplateError) do
        engine.render_string("{{ ('a', missing) | list }}")
      end
      assert_equal(KrikriJinja::ErrorKind::Undefined, error.kind)
    end

    it "lets length read a container without touching its members" do
      engine = KrikriJinja::Engine.new
      engine.undefined_propagation = true
      assert_equal("2", engine.render_string("{{ [missing, 'b'] | length }}"))
      strict = KrikriJinja::Engine.new(nil, undefined: KrikriJinja::StrictUndefined.new)
      strict.undefined_propagation = true
      assert_raises(KrikriJinja::TemplateError) { strict.render_string("{{ missing | length }}") }
    end

    it "calls the host hook before a filter and turns its undefined error into propagation" do
      engine = KrikriJinja::Engine.new
      engine.undefined_propagation = true
      seen = [] of String
      engine.undefined_hook = ->(kind : String, name : String, value : KrikriJinja::AnyValue, _args : Array(KrikriJinja::AnyValue), _kwargs : Hash(String, KrikriJinja::AnyValue)) do
        seen << "#{kind}:#{name}"
        if name == "strict"
          raise KrikriJinja::TemplateError.new("'hidden' is undefined", 0, kind: KrikriJinja::ErrorKind::Undefined)
        end
        value
      end
      engine.register_filter("default") do |value, args, _kwargs, _ctx|
        value.raw.is_a?(KrikriJinja::Undefined) ? args[0] : value
      end
      engine.register_filter("strict") { |value, _args, _kwargs, _ctx| value }
      engine.undefined_value_filters = Set{"default"}
      assert_equal("D", engine.render_string("{{ 'x' | strict | default('D') }}"))
      assert_equal(["filter:strict", "filter:default"], seen)
    end

    it "calls the hook for tests and keeps an undefined error's kind" do
      engine = KrikriJinja::Engine.new
      engine.undefined_propagation = true
      engine.undefined_hook = ->(kind : String, name : String, value : KrikriJinja::AnyValue, _args : Array(KrikriJinja::AnyValue), _kwargs : Hash(String, KrikriJinja::AnyValue)) do
        if kind == "test" && name == "boom"
          raise KrikriJinja::TemplateError.new("'gone' is undefined", 0, kind: KrikriJinja::ErrorKind::Undefined)
        end
        value
      end
      engine.register_test("boom") { |_v, _a, _k, _c| true }
      error = assert_raises(KrikriJinja::TemplateError) do
        engine.render_string("{{ 'x' is boom }}")
      end
      assert_equal(KrikriJinja::ErrorKind::Undefined, error.kind)
      assert_equal("'gone' is undefined", error.raw_message)
    end

    it "copies the settings to derived engines" do
      engine = KrikriJinja::Engine.new
      engine.undefined_propagation = true
      engine.undefined_value_filters = Set{"keep"}
      copy = engine.with_undefined(KrikriJinja::Undefined.new)
      assert_equal(true, copy.undefined_propagation)
      assert_equal(true, copy.undefined_value_filters.includes?("keep"))
    end
  end
end
