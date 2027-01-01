require "../spec_helper"
require "../../src/krikri_jinja"

private class NamedHost < KrikriJinja::HostObject
  def to_s(io : IO) : Nil
    io << "named"
  end

  def python_type_name : String
    "Named"
  end
end

private class RaisingResolver < KrikriJinja::VariableResolver
  def resolve(name : String) : KrikriJinja::AnyValue?
    raise KrikriJinja::TemplateError.new("resolver failed", 3, kind: KrikriJinja::ErrorKind::Type,
      operand_types: ["int", "str"], object_type: "dict", attribute: "x")
  end
end

private def raising_filter(_v : KrikriJinja::AnyValue, _a : Array(KrikriJinja::AnyValue),
                           _k : Hash(String, KrikriJinja::AnyValue), _c : KrikriJinja::Context) : KrikriJinja::AnyValue
  raise KrikriJinja::TemplateError.new("filter failed", 4, kind: KrikriJinja::ErrorKind::Undefined,
    undefined_name: "gone", object_type: "list", key: "2")
end

private def raising_test(_v : KrikriJinja::AnyValue, _a : Array(KrikriJinja::AnyValue),
                         _k : Hash(String, KrikriJinja::AnyValue), _c : KrikriJinja::Context) : Bool
  raise KrikriJinja::TemplateError.new("test failed", 2, kind: KrikriJinja::ErrorKind::Type,
    operand_types: ["dict", "list"])
end

private def error_of(template : String, strict : Bool = false, variables = {} of String => KrikriJinja::AnyValue) : KrikriJinja::TemplateError
  engine = KrikriJinja::Engine.new(nil,
    undefined: strict ? KrikriJinja::StrictUndefined.new : KrikriJinja::Undefined.new)
  engine.render_string(template, variables)
  raise "expected TemplateError for #{template}"
rescue err : KrikriJinja::TemplateError
  err
end

describe "Python type labels" do
  it "names every value type without Crystal class names" do
    labels = {
      KrikriJinja::AnyValue.new(1_i64)                                                        => "int",
      KrikriJinja::AnyValue.new(1.5)                                                          => "float",
      KrikriJinja::AnyValue.new(true)                                                         => "bool",
      KrikriJinja::AnyValue.new(nil)                                                          => "NoneType",
      KrikriJinja::AnyValue.new("x")                                                          => "str",
      KrikriJinja::AnyValue.new([KrikriJinja::AnyValue.new(1_i64)])                           => "list",
      KrikriJinja::AnyValue.new({} of String => KrikriJinja::AnyValue)                        => "dict",
      KrikriJinja::AnyValue.new(KrikriJinja::TupleValue.new([] of KrikriJinja::AnyValue))     => "tuple",
      KrikriJinja::AnyValue.new(KrikriJinja::GeneratorValue.new([] of KrikriJinja::AnyValue)) => "generator",
      KrikriJinja::AnyValue.new(KrikriJinja::Undefined.new("x"))                              => "Undefined",
      KrikriJinja::AnyValue.new(KrikriJinja::StrictUndefined.new("x"))                        => "StrictUndefined",
      KrikriJinja::AnyValue.new(NamedHost.new)                                                => "Named",
    }
    labels.each do |value, expected|
      assert_equal(expected, KrikriJinja.type_label(value))
    end
  end
end

