import AppKit
import SwiftUI
import UltraCore
import UltraDesign
import UltraLayout

/// What a pane's chrome can do. Every one of these is also a menu command with a key
/// equivalent — a pointer affordance without a keyboard equivalent is a bug, see the
/// `keyboard-first` skill.
/// One entry in the "turn this pane into…" menu.
public struct PaneKindChoice: Identifiable, Sendable, Equatable {
    public let kind: PaneRecord.Kind
    public let title: String
    public let symbol: String
    public var id: PaneRecord.Kind { kind }

    public init(kind: PaneRecord.Kind, title: String, symbol: String) {
        self.kind = kind
        self.title = title
        self.symbol = symbol
    }
}

@MainActor
public final class PaneActions {
    public var split: (PaneID, UltraLayout.Edge) -> Void
    public var close: (PaneID) -> Void
    public var focus: (PaneID) -> Void
    /// Fill the canvas with this pane, or — already filling it — bring the others back.
    /// Pane ▸ Toggle Zoom (⇧⌘↩) with a pane named, set by the store like the rest.
    public var zoom: (PaneID) -> Void = { _ in }
    /// What a pane can become. Supplied by the app, because the canvas knows nothing about
    /// tile kinds — it lays out rectangles.
    public var kinds: () -> [PaneKindChoice]
    public var changeKind: (PaneID, PaneRecord.Kind) -> Void
    /// The pane's way into a window of its own, or back out of one: a title for the pane's
    /// menu and what it does. Nil when there is nowhere to go — the last pane of a window.
    /// Supplied by the store, which is the one that knows which window the pane is in.
    public var windowMove: (PaneID) -> (title: String, symbol: String, run: () -> Void)? = { _ in nil }
    /// The pane's way off the tiling to float over it, or back into it: Float Pane or Dock
    /// Pane, for the header's `…` menu. Nil where neither applies. Supplied by the store.
    public var floatMove: (PaneID) -> (title: String, symbol: String, run: () -> Void)? = { _ in nil }
    /// What letting the pane go outside its window does: opens it in a window of its own at
    /// this frame on screen. Nil where it cannot leave — the last pane of a window, or one
    /// that is in a window of its own already. Supplied by the store.
    public var tearOff: (PaneID) -> ((CGRect) -> Void)? = { _ in nil }
    /// Whether the header's band moves the WINDOW: the pane is all there is in one of its
    /// own, and the header is the only title bar that window has. Supplied by the store.
    public var movesWindow: () -> Bool = { false }
    /// Whether the pane's window is kept over every other app's, and the switch, for the
    /// `…` menu. Nil on a canvas that is not in a window of its own. Supplied by the store.
    public var windowPin: () -> (isOn: Bool, toggle: () -> Void)? = { nil }
    /// Set on a floating canvas only: its header's band MOVES the canvas, by this much
    /// from where the drag began, rather than picking the pane up to drop it elsewhere.
    /// The flag is whether the drag has ended.
    public var floatDrag: ((PaneID, CGSize, Bool) -> Void)?

    public init(split: @escaping (PaneID, UltraLayout.Edge) -> Void,
                close: @escaping (PaneID) -> Void,
                focus: @escaping (PaneID) -> Void,
                kinds: @escaping () -> [PaneKindChoice] = { [] },
                changeKind: @escaping (PaneID, PaneRecord.Kind) -> Void = { _, _ in }) {
        self.split = split
        self.close = close
        self.focus = focus
        self.kinds = kinds
        self.changeKind = changeKind
    }

    /// A fresh do-nothing set. Deliberately a factory rather than a shared instance: this
    /// is a reference type now, and a singleton would let one store's wiring leak into
    /// another's — including into previews.
    public static var inert: PaneActions {
        PaneActions(split: { _, _ in }, close: { _ in }, focus: { _ in })
    }
}

/// The focused pane's ring, as a view so it can sit above the pane's header.
@MainActor
final class PaneRingView: NSView {
    /// The tint is kept as an `NSColor` and resolved on every application, because
    /// `NSColor.cgColor` is WHERE a dynamic colour resolves — and it resolves against
    /// whatever appearance happens to be current, which outside a draw is the light one.
    /// Resolving here rather than at the call site means the ring cannot be handed a colour
    /// that was already flattened against the wrong theme.
    var tint: NSColor = .clear {
        didSet { applyTint() }
    }

    private func applyTint() {
        effectiveAppearance.performAsCurrentDrawingAppearance { [self] in
            layer?.borderColor = tint.cgColor
        }
    }

    /// The theme changed under a ring that had already flattened its colour.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTint()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        applyMetrics()
    }

    /// Re-read the ring's shape. Both numbers are settings now, so setting them once in
    /// `init` would freeze the ring at whatever the app launched with.
    func applyMetrics(paneRadius: CGFloat = Token.Space.paneRadius) {
        layer?.borderWidth = Token.Space.focusRingWidth
        // Concentric with the pane: the radius follows the inset, or the ring bulges at the
        // corners against the rounding it is meant to trace.
        layer?.cornerRadius = max(0, paneRadius - Token.Space.focusRingInset)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Decorative. It covers the header, so taking clicks would make the title bar dead.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A plain top-left-origin container.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// What a pane is, for chrome purposes. From M2 this is filled from the real tile.
public struct PaneDescriptor: Sendable, Equatable {
    public var icon: String
    public var title: String
    public var subtitle: String?

    public init(icon: String = "apple.terminal", title: String, subtitle: String? = nil) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
    }
}

// MARK: - Header

/// A pane's header: close in the top-left corner, then the pane's identity, then the split
/// controls on the right.
///
/// Glass, because it is the tile's navigation layer sitting above opaque content — never
/// the other way round. See docs/02-DESIGN-LANGUAGE.md.
public struct PaneHeader: View {
    /// The header's own coordinate space, so the identity control can say where it ends in
    /// terms the container's `layout()` understands.
    nonisolated static let coordinateSpace = "paneHeader"

    /// The least of the header left empty between the name and the controls: the band a
    /// pane is picked up by, and a floating one moved by. It was 4pt — a gap, not a band:
    /// a name long enough took the rest, and an agent at work names its pane at length,
    /// so the one floating pane worth moving out of the way was the one that would not.
    nonisolated static let minDragBand: CGFloat = 44

    let paneID: PaneID
    let descriptor: PaneDescriptor
    let currentKind: PaneRecord.Kind?
    let isFocused: Bool
    let canClose: Bool
    /// Whether this pane is the one filling the canvas, its siblings hidden behind it.
    var isZoomed = false
    /// Whether there is anything to zoom over: false on a canvas of one pane.
    var canZoom = false
    let actions: PaneActions
    /// Whether the close and split controls are drawn. Off for a pane visiting the Agents
    /// overview: its grid cannot be split, and its close is on the strip above the header,
    /// where the wrapper's own controls live.
    var showsControls = true
    /// Room kept clear at the head of the header, for what the window draws over this
    /// pane's corner: the traffic lights and the sidebar's button, on the pane in the
    /// window's top-left corner while the sidebar is hidden.
    var leadingInset: CGFloat = 0
    /// Where the identity control's trailing edge landed, in header coordinates. The drag
    /// handle is an AppKit view laid out by the container, and it must start after the
    /// name — the name is a control now, and a handle over it would take its clicks.
    var onIdentityTrailing: (CGFloat) -> Void = { _ in }

