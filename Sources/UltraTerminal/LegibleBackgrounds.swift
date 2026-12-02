import AppKit
import SwiftTerm
import SwiftUI
import UltraDesign

/// Keeps a pane's own text readable on the surfaces a program draws under it.
///
/// A program that paints a surface — an agent's composer, the block round a message that
/// was sent — picks a background and then writes on it in the terminal's DEFAULT
/// foreground, trusting the two to belong together. Twice over they do not:
///
/// - The background was chosen for a pane that has since changed. Codex reads the pane's
///   colours once, at launch, and never again; turn the pane light and its composer is
///   still the dark grey it mixed for the dark one, under text that is now dark too.
/// - The background is a palette colour that means something else here. Claude Code's
///   ANSI themes fill a sent message with `brightBlack`, which on a dark theme is a grey
///   a little above the background and on a light one is the dark grey of a comment.
///
/// Neither program can be told (`ColorSchemeReports` reaches only the ones that listen),
/// so the pane puts it right: a NEUTRAL background that the default foreground cannot be
/// read against is washed most of the way to the pane's own background, which leaves the
/// surface there, as a tint, and the text on it legible.
///
/// Neutral only, and that is the whole of the restraint. A red, a blue, a selection bar
/// are colours a program chose to mean something and they are left exactly as sent, however
/// they read; a grey surface means "a surface", and a tint of the pane says that as well.
public struct LegibleBackgrounds: Sendable, Equatable {

    public struct RGB: Hashable, Sendable {
        public var r, g, b: Double
        public init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
        public init(r8: UInt8, g8: UInt8, b8: UInt8) {
            self.init(r: Double(r8) / 255, g: Double(g8) / 255, b: Double(b8) / 255)
        }

        /// WCAG relative luminance.
        public var luminance: Double {
            func linear(_ c: Double) -> Double {
                c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }

        /// WCAG contrast ratio, 1…21.
        public func contrast(with other: RGB) -> Double {
            let (a, b) = (luminance, other.luminance)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }

        /// How far from grey: the spread between the largest and smallest channel.
        public var chroma: Double { max(r, g, b) - min(r, g, b) }

        public func mixed(with other: RGB, by amount: Double) -> RGB {
            RGB(r: r + (other.r - r) * amount, g: g + (other.g - g) * amount,
                b: b + (other.b - b) * amount)
        }

        var bytes: (UInt8, UInt8, UInt8) {
            func byte(_ c: Double) -> UInt8 { UInt8((min(max(c, 0), 1) * 255).rounded()) }
            return (byte(r), byte(g), byte(b))
        }
    }

    /// Below this the default foreground counts as unreadable on a background. WCAG asks
    /// 3:1 of large text and of the edge of a control; a surface that clears it is left to
    /// the program that drew it.
    public static let readable = 3.0
    /// A background this close to grey is a surface rather than a colour. Ultra's own
    /// `brightBlack` — a slate, not a true grey — is at 0.06 and 0.10.
    public static let neutral = 0.16
    /// How far a washed background goes towards the pane's own. Most of the way: what is
    /// left is the tint a composer has on a pane it was drawn for.
    public static let wash = 0.9

    public let foreground: RGB
    public let background: RGB
    private let ansi: [RGB]

    public init(theme: TerminalTheme) {
        func rgb(_ color: SwiftUI.Color) -> RGB {
            let c = TerminalPalette.sRGBComponents(color)
            return RGB(r: c.r, g: c.g, b: c.b)
        }
        foreground = rgb(theme.foreground)
        background = rgb(theme.background)
        ansi = theme.ansi.map(rgb)
    }

    /// The colour a 256-colour index is drawn in: the theme's sixteen, then xterm's cube
    /// and its grey ramp, which no theme changes.
    public func color(ansi code: UInt8) -> RGB {
        let index = Int(code)
        if index < 16 { return index < ansi.count ? ansi[index] : background }
        if index < 232 {
            let levels: [UInt8] = [0, 95, 135, 175, 215, 255]
            let cube = index - 16
            return RGB(r8: levels[cube / 36], g8: levels[(cube / 6) % 6], b8: levels[cube % 6])
        }
        let grey = UInt8(8 + 10 * (index - 232))
        return RGB(r8: grey, g8: grey, b8: grey)
    }

