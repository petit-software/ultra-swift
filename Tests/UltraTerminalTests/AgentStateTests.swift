import Foundation
import Testing
@testable import UltraLayout
@testable import UltraTerminal

/// What an agent's screen says, read for the one thing a glance needs: is it asking?
@Suite("Agent prompt")
struct AgentPromptTests {

    @Test("Claude Code's permission box, boxed, with its pointer on a numbered choice")
    func claudePermission() {
        let screen = """
        ⏺ I'll remove the build folder.
        ╭──────────────────────────────────────────────────────────────╮
        │ Bash command                                                 │
        │                                                              │
        │   rm -rf build                                               │
        │   Remove the build folder                                    │
        │                                                              │
        │ Do you want to proceed?                                      │
        │ ❯ 1. Yes                                                     │
        │   2. Yes, and don't ask again for rm commands in this folder │
        │   3. No, and tell Claude what to do differently (esc)        │
        ╰──────────────────────────────────────────────────────────────╯
        """.components(separatedBy: "\n")
        #expect(AgentPrompt.isAsking(screen))
    }

    @Test("Codex asking to run a command")
    func codexApproval() {
        let screen = """
        Allow command?

          $ swift build

        › 1. Yes (y)
          2. Yes, always for this session (a)
          3. No, provide feedback (esc)
        """.components(separatedBy: "\n")
        #expect(AgentPrompt.isAsking(screen))
    }

    @Test("a y/n anywhere at the bottom is a question")
    func yesNo() {
        #expect(AgentPrompt.isAsking(["Overwrite package.json? [y/N]"]))
        #expect(AgentPrompt.isAsking(["Continue (yes/no)"]))
    }

    @Test("a finished turn at its prompt is not asking, nor is a list in the answer")
    func notAsking() {
        let done = """
        ⏺ Done. I updated three files:
          1. Sources/App.swift
          2. Sources/Model.swift
          3. Tests/ModelTests.swift
        ╭──────────────────────────────────────────╮
        │ >                                        │
        ╰──────────────────────────────────────────╯
          ? for shortcuts
        """.components(separatedBy: "\n")
        #expect(!AgentPrompt.isAsking(done))
        #expect(!AgentPrompt.isAsking([]))
        #expect(!AgentPrompt.isAsking(["", "   "]))
    }

    @Test("a question scrolled far up is not the bottom of the screen")
    func onlyTheBottom() {
        let old = ["Do you want to proceed?", "❯ 1. Yes", "  2. No"]
        let after = Array(repeating: "building…", count: AgentPrompt.lines)
        #expect(!AgentPrompt.isAsking(old + after))
    }
}

/// The sidebar's five states, from a session's panes over time.
@Suite("Agent state")
struct AgentStateTests {
    private let session = UUID()
    private let pane = PaneID()
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func reading(_ status: AgentStatus, lastOutput: Date?, bell: Date? = nil, asking: Bool = false,
                         agent: String? = "claude") -> [UUID: [PaneID: AgentPaneReading]] {
        [session: [pane: AgentPaneReading(sample: AgentPaneSample(agent: status == .idle ? nil : agent,
                                                                    lastOutputAt: lastOutput, lastBellAt: bell),
                                          status: status, asking: asking)]]
    }

    @Test("working, then quiet long enough is done and unread, and looking at it reads it")
    func turn() {
        var tracker = AgentStateTracker()
        tracker.observe(reading(.working, lastOutput: t0), viewed: [], at: t0)
        #expect(tracker.stateBySession[session] == .working(since: t0))
        // Quiet a few seconds: a slow tool call, still working, still since the start.
        let t1 = t0.addingTimeInterval(8)
        tracker.observe(reading(.needsInput, lastOutput: t0), viewed: [], at: t1)
        #expect(tracker.stateBySession[session] == .working(since: t0))
        // Quiet past the turn tracker's silence: done, and nobody has seen it.
        let t2 = t0.addingTimeInterval(AgentTurnTracker.silence + 1)
        tracker.observe(reading(.needsInput, lastOutput: t0), viewed: [], at: t2)
        #expect(tracker.stateBySession[session] == .done(at: t2, read: false))
        #expect(tracker.stateBySession[session]?.isUnread == true)
        let t3 = t2.addingTimeInterval(60)
        tracker.observe(reading(.needsInput, lastOutput: t0), viewed: [session], at: t3)
        #expect(tracker.stateBySession[session] == .done(at: t2, read: true))
    }

