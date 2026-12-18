import Foundation
import JavaScriptCore
import Testing
import UniformTypeIdentifiers
@testable import UltraCore
@testable import UltraLayout
@testable import UltraTiles

@Suite("Browser address")
struct BrowserAddressTests {

    @Test("a URL with a scheme loads as written")
    func withScheme() {
        #expect(BrowserAddress.url(from: "https://example.com/a?b=1")?.absoluteString
                == "https://example.com/a?b=1")
        #expect(BrowserAddress.url(from: "http://localhost:3000")?.absoluteString
                == "http://localhost:3000")
        #expect(BrowserAddress.url(from: "  https://swift.org  ")?.absoluteString
                == "https://swift.org")
    }

    @Test("a local address gets plain HTTP, because a dev server rarely speaks TLS")
    func localGetsHTTP() {
        #expect(BrowserAddress.url(from: "localhost:3000")?.absoluteString
                == "http://localhost:3000")
        #expect(BrowserAddress.url(from: "localhost")?.absoluteString == "http://localhost")
        #expect(BrowserAddress.url(from: "127.0.0.1:8080/api")?.absoluteString
                == "http://127.0.0.1:8080/api")
        #expect(BrowserAddress.url(from: "192.168.1.20:5173")?.absoluteString
                == "http://192.168.1.20:5173")
        #expect(BrowserAddress.url(from: "myapp.local")?.absoluteString == "http://myapp.local")
        #expect(BrowserAddress.url(from: "api.localhost:4000")?.absoluteString
                == "http://api.localhost:4000")
    }

    @Test("anything else that looks like a host gets HTTPS")
    func remoteGetsHTTPS() {
        #expect(BrowserAddress.url(from: "example.com")?.absoluteString == "https://example.com")
        #expect(BrowserAddress.url(from: "docs.swift.org/swift-book")?.absoluteString
                == "https://docs.swift.org/swift-book")
        // A public address is not local just for being numeric.
        #expect(BrowserAddress.url(from: "8.8.8.8")?.absoluteString == "https://8.8.8.8")
    }

    @Test("a path is a file on this machine")
    func paths() {
        #expect(BrowserAddress.url(from: "/tmp/index.html")?.isFileURL == true)
        #expect(BrowserAddress.url(from: "~/site/index.html")?.path.hasPrefix("/") == true)
    }

    @Test("text that is not an address is refused, not searched for")
    func refusesNonAddresses() {
        #expect(BrowserAddress.url(from: "") == nil)
        #expect(BrowserAddress.url(from: "   ") == nil)
        #expect(BrowserAddress.url(from: "how do I exit vim") == nil)
        #expect(BrowserAddress.url(from: "swift") == nil)
        #expect(BrowserAddress.url(from: "ftp://example.com") == nil)
    }

    @Test("a loaded page reads back the way it was typed")
    func display() {
        #expect(BrowserAddress.display(URL(string: "http://localhost:3000/")!)
                == "http://localhost:3000")
        #expect(BrowserAddress.display(URL(string: "https://example.com/a/")!)
                == "https://example.com/a/")
    }
}

@Suite("Browser pane record")
@MainActor
struct BrowserRecordTests {

    @Test("the record keeps the URL, the page title and the host, so a restore reopens the page")
    func record() {
        let root = URL(fileURLWithPath: "/tmp/project")
        let record = TileFactory.browserRecord(url: URL(string: "http://localhost:3000/login"),
                                               title: "Sign in", root: root)
        #expect(record.kind == .browser)
        #expect(record.command == "http://localhost:3000/login")
        #expect(record.title == "Sign in")
        #expect(record.subtitle == "localhost:3000")
        #expect(record.icon == "globe")
    }

