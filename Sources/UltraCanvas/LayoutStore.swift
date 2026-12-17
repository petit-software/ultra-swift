import AppKit
import Observation
import UltraCore
import UltraDesign
import UltraLayout

/// The observable owner of one canvas: its tree, its pane surfaces, and its undo history.
///
/// Every user-facing verb lives here, so the menu, the command palette, and the keymap
/// all drive the same code. See the `keyboard-first` skill.
@MainActor
@Observable
public final class LayoutStore {
    public private(set) var tree: LayoutTree
    public var metrics: LayoutMetrics
    /// Chrome follows the terminal theme, so the window reads as ONE surface rather than
    /// light chrome bolted to a dark terminal. See docs/02-DESIGN-LANGUAGE.md.
    ///
    /// Writing it is what a theme change IS: the window's pinned appearance reads it, and
    /// the pane surfaces are pushed from it here, so no caller has to remember to do both.
    public var theme: TerminalTheme {
        didSet {
            guard theme != oldValue else { return }
            surfaces.apply(theme: theme)
            // A pane moved to a window of its own is still this session's, and wears its look.
            for window in paneWindows { window.theme = theme }
        }
    }
    /// What this window is. Shown in the window bar.
    /// The PROJECT's name. Persisted, and what a workspace is called in recents.
    public var workspaceTitle: String = "Ultra" {
        didSet { refreshWindowTitle() }
    }

    /// What the window and its TAB are called.
    ///
    /// Deliberately not the same thing as `workspaceTitle`. The project name is what a
    /// workspace IS and belongs in the document; the tab label is where you currently are,
    /// which is the question a row of tabs has to answer. They were one value, so every tab
    /// on a project read identically and none of them moved when a shell changed directory.
    ///
    /// Follows the FOCUSED pane, because that is the one being worked in — the same rule
    /// Terminal and iTerm use.
    public private(set) var windowTitle: String = "Ultra"
    public var workspaceSubtitle: String?
    /// The project this workspace is open on. Written into the document so the layout can be
    /// found again BY PATH the next time this project is opened.
    public var workspaceDirectory: String?
    /// Last laid-out canvas bounds, so commands can reason about geometry.
    public internal(set) var canvasBounds: CGRect = .zero

    /// Bounds for a canvas that has never been laid out — a session restored into the
    /// sidebar and not yet shown — so a split can be judged against something. Taken from
    /// the canvas that is on screen; the real ones replace them on first layout.
    public func assumeCanvasBounds(_ bounds: CGRect) {
        guard canvasBounds == .zero, bounds != .zero else { return }
        canvasBounds = bounds
    }

    /// Bumped when a pane's CONTENT is replaced while the tree stays the same.
    ///
    /// The canvas rebuilds surfaces only for panes it does not already have, which is what
    /// keeps a split from touching its siblings. Converting a pane changes nothing about the
    /// tree, so without this the canvas would correctly conclude there is nothing to do.
    public private(set) var surfaceRevision = 0

    /// Replace what a pane holds, keeping its id, its position and its size.
    ///
    /// The old surface is released — which is what stops a converted shell's PTY — and the
    /// next layout pass builds the replacement through the same factory chain as a new pane.
    public func replaceContent(of paneID: PaneID) {
        guard !isFixedArrangement else { SystemBeep.play(); return }
        surfaces.release(paneID)
        surfaceRevision += 1
    }

    @ObservationIgnored public let surfaces: PaneSurfaceStore
    /// How a pane's content is built. Kept so a canvas in a pane window builds through
    /// exactly the factories this one does.
    @ObservationIgnored private let makeSurface: (PaneID) -> PaneContent

    /// The session this canvas is a pane window of; nil for the session's own canvas. See
    /// "Pane windows" below.
    @ObservationIgnored public private(set) weak var owner: LayoutStore?
    /// The canvases this session has in windows of their own, held by the session's own
    /// store so they live and die with the session.
    @ObservationIgnored public private(set) var paneWindows: [LayoutStore] = []
    /// Whether this canvas floats over its session's canvas, in the same window, rather
    /// than standing in a window of its own. See "Floating panes" below.
    public fileprivate(set) var isFloating = false
    /// Whether a pane window's window stays over every other app's.
    public fileprivate(set) var keepsOnTop = false
    /// Where a floating canvas is, in its session's canvas's coordinates.
    public fileprivate(set) var floatFrame: CGRect = .zero
    /// Whether a floating canvas is being dragged: held, it follows the pointer exactly
    /// and may be pulled past an edge; let go, it springs to where it is kept.
    public fileprivate(set) var isFloatHeld = false
    /// Bumped on the SESSION's store when a pane starts or stops floating, and when the
    /// keyboard moves between the canvas and a pane floating over it: what the views of
    /// both observe.
    public fileprivate(set) var floatRevision = 0
    /// The floating canvas that has the keyboard, on the session's store; nil while the
    /// session's own canvas has it.
    @ObservationIgnored public fileprivate(set) weak var activeFloat: LayoutStore?
    /// The order floats were made in, which is the order the keyboard goes round them:
    /// their order front to back changes every time one is brought forward.
    @ObservationIgnored fileprivate var floatOrdinal = 0
    @ObservationIgnored fileprivate var nextFloatOrdinal = 0
    /// Where a float was when its header was picked up.
    @ObservationIgnored fileprivate var floatDragOrigin: CGRect?
    /// A pane window has been made: the app opens a window for it — unless it floats,
    /// which the canvas shows by itself.
    @ObservationIgnored public var onPaneWindowCreated: ((LayoutStore) -> Void)?
    /// This pane window is finished with — its panes went back, or its session closed —
    /// and its window should close.
    @ObservationIgnored public var onDismiss: (() -> Void)?
    /// Where each of this store's panes is away on loan — see "Visiting panes" below.
    @ObservationIgnored private var visitHosts: [PaneID: WeakStore] = [:]
    /// The store each pane shown here on loan belongs to.
    @ObservationIgnored private var visitorHomes: [PaneID: WeakStore] = [:]
    /// A pane shown here on loan has gone — home, or closed there. The host's cue to take
    /// it off whatever it was showing it in.
    @ObservationIgnored public var onVisitorLeft: ((PaneID) -> Void)?
    /// Whether this canvas's arrangement is computed rather than edited: the Agents
    /// overview, whose grid is whatever agents there are. Nothing is split, converted,
    /// moved to a window or replaced wholesale here — each would put a pane in the tree
    /// that nothing computed, and the next rebuild would throw it away. Closing, focusing,
    /// zooming, and moving panes about among themselves still work: those change which
    /// pane is where, which the overview reads back as its order.
    @ObservationIgnored public var isFixedArrangement = false
    @ObservationIgnored public let undoManager = UndoManager()
    @ObservationIgnored private var navigation = NavigationMemory()
    @ObservationIgnored private var nextPaneNumber = 0

