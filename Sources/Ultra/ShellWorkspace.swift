import AppKit
import Foundation
import UltraCanvas
import UltraCore
import UltraDesign
import UltraLayout
import UltraSimulator
import UltraTerminal
import UltraTiles

/// Builds a workspace whose panes are real shells.
///
/// This is the only place `UltraCanvas` and `UltraTerminal` meet: the canvas asks for
/// content by `PaneID`, the terminal layer supplies it. Neither imports the other.
@MainActor
enum ShellWorkspace {

    /// - Parameter restore: whether to adopt the saved layout. False only for a window on a
    ///   project that is open ELSEWHERE already — restoring into it would clone the panes
    ///   on screen there — and such a twin is not saved either: the project's layout is
    ///   the other window's, and a second document under the same folder is what made
    ///   the next launch restore a stale one.
    /// What a session on no project is called until it is renamed.
    static let scratchTitle = "New shell"

    /// `directory` nil is a SCRATCH session: a shell on no project, the belt's `+` and
    /// File ▸ New Shell Session. Its shell starts in the home folder, its tiles take home
    /// as their root, it is called `scratchTitle`, and nothing of it is written to disk —
    /// there is no folder to find it by again, so the next launch does not reopen it, the
    /// way a Terminal tab does not come back. Within a run it is a session like any other:
    /// renamed from Customize, kept running when its window closes, taken back by the next.
    static func make(storage: WorkspaceStorage,
                     directory: String?,
                     theme: TerminalTheme? = nil,
                     restore: Bool = true) -> LayoutStore {
        // BY PATH, not "whichever document is first on disk" — that stood in for this while
        // there was only ever one project, and silently gave every project the same layout.
        //
        // A project with nothing to restore takes the DEFAULT layout, if one has been set:
        // the arrangement the user chose once, re-homed onto this folder. Without one it
        // is a single shell, as before. A scratch session is always the single shell: it
        // was asked for as "just a shell", and a default layout is a project's.
        let restored = restore ? directory.flatMap { storage.load(directory: $0) } : nil
        // One document per project. Any others under this folder are what an earlier
        // build's unsaved-twin path left behind, and the next open must not find them.
        if let restored, let directory {
            storage.retireDuplicates(for: directory, keeping: restored.id)
        }
        let document = restored
            ?? directory.flatMap { defaultDocument(for: $0, storage: storage) }
            ?? directory.flatMap { restore ? starterDocument(for: $0, storage: storage) : nil }
        // Where a scratch session's shells start and its tiles look: the home folder,
        // which is where a new terminal window starts everywhere else on the Mac.
        let home = directory ?? NSHomeDirectory()
        let records: [PaneID: PaneRecord] = document.map { document in
            Dictionary(uniqueKeysWithValues: document.panes.compactMap { key, value in
                PaneID(uuidString: key).map { ($0, value) }
            })
        } ?? [:]

        // One id for the workspace, its store, and its agent socket — they must agree.
        let workspaceID = document?.id ?? UUID()

        let theme = theme ?? Preferences.resolvedTheme()
        // History is restored only for a workspace that is itself being restored. A fresh
        // window opening on a project it has never opened has no panes to match, so there is
        // nothing to hand back and nothing to prune.
        let factory = ShellPaneFactory(theme: theme, defaultDirectory: home,
                                       restoring: records,
                                       scrollback: ScrollbackStore())

        // Non-shell tiles. `injectIntoShell` is the shared "send to shell" verb: it targets
        // the shell the user was last working in — a file tree cannot type into itself.
        //
        // Scoped to THIS workspace, by id. These closures used to read whichever store the
        // Registry dictionary happened to hand back first, so with two tabs open a tile
        // could type into a shell in the other one.
        let root = URL(fileURLWithPath: home)
        let tiles = TileFactory(context: TileContext(
            root: root,
            injectIntoShell: { [weak factory] text in
                guard let factory,
                      let target = Registry.injectionTarget(in: workspaceID) else { return }
                // Trailing space: sends are meant to COMPOSE at the prompt — two paths in a
                // row must not arrive as one glued-together argument.
                let separated = text.hasSuffix(" ") ? text : text + " "
                factory.inject(separated, into: target, submit: false)
            },
            revealInFinder: { url in
                NSWorkspace.shared.activateFileViewerSelecting([url])
            },
            shellPIDs: { [weak factory] in
                Set(factory?.shells.values.compactMap(\.processID) ?? [])
            },
            currentDirectory: { Registry.workingDirectory(in: workspaceID, fallback: root) },
            openInEditor: { request in
                guard let store = Registry.stores[workspaceID] else { return }
                showInEditor(request, in: store)
            },
            openInBrowser: { url in
                guard let store = Registry.stores[workspaceID] else { return }
                showInBrowser(url, in: store)
            },
            agentSocket: { [weak factory] in factory?.agentSocketPath }),
            restoring: records)

        let store = LayoutStore(tree: document?.tree ?? LayoutTree(single: PaneID()),
                                // The look settings, not `LayoutMetrics.default`. A window
                                // used to open with the stock 12pt gutter and stock window
                                // padding whatever the user had chosen, and only picked the
                                // real values up when the next preference write pushed them.
                                metrics: .fromSettings,
                                theme: theme,
                                workspaceID: workspaceID,
                                // No storage for a scratch session: a document saved for
                                // it would never be loaded, and would sit in Application
                                // Support until something pruned it.
                                storage: restore && directory != nil ? storage : nil) { paneID in
            // Tiles first: the factory returns nil for anything it does not own, and the
            // shell factory picks up everything else. The canvas never learns the difference.
            if let tile = tiles.makeContent(for: paneID) {
                return PaneContent(view: tile.view, record: tile.record)
            }
            let content = factory.makeContent(for: paneID)
            return PaneContent(view: content.view, record: content.record)
        }

        store.workspaceTitle = document?.title
            ?? directory.map { URL(fileURLWithPath: $0).lastPathComponent }
            ?? scratchTitle
        store.workspaceSubtitle = document?.subtitle ?? directory.map(ShellPaneFactory.abbreviate)
        store.workspaceDirectory = directory
        store.windowFrame = document?.windowFrame?.rect

        // A tile was pointed at a different folder: rebuild it there. See
        // `TileFactory.retarget`.
        tiles.onRootChange = { [weak store] paneID, _ in
            // Next turn of the run loop, because the retarget almost always comes from a
            // click INSIDE the tile being replaced, and tearing a view down while it is
            // still handling its own event is how a click ends up delivered to a
            // deallocated view.
            DispatchQueue.main.async {
                // The canvas that has the pane, which is this one or a pane window of it.
                guard let store = store?.holder(of: paneID) else { return }
                store.replaceContent(of: paneID)
                // Build it now rather than waiting for the layout pass, so the pane header
                // and the tab say the new folder immediately.
                _ = store.surfaces.surfaceRecord(for: paneID)
                store.refreshWindowTitle()
                store.persist()
            }
        }

        // An editor switched tabs: the header should name the file it is now showing. A
        // record change, NOT a rebuild — `onRootChange` tears the tile down and builds it
        // again, which for an editor would throw away every open tab to relabel one.
        tiles.onRecordChange = { [weak store] paneID, record in
            guard let store = store?.holder(of: paneID) else { return }
            store.surfaces.updateRecord(record, for: paneID)
            if store.tree.focused == paneID { store.refreshWindowTitle() }
            store.persist()
        }

        // Closing a pane is the only thing that kills its PTY.
        store.surfaces.onRelease = { [weak factory, weak tiles] paneID in
            factory?.release(paneID)
            tiles?.release(paneID)
        }
        // What a pane can become, offered from the pane's own icon. The canvas has no
        // idea what a "Todo" is — it lays out rectangles — so the list and the verb both
        // come from here.
        store.setPaneKinds({ PaneKind.choices }) { [weak store] paneID, kind in
            guard let store else { return }
            convert(paneID, to: kind, in: store)
        }
        // Once geometry stops moving, every shell gets its authoritative size.
        store.onGeometrySettled = { [weak factory] in factory?.commitResize() }
        // A shell renames its own pane as it runs; the header follows.
        // A shell renames its own pane as it runs; the header follows, and so does the tab
        // when the pane doing the renaming is the focused one.
        factory.onDescriptorChange = { [weak store] paneID, record in
            // The canvas HOLDING the pane takes the record: a pane window's, or the
            // Agents overview's while the pane is visiting. The session persists either
            // way — a visitor's record is read from its host when the document is written.
            guard let session = store, let holder = session.holder(of: paneID) else { return }
            let moved = holder.surfaces.surfaceRecord(for: paneID).cwd != record.cwd
            holder.surfaces.updateRecord(record, for: paneID)
            if holder.tree.focused == paneID { holder.refreshWindowTitle() }
            session.persist()
            // A scratch session's shell walking into a project Ultra knows is offered it.
            // Only on a MOVE: a title changes on every prompt and every agent spinner tick,
            // and a pane re-noting the folder it has sat in all along put back the question
            // a `cd` in another pane — or deeper in this one — had just withdrawn.
            if moved, let cwd = record.cwd { ProjectSetupOffers.shared.note(cwd, in: session) }
        }
        // A pane moved to a window of its own: the app opens one for it. Its pane menu
        // converts in THAT canvas, which is the one holding the pane.
        store.onPaneWindowCreated = { window in
            window.setPaneKinds({ PaneKind.choices }) { [weak window] paneID, kind in
                guard let window else { return }
                convert(paneID, to: kind, in: window)
            }
            // A floating pane is shown by the session's own canvas, over its panes.
            if !window.isFloating { PaneWindows.show(window) }
        }
        // And the ones it had when it was saved, which open with the session.
        if let layouts = document?.paneWindows { store.restorePaneWindows(layouts) }

        // Keyed by workspace, not a singleton: with tabs there are several live factories
        // at once and a menu command must reach the one belonging to the focused tab.
        factory.onAgentActivityChange = { _ in updateSleepGuard() }
        // `@` and `/` at the start of an agent's prompt open a picker in the pane — see
        // `PromptMenu`. Off by preference, the key goes through as typed.
        factory.onPromptTrigger = { paneID, trigger in
            guard Preferences.promptMenus else { return false }
            return PromptMenu.present(trigger, pane: paneID, workspace: workspaceID)
        }
        // A link ⌘-clicked in a shell or agent pane — the dev server it started, the page
        // the agent is citing, the file it just wrote — opens in a pane: a page in the
        // browser, the way a Ports row does, and a file in the editor. Declined when the
        // canvas has no such pane and no room for one, and the pane sends it to the Mac.
        func canOpen(_ target: LinkTarget, in store: LayoutStore) -> Bool {
            switch target {
            case .web: Registry.browserTarget(in: workspaceID) != nil || canOpenNewPane(in: store)
            case .file: Registry.editorTarget(in: workspaceID) != nil || canOpenNewPane(in: store)
            case .folder: false
            }
        }
        factory.canOpenLink = { _, target in
            guard let store = Registry.stores[workspaceID] else { return false }
            return canOpen(target, in: store)
        }
        factory.onOpenLink = { _, target in
            guard let store = Registry.stores[workspaceID], canOpen(target, in: store) else { return false }
            switch target {
            case .web(let url): return showInBrowser(url, in: store)
            case .file(let url): return openEditor(on: url, in: store)
            case .folder: return false
            }
        }

        // The agent control channel. Scoped to this workspace: its socket lives in the
        // project, and every path an agent names is resolved against this root.
        let channel = AgentChannel(socketURL: .init(fileURLWithPath: AgentChannel
            .defaultSocketURL(for: workspaceID).path)) { request in
            // On the main actor, since it touches panes, and free to await: listing the
            // simulators is a subprocess that must not hold the window still.
            await perform(request, in: root, workspace: workspaceID)
        }
        if channel.start() {
            factory.agentSocketPath = channel.socketURL.path
        }
        Registry.channels[store.workspaceID] = channel
        Registry.factories[store.workspaceID] = factory
        Registry.tiles[store.workspaceID] = tiles
        Registry.stores[store.workspaceID] = store
        // A layout that came from the default rather than from this project's own file
        // is written now rather than on the first change. Nothing else persists a store
        // until something moves, so a project opened, looked at and lost to a crash would
        // open next time on a single shell as if the default had never applied.
        if restore, restored == nil, document != nil { store.persist() }
        return store
    }

