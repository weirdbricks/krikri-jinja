require "../spec_helper"

# Issue #117: groupby's case-insensitive branch used to lowercase the key a
# second time while building groups, on top of the lowering sort_key had
# already applied to the stored comparison key. The grouping index key now
# derives from that stored comparison key; the emitted grouper must still be
# the original key object, never the lowered one (#91).
describe "groupby case-insensitive grouping key" do
  it "merges mixed-case keys into one group, keeping the first key form" do
    vars = {"items" => [{"k" => "Beta", "v" => 1}, {"k" => "alpha", "v" => 2},
                        {"k" => "ALPHA", "v" => 3}, {"k" => "beta", "v" => 4}]}
    rendered = KrikriJinja.render(
      "{% for g in items | groupby('k', case_sensitive=false) %}{{ g.grouper }}={{ g.list | map(attribute='v') | join('+') }};{% endfor %}",
      vars)
    assert_equal("alpha=2+3;Beta=1+4;", rendered)
  end

  it "still resolves the default before missing-attribute handling" do
    vars = {"items" => [{"k" => "A", "v" => 1}, {"k" => "a", "v" => 2}, {"v" => 3}]}
    rendered = KrikriJinja.render(
      "{% for g in items | groupby('k', case_sensitive=false, default='?') %}{{ g.grouper }}:{{ g.list | map(attribute='v') | join('') }};{% endfor %}",
      vars)
    assert_equal("?:3;A:12;", rendered)
  end

  it "keeps case_sensitive=true groups separate" do
    vars = {"items" => [{"k" => "ALPHA"}, {"k" => "Alpha"}, {"k" => "alpha"}]}
    rendered = KrikriJinja.render(
      "{% for g in items | groupby('k', case_sensitive=true) %}{{ g.grouper }};{% endfor %}",
      vars)
    assert_equal("ALPHA;Alpha;alpha;", rendered)
  end
end