    @Test("the page's mode is the pane's appearance, so the whole pane matches the page")
    func darkRecord() {
        let root = URL(fileURLWithPath: "/tmp")
        let url = URL(string: "http://localhost:3000")
        let dark = TileFactory.browserRecord(url: url, title: nil, isDark: true, root: root)
        let light = TileFactory.browserRecord(url: url, title: nil, root: root)
        #expect(dark.appearance == .dark)
        #expect(light.appearance == .light)
    }

    @Test("a restored dark pane comes back dark")
    func restoreDark() {
        let paneID = PaneID()
        let saved = TileFactory.browserRecord(url: URL(string: "http://localhost:3000"),
                                              title: nil, isDark: true,
                                              root: URL(fileURLWithPath: "/tmp"))
        let factory = TileFactory(context: .inert(), restoring: [paneID: saved])
        _ = factory.makeContent(for: paneID)
        #expect(factory.browserSession(for: paneID)?.isDark == true)
    }

    @Test("switching a pane dark changes its saved record")
    func toggleUpdatesRecord() {
        let paneID = PaneID()
        let saved = TileFactory.browserRecord(url: URL(string: "http://localhost:3000"),
                                              title: nil, root: URL(fileURLWithPath: "/tmp"))
        let factory = TileFactory(context: .inert(), restoring: [paneID: saved])
        var changed: PaneRecord?
        factory.onRecordChange = { _, record in changed = record }
        _ = factory.makeContent(for: paneID)
        factory.browserSession(for: paneID)?.setDark(true)
        #expect(changed?.appearance == .dark)
    }

    @Test("the dark-page script parses, in both modes", arguments: [true, false])
    func darkScriptParses(isDark: Bool) throws {
        // Parsed, not run: `new Function` compiles the source without executing it, so a
        // syntax error — the kind a Swift raw string makes easy — fails here, not silently
        // inside a web page where nothing reports it.
        let context = try #require(JSContext())
        var failure: String?
        context.exceptionHandler = { _, value in failure = value?.toString() }
        let source = BrowserSession.darkScript(isDark: isDark)
        context.setObject(source, forKeyedSubscript: "source" as NSString)
        context.evaluateScript("new Function(source)")
        #expect(failure == nil)
        #expect(source.contains("__ultraSetDark(\(isDark))"))
    }

    @Test("an empty pane is called Browser and has nothing to reopen")
    func emptyRecord() {
        let record = TileFactory.browserRecord(url: nil, title: nil,
                                               root: URL(fileURLWithPath: "/tmp"))
        #expect(record.title == "Browser")
        #expect(record.command == nil)
        #expect(record.subtitle == nil)
    }

    @Test("a restored browser pane comes back on its page")
    func restore() {
        let paneID = PaneID()
        let saved = TileFactory.browserRecord(url: URL(string: "https://example.com/docs"),
                                              title: "Docs", root: URL(fileURLWithPath: "/tmp"))
        let factory = TileFactory(context: .inert(), restoring: [paneID: saved])
        let built = factory.makeContent(for: paneID)
        #expect(built?.record.kind == .browser)
        #expect(factory.browserSession(for: paneID)?.requestedURL?.absoluteString
                == "https://example.com/docs")
    }
}

@Suite("Browser tabs")
@MainActor
struct BrowserTabsTests {
    private let root = URL(fileURLWithPath: "/tmp/project")
    private let server = URL(string: "http://localhost:3000")!
    private let docs = URL(string: "https://example.com/docs")!
    private let api = URL(string: "https://example.com/api")!

    @Test("a pane starts as one empty tab, and its last tab cannot be closed")
    func startsWithOne() {
        let tabs = BrowserTabs()
        #expect(tabs.sessions.count == 1)
        #expect(tabs.selected.requestedURL == nil)
        #expect(!tabs.canClose)
        tabs.closeSelected()
        #expect(tabs.sessions.count == 1)
    }

    @Test("a new tab goes last, is the one showing, and takes the pane's mode")
    func newTab() {
        let tabs = BrowserTabs(urls: [server], isDark: true)
        let first = tabs.selectedID
        let added = tabs.newTab()
        #expect(tabs.sessions.map(\.id) == [first, added.id])
        #expect(tabs.selectedID == added.id)
        #expect(added.requestedURL == nil)
        #expect(added.isDark)
        #expect(tabs.canClose)
    }