    /// The background to draw instead of `surface`, or nil when it is fine as it is.
    ///
    /// `text` is the cell's own foreground when the program set one, nil for the default.
    /// A cell with a colour of its own is washed along with the surface it sits on only
    /// when that does not cost it: the dim `›` at the head of a composer goes with the
    /// composer, and a light label on a dark chip — a pair the program chose together —
    /// stays the chip it was.
    public func washed(_ surface: RGB, under text: RGB? = nil) -> RGB? {
        guard surface.chroma <= Self.neutral,
              foreground.contrast(with: surface) < Self.readable else { return nil }
        let result = surface.mixed(with: background, by: Self.wash)
        if let text, text.contrast(with: result) < text.contrast(with: surface) { return nil }
        return result
    }

    // MARK: Text in a colour of an earlier pane

    /// A surface this close to a pane's background was mixed from it: Codex's composer is
    /// at 1.1 on a light pane and 1.4 on a dark one.
    public static let tint = 1.6
    /// Below this, text of a colour of its own is taken for one left behind by a theme.
    /// Lower than `readable`, and on purpose: a program writes faint text of its own — a
    /// hint, a placeholder, Claude Code's subtle grey at 2.2 on a light pane — and that
    /// is to stay faint. What a theme leaves behind is far below it: Codex's body text
    /// for the light pane is at 1.6 on the dark one.
    public static let lost = 2.0
    /// What text lifted out of an unreadable colour is brought up to, at most.
    public static let comfortable = 4.5

    /// Whether `surface` is a tint of this pane's background — a composer drawn for it.
    public func isTint(_ surface: RGB) -> Bool {
        surface.chroma <= Self.neutral && surface.contrast(with: background) < Self.tint
    }

    /// The colour to draw `text` in instead, or nil when it is fine as it is.
    ///
    /// Codex does not write in the default foreground. It reads the pane's two colours
    /// once, at launch, and mixes its own from them — body text a little off the
    /// foreground, hints halfway to the background — and sends those as true colour,
    /// which no change of theme reaches. Turn a light pane dark and its transcript is
    /// dark grey on dark.
    ///
    /// So text that cannot be read where it is drawn, and COULD be read on a pane this
    /// one has been (`earlier`), is taken to have been mixed for that pane and is mixed
    /// again for this one: a grey at the same place between this pane's foreground and
    /// background, a colour lifted towards the foreground until it reads. A pane that has
    /// never changed has no `earlier`, and nothing a program draws in it is touched.
    ///
    /// `surface` is what the text sits on when that is not the pane itself.
    public func translated(_ text: RGB, on surface: RGB? = nil,
                           from earlier: [LegibleBackgrounds]) -> RGB? {
        let under = surface ?? background
        let now = text.contrast(with: under)
        guard now < Self.lost,
              let origin = earlier.max(by: {
                  text.contrast(with: $0.background) < text.contrast(with: $1.background)
              }) else { return nil }
        let before = text.contrast(with: origin.background)
        guard before > now else { return nil }

        let result: RGB
        if text.chroma <= Self.neutral {
            result = foreground.mixed(with: background, by: origin.position(of: text))
        } else {
            let wanted = min(before, Self.comfortable)
            result = stride(from: 0.1, through: 1.0, by: 0.1).lazy
                .map { text.mixed(with: foreground, by: $0) }
                .first { $0.contrast(with: under) >= wanted } ?? foreground
        }
        return result.contrast(with: under) > now ? result : nil
    }

