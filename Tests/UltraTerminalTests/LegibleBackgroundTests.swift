import Testing
import AppKit
import Foundation
import SwiftTerm
@testable import UltraTerminal
@testable import UltraDesign

/// The text typed into an agent's composer has to be readable in it, whatever theme the
/// agent thinks the pane has.
@Suite("Legible backgrounds")
@MainActor
struct LegibleBackgroundTests {
    typealias RGB = LegibleBackgrounds.RGB

    private let light = LegibleBackgrounds(theme: .light)
    private let dark = LegibleBackgrounds(theme: .dark)

    // MARK: The rule

    @Test("Claude Code's brightBlack message block is washed on the light theme, kept on the dark")
    func brightBlackSurface() throws {
        let onLight = try #require(light.washed(light.color(ansi: 8)))
        #expect(light.foreground.contrast(with: onLight) >= 7)
        #expect(onLight.luminance < light.background.luminance, "still a surface, not the pane")
        #expect(dark.washed(dark.color(ansi: 8)) == nil)
    }

    @Test("a composer mixed for the dark pane is washed once the pane is light, and the reverse")
    func staleComposer() throws {
        // What Codex draws: the background it read at launch, 12% towards white on a dark
        // pane and 4% towards black on a light one.
        let forDark = dark.background.mixed(with: RGB(r: 1, g: 1, b: 1), by: 0.12)
        let forLight = light.background.mixed(with: RGB(r: 0, g: 0, b: 0), by: 0.04)
        #expect(dark.washed(forDark) == nil)
        #expect(light.washed(forLight) == nil)

        let onLight = try #require(light.washed(forDark))
        #expect(light.foreground.contrast(with: onLight) >= 7)
        let onDark = try #require(dark.washed(forLight))
        #expect(dark.foreground.contrast(with: onDark) >= 7)
    }

    @Test("a colour is left as the program sent it, readable or not")
    func coloursAreKept() {
        for code: UInt8 in [1, 2, 3, 4, 5, 6, 9, 12, 21, 196] {
            #expect(light.washed(light.color(ansi: code)) == nil)
            #expect(dark.washed(dark.color(ansi: code)) == nil)
        }
    }

    @Test("a cell with its own colour goes with the surface only when it loses nothing")
    func explicitForeground() {
        let surface = light.color(ansi: 8)
        // A dim grey prompt mark reads better on the wash; a white label does not.
        #expect(light.washed(surface, under: RGB(r: 0.45, g: 0.47, b: 0.5)) != nil)
        #expect(light.washed(surface, under: RGB(r: 1, g: 1, b: 1)) == nil)
    }

    @Test("text mixed for an earlier pane is mixed again for this one; a pane that never changed is left alone")
    func staleText() throws {
        // Codex 0.171 on the light pane: body text, and a hint halfway to the background.
        let body = RGB(r8: 62, g8: 63, b8: 68), hint = RGB(r8: 114, g8: 115, b8: 118)
        #expect(dark.translated(body, from: []) == nil, "no earlier pane, nothing to go on")
        #expect(light.translated(body, from: [dark]) == nil, "readable where it is")

        let onDark = try #require(dark.translated(body, from: [light]))
        #expect(onDark.contrast(with: dark.background) >= 7)
        // The hint reads on the dark pane as sent, if only just, and is not touched.
        #expect(dark.translated(hint, from: [light]) == nil)

        // A colour keeps its hue and is lifted until it reads.
        let blue = RGB(r8: 20, g8: 50, b8: 110)
        let lifted = try #require(dark.translated(blue, from: [light]))
        #expect(lifted.contrast(with: dark.background) >= 4.5)
        #expect(lifted.b > lifted.r && lifted.b > lifted.g)
    }

    @Test("Claude Code's own faint greys stay faint in a pane that has changed theme")
    func faintTextIsKept() {
        // Its light theme's subtle grey on the light pane, its dark theme's on the dark:
        // drawn for the pane they are on, and low in contrast because they mean to be.
        let subtleOnLight = RGB(r8: 175, g8: 175, b8: 175), subtleOnDark = RGB(r8: 80, g8: 80, b8: 80)
        #expect(light.translated(subtleOnLight, from: [dark]) == nil)
        #expect(dark.translated(subtleOnDark, from: [light]) == nil)
        // Its dark theme's white, left on a pane turned light, is not faint: it is lost.
        #expect(light.translated(RGB(r: 1, g: 1, b: 1), from: [dark]) != nil)
    }

    // MARK: In a pane

    private func cell(_ shell: ShellTerminalView, column: Int = 0) -> Attribute {
        shell.getTerminal().getLine(row: 0)![column].attribute
    }

    private func rgb(_ color: Attribute.Color) -> RGB? {
        if case .trueColor(let r, let g, let b) = color { return RGB(r8: r, g8: g, b8: b) }
        return nil
    }

    private func feed(_ shell: ShellTerminalView, _ text: String) {
        shell.dataReceived(slice: Array(text.utf8)[...])
    }