    @Test("a bell as it stops is done at once")
    func bellIsDone() {
        var tracker = AgentStateTracker()
        tracker.observe(reading(.working, lastOutput: t0), viewed: [], at: t0)
        let quiet = t0.addingTimeInterval(2)
        tracker.observe(reading(.needsInput, lastOutput: t0, bell: t0), viewed: [], at: quiet)
        #expect(tracker.stateBySession[session] == .done(at: quiet, read: false))
    }

    @Test("quiet and asking is needs-you, ahead of a pane that is still working")
    func needsYou() {
        var tracker = AgentStateTracker()
        let other = PaneID()
        var readings = reading(.needsInput, lastOutput: t0, asking: true)
        readings[session]?[other] = AgentPaneReading(sample: AgentPaneSample(agent: "codex", lastOutputAt: t0),
                                                     status: .working, asking: false)
        let t1 = t0.addingTimeInterval(6)
        tracker.observe(readings, viewed: [], at: t1)
        #expect(tracker.stateBySession[session] == .needsYou(since: t1))
        // Still asking a minute later: since when it started asking.
        tracker.observe(readings, viewed: [session], at: t1.addingTimeInterval(60))
        #expect(tracker.stateBySession[session] == .needsYou(since: t1))
    }

    @Test("an agent that exits ends its turn; a watched finish is read; an hour later it is inactive")
    func exitAndInactive() {
        var tracker = AgentStateTracker()
        tracker.observe(reading(.working, lastOutput: t0), viewed: [session], at: t0)
        let t1 = t0.addingTimeInterval(30)
        tracker.observe(reading(.idle, lastOutput: t0), viewed: [session], at: t1)
        #expect(tracker.stateBySession[session] == .done(at: t1, read: true))
        let t2 = t1.addingTimeInterval(AgentStateTracker.inactiveAfter + 1)
        tracker.observe(reading(.idle, lastOutput: t0), viewed: [], at: t2)
        #expect(tracker.stateBySession[session] == .inactive(since: t1))
    }

    @Test("marked inactive, a finished turn is inactive at once, unread or not, until the next turn")
    func markedInactive() {
        var tracker = AgentStateTracker()
        tracker.observe(reading(.working, lastOutput: t0), viewed: [], at: t0)
        let t1 = t0.addingTimeInterval(30)
        let quiet = reading(.idle, lastOutput: t0)
        tracker.observe(quiet, viewed: [], at: t1)
        #expect(tracker.stateBySession[session] == .done(at: t1, read: false))
        let panes = Array(quiet[session]!.keys)
        tracker.markInactive(session, panes: panes)
        #expect(tracker.stateBySession[session] == .inactive(since: t1))
        // It holds through the ticks that follow.
        tracker.observe(quiet, viewed: [session], at: t1.addingTimeInterval(5))
        #expect(tracker.stateBySession[session] == .inactive(since: t1))
        // And the next turn is working again.
        let t2 = t1.addingTimeInterval(60)
        tracker.observe(reading(.working, lastOutput: t2), viewed: [], at: t2)
        #expect(tracker.stateBySession[session] == .working(since: t2))
    }

