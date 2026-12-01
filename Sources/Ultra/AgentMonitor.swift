import AppKit
import Foundation
import UltraCore
import UltraDesign
import UltraLayout
import UltraTerminal

/// Watches every workspace for running agents, and tells the app when the answer changes.
///
/// This exists because the answer changes with NO event to hang it on. `onAgentActivityChange`
/// fires when a shell starts or exits, which covers an agent this app launched — but the
/// common case is `claude` typed at a prompt in a shell that was already running, and that
/// arrives and leaves without any process of ours beginning or ending. Read from the tty, the
/// state is true; sampled only on shell lifecycle, nobody is ever told it changed.
///
/// Polled from the APP rather than from a view, which the roadmap is explicit about: a timer
/// living in a view runs per view, keeps running when the view is off screen, and multiplies
/// with tabs. There is one of these.
@MainActor
@Observable
final class AgentMonitor {
    static let shared = AgentMonitor()

    /// How many agents are running across every workspace.
    private(set) var runningCount = 0

    /// Deliberately NOT `TilePolling.tick`, which pauses while the app is occluded.
    ///
    /// A tile behind a hidden window is updating pixels nobody can see, so pausing it is
    /// free. This is the opposite: a window is most likely to be hidden exactly WHILE an
    /// agent runs, and pausing then would mean the badge never clears, the completion is
    /// never noticed, and — worst — the keep-awake assertion is held after the work it was
    /// protecting has finished. That is the laptop-flat-in-a-bag failure the guard exists to
    /// avoid, reintroduced by an optimisation.
    ///
    /// Two syscalls per pane per tick, and no subprocess, so there is nothing to optimise.
    static let interval: Duration = .seconds(1)

    private var task: Task<Void, Never>?

    /// Agents seen running, and since when. The transition logic lives in UltraTerminal so
    /// it can be tested; this holds the clock, the registry and the badge.
    private(set) var tracker = AgentCompletionTracker()

    /// What each pane's agent is doing, and the same answer rolled up per session.
    ///
    /// Rolled up HERE rather than in the sidebar because this is the only place that knows
    /// which panes belong to which workspace — the registry is keyed by workspace, and a
    /// view handed a flat pane→status map would have to reach back through it to find out.
    private(set) var statuses = AgentStatusTracker()
    private(set) var statusBySession: [UUID: AgentStatus] = [:]

    /// What each session's agent work comes to for a glance: working, needs you, done
    /// unread, done, inactive — see `AgentState`. What the sidebar's rows show.
    private(set) var states = AgentStateTracker()
    /// Which session each pane sampled last tick was in (`sample`).
    private var sessionOfPane: [PaneID: UUID] = [:]
    private(set) var stateBySession: [UUID: AgentState] = [:]
    /// States the demo puts on projects, over whatever is read from their panes: an
    /// inactive project takes half an hour to come by honestly. Empty outside the demo.
    var standIns: [UUID: AgentState] = [:]
    /// The same, per pane: what the Agents overview's strips show.
    private(set) var stateByPane: [PaneID: AgentState] = [:]

    /// One terminal pane of a session, as the sidebar lists it under the session's row.
    struct SessionTerminal: Identifiable, Equatable {
        let id: PaneID
        /// The agent in it, as the tty names its binary; nil for a plain shell.
        let agent: String?
        /// What the row reads: the title the agent carries, or its name until it sets
        /// one; a shell's pane title.
        let title: String
        /// The agent's name — "Claude Code" — for the row's tooltip, which the title
        /// no longer says.
        let agentName: String?
    }

    /// The terminal panes of every session that has an agent in one, in the order the
    /// canvas reads — panes in windows of their own after it. A session of plain shells
    /// is not here: its row already says all there is to say.
    private(set) var terminalsBySession: [UUID: [SessionTerminal]] = [:]

    /// The time, to the minute, for the rows' "4m". Moves once a minute, so a row that
    /// reads it redraws once a minute and no oftener — the rows hold no timers of their own.
    private(set) var minute = Date()

    /// The sessions someone is looking at: the one on screen in the window with the
    /// keyboard, or one of its pane windows. Looking at a finished turn is what reads it.
    var viewedSessions: () -> Set<UUID> = { SessionList.viewedSessions }

