import Foundation
import GhosttyTerminal
import SwiftUI

/// One 24-bit colour, kept as its three channels so the same value can be
/// written into Ghostty's config and painted in SwiftUI without a string
/// round-trip disagreeing with itself.
nonisolated struct TerminalRGB: Hashable, Sendable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    init(_ hex: UInt32) {
        red = UInt8((hex >> 16) & 0xFF)
        green = UInt8((hex >> 8) & 0xFF)
        blue = UInt8(hex & 0xFF)
    }

    /// Ghostty's config syntax (`background = RRGGBB`). The builder prepends
    /// `#` where it needs one, so the bare hexadecimal is enough here.
    var configHex: String {
        String(format: "%02x%02x%02x", red, green, blue)
    }
}

extension TerminalRGB {
    var color: Color {
        Color(
            red: Double(red) / 255,
            green: Double(green) / 255,
            blue: Double(blue) / 255
        )
    }
}

/// A complete terminal theme: surface colours plus the 16 ANSI slots. A
/// palette is deliberately independent of any UI framework so every consumer
/// (Ghostty configuration, previews) reads the same values.
nonisolated struct TerminalPalette: Equatable, Sendable {
    let isDark: Bool
    let background: TerminalRGB
    let foreground: TerminalRGB
    let cursor: TerminalRGB
    let cursorText: TerminalRGB
    let selectionBackground: TerminalRGB
    let selectionForeground: TerminalRGB
    let black: TerminalRGB
    let red: TerminalRGB
    let green: TerminalRGB
    let yellow: TerminalRGB
    let blue: TerminalRGB
    let magenta: TerminalRGB
    let cyan: TerminalRGB
    let white: TerminalRGB
    let brightBlack: TerminalRGB
    let brightRed: TerminalRGB
    let brightGreen: TerminalRGB
    let brightYellow: TerminalRGB
    let brightBlue: TerminalRGB
    let brightMagenta: TerminalRGB
    let brightCyan: TerminalRGB
    let brightWhite: TerminalRGB

    /// Light counterpart to the original dark default. Neutrals are tuned for
    /// daylit paper, and the ANSI hues are darkened enough to keep commands,
    /// warnings and diffs legible against `#FAFAFA`.
    static let raemoteLight = TerminalPalette(
        isDark: false,
        background: TerminalRGB(0xFAFAFA),
        foreground: TerminalRGB(0x1F2328),
        cursor: TerminalRGB(0x0969DA),
        cursorText: TerminalRGB(0xFFFFFF),
        selectionBackground: TerminalRGB(0xD7E3F4),
        selectionForeground: TerminalRGB(0x1F2328),
        black: TerminalRGB(0x1F2328),
        red: TerminalRGB(0xB42318),
        green: TerminalRGB(0x1A7F37),
        yellow: TerminalRGB(0x7A5200),
        blue: TerminalRGB(0x0969DA),
        magenta: TerminalRGB(0x8250DF),
        cyan: TerminalRGB(0x0E7490),
        white: TerminalRGB(0x66707A),
        brightBlack: TerminalRGB(0x57606A),
        brightRed: TerminalRGB(0xCF222E),
        brightGreen: TerminalRGB(0x2A7E2A),
        brightYellow: TerminalRGB(0x8A5A00),
        brightBlue: TerminalRGB(0x0550AE),
        brightMagenta: TerminalRGB(0x6639BA),
        brightCyan: TerminalRGB(0x0C6A80),
        brightWhite: TerminalRGB(0x7D8792)
    )

    /// The original dark terminal: One Dark neutrals with readable ANSI slots.
    static let raemoteDark = TerminalPalette(
        isDark: true,
        background: TerminalRGB(0x282C34),
        foreground: TerminalRGB(0xE6E9EF),
        cursor: TerminalRGB(0x61AFEF),
        cursorText: TerminalRGB(0x282C34),
        selectionBackground: TerminalRGB(0x3E4451),
        selectionForeground: TerminalRGB(0xFFFFFF),
        black: TerminalRGB(0x21252B),
        red: TerminalRGB(0xE06C75),
        green: TerminalRGB(0x98C379),
        yellow: TerminalRGB(0xE5C07B),
        blue: TerminalRGB(0x61AFEF),
        magenta: TerminalRGB(0xC678DD),
        cyan: TerminalRGB(0x56B6C2),
        white: TerminalRGB(0xD0D4DC),
        brightBlack: TerminalRGB(0x5C6370),
        brightRed: TerminalRGB(0xFF7B86),
        brightGreen: TerminalRGB(0xB5E890),
        brightYellow: TerminalRGB(0xFFD68A),
        brightBlue: TerminalRGB(0x82C4FF),
        brightMagenta: TerminalRGB(0xDE9FE8),
        brightCyan: TerminalRGB(0x7FE0E8),
        brightWhite: TerminalRGB(0xFFFFFF)
    )

    static func raemote(for scheme: TerminalScheme) -> TerminalPalette {
        scheme == .light ? .raemoteLight : .raemoteDark
    }

    /// The pair Ghostty switches between when the UI appearance changes.
    static let raemoteTheme = TerminalTheme(
        light: raemoteLight.configuration,
        dark: raemoteDark.configuration
    )

    var configuration: TerminalConfiguration {
        TerminalConfiguration { builder in
            builder.withBackground(background.configHex)
            builder.withForeground(foreground.configHex)
            builder.withCursorColor(cursor.configHex)
            builder.withCursorText(cursorText.configHex)
            builder.withSelectionBackground(selectionBackground.configHex)
            builder.withSelectionForeground(selectionForeground.configHex)
            for (index, color) in ansiColors.enumerated() {
                builder.withPalette(index, color: color.configHex)
            }
        }
    }

    var ansiColors: [TerminalRGB] {
        [
            black, red, green, yellow, blue, magenta, cyan, white,
            brightBlack, brightRed, brightGreen, brightYellow,
            brightBlue, brightMagenta, brightCyan, brightWhite,
        ]
    }
}

extension TerminalTheme {
    /// Raemote's light/dark pair; every terminal state is created with it.
    static let raemote = TerminalPalette.raemoteTheme
}

extension TerminalScheme {
    init(_ colorScheme: ColorScheme) {
        self = colorScheme == .light ? .light : .dark
    }

    var colorScheme: ColorScheme {
        self == .light ? .light : .dark
    }
}
