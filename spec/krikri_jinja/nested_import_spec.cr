require "../spec_helper"
require "../../src/krikri_jinja"

# An imported template is a module whose body executes like any other
# template body, so its own top-level imports must bind in the module
# namespace the macros close over. Cases where real Jinja2 3.1.6 was
# probed directly say so; the cyclic case diverges on purpose because
# real Jinja2 recurses until RecursionError there.
describe "nested template imports" do
  describe "an imported template importing in turn" do
    let(loader) do
      KrikriJinja::DictLoader.new({
        "mid.j2"   => "{% import 'leaf.j2' as leaf %}{% macro hello() %}H{{ leaf.word() }}{% endmacro %}",
        "leaf.j2"  => "{% macro word() %}W{% endmacro %}",
        "deep"     => "{% import 'mid.j2' as mid %}{% macro greet() %}G{{ mid.hello() }}{% endmacro %}",
        "froms"    => "{% from 'leaf.j2' import word as w %}{% macro hello() %}H{{ w() }}{% endmacro %}",
        "setter"   => "{% import 'leaf.j2' as leaf %}{% set val = leaf.word() %}{% macro hello() %}H{{ val }}{% endmacro %}",
        "ctxmid"   => "{% set x = 'MID' %}{% import 'xleaf.j2' as leaf with context %}{% macro hello() %}H{{ leaf.word() }}{% endmacro %}",
        "xleaf.j2" => "{% macro word() %}W{{ x }}{% endmacro %}",
        "noctxmid" => "{% set x = 'MID' %}{% import 'xleaf.j2' as leaf %}{% macro hello() %}H{{ leaf.word() }}{% endmacro %}",
        "latemid"  => "{% import 'xleaf.j2' as leaf with context %}{% set x = 'LATE' %}{% macro hello() %}H{{ leaf.word() }}{% endmacro %}",
        "missing"  => "{% import 'nope.j2' as nope %}{% macro hello() %}H{% endmacro %}",
        "cyc_a.j2" => "{% import 'cyc_b.j2' as b %}{% macro hello() %}A{% if b.world is defined %}B{% endif %}{% endmacro %}",
        "cyc_b.j2" => "{% import 'cyc_a.j2' as a %}{% macro world() %}B{% endmacro %}",
        "self.j2"  => "{% import 'self.j2' as me %}{% macro hello() %}S{% endmacro %}",
      } of String => String)
    end
    let(engine) { KrikriJinja::Engine.new(loader) }

    it "binds a nested import-as alias for the imported template's macros" do
      assert_equal("HW", engine.render_string("{% import 'mid.j2' as mid %}{{ mid.hello() }}"))
    end

    it "binds a nested from-import alias for the imported template's macros" do
      assert_equal("HW", engine.render_string("{% import 'froms' as m %}{{ m.hello() }}"))
    end

    it "resolves three levels of nesting" do
      assert_equal("GHW", engine.render_string("{% import 'deep' as d %}{{ d.greet() }}"))
    end

    it "lets a set after the nested import reference the alias, in body order" do
      assert_equal("HW", engine.render_string("{% import 'setter' as m %}{{ m.hello() }}"))
    end

    it "with context inside a module exposes the module's own variables" do
      # Real Jinja2 3.1.6 renders HWMID here.
      assert_equal("HWMID", engine.render_string("{% import 'ctxmid' as m %}{{ m.hello() }}"))
    end

    it "without context inside a module hides the module's variables" do
      # Real Jinja2 3.1.6 renders HW here.
      assert_equal("HW", engine.render_string("{% import 'noctxmid' as m %}{{ m.hello() }}"))
    end

    it "with context inside a module snapshots variables at the import point" do
      # Real Jinja2 3.1.6 renders HW here: the late set is not visible.
      assert_equal("HW", engine.render_string("{% import 'latemid' as m %}{{ m.hello() }}"))
    end

    it "raises a loader error for a missing nested template" do
      error = assert_raises(KrikriJinja::TemplateError) do
        engine.render_string("{% import 'missing' as m %}{{ m.hello() }}")
      end
      assert_equal(KrikriJinja::ErrorKind::Loader, error.kind)
    end

    it "does not hang on a cyclic import" do
      # Real Jinja2 recurses to RecursionError here; the empty namespace
      # bound for the in-progress re-entry (b's view of a) keeps this
      # terminating instead, while a still sees b's completed exports.
      assert_equal("AB", engine.render_string("{% import 'cyc_a.j2' as a %}{{ a.hello() }}"))
    end

    it "does not hang on a self-import" do
      assert_equal("S", engine.render_string("{% import 'self.j2' as s %}{{ s.hello() }}"))
    end

    it "still imports the same template again after a completed import" do
      assert_equal("HW HW", engine.render_string("{% import 'mid.j2' as a %}{% import 'mid.j2' as b %}{{ a.hello() }} {{ b.hello() }}"))
    end

    it "still resolves a direct import in the main template" do
      assert_equal("WW", engine.render_string("{% import 'leaf.j2' as l %}{{ l.word() }}W"))
    end

    it "still resolves a direct from-import in the main template" do
      assert_equal("W", engine.render_string("{% from 'leaf.j2' import word %}{{ word() }}"))
    end
  end
end
