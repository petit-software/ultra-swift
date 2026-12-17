import AppKit
import SwiftUI
import UltraCanvas
import UltraChat
import UltraCore
import UltraTerminal
import UltraDesign
import UltraLayout
import UltraTiles

/// The focused window's store and UI state.
///
/// SwiftUI menu commands are app-level, but with several windows open there is no single
/// store to bind them to — a command must act on whichever window has focus. These carry
/// that focus to the menu.
struct LayoutStoreKey: FocusedValueKey { typealias Value = LayoutStore }
struct UIStateKey: FocusedValueKey { typealias Value = UIState }
struct SessionListKey: FocusedValueKey { typealias Value = SessionList }

extension FocusedValues {
    var layoutStore: LayoutStore? {
        get { self[LayoutStoreKey.self] }
        set { self[LayoutStoreKey.self] = newValue }
    }
    var uiState: UIState? {
        get { self[UIStateKey.self] }
        set { self[UIStateKey.self] = newValue }
    }
    /// The focused WINDOW's sessions. Distinct from `layoutStore`, which is the one session
    /// currently on screen — a command like "New Session" acts on the list, not on a canvas.
    var sessionList: SessionList? {
        get { self[SessionListKey.self] }
        set { self[SessionListKey.self] = newValue }
    }
}

/// The executable's way in. Usually the app; started by a chat's Claude Code with
/// `EditorTool.serverFlag`, the editor's MCP server instead — on stdio, with no window, no
/// Dock icon and none of the app's setup, which is why the choice is made before `UltraApp`
/// is so much as initialised.
@main
enum UltraMain {
    static func main() {
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: EditorTool.serverFlag), flag + 1 < arguments.count {
            EditorMCPServer.run(socket: arguments[flag + 1])
        }
        UltraApp.main()
    }
}

struct UltraApp: App {
    static let workspaceWindowID = "ultra.workspace"
    /// Finder's Open With ▸ Ultra, a drop on the Dock icon, `open -a Ultra notes.md`.
    @NSApplicationDelegateAdaptor(FileOpening.self) private var fileOpening

    init() {
        #if DEBUG
        PaneCommands.assertNoTerminalConflicts()
        PaneCommands.assertEverySymbolResolves()
        #endif
        // An SPM executable has no bundle, so it needs to ask for a regular app's
        // activation policy. The Xcode app target (M8) will not need this.
        NSApplication.shared.setActivationPolicy(.regular)
        // The appearance is pinned HERE, before SwiftUI makes the first window. It was
        // pinned from the window content's `onAppear`, which runs after the window is on
        // screen: the window came up in the system's appearance — light, on a light Mac —
        // and flipped to the theme a frame later. A window inherits `NSApp.appearance` at
        // creation, so set first it opens in the theme and never wears the other one.
        PreferenceBridge.syncAppAppearance()
        // Native window tabs are off APP-WIDE, not just per window.
        //
        // `WindowChrome.configure` already sets `tabbingMode = .disallowed` on every window,
        // but that is only half the switch: while this class property stays true AppKit still
        // treats Ultra as a tabbing app and injects the affordances — View ▸ Show Tab Bar and
        // Show All Tabs, Window ▸ Merge All Windows, and the tab bar's own `+`. All of them
        // act through `newWindowForTab:`, which on a `.disallowed` window cannot make a tab,
        // so each one made a second WINDOW instead, and the tab bar it left behind was a
        // strip no window was allowed to populate.
        //
        // Set before the first window exists, because AppKit decides whether to build those
        // menu items once, when the main menu is assembled. The sidebar is the navigation
        // (`SessionSidebar`); this is what stops a second, broken one appearing beside it.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    var body: some Scene {
        WindowGroup(id: Self.workspaceWindowID) {
            WorkspaceWindow()
        }
        .defaultSize(width: 1200, height: 780)
        .commands {
            PaneMenuCommands()
            WorkspaceCommands()
        }

        // A pane moved out of its window into one of its own. Never restored by SwiftUI:
        // the session that owns the pane brings its windows back itself, with the pane in
        // them, and a window SwiftUI restored on its own would have no pane to show.
        WindowGroup(id: PaneWindows.sceneID, for: UUID.self) { $id in
            PaneWindowView(id: id)
        }
        .defaultSize(width: 760, height: 520)
        .restorationBehavior(.disabled)

        // ⌘, and the standard Settings window, for free.
        Settings { UltraSettings() }
    }
}

/// One window, and everything scoped to it.
///
/// The store is created HERE rather than on `App`, and that is what makes a second window
/// worth opening: state on `App` is shared, so every window would have shown the same
/// panes.
struct WorkspaceWindow: View {
    @State private var model = WorkspaceModel()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        RootView(sessions: model.sessions, ui: model.ui)
            // The window itself, from a view that is in it: see `WorkspaceModel.attach`.
            .background(WindowReader { model.attach(to: $0) })
            .task {
                // BEFORE `adoptWindow`, which places the window using the selected session's
                // saved frame — there is no selected session until this has run.
                model.openInitialSessions()
                model.adoptWindow()
                // AFTER the sessions: opening one selects it, and selecting a session is
                // leaving the overview.
                model.openAgentsIfAsked()
                // Idempotent: every window asks, one monitor runs. Started from a window
                // rather than from `init` because there is nothing to count until a
                // workspace exists, and stopping it is the app quitting.
                AgentMonitor.shared.start()
                AnswerPanel.shared.start()
                // Idempotent too, and started here for the same reason: a notification
                // delivered before the last quit is still on screen, and this is the first
                // moment the app can take it back.
                AgentCompletionNotifier.shared.startClearingWhenActive()
                // Anyone who switched notifications on before the switch asked — every
                // build before 0.35 — gets the permission prompt now rather than never.
                if Preferences.notifiesOnAgentCompletion {
                    AgentCompletionNotifier.shared.requestAuthorization()
                }
                // Settings only reach panes that already exist because of this.
                PreferenceBridge.start()
                MenuBarItem.shared.syncWithPreference()
                // `openWindow` only exists in a SwiftUI environment; the menu bar item
                // needs it to recreate a window every user has closed.
                MenuBarItem.shared.openWorkspace = { openWindow(id: UltraApp.workspaceWindowID) }
                WorkspaceModel.openNewWindow = { openWindow(id: UltraApp.workspaceWindowID) }
                // Last of the three, because setting it opens the pane windows the
                // sessions just restored brought with them.
                if PaneWindows.open == nil {
                    PaneWindows.open = { openWindow(id: PaneWindows.sceneID, value: $0) }
                }
                Updater.shared.startIfUpdatable()
                // No What's New dialog here. Sparkle's own update prompt already lists
                // what the release changed, from the same `whats-new.md`; a second
                // dialog saying it again on the next launch was the same news twice.
                // Ultra ▸ What's New in Ultra… has the list whenever it is wanted.
            }
            .onDisappear {
                // EVERY session, not just the one on screen. A window holds several now, and
                // the ones behind it have exactly as much unsaved history as the visible one.
                for store in model.sessions.sessions {
                    store.persistNow()
                    ShellWorkspace.Registry.factories[store.workspaceID]?.saveScrollback()
                }
            }
            // The overview's store while the window shows it, so the Pane menu, the
            // palette and every key act on the grid rather than the session behind it.
            // And a pane floating over the session's canvas, while the keyboard is in it.
            .focusedSceneValue(\.layoutStore, model.ui.showsAgents ? AgentsOverview.shared.store
                                                                   : model.sessions.selected?.activeCanvas)
            .focusedSceneValue(\.sessionList, model.sessions)
            .focusedSceneValue(\.uiState, model.ui)
    }
}

/// Owns one WINDOW's sessions. A plain box held by `@State` so they survive redraws.
@MainActor
final class WorkspaceModel {
    let sessions: SessionList
    let ui = UIState()

    /// Only the first window of a launch reopens what the last run had. A second window is
    /// new work — restoring into it would clone the sessions already on screen.
    private static var hasRestored = false

    /// Where the FIRST window of a launch opens.
    ///
    /// A bundled app is launched by `launchd` with "/" as its working directory, so the cwd
    /// says nothing about intent and the app would open on the filesystem root. Falling back
    /// to home meant every launch landed in `$HOME` no matter how many projects had been
    /// opened — Open Folder every single time, which is not a feature, it is a chore.
    static var startDirectory: String { startDirectory(excluding: []) }

    /// The same, skipping projects that are open already. See `WorkspaceLaunch.directory`.
    static func startDirectory(excluding open: Set<String>) -> String {
        WorkspaceLaunch.directory(cwd: FileManager.default.currentDirectoryPath,
                                  preferred: Preferences.defaultProjectFolder,
                                  recents: RecentProjects.list,
                                  home: NSHomeDirectory(),
                                  excluding: open,
                                  exists: { FileManager.default.fileExists(atPath: $0) })
    }