    @State private var isHovering = false

    /// Split and close are always present, so the affordance is discoverable rather than
    /// hidden behind a hover the user has to find. Hovering just brings them forward.
    private var controlOpacity: Double { isHovering ? 1 : (isFocused ? 0.72 : 0.4) }

    public var body: some View {
        // 2 rather than 6: the controls' plates already supply their own breathing room.
        HStack(spacing: 2) {
            // Close leads, in the corner, the way a window's does. It was in the trailing
            // cluster beside Split, where the destructive control sat one pixel from the
            // constructive ones.
            if canClose, showsControls {
                PaneHeaderButton(symbol: "xmark", help: "Close Pane (⌘W)", isDestructive: true) {
                    actions.close(paneID)
                }
                .opacity(controlOpacity)
                .fixedSize()
            }

            PaneIdentityButton(paneID: paneID, descriptor: descriptor,
                               currentKind: currentKind, isFocused: isFocused,
                               actions: actions)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .named(Self.coordinateSpace)).maxX
                } action: { onIdentityTrailing($0) }

            // The name gives before this does. A little over the band: the handle is laid
            // out a couple of points inside it.
            Spacer(minLength: Self.minDragBand + 4)

            // The split controls never move and never collapse as the pane narrows: they
            // are fixed-size, so the identity control is the only thing that gives, and it
            // gives by trimming its name.
            HStack(spacing: 1) {
                // Zoomed, the way back is a button of its own, leading the cluster and in
                // the ink at full strength: every other pane is hidden, and this is the
                // mark that says so. Only then — at rest zoom is in the `…` menu, where a
                // second control for it was the same verb twice in the strip with the
                // least room. Pane ▸ Zoom Pane (⇧⌘↩) is the same switch.
                if isZoomed {
                    PaneHeaderButton(symbol: "arrow.down.right.and.arrow.up.left",
                                     help: "Zoom Out — Restore Panes (⇧⌘↩)",
                                     tint: Token.Colour.accentInk) {
                        actions.zoom(paneID)
                    }
                    .accessibilityLabel("Zoom out")
                }
                if showsControls {
                    PaneHeaderButton(symbol: "square.split.2x1", help: "Split Right (⌘D)") {
                        actions.split(paneID, .right)
                    }
                    .opacity(controlOpacity)
                    PaneHeaderButton(symbol: "square.split.1x2", help: "Split Down (⇧⌘D)") {
                        actions.split(paneID, .bottom)
                    }
                    .opacity(controlOpacity)
                }
                // Last, at the far end, on every pane: how it sits on the canvas — filling
                // it, floating over it, or in a window of its own. Each is a Pane menu
                // command first; this is their pointer path.
                ChromeMenuButton(symbol: "ellipsis", help: "Pane Options",
                                 entries: placementEntries)
                    .opacity(controlOpacity)
            }
            .fixedSize()
        }
        // 4, not 10: the leading control wears the standard 28-wide hover plate, which
        // carries ~6.5pt of slack either side of the glyph. Padding the header as if the
        // glyph were bare would indent it past everything below it.
        .padding(.leading, 4 + leadingInset)
        .padding(.trailing, 5)
        .frame(height: Token.Space.tileHeaderHeight)
        .frame(maxWidth: .infinity)
        .coordinateSpace(.named(Self.coordinateSpace))
        // No background at all, and nothing behind it either. The header's band is the
        // pane's own glass — the content is laid out below it, so there is nothing to hide
        // and nothing to blur. Anything drawn here would be a second surface inside the
        // pane, which is exactly what the header must not read as.
        .onHover { isHovering = $0 }
        // Click-to-focus sits BEHIND the controls rather than on the whole header. On the
        // header itself it consumed the tap before the icon's menu ever saw it: the pane
        // took focus and the menu silently never opened.
        .background {
            Color.clear
                .contentShape(.rect)
                .onTapGesture { actions.focus(paneID) }
        }
        // No container of its own. `.accessibilityElement(children: .contain)` was here and
        // did two unhelpful things: it repeated the pane's title one level in, and it added
        // a group between the pane and its buttons. The buttons carry their own labels and
        // are more use reached directly.
    }
}

extension PaneHeader {
    /// The `…` menu: zoom, float or dock, and the move to a window or back.
    func placementEntries() -> [ChromeMenuEntry] {
        var entries: [ChromeMenuEntry] = [
            .item(title: isZoomed ? "Restore Panes" : "Zoom Pane",
                  symbol: isZoomed ? "arrow.down.right.and.arrow.up.left"
                                   : "arrow.up.left.and.arrow.down.right",
                  isEnabled: canZoom) { actions.zoom(paneID) },
        ]
        if let float = actions.floatMove(paneID) {
            entries.append(.item(title: float.title, symbol: float.symbol, action: float.run))
        }
        if let move = actions.windowMove(paneID) {
            entries.append(.item(title: move.title, symbol: move.symbol, action: move.run))
        }
        if let pin = actions.windowPin() {
            entries.append(.item(title: "Keep Window on Top", symbol: "pin", isOn: pin.isOn,
                                 action: pin.toggle))
        }
        return entries
    }
}

/// A control in a pane header. The chrome itself lives in `ChromeIconButton`, shared with
/// tile footers so the two ends of a tile cannot drift apart again.
struct PaneHeaderButton: View {
    let symbol: String
    let help: String
    var isDestructive = false
    var isEnabled = true
    var tint: Color?
    let action: () -> Void

    var body: some View {
        ChromeIconButton(symbol: symbol, help: help,
                         isDestructive: isDestructive, isEnabled: isEnabled,
                         tint: tint, action: action)
    }
}

/// The pasteboard type a dragged pane travels as.
///
/// A UUID string rather than an archived pane: the pane itself never moves between processes,
/// and a drop only needs to name which one was picked up. Anything richer would be state that
/// can disagree with the tree by the time it lands.
public enum PaneDragType {
    public static let identifier = "com.ultra.pane"
    public static var pasteboard: NSPasteboard.PasteboardType { .init(identifier) }
}

// MARK: - Kind menu

/// The pane's identity — its name — and the "turn this pane into…" control, as one thing.
///
/// The icon alone was the control before, and the name beside it was inert, which meant
/// the biggest target in the header did nothing while the smallest opened a menu. The
/// identity is what says what the pane is, so all of it is what people press to change
/// what the pane is: one hover plate, one click, one menu.
///
/// No icon any more. The name already says what the pane is — "Todo", "Git", a path for
/// a shell — so a glyph beside it was the same fact twice, in the one strip of a pane
/// that has the least room. The kind's symbol still appears where it earns its place:
/// beside each entry in the menu this control opens.
///
/// Falls back to a plain label when the app supplied no kinds — an empty `NSMenu` declines
/// to open, and a control that does nothing is worse than a label.
struct PaneIdentityButton: View {
    let paneID: PaneID
    let descriptor: PaneDescriptor
    let currentKind: PaneRecord.Kind?
    let isFocused: Bool
    let actions: PaneActions

    var body: some View {
        if actions.kinds().isEmpty {
            label(isHovering: false)
        } else {
            // Every kind is also reachable from the palette; the tooltip teaches that
            // rather than pretending this pointer affordance is the only way in.
            ChromeMenuTrigger(help: "Change Pane Type (\u{2318}K)",
                              entries: entries) { hovering in
                label(isHovering: hovering)
            }
        }
    }

