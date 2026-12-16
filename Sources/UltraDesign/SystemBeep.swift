import AppKit

/// The system alert sound: "no, that cannot be done". Every beep in the app is this one,
/// never `NSSound.beep()` itself.
///
/// Silent in a test run. The suite presses a great many keys that are meant to be refused,
/// and each one rang for real, out of the speakers of whoever had an agent running
/// `swift test` in some pane — a hundred-odd alerts a run, from no window they could see.
public enum SystemBeep {
    /// The processes SwiftPM and Xcode run tests in.
    static let isTesting = ["swiftpm-testing-helper", "xctest"]
        .contains(ProcessInfo.processInfo.processName)

    public static func play() {
        guard !isTesting else { return }
        NSSound.beep()
    }
}