    /// Where this workspace lives on disk. Nil means an unsaved scratch canvas.
    @ObservationIgnored public var storage: WorkspaceStorage?
    @ObservationIgnored public let workspaceID: UUID
    /// Last known window frame, so a window reopens where it was.
    @ObservationIgnored public var windowFrame: CGRect?

    /// The shell pane the user was last working in.
    ///
    /// `tree.focused` cannot answer this on its own: pressing a control in a TILE focuses
    /// that tile, so by the time a tile's "send to shell" runs, the focused pane is the tile
    /// doing the sending. Falling back to "the first shell in the layout" from there meant
    /// every send landed in the same pane forever, whichever one the user was actually
    /// typing in.
    ///
    /// Nil until a shell has been focused at least once, and never validated here — a pane
    /// can close, so the reader checks that it still exists.
    @ObservationIgnored public private(set) var lastFocusedShell: PaneID?

    /// The editor pane the user was last working in.
    ///
    /// Exactly the same problem `lastFocusedShell` solves, for exactly the same reason:
    /// clicking a row in the Git tile focuses the GIT tile, so by the time "show this diff"
    /// runs, the focused pane is the one doing the asking. Without this, every diff would
    /// land in the first editor in the layout for the rest of the session.
    @ObservationIgnored public private(set) var lastFocusedEditor: PaneID?

    /// Called when the tree changes, after persistence has been scheduled.
    @ObservationIgnored public var onChange: ((LayoutTree) -> Void)?
    /// Called once geometry has stopped moving — a divider drag committed, a window resize
    /// ended. From M2 this is where a PTY gets its authoritative size.
    @ObservationIgnored public var onGeometrySettled: (() -> Void)?

    public init(tree: LayoutTree,
                metrics: LayoutMetrics = .default,
                theme: TerminalTheme = .dark,
                workspaceID: UUID = UUID(),
                storage: WorkspaceStorage? = nil,
                makeSurface: @escaping (PaneID) -> PaneContent) {
        self.workspaceID = workspaceID
        self.storage = storage
        self.tree = tree
        self.metrics = metrics
        self.theme = theme
        self.makeSurface = makeSurface
        self.surfaces = PaneSurfaceStore(make: makeSurface)
        // `didSet` does not run during init, and a pane built before the first theme change
        // would otherwise wear the store's default rather than this window's.
        self.surfaces.apply(theme: theme)
        // A pane window restored from a document has no records until its canvas first lays
        // its panes out; its name is only known then.
        surfaces.onBuild = { [weak self] paneID in
            guard let self, tree.focused == paneID else { return }
            refreshWindowTitle()
        }
        // Header controls call exactly the same verbs as the menu and the palette.
        surfaces.actions.split = { [weak self] paneID, edge in self?.split(edge: edge, paneID: paneID) }
        surfaces.actions.close = { [weak self] paneID in self?.close(paneID) }
        surfaces.actions.focus = { [weak self] paneID in self?.focus(paneID) }
        surfaces.actions.zoom = { [weak self] paneID in self?.toggleZoom(paneID) }
        surfaces.actions.windowMove = { [weak self] paneID in self?.windowMove(for: paneID) }
        surfaces.actions.floatMove = { [weak self] paneID in self?.floatMove(for: paneID) }
        surfaces.actions.tearOff = { [weak self] paneID in
            guard let self, canMoveToNewWindow(paneID) else { return nil }
            return { [weak self] frame in self?.moveToNewWindow(paneID, frame: frame) }
        }
        surfaces.actions.movesWindow = { [weak self] in
            guard let self else { return false }
            return closesLastPane && tree.paneCount == 1
        }
        surfaces.actions.windowPin = { [weak self] in
            guard let self, isPaneWindow, !isFloating else { return nil }
            return (keepsOnTop, { [weak self] in
                guard let self else { return }
                setKeepsOnTop(!keepsOnTop)
            })
        }
        // A pane lent to this store whose home has released it: off this canvas, no
        // release of this store's own.
        surfaces.onEvicted = { [weak self] paneID in
            guard let self else { return }
            visitorHomes[paneID] = nil
            onVisitorLeft?(paneID)
        }
    }

    /// Teach the pane headers what a pane can become. The canvas has no idea what a "Todo"
    /// is; it lays out rectangles, so the list and the verb both come from the app.
    public func setPaneKinds(_ kinds: @escaping () -> [PaneKindChoice],
                             change: @escaping (PaneID, PaneRecord.Kind) -> Void) {
        surfaces.actions.kinds = kinds
        surfaces.actions.changeKind = change
    }

    public var layoutResult: LayoutResult {
        layout(tree, in: canvasBounds, metrics: metrics)
    }

    // MARK: - Mutation

    /// Apply a change, register undo for it, and notify.
    /// Opt-in tracing for diagnosing layout loss. `ULTRA_TRACE=1 swift run Ultra`.
    static let isTracing = ProcessInfo.processInfo.environment["ULTRA_TRACE"] == "1"

    func trace(_ message: @autoclosure () -> String) {
        guard Self.isTracing else { return }
        FileHandle.standardError.write(Data("[ultra] \(message())\n".utf8))
    }

    public func apply(_ name: String, _ change: (inout LayoutTree) -> Bool) {
        let previous = tree
        var candidate = tree
        guard change(&candidate), candidate != previous else { return }
        trace("apply \(name): \(previous.paneCount) -> \(candidate.paneCount) panes")
        tree = candidate
        registerUndo(from: previous, name: name)
        surfaces.prune(keeping: Set(candidate.paneIDs))
        persist()
        onGeometrySettled?()
        onChange?(candidate)
    }

