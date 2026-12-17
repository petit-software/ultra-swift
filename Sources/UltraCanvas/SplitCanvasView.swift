import AppKit
import UltraDesign
import UltraLayout

/// The canvas. AppKit owns pane frames here, and that is the point.
///
/// SwiftUI gives no hard guarantee about `NSViewRepresentable` lifetime across structural
/// identity changes — and a split *is* a structural identity change. Betting a live PTY on
/// diffing heuristics is not a bet worth taking, so laying out panes is one `setFrame` per
/// pane and nothing else. See docs/01-SPLIT-ENGINE.md § 4.
@MainActor
public final class SplitCanvasView: NSView {
    public let store: LayoutStore
    private let overlay: DividerOverlayView

    /// Transient tree used while a divider is being dragged. The model is not written
    /// during the drag: that keeps `@Observable` quiet, keeps undo to one entry per drag,
    /// and avoids persistence churn.
    var dragTree: LayoutTree?

    private var displayTree: LayoutTree { dragTree ?? store.tree }
    private(set) var currentResult = LayoutResult()

    /// Room left under the panes, inside the canvas's own bounds.
    ///
    /// The session tab belt takes its space HERE rather than by shrinking this view's
    /// frame from SwiftUI. A SwiftUI frame change inside an animation is applied on every
    /// frame of it, and every one of those is a full canvas layout, a `setFrameSize` on each
    /// terminal and a redraw of its grid — which is what made the belt stutter. A property
    /// set here is one layout pass, however it was animated upstream.
    ///
    /// The panes still MOVE smoothly: a change of inset is played out over the belt's own
    /// slide by a display link inside this view (`presentedInset`), a real layout on each
    /// frame — the same path a divider drag takes, with the same coalesced PTY resizes.
    /// Headers stay where headers go because every frame is laid out properly, rather than
    /// having layers interpolated between two layouts, which slid them about inside panes
    /// changing height.
    var bottomInset: CGFloat = 0 {
        didSet {
            guard bottomInset != oldValue else { return }
            animateInset(to: bottomInset)
        }
    }

    /// How far under this view's top edge the panes start, or nil to start where the
    /// window's content layout rect does — under its titlebar. The main window gives one:
    /// its canvas runs to the top of the window.
    var topInset: CGFloat? {
        didSet {
            guard topInset != oldValue else { return }
            needsLayout = true
        }
    }

    /// How much of the layout's leading padding is taken back: the panes start that much
    /// nearer this view's leading edge. Beside the sidebar, which keeps a margin of its
    /// own on that side, the window padding as well made the gap between the two twice
    /// the one between any two other things in the window.
    var leadingTrim: CGFloat = 0 {
        didSet {
            guard leadingTrim != oldValue else { return }
            needsLayout = true
        }
    }

    /// How much of this view's top-left corner the window draws over — the traffic lights
    /// and the sidebar's button, while the sidebar is hidden and the canvas reaches the
    /// window's corner. The pane lying under it moves its header's contents clear
    /// (`PaneContainerView.headerLeadingInset`). Zero when nothing is there.
    var cornerReserve: CGFloat = 0 {
        didSet {
            guard cornerReserve != oldValue else { return }
            needsLayout = true
        }
    }

    /// How far down the window's corner controls reach: the traffic lights' lower edge.
    private static let cornerReserveDepth: CGFloat = 34

    /// The inset the panes are laid out with right now: `bottomInset`, or on its way there.
    private var presentedInset: CGFloat = 0

    private struct InsetTween {
        var from: CGFloat
        var to: CGFloat
        var start: CFTimeInterval
    }
    private var insetTween: InsetTween?
    private var insetLink: CADisplayLink?

    /// How long the panes take to make room for the tab belt, or to take it back: the
    /// belt's own slide, so the two arrive together.
    static let insetDuration: TimeInterval = Token.Motion.beltDuration

    private func animateInset(to target: CGFloat) {
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            stopInsetTween()
            presentedInset = target
            needsLayout = true
            return
        }
        insetTween = InsetTween(from: presentedInset, to: target, start: CACurrentMediaTime())
        if insetLink == nil {
            let link = displayLink(target: self, selector: #selector(stepInset(_:)))
            link.add(to: .main, forMode: .common)
            insetLink = link
        }
    }