    /// A brand-new project's document, built from the default layout. Nil when there is
    /// no default, which is the caller's cue to open a single shell.
    static func defaultDocument(for directory: String,
                                storage: WorkspaceStorage) -> WorkspaceDocument? {
        guard let template = storage.loadDefaultLayout() else { return nil }
        let blank = WorkspaceDocument(directory: directory,
                                      title: URL(fileURLWithPath: directory).lastPathComponent,
                                      tree: LayoutTree(single: PaneID()),
                                      panes: [:])
        return blank.adoptingLayout(of: template)
    }

    /// The layout a NEW USER's first project opens with: a shell over the project's todo on
    /// the left, the Ultra pane on the right.
    ///
    /// A new user is one with nothing saved — no project's layout, no default layout — so
    /// this is the first window anyone sees, and never replaces a layout someone has. Every
    /// project after that first one is saved by the time the next opens, and gets the
    /// single shell as before (or the default layout, once one is set).
    static func starterDocument(for directory: String,
                                storage: WorkspaceStorage) -> WorkspaceDocument? {
        guard !storage.hasDefaultLayout, storage.loadAll().isEmpty else { return nil }
        let root = URL(fileURLWithPath: directory)
        let shell = PaneID(), todo = PaneID(), ultra = PaneID()
        var tree = LayoutTree(single: shell)
        tree.split(shell, edge: .right, newPane: ultra, ratio: 0.5)
        tree.split(shell, edge: .bottom, newPane: todo, ratio: 0.4)
        tree.focused = shell
        let panes: [PaneID: PaneRecord] = [
            shell: ShellPaneFactory.record(for: ShellSpec(cwd: directory), agent: nil, cwd: directory),
            todo: TileFactory.record(for: .todo, root: root),
            ultra: TileFactory.record(for: .ultra, root: root),
        ]
        return WorkspaceDocument(directory: directory, title: root.lastPathComponent,
                                 tree: tree, panes: panes)
    }