    @Test("closing the showing tab lands on the one before it")
    func closeLandsOnNeighbour() {
        let tabs = BrowserTabs(urls: [server, docs, api], selected: 2)
        let ids = tabs.sessions.map(\.id)
        tabs.closeSelected()
        #expect(tabs.selectedID == ids[1])
        // Closing a tab that is not showing leaves the selection where it was.
        tabs.close(ids[0])
        #expect(tabs.sessions.map(\.id) == [ids[1]])
        #expect(tabs.selectedID == ids[1])
    }

    @Test("next and previous wrap round the row")
    func stepping() {
        let tabs = BrowserTabs(urls: [server, docs, api])
        let ids = tabs.sessions.map(\.id)
        tabs.selectPrevious()
        #expect(tabs.selectedID == ids[2])
        tabs.selectNext()
        #expect(tabs.selectedID == ids[0])
        tabs.selectNext()
        #expect(tabs.selectedID == ids[1])
    }

    @Test("the mode is the pane's: set on one tab, it reaches the rest")
    func darkIsShared() {
        let tabs = BrowserTabs(urls: [server, docs, api])
        tabs.sessions[1].setDark(true)
        #expect(tabs.sessions.allSatisfy { $0.isDark })
        #expect(tabs.isDark)
        tabs.selected.toggleDark()
        #expect(tabs.sessions.allSatisfy { !$0.isDark })
    }

    /// What "Sign in with Google" does, with real web views: a window that tells the page
    /// that opened it how it went, and closes.
    @Test("a window a page opens is a tab that can answer its opener, and goes when it closes itself",
          .timeLimit(.minutes(1)))
    func popupAnswersOpener() async throws {
        let tabs = BrowserTabs(urls: [nil, nil, nil])
        let ids = tabs.sessions.map(\.id)
        let opener = tabs.sessions[0]
        opener.showHTML("""
            <title>waiting</title><script>
            addEventListener('message', e => { document.title = e.data });
            window.popup = window.open('');
            </script>
            """)
        while tabs.sessions.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
        let popup = tabs.selected
        #expect(popup.openerID == opener.id)
        // A page, not the pane's empty state.
        #expect(popup.requestedURL != nil)
        // Each has a controller of its own, so annotations are reported to the right tab.
        #expect(popup.webView.configuration.userContentController
                !== opener.webView.configuration.userContentController)

