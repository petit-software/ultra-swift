import AppKit
import Foundation
import Observation
import UltraCanvas
import UltraCore
import UltraDesign
import UltraLayout
import UltraTerminal

/// The sessions one window is holding, and which of them is on screen.
///
/// A session is a WHOLE CANVAS — its own pane grid, its own shells, its own agent socket —
/// so this is what macOS window tabs used to be here, moved inside the window and given a
/// list you can see. Native tabbing is off (`WindowChrome.configure`): two tab systems in one
/// window is worse than either.
///
/// The architecture already allowed this and that is the only reason it is cheap.
/// `PaneSurfaceStore` owns pane views ABOVE the view layer precisely so a pane's process
/// outlives every layout change — so the sessions you are not looking at keep their shells
/// running, with nothing but their canvas view torn down.
@MainActor
@Observable
final class SessionList {
    private(set) var sessions: [LayoutStore] = []
    private(set) var selectedID: UUID?

    @ObservationIgnored private let storage: WorkspaceStorage

    /// The window this list is shown in, once it is known (`WorkspaceModel.attach`).
    ///
    /// Every session held is mapped to it in the Registry, including the ones opened
    /// AFTER the window arrived. They used not to be — the map was written once, when the
    /// window was adopted — so ⌘W on the last pane of a project opened later had no window
    /// to close, and the menu bar item had none to bring forward.
    @ObservationIgnored weak var window: NSWindow? {
        didSet {
            guard let window else { return }
            for store in sessions { ShellWorkspace.Registry.windows[store.workspaceID] = window }
        }
    }

    /// The window's UI state, for the one thing a command needs of it from here: the
    /// question asked before a session closes. See `askToClose`.
    @ObservationIgnored weak var ui: UIState?

    /// Every list there is, so a session can be asked "which window has you?". Weak: a
    /// list belongs to its window's model, and SwiftUI builds and discards models freely
    /// (see `WorkspaceModel.init`). A discarded one holds no sessions and answers nothing.
    @ObservationIgnored private static let lists = NSHashTable<SessionList>.weakObjects()

    init(storage: WorkspaceStorage) {
        self.storage = storage
        Self.lists.add(self)
    }

    /// A list built from stores that already exist.
    ///
    /// Previews and tests need one without `ShellWorkspace.make` spawning a real shell for
    /// every session — a preview that starts four PTYs is a preview nobody can leave open.
    init(storage: WorkspaceStorage, adopting stores: [LayoutStore]) {
        self.storage = storage
        self.sessions = stores
        self.selectedID = stores.first?.workspaceID
        Self.lists.add(self)
    }

    var selected: LayoutStore? {
        sessions.first { $0.workspaceID == selectedID }
    }

    /// Every list there is, a window's or not — for `CanvasDiagnostics`, which writes down
    /// what each holds.
    static var all: [SessionList] { lists.allObjects }

    var isEmpty: Bool { sessions.isEmpty }

    /// What each row is called. The project's name, which is what a session IS.
    func title(of store: LayoutStore) -> String { store.workspaceTitle }

    // MARK: - Opening

