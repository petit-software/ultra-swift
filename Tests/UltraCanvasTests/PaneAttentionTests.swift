import Testing
import AppKit
import UltraDesign
import UltraLayout
@testable import UltraCanvas

/// A pane says whether it is in use, and what is inside it can find that out: the tiles'
/// footers read it for `Preferences.footersOnDemand`.
@Suite("Pane attention")
@MainActor
struct PaneAttentionTests {

    private func pane(content: NSView) -> PaneContainerView {
        let actions = PaneActions(split: { _, _ in }, close: { _ in }, focus: { _ in })
        return PaneContainerView(paneID: LayoutTree.fixturePane(1),
                                 descriptor: PaneDescriptor(title: "git", subtitle: nil),
                                 kind: .git, content: content, actions: actions)
    }

    @Test("focus is reported as it changes")
    func followsFocus() {
        let container = pane(content: NSView())
        #expect(!container.attention.isHeld)
        container.isFocused = true
        #expect(container.attention.isFocused)
        #expect(container.attention.isHeld)
        container.isFocused = false
        #expect(!container.attention.isHeld)
    }

    @Test("a view inside the pane's content finds the pane's attention")
    func foundFromInside() {
        let content = NSView()
        let inner = NSView()
        content.addSubview(inner)
        let container = pane(content: content)
        #expect(inner.paneAttention === container.attention)
        #expect(NSView().paneAttention == nil)
    }

    @Test("a pane taken out of its window is no longer under the pointer")
    func hoverEndsWithTheWindow() {
        let container = pane(content: NSView())
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView?.addSubview(container)
        container.attention.isHovered = true
        container.removeFromSuperview()
        #expect(!container.attention.isHovered)
    }
}
