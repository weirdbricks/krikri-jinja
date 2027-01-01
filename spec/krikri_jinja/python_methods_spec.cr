require "../spec_helper"
require "../../src/krikri_jinja"

# Python methods and attributes reached through `value.name`; expected texts
# come from running Jinja2 3.1.6 on Python 3.13.
describe KrikriJinja do
  describe "tuple concatenation" do
    it "gives a tuple" do
      assert_equal("(1, 2, 3)", KrikriJinja.render("{{ (1,2) + (3,) }}"))
    end

    it "still fails with a list" do
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ (1,) + [2] }}") }
    end
  end

  describe "Python methods on values" do
    it "mutates a list seen through an earlier set" do
      assert_equal("[]", KrikriJinja.render("{% set a = [1] %}{% set b = a %}{% do a.clear() %}{{ b }}"))
    end

    it "keeps non-string keys through dict methods" do
      template = "{% set x = {} %}{% do x.setdefault((1,2), 3) %}{{ x.popitem() }} {{ {}.fromkeys([1, none]) }}"
      assert_equal("((1, 2), 3) {1: None, None: None}", KrikriJinja.render(template))
    end

    it "names a missing attribute that is called" do
      assert_raises_message(KrikriJinja::TemplateError, "'int object' has no attribute 'nope'") do
        KrikriJinja.render("{{ (5).nope() }}")
      end
    end

    it "raises Python's argument errors" do
      {
        "{{ [1].append() }}"       => "list.append() takes exactly one argument (0 given)",
        "{{ 'a'.upper(1) }}"       => "str.upper() takes no arguments (1 given)",
        "{{ {}.get() }}"           => "get expected at least 1 argument, got 0",
        "{{ 'a'.split(x=1) }}"     => "split() got an unexpected keyword argument 'x'",
        "{{ ','.join([1]) }}"      => "sequence item 0: expected str instance, int found",
        "{{ {}.popitem() }}"       => "'popitem(): dictionary is empty'",
        "{{ (1,).index(2) }}"      => "tuple.index(x): x not in tuple",
        "{{ (1.5).hex(a=1) }}"     => "float.hex() takes no keyword arguments",
        "{{ '{a}'.format() }}"     => "'a'",
        "{{ '{:d}'.format(1.5) }}" => "Unknown format code 'd' for object of type 'float'",
      }.each do |template, message|
        assert_raises_message(KrikriJinja::TemplateError, message) { KrikriJinja.render(template) }
      end
    end

    it "prefers a method over a key for dot access and the key for subscripts" do
      data = {"d" => {"clear" => "K"}}
      assert_equal("True K", KrikriJinja.render("{{ d.clear is callable }} {{ d['clear'] }}", data))
    end
  end
end