    private func entries() -> [ChromeMenuEntry] {
        var entries = kindEntries()
        if let move = actions.windowMove(paneID) {
            entries.append(.separator)
            entries.append(.item(title: move.title, symbol: move.symbol, action: move.run))
        }
        return entries
    }

    private func kindEntries() -> [ChromeMenuEntry] {
        actions.kinds().map { choice in
            // The pane's current kind is ticked and cannot be re-chosen: converting a pane
            // into what it already is would tear down a live tile to rebuild the same thing.
            .item(title: choice.title, symbol: choice.symbol,
                  isOn: choice.kind == currentKind,
                  isEnabled: choice.kind != currentKind) {
                actions.changeKind(paneID, choice.kind)
            }
        }
    }

    /// The name, with one plate under it on hover.
    private func label(isHovering: Bool) -> some View {
        name
            // One line, trimmed from the tail. The name never wraps, never drops out
            // and never pushes the split controls: as the pane narrows the subtitle
            // goes first, then the title, one character at a time with an ellipsis.
            .lineLimit(1)
            .truncationMode(.tail)
            // The same 8 either side, so the plate is a capsule around the words rather
            // than a box that used to have a glyph in its left half.
            .padding(.horizontal, 8)
            .frame(height: ChromeIconLabel.height)
            .contentShape(.rect)
            .background {
                if isHovering {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Token.Colour.label.opacity(0.10))
                }
            }
    }

    /// Title and subtitle as ONE run of text rather than two views, so tail truncation
    /// eats the subtitle before it touches the title — and a subtitle that has been trimmed
    /// to nothing simply is nothing, rather than a lone "…" beside an intact name.
    private var name: Text {
        let title = Text(descriptor.title)
            .font(Token.Type_.tileTitle)
            .foregroundStyle(isFocused ? Token.Colour.label : Token.Colour.secondaryLabel)
        guard let subtitle = descriptor.subtitle else { return title }
        let detail = Text(subtitle)
            .font(Token.Type_.tileSubtitle)
            .foregroundStyle(Token.Colour.tertiaryLabel)
        return Text("\(title)  \(detail)")
    }
}

// MARK: - Container

/// Wraps every pane's content in the tile chrome: rounded clip, header, focus border.
///
/// The content view inside is created once and never replaced, so from M2 the SwiftTerm
/// view and its PTY live here untouched through every split, resize, and close of a sibling.
@MainActor
public final class PaneContainerView: NSView, PaneAttentionSource {
    public let content: NSView
    public let paneID: PaneID
    /// The pane's surface: real Liquid Glass, rounded, with the tile's content inside it.
    /// The container itself stays unclipped so it can cast a shadow.
    private let glass = NSGlassEffectView()
    /// The surface with the glass turned off: the desktop behind the window, blurred, with
    /// no lens. See `mountSurface`.
    private let frost = NSVisualEffectView()

    /// The focused pane's ring.
    ///
    /// A VIEW above everything else, not a layer inside the clip. Inside, the header is a
    /// subview of the same clip and therefore draws over it, so the ring vanished along the
    /// whole title band — a three-sided ring, which reads as a rendering fault rather than
    /// as focus.
    ///
    /// Flush with the pane's edge. It was inset while the ring read at full strength
    /// whatever alpha it carried — see `Token.Space.focusRingInset` for why that is no
    /// longer needed, and what it cost.
    private let ring = PaneRingView()
    private let clip = FlippedView()
    /// The compact grid's hairline round the pane, as a path rather than the layer's
    /// border: a border is four sides or none, and a cell against the window's top or
    /// bottom edge leaves that side off (`openEdges`).
    private let hairline = CAShapeLayer()
    private let header: NSHostingView<PaneHeader>
    /// The strip a visiting pane wears above its header, saying where it is from. Built
    /// when a strip is first set, dropped when it is cleared.
    private var stripHost: NSHostingView<VisitStripView>?
    /// The strip's empty band, as the strip measured it: a visitor is picked up by its
    /// wrapper as readily as by its own header, and on the overview that is how panes
    /// trade places.
    private var stripGap: ClosedRange<CGFloat> = 0...0
    private lazy var stripDragHandle = PaneDragHandleView(paneID: paneID) { [weak self] in
        self?.paneSnapshot(leaving: $0)
    }
    private var descriptor: PaneDescriptor
    /// The app's look, watched so a pinned pane can repaint when it flips. A pane with a
    /// pinned appearance is not told — its own effective appearance did not change — and
    /// whether it needs a sheet of its own depends on the window around it.
    private var appAppearanceObservation: NSKeyValueObservation?
    /// What this pane currently is, so its own kind is not offered as a change.
    private var kind: PaneRecord.Kind?
    private var actions: PaneActions

    /// Hand the pane to another store's verbs: it has moved to a canvas in another window,
    /// and its header's Split and Close must act there rather than on the one it left.
    func rewire(to actions: PaneActions) {
        guard actions !== self.actions else { return }
        self.actions = actions
        rebuildHeader()
    }

    public var isFocused: Bool = false {
        didSet {
            guard isFocused != oldValue else { return }
            attention.isFocused = isFocused
            applyBackdrop()
            refresh()
        }
    }

    /// Whether the pane is focused or under the pointer, for what is inside it to read: a
    /// tile's footer shows only then, under `Preferences.footersOnDemand`. The content
    /// finds it by walking up to this view (`NSView.paneAttention`).
    public let attention = PaneAttention()
    private var hoverArea: NSTrackingArea?

    /// The whole pane, header included, and whatever is drawn over it: a tracking area is
    /// a rectangle, not a hit test, so a web view or a terminal on top does not hide the
    /// pointer from it. Active in any app — a pane is pointed at before its window is
    /// clicked.
    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    // Only this view's own area: a subview's unhandled enter and exit climb the responder
    // chain to here too.
    public override func mouseEntered(with event: NSEvent) {
        guard event.trackingArea === hoverArea else { return super.mouseEntered(with: event) }
        attention.isHovered = true
    }

    public override func mouseExited(with event: NSEvent) {
        guard event.trackingArea === hoverArea else { return super.mouseExited(with: event) }
        attention.isHovered = false
    }

    /// The pane's surface colour, and the ONE place background opacity is painted.
    ///
    /// It used to be painted by the shell — `ShellPaneContainer` under the grid and
    /// SwiftTerm's own layer over it, which double-composited the grid against its own
    /// padding — and by nothing else at all, so the setting simply did not exist for a
    /// Todo, a file tree, a Git pane or an editor. Here it is one fill under one pane, so
    /// every pane answers to the slider and answers to it identically.
    public var theme: TerminalTheme {
        didSet { guard theme != oldValue else { return }; applyBackdrop() }
    }

