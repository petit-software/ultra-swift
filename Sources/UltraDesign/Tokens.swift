import AppKit
import SwiftUI

/// Design tokens. No literal colour or spacing value may appear outside this file.
///
/// Every colour resolves through a semantic system colour, so light, dark, Increase
/// Contrast, and accent-colour changes are automatic. See docs/02-DESIGN-LANGUAGE.md.
public enum Token {

    // MARK: Spacing — mirrors LayoutMetrics, which is the source of truth for the canvas.

    public enum Space {
        /// Mirrors `LayoutMetrics.padding`. The canvas's real outer inset is this plus
        /// `edgeInset`, which is 12pt — the note below is about the GUTTER between panes,
        /// where the material has to read, not about the window's outer edges, where there
        /// is nothing between the pane and the window to make visible.
        ///
        /// Wide enough that the frosted material between panes is actually visible.
        /// At 6pt the glass was there and invisible, which is the worst of both.
        public static let canvasPadding: CGFloat = 8
        /// Now a setting — see `Appearance.paneGutter`. The default is 8.
        public static var gutter: CGFloat { Appearance.canvasGutter }
        public static let dividerLine: CGFloat = 1
        /// A line that only has to be there: one device pixel on a Retina display. For
        /// where content meets a tile's own chrome and a full point would be a border.
        public static let hairline: CGFloat = 0.5
        public static let dividerHit: CGFloat = 16
        public static let tileHeaderHeight: CGFloat = 36
        public static var focusRingWidth: CGFloat { Appearance.focusRingWidth }
        /// How far in from the pane's edge the ring sits. ZERO — flush.
        ///
        /// It was 1.5 while the ring appeared at full strength no matter what alpha it
        /// carried, on the theory that it was compositing over a near-white glass rim. The
        /// inset did fix it, but it left a visible sliver of pane outside the ring, and the
        /// rim measures (55,54,50) now — dark enough that flush costs nothing. Measured both
        /// ways: 53–54% of the way from the pane to a full accent either side of the change.
        public static let focusRingInset: CGFloat = 0
        /// How far the traffic lights sit from the window's leading edge. AppKit's default
        /// puts them tight into the corner; with a 24pt-tall bar and a rounded window they
        /// want more room to breathe.
        public static let trafficLightInset: CGFloat = 30
        /// Centre-to-centre spacing of the three buttons. The system value.
        public static let trafficLightSpacing: CGFloat = 20
        public static let tileBodyInset: CGFloat = 10
        public static let rowSpacing: CGFloat = 4
        /// How far a toast sits in from the pane's sides and up from the footer. Tight on
        /// purpose: a toast floating in the middle of the content is a dialog; one tucked
        /// into the corner is an aside.
        public static let toastInset: CGFloat = 4
        /// A toast's corners. Rounded, not a capsule: at a toast's height a full capsule
        /// reads as a pill button, and a one-line notice is not a control. The same 12pt
        /// whatever the toast's height, so one with a second row of actions keeps the
        /// shape of one without.
        public static let toastCornerRadius: CGFloat = 12
    }

    // MARK: Colour

    public enum Colour {
        /// Pane body. Opaque — terminal text never sits on a modulating backdrop.
        public static let paneBackground = Color(nsColor: .textBackgroundColor)
        public static let tileBackground = Color(nsColor: .controlBackgroundColor)
        public static let separator = Color(nsColor: .separatorColor)
        public static let label = Color(nsColor: .labelColor)
        public static let secondaryLabel = Color(nsColor: .secondaryLabelColor)
        public static let tertiaryLabel = Color(nsColor: .tertiaryLabelColor)
        /// The single tint. Every variation below is derived from it, so one setting moves
        /// all of them — see `Preferences.AccentColour`.
        public static var accent: Color { Preferences.accentColour.color }

        /// A soft fill behind something tinted: a selected row, a notice bar, a highlight,
        /// the bubble behind what the user said in a chat. One value rather than the
        /// 0.10 / 0.12 / 0.18 / 0.20 that had accumulated across the tiles, all of them
        /// meaning "a bit of the accent behind this".
        public static var accentWash: Color { wash(0.14) }

        /// The same idea, but for something the pointer is actively over — a drop target.
        public static var accentWashStrong: Color { wash(0.24) }

