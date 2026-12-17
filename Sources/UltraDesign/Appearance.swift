import AppKit
import Foundation
import SwiftUI

/// Settings that change how the app *looks*, as opposed to how it works.
///
/// The counterpart to `Preferences`, and deliberately a separate namespace: these are the
/// numbers the design language is made of — the glass, the panes' corners and shadows, the
/// window's tint and edge — and every one of them was a constant in `Token` until it needed
/// to be tried against a real desktop rather than argued about.
///
/// The rule the constants already followed still holds: **today's value is the default**.
/// The defaults are the look that was tuned against a real desktop with every one of these
/// as a slider, and then the sliders were taken out of Settings: the look is decided, and a
/// tab of twenty numbers only invited undoing it. Every value is still a preference —
/// `defaults write software.petit.ultra appearance.paneGutter 20` — and `reset()` still
/// puts every one of them back; there is just no control for them in the app.
///
/// Shares `Preferences.store` and `Preferences.didChange`, so one observer covers both and
/// a look change reaches live views by the same path a font-size change does.
public enum Appearance {

    // MARK: - Choices

    /// Which of the two materials `NSGlassEffectView` offers.
    ///
    /// `.regular` is the standard Liquid Glass; `.clear` is the thinner, more transparent
    /// one. The app ships on `.clear`: over the window's own darkened material the regular
    /// glass read as a second, milkier surface on top of the first.
    public enum GlassStyle: String, CaseIterable, Sendable, Identifiable {
        case regular, clear
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }

