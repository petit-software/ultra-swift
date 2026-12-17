import Testing
import AppKit
import Foundation
@testable import UltraDesign

/// An isolated domain per call — see `PreferencesTests` for why this is bound rather than
/// assigned.
private func clean(_ body: () -> Void) {
    let name = "ultra.tests.appearance.\(UUID().uuidString)"
    let suite = UserDefaults(suiteName: name)!
    defer { suite.removePersistentDomain(forName: name) }
    Preferences.withStore(suite, body)
}

/// The look is a set of numbers now, and the promise those numbers make is that **today's
/// value is the default**. These hold the app to it.
@Suite("Appearance", .serialized)
struct AppearanceTests {

    @Test("an untouched install looks exactly like the constants it replaced")
    func defaultsAreTheShippedLook() {
        clean {
            #expect(Appearance.glassStyle == .clear)
            #expect(Appearance.glassTint == .off)
            #expect(Appearance.glassTintStrength == 0.60)
            #expect(Appearance.mergesPaneGlass == false)
            #expect(Appearance.glassMergeSpacing == 0)

            #expect(Appearance.paneRadius == 15)
            #expect(Appearance.paneShadowRadius == 12)
            #expect(Appearance.paneShadowOpacity == 0.08)
            #expect(Appearance.paneGutter == 8)
            #expect(Appearance.focusRingWidth == 1)
            #expect(Appearance.focusRingStrength == 0.25)

            #expect(Appearance.windowMaterial == .hudWindow)
            #expect(Appearance.windowTintDark == 0.80)
            #expect(Appearance.windowTintLight == 0.80)
            #expect(Appearance.windowRadius == Token.Space.systemWindowRadius)
            #expect(Appearance.windowPadding == 8)

            #expect(Appearance.headerBlurRadius == 14)
            #expect(Appearance.headerTintOpacity == 0)

            #expect(Appearance.material == .glass)
            #expect(Appearance.paneGlass == false)
            #expect(Appearance.frostMaterial == .selection)
            #expect(Appearance.frostSource == .window)
            #expect(Appearance.frostAlwaysActive == false)
            #expect(Appearance.frostFocusedTintDark == 0.5)
            #expect(Appearance.frostUnfocusedTintDark == 0.25)
            #expect(Appearance.frostFocusedTintLight == 0.90)
            #expect(Appearance.frostUnfocusedTintLight == 0.75)
            #expect(Appearance.aurora == true)
            #expect(Appearance.auroraStrength == 0.45)
        }
    }

    /// Compact mode takes the gaps away without forgetting them: turned off, the gutter and
    /// the padding are what they were.
    @Test("the compact grid zeroes the canvas's gutter, padding and radius, and keeps the settings")
    func compactModeRemovesTheGaps() {
        clean {
            Appearance.paneGutter = 12
            Appearance.windowPadding = 20
            #expect(Appearance.canvasGutter == 12)
            #expect(Appearance.canvasPadding == 20)

            Appearance.gridMode = .compact
            #expect(Appearance.canvasGutter == 0)
            #expect(Appearance.canvasPadding == 0)
            #expect(Appearance.canvasPaneRadius == 0)
            #expect(Token.Space.gutter == 0)
            #expect(Appearance.paneGutter == 12)
            #expect(Appearance.windowPadding == 20)
            #expect(Appearance.paneRadius == 15)

            Appearance.gridMode = .relaxed
            #expect(Appearance.canvasPaneRadius == 15)
            #expect(Appearance.canvasGutter == 12)
            #expect(Appearance.canvasPadding == 20)
        }
    }