    /// Where a grey lies between this pane's foreground (0) and its background (1).
    private func position(of color: RGB) -> Double {
        func level(_ c: RGB) -> Double { (c.r + c.g + c.b) / 3 }
        let (from, to) = (level(foreground), level(background))
        guard abs(to - from) > 0.01 else { return 0 }
        return min(max((level(color) - from) / (to - from), 0), 1)
    }
}

// MARK: - Applying it to a terminal's cells

/// Rewrites the cells of a SwiftTerm buffer whose background `LegibleBackgrounds` washes,
/// and whose text it translates.
///
/// In the buffer, because that is the only place SwiftTerm lets it be done: the colour a
/// cell is drawn in is resolved inside the renderer, CoreGraphics' and Metal's both, with
/// no hook on the way. So the cell itself is changed, once, as it arrives.
@MainActor
final class BackgroundWasher {
    private var rule: LegibleBackgrounds
    /// The themes this pane has had before, newest last: the ones a program still
    /// running in it may be drawing for. See `LegibleBackgrounds.translated`.
    private var earlier: [LegibleBackgrounds] = []
    /// What each attribute seen so far turns into; nil for one that is left alone. A
    /// screen is a few dozen attributes repeated thousands of times, so the rule runs
    /// once for each and the sweep is a dictionary lookup per run of cells.
    private var decisions: [Attribute: Attribute?] = [:]
    /// The first row, counted from the start of the scrollback, not yet swept.
    private var sweptThrough = 0
    private let mint = AttributeMint()

    init(theme: TerminalTheme) { rule = LegibleBackgrounds(theme: theme) }

    /// A new theme re-reads everything: what was unreadable is now fine, and the reverse.
    ///
    /// Only a theme that really is new. This is reached on every preference write, and
    /// walking the whole scrollback for a font size is a hitch for nothing.
    func themeChanged(_ theme: TerminalTheme, in terminal: Terminal) {
        let new = LegibleBackgrounds(theme: theme)
        guard new != rule else { return }
        earlier.removeAll { $0 == new || $0 == rule }
        earlier.append(rule)
        if earlier.count > 4 { earlier.removeFirst() }
        rule = new
        decisions.removeAll(keepingCapacity: true)
        sweptThrough = 0
        sweep(terminal)
    }

    /// Wash what has arrived since the last sweep: the rows that scrolled away in the
    /// meantime, and the screen. Returns whether any cell changed.
    @discardableResult
    func sweep(_ terminal: Terminal) -> Bool {
        let top = terminal.buffer.totalLinesTrimmed
        var row = max(sweptThrough, top)
        // The alternate screen has no scrollback and counts its rows from nothing, so a
        // mark left by the normal one can be past its end. Start it over.
        if terminal.getScrollInvariantLine(row: row) == nil { row = top }
        var changed = false
        while let line = terminal.getScrollInvariantLine(row: row) {
            if wash(line) { changed = true }
            row += 1
        }
        // The screen is swept again next time — a program redraws it in place.
        sweptThrough = max(top, row - terminal.rows)
        if changed { terminal.updateFullScreen() }
        return changed
    }

    private func wash(_ line: BufferLine) -> Bool {
        var changed = false
        var last: Attribute?
        var lastDecision: Attribute?
        for column in 0..<line.count {
            var cell = line[column]
            let attribute = cell.attribute
            // The overwhelmingly common cell, decided without a lookup: nothing under it,
            // and either no colour of its own or no earlier pane it could have been for.
            if attribute.bg == .defaultColor || attribute.bg == .defaultInvertedColor,
               earlier.isEmpty || attribute.fg == .defaultColor
                || attribute.fg == .defaultInvertedColor { continue }
            if attribute != last {
                last = attribute
                lastDecision = decision(for: attribute)
            }
            guard let replacement = lastDecision else { continue }
            cell.attribute = replacement
            line[column] = cell
            changed = true
        }
        return changed
    }

    private func decision(for attribute: Attribute) -> Attribute? {
        if let known = decisions[attribute] { return known }
        let made = decide(attribute)
        decisions[attribute] = .some(made)
        return made
    }

    private func decide(_ attribute: Attribute) -> Attribute? {
        // Reverse video draws the foreground as the background: a different surface, and
        // one made of the pane's own two colours, which always read.
        guard !attribute.style.contains(.inverse) else { return nil }
        let isOnPane = attribute.bg == .defaultColor
        let surface = color(attribute.bg)
        guard isOnPane || surface != nil else { return nil }
        let text = attribute.fg == .defaultColor ? nil : color(attribute.fg)
        if attribute.fg != .defaultColor, text == nil { return nil }

        var background: LegibleBackgrounds.RGB?
        var foreground: LegibleBackgrounds.RGB?
        if let surface {
            if let washed = rule.washed(surface, under: text) {
                background = washed
            } else if let text, isStale(attribute.fg), let washed = rule.washed(surface),
                      earlier.contains(where: { $0.isTint(surface) }),
                      let translated = rule.translated(text, on: washed, from: earlier) {
                // A composer and the text in it, both mixed for an earlier pane: the
                // pair comes over together, where a chip the program chose stays a chip.
                background = washed
                foreground = translated
            }
        }
        if foreground == nil, let text, isStale(attribute.fg), isOnPane || background != nil {
            foreground = rule.translated(text, on: background, from: earlier)
        }
        guard background != nil || foreground != nil else { return nil }
        return mint.attribute(like: attribute, foreground: foreground, background: background)
    }

