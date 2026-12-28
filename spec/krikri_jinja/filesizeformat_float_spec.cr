require "../spec_helper"
require "../../src/krikri_jinja"

describe KrikriJinja do
  describe "filesizeformat float preservation (#3607)" do
    it "keeps the float for the singular/plural check and Bytes branch" do
      assert_equal("1 Bytes", KrikriJinja.render("{{ 1.5 | filesizeformat }}"))
      assert_equal("1 Byte", KrikriJinja.render("{{ 1.0 | filesizeformat }}"))
      assert_equal("2 Bytes", KrikriJinja.render("{{ 2.5 | filesizeformat }}"))
      assert_equal("0 Bytes", KrikriJinja.render("{{ 0.5 | filesizeformat }}"))
      assert_equal("999 Bytes", KrikriJinja.render("{{ 999.9 | filesizeformat }}"))
      assert_equal("1 Bytes", KrikriJinja.render("{{ 1.5 | filesizeformat(true) }}"))
      assert_equal("1 Byte", KrikriJinja.render("{{ 1.0 | filesizeformat(true) }}"))
      assert_equal("1 Bytes", KrikriJinja.render("{{ 1.5 | filesizeformat(binary=true) }}"))
    end

    it "divides the float through the unit loop" do
      assert_equal("1.0 kB 1.5 kB 1.5 kB 1.0 KiB 1.0 KiB",
        KrikriJinja.render("{{ 1000.5 | filesizeformat }} {{ 1500.5 | filesizeformat }} {{ 1536.0 | filesizeformat }} {{ 1024.0 | filesizeformat(true) }} {{ 1024.5 | filesizeformat(true) }}"))
      assert_equal("1.0 kB", KrikriJinja.render("{{ 1024 | filesizeformat(binary=false) }}"))
    end

    it "rounds like Python's round(..., 1)" do
      assert_equal("1.2 kB", KrikriJinja.render("{{ 1250.0 | filesizeformat }}"))
      assert_equal("1.3 kB", KrikriJinja.render("{{ 1250.25 | filesizeformat }}"))
      assert_equal("1.1 kB 1.1 kB 2.2 kB 2.5 kB",
        KrikriJinja.render("{{ 1050.0 | filesizeformat }} {{ 1150.0 | filesizeformat }} {{ 2250.0 | filesizeformat }} {{ 2450.0 | filesizeformat }}"))
    end

    it "handles negative values like real Jinja2" do
      assert_equal("-1 Bytes", KrikriJinja.render("{{ -1.5 | filesizeformat }}"))
      assert_equal("-1 Bytes", KrikriJinja.render("{{ -1.0 | filesizeformat }}"))
      assert_equal("0 Bytes", KrikriJinja.render("{{ -0.5 | filesizeformat }}"))
      assert_equal("0 Bytes", KrikriJinja.render("{{ -0.0 | filesizeformat }}"))
      assert_equal("-1000 Bytes", KrikriJinja.render("{{ -1000.0 | filesizeformat }}"))
      assert_equal("-1000 Bytes", KrikriJinja.render("{{ -1000 | filesizeformat }}"))
      assert_equal("-1024 Bytes", KrikriJinja.render("{{ -1024 | filesizeformat(true) }}"))
    end

    it "preserves float semantics for numeric strings" do
      assert_equal("42 Bytes|-12 Bytes|1.0 KiB",
        KrikriJinja.render("{{ '42' | filesizeformat }}|{{ ' -12 ' | filesizeformat }}|{{ '1024' | filesizeformat(true) }}"))
      assert_equal("1 Bytes", KrikriJinja.render("{{ '1.5' | filesizeformat }}"))
      assert_equal("1 Byte", KrikriJinja.render("{{ '1.0' | filesizeformat }}"))
      assert_equal("1.0 kB", KrikriJinja.render("{{ '1e3' | filesizeformat }}"))
      assert_equal("inf YB", KrikriJinja.render("{{ 'inf' | filesizeformat }}"))
      assert_equal("nan YB", KrikriJinja.render("{{ 'nan' | filesizeformat }}"))
    end

    it "keeps bool and bigint paths working" do
      assert_equal("1 Byte", KrikriJinja.render("{{ true | filesizeformat }}"))
      assert_equal("0 Bytes", KrikriJinja.render("{{ false | filesizeformat }}"))
      assert_equal("9.2 EB", KrikriJinja.render("{{ 9223372036854775808 | filesizeformat }}"))
    end

    it "rejects unconvertible strings and non-numbers" do
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ 'abc' | filesizeformat }}") }
      assert(err.message.to_s.includes?("could not convert string to float: 'abc'"))
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ none | filesizeformat }}") }
    end

    it "keeps the host-facing Int64/BigIntValue/String API" do
      prefixes = ["kB", "MB", "GB", "TB", "PB", "EB", "ZB", "YB"]
      assert_equal("1 Byte", KrikriJinja.filesizeformat(1i64, 1000i64, prefixes, false))
      assert_equal("1.0 kB", KrikriJinja.filesizeformat(1000i64, 1000i64, prefixes, false))
      assert_equal("9.2 EB", KrikriJinja.filesizeformat(KrikriJinja::BigIntValue.new("9223372036854775808"), 1000i64, prefixes, false))
      assert_equal("42 Bytes", KrikriJinja.filesizeformat("42", 1000i64, prefixes, false))
      assert_equal("1 Bytes", KrikriJinja.filesizeformat("1.5", 1000i64, prefixes, false))
      assert_equal("1.5 kB", KrikriJinja.filesizeformat(1500.5, 1000i64, prefixes, false))
    end
  end
end