    @objc private func stepInset(_ link: CADisplayLink) {
        guard let tween = insetTween else { stopInsetTween(); return }
        let t = min(1, (CACurrentMediaTime() - tween.start) / Self.insetDuration)
        presentedInset = tween.from + (tween.to - tween.from) * Self.easeInOut(t)
        needsLayout = true
        if t >= 1 { stopInsetTween() }
    }

    private func stopInsetTween() {
        insetLink?.invalidate()
        insetLink = nil
        insetTween = nil
    }

    /// The belt's curve (`Token.Motion.belt`, ease-in-out), so the panes and the strip of
    /// glass sliding under them keep pace the whole way.
    static func easeInOut(_ t: CGFloat) -> CGFloat {
        t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
    }

    /// Watches the window's content layout rect.
    ///
    /// `layoutBounds` is derived from `contentLayoutRect`, but this view's OWN bounds span
    /// the full window (the canvas is full-bleed under the transparent titlebar). So when a
    /// tab bar appears or disappears the content rect changes while our bounds do not, and
    /// AppKit never calls `layout()` — the panes stayed under the tab bar until a resize
    /// forced a pass. `contentLayoutRect` is documented as KVO-compliant, so observing it
    /// is what makes adding a tab re-lay-out immediately.
    private var contentRectObservation: NSKeyValueObservation?

    /// The drop preview, created the first time a pane is dragged over the canvas and kept
    /// hidden afterwards rather than rebuilt — a glass view is not free, and a drag produces
    /// a great many updates.
    var dropHighlight: DropHighlightView?

    /// Optional `NSGlassEffectContainerView` around every pane's glass.
    ///
    /// Apple's documented way to make many sibling glass views cheap: it batches them into
    /// one render pass instead of one pass each, which is exactly this canvas's shape — one
    /// glass view per pane. It is OFF by default all the same, because the same view also
    /// merges neighbours within `spacing` and elevates its descendants' z-order, and both
    /// change how the canvas COMPOSITES rather than only how fast it draws.
    ///
    /// The host inside it is flipped, so a pane's frame means the same thing in either
    /// parent and `layout()` does not have to know which one is in use.
    private let glassContainer = NSGlassEffectContainerView()
    private let glassHost = FlippedView()
    private let observers = ObserverBox()

    /// Its own token rather than a slot in `observers`: it is re-registered on every move to
    /// a window, and the box has no way to drop just one of what it holds.
    private var keyObserver: (any NSObjectProtocol)? {
        willSet {
            if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        }
    }

    /// Where panes are added. The host when merging is on, the canvas itself otherwise.
    private var paneParent: NSView { Appearance.mergesPaneGlass ? glassHost : self }

    public init(store: LayoutStore) {
        self.store = store
        self.overlay = DividerOverlayView()
        super.init(frame: .zero)
        wantsLayer = true
        overlay.canvas = self
        overlay.autoresizingMask = [.width, .height]
        glassContainer.contentView = glassHost
        glassContainer.autoresizingMask = [.width, .height]
        glassHost.autoresizingMask = [.width, .height]
        addSubview(overlay)
        applyGlassContainer()
        // Its own observer: a look setting does not touch the store, so nothing upstream
        // would drive a sync when the container is switched on or off.
        observers.add(NotificationCenter.default.addObserver(
            forName: Preferences.didChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.applyGlassContainer()
                    self?.sync()
                }
            })
        setAccessibilityElement(true)
        setAccessibilityRole(.splitGroup)
        setAccessibilityLabel("Pane canvas")
        sync()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    public override var isFlipped: Bool { true }

    /// Pull the current tree in and re-lay out. Called by the representable when the
    /// observed store changes, and by the drag handler on every mouse event.
    public func sync() {
        reconcile()
        needsLayout = true
        // Follows the model only when the keyboard is already ours, or has been asked for.
        // A sync runs on any store change — and on any re-evaluation of the view above —
        // so one that took the keyboard from a field OUTSIDE the canvas was the terminal
        // typing over whatever the user had opened on top of it: the command palette's
        // field lost the caret the moment it arrived, some of the time.
        if pendingFocusRevision != nil || keyboardIsInCanvas { assertKeyboardFocus() }
    }

    /// Whether the window's first responder is nothing, the window itself, or a view in
    /// this canvas — the cases where following the model's focus takes nothing from
    /// anyone. A field editor answers for the control it is editing.
    private var keyboardIsInCanvas: Bool {
        guard let window, let responder = window.firstResponder as? NSView else { return true }
        return Self.responder(responder, isInside: self)
    }

