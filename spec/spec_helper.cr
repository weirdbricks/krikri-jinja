require "minitest/autorun"
require "../src/krikri_jinja"

# Shared strict-engine factory and error_of helper (krikri #77): specs used
# to copy-paste ad-hoc `Engine.new(nil, ...)` constructions and two divergent
# `error_of` helpers (String vs TemplateError). Keep one contract here.
def strict_engine(autoescape : Bool = false,
                  options : KrikriJinja::LexerOptions = KrikriJinja::LexerOptions.new,
                  chainable : Bool = false) : KrikriJinja::Engine
  KrikriJinja::Engine.new(nil, {} of String => KrikriJinja::AnyV, options, autoescape,
    KrikriJinja::StrictUndefined.new(chainable: chainable))
end

def error_of(template : String, strict : Bool = false,
             variables = {} of String => KrikriJinja::AnyValue) : KrikriJinja::TemplateError
  engine = strict ? strict_engine : KrikriJinja::Engine.new
  engine.render_string(template, variables)
  raise "expected TemplateError for #{template.inspect}"
rescue err : KrikriJinja::TemplateError
  err
end
