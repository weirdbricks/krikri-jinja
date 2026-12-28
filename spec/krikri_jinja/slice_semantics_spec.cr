require "../spec_helper"
require "../../src/krikri_jinja"

# Slice bounds are validated like CPython's slice objects, and chainable
# undefined values chain through a slice instead of raising. Unary plus
# converts a bool to int the way Python/Jinja2/ansible-core 2.21.6 do.
# Expected outputs and error wording were verified empirically against
# Jinja2 3.1.6 and real ansible-playbook (ansible-core 2.21.6).
private def slice_chain_engine : KrikriJinja::Engine
  KrikriJinja::Engine.new(undefined: KrikriJinja::Undefined.new(chainable: true))
end

private def slice_strict_engine(chainable : Bool = false) : KrikriJinja::Engine
  KrikriJinja::Engine.new(nil, undefined: KrikriJinja::StrictUndefined.new(chainable: chainable))
end

private def slice_error(source : String, engine : KrikriJinja::Engine? = nil) : KrikriJinja::TemplateError
  begin
    if engine
      engine.render_string(source, KrikriJinja.context({} of String => String))
    else
      KrikriJinja.render(source)
    end
  rescue err : KrikriJinja::TemplateError
    return err
  end
  raise "expected TemplateError for #{source.inspect}"
end

private def slice_chain_render(source : String) : String
  slice_chain_engine.render_string(source, KrikriJinja.context({} of String => String))
end