    /// The projects the NEXT window should open on. Consumed once, the same idiom as a
    /// staged tile: `openWindow` cannot carry a value through to `WorkspaceModel`, and a
    /// value left standing would make every later window inherit a project opened once.
    ///
    /// A list, because the folder picker allows several — and with no window open, "one
    /// pending folder" would have meant the last one chosen wins and the rest are lost.
    @MainActor static var pendingDirectories: [String] = []

    /// Files the NEXT window should open, in one editor pane and nothing else. Consumed
    /// once, like the directories above. Set by `FileOpening`.
    @MainActor static var pendingFiles: [URL] = []

    /// Sessions the NEXT window takes as they are, still running: one dragged out of
    /// another window, or sent out by Move Session to New Window. Consumed once, like the
    /// directories above. See `SessionList.moveToNewWindow`.
    @MainActor static var pendingSessions: [LayoutStore] = []
    /// Where that window comes up: under the pointer that let the session go.
    @MainActor static var pendingFrame: CGRect?
    /// This window's frame, when it was opened to take a session to a place.
    private var placement: CGRect?

    /// Opens another workspace window. `openWindow` is an environment action, so this is
    /// set by the first window to come up and is nil before that — which is how
    /// `FileOpening` tells "open another window" from "the first window is on its way".
    @MainActor static var openNewWindow: (() -> Void)?

    /// Allocates, and does NOTHING ELSE. Every side effect lives in `openInitialSessions`.
    ///
    /// `@State private var model = WorkspaceModel()` evaluates its initial value every time
    /// the view struct is built, not once per window — SwiftUI keeps the first instance and
    /// throws the rest away. So anything done here is done again on every re-render of the
    /// window, and thrown away with the object that did it.
    ///
    /// This init used to open the window's sessions, which meant each of those discarded
    /// models spawned a workspace: real PTYs started, `ShellWorkspace.Registry` gained an
    /// entry nothing would ever remove, and `pendingDirectories` — a value deliberately
    /// consumed once — was eaten by an instance that never reached the screen. It went
    /// unnoticed only because nothing invalidated this view very often; adding a per-second
    /// observable (the sidebar's agent status) turned it into a workspace a second.
    init() {
        sessions = SessionList(storage: WorkspaceStorage())
        sessions.ui = ui
    }

    /// Open what this window starts with. Called from `.task`, which runs on the model that
    /// actually survived, and idempotent because a `.task` can run again.
    func openInitialSessions() {
        guard sessions.isEmpty else { return }
        // A session moved out of another window: this window is that session, where it
        // was dropped. Whatever a closed window left running comes along behind, as with
        // every window.
        //
        // FIRST, before the demo: a window opened to take a session is that session's
        // whatever else the launch was asked for. Behind the demo's check, a session
        // dragged out of a `--demo` window was never taken — it left its window and
        // arrived nowhere, while the new one tried to open the demo a second time.
        let moved = WorkspaceModel.pendingSessions
        if !moved.isEmpty {
            WorkspaceModel.pendingSessions = []
            placement = WorkspaceModel.pendingFrame
            WorkspaceModel.pendingFrame = nil
            sessions.take(moved)
            sessions.adoptRunning(selecting: false)
            return
        }
        // `--demo`, on a dev build: the eight demo projects and nothing of the last run.
        if DemoProjects.isRequestedAtLaunch {
            DemoProjects.show(in: sessions)
            return
        }
        let requested = WorkspaceModel.pendingDirectories
        WorkspaceModel.pendingDirectories = []
        let files = WorkspaceModel.pendingFiles
        WorkspaceModel.pendingFiles = []

        // Files from Finder: one editor pane on them, and nothing else — the window is
        // for reading a file, not for the project it happens to sit in. Nothing of the
        // last run is restored into it, and nothing is used up either: this is not the
        // launch's first window for the purposes of restoring, so a ⌘N after it still
        // brings the saved sessions back. Running sessions a closed window left come
        // along behind, as with every window — a session no window shows is unreachable.
        if !files.isEmpty {
            sessions.openEditor(on: files)
            sessions.adoptRunning(selecting: false)
            return
        }

        // A window opened ON a project restores that project's layout even though it is not
        // the first window of the launch. The "new window is new work" rule exists to stop a
        // window cloning what is already on screen; a different project's document cannot do
        // that, and refusing to restore it would throw the layout away instead.
        let isFirst = !Self.hasRestored
        Self.hasRestored = true

        if !requested.isEmpty {
            for directory in requested { sessions.open(directory: directory, restore: true) }
            // Whatever a closed window left running comes along, behind what was asked
            // for: a session no window shows is a session nobody can reach.
            sessions.adoptRunning(selecting: false)
            // The first one chosen is the one on screen; the rest sit in the sidebar.
            if let first = sessions.sessions.first { sessions.select(first.workspaceID) }
            return
        }
        // The first window of a launch reopens every session the last run had, which is what
        // makes a window of sessions worth arranging: it is still there tomorrow.
        // Unless Settings ▸ General says a launch starts with a new terminal
        // (`Preferences.launchContent`): then it is one shell on no project, and the
        // projects of the last run are in Open Recent.
        if isFirst, Preferences.launchContent == .newTerminal {
            sessions.openShell()
            return
        }
        if isFirst, sessions.restoreSaved() { return }
        // A window that replaces a closed one takes that window's sessions back, still
        // running. They used to be left where they were: this window skipped their
        // projects as "open" and came up on something else, and opening one of them from
        // the File menu found it running, found no window to raise, and did nothing.
        if sessions.adoptRunning() { return }
        // A new window opens on the first start project that is not open already, and
        // RESTORES it like any other open: a project open in one place has one layout and
        // nothing on screen to clone. It used to open the start project unrestored even
        // when another window had it, and that twin persisted a second document for the
        // same folder — so the next launch restored whichever of the two the directory
        // listing returned first, panes from other projects included. Only when every
        // candidate down to home is open does the window get an unsaved twin.
        let open = Set(ShellWorkspace.Registry.stores.values
            .compactMap(\.workspaceDirectory).map(WorkspaceDocument.canonical))
        let directory = Self.startDirectory(excluding: open)
        sessions.open(directory: directory,
                      restore: !open.contains(WorkspaceDocument.canonical(directory)))
    }

    /// The next window to open comes up on the Agents overview. Set by the menu bar item's
    /// Show Agents when every window is closed, and consumed once, like `pendingDirectories`.
    static var opensAgents = false

    func openAgentsIfAsked() {
        guard Self.opensAgents else { return }
        Self.opensAgents = false
        AgentsOverview.shared.open(in: sessions)
    }

    /// Put the window back where it was before it can be seen elsewhere. Only the restoring
    /// window has a saved frame; a new one takes AppKit's cascade.
    func adoptWindow() {
        NSApplication.shared.activate()
        // The window `attach` was handed, which is this one for certain; the guess is for
        // the instant before a view of ours is in a window at all.
        let window = sessions.window ?? NSApp.windows.first { $0.isKeyWindow } ?? NSApp.windows.first
        // Every session in this window lives in this window — the map is what lets "open a
        // project already open" raise the right one rather than opening it twice.
        if let window {
            for store in sessions.sessions {
                ShellWorkspace.Registry.windows[store.workspaceID] = window
            }
        }
        // A session brought here from another window still carries that window's frame.
        guard let frame = placement ?? sessions.selected?.windowFrame else { return }
        window?.setFrame(frame, display: false)
        if placement != nil {
            placement = nil
            sessions.selected?.noteWindowFrame(frame)
            // In front, said outright, and said again once the event that sent it here
            // is over. A window opened from a sidebar row's right-click menu came up
            // BEHIND the one the menu was in: a menu that ends hands its own window the
            // front again, after this one has taken it. The session left the list and
            // nothing was seen to arrive — the new window hidden by the old one it was
            // stepped 28 points from.
            window?.makeKeyAndOrderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak window] in
                window?.makeKeyAndOrderFront(nil)
            }
        }
    }

    private var closeObserver: (any NSObjectProtocol)?

    /// This window, from a view inside it (`WindowReader`), and what happens when it closes.
    ///
    /// Closing a window stops nothing — a pane's process outlives its window — so its
    /// sessions have to be let go of, or they run on where nothing can show them. See
    /// `SessionList.relinquish`. `willClose` on this exact window, not the root view's
    /// `onDisappear`: letting go of the sessions of a window that had not in fact closed
    /// would empty it, and only AppKit says for certain that it has.
    func attach(to window: NSWindow) {
        guard sessions.window !== window else { return }
        // Before the window is seen: the canvas, which keeps the titlebar's style from
        // here on, is not in it until a project has been restored.
        WindowChrome.prepareMainWindow(window)
        sessions.window = window
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sessions.relinquish() }
            }
    }
}

