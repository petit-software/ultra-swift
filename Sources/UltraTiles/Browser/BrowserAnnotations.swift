import AppKit
import Foundation
import WebKit

/// One comment left on one element of a page, for an agent to act on.
///
/// What an agent needs to find the element in the SOURCE, which is not what a browser needs
/// to find it in the page: the selector, and the words on it. The words do most of the work
/// — a heading's text is in a file somewhere; `div:nth-of-type(3)` is not.
public struct BrowserAnnotation: Identifiable, Equatable, Sendable {
    /// The page's handle for the element, so a marker can be found again. Not its number:
    /// that is its place in the list, and changes when one before it is removed.
    public let id: Int
    /// The page it was made on. A pane can be walked to another page mid-way.
    public var page: String
    public var selector: String
    public var tag: String
    /// The element's own words, trimmed. Empty for an image with no description.
    public var text: String
    public var comment: String

    public init(id: Int, page: String, selector: String, tag: String, text: String, comment: String) {
        self.id = id
        self.page = page
        self.selector = selector
        self.tag = tag
        self.text = text
        self.comment = comment
    }
}

/// An element that has been picked and is waiting for its comment.
public struct BrowserPick: Equatable, Sendable {
    /// The annotation this element already carries, when it has one: the pick is an edit.
    public var existing: Int?
    public var page: String
    public var selector: String
    public var tag: String
    public var text: String
    /// Where the element is in the page's viewport, in the page's own units, and how big
    /// that viewport is — the pane scales by the ratio, which holds at any zoom.
    public var rect: CGRect
    public var viewport: CGSize

    init?(message: Any) {
        guard let body = message as? [String: Any], body["type"] as? String == "pick",
              let selector = body["selector"] as? String,
              let rect = (body["rect"] as? [NSNumber])?.map(\.doubleValue), rect.count == 4,
              let viewport = (body["viewport"] as? [NSNumber])?.map(\.doubleValue), viewport.count == 2
        else { return nil }
        existing = (body["id"] as? NSNumber)?.intValue
        page = body["url"] as? String ?? ""
        self.selector = selector
        tag = body["tag"] as? String ?? ""
        text = body["text"] as? String ?? ""
        self.rect = CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
        self.viewport = CGSize(width: viewport[0], height: viewport[1])
    }
}

public enum BrowserAnnotations {
    /// What is typed at the shell's prompt: the page, then each element and its comment.
    ///
    /// ONE line. It is typed, not pasted, and a newline typed at a shell runs what is
    /// before it — so a comment's own line breaks become spaces too. Numbered as the
    /// markers in the screenshot are.
    public static func prompt(for annotations: [BrowserAnnotation], screenshot: String? = nil) -> String {
        guard !annotations.isEmpty else { return "" }
        var parts: [String] = []
        var page: String?
        for (index, annotation) in annotations.enumerated() {
            if annotation.page != page {
                page = annotation.page
                let place = annotation.page.isEmpty ? "this page" : annotation.page
                parts.append(index == 0 ? "On \(place), make these changes:" : "On \(place):")
            }
            var item = "(\(index + 1)) <\(annotation.tag)>"
            let text = flat(annotation.text)
            if !text.isEmpty { item += " “\(text)”" }
            item += " at `\(annotation.selector)`: \(flat(annotation.comment))"
            parts.append(item)
        }
        if let screenshot {
            parts.append("Screenshot with the numbered markers: \(screenshot)")
        }
        return parts.joined(separator: " ")
    }

    /// One line, single-spaced, with nothing a terminal would act on.
    static func flat(_ text: String) -> String {
        text.unicodeScalars
            .map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }
            .joined()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// The name the page posts its picks under.
    static let handlerName = "ultraAnnotate"