    /// Everything one session owned, let go of.
    ///
    /// Called when a session is CLOSED, which is the only time this is right — switching away
    /// from one must leave its shells running, and that is the whole point of holding several.
    /// The order matters: history is captured while the panes still exist, and the panes are
    /// released before the factories that own them go.
    static func tearDown(_ store: LayoutStore) {
        let id = store.workspaceID
        ProjectSetupOffers.shared.forget(id)
        Registry.factories[id]?.saveScrollback()
        store.persistNow()
        // Releasing every pane is what stops the PTYs — `PaneSurfaceStore.release` is the one
        // place a pane dies, and it calls back into both factories.
        store.surfaces.prune(keeping: [])
        // Its pane windows' panes too, and the windows close.
        store.closePaneWindows()
        Registry.channels[id]?.stop()
        Registry.channels[id] = nil
        Registry.factories[id] = nil
        Registry.tiles[id] = nil
        Registry.stores[id] = nil
        Registry.windows[id] = nil
        updateSleepGuard()
    }

    /// The live factory, so menu commands can reach the shells.
    enum Registry {
        @MainActor static var factories: [UUID: ShellPaneFactory] = [:]
        @MainActor static var tiles: [UUID: TileFactory] = [:]
        @MainActor static var stores: [UUID: LayoutStore] = [:]
        @MainActor static var channels: [UUID: AgentChannel] = [:]
        /// The window each workspace lives in, so an already-open project can be RAISED
        /// rather than opened twice. Two windows on one project both restore the same
        /// document id and both persist to it, so the second silently overwrites the
        /// first's layout — the same last-writer-wins collision as two editors on one file.
        @MainActor static var windows: [UUID: NSWindow] = [:]

        /// The workspace already open on this project, if any. Compared canonically, so a
        /// path spelled differently is still recognised as the same project.
        @MainActor static func store(forDirectory path: String) -> LayoutStore? {
            let wanted = WorkspaceDocument.canonical(path)
            return stores.values.first {
                $0.workspaceDirectory.map(WorkspaceDocument.canonical) == wanted
            }
        }

        /// The editor pane something should open in, within ONE workspace.
        ///
        /// The focused pane when it is itself an editor; otherwise the editor the user was
        /// last in, because clicking a row in the Git tile focuses the GIT tile and the
        /// answer has to survive that; otherwise the first editor in the layout. Nil when
        /// there is no editor at all, which is the caller's cue to make one.
        @MainActor static func editorTarget(in workspaceID: UUID) -> PaneID? {
            guard let store = stores[workspaceID], let tiles = tiles[workspaceID] else {
                return nil
            }
            let editors = tiles.editorPanes()
            let focused = store.tree.focused
            if editors.contains(focused) { return focused }
            // Validated, not trusted: the remembered pane may have been closed or converted
            // into something that is no longer an editor.
            if let last = store.lastFocusedEditor, editors.contains(last),
               store.tree.contains(last) {
                return last
            }
            return store.tree.paneIDs.first { editors.contains($0) }
        }

        /// The browser pane a URL should open in, within ONE workspace: the focused pane when
        /// it is a browser, otherwise the first browser in the layout. Nil when there is none,
        /// which is the caller's cue to make one.
        @MainActor static func browserTarget(in workspaceID: UUID) -> PaneID? {
            guard let store = stores[workspaceID], let tiles = tiles[workspaceID] else {
                return nil
            }
            let browsers = tiles.browserPanes()
            let focused = store.tree.focused
            if browsers.contains(focused) { return focused }
            return store.tree.paneIDs.first { browsers.contains($0) }
        }

        /// The simulator pane a device should show in: the pane already on that device,
        /// otherwise the focused pane when it is a simulator, otherwise the first simulator
        /// pane. Nil when there is none, which is the caller's cue to make one.
        ///
        /// The device's own pane comes FIRST: with an iPhone and an iPad side by side, an
        /// agent asking for the iPad must not turn whichever pane has focus into a second iPad.
        @MainActor static func simulatorTarget(in workspaceID: UUID, device udid: String? = nil) -> PaneID? {
            guard let store = stores[workspaceID], let tiles = tiles[workspaceID] else {
                return nil
            }
            let simulators = tiles.simulatorPanes()
            if let udid, let onDevice = store.tree.paneIDs.first(where: {
                simulators.contains($0)
                    && tiles.simulatorSession(for: $0)?.udid?.caseInsensitiveCompare(udid) == .orderedSame
            }) {
                return onDevice
            }
            let focused = store.tree.focused
            if simulators.contains(focused) { return focused }
            return store.tree.paneIDs.first { simulators.contains($0) }
        }

