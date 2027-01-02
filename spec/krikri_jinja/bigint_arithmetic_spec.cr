require "../spec_helper"

# Wide (beyond-Int64) multiplication, floor division, modulo and power keep
# Python's exact semantics in every sign combination after the BigInt-backed
# rewrite of bigmath.cr (krikri #110). The expected strings are Python
# integer semantics for the documented `*`, `//`, `%` and `**` operators;
# the differential harness verifies the same templates against real Jinja2.
describe "wide big-int arithmetic" do
  it "floors division and mods a wide value by a negative divisor" do
    assert_equal("-3074457345618258603 -1 -4611686018427387904 0",
      KrikriJinja.render("{{ 9223372036854775808 // -3 }} {{ 9223372036854775808 % -3 }} {{ 9223372036854775808 // -2 }} {{ 9223372036854775808 % -2 }}"))
  end

  it "floors division and mods wide values negative on both sides" do
    assert_equal("3074457345618258602 -2 -3074457345618258603 1",
      KrikriJinja.render("{{ -9223372036854775808 // -3 }} {{ -9223372036854775808 % -3 }} {{ -9223372036854775808 // 3 }} {{ -9223372036854775808 % 3 }}"))
  end

  it "multiplies wide values by negative ints in either order" do
    assert_equal("-27670116110564327424 -27670116110564327424 27670116110564327424",
      KrikriJinja.render("{{ 9223372036854775808 * -3 }} {{ -3 * 9223372036854775808 }} {{ -9223372036854775808 * -3 }}"))
  end

  it "raises a negative wide base to odd and even powers" do
    assert_equal("-784637716923335095479473677900958302012794430558004314112 85070591730234615865843651857942052864 784637716923335095479473677900958302012794430558004314112",
      KrikriJinja.render("{{ (-9223372036854775808) ** 3 }} {{ (-9223372036854775808) ** 2 }} {{ 9223372036854775808 ** 3 }}"))
  end

  it "floor-divides and mods a wide sum" do
    assert_equal("1317624576693539401 2",
      KrikriJinja.render("{{ (9223372036854775808 + 1) // 7 }} {{ (9223372036854775808 + 1) % 7 }}"))
  end
end
