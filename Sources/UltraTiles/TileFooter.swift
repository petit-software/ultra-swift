import AppKit
import SwiftUI
import UltraDesign

/// The strip along the bottom of a tile: icon controls on the left, one line of status on
/// the right.
///
/// Shared because six tiles had each grown their own — the same `HStack` with the same
/// `.thinMaterial`, but with its own padding, its own icon sizing, and its own idea of
/// which way round controls and status went. Editor put its status on the LEFT and its
/// buttons on the right; every other tile did the opposite. Stacked in one window they read
/// as six different apps.
///
/// Controls lead, status trails. That order is the rule: the things you can press are always
/// in the same corner, whichever tile you are looking at.
public struct TileFooter<Controls: View, Trailing: View>: View {
    let summary: String
    /// Paths truncate from the head — the tail is the part that identifies the file. Counts
    /// and totals truncate from the tail, but they are short enough that it never shows.
    var truncation: Text.TruncationMode = .tail
    var summaryHelp: String?
    @ViewBuilder let controls: () -> Controls
    /// Controls AFTER the status, for a verb about the thing the status names — Todo's
    /// clear-the-list sits right of the list's path. Rare by design: the leading corner is
    /// where controls live, and this is the exception that has to earn its place.
    @ViewBuilder let trailing: () -> Trailing

    public init(summary: String,
                truncation: Text.TruncationMode = .tail,
                summaryHelp: String? = nil,
                @ViewBuilder controls: @escaping () -> Controls,
                @ViewBuilder trailing: @escaping () -> Trailing) {
        self.summary = summary
        self.truncation = truncation
        self.summaryHelp = summaryHelp
        self.controls = controls
        self.trailing = trailing
    }

    private var hasTrailing: Bool { Trailing.self != EmptyView.self }

    public var body: some View {
        HStack(spacing: 8) {
            // Spacing 1, the same as a pane header's control cluster: each icon brings its
            // own 28pt box, so anything wider double-counts the gap.
            HStack(spacing: 1) { controls() }
            Spacer(minLength: 8)
            HStack(spacing: 1) {
                if !summary.isEmpty {
                    Text(summary)
                        .font(Token.Type_.monoSmall)
                        .foregroundStyle(Token.Colour.tertiaryLabel)
                        .lineLimit(1)
                        .truncationMode(truncation)
                        .help(summaryHelp ?? "")
                }
                trailing()
            }
        }
        .buttonStyle(.plain)
        .font(Token.Type_.monoSmall)
        .foregroundStyle(Token.Colour.secondaryLabel)
        .padding(.leading, 5)
        // A trailing icon brings its own box, the way the leading ones do, so the edge it
        // sits against takes the same 5pt the leading edge does.
        .padding(.trailing, hasTrailing ? 5 : 10)
        // The same height as a pane header, so the two ends of a tile are the same weight
        // and a column of tiles has one horizontal rhythm rather than several.
        .frame(height: Token.Space.tileHeaderHeight)
        // No background. The footer occupies its own band of the tile — see `tileFooter` —
        // so what sits behind it is the pane's own surface and nothing else. A material or
        // a fill here would be a second surface inside the pane; a see-through blur, which
        // is what was here, let the list scroll up through the status line.
    }
}

public extension TileFooter where Trailing == EmptyView {
    init(summary: String,
         truncation: Text.TruncationMode = .tail,
         summaryHelp: String? = nil,
         @ViewBuilder controls: @escaping () -> Controls) {
        self.init(summary: summary, truncation: truncation, summaryHelp: summaryHelp,
                  controls: controls, trailing: { EmptyView() })
    }
}

/// One icon control in a tile footer.
///
/// The chrome — size, hit area, hover plate, disabled dimming — is `ChromeIconButton`, the
/// same control a pane header wears. A footer icon and a header icon are the same object at
/// opposite ends of the same tile, and they used to be two different sizes in two different
/// boxes.
public struct TileFooterButton: View {
    let symbol: String
    let help: String
    var isEnabled = true
    /// The resting colour, for a toggle that is on: the accent says "this is up".
    var tint: Color?
    let action: () -> Void

    public init(symbol: String, help: String, isEnabled: Bool = true, tint: Color? = nil,
                action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.isEnabled = isEnabled
        self.tint = tint
        self.action = action
    }

    public var body: some View {
        ChromeIconButton(symbol: symbol, help: help, isEnabled: isEnabled, tint: tint, action: action)
    }
}

