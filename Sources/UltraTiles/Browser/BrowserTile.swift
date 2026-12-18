import SwiftUI
import UltraDesign
import WebKit

/// Web pages in a pane: a belt of address fields, one for each tab; the page; and the
/// footer every tile has.
///
/// For the pages a developer keeps beside their shell — the dev server, the docs, the PR —
/// not for browsing. So there is no search and no bookmarks. There ARE tabs: a pane was one
/// page for a while, and reading documentation that way meant a pane for every link worth
/// keeping open.
///
/// The page is the CONTENT layer: opaque, like terminal text. The chrome around it is the
/// tile's own, so a browser pane reads as one more tile rather than a Safari window parked
/// on the canvas.
public struct BrowserTile: View {
    let context: TileContext
    let tabs: BrowserTabs

    public init(context: TileContext, tabs: BrowserTabs) {
        self.context = context
        self.tabs = tabs
    }

    /// The tab that is showing: what the footer, the toast and the page are all about.
    private var session: BrowserSession { tabs.selected }

    public var body: some View {
        VStack(spacing: 0) {
            // The tabs ARE the address fields: a second tab is a second field on the same
            // line, not a strip of its own over it, so tabs cost the page no height.
            BrowserAddressBelt(tabs: tabs)
            // Keyed, so the web view in the pane is the selected tab's rather than the
            // first one that was ever put there.
            BrowserPage(session: session)
                .id(session.id)
                // The footer floats (see below), and the page keeps the whole pane
                // while the bar covers its foot: making room would re-lay the page
                // out every time the pointer crossed the pane.
                .ignoresSafeArea(.container, edges: .bottom)
        }
        // A page that would not load is said before a download is: it is why the pane
        // is showing nothing.
        .tileToast(session.error.map(TileNotice.unreachable) ?? session.downloadNotice,
                   dismiss: {
                       if session.error != nil { session.error = nil } else { session.downloadNotice = nil }
                   }) {
            if session.error != nil {
                Button("Retry") { session.reload() }
            } else if session.isDownloading {
                Button("Cancel") { session.cancelDownloads() }
            } else if session.lastDownload != nil, session.downloadNotice?.tone == .info {
                Button("Show in Finder") { session.revealLastDownload() }
            }
        }
        // Only while the pointer is over the pane, with or without Footers on Demand:
        // the pane is the page, and every control in the bar is on Pane ▸ Browser
        // with a key.
        .tileFooter(reveal: .onHover) {
            // Over the bar the pointer is the arrow, not the annotating crosshair.
            footer.onHover { session.setAnnotationPointer(overChrome: $0) }
        }
        // The bar leaves with the pointer, and a view that is taken away is not told the
        // pointer left it: out of the pane is off the bar, whatever the bar last heard.
        .onHover { if !$0 { session.setAnnotationPointer(overChrome: false) } }
        // Another tab is another web view, and the one that had the keyboard has just left
        // the window. A turn later, so the new one is in it. An empty tab takes the caret
        // in its address field instead, as it appears.
        .onChange(of: tabs.selectedID) { _, _ in
            let session = tabs.selected
            guard session.requestedURL != nil else { return }
            DispatchQueue.main.async { session.focusPageIfUnclaimed() }
        }
    }

    /// Navigation leads, the page's host trails — the footer rule every tile follows. Each
    /// control is also on Pane ▸ Browser with a key, so none of them is pointer-only.
    private var footer: some View {
        // No status line: the address is in the belt over the page, and said twice it only
        // took the room. Annotate has the trailing corner instead — see `annotateControls`.
        TileFooter(summary: "") {
            TileFooterButton(symbol: "chevron.backward", help: "Back (⌘[)",
                             isEnabled: session.canGoBack) { session.goBack() }
            TileFooterButton(symbol: "chevron.forward", help: "Forward (⌘])",
                             isEnabled: session.canGoForward) { session.goForward() }
            if session.isLoading {
                TileFooterButton(symbol: "xmark", help: "Stop Loading") { session.stopLoading() }
            } else {
                TileFooterButton(symbol: "arrow.clockwise", help: "Reload (⌘R)",
                                 isEnabled: session.requestedURL != nil) { session.reload() }
            }
            TileFooterButton(symbol: "wrench.and.screwdriver", help: "Show Web Inspector (⌥⌘I)",
                             isEnabled: session.requestedURL != nil) {
                session.showInspector()
            }
            TileFooterButton(symbol: "arrow.trianglehead.2.clockwise",
                             help: "Empty Caches and Reload — cookies and logins stay") {
                session.emptyCaches()
            }
            TileFooterButton(symbol: "safari", help: "Open in Default Browser",
                             isEnabled: session.requestedURL != nil) {
                session.openInDefaultBrowser()
            }
            // Last, after the line, as in every footer — see `TileFooterSeparator`.
            TileFooterSeparator()
            TileFooterButton(symbol: session.isDark ? "sun.max" : "moon",
                             help: session.isDark ? "Show Page Light (⌃⌘L)"
                                                  : "Show Page Dark (⌃⌘L)") {
                session.toggleDark()
            }
        } trailing: {
            annotateControls
        }
    }