/// Files handed to the app by the system: Finder's Open With ▸ Ultra, a drop on the Dock
/// icon, `open -a Ultra notes.md`. Ultra claims Markdown in `Info.plist`
/// (`CFBundleDocumentTypes`), as an ALTERNATE handler — it is in the Open With list and is
/// never made the default for `.md` by being installed.
///
/// Each delivery opens a new window holding one editor pane with the files in it, on no
/// project (`SessionList.openEditor`): the file is what was asked for, and a window full
/// of the project's shells around it would be answering a different request. The files go
/// through `WorkspaceModel.pendingFiles`, the same road a chosen folder takes into a new
/// window, because `openWindow` cannot carry a value. When the app is launched BY the
/// file, the first window is already on its way when the files arrive and takes them
/// itself; with the app running, a window is opened for them.
@MainActor
final class FileOpening: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // ⌘W is the pane's, and macOS 27 puts its own Close on it. See `StockCloseItems`.
        StockCloseItems.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        QuitConfirmation.shouldTerminate() ? .terminateNow : .terminateCancel
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        WorkspaceModel.pendingFiles += files
        WorkspaceModel.openNewWindow?()
    }
}

/// Reports the window a view is in, as soon as it is in one. `NSApp.keyWindow` is a guess
/// — Settings can be key while a workspace window opens — and this is not.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { Probe(found: found) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        let found: (NSWindow) -> Void

        init(found: @escaping (NSWindow) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found(window) }
        }
    }
}

/// Window- and session-level verbs. Everything reaches the focused window through
/// `@FocusedValue`.
struct WorkspaceCommands: Commands {
    @FocusedValue(\.layoutStore) private var store
    @FocusedValue(\.sessionList) private var sessions
    @FocusedValue(\.uiState) private var ui
    @Environment(\.openWindow) private var openWindow

    private func chooseFolder() {
        let folders = chooseProjectFolders()
        // No window at all: every folder rides into the one window about to open, rather
        // than each racing to be the single folder a new window reads.
        guard sessions != nil else {
            if !folders.isEmpty { openInNewWindow(directories: folders) }
            return
        }
        for folder in folders { open(directory: folder) }
    }

    private func openInNewWindow(directories: [String]) {
        for directory in directories { RecentProjects.remember(directory) }
        WorkspaceModel.pendingDirectories = directories
        openWindow(id: UltraApp.workspaceWindowID)
    }

    /// Raise the project if it is already open; otherwise hand it to the next window.
    ///
    /// Raising rather than opening a second window is not politeness. Both windows would
    /// restore the same document id and both would persist to it, so whichever was touched
    /// last would silently overwrite the other's layout.
    private func open(directory: String) {
        // A SESSION in this window rather than another window. That is what the sidebar is
        // for: projects side by side in one place, not a window each.
        //
        // `SessionList.open` knows the places a project can already be — this window,
        // another one, or still running from a window that has closed — and does the right
        // thing for each. This used to answer the question itself, from the Registry, and
        // took "running" to mean "on screen": a project left running by a closed window was
        // found, had no window to raise and was not in this one to select, so the command
        // returned having done nothing and the window stayed on the project it was showing.
        if let sessions {
            sessions.open(directory: directory)
            return
        }
        // No window has the keyboard. One that holds the project comes forward; otherwise
        // the next window opens on it, taking it back if it is still running.
        if SessionList.raise(directory: directory) {
            NSApplication.shared.activate()
            return
        }
        openInNewWindow(directories: [directory])
    }