    @Test("the plain material covers the window in solid white or black, and keeps the tints")
    func plainIsOpaque() {
        clean {
            Appearance.material = .plain
            for (name, white) in [(NSAppearance.Name.aqua, 1.0), (.darkAqua, 0.0)] {
                var tint: NSColor?, pane: NSColor?
                NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                    tint = NSColor(cgColor: Token.Colour.windowTint.cgColor)?.usingColorSpace(.sRGB)
                    pane = NSColor(cgColor: Token.Colour.plainSurface.cgColor)?.usingColorSpace(.sRGB)
                }
                for colour in [tint, pane] {
                    #expect(colour?.alphaComponent == 1)
                    #expect(abs((colour?.redComponent ?? -1) - white) < 0.01)
                }
            }
            #expect(Appearance.windowTintDark == 0.8)
        }
    }

    /// The tokens are the only thing the app draws with, so a setting the tokens do not read
    /// is a control that does nothing.
    @Test("the tokens read the settings")
    func tokensFollowTheSettings() {
        clean {
            Appearance.paneRadius = 4
            Appearance.paneGutter = 30
            Appearance.focusRingWidth = 5
            Appearance.paneShadowRadius = 2
            Appearance.paneShadowOpacity = 0.9
            Appearance.windowRadius = 40
            Appearance.headerBlurRadius = 25
            Appearance.headerTintOpacity = 0.5
            Appearance.focusRingStrength = 0.75

            #expect(Token.Space.paneRadius == 4)
            #expect(Token.Space.gutter == 30)
            #expect(Token.Space.focusRingWidth == 5)
            #expect(Token.Space.paneShadowRadius == 2)
            #expect(abs(Token.Space.paneShadowOpacity - 0.9) < 0.0001)
            #expect(Token.Space.windowRadius == 40)
            #expect(Token.Space.headerBlurRadius == 25)
            #expect(Token.Space.headerTintOpacity == 0.5)
            #expect(abs(Token.Colour.accentMutedStrength - 0.75) < 0.0001)
        }
    }

    /// AppKit masks a titled window to 15.5pt. A radius below that draws a second arc inside
    /// the system's own, which is the doubled-corner glitch — so the control must not be able
    /// to reach it, whatever arrives through `defaults write`.
    @Test("the window radius cannot go under the system's mask")
    func windowRadiusCannotUndercutTheMask() {
        clean {
            Appearance.windowRadius = 0
            #expect(Appearance.windowRadius == Token.Space.systemWindowRadius)

            // Clamped on READ as well, for a value that never passed through the control.
            Preferences.store.set(2.0, forKey: "appearance.windowRadius")
            #expect(Appearance.windowRadius == Token.Space.systemWindowRadius)
        }
    }

    @Test("values are clamped to their range on the way in and on the way out")
    func clamping() {
        clean {
            Appearance.paneRadius = 500
            #expect(Appearance.paneRadius == 36)
            Appearance.glassTintStrength = -1
            #expect(Appearance.glassTintStrength == 0)

            Preferences.store.set(99.0, forKey: "appearance.headerTintOpacity")
            #expect(Appearance.headerTintOpacity == 1)
        }
    }

    /// A knob `reset()` cannot reach is a knob "Reset to Defaults" quietly lies about. The
    /// list is written by hand, so something has to notice when the next one is added
    /// without it — this reads every property, writes a non-default into every key, and
    /// checks the defaults come back.
    @Test("reset reaches every setting there is")
    func resetReachesEverything() {
        clean {
            // Every value here is NOT the default — the setter skips a write that would not
            // change anything, so a default would leave its key empty and fail the guard.
            Appearance.paneGlass = true
            Appearance.glassStyle = .regular
            Appearance.glassTint = .accent
            Appearance.glassTintStrength = 0.5
            Appearance.mergesPaneGlass = true
            Appearance.glassMergeSpacing = 40
            Appearance.paneRadius = 2
            Appearance.paneShadowRadius = 30
            Appearance.paneShadowOpacity = 0.9
            Appearance.paneGutter = 36
            Appearance.focusRingWidth = 6
            Appearance.focusRingStrength = 0.9
            Appearance.windowMaterial = .sidebar
            Appearance.windowTintDark = 0.9
            Appearance.windowTintLight = 0.1
            Appearance.windowRadius = 40
            Appearance.windowPadding = 40
            Appearance.headerBlurRadius = 35
            Appearance.headerTintOpacity = 0.9
            Appearance.frostMaterial = .hudWindow
            Appearance.frostSource = .desktop
            Appearance.frostAlwaysActive = true
            Appearance.frostFocusedTintDark = 0.3
            Appearance.frostUnfocusedTintDark = 0.6
            Appearance.frostFocusedTintLight = 0.3
            Appearance.frostUnfocusedTintLight = 0.6
            Appearance.aurora = false
            Appearance.auroraStrength = 0.9
            Appearance.gridMode = .compact
            Appearance.material = .plain

            // Every key this namespace owns now holds something.
            for name in Appearance.keys {
                #expect(Preferences.store.object(forKey: "appearance." + name) != nil,
                        "\(name) is in `keys` but nothing wrote it — is its setter using a different key?")
            }

            Appearance.reset()

            for name in Appearance.keys {
                #expect(Preferences.store.object(forKey: "appearance." + name) == nil,
                        "\(name) survived a reset")
            }
            #expect(Appearance.glassStyle == .clear)
            #expect(Appearance.paneRadius == 15)
            #expect(Appearance.windowMaterial == .hudWindow)
        }
    }

    /// The general Reset button has to take the look with it: resetting everything except
    /// the thing someone was most likely experimenting with is the one case where it has to
    /// be right.
    @Test("resetting preferences resets the look too, and announces it once")
    func preferencesResetIncludesTheLook() {
        clean {
            Appearance.paneRadius = 2
            Preferences.terminalFontSize = 20

            var count = 0
            let token = NotificationCenter.default.addObserver(
                forName: Preferences.didChange, object: Preferences.store,
                queue: nil) { _ in count += 1 }
            defer { NotificationCenter.default.removeObserver(token) }

            Preferences.reset()

            #expect(Appearance.paneRadius == 15)
            #expect(Preferences.terminalFontSize == 13)
            #expect(count == 1, "one reset is one announcement, not one per namespace")
        }
    }

    @Test("a look change announces on the same channel a preference does")
    func changesAnnounce() {
        clean {
            var count = 0
            let token = NotificationCenter.default.addObserver(
                forName: Preferences.didChange, object: Preferences.store,
                queue: nil) { _ in count += 1 }
            defer { NotificationCenter.default.removeObserver(token) }

            Appearance.paneRadius = 20
            #expect(count == 1)
            Appearance.paneRadius = 20
            #expect(count == 1, "a no-op must not wake every view in the app")
            Appearance.glassStyle = .regular
            #expect(count == 2)
            Appearance.glassStyle = .regular
            #expect(count == 2)
        }
    }

    @Test("the window tint follows both amounts, and lifts in light appearance")
    func windowTintFollowsAppearance() {
        clean {
            Appearance.windowTintDark = 0.5
            Appearance.windowTintLight = 0.8

            let tint = Token.Colour.windowTint
            let dark = tint.withAppearance(.darkAqua)
            let light = tint.withAppearance(.aqua)

            #expect(abs(dark.alphaComponent - 0.5) < 0.01)
            #expect(abs(light.alphaComponent - 0.8) < 0.01)
            #expect(dark.brightnessComponent < 0.1, "dark appearance smokes with black")
            #expect(light.brightnessComponent > 0.9, "light appearance lifts with white")
        }
    }
}

private extension NSColor {
    /// Resolve a dynamic colour against a named appearance. `usingColorSpace` is where the
    /// resolution happens, and it reads whichever appearance is current.
    func withAppearance(_ name: NSAppearance.Name) -> NSColor {
        var resolved = self
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            resolved = self.usingColorSpace(.sRGB) ?? self
        }
        return resolved
    }
}