    /// Model focus drives AppKit focus, never the other way round — two sources of truth
    /// for "what does a keystroke act on" is a bug factory.
    ///
    /// Returns whether the caret ENDED UP in the focused pane, which is what tells a
    /// pending reclaim whether it has been satisfied or has to be tried again.
    @discardableResult
    func focusFirstResponder() -> Bool {
        // Of a canvas and the panes floating over it, one has the keyboard, and the
        // model says which. Every canvas in the window hears it become key.
        guard store.isActiveCanvas else { return false }
        guard let window, window.isKeyWindow,
              let content = store.surfaces.content(for: displayTree.focused) else { return false }
        // Already somewhere in the focused pane: that IS the pane having the keyboard. A pane
        // with more than one place to type — a browser's address field and its page, a
        // tile's field and its list — used to be yanked back to its first such view on every
        // store change, which runs on a page's title arriving. Typing into a form on a page
        // lost the caret to the address field mid-word.
        if Self.responder(window.firstResponder, isInside: content) { return true }
        guard let target = Self.keyboardTarget(in: content) else { return false }
        guard window.firstResponder !== target else { return true }
        return window.makeFirstResponder(target)
    }

    /// Whether a first responder is `view` or inside it. A field editor answers for the
    /// control it is editing, which is what actually sits in the view tree.
    static func responder(_ responder: NSResponder?, isInside view: NSView) -> Bool {
        var candidate = responder as? NSView
        if let editor = candidate as? NSTextView, editor.isFieldEditor {
            candidate = editor.delegate as? NSView ?? candidate
        }
        return candidate?.isDescendant(of: view) ?? false
    }

    /// The view that should actually receive keystrokes for a pane.
    ///
    /// A pane's content is not always the thing that types: a shell pane wraps its terminal
    /// in a padded container, and the container deliberately refuses first-responder status.
    /// Handing the container to `makeFirstResponder` silently does nothing — which is how a
    /// split can leave the caret in the pane you just split away from.
    static func keyboardTarget(in view: NSView) -> NSView? {
        if let provider = view as? KeyboardTargetProviding,
           let preferred = provider.preferredKeyboardTarget,
           preferred.isDescendant(of: view) {
            return preferred
        }
        if view.acceptsFirstResponder { return view }
        for subview in view.subviews {
            if let found = keyboardTarget(in: subview) { return found }
        }
        return nil
    }

    /// Panes are laid out inside the window's content layout rect, so they clear the
    /// traffic lights, while the frosted backdrop still runs edge to edge behind the
    /// transparent titlebar. That is where the glass reading comes from: one continuous
    /// material, with the panes floating on it.
    var layoutBounds: CGRect {
        var result = windowLayoutBounds
        result.size.height = max(0, result.height - presentedInset)
        return result
    }

    private var windowLayoutBounds: CGRect {
        // A floating canvas is laid out in the place it was given, wherever in the
        // window that is.
        guard let window, !store.isFloating else { return bounds }
        if let topInset {
            var inset = bounds
            inset.origin.y += topInset
            inset.size.height = max(0, inset.height - topInset)
            inset.origin.x -= leadingTrim
            inset.size.width += leadingTrim
            return inset
        }
        // An untitled window has no `contentLayoutRect` to subtract — it reports the whole
        // frame — so the window bar's height is reserved explicitly. Without this the panes
        // slide up under the bar and the traffic lights.
        guard window.styleMask.contains(.titled) else {
            var inset = bounds
            inset.origin.y += Token.Space.titleBarHeight
            inset.size.height = max(0, inset.height - Token.Space.titleBarHeight)
            return inset
        }
        let clipped = bounds.intersection(convert(window.contentLayoutRect, from: nil))
        return clipped.isNull || clipped.height < 1 ? bounds : clipped
    }

    /// The last `LayoutStore.focusRevision` this canvas has SATISFIED — not merely been
    /// asked for. A re-assert then happens once per request rather than on every
    /// `updateNSView`: SwiftUI runs those constantly, and one that grabbed the keyboard
    /// every time would make the sidebar impossible to click.
    private var lastFocusRevision = 0

