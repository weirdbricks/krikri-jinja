require "../spec_helper"
require "../../src/krikri_jinja"

# Self/mutual include and import cycles (and infinitely recursive macros)
# must abort with a clean error matching real ansible's "Recursive loop
# detected in template: maximum recursion depth exceeded" instead of
# silently truncating or overflowing the stack. Finite recursion (the RC-007
# control, 51 nested macro calls) must keep rendering.
describe "template recursion guard" do
  let(recursion_message) { "Recursive loop detected in template: maximum recursion depth exceeded" }

  it "aborts a self-including template with the recursion error" do
    loader = KrikriJinja::DictLoader.new({"RC-001.j2" => "x{% include 'RC-001.j2' %}"} of String => String)
    engine = KrikriJinja::Engine.new(loader)
    err = assert_raises(KrikriJinja::TemplateRecursionError) do
      engine.render_string("x{% include 'RC-001.j2' %}")
    end
    assert_equal(recursion_message, err.raw_message)
  end

  it "aborts a self-importing template instead of binding an empty namespace" do
    loader = KrikriJinja::DictLoader.new({"RC-002.j2" => "{% import 'RC-002.j2' as m %}y"} of String => String)
    engine = KrikriJinja::Engine.new(loader)
    err = assert_raises(KrikriJinja::TemplateRecursionError) do
      engine.render_string("{% import 'RC-002.j2' as m %}y")
    end
    assert_equal(recursion_message, err.raw_message)
  end

  it "aborts mutually recursive includes" do
    loader = KrikriJinja::DictLoader.new({
      "RC-003.j2"  => "a{% include 'RC-003b.j2' %}",
      "RC-003b.j2" => "b{% include 'RC-003.j2' %}",
    } of String => String)
    engine = KrikriJinja::Engine.new(loader)
    err = assert_raises(KrikriJinja::TemplateRecursionError) do
      engine.render_string("a{% include 'RC-003b.j2' %}")
    end
    assert_equal(recursion_message, err.raw_message)
  end

  it "aborts a self from-import" do
    loader = KrikriJinja::DictLoader.new({"RC-004.j2" => "{% from 'RC-004.j2' import m %}z"} of String => String)
    engine = KrikriJinja::Engine.new(loader)
    err = assert_raises(KrikriJinja::TemplateRecursionError) do
      engine.render_string("{% from 'RC-004.j2' import m %}z")
    end
    assert_equal(recursion_message, err.raw_message)
  end

  it "aborts mutually recursive imports" do
    loader = KrikriJinja::DictLoader.new({
      "a.j2" => "{% import 'b.j2' as b %}",
      "b.j2" => "{% import 'a.j2' as a %}",
    } of String => String)
    engine = KrikriJinja::Engine.new(loader)
    err = assert_raises(KrikriJinja::TemplateRecursionError) do
      engine.render_string("{% import 'a.j2' as a %}")
    end
    assert_equal(recursion_message, err.raw_message)
  end

  it "aborts infinitely recursive macros" do
    err = assert_raises(KrikriJinja::TemplateRecursionError) do
      KrikriJinja.render("{% macro m() %}{{ m() }}{% endmacro %}{{ m() }}")
    end
    assert_equal(recursion_message, err.raw_message)
  end

  it "still renders finite macro recursion (RC-007 control)" do
    template = "{% macro r(n) %}{% if n > 0 %}{{ r(n - 1) }}{% endif %}x{% endmacro %}{{ r(50) }}"
    assert_equal("x" * 51, KrikriJinja.render(template))
  end

  it "still renders a finite conditional include chain" do
    loader = KrikriJinja::DictLoader.new({
      "down.j2" => "{% if n > 0 %}{% for i in [1] %}{% set n = n - 1 %}{% include 'down.j2' %}{% endfor %}{% endif %}x",
    } of String => String)
    engine = KrikriJinja::Engine.new(loader)
    assert_equal("xxxx", engine.render_string("{% set n = 3 %}{% include 'down.j2' %}", KrikriJinja.context({} of String => String)))
  end

  it "reports a missing required macro parameter like ansible (WS-032)" do
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{% macro m(a, b) %}{{ a }}{{ b }}{% endmacro %}{{ m(1) }}")
    end
    assert_equal("parameter 'b' was not provided", err.raw_message)
  end

  it "accepts a provided or defaulted macro parameter" do
    assert_equal("1D", KrikriJinja.render("{% macro m(a, b='D') %}{{ a }}{{ b }}{% endmacro %}{{ m(1) }}"))
    assert_equal("1x", KrikriJinja.render("{% macro m(a, b) %}{{ a }}{{ b }}{% endmacro %}{{ m(1, b='x') }}"))
  end
end