        /// Where a new tile should point: the working directory of the shell a tile would
        /// type into. Pane records carry the LIVE cwd — a shell reports its directory as it
        /// changes — so this follows `cd`.
        @MainActor static func workingDirectory(in workspaceID: UUID, fallback: URL) -> URL {
            guard let store = stores[workspaceID],
                  let target = injectionTarget(in: workspaceID),
                  let cwd = store.surfaces.records[target]?.cwd
            else { return fallback }
            return URL(fileURLWithPath: cwd)
        }

        /// The pane a tile's "send to shell" should type into, within ONE workspace.
        ///
        /// The focused pane when it is itself a shell; otherwise the shell the user was last
        /// working in, because pressing a control in a tile focuses that tile and the answer
        /// has to survive that; otherwise the first shell in the layout, for a workspace
        /// where no shell has been focused yet. Nil when there is no shell at all, in which
        /// case the verb is a no-op rather than a guess.
        @MainActor static func injectionTarget(in workspaceID: UUID) -> PaneID? {
            guard let store = stores[workspaceID], let factory = factories[workspaceID] else {
                return nil
            }
            let focused = store.tree.focused
            if factory.shells[focused] != nil { return focused }
            // Validated, not trusted: the remembered pane may have been closed or converted
            // into something that is no longer a shell.
            if let last = store.lastFocusedShell, factory.shells[last] != nil,
               store.tree.contains(last) {
                return last
            }
            return store.tree.paneIDs.first { factory.shells[$0] != nil }
        }
    }

    /// Launch the next new pane as an agent rather than a plain shell.
    static func stageAgent(_ agent: AgentDefinition?, for store: LayoutStore) {
        Registry.factories[store.workspaceID]?.stageAgent(agent)
    }

    /// Which way a new pane should open, or nil when there is no room for one.
    ///
    /// Always splitting right means "New Pane" stops working as soon as the focused pane is
    /// narrow — the split is refused for leaving an unusable half, and a beep is all the user
    /// gets. Splitting the LONGER axis keeps panes closer to square and keeps room available
    /// for longer; the remaining edges are tried before giving up.
    static func newPaneEdge(in store: LayoutStore) -> Edge? {
        // The overview's grid is whatever agents there are; a pane opened on it would be
        // thrown away by the next rebuild. The New Pane entries dim on it.
        guard !store.isFixedArrangement else { return nil }
        let focused = store.tree.focused
        let frame = store.layoutResult.frames[focused]
        let widerThanTall = frame.map { $0.width >= $0.height } ?? true
        let order: [Edge] = widerThanTall ? [.right, .bottom, .left, .top]
                                          : [.bottom, .right, .top, .left]
        return order.first {
            canSplit(store.tree, pane: focused, edge: $0,
                     in: store.canvasBounds, metrics: store.metrics)
        }
    }

    /// Whether a new pane would fit at all. Menus dim their "New …" entries on this rather
    /// than offering a command that can only beep.
    static func canOpenNewPane(in store: LayoutStore) -> Bool {
        newPaneEdge(in: store) != nil
    }

    /// Open a new pane holding a tile.
    ///
    /// The kind is staged BEFORE the split, because the factory is consulted during it. So a
    /// refused split has to clear the staging again, or the next successful split silently
    /// becomes a tile the user asked for minutes ago and had already given up on.
    static func openTile(_ kind: PaneRecord.Kind, in store: LayoutStore) {
        // The two shell kinds are not tiles. Routed from here rather than refused so every
        // list built from `PaneKind.all` — the palette, the toolbar, the pane's own menu —
        // can offer "Agent" beside "Todo" without knowing which factory builds it.
        switch kind {
        case .shell: openShell(in: store); return
        case .agent:
            guard let agent = defaultAgent(in: store) else { offerAgents(in: store); return }
            openShell(agent: agent, in: store)
            return
        default: break
        }
        guard let edge = newPaneEdge(in: store) else { SystemBeep.play(); return }
        stageTile(kind, for: store)
        if !store.split(edge: edge) { stageTile(nil, for: store) }
    }

    /// Whether "Add <kind> Pane" can do anything right now. Room on the canvas for every
    /// kind; for an agent, also an agent to run — a project whose list has been emptied has
    /// nothing to open, and the command says so by dimming rather than by beeping.
    static func canOpen(_ kind: PaneRecord.Kind, in store: LayoutStore) -> Bool {
        guard canOpenNewPane(in: store) else { return false }
        return kind != .agent || defaultAgent(in: store) != nil
    }

    /// Show a file — or a file's diff — in an editor.
    ///
    /// Reuses an editor that is already open before it considers splitting a new pane, which
    /// is the whole difference between "clicking four changed files" being four tabs and
    /// being four panes on a canvas that has room for none of them. The same rule
    /// `injectIntoShell` follows: find the pane the user is working in, and use it.
    /// False when nothing could show it: no editor open and no room for one.
    @discardableResult
    static func showInEditor(_ request: EditorRequest, in store: LayoutStore) -> Bool {
        if let target = Registry.editorTarget(in: store.workspaceID),
           let session = Registry.tiles[store.workspaceID]?.editorSessions(for: target) {
            session.open(request)
            // Focused, because a tab that opens in a pane you are not looking at is a tab
            // you have to go and find. The click came from another pane, so nothing else
            // would move the focus there.
            store.focus(target)
            return true
        }
        guard let edge = newPaneEdge(in: store) else { SystemBeep.play(); return false }
        Registry.tiles[store.workspaceID]?.stage(open: request)
        stageTile(.editor, for: store)
        if !store.split(edge: edge) {
            stageTile(nil, for: store)
            Registry.tiles[store.workspaceID]?.stage(open: nil)
            return false
        }
        return true
    }

