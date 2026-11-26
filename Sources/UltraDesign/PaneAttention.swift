import AppKit
import Observation

/// Whether a pane has the user's attention: the keyboard is in it, or the pointer is over it.
///
/// Here, at the bottom of the targets, because the two sides of it cannot see each other.
/// The pane container (`UltraCanvas`) is what knows — it wears the focus ring and its
/// bounds are the pane — and a tile's footer (`UltraTiles`) is what asks, for
/// `Preferences.footersOnDemand`. Neither imports the other; both import this.
@MainActor
@Observable
public final class PaneAttention {
    public var isFocused = false
    public var isHovered = false

    /// The pane is in use: focused, or under the pointer.
    public var isHeld: Bool { isFocused || isHovered }

    public init(isFocused: Bool = false, isHovered: Bool = false) {
        self.isFocused = isFocused
        self.isHovered = isHovered
    }
}

/// A view that is a pane, and can say whether it has the user's attention. Found from
/// inside the pane by walking up the view tree — see `NSView.paneAttention`.
@MainActor
public protocol PaneAttentionSource: NSView {
    var attention: PaneAttention { get }
}

public extension NSView {
    /// The attention of the pane this view sits in, or nil outside a pane: a preview, a
    /// test's bare hosting view, the settings window.
    var paneAttention: PaneAttention? {
        var view: NSView? = self
        while let current = view {
            if let source = current as? any PaneAttentionSource { return source.attention }
            view = current.superview
        }
        return nil
    }
}