    /// Open a project as a session, or select it if this window already has it.
    ///
    /// Selecting rather than adding a second is not politeness. Both sessions would restore
    /// the same document id and both would persist to it, so whichever was touched last would
    /// silently overwrite the other's layout — the same last-writer-wins collision that made
    /// two WINDOWS on one project a bug.
    ///
    /// The same rule reaches past this window, for the same reason: a project another
    /// window is showing is raised there, and one still running from a window that has
    /// closed is taken back as it is — see `WorkspaceLaunch.opening`. Only `restore: false`
    /// skips that: it is how a window is given a deliberate, unsaved twin.
    @discardableResult
    func open(directory: String, restore: Bool = true) -> LayoutStore {
        let wanted = WorkspaceDocument.canonical(directory)
        let matches = { (store: LayoutStore) in
            store.workspaceDirectory.map(WorkspaceDocument.canonical) == wanted
        }
        if let existing = sessions.first(where: matches) {
            select(existing.workspaceID)
            return existing
        }
        if restore, let running = ShellWorkspace.Registry.store(forDirectory: wanted) {
            let others = Self.others(than: self)
            switch WorkspaceLaunch.opening(
                wanted, here: [],
                elsewhere: others.flatMap(\.sessions).compactMap(\.workspaceDirectory),
                running: [wanted]) {
            case .raise:
                if let holder = others.first(where: { $0.sessions.contains(where: matches) }),
                   let held = holder.sessions.first(where: matches) {
                    holder.select(held.workspaceID)
                    holder.window?.makeKeyAndOrderFront(nil)
                    return held
                }
            case .adopt:
                hold(running)
                select(running.workspaceID)
                RecentProjects.remember(directory)
                persist()
                return running
            case .select, .make:
                break
            }
        }
        // A project that carries Ultra's `AGENTS.md` section keeps it current with this
        // build's text. One that does not is not written into — opening is not opting in.
        ProjectInstructions.refresh(in: directory)
        let store = ShellWorkspace.make(storage: storage, directory: directory, restore: restore)
        hold(store)
        select(store.workspaceID)
        RecentProjects.remember(directory)
        persist()
        return store
    }

    /// A session on no project: one shell, in the home folder, called "New shell" until
    /// the user renames it from Customize. The belt's `+` after the last tab, and File ▸
    /// New Shell Session (⇧⌘T).
    ///
    /// Never deduplicated — every press is another shell, which is what a plus means — and
    /// never saved: there is no folder to list it under, so `persist` leaves it out and
    /// the next launch does not reopen it. See `ShellWorkspace.make`.
    @discardableResult
    func openShell() -> LayoutStore {
        let store = ShellWorkspace.make(storage: storage, directory: nil)
        hold(store)
        select(store.workspaceID)
        return store
    }

    /// A session for files handed to the app — Finder's Open With, a drop on the Dock
    /// icon — one editor pane holding them and nothing else, on no project. Named for the
    /// first file and placed by its folder, so the tab says what it is. Like `openShell`,
    /// never saved: a session on no folder has nothing to be found by again, and the file
    /// is a double-click away in Finder.
    @discardableResult
    func openEditor(on files: [URL]) -> LayoutStore {
        let store = ShellWorkspace.make(storage: storage, directory: nil)
        ShellWorkspace.stageEditor(opening: files, in: store)
        if let first = files.first {
            store.workspaceTitle = first.lastPathComponent
            store.workspaceSubtitle = ShellPaneFactory.abbreviate(
                first.deletingLastPathComponent().path)
        }
        hold(store)
        select(store.workspaceID)
        return store
    }

    /// Add a session to this window, and say which window that is.
    private func hold(_ store: LayoutStore) {
        sessions.append(store)
        if let window { ShellWorkspace.Registry.windows[store.workspaceID] = window }
    }

    // MARK: - Between windows

    /// Whether a session can leave for a window of its own: this window has to keep one,
    /// and a window has to have come up to open the next from.
    func canMoveToNewWindow(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return sessions.count > 1 && sessions.contains { $0.workspaceID == id }
            && WorkspaceModel.openNewWindow != nil
    }