    /// Whether a foreground can have been left behind by a theme. Not the sixteen: those
    /// are the theme's own and changed with it.
    private func isStale(_ color: Attribute.Color) -> Bool {
        switch color {
        case .trueColor: return true
        case .ansi256(let code): return code >= 16
        case .defaultColor, .defaultInvertedColor: return false
        }
    }

    private func color(_ color: Attribute.Color) -> LegibleBackgrounds.RGB? {
        switch color {
        case .ansi256(let code): return rule.color(ansi: code)
        case .trueColor(let r, let g, let b): return .init(r8: r, g8: g, b8: b)
        case .defaultColor, .defaultInvertedColor: return nil
        }
    }
}

/// Makes an `Attribute` with colours of our choosing.
///
/// SwiftTerm's `Attribute` can be read from outside the package and not built: its
/// initialiser is internal and its fields are set-private. What CAN make one is a
/// terminal, from SGR. So a second, headless terminal that nothing is ever shown from is
/// asked for the attribute by being sent the sequence that describes it, and the cell it
/// writes is read back. Checked against the original afterwards: an attribute this cannot
/// reproduce exactly is one that is left alone, not one that loses its underline.
@MainActor
private final class AttributeMint {
    private final class Silent: TerminalDelegate {
        func send(source: Terminal, data: ArraySlice<UInt8>) {}
    }
    private let delegate = Silent()
    private lazy var terminal = Terminal(delegate: delegate,
                                         options: TerminalOptions(cols: 4, rows: 2))

    func attribute(like original: Attribute, foreground: LegibleBackgrounds.RGB?,
                   background: LegibleBackgrounds.RGB?) -> Attribute? {
        func code(_ color: Attribute.Color, _ rgb: LegibleBackgrounds.RGB?,
                  base: Int) -> (String?, Attribute.Color)? {
            if let rgb {
                let (r, g, b) = rgb.bytes
                return ("\(base);2;\(r);\(g);\(b)", .trueColor(red: r, green: g, blue: b))
            }
            switch color {
            case .ansi256(let code): return ("\(base);5;\(code)", color)
            case .trueColor(let r, let g, let b): return ("\(base);2;\(r);\(g);\(b)", color)
            case .defaultColor: return (nil, color)
            case .defaultInvertedColor: return nil
            }
        }
        guard let (fgCode, fg) = code(original.fg, foreground, base: 38),
              let (bgCode, bg) = code(original.bg, background, base: 48) else { return nil }
        var codes = ["0"]
        let styles: [(CharacterStyle, String)] = [
            (.bold, "1"), (.dim, "2"), (.italic, "3"), (.blink, "5"),
            (.invisible, "8"), (.crossedOut, "9"),
        ]
        for (style, code) in styles where original.style.contains(style) { codes.append(code) }
        switch original.underlineStyle {
        case .none: break
        case .single: codes.append("4")
        case .double: codes.append("4:2")
        case .curly: codes.append("4:3")
        case .dotted: codes.append("4:4")
        case .dashed: codes.append("4:5")
        }
        if let fgCode { codes.append(fgCode) }
        switch original.underlineColor {
        case .ansi256(let code)?: codes.append("58;5;\(code)")
        case .trueColor(let r, let g, let b)?: codes.append("58;2;\(r);\(g);\(b)")
        default: break
        }
        if let bgCode { codes.append(bgCode) }
        terminal.feed(text: "\u{1b}[H\u{1b}[\(codes.joined(separator: ";"))mx")
        guard let made = terminal.getLine(row: 0)?[0].attribute,
              made.bg == bg, made.fg == fg, made.style == original.style,
              made.underlineStyle == original.underlineStyle,
              made.underlineColor == original.underlineColor else { return nil }
        return made
    }
}
