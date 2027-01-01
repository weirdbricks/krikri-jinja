require "../spec_helper"

# CPython rejects unexpected keywords, extra positional arguments, and
# missing required arguments before a built-in filter/test body runs.
# Expected messages were verified against Jinja2 3.1.6 (the function names
# ansible-core's template surface reports).
describe "built-in filter and test argument validation" do
  it "rejects an unexpected keyword on join (FT-003)" do
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ ['a', 'b'] | join(sep=',') }}")
    end
    assert_equal("sync_do_join() got an unexpected keyword argument 'sep'", err.raw_message)
  end

  it "keeps the real join keywords and positional forms working" do
    assert_equal("a,b", KrikriJinja.render("{{ ['a', 'b'] | join(d=',') }}"))
    assert_equal("a,b", KrikriJinja.render("{{ [{'x': 'a'}, {'x': 'b'}] | join(',', 'x') }}"))
  end

  it "rejects a non-integer replace count (FT-005)" do
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 'abc' | replace('a', 'x', 'y') }}")
    end
    assert_equal("'str' object cannot be interpreted as an integer", err.raw_message)
  end

  it "rejects missing and extra replace arguments" do
    missing = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 'abc' | replace('a') }}")
    end
    assert_equal("do_replace() missing 1 required positional argument: 'new'", missing.raw_message)

    extra = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 'abc' | replace('a', 'x', 1, 'extra') }}")
    end
    assert_equal("do_replace() takes from 4 to 5 positional arguments but 6 were given", extra.raw_message)
  end

  it "accepts replace count keywords, bools, none and negative counts" do
    assert_equal("bba", KrikriJinja.render("{{ 'aaa' | replace(old='a', new='b', count=2) }}"))
    assert_equal("baa", KrikriJinja.render("{{ 'aaa' | replace('a', 'b', true) }}"))
    assert_equal("bbb", KrikriJinja.render("{{ 'aaa' | replace('a', 'b', none) }}"))
    assert_equal("bbb", KrikriJinja.render("{{ 'aaa' | replace('a', 'b', -1) }}"))
  end

  it "rejects extra positional arguments to default (FT-006)" do
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 'x' | default('d', true, 'extra') }}")
    end
    assert_equal("do_default() takes from 1 to 3 positional arguments but 4 were given", err.raw_message)
  end

  it "supports the default_value keyword" do
    assert_equal("d", KrikriJinja.render("{{ missing | default(default_value='d', boolean=true) }}"))
  end

  it "rejects extra positional arguments to first (FT-028)" do
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [1, 2] | first(2) }}")
    end
    assert_equal("sync_do_first() takes 2 positional arguments but 3 were given", err.raw_message)
  end

  it "rejects extra arguments to the odd test (FT-018)" do
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 1 is odd(5) }}")
    end
    assert_equal("test_odd() takes 1 positional argument but 2 were given", err.raw_message)
  end

  it "rejects unexpected keywords on tests" do
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 1 is odd(foo=1) }}")
    end
    assert_equal("test_odd() got an unexpected keyword argument 'foo'", err.raw_message)
  end

  it "rejects unknown keywords and extra args on other built-ins" do
    kw = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 'x' | upper(foo=1) }}")
    end
    assert_equal("do_upper() got an unexpected keyword argument 'foo'", kw.raw_message)

    pos = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 'x' | upper(1) }}")
    end
    assert_equal("do_upper() takes 1 positional argument but 2 were given", pos.raw_message)

    test_pos = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 1 is divisibleby(2, 3) }}")
    end
    assert_equal("test_divisibleby() takes 2 positional arguments but 3 were given", test_pos.raw_message)
  end

  it "still rejects chained is-tests at parse time (FT-014)" do
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 'x' is string is defined }}")
    end
    assert_equal("You cannot chain multiple tests with is", err.raw_message)
  end

  it "keeps bare trailing test arguments and chained filters after tests working" do
    assert_equal("True", KrikriJinja.render("{{ 2 is divisibleby 2 }}"))
    assert_equal("True", KrikriJinja.render("{{ 'x' is string }}"))
    assert_equal("True", KrikriJinja.render("{{ true | default(false) is boolean }}"))
    assert_equal("True", KrikriJinja.render("{{ 1 is number == true }}"))
  end

  # krikri #53: map's inner dispatch binds the inner filter's arguments with
  # ArgValidation like a direct call, so the CPython-style messages (verified
  # against Jinja2 3.1.6 with the generator consumed) replace the old
  # hand-rolled soft messages.
  it "binds map's inner filter arguments with the same rules as a direct call" do
    batch = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [1, 2] | map('batch') | list }}")
    end
    assert_equal("do_batch() missing 1 required positional argument: 'linecount'", batch.raw_message)

    slice = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [1, 2] | map('slice') | list }}")
    end
    assert_equal("sync_do_slice() missing 1 required positional argument: 'slices'", slice.raw_message)

    attr = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [{'a': 1}] | map('attr') | list }}")
    end
    assert_equal("do_attr() missing 1 required positional argument: 'name'", attr.raw_message)

    groupby = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [{'a': 1, 'b': 1}] | map('groupby') | list }}")
    end
    assert_equal("sync_do_groupby() missing 1 required positional argument: 'attribute'", groupby.raw_message)

    urlencode = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [1] | map('urlencode', x=1) | list }}")
    end
    assert_equal("do_urlencode() got an unexpected keyword argument 'x'", urlencode.raw_message)

    center = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ ['x'] | map('center', 1, 2) | list }}")
    end
    assert_equal("do_center() takes from 1 to 2 positional arguments but 3 were given", center.raw_message)

    upper = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ ['a'] | map('upper', bogus=1) | list }}")
    end
    assert_equal("do_upper() got an unexpected keyword argument 'bogus'", upper.raw_message)

    trim = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ ['a', 'b'] | map('trim', 'a', 'b') | list }}")
    end
    assert_equal("do_trim() takes from 1 to 2 positional arguments but 3 were given", trim.raw_message)
  end

  # krikri #84: map/select/reject/selectattr/rejectattr resolve the inner test
  # by name at runtime, so they now bind the test's arguments with ArgValidation
  # exactly like a direct `is` call (verified against Jinja2 3.1.6); the
  # CPython-style messages replace the hand-rolled soft raises that lived in the
  # divisibleby/sameas/in test bodies.
  it "binds select/map/selectattr inner test arguments with the same rules as a direct call" do
    select_missing = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [4, 6] | select('divisibleby') | list }}")
    end
    assert_equal("test_divisibleby() missing 1 required positional argument: 'num'", select_missing.raw_message)

    map_missing = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [4, 6] | map(test='divisibleby') | list }}")
    end
    assert_equal("test_divisibleby() missing 1 required positional argument: 'num'", map_missing.raw_message)

    attr_missing = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [{'a': 1}] | selectattr('a', 'divisibleby') | list }}")
    end
    assert_equal("test_divisibleby() missing 1 required positional argument: 'num'", attr_missing.raw_message)

    reject_missing = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [1] | reject('in') | list }}")
    end
    assert_equal("test_in() missing 1 required positional argument: 'seq'", reject_missing.raw_message)

    assert_equal("1,3", KrikriJinja.render("{{ [1, 2, 3, 4] | select('odd') | join(',') }}"))
    assert_equal("4,6", KrikriJinja.render("{{ [4, 6] | select('divisibleby', 2) | join(',') }}"))
  end

  it "keeps map's kwargs-forwarding forms working, including nested map" do
    assert_equal("  a  |  b  ", KrikriJinja.render("{{ ['a', 'b'] | map('center', 5) | join('|') }}"))
    assert_equal("1-2|3-4", KrikriJinja.render("{{ [1, 2, 3, 4] | batch(2) | map('join', '-') | join('|') }}"))
    assert_equal("['A'],['B']", KrikriJinja.render("{{ ['a', 'b'] | map('map', 'upper') | join(',') }}"))
    assert_equal("map requires a filter argument", (assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [1] | map() | list }}")
    end).raw_message)
  end

  it "rejects unexpected keywords on random with the do_random wording" do
    sequence = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [1, 2] | random(bogus=1) }}")
    end
    assert_equal("do_random() got an unexpected keyword argument 'bogus'", sequence.raw_message)

    integer = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 5 | random(bogus=1) }}")
    end
    assert_equal("do_random() got an unexpected keyword argument 'bogus'", integer.raw_message)
  end

  it "keeps random's seed and range extension working" do
    assert_equal("8805", KrikriJinja.render("{{ 65534 | random(seed=1) }}"))
    assert_equal("-4", KrikriJinja.render("{{ [-5, -4, -3, -4, -5] | random(seed=1) }}"))
    assert_equal("1 11 10", KrikriJinja.render("{{ random(10, seed=42) }} {{ random(10, 20, seed=42) }} {{ random(10, 20, 2, seed=42) }}"))
  end

  it "keeps format's positional/keyword mixing error and selectattr's attribute check" do
    mixed = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ 'x' | format(1, y=2) }}")
    end
    assert_equal("can't handle positional and keyword arguments at the same time", mixed.raw_message)

    attribute = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [{'a': 1}] | selectattr() }}")
    end
    assert_equal("selectattr/rejectattr requires an attribute", attribute.raw_message)
  end
end