    /// Annotate, and — in the same place while it is on — Done, which sends. On its own at
    /// the trailing end: it is a mode about the page, not one more thing to do to it.
    @ViewBuilder
    private var annotateControls: some View {
        if session.isAnnotating {
            let count = session.annotations.count
            TileFooterButton(symbol: "xmark", help: "Discard Annotations") {
                session.discardAnnotations()
            }
            TileFooterButton(symbol: "checkmark.circle.fill",
                             help: count == 0 ? "Stop Annotating (⌃⌘A)"
                                 : "Send \(count) Annotation\(count == 1 ? "" : "s") to the Shell (⌃⌘A)",
                             tint: Token.Colour.accentInk) {
                session.finishAnnotating()
            }
        } else {
            TileFooterButton(symbol: "pointer.arrow.ipad",
                             help: "Annotate Page — pick elements, comment, send to the shell (⌃⌘A)",
                             isEnabled: session.canAnnotate) {
                session.startAnnotating()
            }
        }
    }
}

/// The pane's tabs as a belt of address fields: every tab is its address in a capsule, side
/// by side on the one line the address always had.
///
/// The selected tab's capsule is the field you type in. The others show where their page
/// is, and a click brings that tab forward. The field keeps room to type in whatever the
/// number of tabs: the others share what is left, down to their icon alone, and past that
/// the belt scrolls sideways. The keyboard path along the belt
/// is ⌃⌘] / ⌃⌘[ (Pane ▸ Browser ▸ Next / Previous Browser Tab), and ⌘L is the field.
private struct BrowserAddressBelt: View {
    let tabs: BrowserTabs
    /// The belt's own width, less its padding: what the tabs have to share.
    @State private var width: CGFloat = 0

    private static let spacing: CGFloat = 6
    private static let padding: CGFloat = 12
    /// A tab behind the field is no wider than this, however much room there is.
    private static let chipWidth: CGFloat = 150
    /// Its icon and the capsule's ends. Narrower than `chipLabelWidth`, a chip is this.
    private static let chipIconWidth: CGFloat = 40
    /// The narrowest a chip can be and still say where its page is.
    private static let chipLabelWidth: CGFloat = 76
    /// What the field keeps for itself before the chips are given anything.
    private static let fieldWidth: CGFloat = 200
    /// The New Tab button after the last tab, and the gap before it.
    private static let plusWidth: CGFloat = 28 + spacing

    /// What each tab behind the field gets: its full width with room, an equal share of
    /// what the field leaves without it, and its icon alone when a share is too narrow to
    /// read an address in.
    static func chipWidth(belt: CGFloat, tabs: Int) -> CGFloat {
        guard tabs > 1 else { return chipWidth }
        let chips = CGFloat(tabs - 1)
        let share = (belt - plusWidth - min(fieldWidth, belt) - chips * spacing) / chips
        return share < chipLabelWidth ? chipIconWidth : min(chipWidth, share)
    }