    /// Move a session into a new window, as it is: the same store, the same panes, the
    /// same processes. What dragging a tab off the belt or a row out of the sidebar does,
    /// and File ▸ Session ▸ Move Session to New Window.
    ///
    /// `point` is where the drag was let go, on screen: the new window comes up with its
    /// title bar under it. Without one it steps down and right of this window.
    ///
    /// Handed over through `WorkspaceModel.pendingSessions`, the road a chosen folder
    /// takes into a new window, because `openWindow` cannot carry a value.
    func moveToNewWindow(_ id: UUID, at point: CGPoint? = nil) {
        guard canMoveToNewWindow(id),
              let index = sessions.firstIndex(where: { $0.workspaceID == id }) else {
            SystemBeep.play()
            return
        }
        let size = window?.frame.size ?? CGSize(width: 1200, height: 780)
        var frame: CGRect
        if let point {
            // The title bar under the pointer, a little in from its leading end.
            frame = CGRect(x: point.x - min(160, size.width / 2), y: point.y + 18 - size.height,
                           width: size.width, height: size.height)
        } else {
            frame = (window?.frame ?? CGRect(origin: CGPoint(x: 120, y: 120), size: size))
                .offsetBy(dx: 28, dy: -28)
        }
        let screen = NSScreen.screens.first { $0.frame.contains(point ?? frame.origin) }
            ?? window?.screen ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            frame = Self.frame(frame, fitting: visible)
            // A window that fills its screen has nowhere to step to: its twin landed
            // exactly on top of it, and what was seen was the same window with every
            // project but one gone from its sidebar. So a window that would cover the one
            // it left is smaller than it, and is seen to be another window.
            if let own = window?.frame, Self.covers(frame, own) {
                let size = CGSize(width: (visible.width * 0.8).rounded(),
                                  height: (visible.height * 0.8).rounded())
                if let point {
                    frame = CGRect(x: point.x - min(160, size.width / 2),
                                   y: point.y + 18 - size.height,
                                   width: size.width, height: size.height)
                } else {
                    frame = CGRect(x: visible.midX - size.width / 2 + 28,
                                   y: visible.midY - size.height / 2 - 28,
                                   width: size.width, height: size.height)
                }
                frame = Self.frame(frame, fitting: visible)
            }
        }