        public var style: NSGlassEffectView.Style {
            switch self {
            case .regular: .regular
            case .clear: .clear
            }
        }
    }

    /// Whether the pane's glass is tinted, and toward what.
    ///
    /// `off` leaves `tintColor` nil, which is what the app shipped with. The accent is the
    /// only colour offered on purpose: a second tint that is not the app's one accent is a
    /// second accent, and the whole point of `Preferences.accentColour` is that there is not
    /// one of those.
    public enum GlassTint: String, CaseIterable, Sendable, Identifiable {
        case off, accent
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .off: "None"
            case .accent: "Accent"
            }
        }
    }

    /// How the panes lie on the window — Grid Mode.
    ///
    /// RELAXED is the app as it was designed: each pane a rounded sheet of its own, with
    /// the window's material showing in the gutters between them and in a frame round
    /// them all. COMPACT gives every point of the window to a pane: no gutters, no frame,
    /// square corners, and no surface of a pane's own — the panes are cells ruled off by
    /// hairlines on the window's one surface, and all look alike.
    public enum GridMode: String, CaseIterable, Sendable, Identifiable {
        case relaxed, compact
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .relaxed: "Relaxed"
            case .compact: "Compact"
            }
        }
    }

    /// What the window and its panes are made of — Material.
    ///
    /// GLASS is the app as it was designed: the desktop blurred through the window, and
    /// each pane a frosted or glass sheet on it. PLAIN is one solid colour for both, white
    /// in light appearance and black in dark: nothing behind the window shows, and the
    /// panes are parted by a hairline. One choice rather than a white and a black: the
    /// text's colour is the appearance's, and black text on black is not a look.
    public enum SurfaceMaterial: String, CaseIterable, Sendable, Identifiable {
        case glass, plain
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .glass: "Glass"
            case .plain: "Plain (White or Black)"
            }
        }
    }

    /// The material behind the whole window, under the panes and their gutters.
    ///
    /// Only the materials that make sense edge-to-edge behind a window are offered.
    /// `.underWindowBackground` is what the app shipped with and is the one designed for
    /// exactly this job; the rest are here to be compared against it.
    public enum WindowMaterial: String, CaseIterable, Sendable, Identifiable {
        case underWindowBackground, windowBackground, sidebar, headerView, hudWindow, popover, menu

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .underWindowBackground: "Under Window"
            case .windowBackground: "Window Background"
            case .sidebar: "Sidebar"
            case .headerView: "Header"
            case .hudWindow: "HUD"
            case .popover: "Popover"
            case .menu: "Menu"
            }
        }

        public var material: NSVisualEffectView.Material {
            switch self {
            case .underWindowBackground: .underWindowBackground
            case .windowBackground: .windowBackground
            case .sidebar: .sidebar
            case .headerView: .headerView
            case .hudWindow: .hudWindow
            case .popover: .popover
            case .menu: .menu
            }
        }
    }

    /// The material a pane is frosted with when the glass is off. Every material
    /// `NSVisualEffectView` has, since which one reads best over a busy desktop is a
    /// thing to look at rather than to reason about.
    public enum FrostMaterial: String, CaseIterable, Sendable, Identifiable {
        case popover, menu, hudWindow, sidebar, headerView, titlebar, sheet, windowBackground,
             underWindowBackground, underPageBackground, contentBackground, fullScreenUI,
             toolTip, selection

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .popover: "Popover"
            case .menu: "Menu"
            case .hudWindow: "HUD"
            case .sidebar: "Sidebar"
            case .headerView: "Header"
            case .titlebar: "Titlebar"
            case .sheet: "Sheet"
            case .windowBackground: "Window Background"
            case .underWindowBackground: "Under Window"
            case .underPageBackground: "Under Page"
            case .contentBackground: "Content Background"
            case .fullScreenUI: "Full Screen UI"
            case .toolTip: "Tooltip"
            case .selection: "Selection"
            }
        }

        public var material: NSVisualEffectView.Material {
            switch self {
            case .popover: .popover
            case .menu: .menu
            case .hudWindow: .hudWindow
            case .sidebar: .sidebar
            case .headerView: .headerView
            case .titlebar: .titlebar
            case .sheet: .sheet
            case .windowBackground: .windowBackground
            case .underWindowBackground: .underWindowBackground
            case .underPageBackground: .underPageBackground
            case .contentBackground: .contentBackground
            case .fullScreenUI: .fullScreenUI
            case .toolTip: .toolTip
            case .selection: .selection
            }
        }
    }

    /// What a frosted pane blurs: the desktop behind the window, or the window's own
    /// surface behind the pane.
    public enum FrostSource: String, CaseIterable, Sendable, Identifiable {
        case desktop, window
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }

        public var blending: NSVisualEffectView.BlendingMode {
            switch self {
            case .desktop: .behindWindow
            case .window: .withinWindow
            }
        }
    }

    // MARK: - Material

    /// Material — see `SurfaceMaterial`. In plain every glass, frost and tint value keeps
    /// what it was set to, and comes back with glass.
    public static var material: SurfaceMaterial {
        get { choice("material", default: .glass) }
        set { setChoice("material", newValue, current: material) }
    }

    public static var plain: Bool { material == .plain }

    // MARK: - Glass

    /// Whether a pane is Liquid Glass at all. Off, every pane is a plain blur — frosted,
    /// with no lens and no refraction at its edges. The ONE look switch in Settings
    /// (General ▸ Appearance).
    ///
    /// Off by default since the frosted pane was tuned against a real desktop (Ultra Dev's
    /// Tuning tab, 2026-10-24): the glass's lens bent whatever sat behind the window into
    /// every pane, and the frost — the `frost…` values below, under a HUD window — read as
    /// one calm surface where the glass read as a dozen.
    public static var paneGlass: Bool {
        get { PreferenceStore.flag(key("paneGlass"), default: false) }
        set { PreferenceStore.setFlag(key("paneGlass"), newValue, current: paneGlass) }
    }

    // MARK: - Frost (glass off)

    /// `.selection`: of every material, the one that stays a quiet blur under the focused
    /// pane's 50% wash instead of going to flat grey.
    public static var frostMaterial: FrostMaterial {
        get { choice("frostMaterial", default: .selection) }
        set { setChoice("frostMaterial", newValue, current: frostMaterial) }
    }

    /// The window's own surface, not the desktop: a pane that blurred the desktop let a busy
    /// wallpaper through every pane, where blurring the window's smoked HUD material keeps
    /// the panes of a piece with the window round them.
    public static var frostSource: FrostSource {
        get { choice("frostSource", default: .window) }
        set { setChoice("frostSource", newValue, current: frostSource) }
    }

    /// Keep the blur while the window is in the background. Off, a frosted pane goes flat
    /// with the window's own surface when another app is in front.
    public static var frostAlwaysActive: Bool {
        get { PreferenceStore.flag(key("frostAlwaysActive"), default: false) }
        set { PreferenceStore.setFlag(key("frostAlwaysActive"), newValue, current: frostAlwaysActive) }
    }

    /// How much is washed over a frosted pane, by appearance and focus: black in dark,
    /// WHITE in light. The two focus values differ, which is what tells the focused pane
    /// from the rest besides the ring.
    ///
    /// In dark the FOCUSED pane takes more black, 50% against 25%: the one being typed
    /// into sits deeper and steadier, and the others stay lighter, more of the window. In
    /// light the wash lifts instead — the frost material alone is a mid grey, and a light
    /// mode whose panes are grey slabs on a white frame is a grey mode. The focused pane
    /// takes the most white and reads as the sheet of paper on top; the rest sit a shade
    /// greyer, still paper. Tuned in the app and pasted back, with `windowTintLight`.
    public static var frostFocusedTintDark: CGFloat {
        get { PreferenceStore.number(key("frostFocusedTintDark"), default: 0.5, in: 0...1) }
        set { PreferenceStore.setNumber(key("frostFocusedTintDark"), newValue,
                                        current: frostFocusedTintDark, in: 0...1) }
    }

    public static var frostUnfocusedTintDark: CGFloat {
        get { PreferenceStore.number(key("frostUnfocusedTintDark"), default: 0.25, in: 0...1) }
        set { PreferenceStore.setNumber(key("frostUnfocusedTintDark"), newValue,
                                        current: frostUnfocusedTintDark, in: 0...1) }
    }

    public static var frostFocusedTintLight: CGFloat {
        get { PreferenceStore.number(key("frostFocusedTintLight"), default: 0.90, in: 0...1) }
        set { PreferenceStore.setNumber(key("frostFocusedTintLight"), newValue,
                                        current: frostFocusedTintLight, in: 0...1) }
    }

    public static var frostUnfocusedTintLight: CGFloat {
        get { PreferenceStore.number(key("frostUnfocusedTintLight"), default: 0.75, in: 0...1) }
        set { PreferenceStore.setNumber(key("frostUnfocusedTintLight"), newValue,
                                        current: frostUnfocusedTintLight, in: 0...1) }
    }

    public static var glassStyle: GlassStyle {
        get { choice("glassStyle", default: .clear) }
        set { setChoice("glassStyle", newValue, current: glassStyle) }
    }

    public static var glassTint: GlassTint {
        get { choice("glassTint", default: .off) }
        set { setChoice("glassTint", newValue, current: glassTint) }
    }

    /// How much of the accent a tinted pane carries. Ignored while `glassTint` is `off`.
    public static var glassTintStrength: CGFloat {
        get { PreferenceStore.number(key("glassTintStrength"), default: 0.60, in: 0...0.6) }
        set { PreferenceStore.setNumber(key("glassTintStrength"), newValue,
                                        current: glassTintStrength, in: 0...0.6) }
    }

    /// Put every pane's glass inside one `NSGlassEffectContainerView`.
    ///
    /// OFF, and opt-in rather than opt-out. The container is Apple's documented way to make
    /// many sibling glass views cheap — it batches them into one render pass — and this app
    /// has one glass view per pane, which is exactly the shape it is for. But it also
    /// "elevates the z-order of descendants above the contentView" and MERGES views that
    /// come within `mergeSpacing` of each other, and both of those change how the canvas
    /// composites rather than merely how fast it draws. A default that can rearrange the
    /// panes is not a default; it is something to look at first.
    public static var mergesPaneGlass: Bool {
        get { PreferenceStore.flag(key("mergesPaneGlass"), default: false) }
        set { PreferenceStore.setFlag(key("mergesPaneGlass"), newValue, current: mergesPaneGlass) }
    }

    /// How close two panes' glass has to be before the container fuses them into one
    /// surface. Zero — the system default — batches for speed and merges nothing.
    public static var glassMergeSpacing: CGFloat {
        get { PreferenceStore.number(key("glassMergeSpacing"), default: 0, in: 0...60) }
        set { PreferenceStore.setNumber(key("glassMergeSpacing"), newValue,
                                        current: glassMergeSpacing, in: 0...60) }
    }

    // MARK: - Panes

    /// Pane corner radius. See `Token.Space.paneRadius` for why it is not concentric with
    /// the window's.
    public static var paneRadius: CGFloat {
        get { PreferenceStore.number(key("paneRadius"), default: 15, in: 0...36) }
        set { PreferenceStore.setNumber(key("paneRadius"), newValue, current: paneRadius, in: 0...36) }
    }

    /// How far a pane lifts off the material behind it. Depth, not borders, is what makes a
    /// grid of panes read as separate surfaces. Wide and faint: a soft 12pt shadow at 8%
    /// separates the panes without drawing a dark halo round each one.
    public static var paneShadowRadius: CGFloat {
        get { PreferenceStore.number(key("paneShadowRadius"), default: 12, in: 0...36) }
        set { PreferenceStore.setNumber(key("paneShadowRadius"), newValue,
                                        current: paneShadowRadius, in: 0...36) }
    }

    public static var paneShadowOpacity: CGFloat {
        get { PreferenceStore.number(key("paneShadowOpacity"), default: 0.08, in: 0...1) }
        set { PreferenceStore.setNumber(key("paneShadowOpacity"), newValue,
                                        current: paneShadowOpacity, in: 0...1) }
    }

    /// The gutter between panes — how much of the window's material is actually visible.
    ///
    /// The reason the glass reads at all. At 6pt it was there and invisible, which is the
    /// worst of both. It shipped at 12 for that reason and came down to 8: still a visible
    /// band of material, without the panes drifting apart on a wide window.
    public static var paneGutter: CGFloat {
        get { PreferenceStore.number(key("paneGutter"), default: 8, in: 0...40) }
        set { PreferenceStore.setNumber(key("paneGutter"), newValue, current: paneGutter, in: 0...40) }
    }

    /// How far the panes sit from the WINDOW's edges — the frame of material around the
    /// whole canvas, as opposed to `paneGutter`, which is the space between panes.
    ///
    /// One knob where the layout has two. `LayoutMetrics` splits the same three edges into
    /// `padding` and `edgeInset` and adds them together in `contentRect`, so a user-facing
    /// pair would be two sliders that do the identical thing. The app puts the whole inset
    /// in `padding` and zeroes `edgeInset`.
    ///
    /// 8pt, which is 4 tighter than the 8 + 4 the two internal fields shipped with. The
    /// window's own frame of material was reading as wider than the gutters between the
    /// panes, so the outer edge drew more attention than the divisions that carry meaning.
    ///
    /// The LEADING, TRAILING and BOTTOM edges only. The top is the toolbar's: its content
    /// layout rect already holds the panes off the window's top edge, and adding to it there
    /// reads as a second gap under the toolbar rather than as breathing room.
    public static var windowPadding: CGFloat {
        get { PreferenceStore.number(key("windowPadding"), default: 8, in: 0...48) }
        set { PreferenceStore.setNumber(key("windowPadding"), newValue,
                                        current: windowPadding, in: 0...48) }
    }

    /// Grid Mode — see `GridMode`. In compact the gutter, the padding and the radius keep
    /// the values they were set to, and come back with relaxed; the canvas reads them
    /// through `canvasGutter`, `canvasPadding` and `canvasPaneRadius`, which are what
    /// compact zeroes.
    public static var gridMode: GridMode {
        get { choice("gridMode", default: .relaxed) }
        set { setChoice("gridMode", newValue, current: gridMode) }
    }

    public static var compact: Bool { gridMode == .compact }

    /// The gutter the canvas is laid out with: `paneGutter`, or none in compact.
    public static var canvasGutter: CGFloat { compact ? 0 : paneGutter }

    /// The window inset the canvas is laid out with: `windowPadding`, or none in compact.
    public static var canvasPadding: CGFloat { compact ? 0 : windowPadding }

    /// A tiled pane's corner radius: `paneRadius`, or square in compact.
    public static var canvasPaneRadius: CGFloat { compact ? 0 : paneRadius }

    /// The hairline round a pane in compact: half a point on each of two panes that meet,
    /// so one point between them.
    public static let compactHairline: CGFloat = 0.5

    public static var focusRingWidth: CGFloat {
        get { PreferenceStore.number(key("focusRingWidth"), default: 1, in: 0...6) }
        set { PreferenceStore.setNumber(key("focusRingWidth"), newValue,
                                        current: focusRingWidth, in: 0...6) }
    }

    /// How much of the accent the focused pane's ring carries. Translucent on purpose — see
    /// `Token.Colour.accentMuted` for why an opaque mix reads wrong.
    public static var focusRingStrength: CGFloat {
        get { PreferenceStore.number(key("focusRingStrength"), default: 0.25, in: 0.05...1) }
        set { PreferenceStore.setNumber(key("focusRingStrength"), newValue,
                                        current: focusRingStrength, in: 0.05...1) }
    }

    // MARK: - Window

    /// `.hudWindow`, after `.popover`, after `.underWindowBackground`, which the app first
    /// shipped with.
    ///
    /// A window full of terminals wants a darker, less transparent material than a document
    /// window does: `.underWindowBackground` is tuned for sitting over a desktop, so whatever
    /// happened to be behind Ultra came through the gutters and read as noise between the
    /// panes rather than as one surface. Popover, under a 72% dark tint, settled that while
    /// the panes were glass. With frosted panes that blur the window itself
    /// (`frostSource`), the window's material is what every pane is made of, and HUD under
    /// an 80% tint is the darker, steadier one they were tuned on. The rest of the list is
    /// still there for anyone comparing through `defaults write`.
    public static var windowMaterial: WindowMaterial {
        get { choice("windowMaterial", default: .hudWindow) }
        set { setChoice("windowMaterial", newValue, current: windowMaterial) }
    }

    /// How much black is laid over the material in dark appearance, so the glass reads as
    /// smoked rather than as clear frost.
    public static var windowTintDark: CGFloat {
        get { PreferenceStore.number(key("windowTintDark"), default: 0.80, in: 0...1) }
        set { PreferenceStore.setNumber(key("windowTintDark"), newValue,
                                        current: windowTintDark, in: 0...1) }
    }

    /// The same in light appearance, where the tint LIFTS instead of darkening. White needs
    /// more of itself to read as a surface than black needs to read as smoke, which is why
    /// the two defaults are not the same number.
    public static var windowTintLight: CGFloat {
        get { PreferenceStore.number(key("windowTintLight"), default: 0.80, in: 0...1) }
        set { PreferenceStore.setNumber(key("windowTintLight"), newValue,
                                        current: windowTintLight, in: 0...1) }
    }

    /// The window's visible corner radius. Ships AT the system's own mask, so the window's
    /// corner is exactly macOS's corner.
    ///
    /// The floor is not a taste decision: AppKit masks a titled window to 15.5pt, so a
    /// LARGER radius draws strictly inside that mask and only our arc is ever seen. Going
    /// below it pokes outside the mask and produces two concentric arcs at every corner.
    /// The range starts where the system's mask does, so no value can reach the bug.
    public static var windowRadius: CGFloat {
        get {
            PreferenceStore.number(key("windowRadius"), default: Token.Space.systemWindowRadius,
                                   in: Token.Space.systemWindowRadius...44)
        }
        set {
            PreferenceStore.setNumber(key("windowRadius"), newValue, current: windowRadius,
                                      in: Token.Space.systemWindowRadius...44)
        }
    }

    // MARK: - Aurora

    /// A glow in the project's colour, low in the window: the session's tint — the colour
    /// its sidebar row and belt tab wear — laid as a soft radial wash across the foot of
    /// the window's surface, under the panes and the belt. The one place the window itself
    /// says which project it is showing, and a little light in a frame that is otherwise
    /// one flat material. Off, the frame is the material alone.
    public static var aurora: Bool {
        get { PreferenceStore.flag(key("aurora"), default: true) }
        set { PreferenceStore.setFlag(key("aurora"), newValue, current: aurora) }
    }

    /// How strong the glow is at its centre; it fades to nothing by the window's middle.
    public static var auroraStrength: CGFloat {
        get { PreferenceStore.number(key("auroraStrength"), default: 0.45, in: 0...1) }
        set { PreferenceStore.setNumber(key("auroraStrength"), newValue,
                                        current: auroraStrength, in: 0...1) }
    }

    // MARK: - Pane headers

    /// Gaussian radius behind a pane's title, so text passing under the header genuinely
    /// dissolves rather than looking merely soft.
    public static var headerBlurRadius: CGFloat {
        get { PreferenceStore.number(key("headerBlurRadius"), default: 14, in: 0...40) }
        set { PreferenceStore.setNumber(key("headerBlurRadius"), newValue,
                                        current: headerBlurRadius, in: 0...40) }
    }

    /// How much the header darkens — or, in light appearance, lightens — at its solid edge.
    /// Blur separates a title from a busy backdrop; over a near-uniform one this is what
    /// does the work.
    ///
    /// Zero by default since the frosted panes: their wash already sets the title off, and a
    /// second band of darkening across the top of each pane read as a seam.
    public static var headerTintOpacity: CGFloat {
        get { PreferenceStore.number(key("headerTintOpacity"), default: 0, in: 0...1) }
        set { PreferenceStore.setNumber(key("headerTintOpacity"), newValue,
                                        current: headerTintOpacity, in: 0...1) }
    }

    // MARK: - Storage

    private static let prefix = "appearance."
    private static func key(_ name: String) -> String { prefix + name }

    /// Every key this namespace owns. `reset()` reads it, and so does the test that stops a
    /// new setting being added without one — a knob that `reset()` cannot reach is a knob
    /// that "Reset to Defaults" quietly lies about.
    public static let keys = [
        "material",
        "paneGlass", "glassStyle", "glassTint", "glassTintStrength", "mergesPaneGlass",
        "glassMergeSpacing",
        "frostMaterial", "frostSource", "frostAlwaysActive", "frostFocusedTintDark",
        "frostUnfocusedTintDark", "frostFocusedTintLight", "frostUnfocusedTintLight",
        "paneRadius", "paneShadowRadius", "paneShadowOpacity", "paneGutter",
        "focusRingWidth", "focusRingStrength",
        "windowMaterial", "windowTintDark", "windowTintLight", "windowRadius", "windowPadding",
        "gridMode",
        "headerBlurRadius", "headerTintOpacity",
        "aurora", "auroraStrength",
    ]

    public static func reset() {
        clear()
        PreferenceStore.post()
    }

    /// The values that only light appearance draws with: what Settings ▸ Appearance ▸ Light
    /// mode offers, and what its Reset puts back without touching the dark look.
    public static let lightKeys = ["frostFocusedTintLight", "frostUnfocusedTintLight", "windowTintLight"]

    /// Put some of the look back, by key name — see `lightKeys`.
    public static func reset(_ names: [String]) {
        for name in names where keys.contains(name) { Preferences.store.removeObject(forKey: key(name)) }
        PreferenceStore.post()
    }

    /// Remove the keys WITHOUT announcing it. `Preferences.reset()` clears both namespaces
    /// and then posts once — a reset that fires two notifications makes every observer do
    /// its work twice and breaks any test counting them.
    static func clear() {
        for name in keys { Preferences.store.removeObject(forKey: key(name)) }
    }

    private static func choice<T: RawRepresentable>(_ name: String, default fallback: T) -> T
    where T.RawValue == String {
        Preferences.store.string(forKey: key(name)).flatMap(T.init(rawValue:)) ?? fallback
    }

    private static func setChoice<T: RawRepresentable & Equatable>(_ name: String, _ value: T,
                                                                   current: T)
    where T.RawValue == String {
        guard value != current else { return }
        Preferences.store.set(value.rawValue, forKey: key(name))
        PreferenceStore.post()
    }
}