    /// A look pinned to this pane alone — see `PaneRecord.appearance`. Nil follows the
    /// window.
    ///
    /// Applied as the view's `NSAppearance`, which is all it takes for the header, the glass
    /// and the tile's SwiftUI content to resolve their colours light or dark: they already
    /// follow `effectiveAppearance`. The backdrop is the one colour that does not, because it
    /// comes from the terminal theme, so it takes the preset matching the pinned look.
    public var paneAppearance: PaneRecord.Appearance? {
        didSet {
            guard paneAppearance != oldValue else { return }
            appearance = paneAppearance.flatMap { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua) }
            applyBackdrop()
            refresh()
        }
    }

    /// Inside the glass, under everything: `clip` is the glass's content view, so its own
    /// background sits above the material and below the pane's content.
    ///
    /// A pane pinned LIGHT is solid white. The glass under every pane is tinted by the
    /// window behind it, and in a dark window light glass is grey — a white page framed in
    /// grey chrome, which is not what "light" was asked to mean. So a light pane paints an
    /// opaque sheet of paper, whatever the opacity setting says. A pane pinned DARK in a
    /// dark window keeps the window's own glass, which is already dark; in a light window
    /// that glass is light, and the dark theme's surface is fully transparent, so the
    /// pane came out a grey sheet with light text on it. There it paints a dark sheet,
    /// the browser's own dark under-page colour, for the same reason light paints white.
    ///
    /// With the glass turned off (`Appearance.paneGlass`) the pane is frosted: the clip sits
    /// on `frost`, which blurs what is behind it, and paints no sheet of its own
    /// — NOT the theme's background, a cold navy chosen to sit under glass at opacity zero,
    /// which painted over the blur put a blue cast on every pane. It was a solid sheet of
    /// control background once, and every pane was then the same flat grey on a window that
    /// is otherwise all material.
    ///
    /// Glass off, the wash over the blur differs with focus — in dark the focused pane
    /// takes more black, see `Appearance.frostFocusedTintDark`. Glass lets the panes differ
    /// by the lens over what is behind each; one frost is the same in every pane, and the
    /// ring alone was carrying focus. In light the wash is WHITE: the frost material is a
    /// mid grey on its own, and black over it made every pane a grey slab on a white
    /// frame. White over it is paper, and the focused pane the whitest sheet.
    ///
    /// In the plain material (`Appearance.SurfaceMaterial`) there is none of that: the pane
    /// is the colour the window is, in the pane's own look, so a pinned one is a sheet of
    /// the other colour.
    private func applyBackdrop() {
        if isSolid {
            effectiveAppearance.performAsCurrentDrawingAppearance { [self] in
                clip.layer?.backgroundColor = Token.Colour.plainSurface.cgColor
            }
            return
        }
        // A pane pinned LIGHT is a sheet of white whatever the material: a browser on a
        // white page, framed by a frosted dark wash, was a white page in a grey frame —
        // which is what the glass branch below says, and the frost branch forgot.
        if paneAppearance == .light {
            clip.layer?.backgroundColor = NSColor.white.cgColor
            return
        }
        if paneAppearance == .dark, windowIsDark == false {
            clip.layer?.backgroundColor = NSColor(white: 0.1, alpha: 1).cgColor
            return
        }
        // A cell of the compact grid has no surface: the window's shows through it.
        if isBare {
            clip.layer?.backgroundColor = NSColor.clear.cgColor
            return
        }
        guard wantsGlass else {
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let shade = switch (isDark, showsFocus) {
            case (true, true): Appearance.frostFocusedTintDark
            case (true, false): Appearance.frostUnfocusedTintDark
            case (false, true): Appearance.frostFocusedTintLight
            case (false, false): Appearance.frostUnfocusedTintLight
            }
            let wash: NSColor = isDark ? .black : .white
            clip.layer?.backgroundColor = wash.withAlphaComponent(shade).cgColor
            return
        }
        let colour: NSColor = switch paneAppearance {
        case .light: .white
        case .dark: NSColor(TerminalTheme.dark.background)
            .withAlphaComponent(theme.backgroundOpacity)
        case nil: NSColor(theme.background).withAlphaComponent(theme.backgroundOpacity)
        }
        clip.layer?.backgroundColor = colour.cgColor
    }

    /// The look of the window the pane sits in — not the pane's own, which a pin overrides.
    /// Nil before the pane is in a window: there is nothing yet to stand apart from, and
    /// `viewDidMoveToWindow` asks again.
    private var windowIsDark: Bool? {
        window.map { $0.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // No exit is sent to a view taken out from under the pointer, and one put back
        // under it is told by its new tracking area.
        attention.isHovered = false
        // Built before it had a window, the backdrop was chosen against the app's look.
        applyBackdrop()
    }

    /// Whether the pane is floating over the tiling (`LayoutStore.floatPane`). A floating
    /// pane is Liquid Glass whatever Settings ▸ Appearance says for the tiled ones: frost
    /// blurs the WINDOW's surface, which is right for a pane lying on it and wrong for
    /// one lying on other panes — glass is the material for what floats above content.
    public var floatsOnGlass = false {
        didSet { guard floatsOnGlass != oldValue else { return }; applyAppearance() }
    }

    private var wantsGlass: Bool { Appearance.paneGlass || floatsOnGlass }

    /// A cell of the compact grid (`Appearance.GridMode`): no glass and no frost under
    /// the pane, square corners, no lift, and a hairline round it — every pane the same,
    /// on the window's one surface. Never a floating pane, which lies over the grid, not
    /// in it.
    private var isBare: Bool { Appearance.compact && !floatsOnGlass }

    /// A pane in the plain material: one solid colour, a floating pane too. A compact cell
    /// is not one — it has no surface, and the window's behind it is already the colour.
    private var isSolid: Bool { Appearance.plain && !isBare }

    /// Whether a hairline is drawn round the pane: where nothing else parts it from the
    /// one beside it. Not round a surface that is not a pane — see `isPlain`.
    private var wearsHairline: Bool { isBare || (isSolid && !isPlain) }

    /// The corners this pane is drawn with.
    private var cornerRadius: CGFloat { isBare ? 0 : Token.Space.paneRadius }

    /// What `clip` is mounted in. Read off the views, not remembered: `init` puts the
    /// clip in the glass by hand.
    private enum Mount { case glass, frost, bare }
    private var mount: Mount? {
        if glass.contentView === clip { return .glass }
        if clip.superview === frost { return .frost }
        if clip.superview === self { return .bare }
        return nil
    }

    /// The pane's surface: the clip inside the glass, or — glass off — the clip on `frost`,
    /// a behind-window blur in the glass's place. Re-mounted only when the setting has
    /// changed since the last look, since moving a view with a live terminal in it is not
    /// free.
    ///
    /// Within-window by default: a pane blurs the window's own smoked surface behind it
    /// rather than the desktop, so a busy wallpaper does not come through every pane
    /// (`Appearance.frostSource`). It follows the window's active state, as that surface
    /// does: an inactive window goes flat all at once, panes included. All of it, and the
    /// material, are `Appearance.frost…` settings, applied in `applyAppearance`.
    private func mountSurface() {
        let wanted: Mount = isBare || isSolid ? .bare : wantsGlass ? .glass : .frost
        glass.isHidden = wanted != .glass
        frost.isHidden = wanted != .frost
        guard wanted != mount else { return }
        if mount == .glass { glass.contentView = nil }
        switch wanted {
        case .glass: glass.contentView = clip
        case .frost: frost.addSubview(clip)
        // On the pane itself, with nothing under it — and under the ring.
        case .bare:
            if ring.superview === self {
                addSubview(clip, positioned: .below, relativeTo: ring)
            } else {
                addSubview(clip)
            }
        }
        applyBackdrop()
    }

    /// Every look setting a pane draws with, in one re-runnable place.
    ///
    /// The corner radius, the shadow and the glass itself were all set once in `init` back
    /// when they were constants. They are settings now, and a setting that only applies to
    /// panes opened afterwards is the exact bug the theme had.
    ///
    /// The three glass properties are assigned unconditionally but read cheaply; the
    /// shadow's opacity is left to `applyLayerState`, which also knows about focus.
    private func applyAppearance() {
        mountSurface()
        let radius = cornerRadius
        hairline.isHidden = !wearsHairline
        hairline.lineWidth = Appearance.compactHairline
        clip.layer?.cornerRadius = radius
        frost.layer?.cornerRadius = radius
        frost.material = Appearance.frostMaterial.material
        frost.blendingMode = Appearance.frostSource.blending
        frost.state = Appearance.frostAlwaysActive ? .active : .followsWindowActiveState
        applyBackdrop()
        glass.cornerRadius = radius
        // A floating pane is the regular glass whatever the setting: the clear one is
        // made to sit ON the window's surface, and over other panes it is hardly there.
        glass.style = floatsOnGlass ? .regular : Appearance.glassStyle.style
        // Resolved inside the view's appearance: the accent can be System Accent, which is
        // dynamic, and `tintColor` is handed a resolved colour rather than a promise.
        effectiveAppearance.performAsCurrentDrawingAppearance { [self] in
            glass.tintColor = switch Appearance.glassTint {
            case .off: nil
            case .accent: Token.Colour.accent.nsColor
                .withAlphaComponent(Appearance.glassTintStrength)
            }
        }
        layer?.shadowRadius = Token.Space.paneShadowRadius
        ring.applyMetrics(paneRadius: radius)
        updateHairline()
        needsLayout = true
    }


    /// The close control disappears when a pane is the last one — there is nothing to
    /// close back to.
    public var canClose: Bool = true {
        didSet { guard canClose != oldValue else { return }; refresh() }
    }

    /// Whether this pane is filling the canvas — see `LayoutTree.zoomed`. The header's
    /// zoom control reads it, and nothing else does: the frame comes from the layout.
    public var isZoomed = false {
        didSet { guard isZoomed != oldValue else { return }; rebuildHeader(); needsLayout = true }
    }

    /// A side of the pane that lies along the window's own edge.
    public struct Edges: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let top = Edges(rawValue: 1)
        public static let bottom = Edges(rawValue: 2)
    }

    /// The sides of a compact cell that get no hairline: the window's edge is already
    /// the line there, and a second one a hair inside it reads as a frame round the
    /// canvas. The canvas sets it as it lays the panes out.
    public var openEdges: Edges = [] {
        didSet { guard openEdges != oldValue else { return }; updateHairline() }
    }

    /// The hairline's sides, as they stand: the left and right always, the top and the
    /// bottom unless open. Each line lies half its width inside the pane's bounds.
    private func updateHairline() {
        let width = Appearance.compactHairline
        let box = clip.bounds.insetBy(dx: width / 2, dy: width / 2)
        // Round a pane with corners of its own it is one line all the way; the sides are
        // drawn one by one only where cells meet.
        guard isBare else {
            let radius = min(cornerRadius, box.width / 2, box.height / 2)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hairline.frame = clip.bounds
            hairline.path = box.isEmpty ? nil
                : CGPath(roundedRect: box, cornerWidth: max(0, radius), cornerHeight: max(0, radius),
                         transform: nil)
            CATransaction.commit()
            return
        }
        let path = CGMutablePath()
        // `clip` is flipped: its top is `minY`.
        path.move(to: CGPoint(x: clip.bounds.minX, y: box.minY))
        if openEdges.contains(.top) {
            path.move(to: CGPoint(x: clip.bounds.maxX, y: box.minY))
        } else {
            path.addLine(to: CGPoint(x: clip.bounds.maxX, y: box.minY))
        }
        path.move(to: CGPoint(x: clip.bounds.minX, y: box.maxY))
        if !openEdges.contains(.bottom) {
            path.addLine(to: CGPoint(x: clip.bounds.maxX, y: box.maxY))
        }
        path.move(to: CGPoint(x: box.minX, y: clip.bounds.minY))
        path.addLine(to: CGPoint(x: box.minX, y: clip.bounds.maxY))
        path.move(to: CGPoint(x: box.maxX, y: clip.bounds.minY))
        path.addLine(to: CGPoint(x: box.maxX, y: clip.bounds.maxY))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hairline.frame = clip.bounds
        hairline.path = path
        CATransaction.commit()
    }

    /// The hairline's path. Test seam: which sides are drawn is the whole of it.
    public var hairlinePathForTesting: CGPath? { hairline.isHidden ? nil : hairline.path }

    /// Room kept clear at the head of the header — see `PaneHeader.leadingInset`. The
    /// canvas sets it on the pane under the window's traffic lights.
    public var headerLeadingInset: CGFloat = 0 {
        didSet {
            guard headerLeadingInset != oldValue else { return }
            rebuildHeader()
            needsLayout = true
        }
    }

    /// Whether the canvas has other panes to zoom over.
    public var canZoom = false {
        didSet { guard canZoom != oldValue else { return }; rebuildHeader() }
    }

    /// A surface that is not a pane: no header, no ring, no drag handle, no lift. What
    /// the Agents overview shows when it has no panes to show — a note on the canvas's
    /// own material, which a pane's chrome round it would make look like a pane with
    /// nothing in it.
    public var isPlain = false {
        didSet {
            guard isPlain != oldValue else { return }
            header.isHidden = isPlain
            dragHandle.isHidden = isPlain
            applyBackdrop()
            refresh()
        }
    }

    /// Whether the pane wears focus: the ring, the lift, and glass off, the deeper wash.
    /// Never for a plain surface. The overview's note is the only pane on its canvas and
    /// so always the focused one — and it took the focused pane's darker frost, a
    /// surface a shade off every unfocused pane in a project with nothing to be focused
    /// on. A note wears the material a pane at rest does.
    private var showsFocus: Bool { isFocused && !isPlain }

    /// Which session a pane shown away from home belongs to, and the way back — worn as
    /// a strip above the pane's own header while the pane is visiting the Agents
    /// overview. Nil at home. The pane's header and controls are untouched under it.
    public var visitStrip: VisitStrip? {
        didSet {
            guard visitStrip?.key != oldValue?.key || (visitStrip == nil) != (oldValue == nil) else { return }
            let hadStrip = stripHost != nil
            rebuildStrip()
            // The pane's own header loses its controls while the strip carries them.
            if hadStrip != (stripHost != nil) { rebuildHeader() }
            updateAccessibilityLabel()
            needsLayout = true
        }
    }

    /// The strip's view from the strip and the pane's own close, built or replaced; gone
    /// when there is no strip. Re-run with the header, since the strip's X follows
    /// `canClose` the way the header's did.
    private func rebuildStrip() {
        guard let visitStrip else {
            stripHost?.removeFromSuperview()
            stripHost = nil
            stripDragHandle.removeFromSuperview()
            stripGap = 0...0
            return
        }
        let close: (() -> Void)? = canClose ? { [weak self] in
            guard let self else { return }
            actions.close(paneID)
        } : nil
        let view = VisitStripView(strip: visitStrip, close: close) { [weak self] gap in
            guard let self, gap != stripGap else { return }
            stripGap = gap
            needsLayout = true
        }
        if let stripHost {
            stripHost.rootView = view
        } else {
            let host = NSHostingView(rootView: view)
            host.focusRingType = .none
            clip.addSubview(host)
            clip.addSubview(stripDragHandle, positioned: .above, relativeTo: host)
            stripHost = host
        }
    }

    public init(paneID: PaneID, descriptor: PaneDescriptor, kind: PaneRecord.Kind?,
                content: NSView, actions: PaneActions, theme: TerminalTheme = .dark) {
        self.theme = theme
        self.kind = kind
        self.paneID = paneID
        self.descriptor = descriptor
        self.content = content
        self.actions = actions
        self.header = NSHostingView(rootView: PaneHeader(paneID: paneID, descriptor: descriptor,
                                                         currentKind: kind,
                                                         isFocused: false, canClose: true,
                                                         actions: actions))
        super.init(frame: .zero)

        // Two layers on purpose: a layer cannot both cast a shadow and clip its contents,
        // so the outer one lifts the pane off the material and the inner one rounds it.
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowOffset = CGSize(width: 0, height: 2)
        layer?.shadowColor = NSColor.black.cgColor

        clip.wantsLayer = true
        clip.layerContentsRedrawPolicy = .onSetNeedsDisplay
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds = true
        // Over everything the pane holds, as the layer's own border was.
        hairline.fillColor = nil
        hairline.zPosition = 1000
        hairline.isHidden = true
        clip.layer?.addSublayer(hairline)

        ring.isHidden = true

        frost.wantsLayer = true
        frost.layer?.cornerCurve = .continuous
        frost.layer?.masksToBounds = true
        frost.isHidden = true

        // The tile's content lives INSIDE the glass, which is what `NSGlassEffectView`
        // expects — the material is the pane's surface, not a layer stacked behind it.
        glass.contentView = clip

        applyBackdrop()
        applyAppearance()
        appAppearanceObservation = NSApp?.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.applyBackdrop() }
        }

        header.focusRingType = .none
        addSubview(glass)
        addSubview(frost)
        clip.addSubview(content)
        clip.addSubview(header)
        clip.addSubview(dragHandle)
        addSubview(ring, positioned: .above, relativeTo: nil)
        refresh()

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        updateAccessibilityLabel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    public override var isFlipped: Bool { true }

    /// Clicking ANYWHERE in a pane selects it, not just its header.
    ///
    /// `hitTest` is consulted during event dispatch, so gating on the current event narrows
    /// this to a real click rather than the cursor-rect and tracking passes that also call
    /// it. The event itself is passed through untouched, so the terminal still receives the
    /// click and text selection keeps working.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit != nil, !isFocused, NSApp.currentEvent?.type == .leftMouseDown {
            // Deferred: `hitTest` runs INSIDE event dispatch, and focusing writes to the
            // observable store, which drives a layout pass. Re-entering layout while the
            // window is still deciding which view got the click is how views get pulled out
            // from under an in-flight event.
            let id = paneID
            let focus = actions.focus
            DispatchQueue.main.async { focus(id) }
        }
        return hit
    }

    /// The band of the header you can pick the pane up by. Between the identity control on
    /// the left and the split cluster on the right, so all three keep their own gestures.
    private lazy var dragHandle: PaneDragHandleView = {
        let handle = PaneDragHandleView(paneID: paneID) { [weak self] in
            self?.paneSnapshot(leaving: $0)
        }
        handle.movesWindow = { [weak self] in self?.actions.movesWindow() ?? false }
        handle.tearOff = { [weak self] in
            guard let self, let open = actions.tearOff(paneID) else { return nil }
            let size = bounds.size
            return { point in
                let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
                guard let visible = screen?.visibleFrame else { return }
                open(LayoutStore.tornOffFrame(pane: size, at: point, visible: visible))
            }
        }
        // On a floating canvas the band moves the canvas instead.
        handle.floatDrag = { [weak self] in
            guard let self, let drag = actions.floatDrag else { return nil }
            let id = paneID
            return { drag(id, $0, $1) }
        }
        return handle
    }()

    /// A click on the handle that never became a drag is still a click on the header.
    func focusFromHandle() { actions.focus(paneID) }

    /// What the drag carries: a plain card of the pane's colour with rounded corners, one
    /// size whatever the pane's. No picture of the pane on it.
    ///
    /// It was a snapshot of the pane, and a pane's surface is not in a snapshot: glass
    /// and frost are materials the window server draws, and a cell of the compact grid
    /// has no surface at all. The pane under the pointer was its text on nothing, over
    /// whatever it was dragged across. The card says what is being moved by where it was
    /// picked up from; the drop target says where it goes.
    ///
    /// Outside the window — `leaving` — it wears the new-window symbol a project dragged
    /// off the sidebar does: letting go there opens one.
    private func paneSnapshot(leaving: Bool) -> NSImage? {
        let backdrop = dragBackdrop
        let dark = backdrop.brightnessComponent < 0.5
        let symbol = !leaving ? nil : NSImage(
            systemSymbolName: "macwindow.badge.plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 34, weight: .regular)
                .applying(.init(paletteColors: [(dark ? NSColor.white : .black)
                    .withAlphaComponent(0.6)])))
        let radius = Token.Space.paneRadius
        return NSImage(size: Self.dragImageSize, flipped: false) { rect in
            backdrop.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            if let symbol {
                symbol.draw(in: CGRect(x: rect.midX - symbol.size.width / 2,
                                       y: rect.midY - symbol.size.height / 2,
                                       width: symbol.size.width, height: symbol.size.height))
            }
            return true
        }
    }

    /// The size of the card carried under the pointer.
    private static let dragImageSize = CGSize(width: 280, height: 160)

    /// The colour a dragged pane is carried on: what its surface reads as, with no
    /// transparency left in it. A pinned pane's own sheet, else the theme's background —
    /// the colour glass, frost and the compact grid's window all show the pane against.
    private var dragBackdrop: NSColor {
        if Appearance.plain {
            return effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
                : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        }
        let colour: NSColor = switch paneAppearance {
        case .light: .white
        case .dark: NSColor(TerminalTheme.dark.background)
        case nil: NSColor(theme.background)
        }
        return (colour.usingColorSpace(.sRGB) ?? colour).withAlphaComponent(1)
    }

    private func refresh() {
        rebuildHeader()
        rebuildStrip()
        applyAppearance()
        applyLayerState()
    }

    /// Replace the header's SwiftUI root.
    ///
    /// Deliberately NOT called from `updateLayer`. AppKit calls that on every redraw, and
    /// assigning `rootView` makes SwiftUI lay out again, which can ask for another redraw —
    /// a loop AppKit reports as "AttributeGraph: cycle detected" and which leaves controls
    /// in the header unable to respond, the menu included.
    private func rebuildHeader() {
        header.rootView = PaneHeader(paneID: paneID, descriptor: descriptor, currentKind: kind,
                                     isFocused: isFocused, canClose: canClose,
                                     isZoomed: isZoomed, canZoom: canZoom, actions: actions,
                                     showsControls: visitStrip == nil,
                                     leadingInset: headerLeadingInset,
                                     onIdentityTrailing: { [weak self] in
                                         self?.noteIdentityTrailing($0)
                                     })
    }

    /// Where the header's identity control ends, so the drag handle can start after it.
    ///
    /// A guess until the header has laid out once: close plus a short name. The header
    /// reports the real number on its first layout and on every rename after.
    private var identityTrailing: CGFloat = 72

    private func noteIdentityTrailing(_ x: CGFloat) {
        guard x != identityTrailing else { return }
        identityTrailing = x
        needsLayout = true
    }

    /// Colours that live on layers. Cheap, idempotent, and safe to re-run on every redraw.
    private func applyLayerState() {
        // Handed the accent as an `NSColor`, still dynamic: `PaneRingView` resolves it
        // against its OWN appearance, which is the only one that can be right for it.
        ring.tint = Token.Colour.focusBorder.nsColor
        // No ring in the compact grid: its cells are all drawn alike, and the focused one
        // is told by its header — the name at full strength, the controls brought up.
        ring.isHidden = !showsFocus || isBare
        // Colour never carries a signal alone here: the focused pane also lifts, which is
        // what keeps focus legible for anyone who cannot separate the accent from grey.
        // A cell of the compact grid does not lift: there is nothing under it to lift off.
        layer?.shadowOpacity = isBare ? 0 : showsFocus
            ? Token.Space.paneShadowOpacity * 1.6
            : Token.Space.paneShadowOpacity
        NotificationCenter.default.post(name: PaneShadowSpill.changed, object: self)
        // Its hairline, resolved here for the reason the ring's tint is.
        effectiveAppearance.performAsCurrentDrawingAppearance { [self] in
            hairline.strokeColor = NSColor.separatorColor.cgColor
        }
    }

    /// What this pane's header was handed. Test seam: an empty kind list renders a menu
    /// that simply never opens, with no error anywhere.
    public var headerActionsForTesting: PaneActions { actions }

    /// What the pane is actually painting. Test seam: the opacity setting is only real if
    /// it is on the layer, and every pane's layer, not merely in the theme value.
    public var backdropColourForTesting: CGColor? { clip.layer?.backgroundColor }

    /// Where the header said its identity control ends. Test seam: the name is a control,
    /// and the number that keeps the drag handle off it has to be the measured one.
    public var identityTrailingForTesting: CGFloat { identityTrailing }

    /// The band a drag can start in. Test seam: a handle laid over the name would take the
    /// name's clicks, and nothing else in the layout would notice.
    public var dragHandleFrameForTesting: CGRect { dragHandle.frame }

    /// Where this pane sits in reading order, 1-based, or nil before layout has said.
    ///
    /// Announced because it is also the number that FOCUSES the pane: ⌘1…⌘9 count in the
    /// same order. Without it three shells in one directory announce identically and the
    /// only way to tell them apart is to move focus and listen for what changed.
    var accessibilityOrdinal: Int? {
        didSet { guard accessibilityOrdinal != oldValue else { return }; updateAccessibilityLabel() }
    }

    /// "2. Shell — ultra-swift" rather than "~/Repo/Ultra" three times over.
    ///
    /// The KIND leads because it is what distinguishes a pane from its neighbours far more
    /// often than the path does — a workspace is usually one directory and several kinds.
    private func updateAccessibilityLabel() {
        var parts: [String] = []
        if let accessibilityOrdinal { parts.append("\(accessibilityOrdinal).") }
        if let visitStrip { parts.append("\(visitStrip.title),") }
        if let kind { parts.append(Self.name(of: kind)) }
        // A tile whose title merely repeats its kind — "Todo", "Ports" — says it once.
        if !descriptor.title.isEmpty,
           kind.map({ Self.name(of: $0).caseInsensitiveCompare(descriptor.title) != .orderedSame })
            ?? true {
            parts.append("— \(descriptor.title)")
        }
        setAccessibilityLabel(parts.joined(separator: " "))
    }

    /// Spoken names for the kinds. Deliberately NOT the raw case names: "fileTree" is read
    /// aloud as one word and lands somewhere between "filetree" and a spelling.
    private static func name(of kind: PaneRecord.Kind) -> String {
        switch kind {
        case .shell: "Shell"
        case .agent: "Agent"
        case .fileTree: "File Tree"
        case .editor: "Editor"
        case .todo: "Todo"
        case .ports: "Ports"
        case .resources: "Resources"
        case .git: "Git"
        case .context: "Context"
        case .chat: "Chat"
        case .browser: "Browser"
        case .simulator: "Simulator"
        case .ultra: "Ultra"
        case .placeholder: "Pane"
        }
    }

    /// Re-read the accent and repaint. See `PaneSurfaceStore.refreshChrome`.
    public func refreshChrome() {
        // The backdrop too: a pinned pane's sheet depends on the window's look, and the
        // app's appearance setting is one of the writes that lands here.
        applyBackdrop()
        refresh()
    }

    /// Follow System flipped, or the app repinned itself. Layer colours were resolved once
    /// against the old appearance and will not re-resolve on their own.
    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLayerState()
        // How dark the glass-off wash is depends on the appearance, and is chosen here.
        applyBackdrop()
    }

    /// A shell renames its own pane as it runs — a new cwd, a new foreground process.
    public func update(descriptor: PaneDescriptor) {
        guard descriptor != self.descriptor else { return }
        self.descriptor = descriptor
        updateAccessibilityLabel()
        refresh()
    }

    public override func layout() {
        super.layout()
        // Frames are assigned with implicit animation off — a pane must never lag the
        // cursor during a divider drag.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glass.frame = bounds
        frost.frame = bounds
        clip.frame = bounds
        updateHairline()
        let inset = Token.Space.focusRingInset
        ring.frame = bounds.insetBy(dx: inset, dy: inset)
        layer?.shadowPath = CGPath(roundedRect: bounds,
                                   cornerWidth: cornerRadius,
                                   cornerHeight: cornerRadius,
                                   transform: nil)
        NotificationCenter.default.post(name: PaneShadowSpill.changed, object: self)
        let headerHeight = isPlain ? 0 : Token.Space.tileHeaderHeight
        // A visiting pane's strip sits above everything, and the rest moves down by it.
        let stripHeight = stripHost == nil ? 0 : min(headerHeight, bounds.height)
        stripHost?.frame = CGRect(x: 0, y: 0, width: bounds.width, height: stripHeight)
        if stripHost != nil {
            stripDragHandle.frame = CGRect(x: stripGap.lowerBound, y: 0,
                                           width: max(0, min(stripGap.upperBound, bounds.width)
                                                      - stripGap.lowerBound),
                                           height: stripHeight)
        }
        // A pane is header, content, footer — three elements, not one surface with chrome
        // floating on it. The content starts BELOW the header rather than running under it.
        //
        // Both of the earlier arrangements are why. Content under a see-through header meant
        // the grid scrolled up through the title; content under an OPAQUE header meant the
        // terminal theme's background painted as a slab of cold colour across the top of a
        // glass pane. With the band left to the pane's own surface there is nothing to show
        // through and no second colour: the header is a label on the pane's glass, and the
        // content simply stops where it stops.
        content.frame = CGRect(x: 0, y: min(stripHeight + headerHeight, bounds.height),
                               width: bounds.width,
                               height: max(0, bounds.height - stripHeight - headerHeight))
        header.frame = CGRect(x: 0, y: stripHeight, width: bounds.width,
                              height: min(headerHeight, max(0, bounds.height - stripHeight)))
        // Between the identity control (close, icon and name, on the left) and the split
        // cluster. Both ends are controls, and a drag that starts on one of them is a
        // misfire — and the name is a control now, so its edge is measured, not assumed.
        let leadingGutter: CGFloat = identityTrailing + 2
        let trailingGutter = Self.trailingGutter(showsSplit: visitStrip == nil, zoomed: isZoomed)
        dragHandle.frame = isPlain ? .zero
            : CGRect(x: leadingGutter, y: stripHeight,
                     width: max(0, bounds.width - leadingGutter - trailingGutter),
                     height: min(headerHeight, bounds.height))
        CATransaction.commit()
    }

    public override func updateLayer() { applyLayerState() }

    /// The width the header's trailing controls take, which the drag handle stops short
    /// of: the `…` menu, the split pair unless the pane is visiting, and the zoom-out
    /// button while the pane is zoomed. Each is a 28-wide plate, 1 apart, with the
    /// header's 5 of trailing padding and 6 of air before the first.
    static func trailingGutter(showsSplit: Bool, zoomed: Bool = false) -> CGFloat {
        let controls: CGFloat = (showsSplit ? 3 : 1) + (zoomed ? 1 : 0)
        return controls * ChromeIconLabel.width + (controls - 1) + 5 + 6
    }
}