    @Test("a working session is put away too, through its finish, until a new turn begins")
    func markedInactiveWhileWorking() {
        var tracker = AgentStateTracker()
        let working = reading(.working, lastOutput: t0)
        let panes = Array(working[session]!.keys)
        tracker.observe(working, viewed: [], at: t0)
        let t1 = t0.addingTimeInterval(10)
        tracker.markInactive(session, panes: panes, at: t1)
        #expect(tracker.stateBySession[session] == .inactive(since: t1))
        // The pane goes on saying what it is doing.
        #expect(tracker.stateByPane[panes[0]] == .working(since: t0))
        // Still working a tick later, and then finished: neither is a new turn.
        tracker.observe(working, viewed: [], at: t1.addingTimeInterval(5))
        #expect(tracker.stateBySession[session] == .inactive(since: t1))
        let t2 = t1.addingTimeInterval(60)
        tracker.observe(reading(.idle, lastOutput: t1), viewed: [], at: t2)
        #expect(tracker.stateBySession[session] == .inactive(since: t1))
        // The next turn is.
        let t3 = t2.addingTimeInterval(60)
        tracker.observe(reading(.working, lastOutput: t3), viewed: [], at: t3)
        #expect(tracker.stateBySession[session] == .working(since: t3))
        #expect(tracker.putAway[session] == nil)
    }

    @Test("a session with no agent is put away, and marking it active gives it no state again")
    func markedInactiveWithNoAgent() {
        var tracker = AgentStateTracker()
        let other = UUID()
        tracker.markInactive(other, panes: [], at: t0)
        #expect(tracker.stateBySession[other] == .inactive(since: t0))
        tracker.observe([:], viewed: [], at: t0.addingTimeInterval(5))
        #expect(tracker.stateBySession[other] == .inactive(since: t0))
        tracker.markActive(other, panes: [])
        #expect(tracker.stateBySession[other] == nil)
        tracker.observe([:], viewed: [], at: t0.addingTimeInterval(10))
        #expect(tracker.stateBySession[other] == nil)
    }

    @Test("inactive sessions restored at launch stay inactive through the agent's relaunch, until a turn")
    func restoredInactive() {
        // What one launch writes down: a session put away by hand.
        var before = AgentStateTracker()
        before.markInactive(session, panes: [], at: t0)
        #expect(before.inactiveSessions == [session: t0])

        // The next launch: nothing is known of any pane.
        var tracker = AgentStateTracker()
        tracker.restoreInactive(before.inactiveSessions)
        #expect(tracker.stateBySession[session] == .inactive(since: t0))
        #expect(tracker.putAway[session] != nil)
        // The restored pane relaunches its agent, which prints its banner and goes quiet.
        let t1 = t0.addingTimeInterval(3600)
        tracker.observe(reading(.working, lastOutput: t1), viewed: [], at: t1)
        #expect(tracker.stateBySession[session] == .inactive(since: t0))
        let t2 = t1.addingTimeInterval(30)
        tracker.observe(reading(.idle, lastOutput: t1), viewed: [], at: t2)
        #expect(tracker.stateBySession[session] == .inactive(since: t0))
        #expect(tracker.inactiveSessions == [session: t0])
        // A turn is what brings it back, and it is then no longer written down.
        let t3 = t2.addingTimeInterval(60)
        tracker.observe(reading(.working, lastOutput: t3), viewed: [], at: t3)
        #expect(tracker.stateBySession[session] == .working(since: t3))
        #expect(tracker.inactiveSessions.isEmpty)
    }

    @Test("a restored session whose banner runs on into a turn comes back; one whose agent asks does not")
    func restoredBannerIntoTurn() {
        var tracker = AgentStateTracker()
        tracker.restoreInactive([session: t0])
        // The agent relaunches, and a prompt is typed before its banner has gone quiet:
        // the pane is working from the first time it is seen, without a break.
        let t1 = t0.addingTimeInterval(3600)
        tracker.observe(reading(.working, lastOutput: t1), viewed: [], at: t1)
        let t2 = t1.addingTimeInterval(AgentStateTracker.bannerLimit - 1)
        tracker.observe(reading(.working, lastOutput: t2), viewed: [], at: t2)
        #expect(tracker.stateBySession[session] == .inactive(since: t0))
        let t3 = t1.addingTimeInterval(AgentStateTracker.bannerLimit)
        tracker.observe(reading(.working, lastOutput: t3), viewed: [], at: t3)
        #expect(tracker.stateBySession[session] == .working(since: t1))
        #expect(tracker.putAway[session] == nil)

        // A short one that stops to ask before then stays away: the pane says it is
        // asking, the session says nothing.
        var asking = AgentStateTracker()
        asking.restoreInactive([session: t0])
        asking.observe(reading(.working, lastOutput: t1), viewed: [], at: t1)
        let t4 = t1.addingTimeInterval(10)
        asking.observe(reading(.needsInput, lastOutput: t1, asking: true), viewed: [], at: t4)
        #expect(asking.stateByPane[pane] == .needsYou(since: t4))
        #expect(asking.stateBySession[session] == .inactive(since: t0))
        #expect(asking.inactiveSessions == [session: t0])
    }

