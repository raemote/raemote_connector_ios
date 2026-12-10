import Foundation
import GhosttyTerminal

/// The font the SSH terminal draws with: a family and a point size, either of
/// which may be left to the emulator's own choice.
///
/// Both fields are optional on purpose. `nil` means "the user has not chosen",
/// which is not the same as "the user chose a value that happens to match the
/// default": a fresh install renders exactly as it did before this preference
/// existed, and the terminal emulator keeps the last word on what its default
/// font is — nothing here guesses it.
nonisolated struct TerminalFontSettings: Equatable, Sendable {
    /// A font family name CoreText knows (for example `"SF Mono"`), or `nil`
    /// to leave the choice to the emulator.
    var family: String?
    /// A point size, or `nil` to leave the size to the emulator.
    var size: Float?

    /// Nothing chosen.
    static let `default` = TerminalFontSettings(family: nil, size: nil)

    /// The size range the picker offers. The emulator accepts more, but this
    /// spans "too small to read" to "one word per line" on a phone.
    static let sizeRange: ClosedRange<Float> = 8 ... 32
    static let sizeStep: Float = 1

    /// Where the size control starts before a size has been chosen.
    ///
    /// The emulator's built-in default (13 pt) is not queryable through the
    /// binding, so this is an anchor for the UI only: the moment the user picks
    /// a size it is stored explicitly, and until then the emulator's own value
    /// is what the terminal actually shows.
    static let fallbackSize: Float = 13

    /// The size the controls work with.
    var effectiveSize: Float { size ?? Self.fallbackSize }

    /// Whether nothing has been chosen, so nothing should be sent to the
    /// emulator.
    var isDefault: Bool { family == nil && size == nil }

    /// What the emulator means by a `font-size` number.
    ///
    /// Ghostty takes it as a **CSS point at 96 dpi**, while an iOS point is
    /// 72 dpi, so the emulator draws a number *N* as *N × 96/72 = 4N/3* iOS
    /// points. Sending `16` therefore produced ~21.3 pt glyphs: the picker's
    /// preview (drawn by UIKit at 16 pt) and the terminal disagreed by a third.
    /// Measuring a live surface pinned it down — Menlo at 13 pt came out as a
    /// 10.33 × 20.33 pt cell, i.e. exactly Menlo's own 7.83 pt advance and
    /// 15.13 pt line height scaled by 4/3, and at 26 pt the cell was
    /// 21 × 40.33 pt, the same ratio — so the conversion is a constant, not a
    /// per-size fudge. Scaling by 72/96 makes a size mean what it says.
    static let emulatorScale: Float = 72.0 / 96.0

    /// The emulator config this choice renders to.
    ///
    /// Empty for `.default`: applying an empty configuration leaves the
    /// terminal untouched instead of pinning it to a value this app invented.
    /// A font is *configuration*, not part of the surface's identity, which is
    /// why changing it re-rasterises the existing grid instead of rebuilding
    /// the session (see `SSHSession.applyFontSettings`).
    ///
    /// `size` stays an iOS point size everywhere it is stored, shown or
    /// previewed; only this wire value is converted (see ``emulatorScale``).
    func configuration() -> TerminalConfiguration {
        TerminalConfiguration { builder in
            if let family { builder.withFontFamily(family) }
            if let size { builder.withFontSize(size * Self.emulatorScale) }
        }
    }

    /// The same choice with a different family (`nil` = back to the default).
    func settingFamily(_ value: String?) -> TerminalFontSettings {
        var copy = self
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.family = (trimmed?.isEmpty == false) ? trimmed : nil
        return copy
    }

    /// The same choice with a different size (`nil` = back to the default),
    /// clamped into ``sizeRange`` so a stored or typed value cannot make the
    /// terminal unreadable.
    func settingSize(_ value: Float?) -> TerminalFontSettings {
        var copy = self
        copy.size = value.map(Self.clamping)
        return copy
    }

    static func clamping(_ size: Float) -> Float {
        min(max(size, sizeRange.lowerBound), sizeRange.upperBound)
    }
}
