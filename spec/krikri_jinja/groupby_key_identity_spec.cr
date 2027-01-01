require "../spec_helper"

# Issue #91: groupby resolves each item's mapping key once and sorts the
# precomputed (comparison key, key, item) triples. The grouper stored in a
# group must stay the exact key object the item's attribute resolved to;
# `is sameas` observes identity for value types compared by identity (arrays
# here), which a re-resolved, copied, or lowered key would break.
describe "groupby key identity" do
  it "stores the exact attribute object as the grouper" do
    vars = {"items" => [{"k" => [2]}, {"k" => [1]}, {"k" => [2]}]}
    rendered = KrikriJinja.render(
      "{% for g in items | groupby('k') %}{{ g.grouper is sameas g.list[0].k }}:{{ g.grouper }};{% endfor %}",
      vars)
    assert_equal("True:[1];True:[2];", rendered)
  end

  it "does not treat an equal array from another item as the same object" do
    vars = {"items" => [{"k" => [2]}, {"k" => [1]}, {"k" => [2]}]}
    rendered = KrikriJinja.render("{{ (items | groupby('k'))[1].grouper is sameas items[2].k }}", vars)
    assert_equal("False", rendered)
  end
end