        /// The accent at `alpha` — except when the accent is white, which is the DEFAULT.
        ///
        /// White at 14% is a wash in dark appearance and nothing at all in light: the chat's
        /// user bubble, the context tile's highlight and the notice bar all vanished the
        /// moment a pane was shown light, because a translucent white veil on a white pane
        /// is the pane. So the white accent's wash inverts with the appearance, as
        /// `selectionWash` does and for the same reason — see `whiteWashColour`.
        ///
        /// A coloured accent is left alone. Blue at 14% reads on both appearances, and
        /// darkening it would change the hue the user picked. `accent` stays a SwiftUI
        /// colour on that path so System Accent keeps following the system.
        static func wash(_ alpha: Double, accent: Preferences.AccentColour = Preferences.accentColour) -> Color {
            accent == .white ? Color(nsColor: whiteWashColour(alpha)) : accent.color.opacity(alpha)
        }

        /// The white accent's wash: white at `alpha` on a dark pane, black on a light one.
        ///
        /// DYNAMIC, resolved inside the pane's own appearance, so a chat pinned light inside
        /// a dark window takes the light wash. It takes a little less of itself in light —
        /// dark-on-light needs less to read as the same wash — by the ratio `selectionWash`
        /// settled on, 0.10 over 0.16.
        static func whiteWashColour(_ alpha: Double) -> NSColor {
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor.white.withAlphaComponent(alpha)
                    : NSColor.black.withAlphaComponent(alpha * (0.10 / 0.16))
            }
        }

        /// The accent as INK: a glyph or a word drawn straight on the pane in the accent,
        /// with nothing behind it — the chat's send arrow.
        ///
        /// The same trouble as `wash`, at full strength: the default accent is white, and a
        /// white arrow on a pane shown light is not there. So the white accent's ink turns
        /// over with the appearance — white on dark, black on light — which is what "the
        /// app's one colour" means when that colour is no colour. A coloured accent is its
        /// own ink on both.
        public static var accentInk: Color { ink() }

        /// The same ink for an AppKit view that wants an `NSColor` — the editor's caret.
        /// Dynamic on the white accent, so a caret in an editor pinned light is black on
        /// white rather than white on white, which is no caret.
        public static var accentInkColour: NSColor {
            Preferences.accentColour == .white ? whiteInkColour() : NSColor(Preferences.accentColour.color)
        }

        static func ink(accent: Preferences.AccentColour = Preferences.accentColour) -> Color {
            accent == .white ? Color(nsColor: whiteInkColour()) : accent.color
        }

        /// The accent as a project's MARK: the colour a session's icon wears in the sidebar
        /// and the belt until someone picks one, and the colour its aurora takes.
        ///
        /// Not `accentInk`. Black is right for a send arrow and too loud for a column of
        /// project icons, every one of them uncustomised: on paper the default mark is grey,
        /// and on dark it stays the white it has always been. A coloured accent is its own
        /// mark on both.
        public static var accentMark: Color { mark() }

        static func mark(accent: Preferences.AccentColour = Preferences.accentColour) -> Color {
            accent == .white ? Color(nsColor: whiteMarkColour()) : accent.color
        }

