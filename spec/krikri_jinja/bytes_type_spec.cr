require "../spec_helper"
require "../../src/krikri_jinja"

# The runtime bytes value closes issue #24: `str.encode` and `int.to_bytes`
# produce a Python bytes value, `int.from_bytes` accepts one, and the bytes
# methods needed to convert it back (`decode`, `hex`) work. Expected outputs
# are the live Jinja2 3.1.6 / Python 3.13 results.

private def bytes_error(template : String) : KrikriJinja::TemplateError
  KrikriJinja.render(template)
  raise "expected TemplateError for #{template}"
rescue err : KrikriJinja::TemplateError
  err
end

describe "bytes value type" do
  it "has the bytes type label" do
    engine = KrikriJinja::Engine.new
    value = engine.evaluate_parsed(KrikriJinja.parse_expression("'abc'.encode()"))
    assert(value.raw.is_a?(KrikriJinja::BytesValue))
    assert_equal("bytes", KrikriJinja.type_label(value))

    wrapped = KrikriJinja.wrap_value(Bytes[97_u8, 98_u8])
    assert(wrapped.raw.is_a?(KrikriJinja::BytesValue))
    assert_equal("bytes", KrikriJinja.type_label(wrapped))
    assert_equal("b'ab'", KrikriJinja.stringify(wrapped))
    assert_equal("b'ab'", KrikriJinja.stringify_repr(wrapped))
  end

  it "renders repr like Python, including quotes and escapes" do
    assert_equal("b'abc' b'' b'\\xc3\\xa9'", KrikriJinja.render("{{ 'abc'.encode() }} {{ ''.encode() }} {{ 'é'.encode('utf-8') }}"))
    assert_equal(%q(b"a'b" b'a"b' b'\n\t'), KrikriJinja.render(%q({{ "a'b".encode() }} {{ 'a"b'.encode() }} {{ '\n\t'.encode() }})))
    assert_equal("[b'abc'] {'a': b'abc'} b'abc'x b'abc' b'abc'",
      KrikriJinja.render("{{ ['abc'.encode()] }} {{ {'a': 'abc'.encode()} }} {{ 'abc'.encode() ~ 'x' }} {{ 'abc'.encode() | string }} {{ 'abc'.encode() | pprint }}"))
  end

  it "compares and hashes bytes by value" do
    template = "{{ 'abc'.encode() == 'abc'.encode() }} {{ 'abc'.encode() == 'abd'.encode() }} " \
               "{{ 'abc'.encode() == 'abc' }} {{ 'abc'.encode() == [97, 98, 99] }} " \
               "{{ 'abc'.encode() < 'abd'.encode() }} {{ 'abc'.encode() <= 'abc'.encode() }}"
    assert_equal("True False False False True True", KrikriJinja.render(template))
    assert_equal("{b'a': 1} 1", KrikriJinja.render("{% set b = 'a'.encode() %}{{ {b: 1} }} {{ {b: 1}[b] }}"))
    assert_equal("'<' not supported between instances of 'bytes' and 'str'",
      bytes_error("{{ 'abc'.encode() < 'abc' }}").raw_message)
  end

  it "behaves as a Python sequence" do
    template = "{{ 'abc'.encode() | length }} {{ 'abc'.encode() | list }} {{ 'abc'.encode()[0] }} " \
               "{{ 'abc'.encode()[1:] }} {{ 'abc'.encode()[::-1] }} {{ 'abc'.encode() | first }} " \
               "{{ 'abc'.encode() | last }} {{ 'abc'.encode() | join('-') }}"
    assert_equal("3 [97, 98, 99] 97 b'bc' b'cba' 97 99 97-98-99", KrikriJinja.render(template))
    assert_equal("97,98,99, b'abcdef' b'abcabc'", KrikriJinja.render(
      "{% for x in 'abc'.encode() %}{{ x }},{% endfor %} {{ 'abc'.encode() + 'def'.encode() }} {{ 'abc'.encode() * 2 }}"))
    assert_equal("True True True False True True False False True y", KrikriJinja.render(
      "{{ 97 in 'abc'.encode() }} {{ 98 in 'abc'.encode() }} {{ 'bc'.encode() in 'abc'.encode() }} " \
      "{{ 100 in 'abc'.encode() }} {{ 'abc'.encode() is sequence }} {{ 'abc'.encode() is iterable }} " \
      "{{ 'abc'.encode() is string }} {{ 'abc'.encode() is number }} {{ not ''.encode() }} {{ 'y' if 'abc'.encode() }}"))
    assert_equal("False False", KrikriJinja.render(
      "{{ 'xyz'.encode()[5] is defined }} {{ 'xy'.encode()[-5] is defined }}"))
  end

  it "encodes str with utf-8/ascii/latin-1 and error handlers" do
    assert_equal("b'abc' b'abc' b'\\xe9' b'\\xe9'",
      KrikriJinja.render("{{ 'abc'.encode(encoding='utf-8', errors='strict') }} {{ 'abc'.encode('UTF-8') }} {{ 'é'.encode('latin-1') }} {{ 'é'.encode('iso-8859-1') }}"))
    assert_equal("b'' b'?'", KrikriJinja.render(
      "{{ 'é'.encode('ascii','ignore') }} {{ 'é'.encode('ascii','replace') }}"))
    err = bytes_error("{{ 'é'.encode('ascii') }}")
    assert_equal("'ascii' codec can't encode character '\\xe9' in position 0: ordinal not in range(128)", err.raw_message)
    assert_equal("unknown encoding: bogus", bytes_error("{{ 'abc'.encode('bogus') }}").raw_message)
    assert_equal("unknown error handler name 'bogus'", bytes_error("{{ 'é'.encode('ascii','bogus') }}").raw_message)
    assert_equal("encode() argument 'encoding' must be str, not int", bytes_error("{{ 'abc'.encode(1) }}").raw_message)
    assert_equal("encode() argument 'errors' must be str, not None", bytes_error("{{ 'abc'.encode('utf-8', none) }}").raw_message)
    assert_equal("encode() takes at most 2 arguments (3 given)", bytes_error("{{ 'abc'.encode('utf-8','strict','x') }}").raw_message)
    assert_equal("encode() got an unexpected keyword argument 'enc'", bytes_error("{{ 'abc'.encode(enc='utf-8') }}").raw_message)
  end

  it "decodes bytes back to str" do
    assert_equal("abc é é", KrikriJinja.render(
      "{{ 'abc'.encode().decode() }} {{ 'é'.encode('utf-8').decode() }} {{ 'é'.encode('latin-1').decode('latin-1') }}"))
    assert_equal("|��|�", KrikriJinja.render(
      "{{ 'é'.encode('utf-8').decode('ascii','ignore') }}|{{ 'é'.encode('utf-8').decode('ascii','replace') }}|{{ 'é'.encode('latin-1').decode('utf-8','replace') }}"))
    assert_equal("'ascii' codec can't decode byte 0xc3 in position 0: ordinal not in range(128)",
      bytes_error("{{ 'é'.encode('utf-8').decode('ascii') }}").raw_message)
    assert_equal("'utf-8' codec can't decode byte 0xe9 in position 0: unexpected end of data",
      bytes_error("{{ 'é'.encode('latin-1').decode('utf-8') }}").raw_message)
    assert_equal("decode() argument 'encoding' must be str, not int", bytes_error("{{ 'abc'.encode().decode(1) }}").raw_message)
    assert_equal("decode() got an unexpected keyword argument 'foo'", bytes_error("{{ 'abc'.encode().decode(foo=1) }}").raw_message)
  end

  it "hexes bytes with optional separator grouping" do
    assert_equal("616263 61-62-63 61 62 63 61 6263 6162 63", KrikriJinja.render(
      "{{ 'abc'.encode().hex() }} {{ 'abc'.encode().hex('-') }} {{ 'abc'.encode().hex(' ', 1) }} " \
      "{{ 'abc'.encode().hex(' ', 2) }} {{ 'abc'.encode().hex(' ', -2) }}"))
    assert_equal("sep must be length 1.", bytes_error("{{ 'abc'.encode().hex('aa') }}").raw_message)
    assert_equal("object of type 'int' has no len()", bytes_error("{{ 'abc'.encode().hex(1) }}").raw_message)
  end

  it "converts ints to bytes with defaults, byte order and signedness" do
    assert_equal("b'\\x00\\xff' b'\\xff' b'\\x00\\xff' b'\\x00\\x01'", KrikriJinja.render(
      "{{ (255).to_bytes(2, 'big') }} {{ (255).to_bytes() }} {{ (255).to_bytes(2) }} {{ (256).to_bytes(2, 'little') }}"))
    assert_equal("b'\\x02\\x00' b'\\xff' b'\\xfe' b'\\x7f'", KrikriJinja.render(
      "{{ (2).to_bytes(length=2, byteorder='little') }} {{ (-1).to_bytes(1, signed=true) }} " \
      "{{ (-2).to_bytes(1, signed=true) }} {{ (127).to_bytes(1, signed=true) }}"))
    assert_equal("b'\\x00\\x80\\x00\\x00\\x00\\x00\\x00\\x00\\x00'",
      KrikriJinja.render("{{ (9223372036854775808).to_bytes(9) }}"))
    assert_equal("int too big to convert", bytes_error("{{ (256).to_bytes(1) }}").raw_message)
    assert_equal("int too big to convert", bytes_error("{{ (128).to_bytes(1, signed=true) }}").raw_message)
    assert_equal("can't convert negative int to unsigned", bytes_error("{{ (-1).to_bytes(1) }}").raw_message)
    assert_equal("length argument must be non-negative", bytes_error("{{ (0).to_bytes(-1) }}").raw_message)
    assert_equal("byteorder must be either 'little' or 'big'", bytes_error("{{ (0).to_bytes(1, 'mid') }}").raw_message)
    assert_equal("to_bytes() argument 'byteorder' must be str, not int", bytes_error("{{ (0).to_bytes(1, 2) }}").raw_message)
    assert_equal("to_bytes() takes at most 2 positional arguments (3 given)", bytes_error("{{ (0).to_bytes(1, 'big', true) }}").raw_message)
    assert_equal("to_bytes() got an unexpected keyword argument 'foo'", bytes_error("{{ (0).to_bytes(foo=1) }}").raw_message)
  end

  it "parses ints from bytes input" do
    assert_equal("24930 25185 -15447 0", KrikriJinja.render(
      "{{ (0).from_bytes('ab'.encode()) }} {{ (0).from_bytes('ab'.encode(), 'little') }} " \
      "{{ (0).from_bytes('é'.encode('utf-8'), signed=true) }} {{ (0).from_bytes(''.encode()) }}"))
    assert_equal("25185 258", KrikriJinja.render(
      "{{ (0).from_bytes(bytes='ab'.encode(), byteorder='little') }} {{ (0).from_bytes([1, 2]) }}"))
    assert_equal("cannot convert 'str' object to bytes", bytes_error("{{ (0).from_bytes('abc') }}").raw_message)
    assert_equal("bytes must be in range(0, 256)", bytes_error("{{ (0).from_bytes([256]) }}").raw_message)
    assert_equal("from_bytes() takes at most 2 positional arguments (3 given)",
      bytes_error("{{ (0).from_bytes('ab'.encode(), 'little', false) }}").raw_message)
  end

  it "is not JSON serializable and keeps native/scalar render typing" do
    assert_equal("Object of type bytes is not JSON serializable",
      bytes_error("{{ 'abc'.encode() | tojson }}").raw_message)
    engine = KrikriJinja::Engine.new
    value = engine.evaluate_parsed(KrikriJinja.parse_expression("'abc'.encode()"))
    err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.to_json_any(value) }
    assert_equal("Object of type bytes is not JSON serializable", err.raw_message)

    native = engine.render_value("{{ 'abc'.encode() }}")
    assert(native.raw.is_a?(KrikriJinja::BytesValue))
    assert_equal("b'abc'", engine.render_string("{{ 'abc'.encode() }}"))
    assert_equal("xb'abc'", engine.render_string("x{{ 'abc'.encode() }}"))
  end
end