        _ = try await popup.webView.evaluateJavaScript(
            "opener.postMessage('signed in', '*'); setTimeout(() => window.close(), 50); 0")
        while tabs.sessions.count > 3 || opener.title != "signed in" {
            try await Task.sleep(for: .milliseconds(20))
        }
        // Back to the page that asked, not to the tab beside the window.
        #expect(tabs.sessions.map(\.id) == ids)
        #expect(tabs.selectedID == opener.id)
        tabs.closeAll()
    }

    @Test("a page cannot close a tab the user opened")
    func pageCannotCloseUsersTab() {
        let tabs = BrowserTabs(urls: [server, docs])
        tabs.sessions[1].closeWindow?()
        #expect(tabs.sessions.count == 2)
    }

    @Test("a page sees Safari's user agent, not an embedded web view's")
    func userAgent() async throws {
        let session = BrowserSession()
        let agent = try await session.webView.evaluateJavaScript("navigator.userAgent") as? String
        #expect(agent?.contains(/\ Version\/\d+\.0 Safari\/605\.1\.15$/) == true)
        session.close()
    }

    @Test("one tab saves no state; several save their pages, in order, and which is showing")
    func state() throws {
        #expect(BrowserTabs(urls: [server]).state.encoded == nil)

        let tabs = BrowserTabs(urls: [server, nil, docs], selected: 2)
        let data = try #require(tabs.state.encoded)
        let state = try #require(BrowserPaneState.decode(data))
        #expect(state.tabs == [server.absoluteString, nil, docs.absoluteString])
        #expect(state.selected == 2)
        // The same tabs are the same bytes, so an unchanged record is not written again.
        #expect(tabs.state.encoded == data)
        #expect(BrowserPaneState.decode(nil) == nil)
        #expect(BrowserPaneState.decode(Data("not json".utf8)) == nil)
    }

    @Test("the record is the showing tab's, and follows the selection")
    func recordFollowsSelection() {
        let paneID = PaneID()
        let factory = TileFactory(context: .inert(root: root))
        factory.stage(.browser)
        factory.stage(browse: server)
        var changed: PaneRecord?
        factory.onRecordChange = { _, record in changed = record }
        let built = factory.makeContent(for: paneID)
        #expect(built?.record.command == server.absoluteString)
        #expect(built?.record.tileState == nil)

        let tabs = try! #require(factory.browserTabs(for: paneID))
        tabs.newTab(url: docs)
        #expect(changed?.command == docs.absoluteString)
        #expect(changed?.subtitle == "example.com")
        #expect(BrowserPaneState.decode(changed?.tileState)?.tabs.count == 2)
        #expect(factory.browserSession(for: paneID)?.requestedURL == docs)

        tabs.selectPrevious()
        #expect(changed?.command == server.absoluteString)
        #expect(BrowserPaneState.decode(changed?.tileState)?.selected == 0)

        // Back to one tab, back to a record with no state of its own.
        tabs.close(tabs.sessions[1].id)
        #expect(changed?.tileState == nil)
    }

    @Test("a restored pane comes back with every tab, on the one that was showing")
    func restore() {
        let paneID = PaneID()
        let state = BrowserPaneState(tabs: [server.absoluteString, docs.absoluteString, nil],
                                     selected: 1)
        let saved = TileFactory.browserRecord(url: docs, title: "Docs", isDark: true,
                                              tabs: state, root: root)
        let factory = TileFactory(context: .inert(root: root), restoring: [paneID: saved])
        let built = factory.makeContent(for: paneID)
        let tabs = try! #require(factory.browserTabs(for: paneID))
        #expect(tabs.sessions.map(\.requestedURL) == [server, docs, nil])
        #expect(tabs.selected.requestedURL == docs)
        #expect(tabs.sessions.allSatisfy { $0.isDark })
        // The page titles are not saved, so the header reads "Browser" until the page loads;
        // everything else about the record is what was written.
        #expect(built?.record.command == saved.command)
        #expect(built?.record.tileState == saved.tileState)
        #expect(built?.record.appearance == .dark)
    }

    @Test("a record from before panes had tabs restores as its one page")
    func restoreLegacy() {
        let paneID = PaneID()
        let saved = TileFactory.browserRecord(url: docs, title: "Docs", root: root)
        #expect(saved.tileState == nil)
        let factory = TileFactory(context: .inert(root: root), restoring: [paneID: saved])
        _ = factory.makeContent(for: paneID)
        #expect(factory.browserTabs(for: paneID)?.sessions.map(\.requestedURL) == [docs])
    }

    @Test("closing the pane closes every tab and forgets them")
    func release() {
        let paneID = PaneID()
        let factory = TileFactory(context: .inert(root: root))
        factory.stage(.browser)
        _ = factory.makeContent(for: paneID)
        factory.browserTabs(for: paneID)?.newTab(url: docs)
        factory.release(paneID)
        #expect(factory.browserTabs(for: paneID) == nil)
        #expect(factory.browserSession(for: paneID) == nil)
    }
}