    /// A request that has been made and has NOT landed yet.
    ///
    /// The distinction is the whole fix for a session switch losing the keyboard. SwiftUI
    /// calls `updateNSView` on a brand-new representable BEFORE inserting its view into the
    /// window — measured at ~60ms before, which the one-turn deferral below loses by — so
    /// the reclaim that arrives with the new canvas fires while `window` is still nil and
    /// `focusFirstResponder` can do nothing. Spending the revision on that attempt made the
    /// request indistinguishable from a satisfied one, and nothing ever tried again: on
    /// launch the window's `didBecomeKey` covered it, but switching sessions in a window
    /// that is ALREADY key has no such second chance, so the shell could not be typed into.
    ///
    /// Kept pending instead, so every later opportunity — gaining a window, the window
    /// becoming key, the next sync — retries it.
    private var pendingFocusRevision: Int?

    /// For the tests that hold the once-per-request and retry-until-landed rules. Not
    /// `@testable`-only state: the properties they expose are private for a reason, and a
    /// read-only window onto them is cheaper than making the whole thing internal.
    var lastFocusRevisionForTesting: Int { lastFocusRevision }
    var pendingFocusRevisionForTesting: Int? { pendingFocusRevision }

    /// Put the caret back in the focused pane, one turn of the run loop from now.
    ///
    /// Deferred on purpose. The callers are all UI that has just been clicked — a sidebar
    /// row, a toolbar menu — and AppKit sets ITS first responder as part of finishing that
    /// click. Re-asserting synchronously means racing that; doing it a turn later means
    /// arriving after it. A turn is not always ENOUGH, which is what `pendingFocusRevision`
    /// is for.
    public func reclaimKeyboardFocus(revision: Int) {
        guard revision != lastFocusRevision else { return }
        pendingFocusRevision = revision
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.assertKeyboardFocus() }
        }
    }

    /// Try to take the keyboard, and spend a pending request only if it actually landed.
    /// The single entry point for every route back to the terminal.
    func assertKeyboardFocus() {
        noteFocusAttempt(landed: focusFirstResponder())
    }

    /// The bookkeeping half of `assertKeyboardFocus`, separated so a test can hold the rule
    /// without needing a key window — which a test process does not get.
    func noteFocusAttempt(landed: Bool) {
        guard landed, let pending = pendingFocusRevision else { return }
        pendingFocusRevision = nil
        lastFocusRevision = pending
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registerForDraggedTypes([PaneDragType.pasteboard])
        // A window that was not key when the canvas last synced never got its first
        // responder set — `focusFirstResponder` bails on exactly that condition — and
        // nothing re-ran it when the window came forward. AppKit then restores whatever it
        // had, which for a window that never had one is the window itself: a terminal on
        // screen with the caret nowhere, and keystrokes going into the void.
        //
        // Scoped to THIS window, and re-registered every time the view moves, so a canvas
        // that changes windows does not keep listening to the old one.
        keyObserver = window.map { window in
            NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { _ in
                    MainActor.assumeIsolated { [weak self] in self?.assertKeyboardFocus() }
                }
        }
        // Arriving in a window is the OTHER moment a canvas can act, and for a session
        // switch it is the only one: the window is already key, so `didBecomeKey` above
        // will never fire, and `updateNSView` ran before this view had a window at all.
        // Without this line the caret is left outside the canvas — see
        // `pendingFocusRevision`.
        if window != nil { assertKeyboardFocus() }
        contentRectObservation = window?.observe(\.contentLayoutRect, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.needsLayout = true
                self.overlay.needsLayout = true
            }
        }
        needsLayout = true
    }

    // MARK: Dragging destination

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateDrop(sender)
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateDrop(sender)
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        clearDropHighlight()
    }

    public override func draggingEnded(_ sender: NSDraggingInfo) {
        clearDropHighlight()
    }

    public override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        Self.pane(from: sender) != nil
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        performDrop(sender)
    }

    /// With a `topInset` the panes lie under the window's transparent titlebar, which is
    /// a safe area to everything in them: a pane's header, a SwiftUI view, was drawn that
    /// far down inside its pane. The titlebar covers nothing of a pane, so its share of
    /// the safe area is taken back off this view, and so off every pane in it.
    private func cancelTitlebarSafeArea() {
        let own = additionalSafeAreaInsets.top
        let titlebar = safeAreaInsets.top - own
        let wanted = topInset == nil || store.isFloating ? 0 : -titlebar
        if abs(wanted - own) > 0.5 { additionalSafeAreaInsets.top = wanted }
    }

    /// The sides of a pane that lie along the window's top or bottom edge, where a
    /// compact cell draws no hairline: against the top of the canvas when the canvas
    /// starts at the window's top — the compact grid —, and against its
    /// bottom when nothing, the session belt for one, is under the panes. Never a
    /// floating pane's, which is nowhere near either.
    private func openEdges(of frame: CGRect, in canvas: CGRect) -> PaneContainerView.Edges {
        guard !store.isFloating else { return [] }
        var edges: PaneContainerView.Edges = []
        if frame.minY <= canvas.minY + 0.5, canvas.minY <= bounds.minY + Self.edgeSlack {
            edges.insert(.top)
        }
        if frame.maxY >= canvas.maxY - 0.5, canvas.maxY >= bounds.maxY - Self.edgeSlack {
            edges.insert(.bottom)
        }
        return edges
    }

    /// How far inside the window's edge a pane still counts as on it.
    private static let edgeSlack: CGFloat = 4

    public override func layout() {
        super.layout()
        // The panes are about to be where they will be: what draws their shadows past
        // the canvas's edge lays itself out after this, in the same pass or the next.
        NotificationCenter.default.post(name: PaneShadowSpill.changed, object: self)
        cancelTitlebarSafeArea()
        let canvas = layoutBounds
        noteCanvasBounds(canvas)
        var metrics = store.metrics
        metrics.scale = window?.backingScaleFactor ?? 2
        // A floating canvas is its pane inside its frame: the same width of it on every
        // side, the top included, since no toolbar holds the pane off that edge here.
        if store.isFloating {
            metrics.padding = LayoutStore.floatFrameWidth
            metrics.edgeInset = 0
            metrics.topPadding = LayoutStore.floatFrameWidth
        }

        let result = UltraLayout.layout(displayTree, in: canvas, metrics: metrics)
        currentResult = result

        // Reading order, which is also ⌘1…⌘9 order — the number announced is the number
        // that focuses the pane. Assigned here because only the layout knows the order.
        for (index, paneID) in result.visualOrder.enumerated() {
            store.surfaces.surface(for: paneID).accessibilityOrdinal = index + 1
        }

        // Implicit CALayer animation off: a pane must track the cursor exactly during a
        // divider drag. Nothing animates while dragging.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (paneID, frame) in result.frames {
            guard let surface = store.surfaces.existingSurface(for: paneID) else { continue }
            surface.isHidden = false
            surface.frame = frame          // <- the entire rendering step
            let underCorner = cornerReserve > 0 && !store.isFloating
                && frame.minY < Self.cornerReserveDepth && frame.minX < cornerReserve
            surface.headerLeadingInset = underCorner ? cornerReserve - frame.minX : 0
            surface.openEdges = openEdges(of: frame, in: canvas)
        }
        for paneID in result.hidden {
            store.surfaces.existingSurface(for: paneID)?.isHidden = true
        }
        overlay.frame = bounds
        glassContainer.frame = bounds
        glassHost.frame = bounds
        CATransaction.commit()

        // None, on the canvas the keyboard is not in: one pane in the window reads focused.
        store.surfaces.setFocused(store.isActiveCanvas ? displayTree.focused : nil)
        store.surfaces.setCanClose(displayTree.paneCount > 1 || store.closesLastPane)
        store.surfaces.setZoom(displayTree.zoomed, canZoom: displayTree.paneCount > 1)
        overlay.update(result: result)
    }

    /// The bounds the last layout used, and the pending write of them to the store.
    private var laidOutBounds: CGRect?
    private var settleWork: DispatchWorkItem?

    /// Tell the store about new canvas bounds once they have STOPPED moving, not per frame.
    ///
    /// `LayoutStore.canvasBounds` is observed — the toolbar's Add Pane menu and the ⌘1…⌘9
    /// commands read it to decide what is enabled — so writing it on every layout made an
    /// animated resize (the sidebar collapsing, the tab belt arriving, a window being
    /// dragged) re-run the root view and the whole menu bar once per frame, on top of the
    /// layout itself. The first bounds go straight through: commands need real geometry
    /// from the start.
    ///
    /// Settling is also when a PTY hears its final size. Mid-animation resizes are
    /// throttled (`ResizeCoalescer`), so the last frame of one could be dropped, and only
    /// a window live-resize used to send the authoritative size afterwards — a shell could
    /// be left one row short after the sidebar or the belt moved.
    private func noteCanvasBounds(_ canvas: CGRect) {
        guard canvas != laidOutBounds else { return }
        let isFirst = laidOutBounds == nil
        laidOutBounds = canvas
        settleWork?.cancel()
        guard !isFirst else {
            store.canvasBounds = canvas
            return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let bounds = self.laidOutBounds else { return }
                self.settleWork = nil
                if self.store.canvasBounds != bounds { self.store.canvasBounds = bounds }
                self.store.onGeometrySettled?()
            }
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// Subviews are added and removed ONLY here, and only for panes that genuinely
    /// appeared or disappeared. A resize or a sibling split touches nothing.
    private func reconcile() {
        let live = Set(displayTree.paneIDs)
        let parent = paneParent
        for paneID in live where store.surfaces.existingSurface(for: paneID)?.superview !== parent {
            let surface = store.surfaces.surface(for: paneID)
            // Below the divider overlay when the canvas is the parent; inside the glass
            // host there is nothing to order against, and the overlay is not its sibling.
            if parent === self {
                addSubview(surface, positioned: .below, relativeTo: overlay)
            } else {
                parent.addSubview(surface)
            }
        }
        store.surfaces.prune(keeping: live)
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    /// Let go of the panes: this canvas is being taken down, its session's turn on screen over.
    ///
    /// The panes are the store's, not this view's, and survive it — that is the whole
    /// arrangement. But they were left parented HERE, so whether another session's panes
    /// could still be seen came down to how promptly this view left the window, which is
    /// SwiftUI's business and not something to rest a canvas on. Detached, they are out of
    /// the window the moment the session changes, whatever becomes of the view; the next
    /// canvas for their store adopts them in `reconcile()` exactly as it did before.
    ///
    /// Only the panes still parented here: a canvas already built for the same store has
    /// taken them, and they are not this one's to remove. Removed from the view tree, never
    /// released — releasing is what stops a shell.
    ///
    /// Also stops what would otherwise keep running on a view nobody can see: the inset's
    /// display link, which retains its target, and the pending write of settled bounds.
    func retire() {
        stopInsetTween()
        settleWork?.cancel()
        settleWork = nil
        for paneID in store.surfaces.activePanes {
            guard let surface = store.surfaces.existingSurface(for: paneID),
                  surface.isDescendant(of: self) else { continue }
            surface.removeFromSuperview()
        }
    }

    /// Install or remove the glass container, and keep its merge distance current.
    ///
    /// Switching it re-parents every pane, which `reconcile()` does on the next `sync()`.
    /// The panes themselves are untouched — a surface is never rebuilt, so a live PTY does
    /// not notice that its view moved to a different superview.
    private func applyGlassContainer() {
        glassContainer.spacing = Appearance.glassMergeSpacing
        let wanted = Appearance.mergesPaneGlass
        guard wanted != (glassContainer.superview === self) else { return }
        if wanted {
            glassContainer.frame = bounds
            glassHost.frame = bounds
            addSubview(glassContainer, positioned: .below, relativeTo: overlay)
        } else {
            glassContainer.removeFromSuperview()
        }
    }

    // MARK: - Pointer

    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let paneID = currentResult.pane(at: point) {
            store.focus(paneID)
            assertKeyboardFocus()
            NSAccessibility.post(element: self, notification: .focusedUIElementChanged)
        } else if store.movesWindowByMargin, let window {
            if event.clickCount == 2 {
                window.performTitleBarDoubleClick()
            } else {
                window.performDrag(with: event)
            }
            return
        }
        super.mouseDown(with: event)
    }
}

