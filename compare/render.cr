require "json"
require "../src/krikri_jinja"

# Renders compare/cases.json with krikri-jinja; prints JSON lines
# {"name": ..., "output": ..., "error": ...} for compare.py to diff against
# compare/render.py's output (which adds an "error_kind" field on error
# lines, ignored by compare.py).

cases_path = ARGV[0]? || "compare/cases.json"
cases = Array(JSON::Any).from_json(File.read(cases_path))

cases.each do |case_json|
  name = case_json["name"].as_s
  template = case_json["template"].as_s
  data_json = case_json["data"]

  templates = {} of String => String
  if tpl = case_json["templates"]?
    tpl.as_h.each { |k, v| templates[k] = v.as_s }
  end

  opts = KrikriJinja::LexerOptions.new
  autoescape = false
  strict_undefined = false
  i18n_trimmed = false
  mark_none = false
  if env = case_json["env"]?
    opts = KrikriJinja::LexerOptions.new(
      trim_blocks: env["trim_blocks"]?.try(&.as_bool?) || false,
      lstrip_blocks: env["lstrip_blocks"]?.try(&.as_bool?) || false,
      keep_trailing_newline: env["keep_trailing_newline"]?.try(&.as_bool?) || false,
    )
    autoescape = env["autoescape"]?.try(&.as_bool?) || false
    strict_undefined = env["undefined"]?.try(&.as_s?) == "strict"
    i18n_trimmed = env["i18n_trimmed"]?.try(&.as_bool?) || false
    mark_none = env["finalize"]?.try(&.as_s?) == "mark_none"
  end

  begin
    loader = KrikriJinja::DictLoader.new(templates)
    engine = KrikriJinja::Engine.new(loader, options: opts, autoescape: autoescape,
      undefined: strict_undefined ? KrikriJinja::StrictUndefined.new : KrikriJinja::Undefined.new)
    engine.i18n_trimmed = i18n_trimmed
    if mark_none
      engine.finalize = ->(v : KrikriJinja::AnyValue) { v.raw.nil? ? KrikriJinja::AnyValue.new("~") : v }
    end
    vars = {} of String => KrikriJinja::AnyValue
    data_json.as_h.each do |k, v|
      vars[k] = KrikriJinja.from_json_any(v)
    end
    output = engine.render_string(template, vars)
    puts({"name": name, "output": output, "error": nil}.to_json)
  rescue e : KrikriJinja::TemplateError
    puts({"name": name, "output": nil, "error": "TemplateError: #{e.message}"}.to_json)
  rescue e : Exception
    puts({"name": name, "output": nil, "error": "#{e.class}: #{e.message}"}.to_json)
  end
end