/// A thin line between two groups of footer controls.
///
/// One use so far, and it is a rule: the sun-and-moon toggle that pins a pane light or
/// dark is the LAST control of every footer that has one, with this before it. The other
/// controls act on what the pane holds — a file, a page, a device; that one acts on the
/// pane itself, and the gap says so before the icon does.
public struct TileFooterSeparator: View {
    public init() {}

    public var body: some View {
        Rectangle()
            .fill(Token.Colour.separator)
            .frame(width: 1, height: 12)
            .padding(.horizontal, 5)
            .accessibilityHidden(true)
    }
}

/// The "where is this list stored" control, shared by every tile that keeps a file.
///
/// Context and Todo had the same folder menu written out twice, down to the modifier stack.
/// One of them was always going to drift.
public struct TileStoreMenu: View {
    let path: String
    let help: String
    let choose: () -> Void
    let reset: () -> Void

    public init(path: String, help: String,
                choose: @escaping () -> Void, reset: @escaping () -> Void) {
        self.path = path
        self.help = help
        self.choose = choose
        self.reset = reset
    }

    public var body: some View {
        ChromeMenuButton(symbol: "folder.fill", help: help) {
            [.caption(TileFactory.abbreviate(path)),
             .separator,
             .item(title: "Choose Location…", action: choose),
             .item(title: "Use Project Default", action: reset)]
        }
    }
}

/// The "which folder is this tile looking at" control, shared by every folder-scoped tile.
///
/// A tile is created pointing at the shell's folder, and that is right until it isn't: a
/// repository is a sibling of the project, a file tree wants the directory ABOVE the one it
/// opened in, a second Git tile watches a worktree. Before this, the only way to move a tile
/// was to close it, `cd` in a shell, and open a new one.
///
/// The four destinations are the ones that actually come up — an arbitrary folder, one level
/// up, wherever the shell is now, and back to the project. Each is greyed rather than hidden
/// when it would not move the tile, so the menu's shape is the same every time it opens.
public struct TileFolderMenu: View {
    let context: TileContext
    /// What the chooser panel is asking for, in this tile's words.
    let title: String

    public init(context: TileContext, title: String) {
        self.context = context
        self.title = title
    }

    private var parent: URL? {
        let up = context.root.deletingLastPathComponent().standardizedFileURL
        return up.path == context.root.standardizedFileURL.path ? nil : up
    }

    public var body: some View {
        let help = "Folder — " + TileFactory.abbreviate(context.root.path)
        return ChromeMenuButton(symbol: "folder.fill", help: help) {
            let here = context.root.standardizedFileURL.path
            let shell = context.currentDirectory().standardizedFileURL
            let project = context.projectRoot.standardizedFileURL
            return [
                .caption(TileFactory.abbreviate(context.root.path)),
                .separator,
                .item(title: "Choose Folder…", symbol: "folder.badge.gearshape", action: choose),
                .item(title: "Go Up", symbol: "arrow.up",
                      isEnabled: parent != nil) { if let parent { context.setRoot(parent) } },
                .item(title: "Follow Shell", symbol: "apple.terminal",
                      isEnabled: shell.path != here) { context.setRoot(shell) },
                .item(title: "Project Folder", symbol: "house",
                      isEnabled: project.path != here) { context.setRoot(project) },
            ]
        }
    }

    private func choose() {
        guard let url = chooseTileFolder(title: title, directory: context.root) else { return }
        context.setRoot(url)
    }
}

public extension View {
    /// Gives a tile's footer a band of its own at the foot of the tile.
    ///
    /// A STACK, which is the same thing `PaneContainerView` does for the header at the other
    /// end: the content is handed a rectangle that stops where the chrome starts, so there
    /// is nothing to see through and no material to hide anything with.
    ///
    /// Both of the obvious spellings are wrong here, and both were tried. An overlay with
    /// content margins keeps the scroll view full height and lets rows slide under the bar.
    /// `safeAreaInset` looks like the fix and is not: it shrinks the safe AREA, while the
    /// scroll view keeps its frame and goes on drawing through the inset — which is exactly
    /// the see-through footer this is meant to end. Only a real frame stops a scroll view.
    ///
    /// Under `Preferences.footersOnDemand` the band is there only while the pane is in use
    /// — see `TileFooterBand`.
    ///
    /// Under `Preferences.footersOnDemand` there is no band: the footer floats over the
    /// foot of the content on glass, and only while the pane is in use — see
    /// `TileFooterBand`.
    ///
    /// A tile whose content is a page rather than a list — the browser — asks for
    /// `.onHover` instead, whatever the setting says: see `TileFooterReveal`.
    func tileFooter<Footer: View>(reveal: TileFooterReveal = .preference,
                                  @ViewBuilder _ footer: () -> Footer) -> some View {
        modifier(TileFooterBand(footer: footer(), reveal: reveal))
    }
}