#Preview("Pane header — zoomed", traits: .fixedLayout(width: 420, height: 40)) {
    PaneHeader(paneID: LayoutTree.fixturePane(1),
               descriptor: PaneDescriptor(title: "Ultra", subtitle: "~/Repo/Ultra"),
               currentKind: nil, isFocused: true, canClose: true,
               isZoomed: true, canZoom: true, actions: .inert)
}

#Preview("Pane header — focused", traits: .fixedLayout(width: 420, height: 40)) {
    PaneHeader(paneID: LayoutTree.fixturePane(1),
               descriptor: PaneDescriptor(title: "Ultra", subtitle: "~/Repo/Ultra"),
               currentKind: nil, isFocused: true, canClose: true, canZoom: true, actions: .inert)
}

#Preview("Pane header — unfocused", traits: .fixedLayout(width: 420, height: 40)) {
    PaneHeader(paneID: LayoutTree.fixturePane(1),
               descriptor: PaneDescriptor(title: "Ultra", subtitle: "~/Repo/Ultra"),
               currentKind: nil, isFocused: false, canClose: true, canZoom: true, actions: .inert)
}

#Preview("Pane header — last pane, no close", traits: .fixedLayout(width: 420, height: 40)) {
    PaneHeader(paneID: LayoutTree.fixturePane(1),
               descriptor: PaneDescriptor(icon: "sparkles", title: "claude", subtitle: "agent"),
               currentKind: nil, isFocused: true, canClose: false, actions: .inert)
}

