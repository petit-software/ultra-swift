import AppKit
import UltraDesign

/// Asks before Ultra quits: ⌘Q is one key from ⌘W, which closes a pane, and quitting stops
/// every shell and every agent in them. Turned off in Settings ▸ General, or by the alert's
/// own "Don't ask again" (`Preferences.confirmsQuit`).
///
/// Never asks when the quit is not the user's keystroke: a logout, restart or shutdown —
/// an alert there would hold the whole logout up — or Sparkle relaunching to install an
/// update, which the user has already said yes to.
@MainActor
enum QuitConfirmation {
    /// Set when Sparkle is about to relaunch the app into an update.
    static var isRelaunchingForUpdate = false

    static func shouldTerminate() -> Bool {
        guard Preferences.confirmsQuit, !isRelaunchingForUpdate, !isSystemQuit else { return true }

        let alert = NSAlert()
        alert.messageText = "Quit Ultra?"
        alert.informativeText = informativeText(runningAgents: AgentMonitor.shared.runningCount)
        alert.alertStyle = .warning
        // ↩ quits and ⎋ cancels, so a deliberate ⌘Q costs one more key and an accidental
        // one costs nothing.
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"

        NSApp.activate()
        let answer = alert.runModal()
        guard answer == .alertFirstButtonReturn else { return false }
        if alert.suppressionButton?.state == .on { Preferences.confirmsQuit = false }
        return true
    }

    static func informativeText(runningAgents: Int) -> String {
        let stops = "Every shell stops, and the programs running in them with it."
        switch runningAgents {
        case 0: return stops
        case 1: return "An agent is working. " + stops
        default: return "\(runningAgents) agents are working. " + stops
        }
    }

    /// A quit sent by loginwindow for a logout, restart or shutdown carries a reason.
    private static var isSystemQuit: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == kCoreEventClass, event.eventID == kAEQuitApplication
        else { return false }
        return event.attributeDescriptor(forKeyword: kAEQuitReason) != nil
    }
}
