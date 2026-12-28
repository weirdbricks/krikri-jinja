require "../spec_helper"
require "../../src/krikri_jinja"

# Verified against ansible-core 2.21.6: its undefined marker raises
# "'missing' is undefined" on __eq__, even when the values sit inside
# containers. Jinja2's default Undefined compares equal instead, but the
# primary consumer is Ansible; the base Undefined an else-less inline
# conditional yields still compares normally (like Ansible's base Undefined).
describe KrikriJinja do
  describe "undefined equality comparisons (issue #19)" do
    it "raises when containers holding undefined values are compared" do
      [
        "{{ [missing] == [missing] }}",
        "{{ (missing,) == (missing,) }}",
        "{{ {'a': missing} == {'a': missing} }}",
        "{{ [[missing]] == [[missing]] }}",
        "{{ [missing] != [missing] }}",
        "{{ [missing] == [none] }}",
        "{{ [missing] == [1] }}",
      ].each do |template|
        err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(template) }
        assert_equal("'missing' is undefined", err.raw_message, template)
        assert_equal(KrikriJinja::ErrorKind::Undefined, err.kind, template)
      end
    end

    it "raises when a missing name itself is compared" do
      [
        "{{ missing == missing }}",
        "{{ missing != missing }}",
        "{{ missing == none }}",
        "{{ missing == 1 }}",
        "{{ missing == [] }}",
      ].each do |template|
        err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(template) }
        assert_equal("'missing' is undefined", err.raw_message, template)
      end
    end

    it "short-circuits on missing keys and sizes before comparing values" do
      assert_equal("False", KrikriJinja.render("{{ [missing] == [] }}"))
      assert_equal("False", KrikriJinja.render("{{ [missing] == [1, 2] }}"))
      assert_equal("False", KrikriJinja.render("{{ {'a': missing} == {'b': 1} }}"))
    end

    it "keeps identity short-circuiting inside containers like Ansible" do
      assert_equal("True", KrikriJinja.render("{% set l = [missing] %}{{ l == l }}"))
      assert_equal("True", KrikriJinja.render("{% set x = missing %}{{ [x] == [x] }}"))
      assert_raises(KrikriJinja::TemplateError) do
        KrikriJinja.render("{% set l = [missing] %}{% set m = [missing] %}{{ l == m }}")
      end
    end

    it "keeps defined, default and inline-conditional undefined working" do
      assert_equal("False", KrikriJinja.render("{{ missing is defined }}"))
      assert_equal("x", KrikriJinja.render("{{ missing | default('x') }}"))
      assert_equal("True", KrikriJinja.render("{{ ('a' if false) == ('a' if false) }}"))
      assert_equal("True", KrikriJinja.render("{{ [('a' if false)] == [('a' if false)] }}"))
      assert_equal("False", KrikriJinja.render("{{ ('a' if false) == 'x' }}"))
    end

    it "preserves non-strict undefined membership and dict lookup behavior" do
      assert_equal("False", KrikriJinja.render("{{ missing in [1] }}"))
      assert_equal("False", KrikriJinja.render("{{ missing in [] }}"))
      assert_equal("True", KrikriJinja.render("{{ missing in [missing] }}"))
      assert_equal("False", KrikriJinja.render("{{ missing in {'a': 1} }}"))
      assert_equal("a", KrikriJinja.render("{{ {missing: 'a'}[missing] }}"))
      assert_equal("d", KrikriJinja.render("{{ d[missing] | default('d') }}", {"d" => {"a" => 1}}))
    end
  end
end