    /// The tabs of the editor a keystroke should act on, or nil when there is no editor.
    ///
    /// Same target as `showInEditor`, so the menu acts on the pane the click would have
    /// filled. Nil rather than a guess: with no editor open there is no tab to switch to,
    /// and the menu items say so by being dimmed.
    static func editorSessions(in store: LayoutStore) -> EditorSessions? {
        guard let target = Registry.editorTarget(in: store.workspaceID) else { return nil }
        return Registry.tiles[store.workspaceID]?.editorSessions(for: target)
    }

    /// The tabs of the editor that HAS the keyboard, or nil when the focused pane is not
    /// one. For verbs about the pane itself — its look — rather than about a file, which
    /// go to the pane a click would have filled (`editorSessions(in:)`).
    static func focusedEditorSessions(in store: LayoutStore) -> EditorSessions? {
        Registry.tiles[store.workspaceID]?.editorSessions(for: store.tree.focused)
    }

    /// Show a page in a browser pane: the one already open, or a new one.
    ///
    /// The editor's rule, for the editor's reason: a Ports row clicked three times should be
    /// one pane showing the last server, not three panes on a canvas with room for none.
    ///
    /// False when nothing could show it: no browser open and no room for one.
    @discardableResult
    static func showInBrowser(_ url: URL, in store: LayoutStore) -> Bool {
        if let target = Registry.browserTarget(in: store.workspaceID),
           let session = Registry.tiles[store.workspaceID]?.browserSession(for: target) {
            session.open(url)
            store.focus(target)
            return true
        }
        guard let edge = newPaneEdge(in: store) else { SystemBeep.play(); return false }
        Registry.tiles[store.workspaceID]?.stage(browse: url)
        stageTile(.browser, for: store)
        if !store.split(edge: edge) {
            stageTile(nil, for: store)
            Registry.tiles[store.workspaceID]?.stage(browse: nil)
            return false
        }
        return true
    }

    /// The page a Browser command should act on: the browser pane a URL would open in.
    /// Nil when there is none, and the menu items say so by dimming.
    static func browserSession(in store: LayoutStore) -> BrowserSession? {
        guard let target = Registry.browserTarget(in: store.workspaceID) else { return nil }
        return Registry.tiles[store.workspaceID]?.browserSession(for: target)
    }

    /// The tabs a Browser command should act on: those of the pane a URL would open in.
    static func browserTabs(in store: LayoutStore) -> BrowserTabs? {
        guard let target = Registry.browserTarget(in: store.workspaceID) else { return nil }
        return Registry.tiles[store.workspaceID]?.browserTabs(for: target)
    }

    /// Do something to that pane's tabs, and go there: a tab that changes in a pane you
    /// are not in is a change you have to go and find. False when there is no browser.
    @discardableResult
    static func withBrowserTabs(in store: LayoutStore, _ change: (BrowserTabs) -> Void) -> Bool {
        guard let target = Registry.browserTarget(in: store.workspaceID),
              let tabs = Registry.tiles[store.workspaceID]?.browserTabs(for: target) else {
            return false
        }
        store.focus(target)
        change(tabs)
        return true
    }

    /// New Browser Tab: an empty tab in the browser that is already open, with the caret
    /// in its address field — and, like Open Location, a new browser pane when there is
    /// none, which starts as one empty tab anyway.
    static func newBrowserTab(in store: LayoutStore) {
        if withBrowserTabs(in: store, { $0.newTab() }) { return }
        openTile(.browser, in: store)
    }

    /// Open Location: the caret in a browser pane's address field. The browser that is
    /// already open when there is one — focused, so the typing lands where it is seen —
    /// and a new, empty one otherwise, which starts with its caret in the field anyway.
    static func openLocation(in store: LayoutStore) {
        if let target = Registry.browserTarget(in: store.workspaceID),
           let session = Registry.tiles[store.workspaceID]?.browserSession(for: target) {
            store.focus(target)
            session.focusAddress()
            return
        }
        openTile(.browser, in: store)
    }

    /// The list a Todo command should act on: the focused todo pane, else the first one.
    /// Nil when there is none, and the menu items say so by dimming.
    static func todoStore(in store: LayoutStore) -> TodoStore? {
        guard let tiles = Registry.tiles[store.workspaceID] else { return nil }
        let todos = tiles.todoPanes()
        let focused = store.tree.focused
        if todos.contains(focused) { return tiles.todoStore(for: focused) }
        return store.tree.paneIDs.first { todos.contains($0) }.flatMap { tiles.todoStore(for: $0) }
    }

    /// The list of the todo pane that HAS the keyboard, or nil when the focused pane is not
    /// one. For verbs about the pane itself — its look — rather than about the list.
    static func focusedTodoStore(in store: LayoutStore) -> TodoStore? {
        Registry.tiles[store.workspaceID]?.todoStore(for: store.tree.focused)
    }

    /// The pane a Context command should act on: the focused context pane, else the first
    /// one. Nil when there is none, and the menu items say so by dimming.
    static func contextPane(in store: LayoutStore) -> PaneID? {
        guard let tiles = Registry.tiles[store.workspaceID] else { return nil }
        let contexts = tiles.contextPanes()
        let focused = store.tree.focused
        if contexts.contains(focused) { return focused }
        return store.tree.paneIDs.first { contexts.contains($0) }
    }

    /// The Ports pane a filter command acts on: the focused one, else the first.
    static func portsModel(in store: LayoutStore) -> PortsModel? {
        guard let tiles = Registry.tiles[store.workspaceID] else { return nil }
        let panes = tiles.portsPanes()
        let focused = store.tree.focused
        guard let pane = panes.contains(focused) ? focused : store.tree.paneIDs.first(where: { panes.contains($0) })
        else { return nil }
        return tiles.portsModel(for: pane)
    }

    /// The Git pane a worktree command acts on — the focused one, else the first — with the
    /// repository it is showing.
    static func gitPane(in store: LayoutStore) -> (pane: PaneID, model: GitModel)? {
        guard let tiles = Registry.tiles[store.workspaceID] else { return nil }
        let panes = tiles.gitPanes()
        let focused = store.tree.focused
        guard let pane = panes.contains(focused) ? focused : store.tree.paneIDs.first(where: { panes.contains($0) }),
              let model = tiles.gitModel(for: pane)
        else { return nil }
        return (pane, model)
    }

