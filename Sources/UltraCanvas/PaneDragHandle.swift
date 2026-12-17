import AppKit
import UltraDesign
import UltraLayout

/// The band of a pane's header you can pick the pane up by.
///
/// AppKit, not SwiftUI. `.onDrag` on the header simply never fires: the header is an
/// `NSHostingView` floating over the pane's content, and this is the third control in that
/// view to render perfectly and do nothing — the kind menu and the focus tap were the other
/// two. Beginning the session ourselves removes the guesswork.
///
/// Sized to the EMPTY band only. Close, icon and name on the left are one control cluster and
/// the pair on the right is split; a drag starting on any of those is not a drag anyone
/// meant, so this sits between them and lets both ends keep their clicks.
@MainActor
final class PaneDragHandleView: NSView {
    private let paneID: PaneID
    /// What is carried under the pointer: a plain card of the pane's colour, or the one
    /// that says letting go here opens a window.
    private let snapshot: (_ leaving: Bool) -> NSImage?
    private var mouseDownAt: NSPoint?
    /// The press itself, which is what a window is moved by.
    private var press: NSEvent?
    /// Whether the band moves the window it is in — a pane alone in one of its own, whose
    /// header is the window's title bar. ⌥ picks the pane up there instead, to drop it
    /// back in the main window: two gestures on one band, and moving a window over the
    /// main one must not dock it by accident.
    var movesWindow: () -> Bool = { false }
    /// On a floating canvas: what moves it, by a translation from where the drag began
    /// and whether the drag has ended. Nil anywhere else, where the pane is picked up.
    var floatDrag: () -> ((CGSize, Bool) -> Void)? = { nil }
    /// What opens the pane in a window of its own at a point on screen; nil when it cannot
    /// leave the window it is in.
    var tearOff: () -> ((CGPoint) -> Void)? = { nil }
    /// A drag that may leave its window: the window it began in, and what letting go
    /// outside it does. Taken when it begins, because the drop can move this view.
    private var leaving: (window: NSWindow, open: (CGPoint) -> Void, isOutside: Bool)?
    /// A floating canvas on its way: where the button went down, and what moves it.
    private var moving: (start: NSPoint, move: (CGSize, Bool) -> Void)?

    init(paneID: PaneID, snapshot: @escaping (_ leaving: Bool) -> NSImage?) {
        self.paneID = paneID
        self.snapshot = snapshot
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Under a transparent titlebar AppKit would move the window by this view unasked.
    override var mouseDownCanMoveWindow: Bool { false }

    /// Clicks pass through, drags do not.
    ///
    /// The header underneath still needs its taps — clicking the empty band focuses the
    /// pane, and swallowing that to enable a gesture nobody has started yet would break the
    /// common action to serve the rare one.
    override func mouseDown(with event: NSEvent) {
        mouseDownAt = event.locationInWindow
        press = event
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownAt = nil
        if let moving {
            // The float is put down where the pointer left it.
            self.moving = nil
            moving.move(translation(to: event, from: moving.start), true)
            return
        }
        if event.clickCount == 2, movesWindow() {
            window?.performTitleBarDoubleClick()
            return
        }
        // Not a drag: hand the click on as a focus request.
        (superview as? PaneContainerView)?.focusFromHandle()
    }

    override func mouseDragged(with event: NSEvent) {
        if let moving {
            moving.move(translation(to: event, from: moving.start), false)
            return
        }
        guard let start = mouseDownAt else { return }
        let dx = event.locationInWindow.x - start.x
        let dy = event.locationInWindow.y - start.y
        // The system slop threshold. Below it this is a click that wobbled, and starting a
        // drag would make the header impossible to click precisely.
        guard (dx * dx + dy * dy).squareRoot() > 4 else { return }
        mouseDownAt = nil
        if movesWindow(), !event.modifierFlags.contains(.option) {
            window?.performDrag(with: press ?? event)
        } else if let move = floatDrag() {
            // A floating canvas goes with the pointer until the button comes up: the
            // view that took the press hears every move and the release, wherever the
            // canvas it rides has got to.
            moving = (start, move)
            move(translation(to: event, from: start), false)
        } else {
            beginDrag(with: event)
        }
    }

    /// How far the pointer is from where the button went down, in the canvas's terms.
    /// Measured in the WINDOW: this view rides the canvas it is moving, so a point in its
    /// own coordinates would chase itself. The window's y runs up, the canvas's down.
    private func translation(to event: NSEvent, from start: NSPoint) -> CGSize {
        CGSize(width: event.locationInWindow.x - start.x, height: start.y - event.locationInWindow.y)
    }

    private func beginDrag(with event: NSEvent) {
        let item = NSPasteboardItem()
        item.setString(paneID.uuidString, forType: PaneDragType.pasteboard)
        let dragItem = NSDraggingItem(pasteboardWriter: item)

        let image = snapshot(false)
        let size = image?.size ?? CGSize(width: 220, height: 140)
        let origin = convert(event.locationInWindow, from: nil)
        dragItem.setDraggingFrame(CGRect(x: origin.x - size.width / 2,
                                         y: origin.y - size.height / 2,
                                         width: size.width, height: size.height),
                                  contents: image)
        if let window, let open = tearOff() { leaving = (window, open, false) }
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }
}

extension PaneDragHandleView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Within the app only: a pane has no meaning anywhere else, and offering it to other
        // applications would advertise a drop that cannot work.
        context == .withinApplication ? .move : []
    }

    /// ⌥ is how a pane is picked up in a window of its own, and to a drop it would ask for
    /// a copy, which no canvas makes.
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        guard let leaving else { return }
        let outside = !leaving.window.frame.contains(screenPoint)
        guard outside != leaving.isOutside else { return }
        self.leaving?.isOutside = outside
        // Let go out there, the pane opens where it is: nothing slides back, and the
        // session would not end until it had.
        session.animatesToStartingPositionsOnCancelOrFail = !outside
        let card = snapshot(outside)
        session.enumerateDraggingItems(options: [], for: nil, classes: [NSPasteboardItem.self],
                                       searchOptions: [:]) { item, _, _ in
            item.setDraggingFrame(item.draggingFrame, contents: card)
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                         operation: NSDragOperation) {
        guard let leaving else { return }
        self.leaving = nil
        guard Self.leaves(window: leaving.window.frame, at: screenPoint, operation: operation,
                          isCancelled: Self.isCancelled) else { return }
        // Once the session is over: this view is about to change windows.
        DispatchQueue.main.async { leaving.open(screenPoint) }
    }

    /// Whether a drag that ended here takes the pane out of its window: past the window's
    /// own edges — its sidebar and its bar are not outside — and taken by nobody.
    static func leaves(window: CGRect, at point: CGPoint, operation: NSDragOperation,
                       isCancelled: Bool) -> Bool {
        operation.isEmpty && !isCancelled && !window.contains(point)
    }

    /// ⎋ ends a drag with the same empty operation a drop on nothing does. What tells them
    /// apart is the hand: the button is still down, or the key is.
    private static var isCancelled: Bool {
        NSEvent.pressedMouseButtons & 1 != 0
            || CGEventSource.keyState(.combinedSessionState, key: 53)
    }
}
