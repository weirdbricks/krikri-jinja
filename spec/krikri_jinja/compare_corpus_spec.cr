require "../spec_helper"
require "json"

# The corpus size is quoted in README.md and AGENTS.md; this spec fails when
# gen_cases.py grows the corpus so the docs get corrected in the same change.
describe "compare corpus" do
  let cases : Array(JSON::Any) = JSON.parse(File.read(File.expand_path("../../compare/cases.json", __DIR__))).as_a

  it "matches the documented case count" do
    assert_equal(2_989, cases.size)
  end

  it "gives every case a unique name" do
    names = cases.map(&.["name"].as_s)
    assert_equal(names.size, names.uniq.size)
  end
end
