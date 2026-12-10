import UIKit

/// The fonts the font picker may offer, and how to draw a preview in them.
///
/// The list is built from CoreText instead of being hard-coded: a family that
/// is not installed makes the emulator log a warning and fall back silently,
/// which looks exactly like the setting doing nothing. A family qualifies only
/// when the system can resolve it *and* at least one of its faces is
/// monospaced — a proportional font would break the terminal grid, where every
/// cell must have the same width.
///
/// `nonisolated`: these are pure CoreText queries, callable from the sheet, the
/// tests and anything else without hopping to the main actor.
nonisolated enum TerminalFontCatalog {
    /// Font families this device can render that suit a terminal, sorted for a
    /// picker. Empty is a valid (if unlikely) answer: the sheet then offers
    /// only the emulator's default.
    static func families() -> [String] {
        UIFont.familyNames
            .filter(isMonospaced(family:))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Whether CoreText knows this family at all.
    static func isAvailable(family: String) -> Bool {
        !UIFont.fontNames(forFamilyName: family).isEmpty || UIFont(name: family, size: 12) != nil
    }

    /// Whether any face of this family is monospaced.
    static func isMonospaced(family: String) -> Bool {
        UIFont.fontNames(forFamilyName: family).contains { name in
            UIFont(name: name, size: 12)?.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true
        }
    }

    /// A font to draw a preview in.
    ///
    /// Falls back to the system monospaced font so a row always renders in
    /// *something* monospaced; that also keeps the sheet usable if a family
    /// disappears in a later OS (the stored name would then simply stop
    /// matching a row).
    static func font(family: String?, size: CGFloat) -> UIFont {
        if let family {
            var candidates = UIFont.fontNames(forFamilyName: family)
            candidates.append(family)
            for name in candidates {
                if let font = UIFont(name: name, size: size) { return font }
            }
        }
        return UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}