// MARK: - Dividers

/// Sits above the panes, takes the mouse only over a divider, and publishes each divider
/// as a real accessibility splitter so VoiceOver can resize panes with its standard
/// increment/decrement actions — no custom action required.
@MainActor
final class DividerOverlayView: NSView {
    weak var canvas: SplitCanvasView?
    private var dividers: [DividerFrame] = []
    private var axElements: [DividerAXElement] = []
    private var drag: DragSession?

    struct DragSession {
        let ref: DividerRef
        let axis: Axis
        let containerSize: CGFloat
        let startTree: LayoutTree
        let startPoint: CGPoint
        var applied: CGFloat = 0
        var mode: ResizeMode
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    private var result = LayoutResult()

    func update(result: LayoutResult) {
        self.result = result
        dividers = result.dividers
        rebuildAccessibilityElements()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    /// Transparent to the mouse except over a divider, so panes receive their own clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        result.divider(at: convert(point, from: superview)) != nil ? self : nil
    }

    override func resetCursorRects() {
        for divider in dividers {
            addCursorRect(divider.hitRect,
                          cursor: divider.axis == .horizontal ? .resizeLeftRight : .resizeUpDown)
        }
    }

    // MARK: Drag

    override func mouseDown(with event: NSEvent) {
        guard let canvas else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let divider = result.divider(at: point) else { return }

        if event.clickCount == 2 {
            canvas.store.apply("Equalize Panes") { $0.equalize(container: divider.ref.containerID) }
            return
        }

        drag = DragSession(ref: divider.ref,
                           axis: divider.axis,
                           containerSize: divider.containerSize,
                           startTree: canvas.store.tree,
                           startPoint: point,
                           mode: event.modifierFlags.contains(.option) ? .push : .hardStop)
    }