@Suite("Browser dialogs")
@MainActor
struct BrowserDialogTests {
    /// With real web views: the click on the page's own input reaches the session, and
    /// the file it answers with reaches the page.
    @Test("a page that asks for a file is asked what it takes, and gets the file chosen",
          .timeLimit(.minutes(1)))
    func pageGetsTheFile() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ultra-upload-\(UUID().uuidString).csv")
        try Data("a,b\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let session = BrowserSession()
        var asked: [BrowserFileRequest] = []
        session.chooseFiles = { request, _ in
            asked.append(request)
            return [file]
        }
        session.showHTML("""
            <title>ready</title>
            <input type="file" multiple accept="image/*,.csv"
                   onchange="document.title = 'got ' + this.files[0].name">
            """)
        while session.title != "ready" { try await Task.sleep(for: .milliseconds(20)) }
        _ = try await session.webView.evaluateJavaScript(
            "document.querySelector('input').click(); 0")
        while session.title != "got \(file.lastPathComponent)" {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(asked.count == 1)
        #expect(asked.first?.allowsMultiple == true)
        #expect(asked.first?.allowsDirectories == false)
        #expect(asked.first?.contentTypes == [.image, .commaSeparatedText])
        session.close()
    }

    @Test("alert, confirm and prompt are put to the user, and the page gets the answers",
          .timeLimit(.minutes(1)))
    func pageGetsTheAnswers() async throws {
        let session = BrowserSession()
        var asked: [BrowserQuestion] = []
        session.ask = { question, _, _ in
            asked.append(question)
            switch question {
            case .alert: return ""
            case .confirm(let message): return message == "sure?" ? "" : nil
            case .prompt(_, let defaultText): return defaultText + "!"
            }
        }
        session.showHTML("<title>ready</title>")
        while session.title != "ready" { try await Task.sleep(for: .milliseconds(20)) }
        let answer = try await session.webView.evaluateJavaScript("""
            alert('hello');
            [confirm('sure?'), confirm('really?'), prompt('name', 'ultra')].join(' ')
            """) as? String
        #expect(answer == "true false ultra!")
        #expect(asked == [.alert("hello"), .confirm("sure?"), .confirm("really?"),
                          .prompt("name", defaultText: "ultra")])
        session.close()
    }

    @Test("a page nobody is looking at gets no panel: no file, and Cancel")
    func hiddenPageIsNotHeard() async {
        let session = BrowserSession()
        let view = session.webView
        #expect(await BrowserDialogs.chooseFiles(BrowserFileRequest(), for: view) == nil)
        #expect(await BrowserDialogs.ask(.confirm("sure?"), from: "localhost", for: view) == nil)
        session.close()
    }

    @Test("accept becomes the types the panel offers")
    func acceptedTypes() {
        #expect(BrowserFileRequest.contentTypes(mimeTypes: ["image/*", "application/pdf"],
                                                extensions: [".csv", "png"])
                == [.image, .pdf, .commaSeparatedText, .png])
        #expect(BrowserFileRequest.contentTypes(mimeTypes: ["image/*", "image/*"],
                                                extensions: []) == [.image])
        #expect(BrowserFileRequest.contentTypes(mimeTypes: [], extensions: []).isEmpty)
    }

    @Test("an accept the system cannot place lifts the limit instead of greying everything out")
    func unknownTypeTakesAnything() {
        #expect(BrowserFileRequest.contentTypes(mimeTypes: ["image/*", "nonsense"],
                                                extensions: []).isEmpty)
        #expect(BrowserFileRequest.contentTypes(mimeTypes: ["image/*"],
                                                extensions: ["."]).isEmpty)
    }
}

@Suite("Browser downloads")
@MainActor
struct BrowserDownloadTests {
    /// With a real web view: the click on a `download` link ends as a file in the folder.
    @Test("a download link saves the file, says so, and a second one does not replace the first",
          .timeLimit(.minutes(1)))
    func linkSavesTheFile() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ultra-downloads-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let session = BrowserSession()
        session.downloadsFolder = { folder }
        session.showHTML("""
            <title>ready</title>
            <a download="hello.txt" href="data:text/plain,hi">Export</a>
            """)
        while session.title != "ready" { try await Task.sleep(for: .milliseconds(20)) }

