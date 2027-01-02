require "../spec_helper"

# krikri #94: the filter bodies read their options through `bind`/`bind_pair`,
# which derive the positional slot from `ArgValidation::FILTER_SIGS` instead of
# restating `args[i]` by hand. These specs are the regression net for that
# refactor: every converted option must bind identically from its positional
# slot and its keyword, and the intentional differences the issue calls out
# must survive - center's falsy positional, groupby's explicit default=None
# (which map drops), join's separator asymmetry, trim's positional-only type
# check, map's hand-rolled raises, and random's keyword-only signature.
describe "filter option binding derived from FILTER_SIGS" do
  # Each row is {label, positional-form template, keyword-form template,
  # expected output}. Every template and expected value was verified identical
  # before and after the refactor (positional form == keyword form == expected).
  EQUIVALENT_BINDINGS = {
    "trim chars"                => {"{{ 'xhix' | trim('x') }}", "{{ 'xhix' | trim(chars='x') }}", "hi"},
    "int default"               => {"{{ 'x' | int('d') }}", "{{ 'x' | int(default='d') }}", "d"},
    "int base"                  => {"{{ 'ff' | int(none, 16) }}", "{{ 'ff' | int(base=16) }}", "255"},
    "float default"             => {"{{ 'x' | float('d') }}", "{{ 'x' | float(default='d') }}", "d"},
    "join d"                    => {"{{ ['a','b'] | join('-') }}", "{{ ['a','b'] | join(d='-') }}", "a-b"},
    "join attribute"            => {"{{ [{'x':'a'},{'x':'b'}] | join(',', 'x') }}", "{{ [{'x':'a'},{'x':'b'}] | join(',', attribute='x') }}", "a,b"},
    "default value"             => {"{{ missing | default('d') }}", "{{ missing | default(default_value='d') }}", "d"},
    "default boolean"           => {"{{ '' | default('d', true) }}", "{{ '' | default('d', boolean=true) }}", "d"},
    "unique case_sensitive"     => {"{{ ['a','A'] | unique(false) | list | join(',') }}", "{{ ['a','A'] | unique(case_sensitive=false) | list | join(',') }}", "a"},
    "min attribute"             => {"{{ [[1,9],[2,8]] | min(false, 1) }}", "{{ [[1,9],[2,8]] | min(attribute=1) }}", "[2, 8]"},
    "max attribute"             => {"{{ [[1,9],[2,8]] | max(false, 1) }}", "{{ [[1,9],[2,8]] | max(attribute=1) }}", "[1, 9]"},
    "sort reverse"              => {"{{ [3,1,2] | sort(true) | list | join(',') }}", "{{ [3,1,2] | sort(reverse=true) | list | join(',') }}", "3,2,1"},
    "sort case_sensitive"       => {"{{ ['b','A'] | sort(false, false) | list | join(',') }}", "{{ ['b','A'] | sort(case_sensitive=false) | list | join(',') }}", "A,b"},
    "sum attribute"             => {"{{ [[1,9],[2,8]] | sum(1) }}", "{{ [[1,9],[2,8]] | sum(attribute=1) }}", "17"},
    "round precision"           => {"{{ 3.14159 | round(2) }}", "{{ 3.14159 | round(precision=2) }}", "3.14"},
    "round method"              => {"{{ 2.5 | round(0, 'ceil') }}", "{{ 2.5 | round(method='ceil') }}", "3.0"},
    "replace old/new"           => {"{{ 'aaa' | replace('a','b') }}", "{{ 'aaa' | replace(old='a', new='b') }}", "bbb"},
    "replace count"             => {"{{ 'aaa' | replace('a','b',2) }}", "{{ 'aaa' | replace('a','b',count=2) }}", "bba"},
    "truncate killwords"        => {"{{ 'abcdefghij' | truncate(4, true) }}", "{{ 'abcdefghij' | truncate(length=4, killwords=true) }}", "a..."},
    "truncate leeway"           => {"{{ 'abcdefgh' | truncate(5, false, '...', 0) }}", "{{ 'abcdefgh' | truncate(length=5, leeway=0) }}", "ab..."},
    "truncate end"              => {"{{ 'abcdefgh' | truncate(5, false, '!', 0) }}", "{{ 'abcdefgh' | truncate(length=5, end='!', leeway=0) }}", "abcd!"},
    "indent width"              => {"{{ 'a\nb' | indent(2) }}", "{{ 'a\nb' | indent(width=2) }}", "a\n  b"},
    "indent first"              => {"{{ 'a\nb' | indent(2, true) }}", "{{ 'a\nb' | indent(2, first=true) }}", "  a\n  b"},
    "indent blank"              => {"{{ 'a\n\nb' | indent(2, false, true) }}", "{{ 'a\n\nb' | indent(width=2, blank=true) }}", "a\n  \n  b"},
    "groupby attribute"         => {"{{ [{'a':'x'},{'a':'y'},{'a':'x'}] | groupby('a') | map(attribute='grouper') | join(',') }}", "{{ [{'a':'x'},{'a':'y'},{'a':'x'}] | groupby(attribute='a') | map(attribute='grouper') | join(',') }}", "x,y"},
    "groupby case_sensitive"    => {"{{ [{'a':'X'},{'a':'x'}] | groupby('a', none, false) | map(attribute='list') | map('length') | join(',') }}", "{{ [{'a':'X'},{'a':'x'}] | groupby('a', case_sensitive=false) | map(attribute='list') | map('length') | join(',') }}", "2"},
    "batch linecount"           => {"{{ [1,2,3,4,5] | batch(2) | list | length }}", "{{ [1,2,3,4,5] | batch(linecount=2) | list | length }}", "3"},
    "batch fill_with"           => {"{{ [1,2,3] | batch(2, '-') | list | join('|') }}", "{{ [1,2,3] | batch(2, fill_with='-') | list | join('|') }}", "[1, 2]|[3, '-']"},
    "slice slices"              => {"{{ [1,2,3,4] | slice(2) | list | join('|') }}", "{{ [1,2,3,4] | slice(slices=2) | list | join('|') }}", "[1, 2]|[3, 4]"},
    "slice fill_with"           => {"{{ [1,2] | slice(3, '-') | list | join('|') }}", "{{ [1,2] | slice(3, fill_with='-') | list | join('|') }}", "[1]|[2]|['-']"},
    "attr name"                 => {"{% set ns = namespace(a=7) %}{{ ns | attr('a') }}", "{% set ns = namespace(a=7) %}{{ ns | attr(name='a') }}", "7"},
    "tojson indent"             => {"{{ {'b':1,'a':2} | tojson(2) }}", "{{ {'b':1,'a':2} | tojson(indent=2) }}", "{\n  \"a\": 2,\n  \"b\": 1\n}"},
    "xmlattr autospace"         => {"{{ {'a':'<'} | xmlattr(true) }}", "{{ {'a':'<'} | xmlattr(autospace=true) }}", " a=\"&lt;\""},
    "wordwrap width"            => {"{{ 'aaa bbb ccc' | wordwrap(3) }}", "{{ 'aaa bbb ccc' | wordwrap(width=3) }}", "aaa\nbbb\nccc"},
    "wordwrap break_long_words" => {"{{ 'aaaa bbbb' | wordwrap(3, false) }}", "{{ 'aaaa bbbb' | wordwrap(width=3, break_long_words=false) }}", "aaaa\nbbbb"},
    "wordwrap wrapstring"       => {"{{ 'aaa bbb' | wordwrap(3, true, '|') }}", "{{ 'aaa bbb' | wordwrap(width=3, wrapstring='|') }}", "aaa|bbb"},
    "wordwrap break_on_hyphens" => {"{{ 'a-b c' | wordwrap(3, true, '\n', false) }}", "{{ 'a-b c' | wordwrap(width=3, break_on_hyphens=false) }}", "a-b\nc"},
    "dictsort case_sensitive"   => {"{{ {'B':2,'a':1} | dictsort(false) | join('|') }}", "{{ {'B':2,'a':1} | dictsort(case_sensitive=false) | join('|') }}", "('a', 1)|('B', 2)"},
    "dictsort by"               => {"{{ {'b':2,'a':1} | dictsort(false, 'value') | join('|') }}", "{{ {'b':2,'a':1} | dictsort(by='value') | join('|') }}", "('a', 1)|('b', 2)"},
    "dictsort reverse"          => {"{{ {'b':2,'a':1} | dictsort(false, 'key', true) | join('|') }}", "{{ {'b':2,'a':1} | dictsort(reverse=true) | join('|') }}", "('b', 2)|('a', 1)"},
    "filesizeformat binary"     => {"{{ 1500 | filesizeformat(true) }}", "{{ 1500 | filesizeformat(binary=true) }}", "1.5 KiB"},
    "center width"              => {"{{ 'ab' | center(6) }}|", "{{ 'ab' | center(width=6) }}|", "  ab  |"},
    "urlize trim_url_limit"     => {"{{ 'https://example.com/verylongpath' | urlize(5) }}", "{{ 'https://example.com/verylongpath' | urlize(trim_url_limit=5) }}", "<a href=\"https://example.com/verylongpath\" rel=\"noopener\">https...</a>"},
    "urlize nofollow"           => {"{{ 'http://x.com' | urlize(none, true) }}", "{{ 'http://x.com' | urlize(nofollow=true) }}", "<a href=\"http://x.com\" rel=\"nofollow noopener\">http://x.com</a>"},
    "urlize target"             => {"{{ 'http://x.com' | urlize(none, false, '_blank') }}", "{{ 'http://x.com' | urlize(target='_blank') }}", "<a href=\"http://x.com\" rel=\"noopener\" target=\"_blank\">http://x.com</a>"},
    "urlize rel"                => {"{{ 'http://x.com' | urlize(none, false, none, 'nofollow') }}", "{{ 'http://x.com' | urlize(rel='nofollow') }}", "<a href=\"http://x.com\" rel=\"nofollow noopener\">http://x.com</a>"},
    "urlize extra_schemes"      => {"{{ 'ftp://x.com' | urlize(none, false, none, none, ['ftp://']) }}", "{{ 'ftp://x.com' | urlize(extra_schemes=['ftp://']) }}", "<a href=\"ftp://x.com\" rel=\"noopener\">ftp://x.com</a>"},
  } of String => Tuple(String, String, String)

  it "binds every converted option identically from its slot and its keyword" do
    EQUIVALENT_BINDINGS.each do |label, (positional, keyword, expected)|
      assert_equal(expected, KrikriJinja.render(positional), "#{label}: positional")
      assert_equal(expected, KrikriJinja.render(keyword), "#{label}: keyword")
    end
  end

  it "treats center's falsy positional as absent (width-80 default)" do
    padded = KrikriJinja.render("{{ 'ab' | center }}|")
    assert_equal(81, padded.size)
    # A falsy width falls through to the 80 default exactly like no width at
    # all - not to 0, and not to leaving the string alone.
    assert_equal(padded, KrikriJinja.render("{{ 'ab' | center(false) }}|"))
    assert_equal(padded, KrikriJinja.render("{{ 'ab' | center(none) }}|"))
    assert_equal(padded, KrikriJinja.render("{{ 'ab' | center(width=false) }}|"))
    assert_equal(padded, KrikriJinja.render("{{ 'ab' | center(width=none) }}|"))
    # Control: an explicit width is applied.
    assert_equal("  ab  |", KrikriJinja.render("{{ 'ab' | center(6) }}|"))
  end

  it "keeps groupby honoring an explicit default=None that map drops" do
    # groupby uses None as a real grouping key: the item missing 'a' groups
    # under None, and comparing None against the int key raises (None honored).
    assert_equal("'<' not supported between instances of 'NoneType' and 'int'",
      error_of("{{ [{'a':1},{'b':2}] | groupby('a', none) | map(attribute='grouper') | join(',') }}").raw_message)
    assert_equal("'<' not supported between instances of 'NoneType' and 'int'",
      error_of("{{ [{'a':1},{'b':2}] | groupby('a', default=none) | map(attribute='grouper') | join(',') }}").raw_message)
    # map drops default=None: a missing attribute renders empty (undefined),
    # while a real default renders verbatim.
    assert_equal("1|", KrikriJinja.render("{{ [{'b':1},{'c':2}] | map(attribute='b', default=none) | list | join('|') }}"))
    assert_equal("1|x", KrikriJinja.render("{{ [{'b':1},{'c':2}] | map(attribute='b', default='x') | list | join('|') }}"))
  end

  it "keeps join's separator falsy-raw asymmetry" do
    # A positional `false` falls through the `||` chain to the "" default...
    assert_equal("ab", KrikriJinja.render("{{ ['a','b'] | join(false) }}"))
    # ...but a keyword `false` is a present value, so it stringifies to "False".
    assert_equal("aFalseb", KrikriJinja.render("{{ ['a','b'] | join(d=false) }}"))
    # A positional or keyword none both fall through to "".
    assert_equal("ab", KrikriJinja.render("{{ ['a','b'] | join(none) }}"))
    assert_equal("ab", KrikriJinja.render("{{ ['a','b'] | join(d=none) }}"))
  end

  it "keeps trim's non-string guard on the positional slot only" do
    assert_equal("strip arg must be None or str",
      error_of("{{ 'a  b  ' | trim(5) }}").raw_message)
    # A keyword non-string is not guarded; it falls back to the default strip set.
    assert_equal("a  b", KrikriJinja.render("{{ 'a  b  ' | trim(chars=[]) }}"))
    # A positional string still strips.
    assert_equal("hi", KrikriJinja.render("{{ 'xhix' | trim('x') }}"))
  end

  it "keeps map's hand-rolled raises reachable (its args are not bound by ArgValidation)" do
    assert_equal("map requires a filter argument",
      error_of("{{ [1] | map() | list }}").raw_message)
    # map binds the inner filter's arguments through ArgValidation, so a
    # missing inner argument surfaces the inner filter's CPython-style error,
    # not a soft body message.
    assert_equal("do_batch() missing 1 required positional argument: 'linecount'",
      error_of("{{ [1, 2] | map('batch') | list }}").raw_message)
  end

  it "derives the option-position table from FILTER_SIGS once (krikri #114)" do
    KrikriJinja::ArgValidation::FILTER_SIGS.each do |name, sig|
      positions = KrikriJinja::FILTER_OPTION_POSITIONS[name]?
      sig.pos_names.each_with_index do |pname, index|
        assert_equal(index, positions.try(&.[pname]?), "#{name}: #{pname} slot")
      end
      extra = positions ? positions.keys - sig.pos_names : [] of String
      assert_empty(extra, "#{name}: positions not in the signature")
    end
    # Keyword-only signatures keep no positional slots in the table.
    assert_empty(KrikriJinja::FILTER_OPTION_POSITIONS["random"]?)
    # The `d`/`e` aliases share their signature's slots.
    assert_equal(KrikriJinja::FILTER_OPTION_POSITIONS["default"]?,
      KrikriJinja::FILTER_OPTION_POSITIONS["d"]?)
  end

  it "keeps random's keyword-only signature (no positional names)" do
    sig = KrikriJinja::ArgValidation::FILTER_SIGS["random"]
    assert_empty(sig.pos_names)
    assert_equal(["seed", "start", "step"], sig.keywords)
    assert_equal("8805", KrikriJinja.render("{{ 65534 | random(seed=1) }}"))
    assert_equal("1 11 10",
      KrikriJinja.render("{{ random(10, seed=42) }} {{ random(10, 20, seed=42) }} {{ random(10, 20, 2, seed=42) }}"))
  end
end