    /// An undo entry whose undoing is a verb rather than a tree: moving a pane between
    /// windows cannot be undone by restoring a tree, because the pane's view went with it.
    /// `undo` registers its own opposite, so redo works the same way back.
    private func registerUndo(_ name: String, _ undo: @escaping (LayoutStore) -> Void) {
        undoManager.setActionName(name)
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { undo(store) }
        }
    }

    private func registerUndo(from previous: LayoutTree, name: String) {
        undoManager.setActionName(name)
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated {
                let redoFrom = store.tree
                store.tree = previous
                store.registerUndo(from: redoFrom, name: name)
                store.onChange?(previous)
            }
        }
    }

    /// Replace the whole canvas with another arrangement. A pane the new tree still names
    /// keeps its surface — and its process — where it now stands; every other pane is
    /// released, and the new ones are built through the factories from whatever records
    /// they now hold.
    ///
    /// The one verb behind "use the default layout" and "apply this layout to all
    /// projects". Not routed through `apply`: that registers an undo, and undoing this
    /// would restore a tree whose released panes no longer have processes, records or
    /// history behind them — a canvas of fresh shells wearing old ids. So the undo stack
    /// is emptied instead, and the confirmation this is reached through says so.
    public func adopt(tree newTree: LayoutTree) {
        guard newTree.validate().isEmpty, !isFixedArrangement else { return }
        trace("adopt: \(tree.paneCount) -> \(newTree.paneCount) panes")
        surfaces.prune(keeping: Set(newTree.paneIDs))
        tree = newTree
        undoManager.removeAllActions()
        navigation = NavigationMemory()
        if let last = lastFocusedShell, !newTree.contains(last) { lastFocusedShell = nil }
        if let last = lastFocusedEditor, !newTree.contains(last) { lastFocusedEditor = nil }
        refreshWindowTitle()
        persist()
        onGeometrySettled?()
        onChange?(newTree)
    }

    // MARK: - Commands

    @discardableResult
    public func split(edge: Edge, paneID: PaneID? = nil) -> Bool {
        let source = paneID ?? tree.focused
        guard !isFixedArrangement,
              canSplit(tree, pane: source, edge: edge, in: canvasBounds, metrics: metrics) else {
            SystemBeep.play()
            return false
        }
        let newPane = PaneID()
        apply("Split \(edge.actionName)") { $0.split(source, edge: edge, newPane: newPane) }
        return true
    }

    public func closeFocused() { close(tree.focused) }

    public func close(_ paneID: PaneID) {
        if closesLastPane, tree.paneIDs == [paneID], !surfaces.lockedOpen.contains(paneID) {
            owner?.closePaneWindow(self)
            return
        }
        guard tree.paneCount > 1 else { SystemBeep.play(); return }
        // A visitor that is the last pane of its own canvas: closing it here would empty
        // that canvas, so it is closed from home or not at all.
        guard !surfaces.lockedOpen.contains(paneID) else { SystemBeep.play(); return }
        navigation.forget(paneID)
        // Panes vanishing without the user asking is the worst failure this app can have,
        // so closes record where they came from. `ULTRA_TRACE=1 swift run Ultra`.
        trace("CLOSE \(paneID.uuidString.prefix(8)) from "
              + Thread.callStackSymbols.dropFirst(2).prefix(4)
                .map { $0.split(separator: " ").dropFirst(3).prefix(3).joined(separator: " ") }
                .joined(separator: " <- "))
        apply("Close Pane") { $0.close(paneID) }
    }

    /// Ask the canvas to put the caret back in the focused pane.
    ///
    /// The model is the only source of truth for "what does a keystroke act on", and the
    /// canvas re-asserts AppKit's first responder from it whenever the model changes. The
    /// hole that leaves is everything that takes first responder WITHOUT changing the model:
    /// clicking a sidebar row, opening a toolbar menu, dismissing a popover. Focus then sits
    /// outside the canvas with nothing to bring it back, which is a terminal you cannot type
    /// into.
    ///
    /// A counter rather than a call, because the canvas is an `NSView` the store must not
    /// hold: this is observed, so bumping it drives `updateNSView` exactly like a tree
    /// change does.
    public private(set) var focusRevision = 0

    public func reclaimKeyboardFocus() { focusRevision &+= 1 }

    /// The one place focus changes. Every other focus entry point funnels through here, so
    /// there is no way to move focus without it being persisted — that gap is why a
    /// restored window came back focused on the wrong pane.
    public func focus(_ paneID: PaneID) {
        guard tree.contains(paneID) else { return }
        // A pane focused on a floating canvas, or under one, takes the keyboard with it.
        activateCanvas()
        // Focusing the pane that is ALREADY focused is not a no-op: it is what ⌘1 does when
        // the caret has been left in the sidebar, and answering "you are already there" is
        // how the one keyboard route back from a lost first responder does nothing.
        guard paneID != tree.focused else {
            reclaimKeyboardFocus()
            return
        }
        // The pane being LEFT counts too. A restored window opens focused on a shell without
        // anyone clicking it, so the first thing that ever moves focus — pressing a control
        // in a tile — is also the only chance to record which shell was being worked in.
        noteShellFocus(tree.focused)
        tree.focused = paneID   // not a structural change: no undo entry
        noteShellFocus(paneID)
        refreshWindowTitle()
        persist()
    }

    /// Remember a focused SHELL, so a tile knows where to type. A pane with no surface yet
    /// has no record to read, which is why this is a no-op rather than a guess.
    private func noteShellFocus(_ paneID: PaneID) {
        switch surfaces.records[paneID]?.kind {
        case .shell, .agent: lastFocusedShell = paneID
        case .editor: lastFocusedEditor = paneID
        default: break
        }
    }

    /// Re-read the window title from the focused pane.
    ///
    /// Called on focus changes and whenever a pane reports a new directory. The surface
    /// store is not `@Observable`, so a record changing cannot drive this on its own — the
    /// value has to be pushed onto the store that IS observed, or the tab label silently
    /// stops following the shell.
    public func refreshWindowTitle() {
        let name = isPaneWindow ? paneName : surfaces.records[tree.focused]?.cwd
            .map { URL(fileURLWithPath: $0).lastPathComponent }
            .flatMap { $0.isEmpty ? nil : $0 }
        // A pane with no directory of its own — a tile — leaves the project name showing
        // rather than blanking the tab.
        let title = name ?? workspaceTitle
        // Called from every layout pass that builds a pane, and an observed property set to
        // the value it already holds still invalidates every view that reads it.
        if windowTitle != title { windowTitle = title }
    }

    /// A pane window is named for what its focused pane is SHOWING — the header's own title:
    /// the file an editor has open, the page a browser is on, the agent or folder a shell
    /// is in. A shell's title is a path, and a path is named by its last folder, the way
    /// the main window's tab is.
    private var paneName: String? {
        guard let title = surfaces.records[tree.focused]?.title, !title.isEmpty else { return nil }
        guard title.hasPrefix("/") || title.hasPrefix("~") else { return title }
        let last = URL(fileURLWithPath: title).lastPathComponent
        return last.isEmpty || last == "~" ? title : last
    }

    public func moveFocus(_ direction: Edge) {
        let frames = layoutResult.frames
        guard let target = focusTarget(from: tree.focused, direction: direction,
                                       frames: frames, memory: navigation) else {
            SystemBeep.play()
            return
        }
        navigation.record(from: tree.focused, to: target, edge: direction)
        focus(target)
    }

    /// ⇧⌥⌘→ trades the focused pane with its neighbour on the right — the keyboard's way
    /// of what a drag onto the middle of that pane does. The pane keeps the keyboard and
    /// goes with it, so pressing again carries it on.
    public func swapFocused(_ direction: Edge) {
        guard let target = focusTarget(from: tree.focused, direction: direction,
                                       frames: layoutResult.frames, memory: navigation) else {
            SystemBeep.play()
            return
        }
        swap(tree.focused, target)
    }

    public func focusPane(atVisualIndex index: Int) {
        let order = layoutResult.visualOrder
        guard order.indices.contains(index) else { SystemBeep.play(); return }
        focus(order[index])
    }

    /// ⌃⌘→ grows the focused pane rightwards by moving the divider on its right edge.
    /// `points` is always positive-means-grow; the sign flip depends on which side of the
    /// divider the pane sits on.
    public func resizeFocused(_ edge: Edge, by points: CGFloat) {
        guard let divider = tree.nearestDivider(to: tree.focused, edge: edge, in: layoutResult) else {
            SystemBeep.play()
            return
        }
        let delta = (edge == .right || edge == .bottom) ? points : -points
        let minimum = metrics.minPaneSize.size(along: divider.axis)
        apply("Resize Panes") {
            $0.resize(divider: divider.ref, by: delta,
                      containerSize: divider.containerSize, minPaneSize: minimum) != 0
        }
    }

    /// Committed once per drag, so a drag is a single undo entry.
    public func commitDrag(_ dragged: LayoutTree) {
        apply("Resize Panes") { current in
            guard current != dragged else { return false }
            current = dragged
            return true
        }
        onGeometrySettled?()
    }

    /// Fill the canvas with a pane — the focused one unless named — or bring the others
    /// back. A pane zoomed from its header takes focus first: it is about to be the only
    /// pane on screen, and keystrokes going to one that is hidden is a lost caret.
    public func toggleZoom(_ paneID: PaneID? = nil) {
        let pane = paneID ?? tree.focused
        guard tree.paneCount > 1, tree.contains(pane) else { SystemBeep.play(); return }
        focus(pane)
        apply("Zoom Pane") { $0.toggleZoom(pane); return true }
    }

    public func equalizeFocusedContainer() {
        guard let path = tree.root.path(toPane: tree.focused), !path.isEmpty else { return }
        let containerID = tree.root[Array(path.dropLast())].id
        apply("Equalize Panes") { $0.equalize(container: containerID) }
    }

    public func equalizeAll() {
        apply("Equalize All Panes") { $0.equalizeAll(); return true }
    }

    /// Every row of side-by-side panes shared out evenly — three columns a third each —
    /// with the heights of stacked panes left as they are. See `LayoutTree.equalize(axis:)`.
    public func equalizeColumns() {
        apply("Equalize Column Widths") { $0.equalize(axis: .horizontal) }
    }

    /// The other way round: every stack of panes shared out evenly — two in a column half
    /// each, three a third — with the widths of side-by-side panes left as they are.
    public func equalizeRows() {
        apply("Equalize Row Heights") { $0.equalize(axis: .vertical) }
    }

    public func move(_ paneID: PaneID, toEdgeOf target: PaneID, edge: Edge) {
        apply("Move Pane") { $0.move(paneID, toEdgeOf: target, edge: edge) }
    }

    public func swap(_ a: PaneID, _ b: PaneID) {
        apply("Swap Panes") { $0.swap(a, b) }
    }

    /// Move a pane to one edge of the whole canvas, spanning that side.
    public func move(_ paneID: PaneID, toRootEdge edge: Edge) {
        apply("Move Pane to Edge") { $0.move(paneID, toRootEdge: edge) }
    }

    /// Perform whatever a drop resolved to. One entry point, so the drag handler does not
    /// have to know which of three operations a zone corresponds to.
    public func apply(_ target: DropTarget) {
        switch target {
        case .swap(let other): swap(tree.focused, other)
        case .edge(let other, let edge): move(tree.focused, toEdgeOf: other, edge: edge)
        case .root(let edge): move(tree.focused, toRootEdge: edge)
        }
    }

    /// The same, for a drag that names its own pane rather than using the focused one.
    public func apply(_ target: DropTarget, dragging paneID: PaneID) {
        switch target {
        case .swap(let other): swap(paneID, other)
        case .edge(let other, let edge): move(paneID, toEdgeOf: other, edge: edge)
        case .root(let edge): move(paneID, toRootEdge: edge)
        }
    }
}

