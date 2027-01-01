require "../spec_helper"

private MARK_NONE = ->(v : KrikriJinja::AnyValue) { v.raw.nil? ? KrikriJinja::AnyValue.new("~") : v }

private def finalizing_engine(templates = {} of String => String)
  engine = KrikriJinja::Engine.new(KrikriJinja::DictLoader.new(templates))
  engine.finalize = MARK_NONE
  engine
end

private def render_vars(engine, source, **vars)
  engine.render_string(source, KrikriJinja.context(vars.to_h.transform_keys(&.to_s)))
end

private class NamedPair < KrikriJinja::TupleValue
end

describe "engine settings in macro and call bodies" do
  let engine : KrikriJinja::Engine = finalizing_engine

  it "applies finalize to macro bodies, defaults and call bodies" do
    template = "[{{ none }}]{% macro m(a=none) %}<{{ a }}>{% endmacro %}{{ m() }}" \
               "{% macro c() %}{{ caller() }}{% endmacro %}{% call c() %}({{ none }}){% endcall %}"
    assert_equal("[~]<~>(~)", engine.render_string(template))
  end

  it "uses the engine's filters in a default value and a body" do
    engine.register_filter("mark") { |v, _a, _k, _c| KrikriJinja::AnyValue.new("!#{KrikriJinja.stringify(v)}") }
    assert_equal("!a!b", engine.render_string("{% macro m(x='a'|mark) %}{{ x }}{{ 'b'|mark }}{% endmacro %}{{ m() }}"))
  end

  it "keeps the engine for a macro called by a host filter or function" do
    engine.register_filter("apply") do |v, args, _k, c|
      args[0].raw.as(KrikriJinja::Callable).call([v], {} of String => KrikriJinja::AnyValue, c)
    end
    assert_equal("~1", engine.render_string("{% macro m(x) %}{{ none }}{{ x }}{% endmacro %}{{ 1|apply(m) }}"))
  end

  it "keeps the engine for a macro given to list.sort(key=)" do
    template = "{% macro k(x) %}{{ none }}{{ x }}{% endmacro %}{% set l = [2, 1] %}{% do l.sort(key=k) %}{{ l }}"
    assert_equal("[1, 2]", engine.render_string(template))
  end

  it "parses an include inside a macro with the engine's lexer options" do
    options = KrikriJinja::LexerOptions.new(trim_blocks: true)
    loader = KrikriJinja::DictLoader.new({"i" => "{% if true %}\nx\n{% endif %}\n"})
    engine = KrikriJinja::Engine.new(loader, options: options)
    assert_equal("x\n", engine.render_string("{% macro m() %}{% include 'i' %}{% endmacro %}{{ m() }}"))
  end

  it "applies the i18n trimmed policy in a macro" do
    engine = KrikriJinja::Engine.new
    engine.i18n_trimmed = true
    assert_equal("a b", engine.render_string("{% macro m() %}{% trans %}\n a\n b\n{% endtrans %}{% endmacro %}{{ m() }}"))
  end

  it "keeps each engine's finalize when threads share the parse cache" do
    other = engine.with_undefined(KrikriJinja::Undefined.new)
    other.finalize = nil
    template = "{% macro m() %}{{ none }}{% endmacro %}{% for i in range(20) %}{{ m() }}{% endfor %}"
    done = Channel(Bool).new
    8.times do |i|
      spawn do
        target, expected = i.even? ? {engine, "~" * 20} : {other, "None" * 20}
        done.send(20.times.all? { target.render_string(template) == expected })
      end
    end
    8.times { assert(done.receive) }
  end
end

describe "tuple field names" do
  it "resolves a host tuple's fields by attribute and subscript" do
    pair = KrikriJinja::TupleValue.new([KrikriJinja::AnyValue.new("a"), KrikriJinja::AnyValue.new(2_i64)], ["name", "size"])
    rendered = KrikriJinja::Engine.new.render_string("{{ p.name }} {{ p['size'] }} {{ p.0 }} {{ p }} {{ p.other is defined }}",
      {"p" => KrikriJinja::AnyValue.new(pair)})
    assert_equal("a 2 a ('a', 2) False", rendered)
  end

  it "keeps a host subclass working" do
    pair = NamedPair.new([KrikriJinja::AnyValue.new(1_i64)])
    rendered = KrikriJinja::Engine.new.render_string("{{ p }} {{ p[0] }} {{ p.name is defined }}", {"p" => KrikriJinja::AnyValue.new(pair)})
    assert_equal("(1,) 1 False", rendered)
  end

  it "makes groupby results tuples that stay arrays in JSON" do
    value = KrikriJinja::Engine.new.evaluate_expression("[{'k': 'a'}] | groupby('k')")
    group = value.raw.as(Array)[0].raw.as(KrikriJinja::TupleValue)
    assert_equal(["grouper", "list"], group.field_names)
    assert_equal(%([["a",[{"k":"a"}]]]), KrikriJinja.to_json_any(value).to_json)
  end

  it "no longer treats a two item list as a group" do
    assert_equal("False False", KrikriJinja.render("{{ [1, 2].grouper is defined }} {{ [1, 2].list is defined }}"))
  end
