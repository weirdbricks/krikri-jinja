require "../spec_helper"
require "../../src/krikri_jinja"

# Regression specs for issue #20: class/static `dict.fromkeys` dispatch on
# the `dict` global, and str.format's `.attr` lookup using Python getattr
# only (never a mapping-key fallback).
describe KrikriJinja do
  describe "dict.fromkeys through the dict type global" do
    it "builds a dict with and without a fill value" do
      assert_equal("{'a': 1, 'b': 1}", KrikriJinja.render("{{ dict.fromkeys(['a','b'], 1) }}"))
      assert_equal("{'a': None, 'b': None}", KrikriJinja.render("{{ dict.fromkeys(['a','b']) }}"))
      assert_equal("{'a': None, 'b': None}", KrikriJinja.render("{{ dict.fromkeys('ab') }}"))
      assert_equal("{1: 0, None: 0}", KrikriJinja.render("{{ dict.fromkeys([1, none], 0) }}"))
    end

    it "is a built-in method of type, like Python" do
      assert_equal("<built-in method fromkeys of type object at 0x0>", KrikriJinja.render("{{ dict.fromkeys }}"))
      assert_equal("True", KrikriJinja.render("{{ dict.fromkeys is callable }}"))
    end

    it "rejects keywords and reports Python's argument errors" do
      {
        "{{ dict.fromkeys(['a'], value=1) }}" => "dict.fromkeys() takes no keyword arguments",
        "{{ dict.fromkeys() }}"               => "fromkeys expected at least 1 argument, got 0",
        "{{ dict.fromkeys([], 1, 2) }}"       => "fromkeys expected at most 2 arguments, got 3",
        "{{ dict.fromkeys(1) }}"              => "'int' object is not iterable",
        "{{ dict.fromkeys(none) }}"           => "'NoneType' object is not iterable",
        "{{ dict.fromkeys([[]]) }}"           => "unhashable type: 'list'",
      }.each do |template, message|
        assert_raises_message(KrikriJinja::TemplateError, message) { KrikriJinja.render(template) }
      end
    end
  end

  describe "str.format .attr lookup" do
    it "does not fall back to mapping keys" do
      assert_raises_message(KrikriJinja::TemplateError, "'dict' object has no attribute 'y'") do
        KrikriJinja.render("{{ '{x.y}'.format(x={'y': 3}) }}")
      end
      assert_raises_message(KrikriJinja::TemplateError, "'dict' object has no attribute 'y'") do
        KrikriJinja.render("{{ '{x.y}'.format(x=d) }}", {"d" => {"y" => 3}})
      end
      assert_raises_message(KrikriJinja::TemplateError, "'list' object has no attribute 'first'") do
        KrikriJinja.render("{{ '{x.first}'.format(x=[1]) }}")
      end
    end

    it "still resolves bracket items and Python attributes/methods" do
      assert_equal("3", KrikriJinja.render("{{ '{x[y]}'.format(x={'y': 3}) }}"))
      assert_equal("<built-in method items of dict object at 0x0>",
        KrikriJinja.render("{{ '{x.items}'.format(x={'items': 3}) }}"))
      assert_equal("3", KrikriJinja.render("{{ '{x[0]}'.format(x=[3]) }}"))
    end
  end
end