// MARK: - Persistence

extension LayoutStore {
    /// The workspace exactly as it should come back.
    public var document: WorkspaceDocument {
        var document = WorkspaceDocument(id: workspaceID,
                                         directory: workspaceDirectory,
                                         title: workspaceTitle,
                                         subtitle: workspaceSubtitle,
                                         tree: tree,
                                         panes: [:],
                                         windowFrame: windowFrame,
                                         themeID: theme.id,
                                         paneWindows: paneWindows.map {
                                             PaneWindowLayout(tree: $0.tree,
                                                              frame: $0.isFloating ? $0.floatFrame
                                                                                   : $0.windowFrame,
                                                              floats: $0.isFloating,
                                                              keepsOnTop: $0.keepsOnTop)
                                         })
        // Ensure every pane in the tree has a record, even one never yet materialised.
        for paneID in tree.paneIDs {
            // `surfaceRecord`, not `records`: a pane away on loan reports its folder to
            // the canvas showing it, and that is the record worth writing.
            document.setRecord(surfaces.surfaceRecord(for: paneID), for: paneID)
        }
        for window in paneWindows {
            for paneID in window.tree.paneIDs {
                document.setRecord(window.surfaces.records[paneID]
                                       ?? window.surfaces.surfaceRecord(for: paneID),
                                   for: paneID)
            }
        }
        return document
    }

    /// Debounced write. Structural changes and focus changes both persist; divider drags
    /// persist once, on commit, because that is where the model is written.
    public func persist(_ reason: String = #function) {
        // A pane window has no document of its own: it is a part of its session's.
        if let owner { owner.persist(reason); return }
        guard let storage else { return }
        let document = document
        trace("persist \(document.tree.paneCount) panes (from \(reason))")
        storage.scheduleSave(document)
    }

    /// Write immediately. Called on termination, where a debounce would lose the last edit.
    public func persistNow() {
        if let owner { owner.persistNow(); return }
        guard let storage else { return }
        storage.flush()
        try? storage.saveNow(document)
    }

    public func noteWindowFrame(_ frame: CGRect) {
        guard windowFrame != frame else { return }
        windowFrame = frame
        persist()
        onGeometrySettled?()
    }
}

extension Edge {
    /// Menu- and undo-friendly name: "Undo Split Right" reads better than "Undo Split".
    public var actionName: String {
        switch self {
        case .left: "Left"
        case .right: "Right"
        case .top: "Up"
        case .bottom: "Down"
        }
    }
}

// MARK: - Pane windows

/// A pane moved out of its window into one of its own.
///
/// It stays in its SESSION. The window holds a canvas of its own — a `LayoutStore` with the
/// same workspace id, building through the same factories, persisting into the same
/// document — so the pane keeps its shell, its project, its agent socket and every
/// Registry lookup that goes by workspace. What moves is the view: the live surface is
/// handed from one `PaneSurfaceStore` to the other (`handOver`), never released and never
/// rebuilt, which is the one rule this app does not bend — a pane's process outlives every
/// layout change, and a window is a layout change.
///
/// Only the session's own canvas sends panes out, and it holds every pane window it made.
/// Closing a pane window brings its panes back rather than stopping them; closing the
/// SESSION stops them with the rest.
extension LayoutStore {
    public var isPaneWindow: Bool { owner != nil }