    var body: some View {
        let chip = Self.chipWidth(belt: width, tabs: tabs.sessions.count)
        let chips = CGFloat(tabs.sessions.count - 1)
        // What is left for the field, and never less than something to type in: with more
        // tabs than that leaves room for, the belt is wider than the pane and scrolls.
        let field = max(120, width - Self.plusWidth - chips * (chip + Self.spacing))
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                row(chip: chip, field: field)
                    .padding(.horizontal, Self.padding)
                    .padding(.top, 6)
                    .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onChange(of: tabs.selectedID) { _, selected in proxy.scrollTo(selected) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width - 2 * Self.padding } action: { width = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open pages")
    }

    private func row(chip: CGFloat, field: CGFloat) -> some View {
        HStack(spacing: Self.spacing) {
            ForEach(tabs.sessions) { session in
                let close: (() -> Void)? = tabs.canClose ? { tabs.close(session.id) } : nil
                if session.id == tabs.selectedID {
                    // Keyed by the tab, so what was being typed in one field is not
                    // carried into the next.
                    BrowserAddressField(session: session, close: close)
                        .frame(width: field)
                        .id(session.id)
                } else {
                    // No close here: a tab is closed from its own field, once it is the
                    // one showing, so a click on a tab behind can only bring it forward.
                    BrowserAddressChip(session: session,
                                       showsAddress: chip > Self.chipIconWidth,
                                       select: { tabs.select(session.id) })
                        .frame(width: chip)
                        .id(session.id)
                }
            }
            // After the last tab, where the next one will appear. Also Pane ▸ Browser ▸
            // New Browser Tab (⌃⌘T).
            Button { tabs.newTab() } label: {
                Image(systemName: "plus")
                    .font(Token.Type_.body)
                    .foregroundStyle(Token.Colour.secondaryLabel)
                    .frame(width: 28)
                    .frame(maxHeight: .infinity)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .help("New Tab (⌃⌘T)")
            .accessibilityLabel("New Tab")
        }
        // One height for the belt: a chip is as tall as the field beside it.
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The capsule a tab's address sits in — the composer's capsule, the Todo pane's add field,
/// so the one place a tile takes typing looks the same in every tile. While its page is on
/// its way the load fills the capsule from its leading end, under the address.
///
/// The leading slot is the page's lock or globe and, under the pointer on the showing tab
/// of a pane with more than one, that tab's close control: ONE slot, as the tile tab strips have, so the
/// address never moves as the pointer crosses the belt.
private struct BrowserAddressCapsule<Content: View>: View {
    let session: BrowserSession
    /// How strongly the capsule is filled: the field more than a tab behind it.
    let fill: Double
    /// Nil for a tab that is not showing, and for the pane's only tab, which cannot be closed.
    let close: (() -> Void)?
    @Binding var isHovering: Bool
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                if isHovering, let close {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 16, height: 16)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Token.Colour.label)
                    .help("Close Tab")
                } else {
                    Image(systemName: session.requestedURL?.scheme == "https" ? "lock.fill" : "globe")
                        .font(Token.Type_.body)
                        .foregroundStyle(Token.Colour.tertiaryLabel)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 16)
            content
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxHeight: .infinity)
        .background {
            Capsule(style: .continuous)
                .fill(Token.Colour.label.opacity(fill))
                .overlay { progressFill }
                .clipShape(.capsule(style: .continuous))
        }
        .contentShape(.capsule)
        .onHover { isHovering = $0 }
    }

