require "../spec_helper"
require "../../src/krikri_jinja"

# Every for-loop flavor saves the `loop` binding before it starts and
# restores it afterwards (issue #44). The binding must go back to the
# scope it was found in - a top-level `{% set loop = ... %}` survives
# every loop, and an enclosing loop stays visible to its own body after
# a nested loop ends. All expected outputs verified against real Jinja2.
describe KrikriJinja do
  it "keeps a top-level loop variable through a plain for" do
    assert_equal("[5]", KrikriJinja.render("{% set loop = 5 %}{% for x in [1,2] %}{% endfor %}[{{ loop }}]"))
  end

  it "keeps a top-level loop variable through a recursive for" do
    ctx = KrikriJinja.context({"nodes" => [
      {"v" => 1, "kids" => [{"v" => 2, "kids" => [] of KrikriJinja::AnyV}]},
      {"v" => 3, "kids" => [] of KrikriJinja::AnyV},
    ]})
    t = "{% set loop = 'x' %}{% for n in nodes recursive %}{{ n.v }}{{ loop(n.kids) }}{% endfor %}[{{ loop }}]"
    assert_equal("123[x]", KrikriJinja.render(t, ctx))
  end

  it "keeps a top-level loop variable through nested fors" do
    t = "{% set loop = 5 %}{% for i in [1] %}{% for j in [2] %}{% endfor %}{% endfor %}[{{ loop }}]"
    assert_equal("[5]", KrikriJinja.render(t))
  end

  it "keeps the enclosing loop visible after a nested plain loop" do
    t = "{% for i in [1,2] %}{% for j in [3] %}{% endfor %}[{{ loop.index0 }}]{% endfor %}"
    assert_equal("[0][1]", KrikriJinja.render(t))
  end

  it "keeps the enclosing loop visible after a nested recursive loop" do
    ctx = KrikriJinja.context({"nodes" => [
      {"v" => 1, "kids" => [{"v" => 2, "kids" => [] of KrikriJinja::AnyV}]},
      {"v" => 3, "kids" => [] of KrikriJinja::AnyV},
    ]})
    t = "{% for i in [1,2] %}{% for n in nodes recursive %}{{ n.v }}{{ loop(n.kids) }}{% endfor %}[{{ loop.index0 }}]{% endfor %}"
    assert_equal("123[0]123[1]", KrikriJinja.render(t, ctx))
  end

  it "keeps the enclosing loop visible inside a recursive loop body" do
    ctx = KrikriJinja.context({"nodes" => [{"v" => 1, "kids" => [{"v" => 2, "kids" => [] of KrikriJinja::AnyV}]}]})
    t = "{% for i in [1] %}{% for n in nodes recursive %}{{ n.v }}{{ loop(n.kids) }}{% endfor %}[{{ loop.index0 }}]{% endfor %}"
    assert_equal("12[0]", KrikriJinja.render(t, ctx))
  end

  it "does not leak or drop the loop variable across an include" do
    engine = KrikriJinja::Engine.new(KrikriJinja::DictLoader.new({
      "p.html" => "{% for x in [1] %}{{ loop.index0 }}{% endfor %}",
    }))
    t = "{% set loop = 5 %}{% include 'p.html' %}[{{ loop }}]"
    assert_equal("0[5]", engine.render_string(t, KrikriJinja.context({} of String => String)))
  end

  it "leaves loop undefined after a for when nothing set it" do
    assert_equal("False", KrikriJinja.render("{% for i in [1] %}{% endfor %}{{ loop is defined }}"))
  end
end
