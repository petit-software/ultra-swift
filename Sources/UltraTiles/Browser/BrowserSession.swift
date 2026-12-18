import AppKit
import Foundation
import WebKit

/// One page in a browser pane — one of its tabs: the web view, and what the pane's chrome
/// needs to know about it. `BrowserTabs` holds a pane's row of them.
///
/// Owned by `TileFactory`, not by the view, for the reason a shell's PTY and a chat's
/// conversation are: a pane is rebuilt whenever it is restored, converted or retargeted, and
/// a web view living in the view would reload the page — losing its scroll position, its
/// form state and its history — every time the layout so much as hiccuped.
///
/// The `WKWebView` is made on first use rather than in `init`. A session exists for every
/// tab of every browser pane in a restored workspace, including the tabs nobody has
/// switched to yet, and each web view is a WebContent process of its own.
@MainActor
@Observable
public final class BrowserSession: Identifiable {
    /// Which tab this is. Not saved: a restored tab is a new session on the same page.
    public let id = UUID()
    /// The page this pane is on — or will be, once its web view exists. What the pane's
    /// record persists, so a restored workspace reopens it.
    public private(set) var requestedURL: URL?
    public private(set) var title: String?
    public private(set) var canGoBack = false
    public private(set) var canGoForward = false
    public private(set) var isLoading = false
    /// 0…1, for the progress line under the address field.
    public private(set) var progress: Double = 0
    /// Why the last load failed, in words, for the notice bar. Cleared by the next load.
    public var error: String?
    /// Bumped to ask the pane to put the caret in its address field — Open Location (⌘L)
    /// arrives from the menu bar, which has no other way to reach a field inside a pane.
    public private(set) var addressFocusRequest = 0
    /// Whether the page is shown dark. Per pane, and saved with it: the dev server in one
    /// pane and the docs in the next are different pages with different ideas of a theme.
    /// A pane's tabs share it — `BrowserTabs` carries a change to the rest.
    ///
    /// Dark does two things. The web view's appearance is set dark, so a page with a dark
    /// theme of its own — `prefers-color-scheme` — uses it, which is always the better
    /// result. A page with no dark theme, which is most dev servers, is inverted instead,
    /// with its images and video inverted back so photos keep their colours. Light pins the
    /// page light, whatever the app's own appearance is.
    public private(set) var isDark: Bool

    /// The page or its title changed: the pane's header and its saved record follow.
    @ObservationIgnored public var onChange: ((URL?, String?) -> Void)?
    /// The page asked for a window of its own — `target="_blank"`, `window.open` — to be
    /// made from the configuration WebKit gives. Returns the tab it became. Set by whoever
    /// holds the pane's tabs; without it the page loads here instead.
    @ObservationIgnored public var openWindow: ((WKWebViewConfiguration, URL?) -> BrowserSession)?
    /// The page closed itself — `window.close()`, which is how a sign-in window ends.
    @ObservationIgnored public var closeWindow: (() -> Void)?
    /// The tab whose page opened this one. Nil for a tab the user opened.
    @ObservationIgnored public private(set) var openerID: BrowserSession.ID?

