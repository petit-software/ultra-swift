import AppKit
import Foundation
import WebKit

/// What a page hands over as a file rather than shows: a link with `download`, a response
/// marked as an attachment, a type the web view cannot draw.
///
/// A `WKWebView` downloads nothing by itself. A navigation becomes a download only when the
/// navigation delegate says so, and then only gets anywhere when a download delegate names
/// a place for it. With neither, an Export button did nothing, and a zip was a blank page.
public enum BrowserDownloads {
    /// Whether a response is a file to keep rather than a page to show.
    static func isDownload(canShowMIMEType: Bool, response: URLResponse) -> Bool {
        if !canShowMIMEType { return true }
        let disposition = (response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition") ?? ""
        return disposition.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment")
    }

    /// Where a download goes: the name the page suggested, in `folder`, and beside what is
    /// already there rather than over it — `report 2.csv`, as Finder counts. The name is
    /// the page's, so only its last component is taken: `../../.zshrc` is `.zshrc`'s name
    /// and nobody's path, and a name that would hide the file loses its dot.
    static func destination(for suggested: String, in folder: URL,
                            exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        var name = (suggested.replacingOccurrences(of: ":", with: "-") as NSString).lastPathComponent
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty || name == "/" { name = "download" }
        let first = folder.appendingPathComponent(name)
        guard exists(first) else { return first }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var count = 2
        while true {
            let candidate = folder.appendingPathComponent(
                ext.isEmpty ? "\(stem) \(count)" : "\(stem) \(count).\(ext)")
            if !exists(candidate) { return candidate }
            count += 1
        }
    }

    /// The user's Downloads folder.
    static func defaultFolder() -> URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    }
}

public extension TileNotice {
    static func downloading(_ name: String) -> TileNotice {
        TileNotice(symbol: "arrow.down.circle", message: "Downloading \(name)…",
                   tone: .info, stays: true)
    }

    static func downloaded(_ name: String) -> TileNotice {
        TileNotice(symbol: "arrow.down.circle.fill", message: "Downloaded \(name)",
                   tone: .info, stays: false)
    }
}

// MARK: - Downloading

extension BrowserSession {
    /// Whether a download is on its way: what Cancel Download is enabled by.
    public var isDownloading: Bool { !activeDownloads.isEmpty }

    /// A navigation turned out to be a file. Held until it ends, with the place it is
    /// going once that is known.
    func begin(_ download: WKDownload, delegate: WKDownloadDelegate) {
        download.delegate = delegate
        activeDownloads.append((download, nil))
    }

    func destination(for download: WKDownload, suggestedFilename: String) -> URL? {
        guard let index = activeDownloads.firstIndex(where: { $0.download === download }) else {
            return nil
        }
        let folder = downloadsFolder()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = BrowserDownloads.destination(for: suggestedFilename, in: folder)
        activeDownloads[index].file = file
        downloadNotice = .downloading(file.lastPathComponent)
        return file
    }

    func finished(_ download: WKDownload) {
        guard let file = take(download) else { return }
        lastDownload = file
        downloadNotice = .downloaded(file.lastPathComponent)
        // What makes the Dock's Downloads stack bounce, as it does for Safari.
        DistributedNotificationCenter.default().post(
            name: Notification.Name("com.apple.DownloadFileFinished"), object: file.path)
    }

    func failed(_ download: WKDownload, error: Error) {
        let file = take(download)
        // WebKit leaves what had arrived; half a file with the whole file's name is a trap.
        if let file { try? FileManager.default.removeItem(at: file) }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            if !isDownloading { downloadNotice = nil }
            return
        }
        let name = file?.lastPathComponent ?? "the file"
        downloadNotice = .failed("Could not download \(name): \(error.localizedDescription)")
    }

    /// Stop every download on its way, and remove what had arrived of each.
    public func cancelDownloads() {
        let stopped = activeDownloads
        activeDownloads = []
        downloadNotice = nil
        for (download, file) in stopped {
            download.cancel { _ in
                if let file { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    /// Select the last file downloaded in Finder.
    public func revealLastDownload() {
        guard let lastDownload else { return }
        NSWorkspace.shared.activateFileViewerSelecting([lastDownload])
    }

    private func take(_ download: WKDownload) -> URL? {
        guard let index = activeDownloads.firstIndex(where: { $0.download === download }) else {
            return nil
        }
        return activeDownloads.remove(at: index).file
    }
}