    /// What macOS calls this canvas's window — in the Dock's menu, the Window menu and
    /// Mission Control. The main window is the app's, so it is "Ultra"; a pane window is
    /// its pane's, so it takes the name the pane's header shows (`windowTitle`), which is
    /// how two windows of one app are told apart in a list of them.
    public var systemWindowTitle: String { isPaneWindow ? windowTitle : "Ultra" }

    /// Whether closing the last pane here is a thing to do: in a window of its own it
    /// closes the window with it. Anywhere else the last pane stays.
    var closesLastPane: Bool { isPaneWindow && !isFloating }

    /// Whether the margin round the panes is something to take the window by: a pane's own
    /// window, which has no bar.
    var movesWindowByMargin: Bool { isPaneWindow && !isFloating }

    /// The last pane of a pane window closed: its process stops, like any closed pane's,
    /// and the window goes. Closing the WINDOW is the other thing — that docks its panes.
    fileprivate func closePaneWindow(_ window: LayoutStore) {
        guard window.owner === self else { return }
        let layout = PaneWindowLayout(tree: window.tree, frame: window.windowFrame,
                                      keepsOnTop: window.keepsOnTop)
        trace("CLOSE pane window")
        window.surfaces.prune(keeping: [])
        dissolve(window)
        persist()
        onGeometrySettled?()
        // Undone like any other close: the pane built again, where it was.
        registerUndo("Close Pane") { store in
            store.restorePaneWindows([layout])
            store.persist()
            store.registerUndo("Close Pane") { store in
                guard let window = store.paneWindows.first(where: {
                    !$0.isFloating && $0.tree.paneIDs == layout.tree.paneIDs
                }) else { return }
                store.closePaneWindow(window)
            }
        }
        reclaimKeyboardFocus()
    }

    /// The session's own store, whichever canvas this is.
    public var session: LayoutStore { owner ?? self }

    /// The canvas that has this pane — the session's, one of its pane windows', or the
    /// store the pane is visiting, since that is where its surface is and where a change
    /// to its header has to land.
    public func holder(of paneID: PaneID) -> LayoutStore? {
        let session = session
        for store in [session] + session.paneWindows {
            if let host = store.visitHosts[paneID]?.store { return host }
            if store.tree.contains(paneID) || store.surfaces.existingSurface(for: paneID) != nil {
                return store
            }
        }
        return nil
    }

    /// Whether this pane can go to a window of its own: it is on the session's canvas, and
    /// it is not the last pane there — a canvas with nothing on it is a window with
    /// nothing in it.
    public func canMoveToNewWindow(_ paneID: PaneID? = nil) -> Bool {
        let paneID = paneID ?? tree.focused
        return !isPaneWindow && !isFixedArrangement && tree.contains(paneID) && tree.paneCount > 1
    }

    /// Move a pane into a new window of its own. Undoable: ⌘Z in the main window brings
    /// it back to where it was, while it is still in that window.
    ///
    /// `frame` is where on screen the window opens — where a dragged pane was let go.
    /// Without one it opens where macOS puts a new window.
    @discardableResult
    public func moveToNewWindow(_ paneID: PaneID? = nil, frame: CGRect? = nil) -> LayoutStore? {
        let paneID = paneID ?? tree.focused
        guard canMoveToNewWindow(paneID) else { SystemBeep.play(); return nil }
        let previous = tree
        trace("MOVE TO WINDOW \(paneID.uuidString.prefix(8))")
        guard let window = sendToNewWindow([paneID], frame: frame) else { return nil }
        registerUndo("Move Pane to New Window") { store in
            guard let window = store.paneWindows.first(where: { $0.tree.contains(paneID) })
            else { return }
            store.takeBack([paneID], from: window, restoring: previous)
        }
        return window
    }

    /// Bring a pane in a pane window back to the session's canvas, beside the pane that
    /// has focus there. The window closes when it has nothing left.
    public func moveBackToMainWindow(_ paneID: PaneID? = nil) {
        let paneID = paneID ?? tree.focused
        guard let owner, tree.contains(paneID) else { SystemBeep.play(); return }
        owner.takeBack([paneID], from: self)
    }

    /// Whether a pane dragged onto this canvas from elsewhere can land on it: it is in a
    /// window of its own, and this is the canvas it came from. A pane of another session
    /// has another session's shell, folder and document, and is not taken.
    public func canReceive(_ paneID: PaneID) -> Bool {
        !isPaneWindow && !isFixedArrangement && paneWindow(holding: paneID) != nil
    }

    /// Take a pane in a window of its own back to the place it was dropped on.
    public func receive(_ paneID: PaneID, at target: DropTarget) {
        guard canReceive(paneID), let window = paneWindow(holding: paneID) else {
            SystemBeep.play()
            return
        }
        takeBack([paneID], from: window, at: target)
    }

    private func paneWindow(holding paneID: PaneID) -> LayoutStore? {
        paneWindows.first { !$0.isFloating && $0.tree.contains(paneID) }
    }

    /// Keep this pane window's window over every other app's, or stop.
    public func setKeepsOnTop(_ keeps: Bool) {
        guard isPaneWindow, !isFloating else { SystemBeep.play(); return }
        guard keepsOnTop != keeps else { return }
        keepsOnTop = keeps
        persist()
    }

    /// The smallest window a dragged-out pane opens in.
    static let minTornOffSize = CGSize(width: 420, height: 300)

    /// Where the window of a pane let go at `point` opens: the pane's own size and the
    /// margin round it, its header under the pointer, all of it on the screen.
    static func tornOffFrame(pane: CGSize, at point: CGPoint, visible: CGRect,
                             margin: CGFloat = Appearance.canvasPadding) -> CGRect {
        let size = CGSize(width: min(max(pane.width + margin * 2, minTornOffSize.width), visible.width),
                          height: min(max(pane.height + margin * 2, minTornOffSize.height), visible.height))
        let x = point.x - min(160, size.width / 2)
        let y = point.y + margin + Token.Space.tileHeaderHeight / 2 - size.height
        return CGRect(x: min(max(x, visible.minX), visible.maxX - size.width).rounded(),
                      y: min(max(y, visible.minY), visible.maxY - size.height).rounded(),
                      width: size.width.rounded(), height: size.height.rounded())
    }

    /// Every pane of a pane window back to the session's canvas: what closing the window
    /// does. Nothing stops.
    public func returnAllPanes() {
        owner?.takeBack(tree.paneIDs, from: self)
    }

    /// The pane's window entry for its header menu: out to a window of its own, or back.
    /// Back wears the arrows pointing IN, the same glyph as the pane window's own control
    /// and the menu item, so the three read as one verb.
    func windowMove(for paneID: PaneID) -> (title: String, symbol: String, run: () -> Void)? {
        // A floating pane docks from the header's own menu: see `floatMove`.
        if isFloating { return nil }
        if isPaneWindow {
            return ("Dock In", "arrow.up.right.and.arrow.down.left", { [weak self] in
                self?.moveBackToMainWindow(paneID)
            })
        }
        guard canMoveToNewWindow(paneID) else { return nil }
        return ("Move Pane to New Window", "macwindow", { [weak self] in self?.moveToNewWindow(paneID) })
    }

