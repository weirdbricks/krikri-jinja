require "../spec_helper"
require "json"

# The corpus size is quoted in README.md and AGENTS.md; this spec fails when
# gen_cases.py grows the corpus so the docs get corrected in the same change.
describe "compare corpus" do
  it "matches the documented case count" do
    cases = JSON.parse(File.read(File.expand_path("../../compare/cases.json", __DIR__))).as_a
    assert_equal(2_975, cases.size)
  end

  it "gives every case a unique name" do
    cases = JSON.parse(File.read(File.expand_path("../../compare/cases.json", __DIR__))).as_a
    names = cases.map(&.["name"].as_s)
    assert_equal(names.size, names.uniq.size)
  end
end
