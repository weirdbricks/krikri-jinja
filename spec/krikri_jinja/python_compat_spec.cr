require "../spec_helper"
require "../../src/krikri_jinja"

describe "KrikriJinja Python compatibility helpers" do
  it "parses Python float strings with PEP 515 underscores" do
    assert_equal(1000.0, KrikriJinja.parse_python_float("1_000"))
    assert_equal(10.01, KrikriJinja.parse_python_float("1_0.0_1"))
    assert_equal(1.0e100, KrikriJinja.parse_python_float("1e1_00"))
    assert_equal(-1000.0, KrikriJinja.parse_python_float(" -1_000 "))
    assert_nil(KrikriJinja.parse_python_float("_1"))
    assert_nil(KrikriJinja.parse_python_float("1_"))
    assert_nil(KrikriJinja.parse_python_float("1__0"))
    assert_nil(KrikriJinja.parse_python_float("1_.0"))
    assert_nil(KrikriJinja.parse_python_float(""))
  end

  it "matches Jinja/Python int and float filter edge cases" do
    assert_equal("1000.0 10.5", KrikriJinja.render("{{ '1_000' | float }} {{ '1_0.5' | float }}"))
    assert_equal("0.0", KrikriJinja.render("{{ '1__0' | float }}"))
    assert_equal("10 10", KrikriJinja.render("{{ '10' | int(base=1) }} {{ '1_0' | int(base=1) }}"))
    assert_equal("10|0", KrikriJinja.render("{{ '1_0' | int(base=1, default=0) }}|{{ 'x' | int(base=1) }}"))
  end

  it "decodes string escapes in strict lexer and lenient host modes" do
    assert_equal("Aé😀\n\t\a\b\f\v\r\\'\"", KrikriJinja.decode_string_escapes("\\x41\\u00e9\\U0001F600\\n\\t\\a\\b\\f\\v\\r\\\\\\'\\\""))
    assert_equal("A", KrikriJinja.decode_string_escapes("\\101"))
    assert_equal("ab", KrikriJinja.decode_string_escapes("a\\\nb"))
    assert_equal("😀", KrikriJinja.decode_string_escapes("\\uD83D\\uDE00", combine_surrogates: true))
    assert(KrikriJinja.decode_string_escapes("\\uD83D\\uDE00") != "😀")
    # Lenient mode keeps unknown/malformed escapes and octal-like backrefs.
    assert_equal("\\xZZ \\u12 \\1 \\q", KrikriJinja.decode_string_escapes("\\xZZ \\u12 \\1 \\q", strict: false))
    assert_equal("é \b", KrikriJinja.decode_string_escapes("\\u00e9 \\b", strict: false))
    assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.decode_string_escapes("\\x4", strict: true, line: 3)
    end
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.decode_string_escapes("\\U0011FFFF", strict: true, line: 4)
    end
    assert(err.raw_message.includes?("illegal Unicode character"))
  end

  it "translates Python regex unicode escapes to PCRE2 spellings" do
    assert_equal("\\x{00e9}", KrikriJinja.python_regex_pattern("\\u00e9"))
    assert_equal("\\x{0001F600}", KrikriJinja.python_regex_pattern("\\U0001F600"))
    assert_equal("\\\\u00e9", KrikriJinja.python_regex_pattern("\\\\u00e9"))
    assert_equal("\\uZZZZ", KrikriJinja.python_regex_pattern("\\uZZZZ"))
  end

  it "exposes list and tuple as the same sequence for host lookups" do
    tuple = KrikriJinja::AnyValue.new(KrikriJinja::TupleValue.new([KrikriJinja::AnyValue.new(1_i64), KrikriJinja::AnyValue.new(2_i64)]))
    list = KrikriJinja::AnyValue.new([KrikriJinja::AnyValue.new(1_i64), KrikriJinja::AnyValue.new(2_i64)])
    assert_equal(2, KrikriJinja.sequence_items(tuple).not_nil!.size)
    assert_equal(2, KrikriJinja.sequence_items(list).not_nil!.size)
    assert_nil(KrikriJinja.sequence_items(KrikriJinja::AnyValue.new("ab")))
    assert_nil(KrikriJinja.sequence_items(KrikriJinja::AnyValue.new({"a" => KrikriJinja::AnyValue.new(1_i64)})))
    # first/last and attribute reads treat a tuple like its list equivalent.
    assert_equal("1 2", KrikriJinja.render("{% set t = (1, 2) %}{{ t | first }} {{ t | last }}"))
    assert_equal("2, 4", KrikriJinja.render("{% set t = ((1, 2), (3, 4)) %}{{ t | map(attribute='1') | join(', ') }}"))
  end

  it "formats floats identically through the host alias" do
    assert_equal("1e-05", KrikriJinja.py_float_str(1e-5))
    assert_equal("inf", KrikriJinja.py_float_str(Float64::INFINITY))
    assert_equal("-inf nan", "#{KrikriJinja.py_float_str(-Float64::INFINITY)} #{KrikriJinja.py_float_str(Float64::NAN)}")
  end
end

describe "ArgValidation public host API" do
  it "reports CPython binding errors for custom signatures" do
    sig = KrikriJinja::ArgValidation.signature("do_thing", min: 2, max: 3, implicit: 1,
      keywords: ["b", "c"], pos: ["b", "c"])
    assert_nil(KrikriJinja::ArgValidation.error_for(sig, 1, [] of String))
    assert_nil(KrikriJinja::ArgValidation.error_for(sig, 1, ["c"] of String))
    assert_equal("do_thing() missing 1 required positional argument: 'b'",
      KrikriJinja::ArgValidation.error_for(sig, 0, [] of String))
    assert_equal("do_thing() got an unexpected keyword argument 'z'",
      KrikriJinja::ArgValidation.error_for(sig, 1, ["z"] of String))
    assert_equal("do_thing() got multiple values for argument 'b'",
      KrikriJinja::ArgValidation.error_for(sig, 1, ["b"] of String))
    assert_equal("do_thing() takes from 2 to 3 positional arguments but 4 were given",
      KrikriJinja::ArgValidation.error_for(sig, 3, [] of String))
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja::ArgValidation.validate(sig, 3, [] of String)
    end
    assert_equal(KrikriJinja::ErrorKind::Type, err.kind)
  end

  it "supports variadic signatures and keyword-owner overrides" do
    zip_sig = KrikriJinja::ArgValidation.signature("zip", min: 1, max: nil)
    assert_nil(KrikriJinja::ArgValidation.error_for(zip_sig, 9, [] of String))
    assert_equal("zip() got an unexpected keyword argument 'fillvalue'",
      KrikriJinja::ArgValidation.error_for(zip_sig, 1, ["fillvalue"] of String))

    json_sig = KrikriJinja::ArgValidation.signature("to_json", min: 1, max: 2,
      keywords: ["indent"], keyword_owner: "JSONEncoder.__init__")
    assert_equal("JSONEncoder.__init__() got an unexpected keyword argument 'bogus'",
      KrikriJinja::ArgValidation.error_for(json_sig, 0, ["bogus"] of String))
    assert_equal("to_json() takes from 1 to 2 positional arguments but 3 were given",
      KrikriJinja::ArgValidation.error_for(json_sig, 2, [] of String))
  end
end