    /// Pane windows from a saved document, before any of their panes is built: the panes
    /// come up through the factories when each window's canvas first lays them out. A
    /// layout naming a pane the main canvas already has is skipped — one pane, one place.
    public func restorePaneWindows(_ layouts: [PaneWindowLayout]) {
        var placed = Set(tree.paneIDs)
        for layout in layouts where placed.isDisjoint(with: layout.tree.paneIDs) {
            placed.formUnion(layout.tree.paneIDs)
            let window = makePaneWindow(tree: layout.tree, frame: layout.frame?.rect,
                                        floating: layout.floats == true)
            window.keepsOnTop = layout.keepsOnTop == true
            onPaneWindowCreated?(window)
            floatRevision &+= 1
        }
    }

    /// The session is closing: every pane in its pane windows stops with it, and the
    /// windows close.
    public func closePaneWindows() {
        for window in paneWindows {
            window.surfaces.prune(keeping: [])
            dissolve(window)
        }
    }

    // MARK: Moving panes between canvases

    /// A pane window of this session, on `tree`. Not announced: the caller does that once
    /// the panes are in it, or a canvas laid out at once would build them a second time.
    private func makePaneWindow(tree: LayoutTree, frame: CGRect?,
                                floating: Bool = false) -> LayoutStore {
        let window = LayoutStore(tree: tree, metrics: metrics, theme: theme,
                                 workspaceID: workspaceID, storage: nil,
                                 makeSurface: makeSurface)
        window.owner = self
        if floating {
            window.isFloating = true
            window.surfaces.floats = true
            window.floatOrdinal = nextFloatOrdinal
            nextFloatOrdinal += 1
            window.floatFrame = frame ?? nextFloatFrame()
            // Its header moves it rather than picking the pane up.
            window.surfaces.actions.floatDrag = { [weak window] _, translation, ended in
                window?.dragFloat(by: translation, ended: ended)
            }
        } else {
            window.windowFrame = frame
        }
        window.workspaceTitle = workspaceTitle
        window.workspaceSubtitle = workspaceSubtitle
        window.workspaceDirectory = workspaceDirectory
        // The same process teardown and the same settled-size commit as the session's own
        // panes: a pane closed in a pane window stops its shell like any other.
        window.surfaces.onRelease = surfaces.onRelease
        window.onGeometrySettled = onGeometrySettled
        window.surfaces.actions.kinds = surfaces.actions.kinds
        paneWindows.append(window)
        return window
    }

    /// Panes of this canvas into one new pane window, side by side. No undo entry: the
    /// callers register their own.
    fileprivate func sendToNewWindow(_ panes: [PaneID], floating: Bool = false,
                                     frame: CGRect? = nil) -> LayoutStore? {
        let moving = panes.filter(tree.contains)
        guard let first = moving.first, moving.count < tree.paneCount else { return nil }
        var windowTree = LayoutTree(single: first)
        var candidate = tree
        for paneID in moving {
            // Built now if it never has been, so there is a live surface to hand over
            // rather than a pane the new window would build a second time.
            _ = surfaces.surface(for: paneID)
            if paneID != first { windowTree.split(windowTree.focused, edge: .right, newPane: paneID) }
            candidate.close(paneID)
        }
        let window = makePaneWindow(tree: windowTree, frame: frame, floating: floating)
        for paneID in moving { surfaces.handOver(paneID, to: window.surfaces) }
        // Named once its pane's record has come across with it.
        window.refreshWindowTitle()
        commitWithoutUndo(candidate)
        onPaneWindowCreated?(window)
        if floating { floatRevision &+= 1 }
        return window
    }

    /// Take panes from a pane window into this canvas.
    ///
    /// Into `restoring` when given — the tree as it was before the pane left, which is how
    /// an undo puts it back exactly — else at `target`, where a drag dropped it, and
    /// otherwise each beside the focused pane.
    fileprivate func takeBack(_ panes: [PaneID], from window: LayoutStore,
                              restoring: LayoutTree? = nil, at target: DropTarget? = nil) {
        guard window.owner === self else { return }
        let moving = panes.filter(window.tree.contains)
        guard !moving.isEmpty else { return }
        // What an undo of this sends them back out as: floating where they were, or a window.
        let floated = window.isFloating
        let frame = floated ? window.floatFrame : window.windowFrame
        var candidate = restoring ?? tree
        for paneID in moving {
            // A pane the window never built has no surface to hand over; this canvas
            // builds it when it lays it out, as a restore would.
            window.surfaces.handOver(paneID, to: surfaces)
            if restoring == nil, !Self.insert(paneID, into: &candidate, at: target) {
                candidate.split(candidate.focused, edge: .right, newPane: paneID)
            }
        }
        if let last = moving.last { candidate.focused = last }
        let remaining = window.tree.paneIDs.filter { !moving.contains($0) }
        if remaining.isEmpty {
            dissolve(window)
        } else {
            var shrunk = window.tree
            for paneID in moving { shrunk.close(paneID) }
            // The window's own history names the panes that just left it, and undoing
            // into one of them would build a second shell on the same id.
            window.undoManager.removeAllActions()
            window.commitWithoutUndo(shrunk)
        }
        commitWithoutUndo(candidate)
        if restoring == nil {
            registerUndo(floated ? "Dock Pane" : "Dock In") { store in
                guard let window = store.sendToNewWindow(moving, floating: floated,
                                                         frame: frame)
                else { return }
                store.registerUndo("Dock In") { store in
                    store.takeBack(moving, from: window, at: target)
                }
            }
        } else {
            registerUndo(floated ? "Float Pane" : "Move Pane to New Window") { store in
                guard let window = store.sendToNewWindow(moving, floating: floated,
                                                         frame: frame)
                else { return }
                store.registerUndo(floated ? "Float Pane" : "Move Pane to New Window") { store in
                    store.takeBack(moving, from: window, restoring: restoring)
                }
            }
        }
        reclaimKeyboardFocus()
    }

    /// A pane from another canvas into `tree` where it was dropped. False when there is no
    /// such place — none was given, or the pane it names has closed since.
    private static func insert(_ paneID: PaneID, into tree: inout LayoutTree,
                               at target: DropTarget?) -> Bool {
        switch target {
        case .root(let edge): tree.insert(paneID, atRootEdge: edge)
        case .edge(let other, let edge):
            tree.contains(other) && tree.split(other, edge: edge, newPane: paneID)
        case .swap, nil: false
        }
    }

    /// Forget a pane window and close it. Its panes have gone elsewhere, or the caller
    /// has released them.
    private func dissolve(_ window: LayoutStore) {
        paneWindows.removeAll { $0 === window }
        window.owner = nil
        if window.isFloating {
            // The keyboard goes back to the canvas it floated over.
            if activeFloat === window { activeFloat = nil }
            floatRevision &+= 1
        }
        window.onDismiss?()
    }

