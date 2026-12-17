require "../spec_helper"
require "../../src/krikri_jinja"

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
end