    var body: some Commands {
        // Where every Mac app puts it. Absent entirely on a copy that cannot update, rather
        // than present and disabled: a disabled item invites a click and explains nothing.
        CommandGroup(after: .appInfo) {
            if Updater.shared.canCheck {
                Button("Check for Updates…") { Updater.shared.checkForUpdates() }
            }
            // From the registry, which is what puts it in the palette as well. Needs a
            // window to show the sheet in, so it dims without one.
            Button(PaneCommands.whatsNew.title) {
                if let store { PaneCommands.whatsNew.run(store) }
            }
            .disabled(store.map { !PaneCommands.whatsNew.isEnabled($0) } ?? true)
        }

        CommandGroup(after: .newItem) {
            // A project that does not exist yet — an empty folder, or a clone. Distinct from
            // everything below it, all of which needs a folder that is already there.
            //
            // ⇧⌘N because it is what "new, but not the default new" means on this platform:
            // ⌘N is New Window here as it is everywhere, and ⇧⌘N is Finder's New Folder,
            // which is half of what this does. Nothing in the reserved terminal table uses
            // it — see `ReservedTerminalKeys`.
            // From the registry, which is what puts it in the palette as well.
            Button(PaneCommands.newProject.title) { ui?.isCreatingProject = true }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                // Dims rather than vanishing: a command that disappears is a command nobody
                // learns. There is no window to open the result in until one exists.
                .disabled(ui == nil)

            Divider()

            // The registry calls this Open Project…, which is what the palette shows; the
            // menu keeps the word the open panel uses, and the registry knows both.
            Button("Open Folder…") { chooseFolder() }
                .keyboardShortcut("o", modifiers: [.command, .shift])

            Menu("Open Recent") {
                ForEach(RecentProjects.list, id: \.self) { path in
                    Button(ShellPaneFactory.abbreviate(path)) { open(directory: path) }
                }
                if !RecentProjects.list.isEmpty {
                    Divider()
                    Button("Clear Menu") { RecentProjects.clear() }
                }
            }
            .disabled(RecentProjects.list.isEmpty)

            Divider()

            // ⌘T is the "another one of these" key on every Mac app, and a session is what
            // this window now holds more than one of. It used to make a native window tab;
            // those are off, because the sidebar replaced them.
            Button("New Session…") { chooseFolder() }
                .keyboardShortcut("t", modifiers: .command)

            // From the registry, which is what puts it in the palette as well. A session
            // on no project — see `SessionList.openShell`.
            Button(PaneCommands.newShell.title) { sessions?.openShell() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(sessions == nil)
            // The answer to the toast a scratch shell gets in a project folder.
            Button(PaneCommands.openSetup.title) {
                if let store = sessions?.selected { PaneCommands.openSetup.run(store) }
            }
            .disabled(sessions?.selected.map { !PaneCommands.openSetup.isEnabled($0) } ?? true)

            // No "New Window" here: a `WindowGroup` already puts one at the top of File on
            // ⌘N, and this group is appended AFTER it. Two identical items sat in one menu,
            // and the duplicate ⌘N meant SwiftUI dropped the shortcut from one of them —
            // the same collision documented on ⌘W below.

            // What happens TO a session: its name and look, its project files, its end.
            // Moving between sessions is View ▸ Next / Previous Session, with the sidebar
            // toggle and the palette — the things that change what is on screen.
            Menu("Session") {
                // The keyboard path to the sidebar's Customize sheet. It is also on the
                // row's context menu, and a command reachable ONLY from a context menu is
                // the anti-pattern the `keyboard-first` skill names outright — a terminal
                // user's hands are on the keys.
                //
                // ⌃⌘ because it is the safest of the four app-command modifier sets: ⌃I
                // alone is Tab to readline, and ⌘I is Get Info in half the apps on the
                // machine. Nothing in the reserved terminal table uses ⌃⌘I.
                // Live on a scratch session too: Customize is how a session is RENAMED,
                // and "New shell" is a name made to be replaced. See `SessionLook`.
                Button("Customize Session…") { ui?.customizingSessionID = sessions?.selectedID }
                    .keyboardShortcut("i", modifiers: [.control, .command])
                    .disabled(store == nil)

                // The keyboard path to what a new project gets for free: the AGENTS.md
                // section, the ignore lines, the CLAUDE.md link — for a project that was
                // opened rather than created here. Opens the result in an editor pane, so
                // the user sees what was written and where their own notes go.
                //
                // ⌃⌘A: ⌃A alone is readline's start-of-line, and ⌘A is Select All
                // everywhere; the pair is in the safest of the four sets and unused here.
                Button("Write AGENTS.md") {
                    guard let store, let directory = store.workspaceDirectory else { return }
                    do {
                        ShellWorkspace.openEditor(on: try ProjectInstructions.install(in: directory),
                                                  in: store)
                    } catch {
                        SystemBeep.play()
                    }
                }
                .keyboardShortcut("a", modifiers: [.control, .command])
                .disabled(store?.workspaceDirectory == nil)

                Divider()

                // The sidebar row's right-click item, saying which way it will go.
                Button(store.map { SessionTerminalVisibility.shared.title(for: $0) }
                       ?? "Show Active Sessions") {
                    if let store { PaneCommands.toggleActiveSessions.run(store) }
                }
                .disabled(store.map { !PaneCommands.toggleActiveSessions.isEnabled($0) } ?? true)

                // The sidebar row's right-click item, saying which way it will go: a
                // project put away now, or one put away by hand brought back.
                let marking = store.map { PaneCommands.markSessionActive.isEnabled($0) } == true
                    ? PaneCommands.markSessionActive : PaneCommands.markSessionInactive
                Button(marking.title) {
                    if let store { marking.run(store) }
                }
                .disabled(store.map { !marking.isEnabled($0) } ?? true)

                // The key path of dragging a tab off the belt or a row out of the sidebar.
                Button(PaneCommands.moveSessionToNewWindow.title) {
                    if let store { PaneCommands.moveSessionToNewWindow.run(store) }
                }
                .disabled(store.map { !PaneCommands.moveSessionToNewWindow.isEnabled($0) } ?? true)

                // From the registry, which is what puts it in the palette as well.
                Button(PaneCommands.closeSession.title) {
                    if let store { PaneCommands.closeSession.run(store) }
                }
                .keyboardShortcut("w", modifiers: [.command, .control, .shift])
                .disabled(store.map { !PaneCommands.closeSession.isEnabled($0) } ?? true)
            }
            .disabled(sessions == nil)

        }

        // ⌘W belongs to the PANE here, the way it does in every terminal — and taking it
        // requires REPLACING this group rather than rebinding anything.
        //
        // AppKit's stock File ▸ Close owns ⌘W, and the File menu is searched before Pane, so
        // `pane.close` never had the key to begin with: SwiftUI saw the duplicate and dropped
        // the shortcut, leaving Pane ▸ Close Pane showing no binding at all while ⌘W quietly
        // closed the window — and with it the app, since closing the last window quits.
        // Since macOS 27 replacing the group is no longer enough: AppKit adds a Close of its
        // own outside it, and `StockCloseItems` takes that out. Nor is the group drawn any
        // more — what it held went missing from File altogether — so it stays empty, and
        // its items follow New in a group that is.
        //
        // Closing a window is still one keystroke away, just the shifted one, which is the
        // arrangement Terminal and iTerm both settled on.
        // Not through the focused session, unlike its neighbours: the item is for a window
        // whose session may be the thing that is wrong, and it must not dim with it.
        CommandGroup(after: .help) {
            Button(PaneCommands.copyCanvasDiagnostics.title) { CanvasDiagnostics.copy() }
        }

        CommandGroup(replacing: .saveItem) {}
        CommandGroup(after: .newItem) {
            Divider()

            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: [.command, .shift])
            // `windows` includes panels and the offscreen ones AppKit keeps around, so this
            // asks each whether it is a real, visible window before closing it — and closes
            // through `performClose` so each still gets to save its scrollback and layout.
            Button("Close All Windows") {
                for window in NSApp.windows where window.isVisible && window.canBecomeMain {
                    window.performClose(nil)
                }
            }
            .keyboardShortcut("w", modifiers: [.command, .option])

            Divider()

            Button("Save Layout Now") { store?.persistNow() }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(store == nil)
        }

        CommandGroup(after: .toolbar) {
            // ⌘K, the key a command list opens on in the editors and launchers most people
            // arrive from. It was ⇧⌘P, VS Code's spelling, which nobody found. ⌘K is not
            // in the reserved terminal table — anything with ⌘ is the app's — and a TUI
            // that genuinely wants it can still be reached through pass-through.
            //
            // A TOGGLE: the same key closes it. The main menu sees the keystroke before the
            // palette's own sheet does, so this is the one place the second press lands.
            Button("Command Palette…") { ui?.isPaletteShown.toggle() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(ui == nil)

            Divider()

            // The Agents overview and, from it, the way to a pane's project. Both from
            // the registry, which is what puts them in the palette as well.
            Button(PaneCommands.showAgents.title) {
                if let store { PaneCommands.showAgents.run(store) }
            }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(store.map { !PaneCommands.showAgents.isEnabled($0) } ?? true)
            Button(PaneCommands.openAgentProject.title) {
                if let store { PaneCommands.openAgentProject.run(store) }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(store.map { !PaneCommands.openAgentProject.isEnabled($0) } ?? true)
            Button(PaneCommands.openWaiting.title) {
                if let store { PaneCommands.openWaiting.run(store) }
            }
            .keyboardShortcut("0", modifiers: [.command, .option])
            .disabled(store.map { !PaneCommands.openWaiting.isEnabled($0) } ?? true)
            Button(PaneCommands.answerWindow.title) {
                if let store { PaneCommands.answerWindow.run(store) }
            }
            .keyboardShortcut("y", modifiers: [.command, .control])
            .disabled(store == nil)

            Divider()

            // The theme, from the registry so the palette has it too.
            Button(PaneCommands.toggleAppearance.title) {
                if let store { PaneCommands.toggleAppearance.run(store) }
            }
            .disabled(store == nil)
            // And by name: the three the toggle moves between, the current one ticked.
            ColourModeMenu()
            GridModeMenu()
            MaterialMenu()
            AuroraToggle()
            FootersOnDemandToggle()

            Divider()

            // The sidebar's filter, from the keys.
            Button(PaneCommands.filterProjects.title) {
                if let store { PaneCommands.filterProjects.run(store) }
            }
            .disabled(store.map { !PaneCommands.filterProjects.isEnabled($0) } ?? true)
            Button(PaneCommands.clearProjectFilter.title) {
                if let store { PaneCommands.clearProjectFilter.run(store) }
            }
            .disabled(store.map { !PaneCommands.clearProjectFilter.isEnabled($0) } ?? true)
            if AgentsOverview.isDevBuild {
                Button(PaneCommands.agentsDemo.title) {
                    if let store { PaneCommands.agentsDemo.run(store) }
                }
                .disabled(store.map { !PaneCommands.agentsDemo.isEnabled($0) } ?? true)
                Button(PaneCommands.projectsDemo.title) {
                    if let store { PaneCommands.projectsDemo.run(store) }
                }
                .disabled(store.map { !PaneCommands.projectsDemo.isEnabled($0) } ?? true)
                Button(PaneCommands.answerDemo.title) { AnswerPanel.shared.showPreview() }
            }

            Divider()

            // Which session is on screen, beside the system's own Show Sidebar: the View
            // menu is where a Mac app keeps what is shown. They were under File ▸ Session,
            // between opening a project and closing one, where nobody looked for a way to
            // the next tab.
            // From the registry, which is what puts them in the palette as well.
            Button(PaneCommands.nextSession.title) { sessions?.selectNext() }
                .keyboardShortcut("]", modifiers: [.command, .option])
                .disabled(sessions == nil)
            Button(PaneCommands.previousSession.title) { sessions?.selectPrevious() }
                .keyboardShortcut("[", modifiers: [.command, .option])
                .disabled(sessions == nil)
            // Every open session by name, for the one that is not next or previous. The
            // same rows the palette shows for "go to"; the session on screen is dimmed.
            Menu("Go to Session") {
                if let store {
                    ForEach(PaneCommands.sessionJumps(in: store)) { command in
                        Button(command.title) { command.run(store) }
                            .disabled(!command.isEnabled(store))
                    }
                }
            }
            .disabled(sessions?.isEmpty ?? true)

            // The same two keys as switching, plus shift: ⌥⌘] goes to the next session,
            // ⇧⌥⌘] takes the session WITH you. Kept beside Next and Previous so the menu
            // teaches the pair. Deliberately not ⌃⌘↑/↓ or ⌥⌘↑/↓, which read better and
            // are both taken — by Grow Pane and Focus Pane, whose arrows are worth more
            // than a mnemonic here.
            Button("Move Session Up") { sessions?.moveSelected(by: -1) }
                .keyboardShortcut("[", modifiers: [.command, .option, .shift])
                .disabled(!(sessions?.canMoveSelected(by: -1) ?? false))
            Button("Move Session Down") { sessions?.moveSelected(by: 1) }
                .keyboardShortcut("]", modifiers: [.command, .option, .shift])
                .disabled(!(sessions?.canMoveSelected(by: 1) ?? false))
        }

        // ⌘Z is the TEXT's while text is being edited, and the layout's otherwise — decided
        // when the key is pressed, by `UndoRouting`. This item sees the keystroke before
        // any text view does (the main menu wins), so wiring it straight to the layout's
        // stack, as it once was, made ⌘Z in a new editor pane undo the split that opened
        // it. The pane closed; the typo stayed.
        //
        // Enabled whenever there is a session, rather than by `canUndo`: SwiftUI evaluates
        // this body when observed state changes, not when the keyboard moves into a text
        // field, so a `disabled` computed from the layout's stack would be stale exactly
        // then — and a disabled item swallows the key. An empty stack answers with a beep.
        // The title is computed the same way and can lag a focus change by one update;
        // that is cosmetic, where a swallowed ⌘Z is not.
        // With the system's own window arrangement items. Native window tabbing is off, so
        // AppKit's Merge All Windows is not there; this one merges sessions, not tabs.
        CommandGroup(after: .windowArrangement) {
            Button(PaneCommands.mergeWindows.title) {
                if let store { PaneCommands.mergeWindows.run(store) }
            }
            .disabled(store.map { !PaneCommands.mergeWindows.isEnabled($0) } ?? true)
        }

        CommandGroup(replacing: .undoRedo) {
            let manager = UndoRouting.current(for: store)
            Button(manager?.undoMenuItemTitle ?? "Undo") {
                guard let manager = UndoRouting.current(for: store), manager.canUndo else {
                    SystemBeep.play(); return
                }
                manager.undo()
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(store == nil)
            Button(manager?.redoMenuItemTitle ?? "Redo") {
                guard let manager = UndoRouting.current(for: store), manager.canRedo else {
                    SystemBeep.play(); return
                }
                manager.redo()
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(store == nil)
        }
    }
}

/// The window's aurora — see `Appearance.aurora` — as the colour it takes.
enum Aurora {
    /// The selected project's tint: nil on the Agents overview, with no session, or with
    /// the aurora off. The window's surface and the sidebar's both ask, so they agree.
    @MainActor
    static func colour(sessions: SessionList, ui: UIState) -> NSColor? {
        guard Appearance.aurora, !ui.showsAgents, let store = sessions.selected else { return nil }
        let look = SessionLook.appearance(for: store)
        return NSColor(SessionTint(storedValue: look.tint).color)
    }
}

struct RootView: View {
    @Bindable var sessions: SessionList
    @Bindable var ui: UIState
    /// Owned here so the system's own sidebar toggle has something to drive. Starting at
    /// `.all` because a window whose session list is collapsed on first launch is a window
    /// with a feature nobody discovers.
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    /// A sidebar reveal waiting for the tab belt to get out of the way. Held so a second
    /// toggle inside the wait can call it off rather than race it.
    @State private var pendingReveal: Task<Void, Never>?
    /// The room the canvas leaves under its panes for the belt. Separate from
    /// `ui.showsTabBelt` so the two can move at different moments — see `showTabBelt`.
    @State private var beltInset: CGFloat = 0
    /// Bumped when a project's look or the aurora setting changes, so the window's surface
    /// is asked for its colour again. See `Aurora.colour`.
    @State private var lookRevision = 0

    /// Read through `lookRevision` so a change to the look or the setting re-resolves it.
    private var auroraColour: NSColor? {
        _ = lookRevision
        return Aurora.colour(sessions: sessions, ui: ui)
    }

    /// The belt's own height, the padding under it, and the gap above it, less the padding
    /// the canvas already keeps under its own panes — which is part of that gap. From the
    /// belt's height, not a header's: the two were 6pt apart, and the belt sat in the gap
    /// meant to part it from the panes.
    private var beltSpace: CGFloat {
        _ = lookRevision
        return SessionTabBelt.height + beltPadding + (beltGap - Appearance.canvasPadding)
    }

    /// The belt's inset from the window's sides and bottom: the canvas's own padding, so
    /// its tabs line up with the panes' edges — and in the compact grid, where the canvas
    /// has none, a padding of its own, since tabs hard against the window's edge and
    /// corners are clipped by them.
    private var beltPadding: CGFloat {
        Appearance.compact ? Self.compactBeltPadding : Appearance.canvasPadding
    }

    /// The whole gap between the last row of panes and the belt.
    private var beltGap: CGFloat {
        Appearance.compact ? Self.compactBeltPadding : Self.beltGap
    }

    private static let compactBeltPadding: CGFloat = 12

    /// The whole gap between the last row of panes and the belt. 7pt: half the 14 it was
    /// (the canvas's 8pt padding and 6pt more), close enough to read as one strip with
    /// the panes, and still apart from them.
    private static let beltGap: CGFloat = 7

    /// Make room and slide the belt in, together. The panes are laid out once, at their
    /// final size, and Core Animation carries them up over the belt's slide
    /// (`SplitCanvasView.bottomInset`), so the whole canvas moves as one with the belt
    /// rather than jumping ahead of it.
    private func showTabBelt() {
        beltInset = beltSpace
        withAnimation(Token.Motion.beltRespectingPreferences) {
            ui.showsTabBelt = true
        }
    }

    /// The mirror image, also together: the panes grow back down as the belt slides out
    /// under them.
    private func hideTabBelt() {
        guard ui.showsTabBelt || beltInset != 0 else { return }
        beltInset = 0
        withAnimation(Token.Motion.beltRespectingPreferences) {
            ui.showsTabBelt = false
        }
    }

    /// What the split view is bound to. Collapsing goes straight through; the belt follows
    /// half a second later, in `.task(id: columnVisibility)`.
    ///
    /// OPENING is the mirror image: the belt goes first, and the sidebar follows half a
    /// second after it. Both at once was two animations resizing the canvas together, which
    /// is the stutter that made the belt wait in the first place.
    private var splitVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(get: { columnVisibility }, set: { new in
            pendingReveal?.cancel()
            pendingReveal = nil
            guard new != .detailOnly, ui.showsTabBelt else {
                columnVisibility = new
                return
            }
            hideTabBelt()
            pendingReveal = Task {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                withAnimation { columnVisibility = new }
                pendingReveal = nil
            }
        })
    }

    /// Where the panes start under the window's top edge: a window padding in from it
    /// like every other edge — or, in the compact grid, AT it. There is no title band.
    private var canvasTopInset: CGFloat {
        _ = lookRevision
        return WindowBarControls.canvasTop
    }

    /// The line the window's controls are centred on: the traffic lights' — or, in the
    /// compact grid in full screen, where there are none, the middle of the pane headers.
    private var barLine: CGFloat {
        _ = lookRevision
        return ui.isFullScreen && Appearance.compact
            ? Token.Space.tileHeaderHeight / 2 : WindowBarControls.line
    }

    /// How much of the canvas's top-left corner the window draws over. Beside the sidebar,
    /// none: the traffic lights and the window's controls are over the sidebar. With the
    /// sidebar hidden the traffic lights and the sidebar's button lie on the first pane,
    /// whose header moves its own contents clear of them.
    private var canvasCornerReserve: CGFloat {
        columnVisibility == .detailOnly
            ? toggleLeading + WindowBarControls.box + WindowBarControls.spacing : 0
    }

    /// Where the sidebar's toggle starts: clear of the traffic lights — or, in full
    /// screen, where none is, over the projects' icons in the sidebar under it.
    private var toggleLeading: CGFloat {
        ui.isFullScreen ? WindowBarControls.fullScreenLeading : WindowBarControls.leading
    }

    /// Follows this window into and out of full screen.
    private func noteFullScreen(_ full: Bool, of notification: Notification) {
        guard notification.object as? NSWindow === sessions.window, ui.isFullScreen != full
        else { return }
        withAnimation { ui.isFullScreen = full }
    }

    /// How much of the canvas's leading padding is taken back beside the sidebar. All of
    /// it: the sidebar's rows already stand a margin in from the column's edge, and the
    /// window padding on top of that made the gap between the sidebar and the panes 18pt
    /// where every other gap in the window is 8 or 10. With it gone the gap is the
    /// sidebar's own 10. Nothing to take back with the sidebar hidden, where the padding
    /// is the window's edge.
    private var canvasLeadingTrim: CGFloat {
        _ = lookRevision
        return columnVisibility == .detailOnly ? 0 : Appearance.canvasPadding
    }

    /// The canvas on screen: the Agents overview's while the window shows it, else the
    /// selected session's. Nil only for the instant before the first session exists.
    private var store: LayoutStore? {
        ui.showsAgents ? AgentsOverview.shared.store : sessions.selected
    }

    private func chooseSessionFolder() {
        for folder in chooseProjectFolders() { sessions.open(directory: folder) }
    }

    var body: some View {
        // Splitting and zoom belong to a PANE, and every pane header already carries them.
        // Duplicating them at window level meant two controls for one verb, and the window
        // copy silently acted on whichever pane happened to be focused.
        // `NavigationSplitView` rather than a hand-built column: the sidebar's width, its
        // collapse, the traffic lights sitting over it, its material, and the toggle button
        // in the toolbar are all things macOS already does. Rebuilding them out of an
        // `HStack` and a spacer is how you end up maintaining a worse copy of AppKit.
        NavigationSplitView(columnVisibility: splitVisibility) {
            // "Add" lives at the BOTTOM of the sidebar now, in `SessionSidebar` itself.
            // As a toolbar item it sat in the titlebar strip the traffic lights own — a
            // long way from the list it adds to, and in the row macOS reserves for what
            // acts on the window. Every source list on this platform — Finder's sidebar,
            // Mail's mailboxes, Xcode's navigator — puts it under the list instead.
            //
            // NO title of its own, either. A `navigationTitle` on this column names the
            // SIDEBAR; the window's own name comes from the detail column, below.
            SessionSidebar(sessions: sessions, ui: ui, openFolder: chooseSessionFolder,
                           headControls: AnyView(windowBarMenus))
                // Ours instead, beside the traffic lights — see `sidebarToggle`.
                .toolbar(removing: .sidebarToggle)
                // Never narrower than what sits over the head of the column: the traffic
                // lights and the toggle at one end, the window's controls at the other.
                //
                // LAST, outside `toolbar(removing:)`: that modifier drops a column width
                // set inside it, and the split view fell back to its own — 140pt at the
                // narrowest and no widest at all.
                .navigationSplitViewColumnWidth(min: WindowBarControls.sidebarMinWidth,
                                                ideal: WindowBarControls.sidebarMinWidth,
                                                max: WindowBarControls.sidebarMaxWidth)
        } detail: {
            // The sessions, back on screen when the sidebar is not: a belt under the tiles,
            // inside the canvas's own padding. The canvas already leaves one padding under
            // its last row of panes, which becomes the gap above the belt, and the belt
            // repeats it on its own three sides so its tabs line up with the panes' edges.
            //
            // FLOATED over the canvas rather than stacked under it, with the canvas told to
            // leave room through `bottomInset`. Stacked, the belt's slide-in animated the
            // canvas's SwiftUI frame, and every frame of that was a full pane layout and a
            // terminal redraw. The inset reaches AppKit as one value: the panes move once,
            // and all the animation has left to do is slide a small strip of glass.
            ZStack(alignment: .bottom) {
                Group {
                    if ui.showsAgents {
                        // Every working agent's pane, lent to one canvas — see `AgentsOverview`.
                        CanvasSurface(store: AgentsOverview.shared.store, bottomInset: beltInset,
                                      topInset: canvasTopInset, cornerReserve: canvasCornerReserve,
                                      leadingTrim: canvasLeadingTrim)
                    } else if let store {
                        CanvasSurface(store: store, bottomInset: beltInset, topInset: canvasTopInset,
                                      cornerReserve: canvasCornerReserve, leadingTrim: canvasLeadingTrim)
                            // Over the canvas, above the belt when it is up: the question is
                            // the session's, not any one pane's.
                            .tileToast(setupNotice(for: store),
                                       dismiss: { ProjectSetupOffers.shared.decline(in: store) },
                                       lift: beltInset) {
                                Button("Open") { ProjectSetupOffers.shared.accept(in: store) }
                                    .help("Open it as a session of its own — File ▸ Open Ultra Setup")
                            }
                    } else {
                        Color.clear
                    }
                }
                // Built again when the canvas was found missing from the window — an
                // update SwiftUI gave up on leaves the placeholder standing over a project
                // that is selected. See `CanvasWatch`.
                .id(ui.canvasEpoch)
                if ui.showsTabBelt {
                    SessionTabBelt(sessions: sessions, ui: ui, openFolder: chooseSessionFolder)
                        .padding([.horizontal, .bottom], beltPadding)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            // NO name over the canvas, and no title band: the sidebar's selected row says
            // which project this is, and the belt's selected tab says it when the sidebar
            // is hidden. The panes have the height the band stood in (`canvasTopInset`).
            // `ui.showsTabBelt` trails `columnVisibility` rather than reading it.
            //
            // Half a second AFTER the sidebar has gone, not with it. Arriving together, the
            // canvas was being resized by two animations at once — the column sliding away
            // widening it, the belt sliding in shortening it — and every pane re-laid out on
            // both, which is the stutter. One change at a time, the collapse finishes first.
            //
            // Going the other way the belt has already gone — `splitVisibility` takes it
            // down half a second before letting the sidebar open — so the reset here is a
            // backstop. `task(id:)` cancels the pending show if the sidebar is reopened
            // inside the wait.
            .task(id: columnVisibility) {
                guard columnVisibility == .detailOnly else {
                    hideTabBelt()
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                showTabBelt()
            }
            // What macOS calls this window — the Dock's menu, the Window menu, Mission
            // Control: "Ultra". A pane moved to a window of its own is named for its pane,
            // so in a list of the app's windows the main one is the app and each of the
            // others says what it holds. See `LayoutStore.systemWindowTitle`,
            // which `WindowChrome` writes to `window.title` too.
            //
            // On the DETAIL column, because in a `NavigationSplitView` that is the column
            // whose title becomes the window's.
            .navigationTitle(store?.systemWindowTitle ?? "Ultra")
            // The name is still the window's — the Window menu and Mission Control read it
            // — but it is not DRAWN anywhere in the window.
            .toolbar(removing: .title)
        }
        // The window's material, at WINDOW scope — behind the sidebar and the canvas alike.
        //
        // It used to live inside `CanvasSurface`, which was the whole window until the window
        // grew a sidebar. Left there it drew the window's rounded corner and edge stroke
        // around the DETAIL COLUMN, which reads as a bordered card parked beside the sidebar
        // rather than as one window.
        .background {
            if Token.Environment_.flattensWindow {
                Token.Colour.tileBackground
            } else {
                WindowSurface(aurora: auroraColour)
            }
        }
        // The project's look can change under the window — its tint picked anew — and so
        // can the aurora setting; neither is state of this view, so both are heard.
        .onReceive(NotificationCenter.default.publisher(for: SessionAppearanceStore.didChange)) { _ in
            lookRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: Preferences.didChange)) { _ in
            lookRevision &+= 1
        }
        // Once the window has ARRIVED, either way, never on the way: a change to the
        // window's content while AppKit is working out the frame to animate to leaves it
        // a hundred thousand points wide on the way back out.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) {
            noteFullScreen(true, of: $0)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) {
            noteFullScreen(false, of: $0)
        }
        // A window the system restores straight into full screen is never told it
        // entered: it is asked when it becomes key.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
            if ($0.object as? NSWindow)?.styleMask.contains(.fullScreen) == true {
                noteFullScreen(true, of: $0)
            }
        }
        .ignoresSafeArea()
            // No background behind the toolbar — the window already has one.
            //
            // In a normal window this changes nothing: `titlebarAppearsTransparent` means
            // AppKit builds no titlebar background at all, and the window's own material
            // runs unbroken from the very top. In FULL SCREEN the titlebar and toolbar are
            // hosted in a window of AppKit's own, which paints an opaque bar behind them
            // whatever this says — see `FullScreenTitlebar`, which takes that bar off.
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            // Under the palette's scrim, over everything else.
            .overlay(alignment: .topLeading) { sidebarToggle.ignoresSafeArea() }
            // The palette is an OVERLAY, not a sheet. A sheet slides down from the title
            // bar and parks against it, which is where a document's dialogs live; a
            // command list is a thing you summon, and it should arrive where you are
            // looking — the middle — growing into place rather than descending.
            .overlay { paletteOverlay }
            // The overlay lives in the same window as the terminal, so nothing hands the
            // keyboard back when it closes the way a dismissed sheet did. Ask for it.
            .onChange(of: ui.isPaletteShown) { _, shown in
                if !shown { store?.reclaimKeyboardFocus() }
            }
            // Presented HERE rather than from the sidebar, so File ▸ New Project… reaches it
            // in a window whose sidebar is collapsed — which is a window with no `+` in it
            // at all.
            .sheet(isPresented: $ui.isCreatingProject) {
                NewProjectSheet(open: { sessions.open(directory: $0) },
                                isPresented: $ui.isCreatingProject)
            }
            // What the update that just installed changed. Dismissed, it hands the
            // keyboard back like the other sheets.
            .sheet(item: $ui.whatsNew) { content in
                WhatsNewSheet(content: content)
                    .onDisappear { store?.reclaimKeyboardFocus() }
            }
            // Here, like the sheet above, so it answers the sidebar, the belt and the File
            // menu alike. Escape cancels. The Close button is destructive and nothing more:
            // made the default action as well, it came out blue with red text.
            .alert(closingSessionTitle, isPresented: isConfirmingClose) {
                Button("Close Session", role: .destructive) {
                    if let id = ui.closingSessionID { sessions.close(id) }
                    ui.closingSessionID = nil
                }
                Button("Cancel", role: .cancel) { ui.closingSessionID = nil }
            } message: {
                Text("Its shells and agents stop. The project folder is not touched.")
            }
            // The toolbar is kept for what it does to the window — the unified titlebar's
            // height, which centres the traffic lights on the band — and holds nothing: the
            // window's controls are drawn in the content (`sidebarToggle`, `windowBarMenus`).
            // One empty item, so there is a toolbar at all. No glass round it: an item gets
            // a capsule of its own, and round an empty item that is a stray sliver.
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Color.clear.frame(width: 1, height: 1)
                        .accessibilityHidden(true)
                }
                .sharedBackgroundVisibility(.hidden)
            }
    }

    /// The sidebar's toggle, beside the traffic lights and level with them, sidebar open
    /// or hidden: nothing moves as it collapses. Hidden, it lies on the first pane's
    /// header, which keeps clear of it (`canvasCornerReserve`). In full screen, where
    /// there are no traffic lights, it stands in their place (`toggleLeading`).
    ///
    /// Drawn by the window's content under the transparent titlebar, not as a toolbar
    /// item: a toolbar lays its items out by its own rules and wraps each in glass.
    private var sidebarToggle: some View {
        // The sidebar toggle. It drives the same binding the system's did, so the
        // belt still steps aside first; View ▸ Show Sidebar (⌃⌘S) is the system's
        // menu item and is unaffected.
        Button {
            withAnimation {
                splitVisibility.wrappedValue = columnVisibility == .detailOnly
                    ? .all : .detailOnly
            }
        } label: {
            // The list that is up now: the belt along the bottom while the sidebar
            // is hidden, the sidebar's rail while it shows.
            SessionListGlyph(columnVisibility == .detailOnly ? .belt : .sidebar)
                .frame(width: WindowBarControls.box, height: WindowBarControls.box)
                .contentShape(.rect)
                .accessibilityLabel(columnVisibility == .detailOnly ? "Show Sidebar" : "Hide Sidebar")
        }
        .help(columnVisibility == .detailOnly ? "Show Sidebar (⌃⌘S)" : "Hide Sidebar (⌃⌘S)")
        .modifier(WindowBarControlLook())
        .modifier(WindowBarControlStyle(line: barLine))
        .padding(.leading, toggleLeading)
    }

    /// The window's own controls — the palette, Add Pane and the layout verbs — in the
    /// top right corner of the sidebar, level with the traffic lights. The sidebar draws
    /// them at its head, so they go where it goes: hidden with it, when the palette, the
    /// Pane menu and the belt still have every one of them.
    ///
    /// Split and zoom are PANE verbs and are on every pane's header; what is here acts on
    /// the window or the canvas as a whole. Every one is a menu command first.
    private var windowBarMenus: some View {
        HStack(spacing: WindowBarControls.spacing) {
            Button { ui.isPaletteShown = true } label: {
                // The ⌘ is a big symbol — a closed loop with four lobes — and at the
                // row's size it dwarfed the plus and the ellipsis. The small scale brings
                // it down to their optical weight.
                WindowBarGlyph("Commands", symbol: "command", scale: .small)
            }
            .help("Command Palette (⌘K)")
            .modifier(WindowBarControlLook())

            // Every pane kind, one click from the window itself. Buried in a menu bar
            // submenu they may as well not exist — this is where someone looks for
            // "another pane", and it is the only place the full list is discoverable.
            Menu {
                if ui.showsAgents {
                    // On the overview: an agent, in one of the open projects, and nothing
                    // else — a tile belongs to a project's canvas.
                    AgentProjectsMenuItems()
                } else {
                    Section("New Pane") {
                        Button("Shell") {
                            if let store { ShellWorkspace.openShell(in: store) }
                        }
                        ForEach(PaneKind.offered.filter { !$0.isShell }) { entry in
                            Button(entry.title) {
                                if let store { ShellWorkspace.openTile(entry.kind, in: store) }
                            }
                        }
                    }
                    // Each agent by name, the way the Pane menu has them: "Agent" on its
                    // own would open the default and leave the rest undiscoverable from
                    // the one place a new user looks.
                    Section("New Agent Pane") {
                        ForEach(store.map(ShellWorkspace.availableAgents(in:)) ?? []) { agent in
                            Button(agent.name) {
                                if let store { ShellWorkspace.openShell(agent: agent, in: store) }
                            }
                        }
                    }
                    // Dimmed rather than silent: with the canvas full, every one of these
                    // can only beep.
                    .disabled(store.map { !ShellWorkspace.canOpenNewPane(in: $0) } ?? true)
                }
            } label: {
                WindowBarGlyph("Add Pane", symbol: "plus")
            }
            .help("New pane")
            .modifier(WindowBarControlLook())

            // The window's own verbs, the few that are neither a pane's nor worth a
            // button each. A VIEW of the registry: every item here is an `AppCommand`, so
            // it is on the Pane menu and in the palette too.
            //
            // Equal column widths and row heights lead: they are the ones here that only
            // move dividers, where Layout's three save or replace the whole arrangement.
            Menu {
                // Grouped by what they act on, each group a submenu: the menu's first
                // level is a few short lines that say where to look, not eight commands
                // to read through. Moving a session to a window of its own and merging
                // windows were a third group here; they are on the Window menu and in
                // the palette, and were taken out of this one. A project's place in the
                // list is on the project's own right-click menu, not here.
                Menu("Arrange Panes") {
                    windowBarItem(PaneCommands.equalizeColumns)
                    windowBarItem(PaneCommands.equalizeRows)
                }
                Menu("Layout") {
                    ForEach(PaneCommands.layouts) { windowBarItem($0) }
                }
                // Not about this canvas at all: how the whole app looks.
                Divider()
                ColourModeMenu()
                GridModeMenu()
                MaterialMenu()
                AuroraToggle()
                FootersOnDemandToggle()
            } label: {
                WindowBarGlyph("More", symbol: "ellipsis")
            }
            .help("More")
            .modifier(WindowBarControlLook())
        }
        .modifier(WindowBarControlStyle(line: barLine))
    }
}

/// Switch Color Mode ▸ Light, Dark, System — the current one ticked. One definition for
/// the View menu and the window's `…` menu, so the two cannot drift apart; the same three
/// are `PaneCommands.colourModes` in the palette.
struct ColourModeMenu: View {
    /// Bumped when a setting changes, so the tick follows a change made anywhere else.
    @State private var revision = 0