    /// The turns, for the notification that an agent has stopped and is waiting. The
    /// transition logic lives in UltraTerminal beside the other two trackers, and for the
    /// same reason: so it can be tested without a tty.
    private(set) var turns = AgentTurnTracker()

    /// Injectable so tests can run the whole transition without a clock or a notification.
    var now: () -> Date = Date.init
    var isWatching: () -> Bool = {
        guard let app = NSApp, app.isActive else { return false }
        // The answer window is not Ultra being looked at: it is up because it is not.
        // And while it holds the keyboard over another app, AppKit reports this app
        // active though that one is still in front — typing an answer from a browser
        // is not having come back.
        if app.keyWindow is AnswerWindow,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            return false
        }
        return app.windows.contains { $0.isVisible && !($0 is AnswerWindow) }
    }
    /// Title, body, and the session the news is about, so a click on the notification can
    /// go there. Nil for a completion, which no longer has a pane to go to.
    var announce: (String, String, UUID?, PaneID?) -> Void = { title, body, workspaceID, paneID in
        AgentCompletionNotifier.shared.notify(title: title, body: body,
                                              workspaceID: workspaceID, paneID: paneID)
    }

    /// Where the inactive sessions are written down between launches: session id to
    /// the moment it went inactive. In the defaults, which the dev build keeps apart.
    static let inactiveSessionsKey = "inactiveSessions"
    private var savedInactive: [UUID: Date] = [:]

    private init() {
        let saved = UserDefaults.standard.dictionary(forKey: Self.inactiveSessionsKey) ?? [:]
        for (key, value) in saved {
            guard let id = UUID(uuidString: key), let seconds = value as? Double else { continue }
            savedInactive[id] = Date(timeIntervalSinceReferenceDate: seconds)
        }
        states.restoreInactive(savedInactive)
        stateBySession = states.stateBySession
    }

    /// Write the inactive sessions down when they have changed, so a fresh launch finds
    /// them as they were left. From the tracker, not `stateBySession`: the demo's
    /// stand-ins are not anyone's projects.
    private func saveInactive() {
        let inactive = states.inactiveSessions
        guard inactive != savedInactive else { return }
        savedInactive = inactive
        var plist: [String: Double] = [:]
        for (id, since) in inactive { plist[id.uuidString] = since.timeIntervalSinceReferenceDate }
        UserDefaults.standard.set(plist, forKey: Self.inactiveSessionsKey)
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.sample()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// Read the current answer and publish it if it moved.
    func sample() {
        var present: [PaneID: String] = [:]
        var byWorkspace: [UUID: [PaneID: AgentPaneSample]] = [:]
        for (workspaceID, factory) in ShellWorkspace.Registry.factories {
            let samples = factory.agentSamples
            byWorkspace[workspaceID] = samples
            for (paneID, sample) in samples {
                if let agent = sample.agent { present[paneID] = agent }
            }
        }
        // Last tick's panes too: an agent that finished by its pane closing is in
        // nobody's samples now, and its project is still the one it was in.
        var sessions = sessionOfPane
        var current: [PaneID: UUID] = [:]
        for (workspaceID, samples) in byWorkspace {
            for paneID in samples.keys { current[paneID] = workspaceID }
        }
        sessions.merge(current) { _, now in now }
        sessionOfPane = current
        observe(present, sessions: sessions)
        observeTerminals(byWorkspace)
        observeStatuses(byWorkspace)
        // After the states, so a pane arriving on the overview wears its state at once.
        AgentsOverview.shared.refresh(byWorkspace)
        AnswerPanel.shared.refresh()
    }

    /// What the sidebar lists under each session. Published only when it moved: this runs
    /// every second, and an equal value assigned is still a redraw of every row.
    private func observeTerminals(_ byWorkspace: [UUID: [PaneID: AgentPaneSample]]) {
        var next: [UUID: [SessionTerminal]] = [:]
        for (workspaceID, samples) in byWorkspace {
            guard samples.values.contains(where: { $0.agent != nil }),
                  let store = ShellWorkspace.Registry.stores[workspaceID] else { continue }
            next[workspaceID] = ([store] + store.paneWindows).flatMap { canvas in
                canvas.tree.paneIDs.compactMap { paneID -> SessionTerminal? in
                    guard let sample = samples[paneID] else { return nil }
                    let agentName = sample.agent.map { AgentDefinition.displayName(forBinary: $0) }
                    let title = sample.agent == nil
                        ? canvas.surfaces.records[paneID]?.title ?? "Shell"
                        : sample.title ?? agentName ?? "Agent"
                    return SessionTerminal(id: paneID, agent: sample.agent, title: title,
                                           agentName: agentName)
                }
            }
        }
        if next != terminalsBySession { terminalsBySession = next }
    }

    /// Fold one round of per-pane samples into a status for every session.
    ///
    /// Separate from `observe` above, which answers "how many agents are running" for the
    /// dock badge and the sleep assertion. This answers "what should this row look like",
    /// and the two differ in the case the badge does not have: an agent that has FINISHED
    /// still has something to say, and a count has already forgotten it.
    func observeStatuses(_ byWorkspace: [UUID: [PaneID: AgentPaneSample]]) {
        var flattened: [PaneID: AgentPaneSample] = [:]
        var workspaceOfPane: [PaneID: UUID] = [:]
        for (workspaceID, samples) in byWorkspace {
            flattened.merge(samples) { first, _ in first }
            for paneID in samples.keys { workspaceOfPane[paneID] = workspaceID }
        }
        let timestamp = now()
        statuses.observe(flattened, at: timestamp)
        // Once, over every workspace's panes: the tracker forgets panes it is not shown,
        // so showing it one workspace at a time would end every other workspace's turns.
        for end in turns.observe(flattened, statuses: statuses.statusByPane, at: timestamp) {
            announceIfWorthIt(end, in: workspaceOfPane[end.paneID])
        }
        observeStates(byWorkspace, at: timestamp)
        // Rebuilt rather than updated in place, so a session that has closed takes its entry
        // with it instead of leaving a badge behind for a row that no longer exists.
        let rolled = byWorkspace.mapValues { samples in
            AgentStatus.rollup(samples.keys.map { statuses.status(for: $0) })
        }
        // Published only when it actually MOVED. This runs every second, and assigning an
        // equal dictionary to an observed property is still a change as far as Observation is
        // concerned — every row in every sidebar would redraw once a second for news that had
        // not happened. `runningCount` above has always been guarded for the same reason.
        guard rolled != statusBySession else { return }
        statusBySession = rolled
    }

    /// The sidebar's states, from the same samples. Published only when they moved, and
    /// the minute only when it turned: this runs every second.
    private func observeStates(_ byWorkspace: [UUID: [PaneID: AgentPaneSample]], at timestamp: Date) {
        var readings: [UUID: [PaneID: AgentPaneReading]] = [:]
        for (workspaceID, samples) in byWorkspace {
            var panes: [PaneID: AgentPaneReading] = [:]
            for (paneID, sample) in samples {
                let status = statuses.status(for: paneID)
                // The screen is read for a question only while the agent is quiet: a
                // working agent's screen is a spinner, and asking it is wasted work.
                let asking = status == .needsInput && AgentPrompt.isAsking(sample.screen)
                panes[paneID] = AgentPaneReading(sample: sample, status: status, asking: asking)
            }
            readings[workspaceID] = panes
        }
        let next = states.observe(readings, viewed: viewedSessions(), at: timestamp)
            .merging(standIns) { _, standIn in standIn }
        if next != stateBySession { stateBySession = next }
        if states.stateByPane != stateByPane { stateByPane = states.stateByPane }
        saveInactive()
        let turned = Calendar.current.dateInterval(of: .minute, for: timestamp)?.start ?? timestamp
        if turned != Calendar.current.dateInterval(of: .minute, for: minute)?.start { minute = turned }
    }

    /// Whether a session can be put away: any that is not inactive already — working,
    /// asking, done, or with no agent in it at all.
    func canMarkInactive(_ session: UUID) -> Bool {
        if case .inactive = stateBySession[session] { return false }
        return true
    }

    /// Whether a session was put away by hand, which is what Mark as Active undoes. One
    /// that went inactive by the clock was not.
    func canMarkActive(_ session: UUID) -> Bool {
        states.putAway[session] != nil
    }

    /// File ▸ Session ▸ Mark as Inactive, and the sidebar row's right-click: the session
    /// is as it would be half an hour after its last turn was read — grey, its terminals
    /// no longer listed — whatever it is doing, until a new turn begins in it.
    func markInactive(_ session: UUID) {
        guard canMarkInactive(session) else { return }
        if let standIn = standIns[session] {
            if case .done(let at, _) = standIn { standIns[session] = .inactive(since: at) }
            else { standIns[session] = .inactive(since: Date()) }
        }
        states.markInactive(session, panes: agentPanes(of: session))
        publishStates()
    }

    /// File ▸ Session ▸ Mark as Active, and the sidebar row's right-click on a project
    /// put away by hand: it is as its agents say again.
    func markActive(_ session: UUID) {
        guard canMarkActive(session) else { return }
        states.markActive(session, panes: agentPanes(of: session))
        publishStates()
    }

    private func agentPanes(of session: UUID) -> [PaneID] {
        ShellWorkspace.Registry.factories[session].map { Array($0.agentSamples.keys) } ?? []
    }

    private func publishStates() {
        let next = states.stateBySession.merging(standIns) { _, standIn in standIn }
        if next != stateBySession { stateBySession = next }
        if states.stateByPane != stateByPane { stateByPane = states.stateByPane }
        saveInactive()
    }

    /// Fold one sample into the running set, announcing whatever finished.
    ///
    /// Keyed by pane, not counted, because a count cannot tell "one finished and another
    /// started" from "nothing happened" — and those are the two things this has to
    /// distinguish to say anything true about a completion.
    func observe(_ present: [PaneID: String], sessions: [PaneID: UUID] = [:]) {
        for completion in tracker.observe(present, at: now()) {
            announceIfWorthIt(completion, in: sessions[completion.paneID])
        }
        update(to: tracker.running.count)
    }

    /// Whether a session is inactive — put away by hand, or by the clock. Such a
    /// project is not heard from: no notification for what ends or asks in it, and no
    /// tab in the answer window, until a new turn begins in it or it is marked active.
    func isPutAway(_ session: UUID?) -> Bool {
        guard let session, case .inactive = stateBySession[session] else { return false }
        return true
    }

    private func announceIfWorthIt(_ completion: AgentCompletion, in workspaceID: UUID?) {
        guard !isPutAway(workspaceID) else { return }
        guard AgentCompletionPolicy.shouldNotify(
            duration: completion.duration,
            isEnabled: Preferences.notifiesOnAgentCompletion,
            isWatching: isWatching()) else { return }
        let message = AgentCompletionPolicy.message(command: completion.command,
                                                    duration: completion.duration)
        announce(message.title, message.body, nil, nil)
    }

    /// A turn that ended: the same gates as a completion, with the bell letting a short
    /// turn through, and the session's name in the body so the reader knows where to go.
    private func announceIfWorthIt(_ end: AgentTurnEnd, in workspaceID: UUID?) {
        // The answer window says it instead (`AnswerPanel`), and both would be twice.
        guard Preferences.agentAttention == .notification else { return }
        guard !isPutAway(workspaceID) else { return }
        guard AgentCompletionPolicy.shouldNotifyTurnEnd(
            duration: end.duration,
            rangBell: end.rangBell,
            isEnabled: Preferences.notifiesOnAgentCompletion,
            isWatching: isWatching()) else { return }
        let session = workspaceID.flatMap { ShellWorkspace.Registry.stores[$0]?.workspaceTitle }
        let message = AgentCompletionPolicy.turnMessage(agent: end.agent,
                                                        duration: end.duration,
                                                        session: session)
        announce(message.title, message.body, workspaceID, end.paneID)
    }

    func update(to count: Int) {
        guard count != runningCount else { return }
        runningCount = count
        SleepGuard.shared.agentsRunningChanged(to: count)
        applyDockBadge(count)
        MenuBarItem.shared.update(runningAgents: count)
    }

    /// The dock badge, which is the whole point of counting on a timer: it is what tells
    /// someone who has switched away that the work is still going.
    ///
    /// Cleared to nil rather than set to "0" — a badge reading zero is a badge saying "look
    /// at me" about nothing.
    private func applyDockBadge(_ count: Int) {
        // `NSApplication.shared`, not `NSApp`, and `display()` after setting it: the tile is
        // not ready during launch, and a label set before it is never draws. That is also
        // why this only ever runs from the poll — the first sample lands a second in, by
        // which time the app is up.
        let tile = NSApplication.shared.dockTile
        tile.badgeLabel = count > 0 ? String(count) : nil
        tile.display()
    }
}