    /// Replace the tree without an undo entry: for a move whose undo is a verb.
    private func commitWithoutUndo(_ candidate: LayoutTree) {
        guard candidate != tree else { return }
        tree = candidate
        surfaces.prune(keeping: Set(candidate.paneIDs))
        refreshWindowTitle()
        persist()
        onGeometrySettled?()
        onChange?(candidate)
    }
}

// MARK: - Floating panes

/// A pane lifted off the tiling to float over it, in the same window, wherever it is put.
///
/// A floating pane is a pane window without the window: the same canvas of its own, held
/// by the session's store, with the same hand-over of the live surface out and back — so
/// the same view and the same process throughout, and the same place in the document. The
/// only differences are who shows it (the session's canvas, over its panes, rather than a
/// window the app opens) and what its frame means (a place on that canvas).
///
/// Two canvases in one window means the keyboard has two places to be, and the model has
/// to say which: `activeFloat` on the session's store. A canvas takes the first responder
/// only while it is the active one, and the Pane menu acts on `activeCanvas`.
extension LayoutStore {
    /// The canvases floating over this session's, back to front.
    public var floats: [LayoutStore] { paneWindows.filter(\.isFloating) }

    /// The canvas the keyboard is in: a floating one, or the session's own.
    public var activeCanvas: LayoutStore { activeFloat ?? self }

    /// Whether this canvas is the one that should hold the window's first responder. A
    /// pane window in a window of its own always is; of a session's canvas and the panes
    /// floating over it, exactly one is.
    public var isActiveCanvas: Bool {
        if let owner { return !isFloating || owner.activeFloat === self }
        return activeFloat == nil
    }

    /// Give this canvas the keyboard — a floating one comes to the front as it does.
    public func activateCanvas() {
        if let owner {
            guard isFloating, owner.activeFloat !== self else { return }
            owner.activeFloat = self
            owner.paneWindows.removeAll { $0 === self }
            owner.paneWindows.append(self)
            owner.floatRevision &+= 1
        } else {
            guard activeFloat != nil else { return }
            activeFloat = nil
            floatRevision &+= 1
        }
        reclaimKeyboardFocus()
    }

    /// Whether there is another canvas for the keyboard to go to: a pane floats here.
    public var canCycleCanvas: Bool { !session.floats.isEmpty }

    /// The keyboard to the next canvas of the session: from the tiling to each floating
    /// pane in turn, back to front, and round to the tiling again. The way in and out of
    /// a floating pane without a pointer — moving focus by direction stays on one canvas.
    /// The order is the one they were floated in.
    public func cycleCanvas() {
        let session = session
        // In the order they were floated, not front to back: activating one brings it to
        // the front, and a round that reshuffled as it went would skip some.
        let canvases = [session] + session.floats.sorted { $0.floatOrdinal < $1.floatOrdinal }
        guard canvases.count > 1 else { SystemBeep.play(); return }
        let current = canvases.firstIndex { $0 === session.activeCanvas } ?? 0
        if current + 1 < canvases.count {
            canvases[current + 1].activateCanvas()
        } else {
            session.activateCanvas()
        }
    }

    /// Whether this pane can float: the rule for a window of its own. It is on the
    /// session's canvas, and not the last pane there.
    public func canFloat(_ paneID: PaneID? = nil) -> Bool { canMoveToNewWindow(paneID) }

    /// Lift a pane off the tiling to float over it. Undoable, like its move to a window.
    @discardableResult
    public func floatPane(_ paneID: PaneID? = nil) -> LayoutStore? {
        let paneID = paneID ?? tree.focused
        guard canFloat(paneID) else { SystemBeep.play(); return nil }
        let previous = tree
        trace("FLOAT \(paneID.uuidString.prefix(8))")
        guard let float = sendToNewWindow([paneID], floating: true) else { return nil }
        registerUndo("Float Pane") { store in
            guard let float = store.paneWindows.first(where: { $0.tree.contains(paneID) })
            else { return }
            store.takeBack([paneID], from: float, restoring: previous)
        }
        float.activateCanvas()
        return float
    }

    /// Put a floating pane back in the tiling, beside the pane focused there.
    public func dockPane(_ paneID: PaneID? = nil) {
        guard isFloating else { SystemBeep.play(); return }
        moveBackToMainWindow(paneID)
    }

    /// The pane's entry for its header's menu: off the tiling, or back into it. Nil where
    /// neither applies — a pane in a window of its own, or the last one on its canvas.
    func floatMove(for paneID: PaneID) -> (title: String, symbol: String, run: () -> Void)? {
        if isFloating {
            return ("Dock Pane", "rectangle.split.2x1", { [weak self] in self?.dockPane(paneID) })
        }
        guard canFloat(paneID) else { return nil }
        return ("Float Pane", "macwindow.on.rectangle", { [weak self] in self?.floatPane(paneID) })
    }

    /// Move or resize a floating canvas. `settled` once the drag is over: that is when it
    /// is written down and its shell hears its final size.
    public func setFloatFrame(_ frame: CGRect, settled: Bool = true) {
        guard isFloating, let owner else { return }
        // While it is held it can be pulled a little past an edge, against a pull back;
        // let go, it is where the canvas keeps it, and the view springs it there.
        let placed = settled ? Self.floatFrame(frame, fitting: owner.canvasBounds)
                             : Self.floatFrame(frame, pulledPast: owner.canvasBounds)
        if isFloatHeld == settled { isFloatHeld = !settled }
        if floatFrame != placed { floatFrame = placed }
        guard settled else { return }
        persist()
        onGeometrySettled?()
    }

    /// The header was dragged: the canvas goes with it.
    fileprivate func dragFloat(by translation: CGSize, ended: Bool) {
        let origin = floatDragOrigin ?? floatFrame
        floatDragOrigin = ended ? nil : origin
        setFloatFrame(origin.offsetBy(dx: translation.width, dy: translation.height),
                      settled: ended)
    }

    /// The smallest a floating canvas gets: a header that can be read and a few lines.
    public static let minFloatSize = CGSize(width: 260, height: 180)

    /// The width of the frame round a floating pane: what it is picked up and moved by.
    /// Part of its frame, so `floatMargin` is measured to the frame's outer edge.
    public static let floatFrameWidth: CGFloat = 8

    /// How far inside the canvas's edges a floating pane is kept.
    public static let floatMargin: CGFloat = 16