    private var mode: Binding<Preferences.ThemeMode> {
        Binding(get: { _ = revision; return Preferences.themeMode },
                set: { Preferences.themeMode = $0 })
    }

    var body: some View {
        Picker("Switch Color Mode", selection: mode) {
            Text("Light").tag(Preferences.ThemeMode.light)
            Text("Dark").tag(Preferences.ThemeMode.dark)
            Text("System").tag(Preferences.ThemeMode.system)
        }
        .pickerStyle(.menu)
        .onReceive(NotificationCenter.default.publisher(for: Preferences.didChange)) { _ in
            revision &+= 1
        }
    }
}

/// Grid Mode ▸ Relaxed, Compact — the current one ticked (`Appearance.GridMode`). One
/// definition for the View menu and the window's `…` menu; `PaneCommands.gridModes` are
/// the same two in the palette.
struct GridModeMenu: View {
    @State private var revision = 0

    private var mode: Binding<Appearance.GridMode> {
        Binding(get: { _ = revision; return Appearance.gridMode },
                set: { Appearance.gridMode = $0 })
    }

    var body: some View {
        Picker("Grid Mode", selection: mode) {
            ForEach(Appearance.GridMode.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.menu)
        .onReceive(NotificationCenter.default.publisher(for: Preferences.didChange)) { _ in
            revision &+= 1
        }
    }
}

/// Material ▸ Glass, Plain — the current one ticked (`Appearance.SurfaceMaterial`). One
/// definition for the View menu and the window's `…` menu; `PaneCommands.materials` are
/// the same two in the palette, and Settings ▸ Appearance has the choice too.
struct MaterialMenu: View {
    @State private var revision = 0

