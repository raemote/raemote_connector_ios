import Foundation
import Testing
@testable import Raemote_Connector

struct TerminalFontStoreTests {
    private func freshDefaults() -> UserDefaults {
        let suite = "TerminalFontStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func nothingStoredIsTheDefault() {
        #expect(TerminalFontStore.load(from: freshDefaults()) == .default)
    }

    @Test func aChoiceSurvivesARoundTrip() {
        let defaults = freshDefaults()
        let settings = TerminalFontSettings(family: "Menlo", size: 18)
        TerminalFontStore.save(settings, to: defaults)
        #expect(TerminalFontStore.load(from: defaults) == settings)
    }

    @Test func sizeOnlyAndFamilyOnlySurviveWithoutInventingTheOther() {
        let defaults = freshDefaults()

        TerminalFontStore.save(TerminalFontSettings.default.settingSize(15), to: defaults)
        #expect(TerminalFontStore.load(from: defaults) == TerminalFontSettings(family: nil, size: 15))

        TerminalFontStore.save(TerminalFontSettings.default.settingFamily("Menlo"), to: defaults)
        #expect(TerminalFontStore.load(from: defaults) == TerminalFontSettings(family: "Menlo", size: nil))
    }

    @Test func savingTheDefaultRemovesBothKeys() {
        let defaults = freshDefaults()
        TerminalFontStore.save(TerminalFontSettings(family: "Menlo", size: 18), to: defaults)
        TerminalFontStore.save(.default, to: defaults)

        // Removed, not zeroed: "never chosen" must not look like "chosen".
        #expect(defaults.object(forKey: TerminalFontStore.familyKey) == nil)
        #expect(defaults.object(forKey: TerminalFontStore.sizeKey) == nil)
        #expect(TerminalFontStore.load(from: defaults) == .default)
    }

    @Test func aStoredSizeOutsideTheRangeIsClampedOnRead() {
        let defaults = freshDefaults()
        defaults.set(400.0, forKey: TerminalFontStore.sizeKey)
        #expect(TerminalFontStore.load(from: defaults).size == TerminalFontSettings.sizeRange.upperBound)
    }

    @Test func garbageInStorageIsNoChoiceAtAll() {
        let defaults = freshDefaults()
        defaults.set("sixteen", forKey: TerminalFontStore.sizeKey)
        defaults.set("   ", forKey: TerminalFontStore.familyKey)
        #expect(TerminalFontStore.load(from: defaults) == .default)
    }
}