#Preview("Pane header — narrow", traits: .fixedLayout(width: 190, height: 40)) {
    PaneHeader(paneID: LayoutTree.fixturePane(1),
               descriptor: PaneDescriptor(title: "Ultra", subtitle: "~/Repo/Ultra"),
               currentKind: nil, isFocused: true, canClose: true, canZoom: true, actions: .inert)
}

#Preview("Pane header — narrower than its name", traits: .fixedLayout(width: 140, height: 40)) {
    PaneHeader(paneID: LayoutTree.fixturePane(1),
               descriptor: PaneDescriptor(title: "ultra-swift-workspace", subtitle: "~/Repo/Ultra"),
               currentKind: nil, isFocused: true, canClose: true, canZoom: true, actions: .inert)
}

// MARK: - Visiting strip

/// What a visiting pane says above its header on the Agents overview: the session it
/// belongs to, the state of its agent, and the one verb — go to that project.
///
/// The status is handed in as a view: the state mapping — the turning arc, the orange
/// dot, the check — lives in the app with the sidebar's rows, and this layer knows
/// nothing of agent states. `key` is what the container compares to know the strip has
/// changed, since the status view and the action cannot be.
public struct VisitStrip {
    public var symbol: String
    public var tint: Color
    public var title: String
    /// How long the agent's state has held — "4m" — beside the status.
    public var detail: String?
    public var status: AnyView?
    public var key: String
    public var open: () -> Void