describe "slice semantics" do
  it "raises Python's slice-index TypeError for undefined and non-integer start/stop/step" do
    [
      "{{ 'abc'[nope:] }}",
      "{{ 'abc'[1:nope] }}",
      "{{ 'abc'[1:2:nope] }}",
      "{{ 'abc'[::nope] }}",
      "{{ [1,2,3][nope:2] }}",
      "{{ [1,2,3][1:nope] }}",
      "{{ [1,2,3][::nope] }}",
      "{{ (1,2,3)[nope:2] }}",
      "{{ range(5)[nope:2] }}",
      "{{ 'abc'[1.5:] }}",
      "{{ 'abc'[:1.5] }}",
      "{{ 'abc'[::1.5] }}",
      "{{ 'abc'['1':] }}",
      "{{ 'abc'[[1]:] }}",
      "{{ [1,2][1.5:] }}",
      "{{ (1,2)[1.5:] }}",
      "{{ range(5)[1.5:] }}",
    ].each do |template|
      err = slice_error(template)
      assert_equal("slice indices must be integers or None or have an __index__ method", err.raw_message, template)
      assert_equal(KrikriJinja::ErrorKind::Type, err.kind, template)
    end
  end

  it "checks for a zero step before validating the other bounds" do
    ["{{ 'abc'[::0] }}", "{{ 'abc'[nope::0] }}", "{{ 'abc'[1.5::0] }}",
     "{{ [1,2,3][::0] }}", "{{ (1,2,3)[::0] }}", "{{ range(5)[::0] }}",
     "{{ 'abc'[::False] }}", "{{ 'abc'[::false] }}",
     "{{ 'abc'[nope::False] }}"].each do |template|
      err = slice_error(template)
      assert_equal("slice step cannot be zero", err.raw_message, template)
      assert_equal(KrikriJinja::ErrorKind::Runtime, err.kind, template)
    end
  end

  it "accepts None, bool and integer bounds and clamps big integers" do
    assert_equal("ab", KrikriJinja.render("{{ 'abc'[None:2] }}"))
    assert_equal("bc", KrikriJinja.render("{{ 'abc'[True:3] }}"))
    assert_equal("abc", KrikriJinja.render("{{ 'abc'[False:3] }}"))
    assert_equal("abc", KrikriJinja.render("{{ 'abc'[::True] }}"))
    assert_equal("cba", KrikriJinja.render("{{ 'abc'[::-1] }}"))
    assert_equal("cb", KrikriJinja.render("{{ 'abc'[2:0:-1] }}"))
    assert_equal("", KrikriJinja.render("{{ 'abc'[10**30:] }}"))
    assert_equal("abc", KrikriJinja.render("{{ 'abc'[0:10**30] }}"))
    assert_equal("", KrikriJinja.render("{{ 'abc'[:-(10**30)] }}"))
    assert_equal("[3, 2, 1]", KrikriJinja.render("{{ [1,2,3][::-1] }}"))
    assert_equal("(3, 2, 1)", KrikriJinja.render("{{ (1,2,3)[::-1] }}"))
    assert_equal("range(4, -1, -1)", KrikriJinja.render("{{ range(5)[::-1] }}"))
  end

  it "raises for a base Undefined slice target and ignores bounds on it" do
    ["{{ missing[0:1] }}", "{{ missing[0:1] | default('D') }}", "{{ missing[0:1] is defined }}",
     "{{ missing[nope:] }}", "{{ missing[::0] }}"].each do |template|
      err = slice_error(template)
      assert_equal("'missing' is undefined", err.raw_message, template)
      assert_equal(KrikriJinja::ErrorKind::Undefined, err.kind, template)
      assert_equal("missing", err.undefined_name, template)
    end
  end

  it "chains a slice on a chainable Undefined like an attribute or item miss" do
    assert_equal("", slice_chain_render("{{ missing[0:1] }}"))
    assert_equal("D", slice_chain_render("{{ missing[0:1] | default('D') }}"))
    assert_equal("False", slice_chain_render("{{ missing[0:1] is defined }}"))
    assert_equal("True", slice_chain_render("{{ missing[0:1] is undefined }}"))
    assert_equal("False", slice_chain_render("{{ missing[0:1].foo is defined }}"))
    assert_equal("False", slice_chain_render("{{ missing[0:1][0] is defined }}"))
    assert_equal("", slice_chain_render("{{ missing[nope:] }}"))
    assert_equal("", slice_chain_render("{{ missing[::0] }}"))
  end

  it "keeps a strict chainable Undefined strict when sliced" do
    engine = slice_strict_engine(chainable: true)
    assert_equal("D", engine.render_string("{{ missing[0:1] | default('D') }}", KrikriJinja.context({} of String => String)))
    assert_equal("False", engine.render_string("{{ missing[0:1] is defined }}", KrikriJinja.context({} of String => String)))
    assert_equal("True", engine.render_string("{{ missing[0:1] is undefined }}", KrikriJinja.context({} of String => String)))
    err = slice_error("{{ missing[0:1] }}", engine)
    assert_equal("'missing' is undefined", err.raw_message)
    assert_equal(KrikriJinja::ErrorKind::Undefined, err.kind)
    assert_equal("missing", err.undefined_name)
  end

  it "raises immediately for a non-chainable strict Undefined slice target" do
    engine = slice_strict_engine
    ["{{ missing[0:1] }}", "{{ missing[0:1] | default('D') }}", "{{ missing[0:1] is defined }}"].each do |template|
      err = slice_error(template, engine)
      assert_equal("'missing' is undefined", err.raw_message, template)
      assert_equal(KrikriJinja::ErrorKind::Undefined, err.kind, template)
    end
  end

  it "keeps the dict slice runtime error and encodes undefined bounds" do
    err = slice_error("{{ {'a':1}[0:1] }}")
    assert_equal("slice(0, 1, None)", err.raw_message)
    assert_equal(KrikriJinja::ErrorKind::Runtime, err.kind)

    float_err = slice_error("{{ {'a':1}[1.5:] }}")
    assert_equal("slice(1.5, None, None)", float_err.raw_message)
    assert_equal(KrikriJinja::ErrorKind::Runtime, float_err.kind)

    undef_err = slice_error("{{ {'a':1}[nope:] }}")
    assert_equal("slice(Undefined, None, None)", undef_err.raw_message)
    assert_equal(KrikriJinja::ErrorKind::Runtime, undef_err.kind)

    zero_err = slice_error("{{ {'a':1}[::0] }}")
    assert_equal("slice(None, None, 0)", zero_err.raw_message)
    assert_equal(KrikriJinja::ErrorKind::Runtime, zero_err.kind)
  end

  it "raises the undefined bound's error for a dict slice under strict undefined" do
    err = slice_error("{{ {'a':1}[nope:] }}", slice_strict_engine)
    assert_equal("'nope' is undefined", err.raw_message)
    assert_equal(KrikriJinja::ErrorKind::Undefined, err.kind)
    assert_equal("nope", err.undefined_name)
  end

  it "does not validate bounds before the scalar target rejects slicing" do
    assert_equal("", KrikriJinja.render("{{ 5[0:1] }}"))
    assert_equal("", KrikriJinja.render("{{ 5[nope:] }}"))
    assert_equal("", KrikriJinja.render("{{ none[nope:] }}"))
    ["{{ 5[nope:] }}", "{{ none[nope:] }}", "{{ 5[::0] }}", "{{ none[::0] }}"].each do |template|
      err = slice_error(template, slice_strict_engine)
      assert_match(/object is not subscriptable/, err.raw_message, template)
      assert_equal(KrikriJinja::ErrorKind::Type, err.kind, template)
    end
  end
end

describe "unary plus on bools" do
  it "converts bools to ints like Python and leaves numbers unchanged" do
    assert_equal("1", KrikriJinja.render("{{ +true }}"))
    assert_equal("0", KrikriJinja.render("{{ +false }}"))
    assert_equal("1", KrikriJinja.render("{{ +1 }}"))
    assert_equal("-1", KrikriJinja.render("{{ +(-1) }}"))
    assert_equal("1.5", KrikriJinja.render("{{ +1.5 }}"))
    assert_equal("9223372036854775808", KrikriJinja.render("{{ +9223372036854775808 }}"))
    assert_equal("-1", KrikriJinja.render("{{ -true }}"))
    assert_equal("0", KrikriJinja.render("{{ -false }}"))
    assert_equal("1", KrikriJinja.render("{{ +true | string }}"))
  end

  it "still rejects non-numeric operands with Python's TypeError wording" do
    {"{{ +'a' }}" => "'str'", "{{ +none }}" => "'NoneType'",
     "{{ +[] }}" => "'list'", "{{ +(1,) }}" => "'tuple'",
     "{{ +{'a': 1} }}" => "'dict'"}.each do |template, label|
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(template) }
      assert_equal("bad operand type for unary +: #{label}", err.raw_message, template)
      assert_equal(KrikriJinja::ErrorKind::Type, err.kind, template)
    end
  end
end
