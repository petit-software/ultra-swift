import AppKit
import Foundation
import UniformTypeIdentifiers
import WebKit

/// What a page asks the user for through the browser rather than through its own markup:
/// a file — `<input type="file">`, a "Select file" button, a drop zone's fallback — and
/// JavaScript's `alert`, `confirm` and `prompt`.
///
/// A `WKWebView` answers none of these itself. Each is a `WKUIDelegate` method, and with
/// it missing WebKit answers for the user: no file, `alert` returns at once, `confirm` is
/// false, `prompt` is null. The page's button looked dead because nothing was listening.

/// The files a page will take: what its `<input type="file">` says.
public struct BrowserFileRequest: Equatable, Sendable {
    /// `multiple`.
    public var allowsMultiple = false
    /// `webkitdirectory`: a folder, uploaded whole.
    public var allowsDirectories = false
    /// `accept`, as types. Empty takes anything.
    public var contentTypes: [UTType] = []

    public init(allowsMultiple: Bool = false, allowsDirectories: Bool = false,
                contentTypes: [UTType] = []) {
        self.allowsMultiple = allowsMultiple
        self.allowsDirectories = allowsDirectories
        self.contentTypes = contentTypes
    }

    @MainActor
    init(_ parameters: WKOpenPanelParameters) {
        allowsMultiple = parameters.allowsMultipleSelection
        allowsDirectories = parameters.allowsDirectories
        // `accept` is not in the public parameters; WebKit keeps it beside them.
        func strings(_ key: String) -> [String] {
            guard parameters.responds(to: NSSelectorFromString(key)) else { return [] }
            return parameters.value(forKey: key) as? [String] ?? []
        }
        contentTypes = Self.contentTypes(mimeTypes: strings("_acceptedMIMETypes"),
                                         extensions: strings("_acceptedFileExtensions"))
    }

    /// An `accept` attribute as the types a panel can be limited to — `image/*`,
    /// `application/pdf`, `.csv`. One entry that names no type the system knows lifts the
    /// limit altogether: a panel that greys out the file the page wanted is worse than one
    /// that offers too much, and the page checks what it is given anyway.
    static func contentTypes(mimeTypes: [String], extensions: [String]) -> [UTType] {
        var types: [UTType] = []
        for mime in mimeTypes {
            let type: UTType? = switch mime.lowercased() {
            case "image/*": .image
            case "video/*": .movie
            case "audio/*": .audio
            case "text/*": .text
            case let exact: UTType(mimeType: exact)
            }
            guard let type else { return [] }
            types.append(type)
        }
        for name in extensions {
            let bare = name.hasPrefix(".") ? String(name.dropFirst()) : name
            guard !bare.isEmpty, let type = UTType(filenameExtension: bare) else { return [] }
            types.append(type)
        }
        var seen: Set<UTType> = []
        return types.filter { seen.insert($0).inserted }
    }
}

/// One of JavaScript's three dialogs.
public enum BrowserQuestion: Equatable, Sendable {
    case alert(String)
    case confirm(String)
    case prompt(String, defaultText: String)
}

@MainActor
enum BrowserDialogs {
    /// The open panel, as a sheet on the pane's window. A page in a tab that is not
    /// showing has no window, and gets no file: a panel for a page the user cannot see
    /// is a panel they cannot judge.
    static func chooseFiles(_ request: BrowserFileRequest, for webView: WKWebView) async -> [URL]? {
        guard let window = webView.window else { return nil }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = request.allowsDirectories
        panel.allowsMultipleSelection = request.allowsMultiple
        panel.allowedContentTypes = request.contentTypes
        panel.resolvesAliases = true
        panel.prompt = "Choose"
        guard await panel.beginSheetModal(for: window) == .OK else { return nil }
        return panel.urls
    }

    /// A JavaScript dialog, as a sheet on the pane's window, headed by the page that
    /// asked. Returns nil for Cancel; OK is the text typed, or the empty string for the
    /// two dialogs that have no field. A page in a tab that is not showing is not heard.
    static func ask(_ question: BrowserQuestion, from place: String,
                    for webView: WKWebView) async -> String? {
        guard let window = webView.window else { return nil }
        let alert = NSAlert()
        alert.messageText = place.isEmpty ? "This page says" : "\(place) says"
        alert.addButton(withTitle: "OK")
        var field: NSTextField?
        switch question {
        case .alert(let message):
            alert.informativeText = message
        case .confirm(let message):
            alert.informativeText = message
            alert.addButton(withTitle: "Cancel")
        case .prompt(let message, let defaultText):
            alert.informativeText = message
            alert.addButton(withTitle: "Cancel")
            let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
            input.stringValue = defaultText
            alert.accessoryView = input
            alert.window.initialFirstResponder = input
            field = input
        }
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else {
            return nil
        }
        return field?.stringValue ?? ""
    }

    /// `localhost:3000` for the frame that asked, the way the address field names it.
    static func place(of origin: WKSecurityOrigin) -> String {
        guard !origin.host.isEmpty else { return "" }
        return origin.port == 0 ? origin.host : "\(origin.host):\(origin.port)"
    }
}