    @Test("a turn running when its session was put away leaves it away when it stops to ask")
    func markedInactiveThenAsks() {
        var tracker = AgentStateTracker()
        let working = reading(.working, lastOutput: t0)
        tracker.observe(working, viewed: [], at: t0)
        let away = t0.addingTimeInterval(10)
        tracker.markInactive(session, panes: [pane], at: away)
        let t1 = t0.addingTimeInterval(20)
        tracker.observe(reading(.needsInput, lastOutput: t0, asking: true), viewed: [], at: t1)
        #expect(tracker.stateByPane[pane] == .needsYou(since: t1))
        #expect(tracker.stateBySession[session] == .inactive(since: away))
        // Answered, the agent goes back to work: that is a turn, and brings it back.
        let t2 = t1.addingTimeInterval(30)
        tracker.observe(reading(.working, lastOutput: t2), viewed: [], at: t2)
        #expect(tracker.stateBySession[session] == .working(since: t2))
        #expect(tracker.putAway[session] == nil)
    }

    @Test("marked active, a finished turn put away by hand is done as it was")
    func markedActive() {
        var tracker = AgentStateTracker()
        tracker.observe(reading(.working, lastOutput: t0), viewed: [], at: t0)
        let t1 = t0.addingTimeInterval(30)
        let quiet = reading(.idle, lastOutput: t0)
        tracker.observe(quiet, viewed: [], at: t1)
        let panes = Array(quiet[session]!.keys)
        tracker.markInactive(session, panes: panes)
        #expect(tracker.stateBySession[session] == .inactive(since: t1))
        tracker.markActive(session, panes: panes)
        #expect(tracker.stateBySession[session] == .done(at: t1, read: false))
        tracker.observe(quiet, viewed: [], at: t1.addingTimeInterval(5))
        #expect(tracker.stateBySession[session] == .done(at: t1, read: false))
    }

    @Test("an unread finish never goes inactive by itself")
    func unreadStays() {
        var tracker = AgentStateTracker()
        tracker.observe(reading(.working, lastOutput: t0), viewed: [], at: t0)
        let t1 = t0.addingTimeInterval(30)
        tracker.observe(reading(.idle, lastOutput: t0), viewed: [], at: t1)
        tracker.observe(reading(.idle, lastOutput: t0), viewed: [], at: t1.addingTimeInterval(86_400 * 3))
        #expect(tracker.stateBySession[session] == .done(at: t1, read: false))
    }

    @Test("a session with no agent and no history has no state; a closed one is forgotten")
    func noHistory() {
        var tracker = AgentStateTracker()
        tracker.observe(reading(.idle, lastOutput: nil), viewed: [], at: t0)
        #expect(tracker.stateBySession[session] == nil)
        tracker.observe(reading(.working, lastOutput: t0), viewed: [], at: t0)
        tracker.observe([:], viewed: [], at: t0)
        #expect(tracker.stateBySession.isEmpty)
    }

    @Test("an agent already quiet at launch is done, and not news")
    func quietAtLaunch() {
        var tracker = AgentStateTracker()
        let late = t0.addingTimeInterval(AgentTurnTracker.silence + 5)
        tracker.observe(reading(.needsInput, lastOutput: t0), viewed: [], at: late)
        #expect(tracker.stateBySession[session] == .done(at: late, read: true))
    }

