require "../spec_helper"
require "../../src/krikri_jinja"

# Jinja2's built-in filters test their boolean options with Python truthiness,
# so truthy non-bool values (1, non-empty strings/lists) take the enabled
# branch and falsy ones (0, '', []) the disabled branch. Expected outputs were
# verified against Jinja2 3.1.6.

private def render_bool_truthy_strict(source : String)
  engine = KrikriJinja::Engine.new(nil, {} of String => KrikriJinja::AnyV, KrikriJinja::LexerOptions.new, false, KrikriJinja::StrictUndefined.new)
  engine.render_string(source, {} of String => KrikriJinja::AnyValue)
end

describe "boolean filter options use Python truthiness" do
  it "applies truthiness to unique's case_sensitive" do
    assert_equal("['A', 'a']", KrikriJinja.render("{{ ['A', 'a'] | unique(case_sensitive=1) | list }}"))
    assert_equal("['A']", KrikriJinja.render("{{ ['A', 'a'] | unique(case_sensitive=0) | list }}"))
    assert_equal("['A']", KrikriJinja.render("{{ ['A', 'a'] | unique(case_sensitive='') | list }}"))
    assert_equal("['A', 'a']", KrikriJinja.render("{{ ['A', 'a'] | unique(case_sensitive='x') | list }}"))
    assert_equal("['A', 'a']", KrikriJinja.render("{{ ['A', 'a'] | unique(case_sensitive=[1]) | list }}"))
    assert_equal("['A']", KrikriJinja.render("{{ ['A', 'a'] | unique(case_sensitive=[]) | list }}"))
    assert_equal("['A', 'a']", KrikriJinja.render("{{ ['A', 'a'] | unique(1) | list }}"))
    assert_equal("['A']", KrikriJinja.render("{{ ['A', 'a'] | unique(0) | list }}"))
  end

  it "applies truthiness to min and max case_sensitive" do
    assert_equal("B", KrikriJinja.render("{{ ['a', 'B'] | min(case_sensitive=1) }}"))
    assert_equal("a", KrikriJinja.render("{{ ['a', 'B'] | min(case_sensitive=0) }}"))
    assert_equal("B", KrikriJinja.render("{{ ['a', 'B'] | min(case_sensitive='x') }}"))
    assert_equal("a", KrikriJinja.render("{{ ['a', 'B'] | min(case_sensitive='') }}"))
    assert_equal("a", KrikriJinja.render("{{ ['a', 'B'] | max(case_sensitive=1) }}"))
    assert_equal("B", KrikriJinja.render("{{ ['a', 'B'] | max(case_sensitive=0) }}"))
    assert_equal("B", KrikriJinja.render("{{ ['a', 'B'] | max(0) }}"))
    assert_equal("B", KrikriJinja.render("{{ ['a', 'B'] | max(case_sensitive=[]) }}"))
  end

  it "applies truthiness to sort reverse and case_sensitive" do
    assert_equal("[3, 2, 1]", KrikriJinja.render("{{ [1, 2, 3] | sort(reverse=1) | list }}"))
    assert_equal("[1, 2, 3]", KrikriJinja.render("{{ [1, 2, 3] | sort(reverse=0) | list }}"))
    assert_equal("[1, 2, 3]", KrikriJinja.render("{{ [1, 2, 3] | sort(reverse='') | list }}"))
    assert_equal("[3, 2, 1]", KrikriJinja.render("{{ [1, 2, 3] | sort(reverse='x') | list }}"))
    assert_equal("[3, 2, 1]", KrikriJinja.render("{{ [1, 2, 3] | sort(1) | list }}"))
    assert_equal("[1, 2, 3]", KrikriJinja.render("{{ [1, 2, 3] | sort(0) | list }}"))
    assert_equal("['A', 'a']", KrikriJinja.render("{{ ['A', 'a'] | sort(case_sensitive=1) | list }}"))
    assert_equal("['A', 'a']", KrikriJinja.render("{{ ['A', 'a'] | sort(case_sensitive=[]) | list }}"))
  end

  it "applies truthiness to dictsort case_sensitive and reverse" do
    assert_equal("[('b', 2), ('a', 1)]", KrikriJinja.render("{{ {'a': 1, 'b': 2} | dictsort(reverse=1) }}"))
    assert_equal("[('a', 1), ('b', 2)]", KrikriJinja.render("{{ {'a': 1, 'b': 2} | dictsort(reverse=0) }}"))
    assert_equal("[('a', 1), ('b', 2)]", KrikriJinja.render("{{ {'a': 1, 'b': 2} | dictsort(reverse='') }}"))
    assert_equal("[('B', 1), ('a', 2)]", KrikriJinja.render("{{ {'a': 2, 'B': 1} | dictsort(case_sensitive=1) }}"))
    assert_equal("[('a', 2), ('B', 1)]", KrikriJinja.render("{{ {'a': 2, 'B': 1} | dictsort(case_sensitive=0) }}"))
  end

  it "applies truthiness to groupby case_sensitive" do
    tmpl = "{{ items | groupby('k', case_sensitive=CS) | map(attribute='grouper') | list }}"
    vars = {"items" => JSON.parse("[{\"k\":\"A\",\"n\":1},{\"k\":\"a\",\"n\":2}]")}
    assert_equal("['A', 'a']", KrikriJinja.render(tmpl.gsub("CS", "1"), vars))
    assert_equal("['A']", KrikriJinja.render(tmpl.gsub("CS", "0"), vars))
    assert_equal("['A']", KrikriJinja.render(tmpl.gsub("CS", "''"), vars))
    assert_equal("['A', 'a']", KrikriJinja.render(tmpl.gsub("CS", "'x'"), vars))
    assert_equal("['A']", KrikriJinja.render(tmpl.gsub("CS", "[]"), vars))
    assert_equal("['A', 'a']", KrikriJinja.render(tmpl.gsub("CS", "[1]"), vars))
  end

  it "applies truthiness to indent first and blank" do
    assert_equal("  a\n  b", KrikriJinja.render("{{ 'a\\nb' | indent(2, first=1) }}"))
    assert_equal("a\n  b", KrikriJinja.render("{{ 'a\\nb' | indent(2, first=0) }}"))
    assert_equal("a\n  b", KrikriJinja.render("{{ 'a\\nb' | indent(2, first='') }}"))
    assert_equal("  a\n  b", KrikriJinja.render("{{ 'a\\nb' | indent(2, first='x') }}"))
    assert_equal("a\n  b", KrikriJinja.render("{{ 'a\\nb' | indent(2, first=[]) }}"))
    assert_equal("  a\n  b", KrikriJinja.render("{{ 'a\\nb' | indent(2, first=[1]) }}"))
    assert_equal("a\n  \n  b", KrikriJinja.render("{{ 'a\\n\\nb' | indent(2, blank=1) }}"))
    assert_equal("a\n\n  b", KrikriJinja.render("{{ 'a\\n\\nb' | indent(2, blank=0) }}"))
    assert_equal("a\n\n  b", KrikriJinja.render("{{ 'a\\n\\nb' | indent(2, blank='') }}"))
    assert_equal("a\n  \n  b", KrikriJinja.render("{{ 'a\\n\\nb' | indent(2, blank='x') }}"))
    assert_equal("  a\n  \n  b", KrikriJinja.render("{{ 'a\\n\\nb' | indent(2, first=1, blank=1) }}"))
    assert_equal("a\n\n  b", KrikriJinja.render("{{ 'a\\n\\nb' | indent(2, first='', blank='') }}"))
  end

  it "applies truthiness to filesizeformat binary" do
    assert_equal("1.0 KiB", KrikriJinja.render("{{ 1024 | filesizeformat(binary=1) }}"))
    assert_equal("1.0 kB", KrikriJinja.render("{{ 1024 | filesizeformat(binary=0) }}"))
    assert_equal("1.0 kB", KrikriJinja.render("{{ 1024 | filesizeformat(binary='') }}"))
    assert_equal("1.0 KiB", KrikriJinja.render("{{ 1024 | filesizeformat(binary='x') }}"))
    assert_equal("1.0 kB", KrikriJinja.render("{{ 1024 | filesizeformat(binary=[]) }}"))
    assert_equal("1.0 KiB", KrikriJinja.render("{{ 1024 | filesizeformat(binary=[1]) }}"))
    assert_equal("1.0 KiB", KrikriJinja.render("{{ 1024 | filesizeformat(1) }}"))
    assert_equal("1.0 kB", KrikriJinja.render("{{ 1024 | filesizeformat(0) }}"))
    assert_equal("1.0 kB", KrikriJinja.render("{{ 1024 | filesizeformat(binary=none) }}"))
  end

  it "applies truthiness to default's boolean option" do
    assert_equal("d", KrikriJinja.render("{{ '' | default('d', boolean=1) }}"))
    assert_equal("d", KrikriJinja.render("{{ 0 | default('d', boolean=1) }}"))
    assert_equal("d", KrikriJinja.render("{{ [] | default('d', boolean=1) }}"))
    assert_equal("d", KrikriJinja.render("{{ [] | default('d', boolean='x') }}"))
    assert_equal("d", KrikriJinja.render("{{ [] | default('d', boolean=[1]) }}"))
    assert_equal("x", KrikriJinja.render("{{ 'x' | default('d', boolean=1) }}"))
    assert_equal("0", KrikriJinja.render("{{ 0 | default('d', boolean=0) }}"))
    assert_equal("0", KrikriJinja.render("{{ 0 | default('d', boolean='') }}"))
    assert_equal("[]", KrikriJinja.render("{{ [] | default('d', boolean=[]) }}"))
    assert_equal("None", KrikriJinja.render("{{ none | default('d', boolean='') }}"))
    assert_equal("d", KrikriJinja.render("{{ none | default('d', boolean='x') }}"))
  end

  it "applies truthiness to truncate killwords" do
    assert_equal("foo b...", KrikriJinja.render("{{ 'foo bar baz qux' | truncate(8, killwords=1, leeway=0) }}"))
    assert_equal("foo...", KrikriJinja.render("{{ 'foo bar baz qux' | truncate(8, killwords=0, leeway=0) }}"))
    assert_equal("foo b...", KrikriJinja.render("{{ 'foo bar baz qux' | truncate(8, killwords='x', leeway=0) }}"))
    assert_equal("foo...", KrikriJinja.render("{{ 'foo bar baz qux' | truncate(8, killwords='', leeway=0) }}"))
    assert_equal("foo b...", KrikriJinja.render("{{ 'foo bar baz qux' | truncate(8, 1, leeway=0) }}"))
    assert_equal("foo...", KrikriJinja.render("{{ 'foo bar baz qux' | truncate(8, 0, leeway=0) }}"))
  end

  it "applies truthiness to xmlattr autospace and wordwrap flags" do
    assert_equal("a=\"1\"", KrikriJinja.render("{{ {'a': 1} | xmlattr(autospace=[]) }}"))
    assert_equal(" a=\"1\"", KrikriJinja.render("{{ {'a': 1} | xmlattr(autospace='x') }}"))
    assert_equal("a=\"1\"", KrikriJinja.render("{{ {'a': 1} | xmlattr(autospace=0) }}"))
    assert_equal("a\nb", KrikriJinja.render("{{ 'a b' | wordwrap(1, break_long_words=[]) }}"))
  end

  it "treats an undefined boolean argument as falsy by default and raises under strict undefined" do
    assert_equal("['A']", KrikriJinja.render("{{ ['A', 'a'] | unique(case_sensitive=missing) | list }}"))
    assert_equal("1.0 kB", KrikriJinja.render("{{ 1024 | filesizeformat(binary=missing) }}"))
    assert_raises(KrikriJinja::TemplateError) do
      render_bool_truthy_strict("{{ ['A', 'a'] | unique(case_sensitive=missing) | list }}")
    end
    assert_raises(KrikriJinja::TemplateError) do
      render_bool_truthy_strict("{{ 1024 | filesizeformat(binary=missing) }}")
    end
  end

  it "rejects a positional and keyword value for the same boolean option, like Python" do
    ["{{ ['A', 'a'] | unique(1, case_sensitive=0) }}",
     "{{ 1024 | filesizeformat(1, binary=0) }}",
     "{{ 'a\\nb' | indent(2, 1, first=0) }}",
    ].each do |source|
      assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(source) }
    end
  end
end
