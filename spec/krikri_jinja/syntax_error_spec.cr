require "../spec_helper"

# Malformed templates raise ErrorKind::Syntax with the message and line real
# Jinja2 reports (live-captured by running it).
describe "template syntax errors" do
  it "reports each malformed template" do
    {
      "{{ 1 + }}"                                              => {1, "unexpected 'end of print statement'"},
      "{% if true %}x"                                         => {1, "Unexpected end of template. Jinja was looking for the following tags: 'elif' or 'else' or 'endif'. The innermost block that needs to be closed is 'if'."},
      "{{ }}"                                                  => {1, "Expected an expression, got 'end of print statement'"},
      "{{ 1 2 }}"                                              => {1, "expected token 'end of print statement', got 'integer'"},
      "{{ a b }}"                                              => {1, "expected token 'end of print statement', got 'b'"},
      "{{ x"                                                   => {1, "unexpected end of template, expected 'end of print statement'."},
      "{% if x"                                                => {1, "unexpected end of template, expected 'end of statement block'."},
      "{% x"                                                   => {1, "Encountered unknown tag 'x'."},
      "{# abc"                                                 => {1, "Missing end of comment tag"},
      "{{"                                                     => {1, "unexpected 'end of template'"},
      "{%"                                                     => {1, "tag name expected"},
      "a\n{# c\n"                                              => {2, "Missing end of comment tag"},
      "a\n{% raw %}\nabc\n"                                    => {2, "Missing end of raw directive"},
      "{{ 'abc }}"                                             => {1, "unexpected char \"'\" at 3"},
      "{{ (1 }}"                                               => {1, "unexpected '}', expected ')'"},
      "{{ [1 }}"                                               => {1, "unexpected '}', expected ']'"},
      "{{ {1: 2 }}"                                            => {1, "unexpected '}'"},
      "{{ 1) }}"                                               => {1, "unexpected ')'"},
      "{{ (1] }}"                                              => {1, "unexpected ']', expected ')'"},
      "{% for x in y %}a"                                      => {1, "Unexpected end of template. Jinja was looking for the following tags: 'endfor' or 'else'. The innermost block that needs to be closed is 'for'."},
      "{% for x in y %}a{% endif %}"                           => {1, "Encountered unknown tag 'endif'. Jinja was looking for the following tags: 'endfor' or 'else'. The innermost block that needs to be closed is 'for'."},
      "{% if a %}{% for x in y %}{% endif %}"                  => {1, "Encountered unknown tag 'endif'. You probably made a nesting mistake. Jinja is expecting this tag, but currently looking for 'endfor' or 'else'. The innermost block that needs to be closed is 'for'."},
      "{% endif %}"                                            => {1, "Encountered unknown tag 'endif'."},
      "{% if a %}{% else %}{% else %}{% endif %}"              => {1, "Encountered unknown tag 'else'. Jinja was looking for the following tags: 'endif'. The innermost block that needs to be closed is 'if'."},
      "{% set x %}"                                            => {1, "Unexpected end of template. Jinja was looking for the following tags: 'endset'. The innermost block that needs to be closed is 'set'."},
      "{% set 1 = 2 %}"                                        => {1, "can't assign to 'const'"},
      "{% set x 1 %}"                                          => {1, "expected token 'end of statement block', got 'integer'"},
      "{% set x, = 1 %}"                                       => {1, "unexpected '='"},
      "{% for x of y %}{% endfor %}"                           => {1, "expected token 'in', got 'of'"},
      "{% for loop in x %}{% endfor %}"                        => {1, "Can't assign to special loop variable in for-loop target"},
      "{% macro m(a b) %}{% endmacro %}"                       => {1, "expected token ',', got 'b'"},
      "{% macro m(a=1, b) %}{% endmacro %}"                    => {1, "non-default argument follows default argument"},
      "{% call m %}{% endcall %}"                              => {1, "expected call"},
      "{% import 'x' %}"                                       => {1, "expected token 'as', got 'end of statement block'"},
      "{% from 'x' import _a %}"                               => {1, "names starting with an underline can not be imported"},
      "{% include 'x' ignore %}"                               => {1, "expected token 'end of statement block', got 'ignore'"},
      "{% block a-b %}{% endblock %}"                          => {1, "Block names in Jinja have to be valid Python identifiers and may not contain hyphens, use an underscore instead."},
      "{% block a %}{% endblock %}{% block a %}{% endblock %}" => {1, "block 'a' defined twice"},
      "{% block a %}{% endblock b %}"                          => {1, "expected token 'end of statement block', got 'b'"},
      "{% with a=1 b=2 %}{% endwith %}"                        => {1, "expected token ',', got 'b'"},
      "{{ a. }}"                                               => {1, "expected name or number"},
      "{{ a | 1 }}"                                            => {1, "expected token 'name', got 'integer'"},
      "{{ a is }}"                                             => {1, "expected token 'name', got 'end of print statement'"},
      "{{ f(a b) }}"                                           => {1, "expected token ',', got 'b'"},
      "{{ 1 is eq(1, x=2, 3) }}"                               => {1, "invalid syntax for function call expression"},
      "{{ $ }}"                                                => {1, "unexpected char '$' at 3"},
      "ab\n{{ é $ }}"                                          => {2, "unexpected char '$' at 8"},
      "{{ 1__0 }}"                                             => {1, "expected token 'end of print statement', got '__0'"},
      "{{ 0x }}"                                               => {1, "expected token 'end of print statement', got 'x'"},
      "{{ x %}"                                                => {1, "unexpected '}'"},
      "{% foo %}{{ $ }}"                                       => {1, "Encountered unknown tag 'foo'."},
      "{{ 1 +\n}}"                                             => {2, "unexpected 'end of print statement'"},
      "line1\n{% for x in y %}\n\nbody\n"                      => {2, "Unexpected end of template. Jinja was looking for the following tags: 'endfor' or 'else'. The innermost block that needs to be closed is 'for'."},
      "{% if a %}\n\n\n"                                       => {1, "Unexpected end of template. Jinja was looking for the following tags: 'elif' or 'else' or 'endif'. The innermost block that needs to be closed is 'if'."},
      "{% trans %}a"                                           => {1, "unclosed translation block"},
      "{% trans %}a{% if %}{% endtrans %}"                     => {1, "control structures in translatable sections are not allowed; saw `if`"},
      "{{ a|upper['x'] }}"                                     => {1, "expected token 'end of print statement', got '['"},
      "{% if a|upper['x'] %}{% endif %}"                       => {1, "expected token 'end of statement block', got '['"},
      # krikri #86: the raw body's newlines count once - Jinja2 reports line
      # 6 (live-captured) where the raw branch's duplicated tail counted 9.
      "a\n{% raw %}\n\n\n{% endraw %}\n{% if %}" => {6, "Expected an expression, got 'end of statement block'"},
    }.each do |template, expected|
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(template) }
      assert_equal({KrikriJinja::ErrorKind::Syntax, expected}, {err.kind, {err.line, err.raw_message}})
    end
  end

  it "reports the failing tag's line after a raw block under trim_blocks" do
    # krikri #86: trim_blocks eats the newline after {% endraw %} from the
    # output but still counts it - Jinja2 reports line 6 (live-captured),
    # where the old raw tail reported 10.
    opts = KrikriJinja::LexerOptions.new(trim_blocks: true)
    engine = KrikriJinja::Engine.new(nil, {} of String => KrikriJinja::AnyV, opts)
    err = assert_raises(KrikriJinja::TemplateError) do
      engine.render_string("a\n{% raw %}\n\n\n{% endraw %}\n{% if %}",
        KrikriJinja.context({} of String => String))
    end
    assert_equal({KrikriJinja::ErrorKind::Syntax, {6, "Expected an expression, got 'end of statement block'"}},
      {err.kind, {err.line, err.raw_message}})
  end

  it "reports bare expression errors as Jinja2's compile_expression does" do
    {
      "1 +"           => "unexpected 'end of template'",
      "a b"           => "chunk after expression",
      "a)"            => "unexpected ')'",
      "a }}"          => "chunk after expression",
      "a['x'"         => "unexpected end of template, expected ','.",
      "x %}"          => "unexpected '}'",
      "a\n$"          => "unexpected char '$' at 2",
      "a is defined." => "unexpected end of template, expected 'name'.",
    }.each do |source, message|
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.parse_expression(source) }
      assert_equal({KrikriJinja::ErrorKind::Syntax, message}, {err.kind, err.raw_message})
    end
  end

  it "words an unknown filter or test as a compile error, or softly inside an if" do
    {
      "{{ 1|nope }}"                                             => {KrikriJinja::ErrorKind::Syntax, "No filter named 'nope'."},
      "{{ 1 is nope }}"                                          => {KrikriJinja::ErrorKind::Syntax, "No test named 'nope'."},
      "{% set x | nope %}{% endset %}"                           => {KrikriJinja::ErrorKind::Syntax, "No filter named 'nope'."},
      "{% if 1 %}{{ 1|nope }}{% endif %}"                        => {KrikriJinja::ErrorKind::Runtime, "No filter named 'nope' found."},
      "{% if 1 is nope %}{% endif %}"                            => {KrikriJinja::ErrorKind::Runtime, "No test named 'nope' found."},
      "{{ 1|nope if 1 else 2 }}"                                 => {KrikriJinja::ErrorKind::Runtime, "No filter named 'nope' found."},
      "{% if 1 %}{% with %}{{ 1|nope }}{% endwith %}{% endif %}" => {KrikriJinja::ErrorKind::Syntax, "No filter named 'nope'."},
      "{{ [1]|map('nope')|list }}"                               => {KrikriJinja::ErrorKind::Runtime, "No filter named 'nope'."},
      "{{ x | first.to_s }}"                                     => {KrikriJinja::ErrorKind::Syntax, "No filter named 'first.to_s'."},
      "{% filter first.to_s %}x{% endfilter %}"                  => {KrikriJinja::ErrorKind::Syntax, "No filter named 'first.to_s'."},
    }.each do |template, expected|
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render(template) }
      assert_equal(expected, {err.kind, err.raw_message})
    end
  end

  it "accepts the name after endblock and splits a leading zero as Jinja2 does" do
    assert_equal("x", KrikriJinja.render("{% block a %}x{% endblock a %}"))
    assert_equal("0", KrikriJinja.render("{{ 00 }}"))
    assert_equal("1000", KrikriJinja.render("{{ 1_000 }}"))
  end
end