        let store = sessions.remove(at: index)
        store.persistNow()
        ShellWorkspace.Registry.windows[id] = nil
        if selectedID == id {
            selectedID = sessions[max(0, index - 1)].workspaceID
            selected?.reclaimKeyboardFocus()
        }
        persist()
        WorkspaceModel.pendingSessions.append(store)
        WorkspaceModel.pendingFrame = frame
        WorkspaceModel.openNewWindow?()
        // A session must never be left in no window. If nothing has taken it shortly —
        // the window did not open, or opened on something else — it comes back here.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let index = WorkspaceModel.pendingSessions.firstIndex(where: { $0 === store }) else { return }
            WorkspaceModel.pendingSessions.remove(at: index)
            WorkspaceModel.pendingFrame = nil
            (self ?? SessionList.anyShowing)?.take([store])
        }
    }

    /// A frame no larger than the screen's visible part, and inside it.
    static func frame(_ frame: CGRect, fitting visible: CGRect) -> CGRect {
        var frame = frame
        frame.size.width = min(frame.width, visible.width)
        frame.size.height = min(frame.height, visible.height)
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        return frame
    }

    /// Whether a window at `frame` would hide one at `other`: every edge of it within a
    /// title bar's height of the other's, or past it.
    static func covers(_ frame: CGRect, _ other: CGRect) -> Bool {
        frame.insetBy(dx: -24, dy: -24).contains(other)
    }

    func take(_ stores: [LayoutStore], selecting: Bool = true) {
        let fresh = stores.filter { store in !sessions.contains { $0 === store } }
        guard !fresh.isEmpty else { return }
        for store in fresh { hold(store) }
        if selecting { select(fresh[0].workspaceID) }
        persist()
    }

    /// Whether Merge All Windows has anything to do: another window showing sessions, or
    /// a pane in a window of its own.
    var canMergeWindows: Bool {
        othersAreShowingSessions
            || Self.lists.allObjects.contains { list in
                list.sessions.contains { $0.paneWindows.contains { !$0.isFloating } }
            }
    }

    /// Every window into this one. Panes in windows of their own go back to their
    /// sessions' canvases; every other window's sessions come here, after this window's
    /// own, and those windows close. Nothing stops: a session is moved, not reopened.
    /// The session on screen here stays on screen.
    func mergeAllWindows() {
        guard canMergeWindows else { SystemBeep.play(); return }
        for store in Self.lists.allObjects.flatMap(\.sessions) {
            // Windows only: a pane floating over its canvas is in this window already.
            for paneWindow in store.paneWindows where !paneWindow.isFloating {
                paneWindow.returnAllPanes()
            }
        }
        // Frontmost first, so the order they arrive in is the order they were stacked in.
        let order = NSApp.orderedWindows
        let others = Self.others(than: self).filter { !$0.sessions.isEmpty }
            .sorted { a, b in
                (a.window.flatMap { order.firstIndex(of: $0) } ?? .max)
                    < (b.window.flatMap { order.firstIndex(of: $0) } ?? .max)
            }
        for other in others {
            // Its overview's panes go home before the sessions they are lent from leave.
            if other.ui?.showsAgents == true { AgentsOverview.shared.close() }
            let moving = other.sessions
            for store in moving {
                store.persistNow()
                ShellWorkspace.Registry.windows[store.workspaceID] = nil
            }
            other.sessions = []
            other.selectedID = nil
            take(moving, selecting: false)
            // Empty now, so the `relinquish` its closing ends in lets go of nothing.
            other.window?.close()
        }
        persist()
        window?.makeKeyAndOrderFront(nil)
        selected?.reclaimKeyboardFocus()
    }

    // MARK: - Windows closing, and coming back

    /// The list whose window is showing this session, if one is. How a registry command,
    /// which is handed a `LayoutStore` and nothing else, reaches the session's list.
    static func holding(_ store: LayoutStore) -> SessionList? {
        lists.allObjects.first { $0.sessions.contains { $0 === store } }
    }

    private static func others(than list: SessionList?) -> [SessionList] {
        lists.allObjects.filter { $0 !== list }
    }

    /// Whether another window is showing a session: somewhere for ⌘W to go once this
    /// window's last pane of its last session closes.
    var othersAreShowingSessions: Bool {
        Self.others(than: self).contains { !$0.sessions.isEmpty }
    }

    /// The sessions still running that no window is showing: their window has closed.
    private static var unheld: [LayoutStore] {
        let held = Set(lists.allObjects.flatMap(\.sessions).map(\.workspaceID))
        return ShellWorkspace.Registry.stores.values.filter { !held.contains($0.workspaceID) }
    }

    /// The window has closed. Let go of its sessions without stopping one of them.
    ///
    /// A pane's process outlives its window, so the shells go on running and the agents in
    /// them go on working; what ends here is this list's claim on them. Without that the
    /// sessions were running and unreachable: no window showed them, and every way of
    /// opening their projects found them "open" and stopped. Let go of, the next window
    /// takes them back (`adoptRunning`), and so does opening any one of them.
    ///
    /// Saved first, as the window's teardown always did. NOT `persist()`: the stored list
    /// is what this window held, and it is what the next launch should reopen.
    func relinquish() {
        // The overview's panes are lent to a canvas this window was showing; they go
        // home before the sessions are let go of, or they would run on with nothing
        // showing them anywhere.
        if ui?.showsAgents == true { AgentsOverview.shared.close() }
        for store in sessions {
            store.persistNow()
            ShellWorkspace.Registry.factories[store.workspaceID]?.saveScrollback()
            ShellWorkspace.Registry.windows[store.workspaceID] = nil
        }
        sessions = []
        selectedID = nil
        window = nil
    }

    /// Take back the sessions a closed window left running. False when there are none.
    ///
    /// In the order that window had them, which is the stored order, and — unless the
    /// caller has already put something on screen — on the one it had selected: a window
    /// closed and reopened comes back as it was, with nothing restarted.
    @discardableResult
    func adoptRunning(selecting: Bool = true) -> Bool {
        let saved = Self.saved
        let order = (saved?.directories ?? []).map(WorkspaceDocument.canonical)
        let rank = { (store: LayoutStore) in
            store.workspaceDirectory.map(WorkspaceDocument.canonical)
                .flatMap(order.firstIndex(of:)) ?? order.count
        }
        let running = Self.unheld.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
        guard !running.isEmpty else { return false }
        for store in running { hold(store) }
        if selecting {
            let wanted = saved?.selected.map(WorkspaceDocument.canonical)
            let match = running.first {
                $0.workspaceDirectory.map(WorkspaceDocument.canonical) == wanted
            }
            select((match ?? running[0]).workspaceID)
        }
        persist()
        return true
    }

    /// The sessions someone is looking at right now: the one on screen in the window with
    /// the keyboard, or the session a key pane window belongs to. None while the app is in
    /// the background — a session behind another app's window has not been seen.
    static var viewedSessions: Set<UUID> {
        guard NSApp?.isActive == true, let key = NSApp?.keyWindow else { return [] }
        var viewed: Set<UUID> = []
        for list in lists.allObjects where list.window === key {
            if let id = list.selectedID { viewed.insert(id) }
        }
        if let store = PaneWindows.store(in: key) { viewed.insert(store.session.workspaceID) }
        return viewed
    }

    /// A list with a window, for a session no window shows to be opened into: the key
    /// window's, else any. Nil with every window closed.
    static var anyShowing: SessionList? {
        let lists = lists.allObjects.filter { $0.window != nil }
        return lists.first { $0.window?.isKeyWindow == true } ?? lists.first
    }

    /// Every list whose window is still open, the frontmost window first — minimised ones
    /// last. The menu bar item's way to every workspace window, including one that holds no
    /// project: the registry it used to walk maps PROJECTS to windows, so a window with
    /// none in it was no window at all, and Open Ultra and Show Agents opened a second one.
    static var showingFrontmostFirst: [SessionList] {
        let order = NSApp.orderedWindows
        func rank(_ list: SessionList) -> Int {
            list.window.flatMap { order.firstIndex(of: $0) } ?? .max
        }
        return lists.allObjects
            .filter { list in list.window.map { NSApp.windows.contains($0) } ?? false }
            .sorted { rank($0) < rank($1) }
    }

    /// Bring forward the window that has this session, and the session in it. What a click
    /// on "claude is waiting" does.
    static func raise(workspaceID: UUID) -> Bool {
        for list in lists.allObjects where list.sessions.contains(where: { $0.workspaceID == workspaceID }) {
            list.select(workspaceID)
            list.window?.makeKeyAndOrderFront(nil)
            return true
        }
        return false
    }

    /// Bring forward the window that has this project, if one does.
    static func raise(directory: String) -> Bool {
        let wanted = WorkspaceDocument.canonical(directory)
        for list in lists.allObjects {
            guard let store = list.sessions.first(where: {
                $0.workspaceDirectory.map(WorkspaceDocument.canonical) == wanted
            }) else { continue }
            list.select(store.workspaceID)
            list.window?.makeKeyAndOrderFront(nil)
            return true
        }
        return false
    }

    /// Rename a session.
    ///
    /// The title is a field of the WORKSPACE DOCUMENT — the same one `ShellWorkspace` reads
    /// back on restore — so persisting is the whole of the work; there is no second copy to
    /// keep in step. Debounced through `persist()` rather than written on every keystroke,
    /// because the field applies as you type and a synchronous write per character would hit
    /// the disk a dozen times for one rename.
    ///
    /// A blank name is refused rather than corrected here: the field that offers one already
    /// falls back to the folder's name when it loses focus, and a store that silently
    /// rewrites what it is handed makes that fallback impossible to reason about.
    func rename(_ id: UUID, to title: String) {
        guard let store = sessions.first(where: { $0.workspaceID == id }),
              !title.isEmpty, store.workspaceTitle != title else { return }
        store.workspaceTitle = title
        store.persist()
    }

    /// Show a session, and put the keyboard in it.
    ///
    /// The reclaim belongs HERE rather than in the sidebar's selection binding, which is
    /// where it used to live. A session is reached from at least five places — a row click,
    /// ⌥⌘] and ⌥⌘[, Open Recent raising a project this window already holds, the command
    /// palette, `open(directory:)` — and only the first of them went through that binding.
    /// Every other route landed on a canvas nothing had asked to take the keyboard back, so
    /// the shell you had just switched to could not be typed into.
    ///
    /// Asked for even when the id has not CHANGED, and deliberately: selecting the session
    /// already on screen is the one gesture a user has for "give me back the terminal", and
    /// a guard that returned early made it a no-op. Nothing else here runs twice — the
    /// write and the persist are still behind the change check.
    func select(_ id: UUID) {
        guard sessions.contains(where: { $0.workspaceID == id }) else { return }
        // Choosing a session is leaving the Agents overview, whichever way it was chosen.
        if ui?.showsAgents == true { AgentsOverview.shared.close() }
        if selectedID != id {
            selectedID = id
            persist()
            // The selection is the model's; whether the window followed is looked at.
            CanvasWatch.verify(self)
        }
        selected?.reclaimKeyboardFocus()
    }

    /// Go to one pane of a session: the session on screen, the pane focused. A pane in a
    /// window of its own is focused there, and that window comes forward. What a click on
    /// a terminal listed under a sidebar row does.
    func reveal(_ paneID: PaneID, in id: UUID) {
        guard let store = sessions.first(where: { $0.workspaceID == id }) else { return }
        if let paneWindow = store.paneWindows.first(where: { $0.tree.contains(paneID) }) {
            // A floating pane is on its session's canvas: the session comes on screen.
            if paneWindow.isFloating { select(id) }
            paneWindow.focus(paneID)
            PaneWindows.window(for: paneWindow)?.makeKeyAndOrderFront(nil)
            return
        }
        select(id)
        store.focus(paneID)
    }

    /// Wraps, for the same reason the editor's list does: stopping at the end just means
    /// pressing the other shortcut to get anywhere — and wraps THROUGH the Agents
    /// overview, the entry before the first session, as the sidebar draws it.
    func selectNext() { step(by: 1) }
    func selectPrevious() { step(by: -1) }

    private func step(by offset: Int) {
        if ui?.showsAgents == true {
            guard let target = offset > 0 ? sessions.first : sessions.last else { return }
            select(target.workspaceID)
            return
        }
        guard let current = sessions.firstIndex(where: { $0.workspaceID == selectedID }) else { return }
        let next = current + offset
        if sessions.indices.contains(next) {
            select(sessions[next].workspaceID)
        } else {
            AgentsOverview.shared.open(in: self)
        }
    }

    // MARK: - Ordering

    /// Where the selected session sits in the list, or nil when nothing is selected.
    private var selectedIndex: Int? {
        sessions.firstIndex { $0.workspaceID == selectedID }
    }

    /// Reorder the list.
    ///
    /// Persisting is the whole of the work, and cheaply: the saved form of a window's
    /// sessions is an ORDERED list of directories, and `restoreSaved` reopens them in the
    /// order it reads. So the sidebar's order has always been the stored order — until now
    /// nothing could change it except the order projects happened to be opened in.
    ///
    /// Selection is untouched. Dragging a row is a statement about where a session belongs
    /// in the list, not a request to go there, and a drag that stole the canvas would make
    /// tidying the sidebar something you cannot do while working in one project.
    func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        sessions.move(fromOffsets: offsets, toOffset: destination)
        persist()
    }

    /// Whether the selected session can move a row in this direction.
    ///
    /// Drives the menu items' enabled state, so Move Up on the top row DIMS rather than
    /// beeping — a command that cannot run says so, per the `keyboard-first` rules.
    func canMoveSelected(by offset: Int) -> Bool {
        guard let selectedIndex else { return false }
        return sessions.indices.contains(selectedIndex + offset)
    }

    /// Whether this session can move a row in this direction — the row a menu was
    /// opened on, selected or not.
    func canMove(_ id: UUID, by offset: Int) -> Bool {
        guard let index = sessions.firstIndex(where: { $0.workspaceID == id }) else { return false }
        return sessions.indices.contains(index + offset)
    }

    /// Move this session a row. Selection is untouched, as it is by a drag.
    func move(_ id: UUID, by offset: Int) {
        guard canMove(id, by: offset),
              let index = sessions.firstIndex(where: { $0.workspaceID == id }) else { return }
        sessions.swapAt(index, index + offset)
        persist()
    }

    /// The keyboard half of the drag. A drag-only reorder is the anti-pattern this app is
    /// written against: the sidebar is navigation, and navigation a terminal user cannot
    /// rearrange from the keys is navigation they will not rearrange.
    func moveSelected(by offset: Int) {
        guard canMoveSelected(by: offset), let selectedIndex else { return }
        sessions.swapAt(selectedIndex, selectedIndex + offset)
        persist()
    }

    // MARK: - Closing

    /// Whether a session can be closed. The last one cannot — the same rule a pane follows,
    /// and for the same reason: there is nothing to fall back to, and a window with no canvas
    /// is a window with nothing in it. ⌘⇧W still closes the window.
    var canCloseSelected: Bool { sessions.count > 1 }

    /// Ask before closing: the window puts up its "Close this session?" for this one.
    func askToClose(_ id: UUID) {
        guard canCloseSelected else { SystemBeep.play(); return }
        ui?.closingSessionID = id
    }

    func close(_ id: UUID) {
        guard sessions.count > 1,
              let index = sessions.firstIndex(where: { $0.workspaceID == id }) else {
            SystemBeep.play()
            return
        }
        let store = sessions.remove(at: index)
        // Everything this session owned: its history saved, its PTYs stopped, its socket
        // closed, its Registry entries dropped. A closed session that left its shells running
        // would be a window quietly holding processes nobody can reach.
        ShellWorkspace.tearDown(store)
        if selectedID == id {
            selectedID = sessions[max(0, index - 1)].workspaceID
            // ⌘W on a project's last pane closes it from the keyboard, and the keyboard
            // has to land somewhere: in the session that takes its place.
            selected?.reclaimKeyboardFocus()
        }
        persist()
    }

    // MARK: - Persistence

    /// The open sessions, as an ordered list of project folders: this window's, then
    /// every other window's. It was this window's alone, and each window wrote over the
    /// last — so a project moved to a second window, or opened in one, was missing from
    /// the list the next launch reopens whenever the other window wrote after it.
    ///
    /// The LIST is all that is stored here — each session's own layout is already a document
    /// saved by `WorkspaceStorage` under its directory, and duplicating it would give the two
    /// a way to disagree.
    private static let directoriesKey = "sessions.directories"
    private static let selectedKey = "sessions.selected"

    private func persist() {
        var seen = Set<String>()
        let paths = ([self] + Self.others(than: self)).flatMap(\.sessions)
            .compactMap(\.workspaceDirectory)
            .filter { seen.insert(WorkspaceDocument.canonical($0)).inserted }
        Preferences.store.set(paths, forKey: Self.directoriesKey)
        Preferences.store.set(selected?.workspaceDirectory, forKey: Self.selectedKey)
    }

    /// The sessions a window should reopen with, or nil when there is nothing saved.
    static var saved: (directories: [String], selected: String?)? {
        let paths = Preferences.store.stringArray(forKey: directoriesKey) ?? []
        guard !paths.isEmpty else { return nil }
        return (paths, Preferences.store.string(forKey: selectedKey))
    }

    /// Reopen what the last run had, dropping any project that has since been moved away.
    ///
    /// Silently, and deliberately: a folder that no longer exists is a session that cannot be
    /// restored, and a window that opens with an error for each one is a window nobody can
    /// use until they have dismissed them all.
    func restoreSaved() -> Bool {
        guard let saved = Self.saved else { return false }
        let exists = { FileManager.default.fileExists(atPath: $0) }
        for path in saved.directories where exists(path) {
            _ = open(directory: path)
        }
        if let wanted = saved.selected,
           let match = sessions.first(where: { $0.workspaceDirectory == wanted }) {
            select(match.workspaceID)
        }
        return !sessions.isEmpty
    }
}
