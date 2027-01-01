require "../spec_helper"
require "../../src/krikri_jinja"

# Regression specs for issue #21: %c support in Python %-formatting and
# CPython's wording for conversion type errors. Expected texts were
# verified against CPython 3.13 / Jinja2 3.1.6 and ansible-core 2.21.6.
describe KrikriJinja do
  describe "percent formatting %c" do
    it "formats integers, booleans and single characters" do
      assert_equal("A", KrikriJinja.render("{{ '%c' % 65 }}"))
      assert_equal("A", KrikriJinja.render("{{ '%c' % 'A' }}"))
      assert_equal("é", KrikriJinja.render("{{ '%c' % 'é' }}"))
      assert_equal("\u0001", KrikriJinja.render("{{ '%c' % true }}"))
      assert_equal("\u0000", KrikriJinja.render("{{ '%c' % false }}"))
      assert_equal("\u{10ffff}", KrikriJinja.render("{{ '%c' % 1114111 }}"))
    end

    it "honors width and left alignment, ignoring zero padding" do
      assert_equal("    A", KrikriJinja.render("{{ '%5c' % 65 }}"))
      assert_equal("A    |", KrikriJinja.render("{{ '%-5c|' % 65 }}"))
      assert_equal("    A", KrikriJinja.render("{{ '%05c' % 65 }}"))
      assert_equal("    A", KrikriJinja.render("{{ '%*c' | format(5, 65) }}"))
    end

    it "supports the mapping form" do
      assert_equal("A", KrikriJinja.render("{{ '%(a)c' % {'a': 65} }}"))
      assert_equal("    A", KrikriJinja.render("{{ '%(a)5c' | format(a=65) }}"))
    end

    it "words type and range errors like CPython" do
      {
        "{{ '%c' % 'AB' }}"       => "%c requires int or char",
        "{{ '%c' % '' }}"         => "%c requires int or char",
        "{{ '%c' % 1.5 }}"        => "%c requires int or char",
        "{{ '%c' % none }}"       => "%c requires int or char",
        "{{ '%c' % 1114112 }}"    => "%c arg not in range(0x110000)",
        "{{ '%c' % -1 }}"         => "%c arg not in range(0x110000)",
        "{{ '%c' % (10 ** 30) }}" => "%c arg not in range(0x110000)",
      }.each do |template, message|
        assert_raises_message(KrikriJinja::TemplateError, message) { KrikriJinja.render(template) }
      end
    end
  end

  describe "percent formatting numeric conversions" do
    it "still formats valid values" do
      assert_equal("5 5 5 3 1", KrikriJinja.render("{{ '%u' % 5 }} {{ '%d' % 5 }} {{ '%i' % 5 }} {{ '%d' % 3.7 }} {{ '%d' % true }}"))
      assert_equal("ff FF 10 1", KrikriJinja.render("{{ '%x' % 255 }} {{ '%X' % 255 }} {{ '%o' % 8 }} {{ '%x' % true }}"))
      assert_equal("3.000000 3.000000e+00 3", KrikriJinja.render("{{ '%f' % 3 }} {{ '%e' % 3 }} {{ '%g' % 3 }}"))
      assert_equal("1000000000000000000000000000000 c9f2c9cd04674edea40000000",
        KrikriJinja.render("{{ '%d' % (10 ** 30) }} {{ '%x' % (10 ** 30) }}"))
    end

    it "words %d/%i/%u errors with the conversion and operand type" do
      {
        "{{ '%d' % '3' }}"       => "%d format: a real number is required, not str",
        "{{ '%i' % '3' }}"       => "%i format: a real number is required, not str",
        "{{ '%u' % '3' }}"       => "%u format: a real number is required, not str",
        "{{ '%d' % none }}"      => "%d format: a real number is required, not NoneType",
        "{{ '%d' % [1] }}"       => "%d format: a real number is required, not list",
        "{{ '%u' % ((1, 2),) }}" => "%u format: a real number is required, not tuple",
      }.each do |template, message|
        assert_raises_message(KrikriJinja::TemplateError, message) { KrikriJinja.render(template) }
      end
    end

    it "words %x/%X/%o errors like CPython" do
      {
        "{{ '%x' % '3' }}"  => "%x format: an integer is required, not str",
        "{{ '%x' % 3.7 }}"  => "%x format: an integer is required, not float",
        "{{ '%X' % none }}" => "%X format: an integer is required, not NoneType",
        "{{ '%o' % [1] }}"  => "%o format: an integer is required, not list",
      }.each do |template, message|
        assert_raises_message(KrikriJinja::TemplateError, message) { KrikriJinja.render(template) }
      end
    end

    it "words %f/%e/%g errors like CPython" do
      {
        "{{ '%f' % '3' }}"  => "must be real number, not str",
        "{{ '%e' % none }}" => "must be real number, not NoneType",
        "{{ '%g' % [1] }}"  => "must be real number, not list",
      }.each do |template, message|
        assert_raises_message(KrikriJinja::TemplateError, message) { KrikriJinja.render(template) }
      end
    end
  end

  describe "str.endswith list argument wording" do
    # The engine reports its generic Python type name ('list'); ansible's
    # lazy container name (_AnsibleLazyTemplateList) belongs in the krikri
    # host override (AttributeMissWording / error rewriting), not in
    # KrikriJinja.type_label, which is pinned to plain Python names.
    it "names the list type" do
      assert_raises_message(KrikriJinja::TemplateError, "endswith first arg must be str or a tuple of str, not list") do
        KrikriJinja.render("{{ 'abc'.endswith(['c','x']) }}")
      end
    end
  end
end