    @Test("ages read the way the row says them")
    func ages() {
        #expect(AgentState.age(of: 5) == "now")
        #expect(AgentState.age(of: 59) == "now")
        #expect(AgentState.age(of: 61) == "1m")
        #expect(AgentState.age(of: 60 * 12) == "12m")
        #expect(AgentState.age(of: 3600 * 5) == "5h")
        #expect(AgentState.age(of: 86_400 * 2 + 10) == "2d")
        #expect(AgentState.age(of: -4) == "now")
    }
}

/// Each pane keeps its own state; a session's is the panes' rolled up, the one that needs
/// a person first.
@Suite("Agent state per pane")
struct AgentStateRollupTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private let session = UUID()

    private func reading(_ status: AgentStatus, asking: Bool = false, lastOutput: Date) -> AgentPaneReading {
        AgentPaneReading(sample: AgentPaneSample(agent: status == .idle ? nil : "claude", lastOutputAt: lastOutput),
                         status: status, asking: asking)
    }

    @Test("asking beats working, since the earliest asker")
    func askingWins() {
        let a = t0.addingTimeInterval(-30), b = t0.addingTimeInterval(-10)
        #expect(AgentState.rollup([.working(since: t0.addingTimeInterval(-100)),
                                   .needsYou(since: b), .needsYou(since: a)]) == .needsYou(since: a))
    }

    @Test("working beats done, since the earliest worker")
    func workingWins() {
        let a = t0.addingTimeInterval(-30), b = t0.addingTimeInterval(-10)
        #expect(AgentState.rollup([.done(at: t0, read: false), .working(since: b), .working(since: a)])
                == .working(since: a))
    }

    @Test("done is unread if any pane is, since the last finish; inactive only when every pane is")
    func doneAndInactive() {
        let early = t0.addingTimeInterval(-600), late = t0.addingTimeInterval(-60)
        #expect(AgentState.rollup([.done(at: early, read: true), .done(at: late, read: false)])
                == .done(at: late, read: false))
        #expect(AgentState.rollup([.done(at: early, read: true), .inactive(since: late)])
                == .done(at: early, read: true))
        #expect(AgentState.rollup([.inactive(since: early), .inactive(since: late)]) == .inactive(since: late))
        #expect(AgentState.rollup([]) == nil)
    }

    @Test("two panes in one session are tracked apart, and the row shows the one that needs you")
    func perPane() {
        var tracker = AgentStateTracker()
        let a = PaneID(), b = PaneID()
        tracker.observe([session: [a: reading(.working, lastOutput: t0), b: reading(.working, lastOutput: t0)]],
                        viewed: [], at: t0)
        #expect(tracker.stateByPane[a] == .working(since: t0))
        #expect(tracker.stateByPane[b] == .working(since: t0))
        let t1 = t0.addingTimeInterval(10)
        tracker.observe([session: [a: reading(.needsInput, asking: true, lastOutput: t0),
                                   b: reading(.working, lastOutput: t1)]], viewed: [], at: t1)
        #expect(tracker.stateByPane[a] == .needsYou(since: t1))
        #expect(tracker.stateByPane[b] == .working(since: t0))
        #expect(tracker.stateBySession[session] == .needsYou(since: t1))
        // The asker is answered and finishes; the other is still working: the row works.
        let t2 = t1.addingTimeInterval(AgentTurnTracker.silence + 1)
        tracker.observe([session: [a: reading(.needsInput, lastOutput: t1), b: reading(.working, lastOutput: t2)]],
                        viewed: [], at: t2)
        #expect(tracker.stateByPane[a] == .done(at: t2, read: false))
        #expect(tracker.stateBySession[session] == .working(since: t0))
        // Pane a closes: its state goes with it.
        tracker.observe([session: [b: reading(.working, lastOutput: t2)]], viewed: [], at: t2)
        #expect(tracker.stateByPane[a] == nil)
        #expect(tracker.stateByPane.count == 1)
    }
}