    /// A floating frame as the canvas can show it: wholly on the canvas, `floatMargin`
    /// inside its edges. One dragged past an edge comes to rest against that margin —
    /// nothing of it is ever off the canvas, under the sidebar or the window's bar. No
    /// smaller than `minFloatSize` while the canvas has room for that, and never larger
    /// than the canvas less its margins. A canvas that has not been laid out fits
    /// everything.
    public static func floatFrame(_ frame: CGRect, fitting canvas: CGRect) -> CGRect {
        var frame = frame.standardized
        frame.size.width = max(frame.width, minFloatSize.width)
        frame.size.height = max(frame.height, minFloatSize.height)
        let room = canvas.insetBy(dx: floatMargin, dy: floatMargin)
        guard canvas.width > 0, canvas.height > 0, room.width > 0, room.height > 0 else { return frame }
        frame.size.width = min(frame.width, room.width)
        frame.size.height = min(frame.height, room.height)
        frame.origin.x = min(max(frame.minX, room.minX), room.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, room.minY), room.maxY - frame.height)
        return frame
    }

    /// A frame being dragged: where the canvas would keep it, and a quarter of however
    /// far past that it has been pulled — the give of something on a spring.
    public static func floatFrame(_ frame: CGRect, pulledPast canvas: CGRect) -> CGRect {
        var fitted = floatFrame(frame, fitting: canvas)
        fitted.origin.x += (frame.standardized.minX - fitted.minX) * 0.25
        fitted.origin.y += (frame.standardized.minY - fitted.minY) * 0.25
        return fitted
    }

    /// Where the next pane to float goes: the middle of the canvas, stepped down and
    /// right of the ones already floating so none hides another exactly.
    fileprivate func nextFloatFrame() -> CGRect {
        let canvas = canvasBounds
        let step = CGFloat(floats.count % 6) * 26
        guard canvas.width > 0, canvas.height > 0 else {
            return CGRect(x: 80 + step, y: 80 + step, width: 640, height: 420)
        }
        let size = CGSize(width: max(Self.minFloatSize.width, min(900, (canvas.width * 0.55).rounded())),
                          height: max(Self.minFloatSize.height, min(640, (canvas.height * 0.6).rounded())))
        return Self.floatFrame(CGRect(x: (canvas.midX - size.width / 2).rounded() + step,
                                      y: (canvas.midY - size.height / 2).rounded() + step,
                                      width: size.width, height: size.height),
                               fitting: canvas)
    }
}

// MARK: - Visiting panes

/// A pane shown on another canvas for a while, without leaving this one.
///
/// Pane windows MOVE a pane: it leaves the tree and goes into a canvas of its own. A
/// visit LENDS it: the tree keeps the pane's place, the canvas shows a stand-in there, and
/// the live surface — the same view, the same process — is handed to the host to show
/// among panes from other sessions, which is what the Agents overview is. It comes back
/// to exactly where it was. Lending rather than moving because the overview gathers
/// panes whose canvases may hold nothing else, and a canvas with nothing on it is a window
/// with nothing in it.
///
/// Three ways a visit ends, and each is one call: `takeHome` (the overview closes, or the
/// agent is gone); the host closing the pane (`visitorClosed`, which the host's owner
/// wires to its `surfaces.onRelease`), after which the pane is gone from here too; and
/// this store releasing the pane — its session closing — which evicts it from the host.
extension LayoutStore {
    /// The panes of this store that are away, and where.
    public var visitingPanes: [PaneID: LayoutStore] {
        visitHosts.compactMapValues(\.store)
    }

    /// The panes shown here on loan, and where each belongs.
    public var visitors: [PaneID: LayoutStore] {
        visitorHomes.compactMapValues(\.store)
    }

    /// The store a pane shown here belongs to, or nil for one of this store's own.
    public func home(of paneID: PaneID) -> LayoutStore? {
        visitorHomes[paneID]?.store
    }

    /// Lend a pane to `host`. The host's tree is the host's business — the caller puts the
    /// pane in it once this has succeeded, so the host's canvas finds a surface to adopt
    /// rather than building one. False for a pane not here, or already away.
    @discardableResult
    public func send(_ paneID: PaneID, toVisit host: LayoutStore) -> Bool {
        guard host !== self, tree.contains(paneID), visitHosts[paneID] == nil else { return false }
        guard surfaces.lend(paneID, to: host.surfaces) else { return false }
        visitHosts[paneID] = WeakStore(store: host)
        host.visitorHomes[paneID] = WeakStore(store: self)
        trace("VISIT \(paneID.uuidString.prefix(8)) -> \(host.workspaceID.uuidString.prefix(8))")
        // The canvas swaps the stand-in in for the surface that left: same tree, new view.
        surfaceRevision += 1
        return true
    }

    /// Bring a pane back from its visit, to the place it never left. The host hears it has
    /// gone (`onVisitorLeft`) and takes it off its own tree. False when the pane was not
    /// away — or was closed where it was shown, which `visitorClosed` has already settled.
    @discardableResult
    public func takeHome(_ paneID: PaneID) -> Bool {
        guard let host = visitHosts.removeValue(forKey: paneID)?.store else { return false }
        host.visitorHomes[paneID] = nil
        let returned = surfaces.reclaim(paneID)
        trace("HOME \(paneID.uuidString.prefix(8)) returned=\(returned)")
        surfaceRevision += 1
        refreshWindowTitle()
        host.onVisitorLeft?(paneID)
        return returned
    }

    /// Every pane away from here, back. What the overview closing does for each home.
    public func takeAllHome() {
        for paneID in visitHosts.keys { takeHome(paneID) }
    }

    /// A pane lent to THIS store was closed here: its surface has been released, so its
    /// home forgets it as a close would and takes it out of its tree. The host's owner
    /// calls this from `surfaces.onRelease`; the stand-in and the home's own release
    /// callback — what stops the shell — follow from it.
    public func visitorClosed(_ paneID: PaneID) {
        guard let home = visitorHomes.removeValue(forKey: paneID)?.store else { return }
        home.visitorDied(paneID)
    }

    private func visitorDied(_ paneID: PaneID) {
        visitHosts[paneID] = nil
        surfaces.forfeit(paneID)
        navigation.forget(paneID)
        trace("VISITOR CLOSED \(paneID.uuidString.prefix(8))")
        // No undo entry, as for a pane window: the process is gone, and undoing into a
        // tree that names it would build a fresh shell wearing its id.
        guard tree.paneCount > 1 else {
            // The last pane: it stays in the tree, and the canvas builds it afresh. The
            // host hides the close control on such a pane, so this is the backstop.
            surfaceRevision += 1
            return
        }
        var candidate = tree
        candidate.close(paneID)
        commitWithoutUndo(candidate)
    }

    /// Replace this store's tree outright, with no undo entry: for a canvas whose
    /// arrangement is computed — the overview's grid — rather than edited. Panes dropped
    /// from the tree are released, as always; a visitor that has already gone home has no
    /// surface here to release.
    public func rearrange(_ newTree: LayoutTree) {
        guard newTree.validate().isEmpty, newTree != tree else { return }
        trace("rearrange: \(tree.paneCount) -> \(newTree.paneCount) panes")
        commitWithoutUndo(newTree)
    }
}

/// A store held without owning it: a home and its host each name the other for as long
/// as a visit lasts, and a session that closes must not be kept alive by its visitor.
private struct WeakStore {
    weak var store: LayoutStore?
}