        /// DYNAMIC, so a sidebar shown light inside a dark window takes the grey. Opaque
        /// system grey rather than `secondaryLabelColor`, because the aurora is drawn in
        /// this colour too and a translucent one would thin it.
        static func whiteMarkColour() -> NSColor {
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .systemGray
            }
        }

        /// DYNAMIC, like `whiteWashColour`, so a chat pinned light inside a dark window
        /// takes the dark ink.
        static func whiteInkColour() -> NSColor {
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .black
            }
        }

        /// The window's own surface: a tint laid over the backdrop material so the glass
        /// reads as smoked rather than as clear frost.
        ///
        /// DYNAMIC, and that is the whole point. It was `NSColor.black` at 30% flat, which
        /// is right in dark appearance and simply wrong in light: the light theme's own
        /// surface sat under a third of a black veil, so Light mode was a dimmer dark mode
        /// rather than a light one. Light appearance lifts instead of darkens.
        ///
        /// The alpha is carried IN the colour rather than applied by the call site, so the
        /// two appearances can want different amounts of it — and they do; white needs more
        /// to read as a surface than black needs to read as smoke.
        public static var windowTint: NSColor {
            // Both amounts are read INSIDE the resolver, so a change to either reaches a
            // colour that has already been handed out.
            // Plain, all of it: the material under the tint is covered, not smoked.
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor.black.withAlphaComponent(Appearance.plain ? 1 : Appearance.windowTintDark)
                    : NSColor.white.withAlphaComponent(Appearance.plain ? 1 : Appearance.windowTintLight)
            }
        }

        /// The one colour of the plain material (`Appearance.SurfaceMaterial`): white in
        /// light appearance, black in dark.
        public static var plainSurface: NSColor {
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .black : .white
            }
        }

        /// What a pane header's ramp darkens — or lightens — with. Same reasoning as
        /// `windowTint`: a black veil under a title is separation in dark appearance and a
        /// smudge in light one.
        public static var headerTint: NSColor {
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor.black
                    : NSColor.white
            }
        }

        /// The wash that marks a selection. ONE of them, everywhere: the session sidebar's
        /// selected row and the selected pill of a `PillTabs`.
        ///
        /// A neutral veil rather than the accent. A list whose selection is a saturated
        /// accent block fights the row's own colour: the session icon is user-chosen and can
        /// be any of twelve hues, and half of them are unreadable sitting on a slab of a
        /// thirteenth. Translucent white leaves the icon and the name as the only colour in
        /// the row and lets the window's material show through. The same argument holds for a
        /// tab: the LABEL carries the contrast, which it can do against any appearance
        /// because `labelColor` is dynamic.
        ///
        /// It inverts in light appearance for the obvious reason — translucent white on a
        /// light sidebar is not a selection, it is nothing — and takes a little less of
        /// itself there: dark-on-light needs less of itself to read as the same wash.
        ///
        /// It was `sidebarSelection` while the sidebar was the only thing that had a
        /// selection. Two washes at two strengths is exactly the drift this file exists to
        /// prevent, so the second call site took the name rather than a value of its own.
        public static let selectionWash = Color(nsColor:
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor.white.withAlphaComponent(0.16)
                    : NSColor.black.withAlphaComponent(0.10)
            }
        )

        /// The label colour that reads ON a solid accent fill.
        ///
        /// Never assume white. This app's accent is user-chosen and its DEFAULT is
        /// literally `.white` (`Preferences.AccentColour.white`), so "fill with the accent,
        /// label in white" is an invisible control out of the box — which is exactly how it
        /// shipped for about ten minutes. Yellow has the same problem for a different
        /// reason.
        ///
        /// Picked from the fill's own luminance instead, by the Rec. 709 coefficients — the
        /// eye is far more sensitive to green than to blue, and an unweighted average calls
        /// a saturated blue "light" and puts black on it.
        public static var onAccent: Color {
            Color(nsColor: onAccentColour(NSColor(accent)))
        }

        /// The accent as a solid FILL: a sheet's one filled button — Done, Create.
        ///
        /// `accent` itself is white by default, and a white capsule on a light sheet is not
        /// a button, it is a word floating in the corner. So the white accent fills the way
        /// it inks: white on dark, black on light. A coloured accent is its own fill.
        public static var accentFill: Color { ink() }

        /// The label that reads on `accentFill`. DYNAMIC on the white accent, the inverse of
        /// the fill — black on the white capsule, white on the black one — and the luminance
        /// rule of `onAccent` for every other accent.
        public static var onAccentFill: Color { onFill() }

        static func onFill(accent: Preferences.AccentColour = Preferences.accentColour) -> Color {
            guard accent == .white else { return Color(nsColor: onAccentColour(NSColor(accent.color))) }
            return Color(nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .black : .white
            })
        }

        /// Split out so a test can hold the rule without a preference or a screen.
        static func onAccentColour(_ fill: NSColor) -> NSColor {
            guard let srgb = fill.usingColorSpace(.sRGB) else { return .white }
            let luminance = 0.2126 * srgb.redComponent
                          + 0.7152 * srgb.greenComponent
                          + 0.0722 * srgb.blueComponent
            // 0.6 rather than 0.5: white text on a mid-tone is harder to read than black
            // text on the same tone, so the tie is broken toward black.
            return luminance > 0.6 ? .black : .white
        }

        /// How much of the accent a held-back tint carries.
        ///
        /// One source for every muted use of the accent, so the focus ring and anything
        /// added later cannot drift into two different ideas of "quieter". Named for what it
        /// does rather than for its value — it was `accentHalf` at 0.5 for about an hour,
        /// and a token whose name states a number is a token that will eventually lie.
        public static var accentMutedStrength: Double { Double(Appearance.focusRingStrength) }

        /// The accent, held back. TRANSLUCENT on purpose.
        ///
        /// An opaque mix toward the accent was tried and reads wrong: a colour blended part
        /// of the way toward a saturated blue is still plainly blue, only darker, so the
        /// number and what the eye sees disagree. Alpha lets the pane show through, which is
        /// what "less" actually looks like.
        public static var accentMuted: Color { accent.opacity(accentMutedStrength) }

        /// The focused pane's ring — the accent, held back.
        public static var focusBorder: Color { accentMuted }

        public static let unfocusedBorder = Color(nsColor: .separatorColor)

        // MARK: Agent status
        //
        // A session row's working dot — see `AgentStatus`. A system colour rather than a
        // hand-picked hue, for the reason `SessionTint` gives: legible in both appearances
        // and following Increase Contrast without this app tracking it.
        //
        // Deliberately NOT the accent, which would read naturally as "the app's own
        // colour". The accent is user-chosen and can be any of twelve hues, and a status
        // that changes meaning with a preference is not a status.
        public static let agentWorking = Color(nsColor: .systemBlue)
        /// Something that went wrong, in the one place the app says so in colour.
        public static let agentFailed = Color(nsColor: .systemRed)
        /// An agent asking for its person: the one status in colour, so it is the one the
        /// eye finds in a column of grey.
        public static let agentNeedsYou = Color(nsColor: .systemOrange)

        /// Divider hairline. Under Increase Contrast this becomes an opaque separator.
        public static var divider: Color {
            NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                ? Color(nsColor: .separatorColor)
                : Color(nsColor: .separatorColor).opacity(0.6)
        }
    }

    // MARK: Type

    public enum Type_ {
        public static let tileTitle = Font.system(size: 15, weight: .medium)
        public static let tileSubtitle = Font.system(size: 15, weight: .regular)
        /// The same face for an AppKit control that has to sit beside SwiftUI text. Computed,
        /// not stored: `NSFont` is not `Sendable`, so a stored global would be a data race.
        public static var tileSubtitleFont: NSFont { .systemFont(ofSize: 15, weight: .regular) }
        public static let body = Font.system(size: 13)
        /// The project's name in the middle of the window header: SF Pro Expanded Heavy 13,
        /// tracked +0.1 (`windowTitleKerning`). The system face with the expanded width trait
        /// is the same design as the "SFPro-Expanded…" faces a design file names, and unlike
        /// a font looked up by name it is on every Mac.
        public static let windowTitle = Font.system(size: 13, weight: .heavy).width(.expanded)
        public static let windowTitleKerning: CGFloat = 0.1
        public static let monoSmall = Font.system(size: 11, design: .monospaced)
        /// A path or file name meant to be READ, not glanced at: body size, fixed pitch.
        public static let mono = Font.system(size: 13, design: .monospaced)
    }

    // MARK: Motion

    public enum Motion {
        /// Structural change: split, close, zoom. Nothing animates during a divider drag.
        public static let structural = Animation.spring(duration: 0.18, bounce: 0.1)

        /// Honour Reduce Motion at the call site rather than hoping the system does it.
        public static var structuralRespectingPreferences: Animation? {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : structural
        }

        /// The session tab belt sliding in or out, and the panes making room for it. One
        /// duration for both — the canvas animates its panes in Core Animation, the belt in
        /// SwiftUI — so they move as one piece. Ease-in-out on both sides, since a spring in
        /// one and a curve in the other drift apart mid-way.
        public static let beltDuration: TimeInterval = 0.28
        public static let belt = Animation.easeInOut(duration: beltDuration)
        public static var beltRespectingPreferences: Animation? {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : belt
        }

        /// Chrome answering the pointer: an indicator fading in as the pointer enters a pane.
        ///
        /// Shorter than `structural`, and no spring, because nothing has MOVED — something
        /// has appeared. Deliberately not gated on Reduce Motion: a cross-fade is what that
        /// setting asks for in place of movement, not something it asks to be rid of.
        public static let chromeFade = Animation.easeOut(duration: 0.12)

        /// A toast arriving at the foot of a tile, or leaving. A small spring, so it settles
        /// rather than slides: the palette's bounce would be too much for a one-line aside,
        /// and a plain curve read as the content moving. Under Reduce Motion the call site
        /// uses `chromeFade` and a fade in its place.
        public static let toast = Animation.spring(duration: 0.28, bounce: 0.12)

        /// The thinking star arriving in the chat's send slot: it zooms in from small with
        /// a touch of overshoot, so it reads as something that has started rather than a
        /// glyph that was swapped. Leaving is the reverse at `thinkingLeave`, quicker and
        /// without the bounce — the answer is in, and the eye has already moved to it.
        public static let thinkingArrive = Animation.spring(duration: 0.36, bounce: 0.3)
        public static let thinkingLeave = Animation.easeIn(duration: 0.16)
    }


    // MARK: Environment

    public enum Environment_ {
        public static var reduceMotion: Bool {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
        /// Whether a surface under a whole window is drawn as a flat system colour. Not in
        /// the plain material, which is opaque already and the colour that was asked for.
        @MainActor public static var flattensWindow: Bool { reduceTransparency && !Appearance.plain }

        public static var reduceTransparency: Bool {
            NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        }
        public static var increaseContrast: Bool {
            NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        }
    }
}
