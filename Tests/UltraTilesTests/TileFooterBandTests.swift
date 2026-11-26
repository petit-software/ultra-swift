import Testing
import AppKit
import SwiftUI
import Foundation
import UltraDesign
@testable import UltraTiles

/// `Preferences.footersOnDemand`: a tile's footer has its band only while the pane is
/// focused or under the pointer. What is measured is the CONTENT's height — the footer is
/// a frame the content stops at, so the content growing by the band is the footer going.
@Suite("Footers on demand", .serialized)
@MainActor
struct TileFooterBandTests {

    /// Stands in for the pane container: the view a tile's footer walks up to.
    private final class Pane: NSView, PaneAttentionSource {
        let attention = PaneAttention()
    }

    private final class Measure { var contentHeight: CGFloat = 0 }

    private let height: CGFloat = 200
    private var band: CGFloat { Token.Space.tileHeaderHeight }

    private func withPreferences(_ body: () -> Void) {
        let name = "ultra.tests.footer-band.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        defer { suite.removePersistentDomain(forName: name) }
        Preferences.withStore(suite, body)
    }

    /// A tile with a footer, in a pane when `inPane`, in a window.
    private func mount(inPane: Bool = true) -> (window: NSWindow, pane: Pane, measure: Measure) {
        let measure = Measure()
        let tile = Color.clear
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measure.contentHeight = $0 }
            .tileFooter { TileFooter(summary: "12 shown") { TileFooterButton(symbol: "trash", help: "Delete") {} } }
        let frame = CGRect(x: 0, y: 0, width: 300, height: height)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: tile)
        host.frame = frame
        let pane = Pane(frame: frame)
        if inPane {
            pane.addSubview(host)
            window.contentView?.addSubview(pane)
        } else {
            window.contentView?.addSubview(host)
        }
        settle(window)
        return (window, pane, measure)
    }

    /// Turns of the run loop: the pane is found, and a change reaches layout, on later ones.
    private func settle(_ window: NSWindow) {
        for _ in 0..<12 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            window.contentView?.layoutSubtreeIfNeeded()
        }
    }

    @Test("off, the footer is there whether or not the pane is in use")
    func alwaysShownByDefault() {
        withPreferences {
            let (window, _, measure) = mount()
            #expect(measure.contentHeight == height - band)
            _ = window
        }
    }

    @Test("on, an idle pane's footer folds and its content takes the band")
    func foldsWhenIdle() {
        withPreferences {
            Preferences.footersOnDemand = true
            let (window, _, measure) = mount()
            #expect(measure.contentHeight == height)
            _ = window
        }
    }

    @Test("on, focus brings the footer back, and so does the pointer")
    func shownWhenHeld() {
        withPreferences {
            Preferences.footersOnDemand = true
            let (window, pane, measure) = mount()

            pane.attention.isFocused = true
            settle(window)
            #expect(measure.contentHeight == height - band)

            pane.attention.isFocused = false
            settle(window)
            #expect(measure.contentHeight == height)

            pane.attention.isHovered = true
            settle(window)
            #expect(measure.contentHeight == height - band)
        }
    }

    @Test("the switch reaches a footer that is already on screen")
    func followsThePreference() {
        withPreferences {
            let (window, _, measure) = mount()
            Preferences.footersOnDemand = true
            settle(window)
            #expect(measure.contentHeight == height)
        }
    }

    @Test("outside a pane there is nobody to ask, and the footer shows")
    func shownOutsideAPane() {
        withPreferences {
            Preferences.footersOnDemand = true
            let (window, _, measure) = mount(inPane: false)
            #expect(measure.contentHeight == height - band)
            _ = window
        }
    }
}