    static func contextModel(in store: LayoutStore) -> ContextModel? {
        guard let pane = contextPane(in: store) else { return nil }
        return Registry.tiles[store.workspaceID]?.contextModel(for: pane)
    }

    /// Show the context list's selected file in Quick Look. Focuses the pane first: the
    /// panel belongs to the pane with the keyboard, and Space in it is what closes it.
    static func quickLook(in store: LayoutStore) {
        guard let pane = contextPane(in: store), let tiles = Registry.tiles[store.workspaceID] else { return }
        store.focus(pane)
        tiles.quickLook(pane)
    }

    /// The device a Simulator command should act on: the simulator pane a device would
    /// open in. Nil when there is none, and the menu items say so by dimming.
    static func simulatorSession(in store: LayoutStore) -> SimulatorSession? {
        guard let target = Registry.simulatorTarget(in: store.workspaceID) else { return nil }
        return Registry.tiles[store.workspaceID]?.simulatorSession(for: target)
    }

    /// Show a device in a simulator pane: the one already on it, else the one already
    /// open, else a new one — the browser's rule, for the browser's reason.
    ///
    /// Returns why not, in words for the agent: no room for a pane, or an app that would
    /// not launch on a device that was already up. A device that has to boot first boots in
    /// the pane and launches the app when it is up; a failure then is the pane's to show.
    @discardableResult
    static func showSimulator(_ device: SimulatorDevice, launching app: String? = nil,
                              in store: LayoutStore) async -> String? {
        if let target = Registry.simulatorTarget(in: store.workspaceID, device: device.udid),
           let session = Registry.tiles[store.workspaceID]?.simulatorSession(for: target) {
            store.focus(target)
            return await session.show(device, launching: app)
        }
        guard let edge = newPaneEdge(in: store) else { SystemBeep.play(); return "no room for another pane" }
        Registry.tiles[store.workspaceID]?.stage(simulator: device.udid)
        stageTile(.simulator, for: store)
        if !store.split(edge: edge) {
            stageTile(nil, for: store)
            Registry.tiles[store.workspaceID]?.stage(simulator: nil)
            return "no room for another pane"
        }
        // Built now, so the agent's app launches on a pane that exists.
        _ = store.surfaces.surfaceRecord(for: store.tree.focused)
        guard let session = Registry.tiles[store.workspaceID]?.simulatorSession(for: store.tree.focused) else {
            return "the simulator pane did not open"
        }
        return await session.show(device, launching: app)
    }

    /// A way to close the toast the FOCUSED pane is showing, or nil when it shows none —
    /// the menu item dims, which is how it says so.
    ///
    /// Only the focused pane, for the chat's reason: the toast is in front of you, and a
    /// Dismiss that closed one in a pane you were not looking at would be a surprise. Each
    /// tile keeps its notice in its own words — the editor's selected document, the todo
    /// store, a session's error — and this is the one place that knows all four, so the
    /// command does not.
    static func dismissNotice(in store: LayoutStore) -> (() -> Void)? {
        guard let tiles = Registry.tiles[store.workspaceID] else { return nil }
        let focused = store.tree.focused
        if let sessions = tiles.editorSessions(for: focused),
           case .file(let document)? = sessions.selected?.content, document.notice != nil {
            return { document.dismissNotice() }
        }
        if let todo = tiles.todoStore(for: focused), todo.notice != nil {
            return { todo.dismissNotice() }
        }
        if let browser = tiles.browserSession(for: focused), browser.error != nil {
            return { browser.error = nil }
        }
        if let simulator = tiles.simulatorSession(for: focused), simulator.error != nil {
            return { simulator.error = nil }
        }
        // Last: the canvas's own question, which no pane's notice should be behind.
        if ProjectSetupOffers.shared.offer(for: store) != nil {
            return { ProjectSetupOffers.shared.decline(in: store) }
        }
        return nil
    }

    /// The chat the focused pane holds, or nil when the focused pane is not a chat.
    ///
    /// Only the FOCUSED pane. An editor command reaches for the editor last worked in
    /// because clicks in other tiles route files to it; nothing routes to a chat, so a
    /// New Chat that landed in a pane other than the one in front of you would be a
    /// surprise.
    static func chatStore(in store: LayoutStore) -> ChatStore? {
        Registry.tiles[store.workspaceID]?.chatStore(for: store.tree.focused)
    }

    /// Open a new editor pane on a specific file. Kept for callers that mean a FILE.
    @discardableResult
    static func openEditor(on file: URL, in store: LayoutStore) -> Bool {
        showInEditor(.file(file), in: store)
    }

    /// The FIRST pane of a session not yet laid out will be an editor on these files.
    ///
    /// For a session made for the files (`SessionList.openEditor`): its one pane is built
    /// when the canvas first lays it out, and takes what is staged here — the kind, and
    /// the files, every one of them into the same editor's tabs.
    static func stageEditor(opening files: [URL], in store: LayoutStore) {
        stageTile(.editor, for: store)
        Registry.tiles[store.workspaceID]?.stage(opening: files.map(EditorRequest.file))
    }

    /// Open a new shell pane, optionally running an agent.
    static func openShell(agent: AgentDefinition? = nil, in store: LayoutStore) {
        guard let edge = newPaneEdge(in: store) else { SystemBeep.play(); return }
        stageAgent(agent, for: store)
        if !store.split(edge: edge) { stageAgent(nil, for: store) }
    }

