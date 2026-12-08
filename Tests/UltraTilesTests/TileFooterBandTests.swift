import Testing
import AppKit
import SwiftUI
import Foundation
import UltraDesign
@testable import UltraTiles

/// `Preferences.footersOnDemand`: a tile's footer is there only while the pane is focused
/// or under the pointer, floating over the foot of the content on glass. What is measured
/// is the room the CONTENT is given: all of the pane with the bar away, and with it up
/// the pane less the bar and its inset — as safe area, which content may ignore.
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
    /// The floating bar and its inset from the foot of the pane, the same as from the sides.
    private var bar: CGFloat { Token.Space.tileHeaderHeight + 8 }

    private func withPreferences(_ body: () -> Void) {
        let name = "ultra.tests.footer-band.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        defer { suite.removePersistentDomain(forName: name) }
        Preferences.withStore(suite, body)
    }

    /// A tile with a footer, in a pane when `inPane`, in a window.
    private func mount(inPane: Bool = true, ignoringSafeArea: Bool = false,
                       reveal: TileFooterReveal = .preference) -> (window: NSWindow, pane: Pane, measure: Measure) {
        let measure = Measure()
        let tile = Color.clear
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measure.contentHeight = $0 }
            .ignoresSafeArea(.container, edges: ignoringSafeArea ? .bottom : [])
            .tileFooter(reveal: reveal) { TileFooter(summary: "12 shown") { TileFooterButton(symbol: "trash", help: "Delete") {} } }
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

    @Test("on, an idle pane has no footer and its content has the whole pane")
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
            #expect(measure.contentHeight == height - bar)

            pane.attention.isFocused = false
            settle(window)
            #expect(measure.contentHeight == height)

            pane.attention.isHovered = true
            settle(window)
            #expect(measure.contentHeight == height - bar)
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

    @Test("content that ignores the bottom safe area keeps the whole pane under the bar")
    func coveredRatherThanResized() {
        withPreferences {
            Preferences.footersOnDemand = true
            let (window, pane, measure) = mount(ignoringSafeArea: true)
            pane.attention.isHovered = true
            settle(window)
            #expect(measure.contentHeight == height)
        }
    }

    @Test("a footer revealed on hover floats with the setting off, and focus does not bring it up")
    func onHoverOnly() {
        withPreferences {
            let (window, pane, measure) = mount(reveal: .onHover)
            #expect(measure.contentHeight == height)

            pane.attention.isFocused = true
            settle(window)
            #expect(measure.contentHeight == height)

            pane.attention.isHovered = true
            settle(window)
            #expect(measure.contentHeight == height - bar)

            pane.attention.isHovered = false
            settle(window)
            #expect(measure.contentHeight == height)
        }
    }

    @Test("outside a pane there is nobody to ask, and the footer shows")
    func shownOutsideAPane() {
        withPreferences {
            Preferences.footersOnDemand = true
            let (window, _, measure) = mount(inPane: false)
            #expect(measure.contentHeight == height - bar)
            _ = window
        }
    }
}
