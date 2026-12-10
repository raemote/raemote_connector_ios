import Foundation

/// The terminal font choice, persisted in `UserDefaults`.
///
/// One setting for every SSH session rather than one per server: font size is a
/// reading comfort and does not depend on which machine the shell runs on, so
/// the same person wanting 16 pt on a phone wants it everywhere.
///
/// Nothing is stored for a default. Saving ``TerminalFontSettings/default``
/// *removes* the keys instead of writing zeros, so "never chosen" stays
/// distinguishable from "chosen and happens to look like the default" — the
/// emulator's own default then remains whatever it is.
enum TerminalFontStore {
    static let familyKey = "terminalFontFamily"
    static let sizeKey = "terminalFontSize"

    /// The saved choice, or `.default` when nothing has been saved.
    static var settings: TerminalFontSettings {
        get { load(from: .standard) }
        set { save(newValue, to: .standard) }
    }

    static func load(from defaults: UserDefaults) -> TerminalFontSettings {
        let storedFamily = defaults.string(forKey: familyKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // `float(forKey:)` reports 0 for a missing key, so the object is read
        // instead: a wrong type (or nothing at all) means "no size chosen".
        let storedSize = defaults.object(forKey: sizeKey) as? NSNumber
        return TerminalFontSettings(
            family: (storedFamily?.isEmpty == false) ? storedFamily : nil,
            size: storedSize.map { TerminalFontSettings.clamping($0.floatValue) }
        )
    }

    static func save(_ settings: TerminalFontSettings, to defaults: UserDefaults) {
        let family = settings.family?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let family, !family.isEmpty {
            defaults.set(family, forKey: familyKey)
        } else {
            defaults.removeObject(forKey: familyKey)
        }
        if let size = settings.size {
            defaults.set(size, forKey: sizeKey)
        } else {
            defaults.removeObject(forKey: sizeKey)
        }
    }
}
