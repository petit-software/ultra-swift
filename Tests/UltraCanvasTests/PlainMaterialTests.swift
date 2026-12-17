import Testing
import AppKit
@testable import UltraCanvas
@testable import UltraCore
@testable import UltraDesign
@testable import UltraLayout

/// The plain material: every pane one solid colour, parted by a hairline, and back to
/// glass with nothing left behind. See `Appearance.SurfaceMaterial`.
@Suite("Plain material")
@MainActor
struct PlainMaterialTests {

    private func clean(_ body: () -> Void) {
        let name = "ultra.tests.plainMaterial.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        defer { suite.removePersistentDomain(forName: name) }
        Preferences.withStore(suite) { body() }
    }

    private func pane(_ look: NSAppearance.Name) -> PaneContainerView {
        let pane = PaneContainerView(paneID: PaneID(), descriptor: PaneDescriptor(title: "Pane"),
                                     kind: .placeholder, content: NSView(), actions: .inert)
        pane.appearance = NSAppearance(named: look)
        pane.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        pane.refreshChrome()
        pane.layoutSubtreeIfNeeded()
        return pane
    }

    private func backdrop(_ pane: PaneContainerView) -> NSColor? {
        pane.backdropColourForTesting.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB)
    }

    @Test("a pane is solid white in light and solid black in dark, focused or not",
          arguments: [(NSAppearance.Name.aqua, 1.0), (.darkAqua, 0.0)])
    func solid(look: NSAppearance.Name, white: Double) { clean {
        Appearance.material = .plain
        let pane = pane(look)
        for focused in [false, true] {
            pane.isFocused = focused
            pane.refreshChrome()
            #expect(backdrop(pane)?.alphaComponent == 1)
            #expect(abs((backdrop(pane)?.redComponent ?? -1) - white) < 0.01)
        }
        #expect(pane.hairlinePathForTesting != nil)
    } }

    @Test("a live pane follows the material both ways")
    func switches() { clean {
        let pane = pane(.darkAqua)
        #expect(pane.hairlinePathForTesting == nil)
        let glass = backdrop(pane)

        Appearance.material = .plain
        pane.refreshChrome()
        #expect(backdrop(pane)?.alphaComponent == 1)

        Appearance.material = .glass
        pane.refreshChrome()
        #expect(backdrop(pane) == glass)
        #expect(pane.hairlinePathForTesting == nil)
    } }

    @Test("a compact cell keeps no surface: the window behind it is the colour")
    func compact() { clean {
        Appearance.material = .plain
        Appearance.gridMode = .compact
        #expect(backdrop(pane(.aqua))?.alphaComponent == 0)
    } }
}