describe "structured runtime errors" do
  it "keeps new constructor fields optional and serializes them" do
    plain = KrikriJinja::TemplateError.new("plain", 1)
    assert_nil(plain.operand_types)
    assert_nil(plain.undefined_name)
    assert_nil(plain.object_type)
    assert_nil(plain.attribute)
    assert_nil(plain.key)
    assert_equal(false, plain.to_json.includes?("operand_types"))

    err = KrikriJinja::TemplateError.new("x", 2, kind: KrikriJinja::ErrorKind::Type,
      operand_types: ["int", "str"], undefined_name: "u", object_type: "dict",
      attribute: "attr", key: "k")
    json = JSON.parse(err.to_json)
    assert_equal("type", json["kind"].as_s)
    assert_equal(["int", "str"], json["operand_types"].as_a.map(&.as_s))
    assert_equal("u", json["undefined_name"].as_s)
    assert_equal("dict", json["object_type"].as_s)
    assert_equal("attr", json["attribute"].as_s)
    assert_equal("k", json["key"].as_s)
    assert_equal("int", err.left_type)
    assert_equal("str", err.right_type)
  end

  it "uses Python wording, kind and operand fields for arithmetic and concatenation" do
    cases = {
      "{{ (1,2) + 3 }}" => {"can only concatenate tuple (not \"int\") to tuple", ["tuple", "int"]},
      "{{ [1] + 'a' }}" => {"can only concatenate list (not \"str\") to list", ["list", "str"]},
      "{{ 'a' + 1 }}"   => {"can only concatenate str (not \"int\") to str", ["str", "int"]},
      "{{ 1 + 'a' }}"   => {"unsupported operand type(s) for +: 'int' and 'str'", ["int", "str"]},
      "{{ 1 - 'a' }}"   => {"unsupported operand type(s) for -: 'int' and 'str'", ["int", "str"]},
      "{{ 1 / 'a' }}"   => {"unsupported operand type(s) for /: 'int' and 'str'", ["int", "str"]},
      "{{ 1 // 'a' }}"  => {"unsupported operand type(s) for //: 'int' and 'str'", ["int", "str"]},
      "{{ 1 % 'a' }}"   => {"unsupported operand type(s) for %: 'int' and 'str'", ["int", "str"]},
      "{{ 1 ** 'a' }}"  => {"unsupported operand type(s) for ** or pow(): 'int' and 'str'", ["int", "str"]},
      "{{ 'a' * 'b' }}" => {"can't multiply sequence by non-int of type 'str'", ["str", "str"]},
      "{{ 1.5 * 'a' }}" => {"can't multiply sequence by non-int of type 'float'", ["float", "str"]},
      "{{ {} * 2 }}"    => {"unsupported operand type(s) for *: 'dict' and 'int'", ["dict", "int"]},
      "{{ -'a' }}"      => {"bad operand type for unary -: 'str'", ["str"]},
      "{{ +'a' }}"      => {"bad operand type for unary +: 'str'", ["str"]},
    }
    cases.each do |template, (message, types)|
      err = error_of(template)
      assert_equal(message, err.raw_message, template)
      assert_equal(KrikriJinja::ErrorKind::Type, err.kind, template)
      assert_equal(types, err.operand_types, template)
    end
  end

  it "uses Python wording and kind for comparison, containment and call errors" do
    err = error_of("{{ {} < [] }}")
    assert_equal("'<' not supported between instances of 'dict' and 'list'", err.raw_message)
    assert_equal(KrikriJinja::ErrorKind::Type, err.kind)
    assert_equal(["dict", "list"], err.operand_types)
    assert_equal("'>' not supported between instances of 'list' and 'tuple'", error_of("{{ [1] > (1,) }}").raw_message)
    assert_equal("'<=' not supported between instances of 'str' and 'int'", error_of("{{ 'a' <= 1 }}").raw_message)
    assert_equal("argument of type 'int' is not iterable", error_of("{{ 1 in 2 }}").raw_message)
    assert_equal("'in <string>' requires string as left operand, not int",
      error_of("{{ 1 in 'abc' }}").raw_message)
    assert_equal("'in <string>' requires string as left operand, not StrictUndefined",
      error_of("{{ nope in 'abc' }}", strict: true).raw_message)
    ["1", "'a'", "[1]", "{}", "None", "True", "1.5"].each do |literal|
      err = error_of("{{ #{literal}() }}")
      assert_equal(KrikriJinja::ErrorKind::Type, err.kind)
      assert(err.raw_message.ends_with?("object is not callable"), err.raw_message)
      assert_equal(1, err.operand_types.not_nil!.size)
    end
  end

  it "reports iteration, len, conversion and mixed aggregate errors" do
    {
      "{{ 1 | length }}"             => "object of type 'int' has no len()",
      "{{ 1 | list }}"               => "'int' object is not iterable",
      "{{ 1 | join(',') }}"          => "'int' object is not iterable",
      "{{ 1 | sort }}"               => "'int' object is not iterable",
      "{{ 1 | first }}"              => "'int' object is not iterable",
      "{{ 1 | last }}"               => "'int' object is not reversible",
      "{% for x in 1 %}{% endfor %}" => "'int' object is not iterable",
      "{{ range('a') }}"             => "'str' object cannot be interpreted as an integer",
      "{{ 1.5 | round('x') }}"       => "'str' object cannot be interpreted as an integer",
      "{{ 'ab' | center('x') }}"     => "'str' object cannot be interpreted as an integer",
      "{{ 5 | random('x') }}"        => "'str' object cannot be interpreted as an integer",
      "{{ dict(1) }}"                => "'int' object is not iterable",
    }.each do |template, message|
      err = error_of(template)
      assert_equal(message, err.raw_message, template)
      assert_equal(KrikriJinja::ErrorKind::Type, err.kind, template)
    end
    assert_equal("'<' not supported between instances of 'str' and 'int'", error_of("{{ [1, 'a'] | sort }}").raw_message)
    assert_equal("'<' not supported between instances of 'str' and 'int'", error_of("{{ [1, 'a'] | min }}").raw_message)
    assert_equal("'>' not supported between instances of 'str' and 'int'", error_of("{{ [1, 'a'] | max }}").raw_message)
    assert_equal("unsupported operand type(s) for +: 'int' and 'str'", error_of("{{ [1, 'a'] | sum }}").raw_message)
    assert_equal("sum() can't sum strings [use ''.join(seq) instead]", error_of("{{ [1,2] | sum(start='a') }}").raw_message)
  end

  it "uses Python wording for unpacking and keeps ValueError as Runtime" do
    err = error_of("{% set a, b = 1 %}")
    assert_equal("cannot unpack non-iterable int object", err.raw_message)
    assert_equal(KrikriJinja::ErrorKind::Type, err.kind)
    too_many = error_of("{% set a, b = [1,2,3] %}")
    assert_equal("too many values to unpack (expected 2)", too_many.raw_message)
    assert_equal(KrikriJinja::ErrorKind::Runtime, too_many.kind)
    too_few = error_of("{% set a, b = [1] %}")
    assert_equal("not enough values to unpack (expected 2, got 1)", too_few.raw_message)
    assert_equal(KrikriJinja::ErrorKind::Runtime, too_few.kind)
  end

  it "marks undefined use and slicing as Undefined with the missing name" do
    ["{{ nope[1:2] }}", "{{ nope[1] }}", "{{ nope + 1 }}", "{{ nope() }}", "{{ nope.foo }}"].each do |template|
      [false, true].each do |strict|
        err = error_of(template, strict: strict)
        assert_equal("'nope' is undefined", err.raw_message, template)
        assert_equal(KrikriJinja::ErrorKind::Undefined, err.kind, template)
        assert_equal("nope", err.undefined_name, template)
      end
    end
  end

  it "records object type and attribute or key for misses" do
    vars = {
      "d"   => KrikriJinja.wrap_value({"a" => 1_i64}),
      "lst" => KrikriJinja.wrap_value([1_i64, 2_i64]),
    }
    attr_err = error_of("{{ d.nope }}", strict: true, variables: vars)
    assert_equal("'dict object' has no attribute 'nope'", attr_err.raw_message)
    assert_equal(KrikriJinja::ErrorKind::Undefined, attr_err.kind)
    assert_equal("dict", attr_err.object_type)
    assert_equal("nope", attr_err.attribute)
    assert_equal("nope", attr_err.undefined_name)

    key_err = error_of("{{ lst[9] }}", strict: true, variables: vars)
    assert_equal("list object has no element 9", key_err.raw_message)
    assert_equal("list", key_err.object_type)
    assert_equal("9", key_err.key)

    dict_key_err = error_of("{{ d[1] }}", strict: true, variables: vars)
    assert_equal("dict object has no element 1", dict_key_err.raw_message)
    assert_equal("dict", dict_key_err.object_type)
    assert_equal("1", dict_key_err.key)
  end

  it "keeps division by zero as Runtime" do
    err = error_of("{{ 1 / 0 }}")
    assert_equal("division by zero", err.raw_message)
    assert_equal(KrikriJinja::ErrorKind::Runtime, err.kind)
  end

  it "keeps kind and fields through filters, tests, macros, includes and resolvers" do
    engine = KrikriJinja::Engine.new(KrikriJinja::DictLoader.new({
      "part.html" => "{{ nope + 1 }}",
    }))
    engine.register_filter("boom") { |v, a, k, c| raising_filter(v, a, k, c) }

    err = assert_raises(KrikriJinja::TemplateError) { engine.render_string("{{ 1 | boom }}") }
    assert_equal(KrikriJinja::ErrorKind::Undefined, err.kind)
    assert_equal("gone", err.undefined_name)
    assert_equal("list", err.object_type)
    assert_equal("2", err.key)
    assert_equal("filter failed", err.raw_message)

    engine2 = KrikriJinja::Engine.new
    engine2.register_test("boom_test") { |v, a, k, c| raising_test(v, a, k, c) }
    terr = assert_raises(KrikriJinja::TemplateError) { engine2.render_string("{{ 1 is boom_test }}") }
    assert_equal(KrikriJinja::ErrorKind::Type, terr.kind)
    assert_equal(["dict", "list"], terr.operand_types)

    merr = assert_raises(KrikriJinja::TemplateError) { engine.render_string("{% macro m() %}{{ nope + 1 }}{% endmacro %}{{ m() }}") }
    assert_equal(KrikriJinja::ErrorKind::Undefined, merr.kind)
    assert_equal("nope", merr.undefined_name)

    ierr = assert_raises(KrikriJinja::TemplateError) { engine.render_string("{% include 'part.html' %}") }
    assert_equal(KrikriJinja::ErrorKind::Undefined, ierr.kind)
    assert_equal("nope", ierr.undefined_name)

    node = KrikriJinja::Parser.parse_expression("x")
    rerr = assert_raises(KrikriJinja::TemplateError) do
      engine.evaluate_parsed(node, resolver: RaisingResolver.new)
    end
    assert_equal(KrikriJinja::ErrorKind::Type, rerr.kind)
    assert_equal(["int", "str"], rerr.operand_types)
    assert_equal("dict", rerr.object_type)
    assert_equal("x", rerr.attribute)
  end
end