    override func mouseDragged(with event: NSEvent) {
        guard var session = drag, let canvas else { return }
        let point = convert(event.locationInWindow, from: nil)
        // ⌥ can be pressed mid-drag to switch into push mode.
        session.mode = event.modifierFlags.contains(.option) ? .push : .hardStop

        let travelled = session.axis == .horizontal
            ? point.x - session.startPoint.x
            : point.y - session.startPoint.y

        // Ask only for the delta not yet applied, so the divider stays glued to the
        // cursor instead of the cursor drifting away from a divider that has stopped.
        var working = canvas.dragTree ?? session.startTree
        let applied = working.resize(divider: session.ref,
                                     by: travelled - session.applied,
                                     containerSize: session.containerSize,
                                     minPaneSize: canvas.store.metrics.minPaneSize.size(along: session.axis),
                                     mode: session.mode)
        session.applied += applied
        drag = session
        canvas.dragTree = working
        canvas.needsLayout = true      // frames follow the cursor exactly; nothing animates
    }

    override func mouseUp(with event: NSEvent) {
        guard let canvas else { return }
        defer { drag = nil; canvas.dragTree = nil; canvas.needsLayout = true }
        guard drag != nil, let dragged = canvas.dragTree else { return }
        canvas.store.commitDrag(dragged)   // one undo entry for the whole drag
    }

