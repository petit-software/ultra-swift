import Foundation
import UltraLayout

/// One agent, seen running.
public struct RunningAgent: Equatable, Sendable {
    public var command: String
    public var startedAt: Date

    public init(command: String, startedAt: Date) {
        self.command = command
        self.startedAt = startedAt
    }
}

/// An agent that has stopped.
public struct AgentCompletion: Equatable, Sendable {
    public let command: String
    public let duration: TimeInterval
    /// Where it ran, so whoever announces it can tell whose project it was in.
    public let paneID: PaneID

    public init(command: String, duration: TimeInterval, paneID: PaneID) {
        self.command = command
        self.duration = duration
        self.paneID = paneID
    }
}

/// Turns a series of "which panes have an agent right now" samples into completions.
///
/// Keyed by PANE, not counted. A count cannot tell "one finished and another started" from
/// "nothing happened", and those are exactly the two cases this has to separate to say
/// anything true — a count that stays at 1 across a handover would report no completion at
/// all, and one that dips would report a completion for whichever agent it felt like.
public struct AgentCompletionTracker: Equatable, Sendable {
    public private(set) var running: [PaneID: RunningAgent] = [:]

    public init() {}

    /// Fold one sample in, and return whatever finished between this sample and the last.
    ///
    /// A pane whose agent is REPLACED by a different one — the user quits `claude` and starts
    /// `codex` in the same pane between two ticks — reports the first as finished and starts
    /// the clock on the second. Treating that as "still running" would silently attribute the
    /// first agent's time to the second.
    public mutating func observe(_ present: [PaneID: String],
                                 at timestamp: Date) -> [AgentCompletion] {
        var completions: [AgentCompletion] = []

        for (paneID, agent) in running where present[paneID] != agent.command {
            completions.append(AgentCompletion(
                command: agent.command,
                duration: timestamp.timeIntervalSince(agent.startedAt),
                paneID: paneID))
        }

        for (paneID, command) in present where running[paneID]?.command != command {
            running[paneID] = RunningAgent(command: command, startedAt: timestamp)
        }
        running = running.filter { present[$0.key] != nil }

        // Stable, so a tick that ends two agents at once does not announce them in an order
        // that changes between runs.
        return completions.sorted { $0.command < $1.command }
    }
}

/// Decides whether an agent finishing is worth interrupting someone about.
public enum AgentCompletionPolicy {
    /// Below this, a finished agent is not news.
    ///
    /// A command that takes three seconds is a command, not a task you walked away from, and
    /// a notification for one arrives after you have already seen the result — which is how
    /// people learn to turn notifications off.
    public static let minimumDuration: TimeInterval = 30

    /// - Parameter isWatching: the app is active AND something of ours is on screen.
    public static func shouldNotify(duration: TimeInterval,
                                    isEnabled: Bool,
                                    isWatching: Bool) -> Bool {
        guard isEnabled else { return false }
        // Someone looking at the pane has already been told, by the pane.
        guard !isWatching else { return false }
        return duration >= minimumDuration
    }

    /// Below this, a turn that ended on its own is not news — the user had not had time
    /// to go anywhere.
    public static let minimumTurn: TimeInterval = 30

    /// A turn that ended with a bell: the agent asked for someone, and a permission prompt
    /// three seconds in is exactly when the someone is wanted. Not zero — a bell on the
    /// first redraw of a turn would notify about nothing.
    public static let minimumTurnWithBell: TimeInterval = 5

    /// Whether a turn's end is worth a notification. The same two gates as a completion,
    /// then a minimum that depends on how the turn ended.
    public static func shouldNotifyTurnEnd(duration: TimeInterval,
                                           rangBell: Bool,
                                           isEnabled: Bool,
                                           isWatching: Bool) -> Bool {
        guard isEnabled, !isWatching else { return false }
        return duration >= (rangBell ? minimumTurnWithBell : minimumTurn)
    }

    /// The agent's own name, because "an agent finished" is useless to anyone running two.
    /// Its NAME — "Claude Code finished" — rather than its executable, which can be a
    /// version number (`AgentDefinition.displayName`).
    public static func message(command: String,
                               duration: TimeInterval) -> (title: String, body: String) {
        ("\(AgentDefinition.displayName(forBinary: command)) finished", "Ran for \(elapsed(duration)).")
    }

    /// A turn's end is a request for input, not a completion, and the whole point is that
    /// the user is looking elsewhere — so the PROJECT is the title, which is what they
    /// scan a stack of notifications for, and the body says who is waiting, by name, and
    /// for how long it worked. With no project — a scratch shell — the agent takes the
    /// title.
    public static func turnMessage(agent: String,
                                   duration: TimeInterval,
                                   session: String?) -> (title: String, body: String) {
        let name = AgentDefinition.displayName(forBinary: agent)
        let worked = "Worked for \(elapsed(duration))."
        if let session {
            return (session, "\(name) is waiting for you. \(worked)")
        }
        return ("\(name) is waiting for you", worked)
    }

    static func elapsed(_ duration: TimeInterval) -> String {
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        return minutes > 0 ? "\(minutes)m \(seconds)s" : "\(seconds)s"
    }
}
