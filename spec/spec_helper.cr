require "minitest/autorun"
require "../src/krikri_jinja"

# Shared engine factories, render helpers and error_of (krikri #77, consolidated
# further in #95): specs used to copy-paste ad-hoc `Engine.new(nil, ...)`
# constructions, divergent `error_of` variants and the default-engine Mutex
# frame. Keep one contract here; every factory returns a fresh engine per call
# so callers may mutate what they receive.
def strict_engine(autoescape : Bool = false,
                  options : KrikriJinja::LexerOptions = KrikriJinja::LexerOptions.new,
                  chainable : Bool = false) : KrikriJinja::Engine
  KrikriJinja::Engine.new(nil, {} of String => KrikriJinja::AnyV, options, autoescape,
    KrikriJinja::StrictUndefined.new(chainable: chainable))
end

# Autoescape engine with the default (lenient) Undefined; pass `options` for
# whitespace-control overrides.
def autoescape_engine(autoescape : Bool = true,
                      options : KrikriJinja::LexerOptions = KrikriJinja::LexerOptions.new) : KrikriJinja::Engine
  KrikriJinja::Engine.new(nil, {} of String => KrikriJinja::AnyV, options, autoescape)
end

# Lenient engine whose Undefined chains through attribute/item/slice access.
def chainable_engine : KrikriJinja::Engine
  KrikriJinja::Engine.new(undefined: KrikriJinja::Undefined.new(chainable: true))
end

# Fresh engine with `undefined_propagation` on plus the default-tolerant
# "default" filter fixture specs kept pasting; set `undefined_argument_filters`
# on the result when the test also exercises argument tolerance.
def propagating_engine : KrikriJinja::Engine
  engine = KrikriJinja::Engine.new
  engine.undefined_propagation = true
  engine.register_filter("default") do |value, args, _kwargs, _ctx|
    value.raw.is_a?(KrikriJinja::Undefined) ? args[0] : value
  end
  engine.undefined_value_filters = Set{"default"}
  engine
end

DEFAULT_ENGINE_MUTEX = Mutex.new

# Serializes the process-wide default-engine singleton: resets it, yields, and
# resets again even when the block raises, so registrations never leak between
# tests (or into the parallel workers).
def with_default_engine(&)
  DEFAULT_ENGINE_MUTEX.synchronize do
    KrikriJinja.reset_default_engine
    yield
  ensure
    KrikriJinja.reset_default_engine
  end
end

def strict_render(source : String, vars = {} of String => String) : String
  strict_engine.render_string(source, KrikriJinja.context(vars))
end

# `engine` wins over `strict`; without either, a fresh default engine renders.
def error_of(template : String, strict : Bool = false,
             engine : KrikriJinja::Engine? = nil,
             variables = {} of String => KrikriJinja::AnyValue) : KrikriJinja::TemplateError
  render_engine = engine || (strict ? strict_engine : KrikriJinja::Engine.new)
  render_engine.render_string(template, variables)
  raise "expected TemplateError for #{template.inspect}"
rescue err : KrikriJinja::TemplateError
  err
end
