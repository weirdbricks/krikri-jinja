require "../spec_helper"
require "../../src/krikri_jinja"

# True division, floor division and modulo by zero raise CPython's own
# ZeroDivisionError text instead of rendering `inf`/`nan` silently. The
# wording depends on the operand types: an int pair keeps Python's integer
# messages, any float operand switches to the float wording. Expected
# strings were verified against real ansible-playbook (ansible-core 2.21.6)
# wrapping Jinja2 3.1.6 / CPython 3.13.
describe "division and modulo by zero" do
  it "raises the Python message for integer true division by zero" do
    ["{{ 1 / 0 }}", "{{ 0 / 0 }}", "{{ -1 / 0 }}"].each do |template|
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(template) }
      assert_equal("division by zero", err.raw_message)
      assert_equal(KrikriJinja::ErrorKind::Runtime, err.kind)
    end
  end

  it "raises the float message when either true-division operand is a float" do
    ["{{ 1.0 / 0 }}", "{{ 1 / 0.0 }}", "{{ 1.0 / 0.0 }}", "{{ 1.5 / 0 }}"].each do |template|
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(template) }
      assert_equal("float division by zero", err.raw_message)
    end
  end

  it "raises the Python message for integer floor division by zero" do
    ["{{ 1 // 0 }}", "{{ 0 // 0 }}", "{{ -7 // 0 }}"].each do |template|
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(template) }
      assert_equal("integer division or modulo by zero", err.raw_message)
    end
  end

  it "raises the float message when either floor-division operand is a float" do
    ["{{ 1.0 // 0 }}", "{{ 1 // 0.0 }}", "{{ 1.5 // 0 }}"].each do |template|
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(template) }
      assert_equal("float floor division by zero", err.raw_message)
    end
  end

  it "raises the Python message for integer modulo by zero" do
    ["{{ 1 % 0 }}", "{{ 0 % 0 }}", "{{ -1 % 0 }}"].each do |template|
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(template) }
      assert_equal("integer modulo by zero", err.raw_message)
    end
  end

  it "raises the float message when either modulo operand is a float" do
    ["{{ 1.0 % 0 }}", "{{ 1 % 0.0 }}", "{{ 1.5 % 0 }}"].each do |template|
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(template) }
      assert_equal("float modulo by zero", err.raw_message)
    end
  end

  it "treats big integers as ints for the zero-division wording" do
    big = "{{ 10 ** 30"
    {
      "#{big} / 0 }}"   => "division by zero",
      "#{big} // 0 }}"  => "integer division or modulo by zero",
      "#{big} % 0 }}"   => "integer modulo by zero",
      "#{big} / 0.0 }}" => "float division by zero",
    }.each do |template, expected|
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(template) }
      assert_equal(expected, err.raw_message)
    end
  end

  it "reports the Python modulo-by-zero wording from divisibleby (IT-006)" do
    err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ 4 is divisibleby(0) }}") }
    assert_equal("integer modulo by zero", err.raw_message)

    float_err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ 4.0 is divisibleby(0) }}") }
    assert_equal("float modulo by zero", float_err.raw_message)
  end

  it "keeps non-zero division and modulo results unchanged" do
    assert_equal("2.5 3 1 -4 2", KrikriJinja.render("{{ 10 / 4 }} {{ 7 // 2 }} {{ 7 % 3 }} {{ -7 // 2 }} {{ -7 % 3 }}"))
  end
end
