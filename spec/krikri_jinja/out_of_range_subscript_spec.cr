require "../spec_helper"
require "../../src/krikri_jinja"

# Verified against real Jinja2 3.1.6: with Undefined (the default env), an
# out-of-range list/tuple/range index or an integer subscript of None renders
# empty and is consumed by default(); with StrictUndefined it raises with
# Jinja's message ("list object has no element 9", etc.). A missing dict KEY
# stays the lenient undefined in both.
private def strict_render(source : String, vars = {} of String => String) : String
  engine = KrikriJinja::Engine.new(nil, {} of String => KrikriJinja::AnyV,
    KrikriJinja::LexerOptions.new, false, KrikriJinja::StrictUndefined.new)
  engine.render_string(source, KrikriJinja.context(vars))
end

describe KrikriJinja do
  describe "out-of-range subscripts" do
    it "is strict in a lenient engine with strict_subscripts, also in a derived one" do
      engine = KrikriJinja::Engine.new
      engine.strict_subscripts = true
      vars = KrikriJinja.context({"items" => [1, 2, 3]})
      [engine, engine.with_undefined(KrikriJinja::Undefined.new)].each do |each_engine|
        ["{{ items[9] }}", "{{ items[9] or 1 }}", "{{ range(3)[9] or 1 }}"].each do |source|
          error = assert_raises(KrikriJinja::TemplateError) { each_engine.render_string(source, vars) }
          assert_match(/has no element 9/, error.message.to_s)
        end
        assert_equal("D", each_engine.render_string("{{ items[9] | default('D') }}{{ nope }}", vars))
      end
    end

    it "renders empty for a lenient out-of-range list index" do
      ctx = KrikriJinja.context({"items" => [1, 2, 3]})
      assert_equal("", KrikriJinja.render("{{ items[9] }}", ctx))
      assert_equal("", KrikriJinja.render("{{ items[-9] }}", ctx))
    end

    it "raises with StrictUndefined on out-of-range list indexes" do
      err = assert_raises(KrikriJinja::TemplateError) do
        strict_render("{{ items[9] }}", {"items" => [1, 2, 3]})
      end
      assert(err.message.not_nil!.includes?("list object has no element 9"))
      err2 = assert_raises(KrikriJinja::TemplateError) do
        strict_render("{{ items[-9] }}", {"items" => [1, 2, 3]})
      end
      assert(err2.message.not_nil!.includes?("list object has no element -9"))
    end

    it "raises with StrictUndefined on an out-of-range tuple index" do
      engine = KrikriJinja::Engine.new(nil, {} of String => KrikriJinja::AnyV,
        KrikriJinja::LexerOptions.new, false, KrikriJinja::StrictUndefined.new)
      node = KrikriJinja.parse_expression("pair[5]")
      err = assert_raises(KrikriJinja::TemplateError) do
        engine.evaluate_parsed(node, {"pair" => KrikriJinja::AnyValue.new(KrikriJinja::TupleValue.new([KrikriJinja::AnyValue.new(1_i64), KrikriJinja::AnyValue.new(2_i64)]))})
      end

      assert(err.message.not_nil!.includes?("tuple object has no element 5"))
    end

    it "still lets a default filter consume the out-of-range undefined" do
      ctx = KrikriJinja.context({"items" => [1, 2, 3]})
      assert_equal("x", KrikriJinja.render("{{ items[99] | default('x') }}", ctx))
      assert_equal("x", strict_render("{{ items[99] | default('x') }}", {"items" => [1, 2, 3]}))
    end

    it "raises for strict evaluate_parsed when the top-level result is out of range" do
      engine = KrikriJinja::Engine.new(nil, {} of String => KrikriJinja::AnyV,
        KrikriJinja::LexerOptions.new, false, KrikriJinja::StrictUndefined.new)
      node = KrikriJinja.parse_expression("items[9]")
      err = assert_raises(KrikriJinja::TemplateError) do
        engine.evaluate_parsed(node, {"items" => KrikriJinja.wrap_value([1, 2, 3])})
      end

      assert(err.message.not_nil!.includes?("list object has no element 9"))
    end

    it "renders empty for an integer subscript of a None base, raising only when strict" do
      ctx = KrikriJinja.context({"d" => nil})
      assert_equal("", KrikriJinja.render("{{ d[1] }}", ctx))
      err = assert_raises(KrikriJinja::TemplateError) do
        strict_render("{{ d[1] }}", {"d" => nil})
      end

      assert(err.message.not_nil!.includes?("None has no element 1"))
    end

    it "keeps a chained subscript off an out-of-range failure strict, preserving the original message" do
      ctx = KrikriJinja.context({"items" => [1, 2]})
      err = assert_raises(KrikriJinja::TemplateError) do
        KrikriJinja.render("{{ items[9][-1] }}", ctx)
      end

      assert(err.message.not_nil!.includes?("list object has no element 9"))
    end

    it "keeps a string key on a None base lenient (dict-miss convention)" do
      ctx = KrikriJinja.context({"d" => nil})
      assert_equal("", KrikriJinja.render("{{ d['k'] }}", ctx))
    end

    it "renders empty for a lenient out-of-range index into a lazy generator result" do
      ctx = KrikriJinja.context({"items" => [1, 2]})
      assert_equal("", KrikriJinja.render("{{ (items | unique)[2] }}", ctx))
      err = assert_raises(KrikriJinja::TemplateError) do
        strict_render("{{ (items | unique)[2] }}", {"items" => [1, 2]})
      end
      assert(err.message.not_nil!.includes?("list object has no element 2"))
    end

    it "keeps a missing dict key lenient" do
      ctx = KrikriJinja.context({"d" => {"a" => 1}})
      assert_equal("", KrikriJinja.render("{{ d['missing'] }}", ctx))
    end

    it "keeps in-range negative indexes working" do
      ctx = KrikriJinja.context({"items" => [1, 2, 3]})
      assert_equal("3", KrikriJinja.render("{{ items[-1] }}", ctx))
    end
  end
end

describe KrikriJinja do
  describe "generator stringification" do
    it "materializes a lazy generator for `~` concatenation like real Ansible" do
      assert_equal("['b', 'a']x", KrikriJinja.render("{{ l | unique ~ 'x' }}", {"l" => ["b", "a", "b"]}))
    end

    it "materializes a lazy generator for a bare render like real Ansible" do
      assert_equal("['b', 'a']", KrikriJinja.render("{{ l | unique }}", {"l" => ["b", "a", "b"]}))
    end
  end
end
