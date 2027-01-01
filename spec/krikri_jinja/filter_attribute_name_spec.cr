require "../spec_helper"
require "../../src/krikri_jinja"

# Issue 57: a non-string `attribute=` argument goes through the shared
# extraction (stringify) in every filter that reads one attribute of each
# item; groupby used to drop it via `as?(String)` and then raise "groupby
# requires an attribute", the wrong error.
describe "non-string attribute= arguments" do
  it "groups by a numeric attribute (list index)" do
    rendered = KrikriJinja.render("{% for g in items | groupby(1) %}{{ g.grouper }}:{{ g.list | length }};{% endfor %}",
      {"items" => [["a", 1], ["b", 2], ["a", 3]]})
    assert_equal("1:1;2:1;3:1;", rendered)
  end

  it "groups by an integer attribute held in a variable" do
    rendered = KrikriJinja.render("{% for g in items | groupby(k) %}{{ g.grouper }};{% endfor %}",
      {"items" => [["a", 1], ["b", 2], ["a", 1]], "k" => 0})
    assert_equal("a;b;", rendered)
  end

  it "falls back to default when the numeric attribute is unreadable" do
    rendered = KrikriJinja.render("{{ [5, 6] | groupby(0, default='x') | map(attribute='grouper') | join(',') }}")
    assert_equal("x", rendered)
  end

  it "still raises when groupby gets no attribute at all" do
    assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ items | groupby }}", {"items" => [{"k" => "a"}]})
    end
  end

  it "stringifies numeric attributes in min/max/sum/unique" do
    assert_equal("[2, 8] [1, 9]",
      KrikriJinja.render("{{ [[1, 9], [2, 8]] | min(attribute=1) }} {{ [[1, 9], [2, 8]] | max(attribute=1) }}"))
    assert_equal("17", KrikriJinja.render("{{ [[1, 9], [2, 8]] | sum(1) }}"))
    assert_equal("2", KrikriJinja.render("{{ [[1, 'a'], [1, 'b']] | unique(attribute=1) | list | length }}"))
  end
end
