require "../spec_helper"

describe "urlencode pair unpacking errors" do
  it "reports CPython's expected/got wording for wrong pair arity" do
    err = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ ['a','b'] | urlencode }}")
    end
    assert_equal("not enough values to unpack (expected 2, got 1)", err.raw_message)

    too_many = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [['a','b','c']] | urlencode }}")
    end
    assert_equal("too many values to unpack (expected 2)", too_many.raw_message)

    non_iterable = assert_raises(KrikriJinja::TemplateError) do
      KrikriJinja.render("{{ [5] | urlencode }}")
    end
    assert_equal("cannot unpack non-iterable int object", non_iterable.raw_message)
  end
end