    /// Carry out one agent request, or say why not.
    @MainActor
    static func perform(_ request: AgentRequest, in root: URL,
                        workspace workspaceID: UUID) async -> AgentResponse {
        let resolved: ResolvedAgentRequest
        do {
            resolved = try request.resolve(in: root)
        } catch let error as AgentRequestError {
            return .failure(error.message)
        } catch {
            return .failure("\(error)")
        }
        // This workspace's own window. The socket lives in the project, so a request that
        // arrived on it belongs to the project — not to whichever tab was opened first.
        guard let store = Registry.stores[workspaceID] else {
            return .failure("no window open")
        }
        switch resolved.verb {
        case .open:
            guard let url = resolved.url else { return .failure("open needs a path") }
            guard let store = await bringForward(workspaceID) else { return .failure("no window open") }
            guard openEditor(on: url, in: store) else { return .failure("no room for an editor pane") }
        case .reveal:
            guard let url = resolved.url else { return .failure("reveal needs a path") }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .simulator:
            guard TileFactory.offersSimulator else {
                return .failure("the Simulator pane is turned off in this build")
            }
            guard let query = resolved.device else { return .failure("simulator needs a device") }
            guard SimulatorControl.hasXcode else { return .failure("Xcode is not installed") }
            // The list is fetched before replying, because the reply has to say whether the
            // device exists. Awaited, so a cold CoreSimulator does not freeze the window.
            let devices: [SimulatorDevice]
            do {
                devices = try await SimulatorControl.listDevices()
            } catch {
                return .failure("could not list simulators: \(error)")
            }
            guard let device = SimulatorDeviceList.find(query, in: devices) else {
                return .failure("no simulator named \(query)")
            }
            guard device.isAvailable else {
                return .failure("\(device.name) (\(device.runtimeName)) is unavailable — its runtime is not installed")
            }
            // The window may have closed while the list was coming.
            guard let store = await bringForward(workspaceID) else { return .failure("no window open") }
            if let problem = await showSimulator(device, launching: resolved.app, in: store) {
                return .failure(problem)
            }
        case .browse:
            guard let address = resolved.address else { return .failure("browse needs a url") }
            guard let url = BrowserAddress.url(from: address),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                return .failure("\(address) is not a web address")
            }
            guard let store = await bringForward(workspaceID) else { return .failure("no window open") }
            guard showInBrowser(url, in: store) else { return .failure("no room for a browser pane") }
        }
        return .success
    }

    /// The session's canvas, on screen, for a request that shows something in it.
    ///
    /// An agent's socket belongs to its project, but the window holding that session may
    /// be showing the Agents overview — where the agent's pane is visiting — or another
    /// session's tab. A pane opened on the home canvas then opens where nobody is looking,
    /// and the reply said ok. The session is selected in its window first, which is what a
    /// click on its name does, and a canvas that has never been laid out — a session
    /// restored into the belt and not yet visited — is given a moment to be, since a split
    /// is measured against the canvas's bounds and refuses a canvas with none.
    private static func bringForward(_ workspaceID: UUID) async -> LayoutStore? {
        _ = SessionList.raise(workspaceID: workspaceID)
        guard let store = Registry.stores[workspaceID] else { return nil }
        for _ in 0..<20 where store.canvasBounds == .zero {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return Registry.stores[workspaceID]
    }

    /// Total agents running across every tab, not just one — the machine is kept awake for
    /// the app as a whole.
    /// A shell started or exited. The monitor polls anyway, but a lifecycle event is a
    /// known-good moment to look, so the badge and the assertion follow a launch or a quit
    /// immediately rather than up to one tick later.
    static func updateSleepGuard() {
        AgentMonitor.shared.sample()
    }

    // MARK: Folders

    /// Whether this pane is a tile that means something different in another folder — a
    /// file tree or a Git tile. False for shells, which change folder by `cd`, and for the
    /// tiles that are not scoped to a path at all.
    static func canSetFolder(_ paneID: PaneID, in store: LayoutStore) -> Bool {
        Registry.tiles[store.workspaceID]?.canRetarget(paneID) ?? false
    }

    /// Which folder a tile pane is currently showing.
    static func tileRoot(_ paneID: PaneID, in store: LayoutStore) -> URL? {
        Registry.tiles[store.workspaceID]?.root(of: paneID)
    }

    /// The project this workspace was opened on — where "Project Folder" sends a tile back to.
    static func projectFolder(of store: LayoutStore) -> URL {
        URL(fileURLWithPath: store.workspaceDirectory ?? NSHomeDirectory())
    }

    /// Point a tile pane at a different folder. The one verb behind the footer's folder
    /// menu, the file tree's `..` row, and the Pane ▸ Folder commands.
    static func setFolder(_ url: URL, of paneID: PaneID, in store: LayoutStore) {
        Registry.tiles[store.workspaceID]?.retarget(paneID, to: url)
    }

    /// Turn an existing pane into a different kind, in place.
    ///
    /// The pane keeps its id, its position and its size; only its contents change. A shell
    /// being converted away loses its PTY, which is why the menu says "Change" rather than
    /// offering it as a view toggle.
    static func convert(_ paneID: PaneID, to kind: PaneRecord.Kind, in store: LayoutStore) {
        guard store.surfaces.surfaceRecord(for: paneID).kind != kind else { return }
        if kind == .agent {
            guard let agent = defaultAgent(in: store) else { offerAgents(in: store); return }
            convert(paneID, toAgent: agent, in: store)
            return
        }
        Registry.tiles[store.workspaceID]?.forget(paneID)
        Registry.tiles[store.workspaceID]?.stage(TileFactory.supported.contains(kind) ? kind : nil)
        // The shell factory forgets too, so a pane restored as an agent comes back as the
        // plain shell that was asked for rather than relaunching what it was.
        Registry.factories[store.workspaceID]?.forget(paneID)
        store.replaceContent(of: paneID)
    }

    /// Turn an existing pane into a pane running THIS agent, in place.
    ///
    /// Not guarded on "already an agent": an agent pane changed to a different agent is a
    /// real request, and the pane it replaces is exited by the swap the way a shell is.
    static func convert(_ paneID: PaneID, toAgent agent: AgentDefinition, in store: LayoutStore) {
        Registry.tiles[store.workspaceID]?.forget(paneID)
        Registry.tiles[store.workspaceID]?.stage(nil)
        Registry.factories[store.workspaceID]?.forget(paneID)
        stageAgent(agent, for: store)
        store.replaceContent(of: paneID)
        // Built now rather than on the next layout pass, so a staging that somehow found no
        // pane to land in cannot lie in wait for the next split.
        _ = store.surfaces.surfaceRecord(for: paneID)
        stageAgent(nil, for: store)
    }

    /// Every kind a pane can be, in menu order.
    static var paneKinds: [PaneKind] { PaneKind.offered }

    /// Make the next new pane a tile of this kind rather than a shell. Pass nil to clear a
    /// staging that never got used — a refused split must not leave one armed.
    static func stageTile(_ kind: PaneRecord.Kind?, for store: LayoutStore) {
        Registry.tiles[store.workspaceID]?.stage(kind)
    }

    // MARK: Agents

    /// The project's agents, in the order the user keeps them — `.ultra/agents.json`, or
    /// the defaults for a project without one. Read from disk each time: the file is tiny,
    /// and the Customize popover writes it while the menus that read it are live.
    static func agents(in store: LayoutStore) -> [AgentDefinition] {
        ProjectAgents.load(in: projectFolder(of: store))
    }

    /// The project's agents that are actually installed, probed through a login shell.
    static func availableAgents(in store: LayoutStore) -> [AgentDefinition] {
        agents(in: store).filter { isAvailable($0) }
    }

    /// What "Add Agent Pane" opens when it is not asked which: the first agent in the
    /// project's list that is installed, or — with none installed — the first in the list,
    /// so the pane at least says `command not found` where the agent would have been rather
    /// than the command silently doing nothing. Nil only for an empty list.
    static func defaultAgent(in store: LayoutStore) -> AgentDefinition? {
        let agents = agents(in: store)
        return agents.first { isAvailable($0) } ?? agents.first
    }

    /// "Agent" was asked for in a project that has none set up: open the session's
    /// Customize sheet, whose Agents section is where one is added, rather than beep at a
    /// request that was perfectly clear. A session on no project has no file to keep an
    /// agent in, so there the answer is still a beep.
    static func offerAgents(in store: LayoutStore) {
        let session = store.session
        guard session.workspaceDirectory != nil,
              let list = SessionList.holding(session) else { SystemBeep.play(); return }
        list.select(session.workspaceID)
        list.ui?.customizingSessionID = session.workspaceID
    }

    /// Whether an agent's binary is on the user's PATH.
    ///
    /// Remembered per binary for the life of the process. The probe forks a login shell,
    /// which is tens of milliseconds a time and the File menu asks for every agent each
    /// time it is built — with the answer uncached, opening the menu was a visible stall.
    /// The cost is that a CLI installed while Ultra runs is not seen until relaunch, or
    /// until the project's agent list is edited, which clears the cache.
    static func isAvailable(_ agent: AgentDefinition) -> Bool {
        if let known = availability[agent.binary] { return known }
        let answer = ShellLauncher.isAvailable(agent.binary)
        availability[agent.binary] = answer
        return answer
    }

    /// Forget every probe result. Called when an agent list is edited: a new command is the
    /// one moment the user is likely to have just installed something.
    static func forgetAvailability() { availability.removeAll() }

    private static var availability: [String: Bool] = [:]
}