end

describe "Engine#render_result" do
  let engines : Hash(String, KrikriJinja::Engine) = {} of String => KrikriJinja::Engine

  def output_report(source, templates = {} of String => String)
    key = templates.map { |k, v| "#{k}=#{v}" }.sort!.join("&")
    engine = engines[key] ||= finalizing_engine(templates)
    result = engine.render_result(source)
    {result.text, result.output_nodes, result.none_outputs, result.result_nodes}
  end

  it "tells nothing, an empty string and None apart" do
    assert_equal({"", 0, 0, 0}, output_report("{% if false %}x{% endif %}"))
    assert_equal({"", 1, 0, 1}, output_report("{% if true %}{{ '' }}{% endif %}"))
    assert_equal({"~", 1, 1, 1}, output_report("{% if true %}{{ none }}{% endif %}"))
    assert_equal({"", 1, 0, 1}, output_report("{{ missing }}"))
    assert_equal({"ab", 0, 0, 0}, output_report("a{% do 1 %}b"))
  end

  it "counts loops and blocks per evaluation" do
    assert_equal({"~~", 2, 2, 2}, output_report("{% for i in [1, 2] %}{{ none }}{% endfor %}"))
    assert_equal({"", 0, 0, 0}, output_report("{% for i in [] %}{{ none }}{% endfor %}"))
    assert_equal({"~", 1, 1, 1}, output_report("{% block b %}{{ none }}{% endblock %}"))
    assert_equal({"~", 1, 1, 1}, output_report("{% with %}{{ none }}{% endwith %}"))
  end

  it "counts includes and parent templates" do
    templates = {"i" => "{{ none }}", "base" => "{% block b %}{{ none }}{% endblock %}"}
    assert_equal({"~", 1, 1, 1}, output_report("{% include 'i' %}", templates))
    assert_equal({"~", 1, 1, 1}, output_report("{% include 'i' without context %}", templates))
    assert_equal({"~", 1, 1, 1}, output_report("{% extends 'base' %}", templates))
  end

  it "counts captured nodes as evaluated but not as result output" do
    assert_equal({"", 1, 1, 0}, output_report("{% set x %}{{ none }}{% endset %}"))
    assert_equal({"~", 2, 1, 1}, output_report("{% macro m() %}{{ none }}{% endmacro %}{{ m() }}"))
    assert_equal({"", 0, 0, 0}, output_report("{% macro m() %}{{ none }}{% endmacro %}"))
    assert_equal({"", 1, 1, 0}, output_report("{% macro m() %}{{ none }}{% endmacro %}{% set y = m() %}"))
    assert_equal({"~", 2, 1, 1},
      output_report("{% from 'lib' import m %}{{ m() }}", {"lib" => "{% macro m() %}{{ none }}{% endmacro %}"}))
    assert_equal({"~", 2, 1, 1},
      output_report("{% macro m() %}{% include 'i' %}{% endmacro %}{{ m() }}", {"i" => "{{ none }}"}))
  end

  it "counts call, filter and trans statements as result output" do
    assert_equal({"~", 2, 1, 1},
      output_report("{% macro c() %}{{ caller() }}{% endmacro %}{% call c() %}{{ none }}{% endcall %}"))
    assert_equal({"", 0, 0, 1}, output_report("{% macro c(caller=none) %}{% endmacro %}{% call c() %}{% endcall %}"))
    assert_equal({"", 0, 0, 1}, output_report("{% filter upper %}{% endfilter %}"))
    assert_equal({"~", 1, 1, 1}, output_report("{% filter upper %}{{ none }}{% endfilter %}"))
    assert_equal({"a", 1, 0, 1}, output_report("{% trans x='a' %}{{ x }}{% endtrans %}"))
  end

  it "gives the native value with the counts" do
    result = KrikriJinja::Engine.new.render_result("{% set x = [1] %}{{ x }}")
    assert_equal("[1]", result.text)
    assert_equal(1, result.value.raw.as(Array).size)
    assert_equal(1_i64, result.output_nodes)
  end

  it "starts every render from zero" do
    engine = KrikriJinja::Engine.new
    node = engine.parsed_template("{{ 1 }}")
    2.times { assert_equal(1_i64, engine.render_parsed_result(node).output_nodes) }
  end
end
