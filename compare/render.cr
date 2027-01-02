require "json"
require "../src/krikri_jinja"

# Renders compare/cases.json with krikri-jinja; prints the same JSON lines
# as compare/render.py - {"name", "output", "error"}, where "error" is
# "ExceptionName: message" or null - so the two can be diffed.
#
# Cases are grouped by their exact (env, templates) configuration and one
# Engine is reused per group (krikri #120); data conversion and render
# contexts stay per case. A case carrying "fresh_engine": true gets its own
# Engine - the opt-out for future stateful cases.

# Recursive serialization with sorted object keys, so two cases whose
# (env, templates) configuration is identical but written in a different key
# order in the file still land in the same group (mirrors the python side's
# json.dumps(..., sort_keys=True)).
def canonical_json(value : JSON::Any) : String
  raw = value.raw
  case raw
  when Hash(String, JSON::Any)
    entries = raw.to_a.sort_by { |k, _| k }
      .map { |k, v| "#{k.to_json}:#{canonical_json(v)}" }
    "{#{entries.join(",")}}"
  when Array(JSON::Any)
    "[#{raw.map { |e| canonical_json(e) }.join(",")}]"
  else
    value.to_json
  end
end

def config_key(case_json : JSON::Any) : String
  empty = JSON::Any.new({} of String => JSON::Any)
  env = case_json["env"]? || empty
  templates = case_json["templates"]? || empty
  "#{canonical_json(env)}\u0000#{canonical_json(templates)}"
end

def build_engine(case_json : JSON::Any) : KrikriJinja::Engine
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

  loader = KrikriJinja::DictLoader.new(templates)
  engine = KrikriJinja::Engine.new(loader, options: opts, autoescape: autoescape,
    undefined: strict_undefined ? KrikriJinja::StrictUndefined.new : KrikriJinja::Undefined.new)
  engine.i18n_trimmed = i18n_trimmed
  if mark_none
    engine.finalize = ->(v : KrikriJinja::AnyValue) { v.raw.nil? ? KrikriJinja::AnyValue.new("~") : v }
  end
  engine
end

cases_path = ARGV[0]? || "compare/cases.json"
cases = Array(JSON::Any).from_json(File.read(cases_path))

engines = {} of String => KrikriJinja::Engine

cases.each do |case_json|
  name = case_json["name"].as_s
  template = case_json["template"].as_s
  data_json = case_json["data"]

  fresh = case_json["fresh_engine"]?.try(&.as_bool?) || false
  key = fresh ? nil : config_key(case_json)

  begin
    if key
      engine = engines[key]? || begin
        built = build_engine(case_json)
        engines[key] = built
        built
      end
    else
      engine = build_engine(case_json)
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