        func download() async throws -> URL {
            session.lastDownload = nil
            _ = try await session.webView.evaluateJavaScript("document.querySelector('a').click(); 0")
            while session.lastDownload == nil { try await Task.sleep(for: .milliseconds(20)) }
            return session.lastDownload!
        }
        let first = try await download()
        #expect(first.lastPathComponent == "hello.txt")
        #expect(try String(contentsOf: first, encoding: .utf8) == "hi")
        #expect(session.downloadNotice == .downloaded("hello.txt"))
        #expect(!session.isDownloading)
        // The page is still the page: a download is not a load that failed.
        #expect(session.error == nil)
        #expect(session.title == "ready")

        let second = try await download()
        #expect(second.lastPathComponent == "hello 2.txt")
        #expect(FileManager.default.fileExists(atPath: first.path))
        session.close()
    }

    @Test("an attachment, and a type the pane cannot show, are files; a page is a page")
    func whatIsADownload() throws {
        let url = try #require(URL(string: "http://localhost:3000/export"))
        func response(_ disposition: String?) -> URLResponse {
            HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                            headerFields: disposition.map { ["Content-Disposition": $0] })!
        }
        #expect(BrowserDownloads.isDownload(canShowMIMEType: true,
                                            response: response("attachment; filename=\"a.csv\"")))
        #expect(BrowserDownloads.isDownload(canShowMIMEType: true, response: response("Attachment")))
        #expect(BrowserDownloads.isDownload(canShowMIMEType: false, response: response(nil)))
        #expect(!BrowserDownloads.isDownload(canShowMIMEType: true, response: response(nil)))
        #expect(!BrowserDownloads.isDownload(canShowMIMEType: true, response: response("inline")))
    }

    @Test("a download goes beside what is there, and its name cannot take it anywhere else")
    func destination() {
        let folder = URL(fileURLWithPath: "/Users/someone/Downloads")
        func place(_ name: String, taken: Set<String> = []) -> String {
            BrowserDownloads.destination(for: name, in: folder,
                                         exists: { taken.contains($0.lastPathComponent) }).path
        }
        #expect(place("report.csv") == "/Users/someone/Downloads/report.csv")
        #expect(place("report.csv", taken: ["report.csv"]) == "/Users/someone/Downloads/report 2.csv")
        #expect(place("report.csv", taken: ["report.csv", "report 2.csv"])
                == "/Users/someone/Downloads/report 3.csv")
        #expect(place("archive.tar.gz", taken: ["archive.tar.gz"])
                == "/Users/someone/Downloads/archive.tar 2.gz")
        #expect(place("LICENSE", taken: ["LICENSE"]) == "/Users/someone/Downloads/LICENSE 2")
        #expect(place("../../.zshrc") == "/Users/someone/Downloads/zshrc")
        #expect(place("/etc/hosts") == "/Users/someone/Downloads/hosts")
        #expect(place("") == "/Users/someone/Downloads/download")
        #expect(place("..") == "/Users/someone/Downloads/download")
    }
}

@Suite("Browser annotations")
@MainActor
struct BrowserAnnotationsTests {
    private func pick(existing: Int? = nil, rect: [Double] = [20, 30, 200, 40]) -> BrowserPick {
        var body: [String: Any] = ["type": "pick", "url": "http://localhost:3000/pricing",
                                   "selector": "main > h1", "tag": "h1", "text": "Simple pricing",
                                   "rect": rect, "viewport": [800.0, 600.0]]
        if let existing { body["id"] = existing }
        return BrowserPick(message: body)!
    }

