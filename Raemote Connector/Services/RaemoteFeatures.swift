import Foundation

/// Build-time feature switches that let the app ship with a completed feature
/// hidden until launch day. Values come from Info.plist, expanded from
/// `Config/Shared.xcconfig` and overridable per machine in `Local.xcconfig`.
nonisolated enum RaemoteFeatures {
    /// Master switch for the Raemote Pro subscription UI. Off by default: the
    /// Pro screen/entries stay hidden and the app talks only about the current
    /// notification quota, never Free/Pro tiers.
    static var proEnabled: Bool {
        let raw = Bundle.main.object(forInfoDictionaryKey: "RaemoteProEnabled") as? String
        return boolValue(raw)
    }

    /// Accepts the xcconfig spellings (`YES`/`NO`, `true`/`false`, `1`/`0`).
    /// Anything missing, empty, or still an unexpanded `$(…)` placeholder
    /// fails closed so a misconfigured build does not leak an unreleased feature.
    static func boolValue(_ raw: String?) -> Bool {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value == "yes" || value == "true" || value == "1"
    }
}
