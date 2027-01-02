require "../spec_helper"

# KrikriJinja.note_miss / #miss_count count undefined-value creations per
# fiber; the strict-undefined probe gate reads them as a before/after delta.
# The counters used to live in a process-global hash that never removed a
# finished fiber's entry, so short-lived render fibers accumulated forever
# (krikri #111). MissSignals now reclaims finished fibers' entries lazily.
# These specs drive their own MissSignals instances over spawn'd fibers (the
# pattern render_state_spec.cr uses - a bare Fiber#resume does not hand
# control back under this runtime), so they exercise the lifecycle without
# touching the shared default-engine singleton the parallel workers mutate.
describe "KrikriJinja::MissSignals" do
  it "reclaims the entries of fibers that finished" do
    signals = KrikriJinja::MissSignals.new
    done = Channel(Nil).new
    # Each fiber notes one miss and finishes before the next one starts, so
    # without reclamation the map would hold one entry per fiber.
    churn = 200
    churn.times do
      spawn do
        signals.note(Fiber.current)
        done.send(nil)
      end
      done.receive
    end
    assert(signals.size <= KrikriJinja::MissSignals::SWEEP_BASE)
  end

  it "keeps each fiber's count isolated" do
    signals = KrikriJinja::MissSignals.new
    a = Channel(Int32).new(1)
    b = Channel(Int32).new(1)
    spawn do
      3.times { signals.note(Fiber.current) }
      a.send(signals.count(Fiber.current))
    end
    spawn do
      5.times { signals.note(Fiber.current) }
      b.send(signals.count(Fiber.current))
    end
    # Each fiber saw only its own increments.
    assert_equal(3, a.receive)
    assert_equal(5, b.receive)
  end

  it "increments one fiber's count monotonically across its lifetime" do
    signals = KrikriJinja::MissSignals.new
    channel = Channel(Array(Int32)).new(1)
    spawn do
      seen = [] of Int32
      4.times do
        signals.note(Fiber.current)
        seen << signals.count(Fiber.current)
      end
      channel.send(seen)
    end
    assert_equal([1, 2, 3, 4], channel.receive)
  end
end

describe "KrikriJinja miss-signal probe" do
  it "signals undefined creations through note_miss and miss_count" do
    before = KrikriJinja.miss_count
    KrikriJinja.render("{{ missing_thing }}")
    after = KrikriJinja.miss_count
    assert(after > before)
  end
end
