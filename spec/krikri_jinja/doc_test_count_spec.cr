require "../spec_helper"

# AGENTS.md and README.md quote the suite size ("N tests" / "N specs"); the
# specs below fail when the real number of `it` blocks under spec/ drifts from
# the documented figure, so a docs correction ships in the same change that
# adds or removes a test (same guard pattern as compare_corpus_spec.cr).
# Computed once at file load so the spec tree is not re-read per example.
private IT_BLOCK_COUNT =
  begin
    it_line = /^\s*it\b/
    Dir.glob(File.join(__DIR__, "..", "**", "*.cr")).sum do |path|
      File.read(path).each_line.count(&.matches?(it_line))
    end
  end

describe "documented test count" do
  it "AGENTS.md quotes the real it-block count" do
    doc = File.read(File.expand_path("../../AGENTS.md", __DIR__))
    quoted = doc.match!(/(\d[\d,]*)\s+tests/)[1].delete(",")
    assert_equal(IT_BLOCK_COUNT.to_s, quoted)
  end

  it "README.md quotes the real it-block count" do
    doc = File.read(File.expand_path("../../README.md", __DIR__))
    quoted = doc.match!(/(\d[\d,]*)\s+specs/)[1].delete(",")
    assert_equal(IT_BLOCK_COUNT.to_s, quoted)
  end
end