    /// Whether the page is being annotated: elements picked and commented on, to be sent
    /// to the shell together. See `BrowserAnnotations`.
    public internal(set) var isAnnotating = false
    /// The comments made so far, in the order their markers are numbered.
    public internal(set) var annotations: [BrowserAnnotation] = []
    /// The element that has been picked and is waiting for its comment.
    public internal(set) var pendingPick: BrowserPick?
    @ObservationIgnored var nextAnnotationID = 0
    @ObservationIgnored var annotationPointerOverChrome = false
    /// Type text at the shell's prompt. Set by whoever holds the pane's tabs.
    @ObservationIgnored public var sendToShell: ((String) -> Void)?
    /// Where a screenshot of the annotated page goes — the project's `.ultra/` folder.
    @ObservationIgnored public var screenshotFolder: (() -> URL?)?
    /// Put text on the clipboard. The general pasteboard, unless a test says otherwise.
    @ObservationIgnored var copyToClipboard: (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Ask the user for the files a page wants. The open panel, unless a test says otherwise.
    @ObservationIgnored var chooseFiles: (BrowserFileRequest, WKWebView) async -> [URL]? =
        BrowserDialogs.chooseFiles
    /// Put one of JavaScript's dialogs to the user, headed by the page that asked. Nil is
    /// Cancel. An alert, unless a test says otherwise.
    @ObservationIgnored var ask: (BrowserQuestion, String, WKWebView) async -> String? =
        BrowserDialogs.ask

    /// What the pane says about a download: on its way, arrived, or why not.
    public var downloadNotice: TileNotice?
    /// The last file downloaded here, for Show Last Download in Finder.
    public internal(set) var lastDownload: URL?
    /// The downloads on their way, each with where it is going once that is decided.
    var activeDownloads: [(download: WKDownload, file: URL?)] = []
    /// Where downloads go. The user's Downloads folder, unless a test says otherwise.
    @ObservationIgnored var downloadsFolder: () -> URL = BrowserDownloads.defaultFolder

    @ObservationIgnored private var madeWebView: WKWebView?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var delegate: Delegate?

    public init(url: URL? = nil, isDark: Bool = false) {
        self.requestedURL = url
        self.isDark = isDark
    }

    /// A window another tab's page opened. Its web view is made now, from WebKit's own
    /// configuration, because that is what ties the two pages together: `window.opener` in
    /// this one, and the handle `window.open` returned in the other. "Sign in with Google"
    /// and its like are a window that posts its answer to its opener and closes, so a tab
    /// that merely loaded the same address signed in and had nobody to tell.
    ///
    /// Nothing is loaded here: WebKit loads the page into the web view it is handed.
    init(openedBy opener: BrowserSession.ID, configuration: WKWebViewConfiguration,
         url: URL?, isDark: Bool) {
        // A window opened empty, to be written into or sent somewhere, is still a page.
        // With no URL the pane would show its "Type an address" state over it.
        let isEmpty = url?.absoluteString.isEmpty ?? true
        self.requestedURL = isEmpty ? URL(string: "about:blank") : url
        self.isDark = isDark
        self.openerID = opener
        // WebKit's copy shares the opener's controller, which would report this page's
        // annotations to the opener, lose its scripts to this tab's, and throw when the
        // same handler name is added twice.
        configuration.userContentController = WKUserContentController()
        _ = makeWebView(configuration)
    }

    /// What WebKit leaves off a web view's user agent and Safari has: without the
    /// `Version/… Safari/…` at its end, sites take the pane for a page embedded in an app.
    /// Google refuses to sign in there, and others serve their unsupported-browser page.
    /// Safari's version is the system's.
    static let userAgentSuffix =
        "Version/\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).0 Safari/605.1.15"

    /// The web view, made — and pointed at `requestedURL` — the first time it is asked for.
    public var webView: WKWebView {
        if let madeWebView { return madeWebView }
        let configuration = WKWebViewConfiguration()
        // The shared, persistent store: a login to a dev server survives a relaunch, the way
        // it does in a browser. Per-project isolation is a choice to make later, on purpose.
        configuration.websiteDataStore = .default()
        configuration.applicationNameForUserAgent = Self.userAgentSuffix
        // What makes Web Inspector open in this app — see `isInspectable`, below.
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        let view = makeWebView(configuration)
        if let requestedURL { load(requestedURL, in: view) }
        return view
    }

    private func makeWebView(_ configuration: WKWebViewConfiguration) -> WKWebView {
        // Where an annotated page reports the element that was picked.
        configuration.userContentController.add(BrowserAnnotationReceiver(session: self),
                                                name: BrowserAnnotations.handlerName)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsBackForwardNavigationGestures = true
        view.allowsMagnification = true
        // Right-click ▸ Inspect Element. This is a developer's browser; the page being
        // debugged is usually the reason the pane is open.
        //
        // `isInspectable` alone is NOT that: it lets Safari's Develop menu attach from
        // outside, and nothing more. The inspector in the app itself — the menu item, and
        // `_inspector.show()` behind the footer's button and ⌥⌘I — is switched by the
        // `developerExtrasEnabled` preference, set on the configuration above. Without it
        // `show` returned having done nothing, and the button looked broken because it was.
        view.isInspectable = true
        applyTheme(to: view)
        let delegate = Delegate(session: self)
        view.navigationDelegate = delegate
        view.uiDelegate = delegate
        self.delegate = delegate
        madeWebView = view
        observe(view)
        return view
    }

    /// The web view if it has been made, without making it. For asking about the page — the
    /// canvas choosing where the keyboard goes — without starting a WebContent process.
    public var existingWebView: WKWebView? { madeWebView }

    // MARK: - Verbs

    /// Load what was typed. False, with `error` set, when it is not an address.
    @discardableResult
    public func open(text: String) -> Bool {
        guard let url = BrowserAddress.url(from: text) else {
            error = "“\(text.trimmingCharacters(in: .whitespaces))” is not an address"
            return false
        }
        open(url)
        return true
    }

    public func open(_ url: URL) {
        error = nil
        // The last page's title is not this page's. Kept, it stuck to the header until the
        // new page's arrived — and stuck for good when the new page had the same title,
        // because the title observer only reports a change.
        title = nil
        requestedURL = url
        if let madeWebView { load(url, in: madeWebView) }
        onChange?(url, nil)
    }

    public func reload() {
        guard let madeWebView else { return }
        error = nil
        // A page that failed to load has nothing to reload; go back to what was asked for.
        if madeWebView.url == nil, let requestedURL {
            load(requestedURL, in: madeWebView)
        } else {
            madeWebView.reload()
        }
    }

    public func stopLoading() { madeWebView?.stopLoading() }
    public func goBack() { madeWebView?.goBack() }
    public func goForward() { madeWebView?.goForward() }

    /// Hand the page to the system's default browser, for what a pane is not: extensions,
    /// a password manager, a second window.
    public func openInDefaultBrowser() {
        guard let url = madeWebView?.url ?? requestedURL else { return }
        NSWorkspace.shared.open(url)
    }

    public func focusAddress() { addressFocusRequest += 1 }

    /// Open Web Inspector on the page, the same one Right-click ▸ Inspect Element opens.
    ///
    /// WebKit has no public call to show it — `isInspectable` only allows it — so this goes
    /// through the web view's own `_inspector`, and does nothing if a WebKit ever drops it.
    public func showInspector() {
        guard let madeWebView,
              madeWebView.responds(to: NSSelectorFromString("_inspector")),
              let inspector = madeWebView.value(forKey: "_inspector") as? NSObject,
              inspector.responds(to: NSSelectorFromString("show")) else { return }
        inspector.perform(NSSelectorFromString("show"))
    }

    /// Empty the caches — and nothing else — then reload from the network.
    ///
    /// Caches only: cookies, local storage and IndexedDB stay, so the dev server's login
    /// survives. The point is a stale bundle or stylesheet, not a signed-out browser. The
    /// store is shared, so every browser pane's cache goes, which is also what Safari's
    /// Empty Caches does.
    public func emptyCaches() {
        let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                                  WKWebsiteDataTypeFetchCache]
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
            [weak self] in
            MainActor.assumeIsolated {
                guard let self, let view = self.madeWebView, view.url != nil else { return }
                view.reloadFromOrigin()
            }
        }
    }

    public func setDark(_ dark: Bool) {
        guard dark != isDark else { return }
        isDark = dark
        if let madeWebView { applyTheme(to: madeWebView) }
        onChange?(requestedURL, title)
    }

    public func toggleDark() { setDark(!isDark) }

    /// Give the keyboard to the page itself.
    public func focusPage() {
        guard let madeWebView else { return }
        madeWebView.window?.makeFirstResponder(madeWebView)
    }

    /// Give the keyboard to the page unless another pane is using it.
    ///
    /// For a tab coming forward. The tab that was showing took its web view out of the
    /// window with it, so a keyboard that was on that page is now on nothing — the window
    /// itself — and belongs on this one. But a tab can also come forward on its own: a page
    /// calls `window.open` while the user is typing in a shell two panes away, and taking
    /// the keyboard then would be the browser typing over their command.
    public func focusPageIfUnclaimed() {
        guard let madeWebView, let window = madeWebView.window else { return }
        var pane: NSView = madeWebView
        while let parent = pane.superview, !(pane is BrowserHostingView) { pane = parent }
        var responder = window.firstResponder as? NSView
        // A field editor answers for the field it is editing, which is what is in the tree.
        if let editor = responder as? NSTextView, editor.isFieldEditor {
            responder = editor.delegate as? NSView ?? responder
        }
        let isOurs = responder?.isDescendant(of: pane) ?? false
        guard window.firstResponder === window || isOurs else { return }
        window.makeFirstResponder(madeWebView)
    }

    /// For previews: show a page without a network.
    public func showHTML(_ html: String) {
        webView.loadHTMLString(html, baseURL: nil)
    }

    /// The pane is closing. Stops the page, and with it any media, timers and sockets it
    /// was holding, rather than waiting for the web view to be deallocated.
    public func close() {
        observations = []
        isAnnotating = false
        annotations = []
        pendingPick = nil
        madeWebView?.stopLoading()
        madeWebView?.navigationDelegate = nil
        madeWebView?.uiDelegate = nil
        madeWebView?.removeFromSuperview()
        madeWebView = nil
        delegate = nil
    }

    // MARK: - Web view plumbing

    /// The appearance first, so a page's own dark theme is in effect before the fallback
    /// decides whether it is needed. The script is installed for every future load and run
    /// on the current page, so the switch is immediate and survives navigation.
    private func applyTheme(to view: WKWebView) {
        view.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        // What shows past the page's edges when it is rubber-banded, and during a load:
        // white behind a dark page is a flash on every navigation.
        view.underPageBackgroundColor = isDark ? NSColor(white: 0.1, alpha: 1) : .white
        let controller = view.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: Self.darkScript(isDark: isDark),
                                              injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true))
        // A turn later, so the appearance change has reached the page's media queries
        // before the script looks at the page's colours.
        let dark = isDark
        DispatchQueue.main.async {
            view.evaluateJavaScript("window.__ultraSetDark && window.__ultraSetDark(\(dark))")
        }
    }

    /// The fallback for pages with no dark theme. A string here rather than a bundled
    /// resource: it is short, and a script loaded from a bundle is one more thing a build
    /// can be missing.
    ///
    /// A page counts as already dark when it says it supports a dark scheme, or when its
    /// background is dark once the appearance is — either way, inverting it would turn it
    /// back to light.
    static func darkScript(isDark: Bool) -> String {
        #"""
        (function () {
          var id = 'ultra-force-dark';
          function luminance(color) {
            var m = color && color.match(/rgba?\(([^)]+)\)/);
            if (!m) return null;
            var p = m[1].split(',').map(parseFloat);
            if (p.length > 3 && p[3] === 0) return null;
            return (0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2]) / 255;
          }
          function alreadyDark() {
            var meta = document.querySelector('meta[name="color-scheme"]');
            if (meta && /dark/.test(meta.content)) return true;
            var root = document.documentElement;
            if (/dark/.test(getComputedStyle(root).colorScheme || '')) return true;
            var nodes = [document.body, root];
            for (var i = 0; i < nodes.length; i++) {
              if (!nodes[i]) continue;
              var l = luminance(getComputedStyle(nodes[i]).backgroundColor);
              if (l !== null) return l < 0.4;
            }
            return false;
          }
          window.__ultraSetDark = function (on) {
            var style = document.getElementById(id);
            if (style) style.remove();
            if (!on || alreadyDark()) return;
            style = document.createElement('style');
            style.id = id;
            style.textContent =
              'html { filter: invert(1) hue-rotate(180deg); background: #fff; }' +
              'img, video, picture, canvas, iframe, embed, object, [style*="background-image"]' +
              ' { filter: invert(1) hue-rotate(180deg); }';
            (document.head || document.documentElement).appendChild(style);
          };
          window.__ultraSetDark(\#(isDark));
        })();
        """#
    }

    private func load(_ url: URL, in view: WKWebView) {
        if url.isFileURL {
            view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            view.load(URLRequest(url: url))
        }
    }

    /// KVO rather than delegate callbacks for the state the chrome shows: `canGoBack` and
    /// friends change on things no delegate method reports, like a same-document
    /// `pushState` in a single-page app.
    private func observe(_ view: WKWebView) {
        func watch<Value>(_ path: KeyPath<WKWebView, Value>,
                          _ apply: @escaping @MainActor (BrowserSession, WKWebView) -> Void)
            -> NSKeyValueObservation {
            view.observe(path, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    apply(self, view)
                }
            }
        }
        observations = [
            watch(\.canGoBack) { $0.canGoBack = $1.canGoBack },
            watch(\.canGoForward) { $0.canGoForward = $1.canGoForward },
            watch(\.isLoading) { $0.isLoading = $1.isLoading },
            watch(\.estimatedProgress) { $0.progress = $1.estimatedProgress },
            watch(\.title) { session, view in
                let title = view.title.flatMap { $0.isEmpty ? nil : $0 }
                guard session.title != title else { return }
                session.title = title
                session.onChange?(session.requestedURL, title)
            },
            watch(\.url) { session, view in
                // Nil while a load is being set up, and for a page that failed. The last
                // real page is what should be remembered, not the gap between two.
                guard let url = view.url, url != session.requestedURL else { return }
                session.requestedURL = url
                session.onChange?(url, session.title)
            },
        ]
    }

    fileprivate func noteFailure(_ error: Error) {
        let nsError = error as NSError
        // A load replaced by another — a click during a load, a redirect — is not a failure.
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        // Frame load interrupted: WebKit's word for "this was a download, not a page".
        if nsError.domain == "WebKitErrorDomain", nsError.code == 102 { return }
        self.error = Self.describe(nsError, url: requestedURL)
    }

    fileprivate func noteCommit() { error = nil }

    /// A sentence for the notice bar. The common case in this app is a dev server that is not
    /// running, and "Could not connect to the server." does not say which one.
    static func describe(_ error: NSError, url: URL?) -> String {
        let place = url.map(Self.place(of:))
        guard error.domain == NSURLErrorDomain else { return error.localizedDescription }
        switch error.code {
        case NSURLErrorCannotConnectToHost:
            return "Nothing is answering at \(place ?? "that address") — is the server running?"
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return "Could not find \(place ?? "that host")"
        case NSURLErrorNotConnectedToInternet:
            return "Not connected to the internet"
        case NSURLErrorTimedOut:
            return "\(place ?? "The page") took too long to answer"
        default:
            return error.localizedDescription
        }
    }

    /// `localhost:3000`, `example.com`, or the whole URL for one with no host.
    static func place(of url: URL) -> String {
        guard let host = url.host else { return url.absoluteString }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// The web view's delegates. A separate object because `WKNavigationDelegate` is an
    /// `NSObjectProtocol`, and the session is an `@Observable` Swift class.
    @MainActor
    private final class Delegate: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        weak var session: BrowserSession?

        init(session: BrowserSession) { self.session = session }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            session?.noteCommit()
        }

        /// A page that arrived while the pane was being annotated is annotated too.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            session?.installAnnotationOverlay()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!,
                     withError error: Error) {
            session?.noteFailure(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            session?.noteFailure(error)
        }

        /// `target="_blank"` and `window.open`. A pane has no second window to put the page
        /// in, so it goes in a new tab — whose web view is returned, for WebKit to load the
        /// page into with its opener known. A session nobody gave tabs to loads it here
        /// instead of nowhere, which is WebKit's default when this returns nil.
        func webView(_ webView: WKWebView,
                     createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard navigationAction.targetFrame == nil else { return nil }
            if let openWindow = session?.openWindow {
                return openWindow(configuration, navigationAction.request.url).webView
            }
            webView.load(navigationAction.request)
            return nil
        }

        func webViewDidClose(_ webView: WKWebView) {
            session?.closeWindow?()
        }

        // A file to keep rather than a page to show. Nothing is a download until these
        // say so, and no download gets anywhere until it is given a place.

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            navigationAction.shouldPerformDownload ? .download : .allow
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            BrowserDownloads.isDownload(canShowMIMEType: navigationResponse.canShowMIMEType,
                                        response: navigationResponse.response) ? .download : .allow
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction,
                     didBecome download: WKDownload) {
            session?.begin(download, delegate: self)
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse,
                     didBecome download: WKDownload) {
            session?.begin(download, delegate: self)
        }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                      suggestedFilename: String) async -> URL? {
            session?.destination(for: download, suggestedFilename: suggestedFilename)
        }

        func downloadDidFinish(_ download: WKDownload) {
            session?.finished(download)
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            session?.failed(download, error: error)
        }

        // What a page asks the user through the browser. Without these WebKit answers
        // for them — no file, no dialog — and "Select file" does nothing at all.

        func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                     initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
            await session?.chooseFiles(BrowserFileRequest(parameters), webView)
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo) async {
            _ = await session?.ask(.alert(message),
                                   BrowserDialogs.place(of: frame.securityOrigin), webView)
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo) async -> Bool {
            await session?.ask(.confirm(message),
                               BrowserDialogs.place(of: frame.securityOrigin), webView) != nil
        }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                     defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
            await session?.ask(.prompt(prompt, defaultText: defaultText ?? ""),
                               BrowserDialogs.place(of: frame.securityOrigin), webView)
        }
    }
}