    @Test("the prompt is one line: the page, then each element, its words and its comment")
    func prompt() {
        let text = BrowserAnnotations.prompt(for: [
            BrowserAnnotation(id: 4, page: "http://localhost:3000/pricing", selector: "main > h1",
                              tag: "h1", text: "Simple pricing", comment: "make this\nsmaller"),
            BrowserAnnotation(id: 9, page: "http://localhost:3000/pricing", selector: "#cta",
                              tag: "button", text: "", comment: "primary colour"),
        ], screenshot: "/tmp/a.png")
        #expect(text == "On http://localhost:3000/pricing, make these changes: "
                + "(1) <h1> “Simple pricing” at `main > h1`: make this smaller "
                + "(2) <button> at `#cta`: primary colour "
                + "Screenshot with the numbered markers: /tmp/a.png")
        #expect(!text.contains("\n"))
        #expect(BrowserAnnotations.prompt(for: []).isEmpty)
    }

    @Test("a second page is named where its comments start, and nothing typed can act on the terminal")
    func promptAcrossPages() {
        let text = BrowserAnnotations.prompt(for: [
            BrowserAnnotation(id: 1, page: "http://a/", selector: "h1", tag: "h1", text: "A", comment: "x\u{1B}[2J\ry"),
            BrowserAnnotation(id: 2, page: "http://b/", selector: "h2", tag: "h2", text: "B", comment: "z"),
        ])
        #expect(text == "On http://a/, make these changes: (1) <h1> “A” at `h1`: x [2J y On http://b/: (2) <h2> “B” at `h2`: z")
    }

    @Test("a message that is not a pick is not one")
    func parsing() {
        #expect(BrowserPick(message: ["type": "unpick"]) == nil)
        #expect(BrowserPick(message: "pick") == nil)
        #expect(BrowserPick(message: ["type": "pick", "selector": "h1", "rect": [1.0], "viewport": [1.0, 1.0]]) == nil)
        let made = pick(existing: 3)
        #expect(made.existing == 3)
        #expect(made.rect == CGRect(x: 20, y: 30, width: 200, height: 40))
        #expect(made.viewport == CGSize(width: 800, height: 600))
    }

    /// With a real web view, and the page that showed it: an email preview is a frame, and
    /// a frame hears its own clicks.
    @Test("an element inside a frame is picked, named after the frame, and placed in the page",
          .timeLimit(.minutes(1)))
    func pickInsideFrame() async throws {
        let session = BrowserSession()
        session.showHTML("""
            <body style="margin:0"><div style="height:100px"></div>
            <iframe src="about:blank" style="margin-left:50px;border:0;width:300px;height:200px"
              srcdoc='<body style="margin:0"><table><tr><td><a id="cta" href="#">Sign in</a></td>
                      <td><p>one</p><p>two</p></td></tr></table></body>'
              onload="document.title = 'ready'"></iframe></body>
            """)
        while session.title != "ready" { try await Task.sleep(for: .milliseconds(20)) }
        session.isAnnotating = true
        session.installAnnotationOverlay()

        func click(_ selector: String) async throws {
            session.pendingPick = nil
            _ = try await session.webView.evaluateJavaScript("""
                document.querySelector('iframe').contentDocument.querySelector('\(selector)')
                  .dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true })); 0
                """)
            while session.pendingPick == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        try await click("#cta")
        var pick = try #require(session.pendingPick)
        #expect(pick.tag == "a")
        #expect(pick.text == "Sign in")
        #expect(pick.selector == #"body > iframe[src="about:blank"] >>> #cta"#)
        // Where it is in the pane, not in the frame: the frame starts 50 across, 100 down.
        #expect(pick.rect.minX >= 50 && pick.rect.minY >= 100)

        try await click("p:nth-of-type(2)")
        pick = try #require(session.pendingPick)
        #expect(pick.text == "two")
        #expect(pick.selector.hasPrefix(#"body > iframe[src="about:blank"] >>> "#))
        #expect(pick.selector.hasSuffix("p:nth-of-type(2)"))

        // Stopping leaves the frame as it was found.
        session.endAnnotating()
        let left = try await session.webView.evaluateJavaScript("""
            var w = document.querySelector('iframe').contentWindow;
            String(!!w.__ultraAnnotateWired) + w.document.querySelectorAll('style').length
            """) as? String
        #expect(left == "false0")
        session.close()
    }

    @Test("a comment is kept in order; an empty one is none; an edit changes or removes it")
    func committing() {
        let session = BrowserSession(url: URL(string: "http://localhost:3000"))
        session.isAnnotating = true
        session.pendingPick = pick()
        session.commitPick(comment: "  smaller  ")
        session.pendingPick = pick()
        session.commitPick(comment: "   ")
        session.pendingPick = pick()
        session.commitPick(comment: "second")
        #expect(session.annotations.map(\.comment) == ["smaller", "second"])
        #expect(session.pendingPick == nil)
        let first = session.annotations[0].id

        session.pendingPick = pick(existing: first)
        #expect(session.pendingComment == "smaller")
        session.commitPick(comment: "larger")
        #expect(session.annotations.map(\.comment) == ["larger", "second"])

        session.pendingPick = pick(existing: first)
        session.commitPick(comment: "")
        #expect(session.annotations.map(\.comment) == ["second"])

        session.discardAnnotations()
        #expect(!session.isAnnotating)
        #expect(session.annotations.isEmpty)
    }

    @Test("what is sent is typed at the shell and put on the clipboard")
    func delivered() {
        let session = BrowserSession(url: URL(string: "http://localhost:3000"))
        var typed: [String] = [], copied: [String] = []
        session.sendToShell = { typed.append($0) }
        session.copyToClipboard = { copied.append($0) }
        session.deliver("On http://a/, make these changes: (1) <h1> at `h1`: x")
        session.deliver("")
        #expect(typed == ["On http://a/, make these changes: (1) <h1> at `h1`: x"])
        #expect(copied == typed)
    }

    @Test("the pointer is off the comment card once the card is gone")
    func pointerLeavesWithTheCard() {
        let session = BrowserSession(url: URL(string: "http://localhost:3000"))
        session.isAnnotating = true
        session.pendingPick = pick()
        session.setAnnotationPointer(overChrome: true)
        session.commitPick(comment: "smaller")
        #expect(!session.annotationPointerOverChrome)
        session.pendingPick = pick()
        session.setAnnotationPointer(overChrome: true)
        session.cancelPick()
        #expect(!session.annotationPointerOverChrome)
    }

    @Test("a page that is not there cannot be annotated, and Done with no comments sends nothing")
    func nothingToSend() {
        let session = BrowserSession(url: URL(string: "http://localhost:3000"))
        var sent: [String] = []
        session.sendToShell = { sent.append($0) }
        #expect(!session.canAnnotate)
        session.startAnnotating()
        #expect(!session.isAnnotating)
        session.isAnnotating = true
        session.finishAnnotating()
        #expect(!session.isAnnotating)
        #expect(sent.isEmpty)
    }

    @Test("the card sits under its element, over it at the foot of the pane, and always inside")
    func placement() {
        let container = CGSize(width: 800, height: 600)
        let web = CGRect(origin: .zero, size: container)
        let card = BrowserCommentPlacement.cardSize
        let under = BrowserCommentPlacement.centre(for: pick(), webFrame: web, container: container)
        #expect(under.y - card.height / 2 == CGFloat(78))
        #expect(under.x - card.width / 2 == 20)
        let over = BrowserCommentPlacement.centre(for: pick(rect: [700, 540, 90, 40]),
                                                  webFrame: web, container: container)
        #expect(over.y + card.height / 2 == CGFloat(532))
        #expect(over.x + card.width / 2 == CGFloat(792))
        // A web view half the viewport's width — zoomed, or beside a docked inspector.
        let scaled = BrowserCommentPlacement.centre(for: pick(),
                                                    webFrame: CGRect(x: 0, y: 100, width: 400, height: 300),
                                                    container: container)
        #expect(scaled.y - card.height / 2 == CGFloat(143))
    }
}