/// When a tile's footer is there.
public enum TileFooterReveal: Sendable {
    /// As `Preferences.footersOnDemand` says: always, in a band of its own — or, on
    /// demand, floating while the pane is focused or under the pointer.
    case preference
    /// Floating, and only while the pointer is over the pane, whatever the setting says.
    /// Focus does not bring it up: a page being read or typed into has the keyboard for
    /// as long as that lasts, and a bar that stayed up with it would cover the foot of
    /// the page the whole time.
    case onHover
}

/// The footer at the foot of a tile: a band of its own, or — on demand — a bar on glass.
///
/// With `Preferences.footersOnDemand` off it is the band `tileFooter` describes: a frame
/// the content stops at, always there.
///
/// On, the footer is there only while the pane is focused or under the pointer, and it
/// FLOATS: a bar on glass over the foot of the content, the way the Todo list's progress
/// bar does, the same distance in from the bottom of the pane as from its sides. This is
/// not the see-through overlay the band replaced — the bar is a surface of its own — and
/// the content is told about it the way a window tells its content about a toolbar: as
/// safe area, for as long as the bar is up. A scroll view keeps its frame and gains the
/// room at its end, so nothing in it moves and its last row still scrolls clear; a toast,
/// a composer, anything else anchored to the foot stands above the bar. Content that
/// would rather be covered than resized — the browser's page — ignores the bottom safe
/// area and says so.
///
/// Outside a pane — a preview, a test's hosting view — there is nobody to ask, and the
/// footer shows.
private struct TileFooterBand<Footer: View>: ViewModifier {
    let footer: Footer
    var reveal: TileFooterReveal = .preference
    @State private var prefs = PreferencesModel.shared
    @State private var link = PaneLink()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// In from the pane's sides and up from its foot, alike.
    private let inset: CGFloat = 8

    private var floats: Bool {
        _ = prefs.revision
        return reveal == .onHover || Preferences.footersOnDemand
    }

    private var isHeld: Bool {
        guard let attention = link.attention else { return true }
        return reveal == .onHover ? attention.isHovered : attention.isHeld
    }

    func body(content: Content) -> some View {
        let floats = floats
        let isUp = floats && isHeld
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaPadding(.bottom, isUp ? Token.Space.tileHeaderHeight + inset : 0)
                .overlay(alignment: .bottom) {
                    if isUp {
                        footer
                            .ultraToastGlass()
                            .padding([.horizontal, .bottom], inset)
                            .transition(reduceMotion
                                        ? .opacity
                                        : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
            if !floats { footer }
        }
        .background(PaneAttentionReader(link: link))
        .animation(reduceMotion ? Token.Motion.chromeFade : Token.Motion.toast, value: isUp)
    }
}

/// The pane a tile is in, once the tile's view is in a window.
///
/// An object the probe writes to, not a binding it calls: the pane is found from inside a
/// view-tree change, and an observed property set there is simply read on the next update.
@MainActor
@Observable
private final class PaneLink {
    var attention: PaneAttention?
}

private struct PaneAttentionReader: NSViewRepresentable {
    let link: PaneLink

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.link = link
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) { probe.link = link }

    final class Probe: NSView {
        var link: PaneLink?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let found = window == nil ? nil : paneAttention
            if link?.attention !== found { link?.attention = found }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

#Preview("Tile footer", traits: .fixedLayout(width: 340, height: 44)) {
    TileFooter(summary: "12 shown") {
        TileFooterButton(symbol: "eye.slash", help: "Show dotfiles") {}
        TileFooterButton(symbol: "arrow.clockwise", help: "Reload") {}
        TileFooterButton(symbol: "trash", help: "Delete", isEnabled: false) {}
        TileFooterSeparator()
        TileFooterButton(symbol: "moon", help: "Show Light") {}
    }
}