    public init(symbol: String, tint: Color, title: String, detail: String? = nil,
                status: AnyView? = nil, key: String, open: @escaping () -> Void) {
        self.symbol = symbol
        self.tint = tint
        self.title = title
        self.detail = detail
        self.status = status
        self.key = key
        self.open = open
    }
}

struct VisitStripView: View {
    let strip: VisitStrip
    /// The pane's close, moved up here from its header: the wrapper is what a visitor is
    /// handled by. Nil when the pane cannot be closed — the last pane of its canvas.
    var close: (() -> Void)? = nil
    /// Where the empty band between the name and the trailing cluster runs, in the
    /// strip's own width: the container lays its drag handle over exactly that.
    var onGap: ((ClosedRange<CGFloat>) -> Void)? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let close {
                PaneHeaderButton(symbol: "xmark", help: "Close Pane (⌘W)", isDestructive: true,
                                 action: close)
                    .fixedSize()
            }
            Image(systemName: strip.symbol)
                .font(Token.Type_.tileTitle)
                .foregroundStyle(strip.tint)
                .frame(width: 20)
            Text(strip.title)
                .font(Token.Type_.tileTitle)
                .foregroundStyle(Token.Colour.label)
                .lineLimit(1)
                .truncationMode(.tail)
            Color.clear
                .frame(minWidth: 4, maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                    let frame = proxy.frame(in: .named(Self.space))
                    return frame.minX...max(frame.minX, frame.maxX)
                } action: { onGap?($0) }
            if let detail = strip.detail {
                Text(detail)
                    .font(Token.Type_.tileSubtitle)
                    .monospacedDigit()
                    .foregroundStyle(Token.Colour.tertiaryLabel)
                    .fixedSize()
            }
            if let status = strip.status {
                status.frame(width: 16, height: 16)
            }
            // The way back: the pane goes home, its session comes on screen. The key
            // path is View ▸ Open Agent's Project (⌘↩), which the tooltip teaches.
            ChromeIconButton(symbol: "arrow.up.forward.app", help: "Open Project (⌘↩)",
                             action: strip.open)
                .fixedSize()
        }
        // 4 with the X leading, as the pane header pads its own; 12 without, so the icon
        // sits where the header's name does.
        .padding(.leading, close == nil ? 12 : 4)
        .padding(.trailing, 5)
        .frame(height: Token.Space.tileHeaderHeight)
        .frame(maxWidth: .infinity)
        // A faint band, so the strip reads as the wrapper the pane sits in rather than a
        // second header of the pane's own. The pane's header below it keeps no fill, as
        // ever; one tint, on the thing that is not the pane.
        .background(Token.Colour.label.opacity(0.05))
        .coordinateSpace(.named(Self.space))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("From \(strip.title)")
    }

    private static let space = "visitStrip"
}

#Preview("Visiting strip", traits: .fixedLayout(width: 420, height: 40)) {
    VisitStripView(strip: VisitStrip(symbol: "shippingbox.fill", tint: .orange, title: "ultra-swift",
                                     detail: "4m", key: "p", open: {}), close: {})
}