    private var material: Binding<Appearance.SurfaceMaterial> {
        Binding(get: { _ = revision; return Appearance.material },
                set: { Appearance.material = $0 })
    }

    var body: some View {
        Picker("Material", selection: material) {
            ForEach(Appearance.SurfaceMaterial.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.menu)
        .onReceive(NotificationCenter.default.publisher(for: Preferences.didChange)) { _ in
            revision &+= 1
        }
    }
}

/// Aurora, ticked while it is on: the glow in the project's colour at the foot of the
/// window (`Appearance.aurora`). One definition for the View menu and the window's `…`
/// menu; `PaneCommands.toggleAurora` is the same switch in the palette, and Settings ▸
/// Appearance has it beside its strength.
struct AuroraToggle: View {
    @State private var revision = 0
    private var isPlain: Bool { _ = revision; return Appearance.plain }

    var body: some View {
        Toggle("Aurora", isOn: Binding(get: { _ = revision; return Appearance.aurora },
                                       set: { Appearance.aurora = $0 }))
            // The plain material draws none.
            .disabled(isPlain)
            .onReceive(NotificationCenter.default.publisher(for: Preferences.didChange)) { _ in
                revision &+= 1
            }
    }
}

/// Footers on Demand, ticked while it is on: a pane's footer shown only while the pane is
/// focused or under the pointer (`Preferences.footersOnDemand`). One definition for the
/// View menu and the window's `…` menu; `PaneCommands.toggleFootersOnDemand` is the same
/// switch in the palette, and Settings ▸ Panes has it too.
struct FootersOnDemandToggle: View {
    @State private var revision = 0