    /// What draws in the page: the outline under the pointer, the picked element's, and a
    /// numbered marker on each element with a comment. The comment itself is typed in the
    /// pane, not here — a field in somebody else's page is at the mercy of its stylesheet.
    ///
    /// Evaluated when annotating starts rather than installed for every load: a page that
    /// is never annotated never carries it. In a closed shadow root, so the page's CSS does
    /// not reach it; and it takes every click while it is up, so picking a link does not
    /// follow the link.
    static let script = #"""
    (function () {
      if (window.__ultraAnnotate) return;
      var active = false, frozen = false, paused = false, hovered = null, picked = null;
      var pins = [], offset = 0, host = null, root = null, cursor = null;
      var wired = [], timer = null;
      var hoverBox, pickBox, layer;

      function post(message) {
        try { window.webkit.messageHandlers.ultraAnnotate.postMessage(message); } catch (e) {}
      }
      function esc(s) { return window.CSS && CSS.escape ? CSS.escape(s) : s; }
      // The frame an element's document is shown in; null for the page's own elements.
      function frameOf(el) {
        try {
          var win = el.ownerDocument.defaultView;
          return win && win !== window ? win.frameElement : null;
        } catch (e) { return null; }
      }
      // What a frame holds, when the page may look: null for another origin's.
      function inside(el) {
        if (!/^i?frame$/i.test(el.tagName)) return null;
        try {
          var doc = el.contentDocument;
          return doc ? doc.body || doc.documentElement : null;
        } catch (e) { return null; }
      }
      function step(el) {
        var s = el.tagName.toLowerCase();
        // A frame by what it loads: the address is a route, and a route is a file.
        if (s === 'iframe' && el.getAttribute('src')) {
          return 'iframe[src="' + el.getAttribute('src').replace(/"/g, '\\"') + '"]';
        }
        var classes = (el.getAttribute('class') || '').split(/\s+/).filter(Boolean).slice(0, 2);
        for (var i = 0; i < classes.length; i++) s += '.' + esc(classes[i]);
        var parent = el.parentElement;
        if (parent) {
          var same = Array.prototype.filter.call(parent.children, function (c) {
            return c.tagName === el.tagName;
          });
          if (same.length > 1) s += ':nth-of-type(' + (same.indexOf(el) + 1) + ')';
        }
        return s;
      }
      function unique(doc, sel) {
        try { return doc.querySelectorAll(sel).length === 1; } catch (e) { return false; }
      }
      // Within the element's own document; an element in a frame is named after the
      // frame, `iframe >>> td > a`, because no one selector crosses into a frame.
      function selector(el) {
        var parts = [], doc = el.ownerDocument;
        for (var node = el; node && node.nodeType === 1; node = node.parentElement) {
          if (node.id && unique(doc, '#' + esc(node.id))) { parts.unshift('#' + esc(node.id)); break; }
          if (node === doc.documentElement || node === doc.body) {
            parts.unshift(node.tagName.toLowerCase());
            break;
          }
          parts.unshift(step(node));
          if (parts.length >= 2 && unique(doc, parts.join(' > '))) break;
        }
        var frame = frameOf(el);
        return (frame ? selector(frame) + ' >>> ' : '') + parts.join(' > ');
      }
      // Where an element is in the PAGE's viewport: an element in a frame is measured
      // in the frame's, and the frame is somewhere in the page.
      function rect(el) {
        var r = el.getBoundingClientRect();
        var box = { left: r.left, top: r.top, width: r.width, height: r.height };
        for (var frame = frameOf(el); frame; frame = frameOf(frame)) {
          var outer = frame.getBoundingClientRect();
          box.left += outer.left + frame.clientLeft;
          box.top += outer.top + frame.clientTop;
        }
        return box;
      }
      function words(el) {
        var s = el.innerText || el.getAttribute('aria-label') || el.getAttribute('alt')
          || el.getAttribute('placeholder') || el.value || el.getAttribute('title') || '';
        s = String(s).replace(/\s+/g, ' ').trim();
        return s.length > 80 ? s.slice(0, 79) + '…' : s;
      }

      function build() {
        host = document.createElement('div');
        host.id = 'ultra-annotate';
        host.style.cssText = 'all:initial;position:fixed;left:0;top:0;width:100vw;height:100vh;'
          + 'z-index:2147483647;pointer-events:none;';
        root = host.attachShadow({ mode: 'closed' });
        root.innerHTML = '<style>'
          + '.box{position:fixed;box-sizing:border-box;display:none;border-radius:3px;}'
          + '.hover{border:1.5px solid #0a84ff;background:rgba(10,132,255,.10);}'
          + '.pick{border:2px solid #ff9f0a;background:rgba(255,159,10,.12);}'
          + '.pin{border:1.5px solid #ff9f0a;}'
          + '.badge{position:absolute;left:-9px;top:-9px;min-width:18px;height:18px;padding:0 4px;'
          + 'box-sizing:border-box;border-radius:9px;background:#ff9f0a;color:#000;'
          + 'font:600 11px/18px -apple-system,system-ui,sans-serif;text-align:center;'
          + 'box-shadow:0 1px 3px rgba(0,0,0,.35);}'
          + '</style><div class="box hover"></div><div class="box pick"></div><div class="layer"></div>';
        hoverBox = root.querySelector('.hover');
        pickBox = root.querySelector('.pick');
        layer = root.querySelector('.layer');
        document.documentElement.appendChild(host);
        cursor = document.createElement('style');
        cursor.textContent = '*{cursor:crosshair !important}';
        document.documentElement.appendChild(cursor);
      }
      function place(box, el) {
        // Gone from the page, or in a frame that has since loaded something else.
        if (!el || !el.isConnected || !el.ownerDocument.defaultView) {
          box.style.display = 'none';
          return;
        }
        var r = rect(el);
        box.style.display = 'block';
        box.style.left = r.left + 'px';
        box.style.top = r.top + 'px';
        box.style.width = r.width + 'px';
        box.style.height = r.height + 'px';
      }
      function rebuild() {
        layer.textContent = '';
        pins.forEach(function (pin, index) {
          var box = document.createElement('div');
          box.className = 'box pin';
          var badge = document.createElement('span');
          badge.className = 'badge';
          badge.textContent = String(offset + index + 1);
          box.appendChild(badge);
          layer.appendChild(box);
          pin.box = box;
        });
        layout();
      }
      // Called for every frame, and straight away by anything that changes what is shown:
      // a page in a window that is not being drawn gets no frames, and the screenshot
      // must not wait for one.
      function layout() {
        if (!active) return;
        // The pane's dark fallback inverts the whole page; inverted again, this is itself.
        host.style.filter = document.getElementById('ultra-force-dark')
          ? 'invert(1) hue-rotate(180deg)' : '';
        place(hoverBox, frozen || hovered === picked ? null : hovered);
        place(pickBox, frozen ? null : picked);
        pins.forEach(function (pin) { place(pin.box, pin.el); });
      }
      function tick() {
        if (!active) return;
        layout();
        requestAnimationFrame(tick);
      }

      function ours(el) { return !el || el === host || el === cursor || el.__ultraAnnotate; }
      function pick(el) {
        if (ours(el) || el.nodeType !== 1) return;
        picked = el;
        var found = null;
        pins.forEach(function (pin) { if (pin.el === el) found = pin.id; });
        var r = rect(el);
        post({ type: 'pick', id: found, url: location.href, selector: selector(el),
               tag: el.tagName.toLowerCase(), text: words(el),
               rect: [r.left, r.top, r.width, r.height],
               viewport: [window.innerWidth, window.innerHeight] });
      }
      function swallow(e) { e.preventDefault(); e.stopImmediatePropagation(); }
      function onMove(e) { if (!paused && !ours(e.target)) hovered = e.target; }
      function onClick(e) { swallow(e); pick(e.target); }
      // The keyboard's way to an element: the arrows walk the tree, Return picks.
      function onKey(e) {
        if (e.metaKey || e.ctrlKey || e.altKey) return;
        var from = hovered && hovered.isConnected ? hovered : document.body;
        var to = null;
        // Out of a frame's document to the frame, and down from a frame into it.
        if (e.key === 'ArrowUp') to = from.parentElement || frameOf(from);
        else if (e.key === 'ArrowDown') to = inside(from) || from.firstElementChild;
        else if (e.key === 'ArrowLeft') to = from.previousElementSibling;
        else if (e.key === 'ArrowRight') to = from.nextElementSibling;
        else if (e.key === 'Enter') { swallow(e); pick(from); return; }
        else if (e.key === 'Escape') { swallow(e); picked = null; post({ type: 'unpick' }); return; }
        else return;
        swallow(e);
        if (to && !ours(to)) {
          hovered = to;
          if (to.scrollIntoView) to.scrollIntoView({ block: 'nearest', inline: 'nearest' });
        }
      }
      var taken = ['mousedown', 'mouseup', 'pointerdown', 'pointerup', 'dblclick',
                   'auxclick', 'contextmenu', 'submit'];

      // A frame is a window of its own: nothing that happens in it — the pointer moving,
      // a click — is heard by the page around it. So an email preview, a Storybook canvas,
      // an embedded doc was ONE element, the iframe, and nothing in it could be picked.
      // Each frame the page may look into is listened to as the page is, and so are the
      // frames in it. Another origin's frame cannot be, and stays one element.
      function wire(win) {
        var doc;
        try { doc = win.document; } catch (e) { return; }
        if (!doc || !doc.documentElement) return;
        // A frame that loaded something else is the same window with a new page in it,
        // which has neither the mark nor the listeners.
        if (!win.__ultraAnnotateWired) {
          win.__ultraAnnotateWired = true;
          win.addEventListener('mousemove', onMove, true);
          win.addEventListener('click', onClick, true);
          win.addEventListener('keydown', onKey, true);
          taken.forEach(function (name) { win.addEventListener(name, swallow, true); });
          var style = null;
          if (win !== window) {
            style = doc.createElement('style');
            style.__ultraAnnotate = true;
            style.textContent = '*{cursor:crosshair !important}';
            doc.documentElement.appendChild(style);
            style.disabled = paused;
          }
          wired = wired.filter(function (w) { return w.win !== win; });
          wired.push({ win: win, style: style });
        }
        var frames = doc.querySelectorAll('iframe, frame');
        for (var i = 0; i < frames.length; i++) {
          var child = null;
          try { child = frames[i].contentWindow; } catch (e) {}
          if (child) wire(child);
        }
      }
      function unwire() {
        wired.forEach(function (w) {
          try {
            w.win.removeEventListener('mousemove', onMove, true);
            w.win.removeEventListener('click', onClick, true);
            w.win.removeEventListener('keydown', onKey, true);
            taken.forEach(function (name) { w.win.removeEventListener(name, swallow, true); });
            delete w.win.__ultraAnnotateWired;
            if (w.style) w.style.remove();
          } catch (e) {}
        });
        wired = [];
      }

      window.__ultraAnnotate = {
        start: function (first) {
          offset = first || 0;
          if (active) return;
          active = true; frozen = false; paused = false; hovered = null; picked = null; pins = [];
          build();
          wire(window);
          // Again, for the frames that arrive later. A timer and not the frame callback:
          // a page that is not being drawn gets no frames.
          timer = setInterval(function () { wire(window); }, 400);
          requestAnimationFrame(tick);
        },
        stop: function () {
          if (!active) return;
          active = false;
          clearInterval(timer);
          unwire();
          if (host) host.remove();
          if (cursor) cursor.remove();
          host = root = cursor = hovered = picked = null; pins = [];
        },
        pin: function (id) {
          if (!picked) return;
          pins.push({ id: id, el: picked });
          picked = null;
          rebuild();
        },
        unpick: function () { picked = null; layout(); },
        // The pointer is over the pane's own controls — its footer, the comment card —
        // which float over the page. The page still hears the pointer there, and would
        // go on showing its crosshair and outlining whatever is underneath.
        pause: function (on) {
          paused = !!on;
          if (cursor) cursor.disabled = paused;
          wired.forEach(function (w) { if (w.style) w.style.disabled = paused; });
          if (paused) hovered = null;
          layout();
        },
        remove: function (id) {
          pins = pins.filter(function (pin) { return pin.id !== id; });
          picked = null;
          rebuild();
        },
        // For the screenshot: the markers, and nothing that was only under the pointer.
        freeze: function () {
          frozen = true;
          layout();
        }
      };
    })();
    """#
}

/// The page's picks, handed to the session. An object of its own for the reason the web
/// view's delegate is: the protocol wants an `NSObject`, and the session is not one.
@MainActor
final class BrowserAnnotationReceiver: NSObject, WKScriptMessageHandler {
    weak var session: BrowserSession?

    init(session: BrowserSession) { self.session = session }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame else { return }
        session?.receiveAnnotationMessage(message.body)
    }
}

// MARK: - Annotating

extension BrowserSession {
    /// Whether there is a page to annotate.
    public var canAnnotate: Bool { existingWebView != nil && requestedURL != nil }

    /// Start picking elements. The page takes the keyboard, so the arrows and Return work
    /// without a click first.
    public func startAnnotating() {
        guard canAnnotate, !isAnnotating else { return }
        isAnnotating = true
        annotations = []
        pendingPick = nil
        installAnnotationOverlay()
        focusPage()
    }

    /// The page changed under the mode — a link followed from the address field, a reload.
    /// The comments made so far are kept; their markers went with the page they were on.
    func installAnnotationOverlay() {
        guard isAnnotating, let view = existingWebView else { return }
        pendingPick = nil
        let first = annotations.count
        view.evaluateJavaScript(BrowserAnnotations.script
                                + "\nwindow.__ultraAnnotate.start(\(first));"
                                + "window.__ultraAnnotate.pause(\(annotationPointerOverChrome));") { _, _ in }
    }

    func receiveAnnotationMessage(_ body: Any) {
        guard isAnnotating else { return }
        if let pick = BrowserPick(message: body) {
            pendingPick = pick
        } else if (body as? [String: Any])?["type"] as? String == "unpick" {
            pendingPick = nil
        }
    }

    /// The pointer went over, or left, something of the pane's that floats on the page —
    /// the footer, the comment card. Over them it is the ordinary arrow, and nothing in
    /// the page underneath is outlined. Remembered, so a page annotated from the footer's
    /// own button starts that way.
    public func setAnnotationPointer(overChrome: Bool) {
        guard annotationPointerOverChrome != overChrome else { return }
        annotationPointerOverChrome = overChrome
        if isAnnotating { annotate("pause(\(overChrome))") }
    }

    /// The comment the picked element already carries, for the field to start with.
    public var pendingComment: String {
        guard let id = pendingPick?.existing else { return "" }
        return annotations.first { $0.id == id }?.comment ?? ""
    }

    /// Keep the picked element with this comment. An empty comment is no comment: a new
    /// pick is dropped, and an element that had one loses it and its marker.
    public func commitPick(comment: String) {
        guard let pick = pendingPick else { return }
        pendingPick = nil
        // The card goes without the pointer leaving it, so nothing else says it has.
        setAnnotationPointer(overChrome: false)
        let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = pick.existing, let index = annotations.firstIndex(where: { $0.id == id }) {
            if comment.isEmpty {
                annotations.remove(at: index)
                annotate("remove(\(id))")
            } else {
                annotations[index].comment = comment
                annotate("unpick()")
            }
        } else if comment.isEmpty {
            annotate("unpick()")
        } else {
            nextAnnotationID += 1
            annotations.append(BrowserAnnotation(id: nextAnnotationID, page: pick.page,
                                                 selector: pick.selector, tag: pick.tag,
                                                 text: pick.text, comment: comment))
            annotate("pin(\(nextAnnotationID))")
        }
        focusPage()
    }

    /// Let go of the picked element without changing anything.
    public func cancelPick() {
        guard pendingPick != nil else { return }
        pendingPick = nil
        setAnnotationPointer(overChrome: false)
        annotate("unpick()")
        focusPage()
    }

    /// Stop, and throw the comments away.
    public func discardAnnotations() {
        guard isAnnotating else { return }
        endAnnotating()
    }

    /// Done: the comments, and a screenshot of the page with their markers on it, typed at
    /// the shell's prompt. With no comments it only stops.
    public func finishAnnotating() {
        guard isAnnotating else { return }
        let annotations = annotations
        guard !annotations.isEmpty, let view = existingWebView else {
            endAnnotating()
            return
        }
        pendingPick = nil
        // Ended now, not after the screenshot: a second Done must not send it twice.
        isAnnotating = false
        self.annotations = []
        let folder = screenshotFolder?()
        Task { @MainActor in
            _ = try? await view.evaluateJavaScript("window.__ultraAnnotate && window.__ultraAnnotate.freeze(); 0")
            let file = await Self.snapshot(of: view, in: folder)
            _ = try? await view.evaluateJavaScript("window.__ultraAnnotate && window.__ultraAnnotate.stop(); 0")
            self.deliver(BrowserAnnotations.prompt(for: annotations, screenshot: file?.path))
        }
    }

    /// Typed at the shell's prompt, and on the clipboard as well: the shell is the
    /// project's, and the agent it is meant for may be in another window, or another app.
    func deliver(_ prompt: String) {
        guard !prompt.isEmpty else { return }
        copyToClipboard(prompt)
        sendToShell?(prompt)
    }

    func endAnnotating() {
        isAnnotating = false
        annotations = []
        pendingPick = nil
        annotate("stop()")
    }

    private func annotate(_ call: String) {
        existingWebView?.evaluateJavaScript("window.__ultraAnnotate && window.__ultraAnnotate.\(call); 0") { _, _ in }
    }

    /// The page as it is showing, markers and all, as a PNG beside the simulator's
    /// screenshots. Nil when it cannot be taken or written; the comments are sent anyway.
    private static func snapshot(of view: WKWebView, in folder: URL?) async -> URL? {
        guard view.window != nil, view.bounds.width > 0, view.bounds.height > 0,
              let image = try? await view.takeSnapshot(configuration: nil),
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return nil }
        let folder = (folder ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let file = folder.appendingPathComponent("annotations-\(formatter.string(from: Date())).png")
        return (try? png.write(to: file)) == nil ? nil : file
    }
}
