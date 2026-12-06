import Foundation
import LogoLightCore

/// Lets pending main-actor tasks run.
@MainActor
private func settle() async {
    for _ in 0..<500 { await Task.yield() }
}

/// Yields until `condition` holds (the fake clock's sleeps return at once, so a blink plays out in a
/// few hundred turns), or gives up.
@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<200_000 {
        if condition() { return true }
        await Task.yield()
    }
    return condition()
}

/// Lets the fake's time run until nothing is animating, or `seconds` of it have passed (a blinking
/// never stops by itself).
@MainActor
private func run(_ f: Fixture, for seconds: Double = 5) async {
    let start = f.clock.now
    while f.controller.animator?.isAnimating == true, f.clock.now - start < seconds { await Task.yield() }
}

/// The lit spans in a trace (above half), as (start, length) in seconds.
private func flashes(_ trace: [(time: Double, level: Double)]) -> [(start: Double, length: Double)] {
    var result: [(Double, Double)] = []
    var start: Double?
    for sample in trace {
        if sample.level > 0.5, start == nil { start = sample.time }
        if sample.level <= 0.5, let s = start {
            result.append((s, sample.time - s))
            start = nil
        }
    }
    return result
}

/// The flashes in groups, one for each pass of a signal's cycle: a new group where the dark before a
/// flash is long (0.7 s or more; between two flashes of a group it's about 0.2 s).
private func groups(_ flashes: [(start: Double, length: Double)]) -> [[(start: Double, length: Double)]] {
    var groups: [[(start: Double, length: Double)]] = []
    for flash in flashes {
        if let last = groups.last?.last, flash.start - last.start - last.length < 0.7 {
            groups[groups.count - 1].append(flash)
        } else {
            groups.append([flash])
        }
    }
    return groups
}

/// How far apart the flashes in a group start, in seconds.
private func spacing(_ group: [(start: Double, length: Double)]) -> [Double] {
    zip(group, group.dropFirst()).map { $1.start - $0.start }
}

