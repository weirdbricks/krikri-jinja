require "../spec_helper"
require "../../src/krikri_jinja"

# Jinja2 parses filters and `is` tests above postfix attribute/subscript
# access, so a `[...]` or `.attr` applied directly to a bare filter/test
# chain is a template syntax error (UD-026). Parenthesizing the filtered
# value, or using ordinary postfix access on a primary, stays valid. The
# boundary and the Jinja wording ("expected token 'end of print statement',
# got '['") were verified against real ansible-playbook (ansible-core
# 2.21.6) and Jinja2 3.1.6.
describe "postfix access after filter and test chains" do
  it "rejects a subscript directly after a filter chain (UD-026)" do
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ foo | default({})['bar'] | default('d') }}")
    end
    assert_equal("expected token 'end of print statement', got '['", err.raw_message)
  end

  it "rejects a subscript directly after a filter call" do
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 'AB' | lower()[0] }}")
    end
    assert_equal("expected token 'end of print statement', got '['", err.raw_message)
  end

  it "rejects attribute access directly after a filter chain" do
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ foo | default({}).bar }}")
    end
    assert_equal("expected token 'end of print statement', got '.'", err.raw_message)
  end

  it "rejects postfix access directly after an explicit test call" do
    sub = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 1 is eq(1)['a'] }}")
    end
    assert_equal("expected token 'end of print statement', got '['", sub.raw_message)

    attr = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 1 is eq(1).a }}")
    end
    assert_equal("expected token 'end of print statement', got '.'", attr.raw_message)
  end

  it "accepts postfix access once the filter chain is parenthesized" do
    assert_equal("d", KrikriJinja.render("{{ (foo | default({}))['bar'] | default('d') }}"))
    assert_equal("v", KrikriJinja.render("{{ ({'bar': 'v'} | default({}))['bar'] }}"))
  end

  it "keeps ordinary attribute, subscript and slice chains working" do
    ctx = KrikriJinja.context({"a" => {"b" => {"c" => "deep"}}, "x" => [10, 20, 30]})
    assert_equal("deep deep", KrikriJinja.render("{{ a.b['c'] }} {{ a['b']['c'] }}", ctx))
    assert_equal("10 10 20 30 [10, 20]", KrikriJinja.render("{{ x[0] }} {{ x[0] | string }} {{ x[1] }} {{ x[-1] }} {{ x[0:2] }}", ctx))
    assert_equal("v", KrikriJinja.render("{{ {'a': 'v'}['a'] }}"))
    assert_equal("2", KrikriJinja.render("{{ [1, 2, 3][1] }}"))
  end

  it "still chains filters, tests and calls after a filter chain" do
    assert_equal("ab", KrikriJinja.render("{{ 'AB' | lower | upper | lower }}"))
    assert_equal("True", KrikriJinja.render("{{ 'x' | upper is string }}"))
    assert_equal("True", KrikriJinja.render("{{ 1 is eq(1) is number }}"))
    assert(KrikriJinja.parse_expression("x | default({})()").is_a?(KrikriJinja::Nodes::CallExprNode))
  end
end