    /// The load, as a second wash inside the capsule that grows from its leading end
    /// under the address — the capsule itself is the progress bar. Gone when nothing is
    /// loading, so a settled page's field is the plain capsule.
    private var progressFill: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(Token.Colour.accentInk.opacity(0.18))
                .frame(width: max(0, proxy.size.width * session.progress))
                .animation(Token.Motion.chromeFade, value: session.progress)
        }
        .opacity(session.isLoading ? 1 : 0)
        .animation(Token.Motion.chromeFade, value: session.isLoading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The selected tab's address: the field.
private struct BrowserAddressField: View {
    let session: BrowserSession
    let close: (() -> Void)?
    /// What is in the field. Follows the page while the field is not being edited, and
    /// stops following the moment it is, so a redirect cannot overwrite what you are typing.
    @State private var draft = ""
    @State private var fieldFocused = false
    @State private var isHovering = false

    var body: some View {
        BrowserAddressCapsule(session: session, fill: fieldFocused ? 0.09 : 0.06,
                              close: close, isHovering: $isHovering) {
            SingleLineField(placeholder: "Address — localhost:3000, or a URL",
                            text: $draft, isFocused: $fieldFocused,
                            onSubmit: submit, onCancel: cancel)
        }
        .onTapGesture { fieldFocused = true }
        .animation(Token.Motion.chromeFade, value: fieldFocused)
        .onAppear {
            syncDraft()
            // An empty tab is a question — where to? — so the caret starts in the field.
            if session.requestedURL == nil { fieldFocused = true }
        }
        .onChange(of: session.requestedURL) { _, _ in syncDraft() }
        .onChange(of: session.addressFocusRequest) { _, _ in fieldFocused = true }
    }

    private func submit() {
        guard session.open(text: draft) else { return }
        fieldFocused = false
        // Return means "go there", and what you do next is read or click the page — the
        // keyboard goes with you, so arrows and space scroll it straight away.
        DispatchQueue.main.async { session.focusPage() }
    }

    /// Escape puts back what the page is on and hands the keyboard to the page.
    private func cancel() {
        syncDraft(force: true)
        fieldFocused = false
        if session.requestedURL != nil {
            DispatchQueue.main.async { session.focusPage() }
        }
    }

    private func syncDraft(force: Bool = false) {
        guard force || !fieldFocused else { return }
        draft = session.requestedURL.map(BrowserAddress.display) ?? ""
    }
}

/// A tab that is not showing: its address, as the field would read, and a click away from
/// being the field.
private struct BrowserAddressChip: View {
    let session: BrowserSession
    /// False when the belt has room for the chip's icon and nothing else.
    let showsAddress: Bool
    let select: () -> Void
    @State private var isHovering = false

    /// The address without its scheme, which the lock or the globe beside it has said, so
    /// a chip's width goes on the host.
    private var address: String? {
        session.requestedURL.map { url in
            let text = BrowserAddress.display(url)
            guard let scheme = url.scheme, url.host != nil,
                  text.hasPrefix(scheme + "://") else { return text }
            return String(text.dropFirst(scheme.count + 3))
        }
    }

    var body: some View {
        BrowserAddressCapsule(session: session, fill: isHovering ? 0.05 : 0.03,
                              close: nil, isHovering: $isHovering) {
            if showsAddress {
                Text(address ?? "New Tab")
                    .font(Token.Type_.tileSubtitle)
                    .foregroundStyle(address == nil ? Token.Colour.tertiaryLabel
                                                    : Token.Colour.secondaryLabel)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // The keyboard path is Next / Previous Browser Tab on the Pane menu.
        .onTapGesture(perform: select)
        .help(session.title ?? session.requestedURL?.absoluteString ?? "Nothing loaded yet")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Page, \(session.title ?? address ?? "New Tab")")
        .accessibilityAction { select() }
    }
}

/// The selected tab's page, between two hairlines.
private struct BrowserPage: View {
    let session: BrowserSession

    var body: some View {
        VStack(spacing: 0) {
            // The page is somebody else's surface — usually white, in a pane that is not —
            // and it ran straight into the tile's chrome at both ends. A hairline where it
            // starts and another where it stops, so the page has edges of its own.
            hairline
            page
            hairline
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(Token.Colour.divider)
            .frame(height: Token.Space.hairline)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var page: some View {
        if session.requestedURL == nil {
            emptyState
        } else {
            BrowserWebView(session: session)
                .overlay {
                    if let pick = session.pendingPick {
                        BrowserCommentPlacement(session: session, pick: pick)
                    }
                }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "globe")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Token.Colour.tertiaryLabel)
            Text("Type an address above")
                .font(Token.Type_.body)
                .foregroundStyle(Token.Colour.secondaryLabel)
            Text("Open Location ⌘L")
                .font(Token.Type_.monoSmall)
                .foregroundStyle(Token.Colour.tertiaryLabel)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Puts the comment card beside the element it is about.
///
/// The page reports the element in its own viewport's units; the web view's width over the
/// viewport's is the scale, whatever the zoom. The web view is not always the whole pane —
/// a docked inspector takes part of it — so its frame in the container is where the
/// viewport starts.
struct BrowserCommentPlacement: View {
    let session: BrowserSession
    let pick: BrowserPick

    static let cardSize = CGSize(width: 280, height: 104)

    var body: some View {
        GeometryReader { geometry in
            BrowserCommentCard(session: session, pick: pick)
                .frame(width: Self.cardSize.width)
                .position(Self.centre(for: pick, webFrame: webFrame(in: geometry.size),
                                      container: geometry.size))
        }
    }

    /// The web view's frame, top-left origin, in the container the overlay covers.
    private func webFrame(in container: CGSize) -> CGRect {
        guard let view = session.existingWebView, let parent = view.superview,
              view.frame.width > 0 else { return CGRect(origin: .zero, size: container) }
        let frame = view.frame
        let top = parent.isFlipped ? frame.minY : parent.bounds.height - frame.maxY
        return CGRect(x: frame.minX, y: top, width: frame.width, height: frame.height)
    }

    /// Under the element when there is room, over it when there is not, and always wholly
    /// inside the pane.
    static func centre(for pick: BrowserPick, webFrame: CGRect, container: CGSize) -> CGPoint {
        let scale = pick.viewport.width > 0 ? webFrame.width / pick.viewport.width : 1
        let element = CGRect(x: webFrame.minX + pick.rect.minX * scale,
                             y: webFrame.minY + pick.rect.minY * scale,
                             width: pick.rect.width * scale, height: pick.rect.height * scale)
        let gap: CGFloat = 8
        let half = CGSize(width: cardSize.width / 2, height: cardSize.height / 2)
        var y = element.maxY + gap + half.height
        if y + half.height > container.height - gap {
            y = element.minY - gap - half.height
        }
        y = min(max(y, half.height + gap), max(half.height + gap, container.height - half.height - gap))
        var x = element.minX + half.width
        x = min(max(x, half.width + gap), max(half.width + gap, container.width - half.width - gap))
        return CGPoint(x: x, y: y)
    }
}

/// The comment on a picked element: a field, and what can be done with it. In the pane, not
/// in the page, so it looks and types like the rest of the app whatever the page's CSS is.
///
/// ↩ keeps the comment, ⎋ lets the element go. The field has the keyboard while it is up and
/// the page gets it back after, so the next element can be picked with the arrows.
struct BrowserCommentCard: View {
    let session: BrowserSession
    let pick: BrowserPick

    @State private var comment = ""
    @FocusState private var isFocused: Bool

    private var isEdit: Bool { pick.existing != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(pick.text.isEmpty ? "<\(pick.tag)>" : "<\(pick.tag)> \(pick.text)")
                .font(Token.Type_.monoSmall)
                .foregroundStyle(Token.Colour.secondaryLabel)
                .lineLimit(1)
                .truncationMode(.tail)
            TextField("What should change?", text: $comment, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Token.Type_.body)
                .lineLimit(1...4)
                .focused($isFocused)
                .onSubmit { session.commitPick(comment: comment) }
                .accessibilityLabel("Comment")
            HStack(spacing: 10) {
                if isEdit {
                    Button("Remove") { session.commitPick(comment: "") }
                        .foregroundStyle(Token.Colour.secondaryLabel)
                }
                Spacer(minLength: 0)
                Button("Cancel") { session.cancelPick() }
                    .foregroundStyle(Token.Colour.secondaryLabel)
                    .help("Cancel (⎋)")
                Button(isEdit ? "Update" : "Add") { session.commitPick(comment: comment) }
                    .foregroundStyle(Token.Colour.accentInk)
                    .fontWeight(.semibold)
                    .help(isEdit ? "Update (↩)" : "Add (↩)")
            }
            .buttonStyle(.plain)
            .font(Token.Type_.body)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .ultraToastGlass()
        .onHover { session.setAnnotationPointer(overChrome: $0) }
        .onExitCommand { session.cancelPick() }
        // Another element picked while the card is up is another card's worth of state.
        .task(id: pick) {
            comment = session.pendingComment
            isFocused = true
        }
    }
}

/// The browser pane's content: the tile, hosted, with one opinion about the keyboard.
///
/// A focused browser pane with a page in it gives the keyboard to the PAGE, so arrows and
/// space scroll it and ⌘L is how the address is reached. An empty tab gives it to the
/// address field, because there is nothing else to type into. See `KeyboardTargetProviding`.
final class BrowserHostingView: NSHostingView<BrowserTile>, KeyboardTargetProviding {
    private let tabs: BrowserTabs

    init(tile: BrowserTile, tabs: BrowserTabs) {
        self.tabs = tabs
        super.init(rootView: tile)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @available(*, unavailable)
    required init(rootView: BrowserTile) { fatalError("use init(tile:tabs:)") }

    /// The page of the tab that is SHOWING: the other tabs' web views are not in the pane.
    var preferredKeyboardTarget: NSView? {
        let session = tabs.selected
        return session.requestedURL == nil ? nil : session.existingWebView
    }
}

/// The session's web view, placed in the tile.
///
/// Returns the SAME `WKWebView` every time it is made, because the session owns it. A pane
/// rebuilt for any reason — and a tab come back to — gets its page as it was left, scrolled
/// where it was, rather than a reload.
///
/// The web view is not the view SwiftUI lays out: it sits in a `BrowserWebContainer`. A
/// docked Web Inspector is put in the web view's SUPERVIEW, beside it, and the web view's
/// frame is cut down to make it room. With SwiftUI's own host as that superview the two
/// fought over the frame — SwiftUI putting the page back over the whole pane, WebKit
/// cutting it down again — and the pane blinked for as long as the inspector was open.
struct BrowserWebView: NSViewRepresentable {
    let session: BrowserSession

    func makeNSView(context: Context) -> BrowserWebContainer {
        BrowserWebContainer(webView: session.webView)
    }

    func updateNSView(_ view: BrowserWebContainer, context: Context) {}
}

/// A plain view that is the web view's superview, so a docked Web Inspector has somewhere
/// of its own to go. SwiftUI sizes this; what is inside is WebKit's to divide.
final class BrowserWebContainer: NSView {
    private let webView: WKWebView

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        autoresizesSubviews = true
        webView.autoresizingMask = [.width, .height]
        webView.frame = bounds
        // Moves it out of the container it was in, if the pane was rebuilt.
        addSubview(webView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // Alone, the page has the whole pane. With the inspector docked beside it the
        // split is WebKit's, kept through a resize by both views' autoresizing masks.
        if subviews.count == 1, webView.superview === self, webView.frame != bounds {
            webView.frame = bounds
        }
    }
}

#Preview("Browser — a page", traits: .fixedLayout(width: 460, height: 360)) {
    let session = BrowserSession(url: URL(string: "http://localhost:3000"))
    session.showHTML("""
        <body style="font: 15px -apple-system; padding: 24px">
        <h2>Hello from localhost:3000</h2><p>A dev server's page, in a pane.</p></body>
        """)
    return BrowserTile(context: .inert(), tabs: BrowserTabs(session))
}

#Preview("Browser — dark", traits: .fixedLayout(width: 460, height: 360)) {
    let session = BrowserSession(url: URL(string: "http://localhost:3000"), isDark: true)
    session.showHTML("""
        <body style="font: 15px -apple-system; padding: 24px">
        <h2>A page with no dark theme</h2><p>Inverted, because it has none of its own.</p></body>
        """)
    return BrowserTile(context: .inert(), tabs: BrowserTabs(session))
}

#Preview("Browser — empty", traits: .fixedLayout(width: 460, height: 300)) {
    BrowserTile(context: .inert(), tabs: BrowserTabs())
}

#Preview("Browser — three tabs", traits: .fixedLayout(width: 460, height: 360)) {
    let tabs = BrowserTabs(urls: [URL(string: "http://localhost:3000"),
                                  URL(string: "https://developer.apple.com/documentation/webkit"),
                                  nil],
                           selected: 0)
    tabs.selected.showHTML("""
        <body style="font: 15px -apple-system; padding: 24px">
        <h2>Hello from localhost:3000</h2><p>The first of three tabs.</p></body>
        """)
    return BrowserTile(context: .inert(), tabs: tabs)
}

#Preview("Browser — server not running", traits: .fixedLayout(width: 460, height: 300)) {
    let session = BrowserSession(url: URL(string: "http://localhost:5173"))
    session.error = "Nothing is answering at localhost:5173 — is the server running?"
    return BrowserTile(context: .inert(), tabs: BrowserTabs(session))
}
