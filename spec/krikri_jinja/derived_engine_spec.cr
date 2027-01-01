require "../spec_helper"

# Derived engines (`with_undefined` and `KrikriJinja.derive_engine`) are built
# by dup'ing the source engine, so every feature property is inherited
# automatically while the mutable state (globals/filters/tests hashes, the
# undefined filter sets, caches, lock) is re-owned. These specs pin both
# halves of that contract: properties carry over, and registering anything on
# one side never mutates the other (krikri #93).
describe "KrikriJinja derived engine feature inheritance" do
  it "copies every feature property through with_undefined" do
    engine = KrikriJinja::Engine.new
    engine.finalize = ->(value : KrikriJinja::AnyValue) { value }
    engine.dict_pair_unpacking = true
    engine.strict_subscripts = true
    engine.i18n_trimmed = true
    engine.bound_method_text = ->(_method : KrikriJinja::BoundMethod) { "<method>" }
    engine.bound_method_json = ->(_method : KrikriJinja::BoundMethod) { JSON::Any.new("<method>") }
    engine.undefined_propagation = true
    engine.undefined_value_filters = Set{"keep_value"}
    engine.undefined_argument_filters = Set{"keep_args"}
    engine.undefined_hook = ->(_kind : String, _name : String, value : KrikriJinja::AnyValue, _args : Array(KrikriJinja::AnyValue), _kwargs : Hash(String, KrikriJinja::AnyValue)) { value }

    copy = engine.with_undefined(KrikriJinja::Undefined.new)

    assert_equal(true, copy.finalize == engine.finalize)
    assert_equal(true, copy.dict_pair_unpacking)
    assert_equal(true, copy.strict_subscripts)
    assert_equal(true, copy.i18n_trimmed)
    assert_equal(true, copy.bound_method_text == engine.bound_method_text)
    assert_equal(true, copy.bound_method_json == engine.bound_method_json)
    assert_equal(true, copy.undefined_propagation)
    assert_equal(true, copy.undefined_value_filters.includes?("keep_value"))
    assert_equal(true, copy.undefined_argument_filters.includes?("keep_args"))
    assert_equal(true, copy.undefined_hook == engine.undefined_hook)

    strict = engine.with_undefined(KrikriJinja::StrictUndefined.new)
    assert_equal(true, strict.undefined.strict?)
  end

  it "keeps the undefined filter sets independent from the source" do
    engine = KrikriJinja::Engine.new
    engine.undefined_value_filters = Set{"keep_value"}
    engine.undefined_argument_filters = Set{"keep_args"}

    copy = engine.with_undefined(KrikriJinja::Undefined.new)
    copy.undefined_value_filters.add("only_derived")
    copy.undefined_argument_filters.add("only_derived")

    assert_equal(true, copy.undefined_value_filters.includes?("only_derived"))
    assert_equal(false, engine.undefined_value_filters.includes?("only_derived"))
    assert_equal(true, copy.undefined_argument_filters.includes?("only_derived"))
    assert_equal(false, engine.undefined_argument_filters.includes?("only_derived"))
  end

  it "keeps the registered globals/filters/tests hashes independent" do
    engine = KrikriJinja::Engine.new
    engine.register_filter("iso_src_filter") { |value, _args, _kwargs, _ctx| value }
    engine.register_test("iso_src_test") { |_value, _args, _kwargs, _ctx| true }
    engine.register_global("iso_src_global", 1)

    copy = engine.with_undefined(KrikriJinja::Undefined.new)
    assert_equal(true, copy.known_filter?("iso_src_filter"))
    assert_equal(true, copy.known_test?("iso_src_test"))
    assert_equal(true, copy.globals.has_key?("iso_src_global"))

    copy.register_filter("iso_derived_filter") { |value, _args, _kwargs, _ctx| value }
    copy.register_test("iso_derived_test") { |_value, _args, _kwargs, _ctx| true }
    copy.register_global("iso_derived_global", 2)

    assert_equal(true, copy.known_filter?("iso_derived_filter"))
    assert_equal(false, engine.known_filter?("iso_derived_filter"))
    assert_equal(false, engine.known_test?("iso_derived_test"))
    assert_equal(false, engine.globals.has_key?("iso_derived_global"))

    engine.register_filter("iso_src_only_filter") { |value, _args, _kwargs, _ctx| value }
    assert_equal(true, engine.known_filter?("iso_src_only_filter"))
    assert_equal(false, copy.known_filter?("iso_src_only_filter"))
  end

  it "inherits default-engine registrations through derive_engine without mutating it" do
    KrikriJinja.default_engine.register_filter("iso_default_filter") do |value, _args, _kwargs, _ctx|
      value
    end
    derived = KrikriJinja.derive_engine

    assert_equal(true, derived.known_filter?("iso_default_filter"))

    derived.register_filter("iso_derived_only") { |value, _args, _kwargs, _ctx| value }
    assert_equal(true, derived.known_filter?("iso_derived_only"))
    assert_equal(false, KrikriJinja.default_engine.known_filter?("iso_derived_only"))
    assert_equal("A", derived.render_string("{{ 'a' | upper }}"))
  end
end