    var body: some View {
        Toggle("Footers on Demand",
               isOn: Binding(get: { _ = revision; return Preferences.footersOnDemand },
                             set: { Preferences.footersOnDemand = $0 }))
            .onReceive(NotificationCenter.default.publisher(for: Preferences.didChange)) { _ in
                revision &+= 1
            }
    }
}

/// What every control in the title band wears.
private struct WindowBarControlStyle: ViewModifier {
    /// The traffic lights' line, handed in rather than read here: a modifier with nothing
    /// in it is never run again, and the controls stayed on the compact grid's line after
    /// the grid went back to relaxed.
    let line: CGFloat

    func body(content: Content) -> some View {
        content
            // Button menus in the plain style, so each label is drawn as it is written —
            // see `AddProjectButton` — and with no chevron: the glyph is the disclosure.
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            // Never the keyboard's — see `ChromeIconButton`.
            .focusable(false)
            .fixedSize()
            // Centred on the traffic lights' line.
            .frame(height: 2 * line)
    }
}

/// The colours of a control in the title band: a pane header's own (`ChromeIconLabel`,
/// `PaneHeader.controlOpacity`). The secondary label at a focused header's strength at
/// rest; under the pointer the label, at full strength, on the same plate. They sit on
/// one line with the headers' buttons and were a shade brighter than every one of them.
private struct WindowBarControlLook: ViewModifier {
    @State private var isHovering = false

