require "../spec_helper"

# krikri #109: the common unfiltered `{% for x in range(...) %}` case
# iterates lazily - `loop.length`, `previtem`, `nextitem` and `last`
# come from the range's `length` and arithmetic indexing instead of a
# materialized array. Filtered loops keep materializing (filtered-length
# semantics, #32), and `random` over a range picks by index without
# materializing or hitting the ten-million-element guard. Expected
# outputs verified against real Jinja2 3.1.6.
describe KrikriJinja do
  it "answers loop attributes for an unfiltered range loop" do
    assert_equal("1:0:4:True:False;2:1:4:False:False;3:2:4:False:False;4:3:4:False:True;",
      KrikriJinja.render("{% for i in range(4) %}{{ loop.index }}:{{ i }}:{{ loop.length }}:{{ loop.first }}:{{ loop.last }};{% endfor %}"))
  end

  it "supports previtem and nextitem in an unfiltered range loop" do
    assert_equal("-1;02;13;2-;",
      KrikriJinja.render("{% for i in range(4) %}{{ loop.previtem | default('-') }}{{ loop.nextitem | default('-') }};{% endfor %}"))
  end

  it "supports a negative-step range loop" do
    assert_equal("10:4:False;7:4:False;4:4:False;1:4:True;",
      KrikriJinja.render("{% for i in range(10, 0, -3) %}{{ i }}:{{ loop.length }}:{{ loop.last }};{% endfor %}"))
  end

  it "renders the else branch for an empty range loop" do
    assert_equal("empty", KrikriJinja.render("{% for i in range(0) %}x{% else %}empty{% endfor %}"))
  end

  it "keeps a filtered range loop materialized with filtered length" do
    assert_equal("2:3:-;2:4:3;",
      KrikriJinja.render("{% for i in range(5) if i > 2 %}{{ loop.length }}:{{ i }}:{{ loop.previtem | default('-') }};{% endfor %}"))
  end

  it "keeps index timing and outer-loop visibility through nested range loops" do
    assert_equal("00010201011121",
      KrikriJinja.render("{% for i in range(2) %}{% for j in range(3) %}{{ i }}{{ j }}{% endfor %}{{ loop.index0 }}{% endfor %}"))
    assert_equal("[0][1]",
      KrikriJinja.render("{% for i in range(2) %}{% for j in range(1) %}{% endfor %}[{{ loop.index0 }}]{% endfor %}"))
  end

  it "restores the outer loop binding after a range loop" do
    assert_equal("[5]",
      KrikriJinja.render("{% set loop = 5 %}{% for x in range(2) %}{% endfor %}[{{ loop }}]"))
  end

  it "answers loop queries for a huge range without materializing it" do
    loop_obj = KrikriJinja::LoopRange.new(KrikriJinja::RangeValue.new(0_i64, 100_000_001_i64, 1_i64), 5_i64)
    assert_equal("100000001", KrikriJinja.stringify(loop_obj.get("length").not_nil!))
    assert_equal("4", KrikriJinja.stringify(loop_obj.get("previtem").not_nil!))
    assert_equal("6", KrikriJinja.stringify(loop_obj.get("nextitem").not_nil!))
    assert_equal("False", KrikriJinja.stringify(loop_obj.get("last").not_nil!))
    loop_obj.index = 100_000_000_i64
    assert_equal("True", KrikriJinja.stringify(loop_obj.get("last").not_nil!))
    assert_equal("", KrikriJinja.stringify(loop_obj.get("nextitem").not_nil!))
  end

  it "picks from a range lazily with a seed, skipping the ten-million-element guard" do
    assert_equal("3", KrikriJinja.render("{{ random(range(3, 6), seed=1) }}"))
    assert_equal("3", KrikriJinja.render("{{ range(3, 6) | random(seed=1) }}"))
    assert_equal("43464097", KrikriJinja.render("{{ random(range(0, 100000000), seed=7) }}"))
    assert_equal("43464097", KrikriJinja.render("{{ random(range(0, 100000000), seed=7) }}"))
    refute_equal("43464097", KrikriJinja.render("{{ random(range(0, 100000000), seed=8) }}"))
  end

  it "keeps empty-range random undefined and rejects unexpected keywords" do
    assert_equal("", KrikriJinja.render("{{ random(range(0)) }}"))
    assert_equal("", KrikriJinja.render("{{ random(range(3, 3)) }}"))
    err = error_of("{{ random(range(3, 6), seed=1, bogus=2) }}")
    assert_equal("random got an unexpected keyword argument 'bogus'", err.raw_message)
  end
end
