require "../spec_helper"
require "../../src/krikri_jinja"

# An aggregate over an empty sequence is an undefined carrying Jinja's own
# reason, not a bare undefined. Verified empirically against Jinja2 3.1.6
# (StrictUndefined) and ansible-core 2.21.6, which fail the task with:
#   min/max   -> No aggregated item, sequence was empty.
#   first     -> No first item, sequence was empty.
#   last      -> No last item, sequence was empty.
# A non-strict engine still renders it as "" and `| default` still catches
# it, exactly like real Jinja's default Undefined.
describe KrikriJinja do
  describe "aggregates over an empty sequence under the default (non-strict) undefined" do
    it "renders as empty" do
      assert_equal("", KrikriJinja.render("{{ [] | min }}"))
      assert_equal("", KrikriJinja.render("{{ [] | max }}"))
      assert_equal("", KrikriJinja.render("{{ [] | first }}"))
      assert_equal("", KrikriJinja.render("{{ [] | last }}"))
      assert_equal("", KrikriJinja.render("{{ '' | first }}"))
      assert_equal("", KrikriJinja.render("{{ '' | last }}"))
      assert_equal(" ", KrikriJinja.render("{{ [] | min }} {{ [] | max }}"))
    end

    it "is caught by the default filter" do
      assert_equal("D", KrikriJinja.render("{{ [] | min | default('D') }}"))
      assert_equal("D", KrikriJinja.render("{{ [] | max | default('D') }}"))
      assert_equal("D", KrikriJinja.render("{{ [] | first | default('D') }}"))
      assert_equal("D", KrikriJinja.render("{{ [] | last | default('D') }}"))
    end

    it "still returns the item for a non-empty sequence" do
      assert_equal("1 3 1 3", KrikriJinja.render("{{ [1, 3] | min }} {{ [1, 3] | max }} {{ [1, 3] | first }} {{ [1, 3] | last }}"))
      assert_equal("a", KrikriJinja.render("{{ 'abc' | first }}"))
      assert_equal("c", KrikriJinja.render("{{ 'abc' | last }}"))
    end
  end

  describe "aggregates over an empty sequence under StrictUndefined" do
    it "raises Jinja's aggregated-item reason for min and max" do
      engine = KrikriJinja::Engine.new(nil, undefined: KrikriJinja::StrictUndefined.new)
      {"min" => "No aggregated item, sequence was empty.",
       "max" => "No aggregated item, sequence was empty."}.each do |filter, message|
        ex = assert_raises(KrikriJinja::TemplateError) do
          engine.render_string("{{ [] | #{filter} }}")
        end
        assert_equal(message, ex.raw_message)
      end
    end

    it "raises Jinja's first/last-item reason for first and last" do
      engine = KrikriJinja::Engine.new(nil, undefined: KrikriJinja::StrictUndefined.new)
      {"first" => "No first item, sequence was empty.",
       "last"  => "No last item, sequence was empty."}.each do |filter, message|
        ex = assert_raises(KrikriJinja::TemplateError) do
          engine.render_string("{{ [] | #{filter} }}")
        end
        assert_equal(message, ex.raw_message)
      end
    end

    it "treats an empty string like an empty sequence for first and last" do
      engine = KrikriJinja::Engine.new(nil, undefined: KrikriJinja::StrictUndefined.new)
      ex = assert_raises(KrikriJinja::TemplateError) { engine.render_string("{{ '' | first }}") }
      assert_equal("No first item, sequence was empty.", ex.raw_message)
      ex = assert_raises(KrikriJinja::TemplateError) { engine.render_string("{{ '' | last }}") }
      assert_equal("No last item, sequence was empty.", ex.raw_message)
    end

    it "is still caught by the default filter" do
      engine = KrikriJinja::Engine.new(nil, undefined: KrikriJinja::StrictUndefined.new)
      assert_equal("D", engine.render_string("{{ [] | min | default('D') }}"))
      assert_equal("D", engine.render_string("{{ [] | first | default('D') }}"))
    end
  end
end