@MainActor
func agentSignalTests(_ t: TestHarness) async {
    print("\nAI agents' signals")

    t.test("a message says its signal, agent and session, there and back") {
        for signal in AgentSignal.allCases {
            let message = AgentSignal.Message(signal, from: .init(agent: "pi", session: "0192ab"))
            t.expectEqual(AgentSignal.Message(data: message.data), message)
            t.expectEqual(AgentSignal(named: signal.name), signal)
        }
        let done = AgentSignal.Message(.done, from: .init(agent: "pi", session: "0192ab"))
        t.expectEqual(String(data: done.data, encoding: .utf8), #"{"agent":"pi","session":"0192ab","signal":"done"}"#)
        t.expectEqual(done.source, .init(agent: "pi", session: "0192ab"))
        t.expect(AgentSignal.Message(data: Data()) == nil, "nothing")
        t.expect(AgentSignal.Message(data: Data("waiting".utf8)) == nil, "not a message")
        t.expect(AgentSignal.Message(data: Data(#"{"signal":"finished"}"#.utf8)) == nil, "no such signal")
        t.expect(AgentSignal.Message(data: Data(#"{"signal":"done","agent":42}"#.utf8)) == nil, "a number for a name")
        t.expect(AgentSignal(named: "Done") == nil, "names are exact")
        t.expectEqual(AgentSignal.allCases.map(\.name).joined(separator: "|"), "working|waiting|done|gone")
    }

    t.test("a message that names no agent or no session counts as one that names neither") {
        let unnamed = AgentSignal.Source()
        t.expectEqual(unnamed.agent, "agent")
        t.expectEqual(unnamed.session, "")
        t.expectEqual(AgentSignal.Message(.done).source, unnamed)
        t.expectEqual(AgentSignal.Message(.done, from: .init(agent: "", session: "")).source, unnamed)
        // Two messages that name an agent but no session are from one session, apart from other agents'.
        let first = AgentSignal.Message(.working, from: .init(agent: "zcode", session: ""))
        let second = AgentSignal.Message(.waiting, from: .init(agent: "zcode"))
        t.expectEqual(first.source, second.source)
        t.expect(first.source != unnamed, "not the agent that names none")
        let empty = AgentSignal.Message(data: Data(#"{"signal":"done","agent":"","session":""}"#.utf8))
        t.expectEqual(empty?.source, unnamed)
    }

    t.test("a message says what it is, for a log") {
        t.expectEqual(AgentSignal.Message(.waiting, from: .init(agent: "pi", session: "0192ab")).description,
                      "waiting from pi, session 0192ab")
        t.expectEqual(AgentSignal.Message(.done, from: .init(agent: "zcode")).description, "done from zcode")
        t.expectEqual(AgentSignal.Message(.gone).description, "gone")
    }

    t.test("--signal hands the message to the app, and exits with 0") {
        var sent: [AgentSignal.Message] = []
        var to: [String] = []
        let send: (AgentSignal.Message, String) -> Void = { sent.append($0); to.append($1) }
        let pi = AgentSignal.Source(agent: "pi", session: "0192ab")
        var statuses: [Int32?] = []
        for arguments in [["LogoLight", "--signal", "done"],
                          ["--signal", "waiting", "--agent", "pi", "--session", "0192ab"],
                          ["--signal", "working", "--session", "0192ab", "--agent", "pi"],
                          ["--signal", "gone", "--agent", "pi"],
                          ["--signal", "done", "--agent", "", "--session", ""]] {
            statuses.append(AgentSignal.exitStatus(for: arguments, bundleID: "app.test", send: send))
        }
        t.expectEqual(statuses, [0, 0, 0, 0, 0])
        t.expectEqual(sent, [AgentSignal.Message(.done), AgentSignal.Message(.waiting, from: pi), AgentSignal.Message(.working, from: pi),
                             AgentSignal.Message(.gone, from: .init(agent: "pi")), AgentSignal.Message(.done)])
        t.expectEqual(to, Array(repeating: "app.test", count: 5))
    }

    t.test("--signal with a wrong name, a missing value or anything else, says how it's used, exits with 64 and sends nothing") {
        var printed: [String] = []
        for arguments in [["--signal"], ["--signal", "finished"], ["--signal", "--lid-guard"], ["--signal", "--agent", "pi"],
                          ["--signal", "done", "--agent"], ["--signal", "done", "--session"], ["--signal", "done", "extra"],
                          ["--signal", "done", "--agent", "pi", "extra"]] {
            t.expectEqual(AgentSignal.exitStatus(for: arguments, bundleID: "app.test", send: { _, _ in
                t.expect(false, "nothing should be sent for \(arguments)")
            }, usage: { printed.append($0) }), 64)
        }
        t.expectEqual(printed.count, 8)
        t.expect(printed.allSatisfy { $0.hasPrefix("usage: LogoLight --signal working|waiting|done|gone") && $0.contains("[--session id]") })
    }

    t.test("any other launch isn't a signal") {
        for arguments in [[], ["LogoLight"], ["LogoLight", "--lid-guard", "4242"]] {
            t.expect(AgentSignal.exitStatus(for: arguments, bundleID: "app.test", send: { _, _ in
                t.expect(false, "nothing should be sent for \(arguments)")
            }, usage: { _ in t.expect(false, "nothing should be printed for \(arguments)") }) == nil)
        }
    }

    t.test("nothing blinks for working, and it keeps the Mac awake longest") {
        t.expectEqual(AgentSignal.working.cycle, [])
        t.expectEqual(AgentSignal.working.blinkLimit, 0)
        t.expectEqual(AgentSignal.gone.cycle, [])
        t.expectEqual(AgentSignal.gone.blinkLimit, 0)
        t.expect(AgentSignal.waiting.blinkLimit > AgentSignal.done.blinkLimit, "waiting outlasts done")
        t.expect(AgentSignal.done.blinkLimit > 0)
        t.expectEqual(AgentSignal.waiting.cycle.count, 4)
        t.expectEqual(AgentSignal.done.cycle.count, 6)
        for signal in [AgentSignal.waiting, .done] {
            t.expect(zip(signal.cycle, signal.cycle.dropFirst()).allSatisfy { $0.lit != $1.lit }, "alternates")
            t.expectEqual(signal.cycle.first?.lit, true)
            t.expectEqual(signal.cycle.last?.lit, false)
            t.expect(signal.cycle.allSatisfy { $0.fade == AgentSignal.edge && $0.hold > 0 })
        }
    }

    // MARK: - The blinking

    await t.test("done blinks three flashes at full brightness, over and over, in place of the brightness") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        await run(f)
        f.daemon.trace = []
        f.controller.signal(.done)
        t.expectEqual(f.controller.agentSignal, .done)
        t.expect(f.controller.animator?.isPlaying == true, "the blinking should be playing")
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 9 }, "should blink over and over")
        let lit = flashes(f.daemon.trace ?? [])
        // The last group may be cut short by the count; the ones before it are whole.
        let whole = groups(lit).dropLast()
        t.expect(!whole.isEmpty)
        t.expect(whole.allSatisfy { $0.count == 3 }, "three flashes in a group: \(groups(lit).map(\.count))")
        for group in whole {
            t.expect(spacing(group).allSatisfy { abs($0 - 0.35) < 0.05 }, "flashes 0.35 s apart: \(spacing(group))")
        }
        for flash in lit {
            t.expect(abs(flash.length - (AgentSignal.edge + 0.1)) < 0.03, "a flash of \(flash.length) s")
        }
        // A rise that isn't held at the gate needs no gap kept above dark: they go fully dark.
        let trace = f.daemon.trace ?? []
        for group in whole {
            for (first, second) in zip(group, group.dropFirst()) {
                let between = levels(trace, from: first.start + first.length, to: second.start)
                t.expect(between.allSatisfy { $0 >= 0 } && between.min() == 0, "fully dark between flashes: \(between.min() ?? -1)")
            }
        }
        t.expect(f.daemon.peak > 0.99, "flashes at full brightness, not the slider's level")
        f.controller.restoreNormalLighting()
    }

    await t.test("waiting blinks two flashes, until the agent carries on and the chosen effect is back") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .pulse)
        await run(f, for: 3)
        f.daemon.trace = []
        f.controller.signal(.waiting)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 6 }, "should blink over and over")
        let whole = groups(flashes(f.daemon.trace ?? [])).dropLast()
        t.expect(!whole.isEmpty)
        t.expect(whole.allSatisfy { $0.count == 2 }, "two flashes in a group: \(groups(flashes(f.daemon.trace ?? [])).map(\.count))")
        for group in whole {
            t.expect(spacing(group).allSatisfy { abs($0 - 0.3) < 0.05 }, "flashes 0.3 s apart: \(spacing(group))")
        }

        f.controller.signal(.working)
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(f.controller.animator?.isPlaying == true, "Pulse should play again")
        // Its next rise, from dark, peaks at the brightness, not where the flashing was.
        let level = LogoAnimator.level(forBrightness: 0.5)
        t.expect(await waitUntil { f.daemon.level <= 0.01 }, "Pulse should go dark first")
        f.daemon.peak = 0
        t.expect(await waitUntil { f.daemon.peak >= level - 0.03 }, "Pulse should rise again")
        t.expect(f.daemon.peak <= level + 0.03, "peaked at \(f.daemon.peak), not \(level)")
        f.controller.restoreNormalLighting()
    }

    await t.test("a new signal takes the blinking over") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        await run(f)
        f.daemon.trace = []
        f.controller.signal(.done)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 3 })
        f.daemon.trace = []
        f.controller.signal(.waiting)
        t.expectEqual(f.controller.agentSignal, .waiting)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 4 })
        t.expect(groups(flashes(f.daemon.trace ?? [])).dropLast().allSatisfy { $0.count == 2 })
        f.controller.restoreNormalLighting()
    }

    await t.test("the blinking ends by itself after its limit, and the effect comes back") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 1, effect: .heartbeat)
        f.controller.signal(.waiting)
        await settle()
        t.expectEqual(f.timer.requested, [AgentSignal.waiting.blinkLimit])
        f.timer.fire()
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(f.controller.animator?.isPlaying == true, "Heartbeat should come back")
        f.daemon.trace = []
        // Two beats and a rest take about 1.5 s: five seconds hold three whole groups, wherever in
        // its cycle the heartbeat starts.
        await run(f, for: 5)
        // Heartbeat's two quick beats, then its rest: the groups at either end may be cut.
        let beats = groups(flashes(f.daemon.trace ?? [])).dropFirst().dropLast()
        t.expect(!beats.isEmpty, "should be flashing")
        t.expect(beats.allSatisfy { $0.count == 2 }, "two beats in a group: \(groups(flashes(f.daemon.trace ?? [])).map(\.count))")
        f.controller.restoreNormalLighting()
    }

    // MARK: - Keeping the Mac awake

    await t.test("keeps the Mac awake from a signal until the blinking is over and a moment after") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        var changes = 0
        f.controller.onAgentsKeepAwakeChanged = { changes += 1 }
        t.expect(!f.controller.keepsAwakeForAgents, "nothing is owed at launch")

        f.controller.signal(.done)
        await settle()
        t.expect(f.controller.keepsAwakeForAgents)
        t.expectEqual(changes, 1)
        t.expectEqual(f.timer.requested, [AgentSignal.done.blinkLimit])
        // The blinking is over: still awake for the grace period.
        f.timer.fire()
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(f.controller.keepsAwakeForAgents)
        t.expectEqual(changes, 1)
        t.expectEqual(f.timer.requested, [AgentSignal.done.blinkLimit, LogoController.agentGrace])
        f.timer.fire()
        await settle()
        t.expect(!f.controller.keepsAwakeForAgents)
        t.expectEqual(changes, 2)
    }

    await t.test("a working agent keeps the Mac awake for an hour, from its last signal") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.signal(.working)
        await settle()
        t.expect(f.controller.keepsAwakeForAgents)
        t.expect(f.controller.agentSignal == nil, "nothing blinks for working")
        t.expectEqual(f.timer.requested, [LogoController.agentWorkingHold])

        f.controller.signal(.working)
        await settle()
        t.expectEqual(f.timer.requested, [LogoController.agentWorkingHold, LogoController.agentWorkingHold])
        // The first wait is still there too, from the signal before: ended, it must change nothing.
        t.expectEqual(f.timer.pending, 2)
        f.timer.fire()
        await settle()
        t.expect(!f.controller.keepsAwakeForAgents)
    }

    await t.test("quitting while a signal is shown lets the Mac sleep") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.signal(.waiting)
        await settle()
        t.expect(f.controller.keepsAwakeForAgents)
        f.controller.restoreNormalLighting()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(!f.controller.keepsAwakeForAgents)
        f.timer.fire() // a wait that was under way, ending late
        await settle()
        t.expect(!f.controller.keepsAwakeForAgents)
    }

    // MARK: - Several agents and sessions

    await t.test("another session working doesn't end the blinking: a session ends only its own") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        await run(f)
        let zcode = AgentSignal.Source(agent: "zcode", session: "sess_1")
        let pi = AgentSignal.Source(agent: "pi", session: "0192ab")

        f.controller.signal(.waiting, from: zcode)
        t.expectEqual(f.controller.agentSignal, .waiting)
        f.controller.signal(.working, from: pi)
        await settle()
        t.expect(f.controller.agentSignal == .waiting, "pi getting to work shouldn't end ZCode's blinking")

        // Waiting for you comes before finished: pi's done doesn't take the logo over.
        f.controller.signal(.done, from: pi)
        await settle()
        t.expectEqual(f.controller.agentSignal, .waiting)
        t.expectEqual(f.timer.requested, [AgentSignal.waiting.blinkLimit, LogoController.agentWorkingHold, AgentSignal.done.blinkLimit])

        // ZCode carries on: pi's done is what's left to show.
        f.controller.signal(.working, from: zcode)
        await settle()
        t.expectEqual(f.controller.agentSignal, .done)

        f.controller.signal(.working, from: pi)
        await settle()
        t.expect(f.controller.agentSignal == nil, "nothing waits or has just finished")
        t.expect(f.controller.keepsAwakeForAgents, "both are working")
        f.timer.fire()
        await settle()
        t.expect(!f.controller.keepsAwakeForAgents)
        f.controller.restoreNormalLighting()
    }

    await t.test("two sessions waiting: one carrying on leaves the other's blinking") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .pulse)
        f.controller.signal(.waiting, from: .init(agent: "zcode", session: "a"))
        f.controller.signal(.waiting, from: .init(agent: "zcode", session: "b"))
        await settle()
        t.expectEqual(f.controller.agentSignal, .waiting)
        f.controller.signal(.working, from: .init(agent: "zcode", session: "a"))
        await settle()
        t.expect(f.controller.agentSignal == .waiting, "session b still waits")
        f.controller.signal(.working, from: .init(agent: "zcode", session: "b"))
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(f.controller.animator?.isPlaying == true, "Pulse should be back")
        f.controller.restoreNormalLighting()
    }

    await t.test("signals that name no session all count as one session") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .pulse)
        f.controller.signal(.waiting, from: .init(agent: "zcode"))
        t.expectEqual(f.controller.agentSignal, .waiting)
        f.controller.signal(.working, from: .init(agent: "zcode", session: ""))
        await settle()
        t.expect(f.controller.agentSignal == nil, "as before sessions were told apart")
        f.controller.signal(.waiting)
        t.expectEqual(f.controller.agentSignal, .waiting)
        f.controller.signal(.working, from: AgentSignal.Source())
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        f.controller.restoreNormalLighting()
    }

    await t.test("gone forgets a session at once: its blinking ends, and the Mac needn't stay awake for it") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .pulse)
        let pi = AgentSignal.Source(agent: "pi", session: "0192ab")
        f.controller.signal(.working, from: pi)
        await settle()
        t.expect(f.controller.keepsAwakeForAgents)

        f.controller.signal(.gone, from: pi)
        await settle()
        t.expect(!f.controller.keepsAwakeForAgents, "pi is gone: nothing is owed for it")
        f.timer.fire() // the hour's wait, ended late: it must change nothing
        await settle()
        t.expect(!f.controller.keepsAwakeForAgents)

        f.controller.signal(.waiting, from: pi)
        t.expectEqual(f.controller.agentSignal, .waiting)
        f.controller.signal(.gone, from: pi)
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(f.controller.animator?.isPlaying == true, "Pulse should be back")
        t.expect(!f.controller.keepsAwakeForAgents)
        f.controller.restoreNormalLighting()
    }

    await t.test("gone leaves a session that said done to finish blinking") {
        // As pi does when it runs once: it says done, and exits right after.
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        await run(f)
        let pi = AgentSignal.Source(agent: "pi", session: "0192ab")
        f.controller.signal(.done, from: pi)
        f.controller.signal(.gone, from: pi)
        await settle()
        t.expectEqual(f.controller.agentSignal, .done)
        t.expect(f.controller.keepsAwakeForAgents, "still, for the blinking and the grace after it")
        t.expectEqual(f.timer.requested, [AgentSignal.done.blinkLimit])
        f.timer.fire()
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(f.controller.keepsAwakeForAgents, "the grace")
        t.expectEqual(f.timer.requested, [AgentSignal.done.blinkLimit, LogoController.agentGrace])
        f.timer.fire()
        await settle()
        t.expect(!f.controller.keepsAwakeForAgents)
        f.controller.restoreNormalLighting()
    }

    await t.test("the Mac is kept awake while any session has something owed") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.signal(.working, from: .init(agent: "pi", session: "a"))
        f.controller.signal(.done, from: .init(agent: "pi", session: "b"))
        await settle()
        // The hour is up for a, and b's blinking is over: b's grace is still owed.
        f.timer.fire()
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(f.controller.keepsAwakeForAgents, "b's grace")
        f.timer.fire()
        await settle()
        t.expect(!f.controller.keepsAwakeForAgents)
    }

    await t.test("a blinking that a sleep ended isn't brought back by another session's signal") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        await run(f)
        let a = AgentSignal.Source(agent: "pi", session: "a"), b = AgentSignal.Source(agent: "pi", session: "b")
        f.controller.signal(.waiting, from: a)
        t.expectEqual(f.controller.agentSignal, .waiting)
        f.mac.displayAwake = false
        f.controller.displayDidSleep()
        t.expectEqual(f.controller.agentSignal, nil)
        f.mac.displayAwake = true
        f.controller.displayDidWake()
        f.controller.signal(.working, from: b)
        await settle()
        t.expect(f.controller.agentSignal == nil, "a's waiting was over with the sleep")
        f.daemon.trace = []
        await run(f, for: 3)
        t.expect(flashes(f.daemon.trace ?? []).isEmpty, "nothing should blink")
        f.controller.restoreNormalLighting()
    }

    await t.test("with the lid closed, gone ends the blinking as working does: dark again") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        await run(f)
        f.closeLid()
        await f.handleLidClosing()
        f.daemon.elapse(1)
        let pi = AgentSignal.Source(agent: "pi")
        f.controller.signal(.waiting, from: pi)
        t.expectEqual(f.controller.agentSignal, .waiting)
        f.controller.signal(.gone, from: pi)
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expectEqual(f.daemon.log.last, "ClamshellUpdate=1")
        f.daemon.elapse(1)
        t.expect(f.daemon.level == 0, "dark again, as the closed lid has it")
        t.expect(!f.controller.keepsAwakeForAgents)
    }

    // MARK: - What else has the logo

    t.test("nothing shows while the logo is lent to Codeman, or without direct control") {
        let lent = Fixture(direct: true, timeDriven: true)
        lent.controller.lend()
        lent.daemon.log.removeAll()
        lent.controller.signal(.done)
        t.expectEqual(lent.controller.agentSignal, nil)
        lent.daemon.elapse(2)
        t.expectEqual(lent.daemon.log, [])

        let fallback = Fixture(direct: false)
        fallback.controller.signal(.done)
        t.expectEqual(fallback.controller.agentSignal, nil)
        t.expect(fallback.controller.keepsAwakeForAgents, "that's still noted: the app decides")
    }

    await t.test("a display sleep ends the blinking, and a wake brings the effect back, not the blinking") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .breathe)
        f.daemon.trace = []
        f.controller.signal(.waiting)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 2 })
        f.mac.displayAwake = false
        f.controller.displayDidSleep()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(f.controller.animator?.isPlaying == false)

        f.mac.displayAwake = true
        f.controller.displayDidWake()
        t.expect(f.controller.animator?.isPlaying == true, "Breathe should play again")
        f.daemon.trace = []
        await run(f, for: 3)
        // Breathe peaks below half at brightness 0.5: a flash would be a leftover blink.
        t.expect(flashes(f.daemon.trace ?? []).isEmpty)
        f.controller.restoreNormalLighting()
    }

    await t.test("lending the logo while it blinks leaves it to Codeman") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        await run(f)
        f.daemon.trace = []
        f.controller.signal(.done)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 3 })
        f.controller.lend()
        t.expectEqual(f.controller.agentSignal, nil)
        f.daemon.log.removeAll()
        f.daemon.elapse(3)
        await settle()
        t.expectEqual(f.daemon.log, [])
    }

    await t.test("switching the logo off while it blinks switches it, and nothing blinks after") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        await run(f)
        f.daemon.trace = []
        f.controller.signal(.waiting)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 2 })
        let status = try await f.controller.set(.off)
        t.expectEqual(status.setting, .off)
        t.expectEqual(f.controller.agentSignal, nil)
        f.daemon.log.removeAll()
        f.daemon.elapse(2)
        await settle()
        t.expectEqual(f.daemon.log, [])
    }

    await t.test("a Morse loop interrupted by a signal comes back after it; a message sent once is dropped") {
        let loop = Fixture(direct: true, timeDriven: true)
        loop.controller.playMorse("SOS", loops: true)
        loop.daemon.trace = []
        loop.controller.signal(.waiting)
        t.expectEqual(loop.controller.agentSignal, .waiting)
        t.expect(loop.controller.morse?.loops == true, "the loop is kept for afterwards")
        t.expect(await waitUntil { flashes(loop.daemon.trace ?? []).count >= 2 })
        loop.controller.signal(.working)
        t.expectEqual(loop.controller.agentSignal, nil)
        t.expect(loop.controller.animator?.isPlaying == true, "the loop should carry on")
        loop.controller.restoreNormalLighting()

        let once = Fixture(direct: true, timeDriven: true)
        var ended = 0
        once.controller.onMorseEnded = { ended += 1 }
        once.controller.playMorse("SOS", loops: false)
        once.controller.signal(.waiting)
        t.expectEqual(once.controller.agentSignal, .waiting)
        t.expectEqual(once.controller.morse, nil)
        t.expectEqual(ended, 1)
        once.controller.restoreNormalLighting()
    }

    await t.test("choosing an effect or sending Morse ends the blinking at once") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .pulse)
        f.daemon.trace = []
        f.controller.signal(.waiting)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 2 })
        f.controller.setEffect(.breathe)
        t.expectEqual(f.controller.agentSignal, nil)
        t.expectEqual(f.controller.effect, .breathe)
        t.expect(f.controller.animator?.isPlaying == true, "Breathe should play")

        f.controller.signal(.waiting)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 4 })
        t.expect(f.controller.playMorse("E", loops: false))
        t.expectEqual(f.controller.agentSignal, nil)
        t.expectEqual(f.controller.morse, MorseMessage(text: "E", loops: false))
        f.controller.restoreNormalLighting()
    }

    // MARK: - With the lid closed

    await t.test("with the lid closed and Lit with Lid Closed off, a signal lights the logo, and it goes dark after") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        await run(f)
        f.closeLid()
        await f.handleLidClosing()
        f.daemon.elapse(1)
        t.expectEqual(f.daemon.level, 0)
        f.daemon.log.removeAll()
        f.daemon.trace = []

        f.controller.signal(.done)
        // The logo is told the lid is open, then the keyboard and the displays alone that it's closed.
        t.expectEqual(Array(f.daemon.log.prefix(3)),
                      ["ClamshellUpdate=0", "keyboard ClamshellUpdate=1", "displays ClamshellUpdate=1"])
        t.expectEqual(f.controller.agentSignal, .done)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 6 }, "should blink behind the closed lid")
        t.expect(groups(flashes(f.daemon.trace ?? [])).dropLast().allSatisfy { $0.count == 3 })
        t.expect(f.daemon.peak > 0.99)
        t.expect(!f.daemon.isKeyboardLit, "the keyboard should stay dark")

        f.controller.signal(.working)
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expectEqual(f.daemon.log.last, "ClamshellUpdate=1")
        f.daemon.elapse(1)
        t.expect(f.daemon.level == 0, "dark again, as the closed lid has it")
        t.expect(!f.daemon.isKeyboardLit)
        t.expect(f.controller.animator?.isAnimating == false, "nothing should play behind the closed lid")
    }

    await t.test("the same when the blinking ends by itself") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .pulse)
        f.closeLid()
        await f.handleLidClosing()
        f.daemon.trace = []
        f.controller.signal(.waiting)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 2 })
        f.timer.fire()
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expectEqual(f.daemon.log.last, "ClamshellUpdate=1")
        f.daemon.elapse(1)
        t.expectEqual(f.daemon.level, 0)
        t.expect(!f.controller.animator!.isPlaying, "Pulse shouldn't play behind the closed lid")
    }

    await t.test("with the lid closed and Lit with Lid Closed on, the signal blinks in place of the effect, which comes back") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .pulse, lightsWithLidClosed: true)
        f.closeLid()
        await f.handleLidClosing()
        f.daemon.log.removeAll()
        f.daemon.trace = []

        f.controller.signal(.waiting)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 4 })
        t.expect(groups(flashes(f.daemon.trace ?? [])).dropLast().allSatisfy { $0.count == 2 })
        // The logo is lit there already: no lid state is written.
        t.expect(!f.daemon.log.contains { $0.contains("ClamshellUpdate") }, "wrote \(f.daemon.log)")
        t.expect(!f.daemon.isKeyboardLit, "the keyboard should stay dark")

        f.controller.signal(.working)
        await settle()
        t.expect(f.controller.animator?.isPlaying == true, "Pulse should play again")
        t.expect(!f.daemon.log.contains { $0.contains("ClamshellUpdate") }, "wrote \(f.daemon.log)")
        f.controller.restoreNormalLighting()
    }

    await t.test("lights the logo with the lid closed and no display, while the Mac is kept awake") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        // No external display: the Mac is awake with the lid closed only because it's kept awake.
        f.mac.displayAwake = false
        f.mac.externalDisplayAwake = false
        f.mac.externalDisplayConnected = false
        f.daemon.moveLid(closed: true)
        await f.handleLidClosing()
        t.expectEqual(f.daemon.level, 0)
        f.daemon.displaySlept()
        f.daemon.trace = []

        f.controller.signal(.done)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 3 }, "should blink behind the closed lid")
        t.expect(f.daemon.peak > 0.99)
        t.expect(!f.daemon.isKeyboardLit)
        f.controller.signal(.working)
        await settle()
        f.daemon.elapse(1)
        t.expectEqual(f.daemon.level, 0)
    }

    // MARK: - With the logo switched off

    await t.test("with the logo switched off, a signal switches it on for its blinking, and off after") {
        let f = Fixture(backlightMode: 0, direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .breathe)
        f.daemon.log.removeAll()
        f.daemon.trace = []
        t.expectEqual(f.controller.status().setting, .off)

        f.controller.signal(.done)
        t.expectEqual(f.controller.agentSignal, .done)
        t.expect(f.daemon.log == ["fade=0.04", "blank"], "dark to start with: nothing shows while it's off: \(f.daemon.log)")
        t.expect(f.signalLight.isSwitchedOnForSignal, "noted, in case the app dies before putting it back")
        t.expect(f.controller.status().setting == .off, "the switch is still the user's")
        t.expect(f.controller.keepsAwakeForAgents)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 9 }, "should blink: \(f.daemon.log.suffix(10))")
        // Only once dark: switched on at its fade level, the logo would light at once.
        t.expectEqual(Array(f.daemon.log.prefix(5)), ["fade=0.04", "blank", "mode=2", "fade=0.04", "unblank"])
        let lit = groups(flashes(f.daemon.trace ?? [])).dropLast()
        t.expect(!lit.isEmpty)
        t.expect(lit.allSatisfy { $0.count == 3 },
                  "three flashes in a group: \(groups(flashes(f.daemon.trace ?? [])).map(\.count))")
        t.expect(f.daemon.peak > 0.99, "at full brightness")
        t.expect(await waitUntil { f.controller.liveGlow > 0.9 }, "the live view shows the blinking")

        f.controller.signal(.working)
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(f.daemon.mode == 0, "off again")
        t.expect(!f.signalLight.isSwitchedOnForSignal)
        t.expect(f.controller.animator?.isPlaying == false, "nothing plays with the logo off")
        f.daemon.elapse(1)
        t.expectEqual(f.daemon.light, 0)
        t.expectEqual(f.controller.status().setting, .off)
    }

    await t.test("the same when the blinking ends by itself; switched on by the user meanwhile, the logo stays on") {
        let f = Fixture(backlightMode: 0, direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        f.controller.signal(.waiting)
        await settle()
        t.expectEqual(f.timer.requested, [AgentSignal.waiting.blinkLimit])
        t.expect(f.signalLight.isSwitchedOnForSignal)
        t.expect(await waitUntil { f.daemon.mode == 2 }, "switched on for the blinking")
        f.timer.fire()
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expectEqual(f.daemon.mode, 0)
        t.expect(!f.signalLight.isSwitchedOnForSignal)

        // The user switches the logo on while it blinks for a signal: it stays on.
        f.controller.signal(.done)
        t.expect(await waitUntil { f.daemon.mode == 2 }, "switched on again")
        let status = try await f.controller.set(.on)
        t.expectEqual(status.setting, .on)
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(f.daemon.mode == 2, "on, as the user chose")
        t.expect(!f.signalLight.isSwitchedOnForSignal)
        t.expectEqual(f.controller.status().setting, .on)
        f.controller.restoreNormalLighting()
    }

    t.test("a run that died while a signal had the logo switched on puts it out at its start") {
        let f = Fixture(direct: true, timeDriven: true)
        f.signalLight.isSwitchedOnForSignal = true
        f.controller.start(brightness: 0.5, effect: .none)
        t.expectEqual(f.daemon.mode, 0)
        t.expect(!f.signalLight.isSwitchedOnForSignal)
        t.expectEqual(f.controller.status().setting, .off)
    }

    await t.test("with the logo switched off and the lid closed, the signal lights it for its blinking, then all is as it was") {
        let f = Fixture(backlightMode: 0, direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        f.closeLid()
        await f.handleLidClosing()
        f.daemon.log.removeAll()
        f.daemon.trace = []

        f.controller.signal(.done)
        t.expectEqual(f.controller.agentSignal, .done)
        t.expect(f.daemon.log == ["ClamshellUpdate=0", "keyboard ClamshellUpdate=1", "displays ClamshellUpdate=1",
                                  "fade=0.04", "blank"], "wrote \(f.daemon.log)")
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 6 }, "should blink: \(f.daemon.log.suffix(10))")
        let lit = groups(flashes(f.daemon.trace ?? [])).dropLast()
        t.expect(!lit.isEmpty)
        t.expect(lit.allSatisfy { $0.count == 3 })
        t.expect(!f.daemon.isKeyboardLit)

        f.controller.signal(.working)
        await settle()
        t.expectEqual(f.daemon.log.last, "ClamshellUpdate=1")
        t.expect(f.daemon.log.contains("mode=0"), "off again: \(f.daemon.log)")
        f.daemon.elapse(1)
        t.expectEqual(f.daemon.light, 0)
        t.expectEqual(f.controller.status().setting, .off)
    }

    await t.test("while the logo is still going dark, a signal that ends the blinking lights nothing") {
        let f = Fixture(backlightMode: 0, direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        f.daemon.log.removeAll()
        let pi = AgentSignal.Source(agent: "pi", session: "0192ab")
        f.controller.signal(.done, from: pi)
        t.expectEqual(f.daemon.log, ["fade=0.04", "blank"])
        f.controller.signal(.working, from: pi)
        f.daemon.elapse(1) // by now the dark would have come
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(f.daemon.mode == 0, "never switched on")
        t.expect(!f.signalLight.isSwitchedOnForSignal)
        t.expectEqual(f.daemon.light, 0)
        f.daemon.trace = []
        f.daemon.elapse(1)
        t.expect(flashes(f.daemon.trace ?? []).isEmpty)
    }

    await t.test("while the logo is still going dark, a signal that comes is what blinks") {
        let f = Fixture(backlightMode: 0, direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        f.daemon.trace = []
        f.controller.signal(.done)
        f.controller.signal(.waiting)
        t.expectEqual(f.controller.agentSignal, .waiting)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 4 }, "should blink: \(f.daemon.log.suffix(10))")
        let lit = groups(flashes(f.daemon.trace ?? [])).dropLast()
        t.expect(!lit.isEmpty)
        t.expect(lit.allSatisfy { $0.count == 2 }, "waiting's two flashes: \(groups(flashes(f.daemon.trace ?? [])).map(\.count))")
        f.controller.signal(.working)
        await settle()
        t.expectEqual(f.daemon.mode, 0)
    }

    await t.test("if the logo won't switch on, nothing blinks and nothing is left") {
        let f = Fixture(backlightMode: 0, direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        f.closeLid()
        await f.handleLidClosing()
        f.daemon.appliesChanges = false
        f.daemon.log.removeAll()
        f.daemon.trace = []

        f.controller.signal(.done)
        t.expect(await waitUntil { f.controller.agentSignal == nil }, "given up: not kept for later")
        t.expect(!f.signalLight.isSwitchedOnForSignal)
        t.expectEqual(f.daemon.log.last, "ClamshellUpdate=1")
        t.expect(!f.daemon.isKeyboardLit)
        f.daemon.appliesChanges = true
        f.daemon.elapse(2)
        await settle()
        t.expect(flashes(f.daemon.trace ?? []).isEmpty)
        t.expectEqual(f.controller.status().setting, .off)
    }

    await t.test("if the logo won't switch off again, it's switched off by the usual way") {
        let f = Fixture(backlightMode: 0, direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        f.controller.signal(.done)
        t.expect(await waitUntil { f.daemon.mode == 2 }, "switched on for the blinking")
        f.daemon.acceptsChanges = false
        f.controller.signal(.working)
        await settle()
        // corebrightnessd won't take it: the documented command, as when the user switches it off.
        t.expect(f.admin.scripts == [CoreBrightnessSetting.command(for: .off).shellString], "wrote \(f.admin.scripts)")
        t.expect(f.mac.backlightMode == 0)
        t.expect(!f.signalLight.isSwitchedOnForSignal)
    }

    // MARK: - With the display asleep

    await t.test("with the display asleep, a signal has the logo's module told the display woke, blinks, and the logo is dark after") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .breathe)
        await run(f)
        f.mac.displayAwake = false
        f.controller.displayDidSleep()
        f.daemon.displaySlept()
        f.daemon.log.removeAll()
        f.daemon.trace = []
        let keyboardLitBefore = f.daemon.keyboardLitTime
        t.expectEqual(f.daemon.light, 0)

        f.controller.signal(.done)
        t.expectEqual(f.controller.agentSignal, .done)
        t.expectEqual(Array(f.daemon.log.prefix(3)), ["fade=0.04", "blank", "power=2"])
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 9 }, "should blink: \(f.daemon.log.suffix(10))")
        t.expect(f.daemon.mode == 2, "the switch isn't touched")
        let lit = groups(flashes(f.daemon.trace ?? [])).dropLast()
        t.expect(!lit.isEmpty)
        t.expect(lit.allSatisfy { $0.count == 3 })
        t.expect(f.daemon.peak > 0.99)
        // Each flash is told to the keyboard too (it goes to every module), and taken back at once.
        t.expect(f.daemon.keyboardLitTime - keyboardLitBefore < 0.02,
                 "the keyboard should stay dark: lit for \(f.daemon.keyboardLitTime - keyboardLitBefore) s")

        f.controller.signal(.working)
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        f.daemon.elapse(1)
        t.expect(f.daemon.light == 0, "dark again, as the sleeping display has it")
        t.expect(f.controller.animator?.isPlaying == false, "nothing plays while the display sleeps")
        t.expect(f.daemon.keyboardLitTime - keyboardLitBefore < 0.02)
        t.expect(!f.daemon.log.contains("power=4"), "nothing tells the module the display slept again")

        f.mac.displayAwake = true
        f.controller.displayDidWake()
        t.expect(f.controller.animator?.isPlaying == true, "Breathe should play again")
        f.daemon.trace = []
        await run(f, for: 3)
        // Breathe peaks below half at brightness 0.5: a flash would be a leftover blink.
        t.expect(flashes(f.daemon.trace ?? []).isEmpty)
        f.controller.restoreNormalLighting()
    }

    // MARK: - With the display asleep, and the lid open

    // The levels in a trace between two times.
    func levels(_ trace: [(time: Double, level: Double)], from start: Double, to end: Double) -> [Double] {
        trace.filter { $0.time >= start && $0.time <= end }.map(\.level)
    }

    /// A blinking of `done` about to start with the display awake and no frame shown for a rise from
    /// dark, as over a lock screen: each rise waits for `delay`.
    @MainActor
    func lockedScreen(gate delay: Double) async -> Fixture {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        await run(f)
        f.daemon.riseDelay = delay
        f.daemon.trace = []
        return f
    }

    /// Waits until the logo rests just above dark between two flashes of a group (LightEmitter.parkLevel).
    @MainActor
    func untilParked(_ f: Fixture) async -> Bool {
        await waitUntil { f.controller.agentSignal != nil && f.daemon.isHolding && f.daemon.level > 0 && f.daemon.level <= 0.06 }
    }

    /// A blinking of `done` about to start, with the built-in display asleep and the lid open, where
    /// corebrightnessd holds every rise from exactly dark at its display-ready gate for `delay`.
    /// (With the lid closed it doesn't hold: "with the lid closed and the external display asleep"
    /// below.)
    func displayAsleepLidOpen(gate delay: Double, frames: Double? = nil) async -> Fixture {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        await run(f)
        f.mac.displayAwake = false
        f.controller.displayDidSleep()
        f.daemon.displaySlept()
        f.daemon.riseDelay = delay
        if let frames { f.daemon.frameIntervals = { frames } }
        f.daemon.log.removeAll()
        f.daemon.trace = []
        return f
    }

    await t.test("with the built-in display asleep and the lid open, where every rise from exactly dark waits at the gate, a group's flashes keep their pace") {
        let f = await displayAsleepLidOpen(gate: 0.5)
        let keyboardBefore = f.daemon.keyboardLitTime
        f.controller.signal(.done)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 7 }, "should blink: \(f.daemon.log.suffix(12))")
        let lit = groups(flashes(f.daemon.trace ?? []))
        let whole = lit.dropLast()
        t.expect(!whole.isEmpty, "groups: \(lit.map(\.count))")
        t.expect(whole.allSatisfy { $0.count == 3 }, "three flashes in a group: \(lit.map(\.count))")
        // 0.83 s apart without this: each rise waited at the gate for its whole 0.5 s.
        for group in whole {
            t.expect(spacing(group).allSatisfy { abs($0 - 0.35) < 0.05 }, "flashes 0.35 s apart: \(spacing(group))")
        }
        for flash in whole.flatMap({ $0 }) {
            t.expect(abs(flash.length - (AgentSignal.edge + 0.1)) < 0.04, "a flash of \(flash.length) s")
        }
        // Between two flashes of a group the logo rests just above dark (LightEmitter.parkLevel), which
        // is why the next rise doesn't wait at the gate. The rest before the next group is dark.
        let trace = f.daemon.trace ?? []
        for (group, next) in zip(whole, whole.dropFirst()) {
            for second in group.dropFirst() {
                let between = levels(trace, from: second.start - 0.10, to: second.start - 0.03)
                t.expect(between.count >= 50 && between.allSatisfy { $0 > 0 && $0 <= 0.06 + 0.001 },
                         "just above dark before the next flash: \(between.min() ?? -1)…\(between.max() ?? -1)")
            }
            if let last = group.last, let first = next.first {
                let rest = levels(trace, from: last.start + 0.25, to: first.start - 0.05)
                t.expect(rest.count >= 500 && rest.allSatisfy { $0 == 0 }, "dark through the rest: \(rest.max() ?? -1)")
            }
        }
        t.expect(f.daemon.keyboardLitTime - keyboardBefore < 0.02, "the keyboard stays dark")
        t.expect(f.controller.status().setting == .on, "the switch isn't touched")

        f.controller.signal(.working)
        await settle()
        f.daemon.elapse(1)
        t.expect(f.daemon.light == 0, "dark again, as the sleeping display has it")
        t.expect(f.controller.animator?.isPlaying == false, "nothing plays while the display sleeps")
        t.expect(!f.daemon.log.contains("power=4"), "nothing tells the module the display slept again")
    }

    await t.test("a flash that can't be stopped above dark ends dark, and the next rise waits at the gate as before") {
        // The daemon moves the logo every 60 ms here: from 0.40 to dark between two polls.
        let f = await displayAsleepLidOpen(gate: 0.5, frames: 0.06)
        f.controller.signal(.done)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 7 }, "should blink: \(f.daemon.log.suffix(12))")
        let lit = flashes(f.daemon.trace ?? []).dropLast()
        let trace = f.daemon.trace ?? []
        // Two flashes of a group: 0.85 s apart start to start here (0.35 s when the logo is stopped
        // above dark), as each rise is one from exactly dark.
        let pairs = zip(lit, lit.dropFirst()).filter { $1.start - $0.start < 1.0 }
        t.expect(pairs.count >= 4, "groups of three: \(lit.count) flashes")
        for (first, second) in pairs {
            t.expect(second.start - first.start > 0.8, "held back at the gate again: \(second.start - first.start)")
            // Fully dark before the next flash, not resting above it.
            let between = levels(trace, from: first.start + first.length, to: second.start)
            t.expect(between.min() == 0, "exactly dark before the next flash: \(between.min() ?? -1)")
        }
        f.controller.signal(.working)
        await settle()
        f.daemon.elapse(1)
        t.expect(f.daemon.light == 0, "dark again")
    }

    await t.test("the same with the display awake and showing no frame, as on the lock screen: the first rise held at the gate is what tells") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        await run(f)
        // Lit at the brightness, as with the screen locked a moment after the display woke.
        f.daemon.riseDelay = 0.5
        f.daemon.trace = []
        f.controller.signal(.done)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 7 }, "should blink: \(f.daemon.log.suffix(12))")
        let lit = groups(flashes(f.daemon.trace ?? []))
        let whole = lit.dropLast()
        t.expect(!whole.isEmpty && whole.allSatisfy { $0.count == 3 }, "three flashes in a group: \(lit.map(\.count))")
        for group in whole {
            t.expect(spacing(group).allSatisfy { abs($0 - 0.35) < 0.05 }, "flashes 0.35 s apart: \(spacing(group))")
        }
        let trace = f.daemon.trace ?? []
        for group in whole {
            for second in group.dropFirst() {
                let between = levels(trace, from: second.start - 0.10, to: second.start - 0.03)
                t.expect(between.count >= 50 && between.allSatisfy { $0 > 0 && $0 <= 0.06 + 0.001 },
                         "just above dark before the next flash: \(between.min() ?? -1)…\(between.max() ?? -1)")
            }
        }
        // And the effect is back at the brightness with the display awake, as after any signal.
        f.controller.signal(.working)
        await settle()
        t.expect(f.controller.animator?.isPlaying == false, "no effect was chosen")
        t.expect(abs(f.daemon.light - LogoAnimator.level(forBrightness: 0.5)) < 0.03, "back to the brightness: \(f.daemon.light)")
    }

    await t.test("if corebrightnessd stops moving the logo mid-blink, the blink goes on and ends dark") {
        let f = await displayAsleepLidOpen(gate: 0.5)
        f.controller.signal(.done)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 2 }, "should blink: \(f.daemon.log.suffix(12))")
        // Whatever is written now is accepted, but nothing moves.
        f.daemon.appliesChanges = false
        let unblanks = f.daemon.log.filter { $0 == "unblank" }.count
        t.expect(await waitUntil { f.daemon.log.filter { $0 == "unblank" }.count >= unblanks + 3 },
                 "the blink shouldn't wait for the logo forever")
        f.daemon.appliesChanges = true
        f.controller.signal(.working)
        await settle()
        f.daemon.elapse(1)
        t.expect(f.daemon.light == 0, "dark again")
    }

    await t.test("one rise held at the gate has the gaps rest above dark from then on, until three group starts in a row come at once") {
        // Frames come and go over this lock screen: the gate holds only while `riseDelay` is set.
        let f = await lockedScreen(gate: 0)
        f.controller.signal(.done)
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 1 }, "should blink: \(f.daemon.log.suffix(12))")
        f.daemon.riseDelay = 0.5
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 2 }, "should blink")
        f.daemon.riseDelay = 0
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 19 }, "should blink on: \(f.daemon.log.suffix(12))")
        let lit = Array(groups(flashes(f.daemon.trace ?? [])).dropLast())
        t.expect(lit.count >= 6 && lit.allSatisfy { $0.count == 3 }, "groups of three: \(lit.map(\.count))")
        let trace = f.daemon.trace ?? []
        // Whether the gap before a group's second flash rested above dark, and whether it was ever fully dark.
        @MainActor func rests(_ group: [(start: Double, length: Double)]) -> Bool {
            levels(trace, from: group[1].start - 0.06, to: group[1].start - 0.02).allSatisfy { $0 > 0 && $0 <= 0.06 }
        }
        @MainActor func goesDark(_ group: [(start: Double, length: Double)]) -> Bool {
            levels(trace, from: group[0].start + group[0].length, to: group[1].start).min() == 0
        }
        // The first gap, before any rise was held, went fully dark; then the second flash waited at the gate...
        t.expect(goesDark(lit[0]), "the first gap was dark")
        t.expect(lit[0][1].start - lit[0][0].start > 0.8, "the second flash waited at the gate: \(lit[0].map(\.start))")
        // ...and from that rise on the gaps rest above dark, for the two groups whose starts came at once...
        for group in lit[1...2] {
            t.expect(rests(group), "resting above dark: \(levels(trace, from: group[1].start - 0.06, to: group[1].start - 0.02).min() ?? -1)")
        }
        // ...until three group starts in a row have risen at once: then they are fully dark again.
        for group in lit[3...] {
            t.expect(goesDark(group) && !rests(group), "fully dark again: \(levels(trace, from: group[1].start - 0.06, to: group[1].start - 0.02).max() ?? -1)")
        }
        f.controller.signal(.working)
        await settle()
    }

    // What ends a blink can come while the logo rests just above dark: it mustn't stay there, as a
    // level held by a fade does through a sleep (docs/corebrightnessd.md, "Holding a level").
    await t.test("the display falling asleep while the logo rests just above dark leaves it dark, the switch as it was") {
        let f = await lockedScreen(gate: 0.5)
        f.controller.signal(.done)
        t.expect(await untilParked(f), "should rest above dark: \(f.daemon.level)")
        f.daemon.log.removeAll()
        f.mac.displayAwake = false
        f.controller.displayDidSleep()
        // Pointed at dark before the module sleeps, so its own fade ends it: no hold is left for the
        // later check (`scheduleSleepDarken()`), which writes nothing then.
        t.expect(Array(f.daemon.log.prefix(3)) == ["fade=0.04", "blank", "fade=0.0"], "wrote \(f.daemon.log)")
        f.daemon.displaySlept()
        await settle()
        f.daemon.elapse(0.5)
        t.expect(f.daemon.light == 0, "dark while the display sleeps: \(f.daemon.light)")
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(f.controller.status().setting == .on, "the switch isn't touched")
        t.expect(!f.daemon.isHolding, "nothing is held")
        t.expect(!f.daemon.log.contains("power=2"), "the later check found nothing to darken: \(f.daemon.log)")
        // And the wake brings the brightness back.
        f.mac.displayAwake = true
        f.controller.displayDidWake()
        f.daemon.displayWoke()
        await run(f)
        t.expect(abs(f.daemon.light - LogoAnimator.level(forBrightness: 0.5)) < 0.03, "back to the brightness: \(f.daemon.light)")
    }

    await t.test("the lid closing while the logo rests just above dark, with Lit with Lid Closed off, leaves it dark") {
        let f = await lockedScreen(gate: 0.5)
        f.controller.signal(.done)
        t.expect(await untilParked(f), "should rest above dark: \(f.daemon.level)")
        f.closeLid()
        await f.handleLidClosing()
        f.daemon.elapse(1.5)
        t.expect(f.daemon.light == 0, "dark behind the closed lid: \(f.daemon.light)")
        t.expectEqual(f.controller.agentSignal, nil)
    }

    await t.test("quitting while the logo rests just above dark leaves it dark, with the automatic fade duration") {
        let f = await displayAsleepLidOpen(gate: 0.5)
        f.controller.signal(.done)
        t.expect(await untilParked(f), "should rest above dark: \(f.daemon.level)")
        f.controller.restoreNormalLighting()
        f.daemon.elapse(0.3)
        t.expect(f.daemon.light == 0, "dark: \(f.daemon.light)")
        t.expect(!f.daemon.isHolding, "the automatic fade duration is back")
        t.expect(f.controller.status().setting == .on, "the switch isn't touched")
    }

    await t.test("with the lid closed and the external display asleep, the signal blinks, then all is as it was") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        f.closeLid()
        await f.handleLidClosing()
        f.daemon.elapse(1)
        // The external display goes to sleep too.
        f.mac.externalDisplayAwake = false
        f.mac.externalDisplayConnected = true
        f.controller.displayDidSleep()
        f.daemon.displaySlept()
        f.daemon.log.removeAll()
        f.daemon.trace = []

        f.controller.signal(.done)
        t.expectEqual(f.controller.agentSignal, .done)
        t.expect(f.daemon.log.contains("power=2"), "the module told the display woke: \(f.daemon.log)")
        t.expect(f.daemon.log.contains("ClamshellUpdate=0"), "told the lid is open: \(f.daemon.log)")
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 6 }, "should blink: \(f.daemon.log.suffix(10))")
        let lit = groups(flashes(f.daemon.trace ?? [])).dropLast()
        t.expect(!lit.isEmpty)
        t.expect(lit.allSatisfy { $0.count == 3 })
        // No gate holds a rise here, so the gaps between a group's flashes go fully dark.
        let trace = f.daemon.trace ?? []
        for group in lit {
            for (first, second) in zip(group, group.dropFirst()) {
                let between = levels(trace, from: first.start + 0.2, to: second.start - 0.05)
                t.expect(!between.isEmpty && between.allSatisfy { $0 == 0 }, "dark between flashes: \(between.max() ?? -1)")
            }
        }
        t.expect(!f.daemon.isKeyboardLit)

        f.controller.signal(.working)
        await settle()
        t.expectEqual(f.daemon.log.last, "ClamshellUpdate=1")
        f.daemon.elapse(1)
        t.expectEqual(f.daemon.light, 0)
        t.expect(!f.controller.animator!.isPlaying, "nothing plays while every display sleeps")
    }

    await t.test("with the logo switched off and the display asleep, a signal lights the logo for its blinking only, and a wake finds it off") {
        let f = Fixture(backlightMode: 0, direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        f.mac.displayAwake = false
        f.controller.displayDidSleep()
        f.daemon.displaySlept()
        f.daemon.log.removeAll()
        f.daemon.trace = []

        f.controller.signal(.waiting)
        t.expectEqual(f.controller.agentSignal, .waiting)
        t.expectEqual(Array(f.daemon.log.prefix(3)), ["fade=0.04", "blank", "power=2"])
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 4 }, "should blink: \(f.daemon.log.suffix(10))")
        t.expectEqual(Array(f.daemon.log.prefix(4)).last, "mode=2")
        let lit = groups(flashes(f.daemon.trace ?? [])).dropLast()
        t.expect(!lit.isEmpty)
        t.expect(lit.allSatisfy { $0.count == 2 })

        f.controller.signal(.working)
        await settle()
        t.expectEqual(f.daemon.mode, 0)
        t.expect(!f.signalLight.isSwitchedOnForSignal)
        f.daemon.elapse(1)
        t.expectEqual(f.daemon.light, 0)

        f.mac.displayAwake = true
        f.controller.displayDidWake()
        f.daemon.elapse(1)
        t.expect(f.daemon.light == 0, "off, as the user has it")
        t.expectEqual(f.controller.status().setting, .off)
    }

    await t.test("with the logo switched off and the display asleep, a wake during the blinking leaves it blinking, and the logo is off after") {
        let f = Fixture(backlightMode: 0, direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .pulse)
        f.mac.displayAwake = false
        f.controller.displayDidSleep()
        f.daemon.displaySlept()
        f.daemon.trace = []
        f.controller.signal(.done)
        t.expect(await waitUntil { f.daemon.mode == 2 && flashes(f.daemon.trace ?? []).count >= 3 }, "should blink")
        // The user wakes the screen while it blinks: the blinking carries on, and the switch is still theirs.
        f.mac.displayAwake = true
        f.controller.displayDidWake()
        t.expectEqual(f.controller.agentSignal, .done)
        f.daemon.trace = []
        t.expect(await waitUntil { flashes(f.daemon.trace ?? []).count >= 3 }, "should carry on blinking")
        t.expect(f.controller.status().setting == .off, "the switch is still the user's")
        t.expectEqual(f.daemon.mode, 2)

        f.controller.signal(.working)
        await settle()
        t.expectEqual(f.controller.agentSignal, nil)
        t.expect(f.daemon.mode == 0, "off again")
        t.expect(!f.signalLight.isSwitchedOnForSignal)
        t.expectEqual(f.controller.status().setting, .off)
        f.daemon.trace = []
        await run(f, for: 1)
        f.daemon.elapse(1)
        t.expect(f.daemon.light == 0, "nothing plays with the logo off")
    }

    // MARK: - A display that goes to sleep

    await t.test("a display that goes to sleep with the logo held at a brightness darkens it, which corebrightnessd leaves lit") {
        let f = Fixture(direct: true, timeDriven: true)
        f.controller.start(brightness: 0.5, effect: .none)
        await run(f)
        t.expect(f.daemon.level > 0.2 && f.daemon.isHolding, "held at the brightness")
        let held = f.daemon.level
        f.daemon.peak = held
        f.daemon.log.removeAll()

        f.mac.displayAwake = false
        f.controller.displayDidSleep()
        f.daemon.displaySlept()
        await settle()
        // Pointed at dark while its module is asleep, which only sets the state; the module told
        // the display woke, so that it follows again; a hold toward lit, which moves nothing; Blank.
        let hold = "\(1e9)"
        t.expect(f.daemon.log == ["fade=0.0", "fade=0.04", "blank", "power=2", "fade=\(hold)", "unblank", "fade=0.04", "blank", "fade=0.0"],
                 "wrote \(f.daemon.log)")
        t.expect(!f.daemon.isKeyboardLit, "the keyboard isn't lit with the hold")
        f.daemon.elapse(1)
        t.expect(f.daemon.light == 0, "dark: \(f.daemon.light)")
        t.expect(f.daemon.peak <= held + 0.001, "nothing lit it on the way down: \(f.daemon.peak)")
        t.expect(!f.daemon.isKeyboardLit)
        t.expect(f.controller.animator?.isPlaying == false, "nothing plays while the display sleeps")

        // At full brightness nothing is held: the daemon darkens the logo itself, and nothing more is written.
        let full = Fixture(direct: true, timeDriven: true)
        full.controller.start(brightness: 1, effect: .none)
        await run(full)
        full.daemon.log.removeAll()
        full.mac.displayAwake = false
        full.controller.displayDidSleep()
        full.daemon.displaySlept()
        await settle()
        t.expectEqual(full.daemon.log, ["fade=0.0"])
        t.expectEqual(full.daemon.light, 0)

        // The lid closing with an external display attached is handled as a sleep, then a wake:
        // the logo is meant to stay lit, and does.
        let lid = Fixture(direct: true, timeDriven: true)
        lid.controller.start(brightness: 0.5, effect: .none, lightsWithLidClosed: true)
        await run(lid)
        lid.closeLid()
        await lid.handleLidClosing()
        lid.daemon.elapse(1)
        t.expect(lid.daemon.light > 0.2, "lit behind the closed lid: \(lid.daemon.light)")
    }
}