    /// Esc cancels a drag and restores the starting fractions.
    func cancelDrag() {
        guard drag != nil, let canvas else { return }
        drag = nil
        canvas.dragTree = nil
        canvas.needsLayout = true
    }

    var isDragging: Bool { drag != nil }

    // MARK: Accessibility

    private func rebuildAccessibilityElements() {
        axElements = dividers.map { divider in
            let element = DividerAXElement()
            element.setAccessibilityRole(.splitter)
            element.setAccessibilityParent(self)
            element.setAccessibilityFrameInParentSpace(divider.hitRect)
            element.setAccessibilityValue(divider.fraction)
            element.setAccessibilityOrientation(divider.axis == .horizontal ? .vertical : .horizontal)
            element.setAccessibilityLabel(divider.axis == .horizontal
                                          ? "Vertical pane divider" : "Horizontal pane divider")
            element.divider = divider
            element.overlay = self
            return element
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityChildren() -> [Any]? { axElements }

    /// Nudge one divider — the standard VoiceOver splitter interaction.
    func nudge(_ divider: DividerFrame, by points: CGFloat) {
        guard let canvas else { return }
        canvas.store.apply("Resize Panes") {
            $0.resize(divider: divider.ref, by: points,
                      containerSize: divider.containerSize,
                      minPaneSize: canvas.store.metrics.minPaneSize.size(along: divider.axis)) != 0
        }
    }
}

/// AppKit delivers accessibility actions synchronously on the main thread but declares the
/// overrides nonisolated, so isolation is asserted rather than hopped — hopping would make
/// the action asynchronous and break VoiceOver's expectation of an immediate result.
/// `self` is never touched inside the assertion; only the two Sendable values it needs are.
final class DividerAXElement: NSAccessibilityElement, @unchecked Sendable {
    nonisolated(unsafe) var divider: DividerFrame?
    nonisolated(unsafe) weak var overlay: DividerOverlayView?

    override func accessibilityPerformIncrement() -> Bool { nudge(by: 16) }
    override func accessibilityPerformDecrement() -> Bool { nudge(by: -16) }

    private func nudge(by points: CGFloat) -> Bool {
        guard let divider, let overlay else { return false }
        MainActor.assumeIsolated { overlay.nudge(divider, by: points) }
        return true
    }
}

extension Color_Bridge {}