    private var colour: Color { isHovering ? Token.Colour.label : Token.Colour.secondaryLabel }

    func body(content: Content) -> some View {
        content
            // Both: a menu draws its label in the tint, a button in the foreground.
            .foregroundStyle(colour)
            .tint(colour)
            .opacity(isHovering ? 1 : 0.72)
            .background {
                if isHovering {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Token.Colour.label.opacity(0.10))
                }
            }
            .onHover { isHovering = $0 }
    }
}

/// Where the window's controls sit in the title band (`RootView.sidebarToggle`).
enum WindowBarControls {
    /// Each control's box, and the gap between two.
    static let box: CGFloat = 26
    static let spacing: CGFloat = 2
    /// The line the traffic lights are centred on, from the window's top, and so the line
    /// for every control in the title band and for the top row of pane headers: the
    /// lights, the controls and the headers' own buttons are one row.
    ///
    /// The SYSTEM's line, not one of ours. 26pt under the unified titlebar the relaxed
    /// grid has, 20pt under the compact one the compact grid has (`WindowChrome`) — the
    /// window's titlebar is chosen so the lights fall where the headers are, and nothing
    /// moves them. They were moved by hand for a while: AppKit puts the zoom button back
    /// through the whole of a sidebar collapse, and it slid about on its own.
    static var line: CGFloat { Appearance.compact ? 20 : 26 }
    /// Where the system starts the first traffic light, under each titlebar.
    static var lightsLeading: CGFloat { Appearance.compact ? 12 : 19 }
    /// Where the canvas starts under the window's top edge: the window padding in the
    /// relaxed grid, which centres the top row's headers on `line`, and the edge itself
    /// in the compact one. Compact panes stood 2pt under it for a while, to be on the
    /// traffic lights' line to the point: it read as a gap along the top of a grid that
    /// has none anywhere else, and the hairlines between panes stopped short of the edge.
    static var canvasTop: CGFloat { Appearance.canvasPadding }
    /// From one traffic light to the next, as the system spaces them.
    static let lightsStep: CGFloat = 23
    /// Where the sidebar's toggle starts: clear of the third traffic light.
    static var leading: CGFloat { lightsLeading + 2 * lightsStep + 14 + 7 }
    /// Where it starts in full screen, with no traffic lights to clear: centred on the
    /// column of project icons in the sidebar, whose rows start `sidebarRowLeading` in.
    static var fullScreenLeading: CGFloat {
        sidebarRowLeading + sidebarIconWidth / 2 - box / 2
    }
    /// Where a sidebar list row's content starts: the system's inset for a source list.
    static let sidebarRowLeading: CGFloat = 16
    /// A sidebar row's leading slot, which holds the project's icon (`SessionRow.iconWidth`).
    static let sidebarIconWidth: CGFloat = 20
    /// The sidebar's narrowest: the traffic lights and the toggle at one end of its head,
    /// the three controls at the other, and air between. Dragged narrower than this it
    /// does not squeeze: the split view holds it here, and hides it once the drag has
    /// gone half the width past — the column is the split view's own, and collapsible.
    static let sidebarMinWidth: CGFloat = 290
    /// Its widest.
    static let sidebarMaxWidth: CGFloat = 480
}

/// A glyph in the window's row of controls: the same size, weight and width for every one.
///
/// The plus and the ellipsis are SMALL symbols — two strokes, three dots — and at the
/// toolbar's own size they read as lighter, lesser controls beside the command glyph. A
/// size up from a pane header's 15pt, semibold like every chrome glyph, in a fixed box so
/// the three are evenly spaced whatever each symbol's own width is. `scale` is for the one
/// symbol that is big at any size: the ⌘, drawn at the small scale so it weighs the same
/// as its neighbours rather than looming over them.
struct WindowBarGlyph: View {
    let title: String
    let symbol: String
    var scale: Image.Scale = .medium

    init(_ title: String, symbol: String, scale: Image.Scale = .medium) {
        self.title = title
        self.symbol = symbol
        self.scale = scale
    }

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 17, weight: .semibold))
            .imageScale(scale)
            .labelStyle(.iconOnly)
            .frame(width: WindowBarControls.box, height: WindowBarControls.box)
            .contentShape(.rect)
    }
}

extension RootView {
    /// The scratch session's question, when its shell is standing in a project Ultra knows.
    private func setupNotice(for store: LayoutStore) -> TileNotice? {
        ProjectSetupOffers.shared.offer(for: store).map {
            TileNotice(symbol: "folder.fill", message: ProjectSetupOffers.question(for: $0),
                       tone: .info, stays: true)
        }
    }

    /// One registry command as a row of a window bar menu: dimmed when it cannot run.
    private func windowBarItem(_ command: AppCommand) -> some View {
        Button(command.title) { if let store { command.run(store) } }
            .disabled(store.map { !command.isEnabled($0) } ?? true)
    }

    /// Whether the close question is up. Setting it false — Escape, or either button —
    /// forgets the session it was about.
    private var isConfirmingClose: Binding<Bool> {
        Binding(get: { ui.closingSessionID != nil },
                set: { if !$0 { ui.closingSessionID = nil } })
    }

    /// Names the session, so the question is never about "this" when the pointer has
    /// already moved on to another row.
    private var closingSessionTitle: String {
        let title = sessions.sessions.first { $0.workspaceID == ui.closingSessionID }?
            .workspaceTitle
        return title.map { "Close “\($0)”?" } ?? "Close this session?"
    }

    /// The command palette and the scrim under it.
    ///
    /// Two transitions: the scrim fades, the palette SCALES — from 96% up to full, with a
    /// little overshoot — so it reads as settling into place rather than sliding in from
    /// an edge. A small step on purpose: from half size it arrived like a zoom, and a
    /// command list should feel summoned, not launched. Under Reduce Motion both fade.
    @ViewBuilder
    private var paletteOverlay: some View {
        let reduceMotion = Token.Environment_.reduceMotion
        // Pinned near the TOP rather than centred. The palette grows as the query narrows,
        // and a centred box grows both ways — the field you are typing into climbs the
        // window with every keystroke. Anchored at the top, only the bottom edge moves.
        ZStack(alignment: .top) {
            if ui.isPaletteShown {
                // Click-away is dismiss, the same as Escape. Dark rather than blurred: the
                // palette itself is glass, and glass over blur is two materials arguing.
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .contentShape(.rect)
                    .onTapGesture { ui.isPaletteShown = false }
                    .transition(.opacity)
                if let store {
                    CommandPalette(store: store, isPresented: $ui.isPaletteShown)
                        .padding(.top, 110)
                        .transition(reduceMotion
                                    ? .opacity
                                    : .scale(scale: 0.96).combined(with: .opacity))
                }
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.12)
                                : .spring(duration: 0.32, bounce: 0.22),
                   value: ui.isPaletteShown)
    }
}

#Preview("Root — three sessions", traits: .fixedLayout(width: 1100, height: 700)) {
    // Adopted rather than opened: a preview that called `ShellWorkspace.make` three times
    // would start three real shells the moment the canvas appeared.
    RootView(sessions: SessionList(storage: WorkspaceStorage(),
                                   adopting: [.placeholders(.threeAcross),
                                              .placeholders(.grid2x2),
                                              .placeholders(.single)]),
             ui: UIState())
}


/// The one folder picker behind File ▸ Open Folder…, New Session… and the sidebar's folder
/// button. One, so the three cannot drift apart — and several folders at once, because
/// setting up a window of related projects is the usual reason to reach for it, and one
/// panel per project was that many trips through the same dialog.
@MainActor
func chooseProjectFolders() -> [String] {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = true
    panel.prompt = "Open"
    panel.message = "Choose one or more project folders"
    guard panel.runModal() == .OK else { return [] }
    return panel.urls.map(\.path)
}

/// The window's name, centred in its header.
///
/// Not hit-testable: the header is where the window is dragged from, and the name must not
/// get in the way of that — nor of a toolbar button, should a narrow window bring one under
/// it. As tall as the unified titlebar, so the name sits on the toolbar buttons' centre line.
struct WindowHeaderTitle: View {
    let title: String

    var body: some View {
        // The band's gestures under the name, across the whole strip: a double-click
        // anywhere on it zooms, a drag moves the window — see `TitleBarGestures`.
        TitleBarGestures()
            .overlay {
                Text(title)
                    .font(Token.Type_.windowTitle)
                    .kerning(Token.Type_.windowTitleKerning)
                    // Greyed out: the name orients, it is not the thing being worked on.
                    .foregroundStyle(Token.Colour.secondaryLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    // Room either side for the leading and trailing toolbar items in a
                    // narrow window.
                    .padding(.horizontal, 180)
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity)
            .frame(height: Token.Space.titleBarHeight)
            .accessibilityHidden(true)   // the window's own title already names it
    }
}

#Preview("Window header title", traits: .fixedLayout(width: 900, height: 52)) {
    WindowHeaderTitle(title: "ultra-swift")
        .background(Token.Colour.tileBackground)
}