    @Test("text on brightBlack in a light pane is drawn on a tint, with its style intact")
    func washedAsItArrives() throws {
        let shell = ShellTerminalView(spec: ShellSpec(theme: .light))
        feed(shell, "\u{1b}[H\u{1b}[100m\u{1b}[2m> \u{1b}[22mi want light mode\u{1b}[0m plain")

        let mark = cell(shell)
        let surface = try #require(rgb(mark.bg))
        #expect(light.foreground.contrast(with: surface) >= 7)
        #expect(mark.style.contains(.dim), "the wash changes the background and nothing else")
        #expect(mark.fg == .defaultColor)
        #expect(cell(shell, column: 5).bg == mark.bg)
        #expect(cell(shell, column: 22).bg == .defaultColor)
    }

    @Test("the same bytes in a dark pane are left alone")
    func keptWhereReadable() {
        let shell = ShellTerminalView(spec: ShellSpec(theme: .dark))
        feed(shell, "\u{1b}[H\u{1b}[100mhello\u{1b}[0m")
        #expect(cell(shell).bg == .ansi256(code: 8))
    }

    @Test("a composer drawn for the dark pane turns light with the pane, and follows it back")
    func followsTheTheme() throws {
        let shell = ShellTerminalView(spec: ShellSpec(theme: .dark))
        let (r, g, b) = dark.background.mixed(with: RGB(r: 1, g: 1, b: 1), by: 0.12).bytes
        let composer = "\u{1b}[H\u{1b}[48;2;\(r);\(g);\(b)m> hello\u{1b}[0m"
        feed(shell, composer)
        #expect(cell(shell).bg == .trueColor(red: r, green: g, blue: b))

        shell.apply(theme: .light)
        let onLight = try #require(rgb(cell(shell).bg))
        #expect(light.foreground.contrast(with: onLight) >= 7)

        // The agent still thinks the pane is dark, and redraws its composer as before.
        feed(shell, composer)
        #expect(rgb(cell(shell).bg) == onLight)

        shell.apply(theme: .dark)
        let backOnDark = try #require(rgb(cell(shell).bg))
        #expect(dark.foreground.contrast(with: backOnDark) >= 7)
    }

    @Test("a red background and a reverse-video cell are not touched")
    func leavesTheRestAlone() {
        let shell = ShellTerminalView(spec: ShellSpec(theme: .light))
        feed(shell, "\u{1b}[H\u{1b}[41mE\u{1b}[0m\u{1b}[100;7mR\u{1b}[0m\u{1b}[100;38;2;255;255;255mW\u{1b}[0m")
        #expect(cell(shell, column: 0).bg == .ansi256(code: 1))
        #expect(cell(shell, column: 1).bg == .ansi256(code: 8))
        #expect(cell(shell, column: 2).bg == .ansi256(code: 8), "white on grey was chosen as a pair")
    }

    @Test("a line that scrolled away before the pane could look at it is washed too")
    func scrolledAway() throws {
        let shell = ShellTerminalView(spec: ShellSpec(theme: .light))
        let terminal = shell.getTerminal()
        feed(shell, "\u{1b}[100mfirst\u{1b}[0m" + String(repeating: "\r\n", count: terminal.rows + 5))
        let first = try #require(terminal.getScrollInvariantLine(row: terminal.buffer.totalLinesTrimmed))
        #expect(rgb(first[0].attribute.bg) != nil)
    }

    @Test("Codex's transcript and composer, drawn for the light pane, follow it to the dark one")
    func staleTextFollowsTheTheme() throws {
        let shell = ShellTerminalView(spec: ShellSpec(theme: .light))
        // As Codex sends them: bold text in a colour of its own on the pane, then a
        // composer row — the mark and the text in that colour, the rest of the row blank.
        let transcript = "\u{1b}[H\u{1b}[1m\u{1b}[38;2;62;63;68;49mRan\u{1b}[0m ok"
        let composer = "\u{1b}[2;1H\u{1b}[38;2;62;63;68;48;2;240;240;240m> hi\u{1b}[39m  \u{1b}[0m"
        feed(shell, transcript + composer)
        #expect(cell(shell).fg == .trueColor(red: 62, green: 63, blue: 68), "left alone on its own pane")

        func row(_ index: Int, _ column: Int) -> Attribute {
            shell.getTerminal().getLine(row: index)![column].attribute
        }
        func check() throws {
            let ran = row(0, 0)
            #expect(try #require(rgb(ran.fg)).contrast(with: dark.background) >= 7)
            #expect(ran.style.contains(.bold))
            #expect(ran.bg == .defaultColor)
            #expect(row(0, 4).fg == .defaultColor)

            let surface = try #require(rgb(row(1, 0).bg))
            #expect(dark.foreground.contrast(with: surface) >= 7, "the composer is a tint of the dark pane")
            #expect(try #require(rgb(row(1, 2).fg)).contrast(with: surface) >= 7)
            #expect(row(1, 5).bg == row(1, 0).bg, "the blank end of the row went with it")
        }
        shell.apply(theme: .dark)
        try check()
        // Codex still thinks the pane is light, and redraws as before.
        feed(shell, transcript + composer)
        try check()

        shell.apply(theme: .light)
        #expect(try #require(rgb(row(0, 0).fg)).contrast(with: light.background) >= 7)
        #expect(try #require(rgb(row(1, 2).fg)).contrast(with: try #require(rgb(row(1, 0).bg))) >= 7)
    }
}
