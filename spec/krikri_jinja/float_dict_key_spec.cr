require "../spec_helper"
require "../../src/krikri_jinja"

# A typed float dict key (a YAML `5.7:` / `8.0:` var arrives encoded with
# the host key marker) matches an equal numeric subscript by value, the
# way Python/Jinja2/ansible do. A plain string key "5.7"/"8.0" is NOT a
# float key: real ansible misses on `m[5.7]`/`m[8.0]` (issue #25).
describe KrikriJinja do
  describe "float dict keys" do
    it "matches a typed non-integral float key by value" do
      key = KrikriJinja.dict_key(KrikriJinja::AnyValue.new(5.7))
      m = KrikriJinja::AnyValue.new({key => KrikriJinja::AnyValue.new("lib20")} of String => KrikriJinja::AnyValue)
      assert_equal("lib20", KrikriJinja.render("{{ m[5.7] }}", {"m" => m}))
      assert_equal("lib20", KrikriJinja.render("{{ m[v] }}", {"m" => m, "v" => KrikriJinja::AnyValue.new(5.7)}))
      assert_equal("", KrikriJinja.render("{{ m[9.9] }}", {"m" => m}))
    end

    it "matches an integral float key by int or float subscript" do
      key = KrikriJinja.dict_key(KrikriJinja::AnyValue.new(8.0))
      m = KrikriJinja::AnyValue.new({key => KrikriJinja::AnyValue.new("lib21")} of String => KrikriJinja::AnyValue)
      assert_equal("lib21", KrikriJinja.render("{{ m[8.0] }}", {"m" => m}))
      assert_equal("lib21", KrikriJinja.render("{{ m[8] }}", {"m" => m}))
      assert_equal("", KrikriJinja.render("{{ m['8.0'] }}", {"m" => m}))
    end

    it "does not match a plain string key by a float subscript (issue #25)" do
      assert_equal("|D|lib20", KrikriJinja.render("{{ m[5.7] }}|{{ m[5.7] | default('D') }}|{{ m['5.7'] }}",
        {"m" => {"5.7" => "lib20"}}))
      assert_equal("|D|lib21", KrikriJinja.render("{{ m[8.0] }}|{{ m[8.0] | default('D') }}|{{ m['8.0'] }}",
        {"m" => {"8.0" => "lib21"}}))
      assert_equal("", KrikriJinja.render("{{ m[v] }}", {"m" => {"5.7" => "lib20"}, "v" => 5.7}))
    end

    it "keeps float literal keys numeric and numeric-looking string keys strings" do
      assert_equal("a|a|a|D|a|D", KrikriJinja.render(
        "{{ {8.0: 'a'}[8.0] }}|{{ {8.0: 'a'}[8] }}|{{ {'8.0': 'a'}['8.0'] }}|{{ {'8.0': 'a'}[8.0] | default('D') }}|" \
        "{{ {5.7: 'a'}[5.7] }}|{{ {'5.7': 'a'}[5.7] | default('D') }}"))
    end
  end
end