/// Every kind a pane can be, in menu order.
///
/// Nonisolated on purpose: the command registry is built at file scope, outside the main
/// actor, and a main-actor list cannot be read from there.
struct PaneKind: Identifiable, Sendable {
    let kind: PaneRecord.Kind
    let title: String
    /// The same symbol the pane wears in its header, so the menu and the icon agree.
    let symbol: String
    var id: PaneRecord.Kind { kind }
    /// Built by the shell factory rather than as a tile: Shell and Agent.
    var isShell: Bool { kind == .shell || kind == .agent }

    static let all: [PaneKind] = [
        PaneKind(kind: .shell, title: "Shell", symbol: "apple.terminal"),
        PaneKind(kind: .agent, title: "Agent", symbol: "sparkles"),
        PaneKind(kind: .fileTree, title: "File Tree", symbol: "folder.fill"),
        PaneKind(kind: .editor, title: "Editor", symbol: "doc.text"),
        PaneKind(kind: .todo, title: "Todo", symbol: "checklist"),
        PaneKind(kind: .git, title: "Git", symbol: "arrow.trianglehead.branch"),
        PaneKind(kind: .ports, title: "Ports", symbol: "network"),
        PaneKind(kind: .resources, title: "Resources", symbol: "gauge.with.needle"),
        PaneKind(kind: .context, title: "Context", symbol: "paperclip"),
        PaneKind(kind: .chat, title: "Chat", symbol: "text.bubble"),
        PaneKind(kind: .browser, title: "Browser", symbol: "globe"),
        PaneKind(kind: .ultra, title: "Ultra", symbol: "sparkle"),
        PaneKind(kind: .simulator, title: "Simulator", symbol: "iphone"),
    ]

    /// Every kind this build has: the Simulator only while `TileFactory.offersSimulator`.
    /// What the command registry is built from — it is a constant, made once.
    static var available: [PaneKind] {
        let simulator = TileFactory.offersSimulator
        return all.filter { $0.kind != .simulator || simulator }
    }

    /// The kinds to offer wherever a pane is chosen: those this build has, less the ones
    /// turned off in Settings ▸ Panes. Read each time, because that list changes.
    static var offered: [PaneKind] { available.filter(\.isEnabled) }

    /// Whether Settings can turn it off. Not the shell and not an agent: they are the
    /// terminal, and a terminal with no terminal has nothing left to turn it back on in.
    var canBeDisabled: Bool { !isShell }

    /// Off in Settings ▸ Panes. A pane of the kind that is already open stays open, and
    /// a file or a link that needs one still gets one: off is "do not offer it", not
    /// "refuse to show it".
    var isEnabled: Bool {
        !canBeDisabled || !Preferences.disabledPanes.contains(kind.rawValue)
    }

    /// Whether a command of the registry is for a kind that is off: "Add Ports Pane",
    /// "Change Pane to Ports". The palette leaves those out rather than dimming them —
    /// a kind turned off is one its owner asked not to be shown.
    static func isForDisabledKind(_ commandID: String) -> Bool {
        for prefix in ["pane.new.", "pane.change."] where commandID.hasPrefix(prefix) {
            let raw = String(commandID.dropFirst(prefix.count))
            return available.contains { $0.kind.rawValue == raw && !$0.isEnabled }
        }
        return false
    }

    /// Handed to the canvas so a pane's own icon can offer the list.
    static var choices: [PaneKindChoice] {
        offered.map { PaneKindChoice(kind: $0.kind, title: $0.title, symbol: $0.symbol) }
    }
}
