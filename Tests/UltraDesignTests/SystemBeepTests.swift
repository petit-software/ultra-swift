import Testing
@testable import UltraDesign

@Suite("System beep")
struct SystemBeepTests {
    /// Fails if the test runner is ever renamed, rather than the Mac starting to ring.
    @Test("a test run knows it is one, so it makes no sound")
    func silentUnderTest() {
        #expect(SystemBeep.isTesting)
    }
}
