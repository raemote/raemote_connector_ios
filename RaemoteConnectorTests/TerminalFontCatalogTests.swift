import Testing
import UIKit
@testable import Raemote_Connector

/// The picker may only offer fonts the device can actually render, and only
/// monospaced ones — a proportional font would put the terminal's grid out of
/// step, so it is not a cosmetic choice.
struct TerminalFontCatalogTests {
    @Test func everyOfferedFamilyIsResolvableAndMonospaced() {
        let families = TerminalFontCatalog.families()
        print("TerminalFontCatalog families: \(families)")
        for family in families {
            #expect(TerminalFontCatalog.isAvailable(family: family), "\(family) was offered but cannot be resolved")
            #expect(TerminalFontCatalog.isMonospaced(family: family), "\(family) was offered but is not monospaced")
        }
    }

    @Test func theListIsSortedForAPicker() {
        let families = TerminalFontCatalog.families()
        #expect(families == families.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    @Test func aProportionalFamilyIsNeverOffered() {
        // Helvetica exists on every iOS build; if it ever did not, there is
        // nothing to prove and the row is skipped rather than failed.
        guard TerminalFontCatalog.isAvailable(family: "Helvetica") else { return }
        #expect(!TerminalFontCatalog.isMonospaced(family: "Helvetica"))
        #expect(!TerminalFontCatalog.families().contains("Helvetica"))
    }

    @Test func aPreviewAlwaysRendersInAMonospacedFont() {
        let fallback = TerminalFontCatalog.font(family: nil, size: 17)
        #expect(fallback.pointSize == 17)
        #expect(fallback.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
    }

    @Test func aKnownFamilyPreviewsInItself() {
        guard TerminalFontCatalog.isAvailable(family: "Menlo") else { return }
        let font = TerminalFontCatalog.font(family: "Menlo", size: 17)
        #expect(font.familyName == "Menlo")
        #expect(font.pointSize == 17)
    }

    @Test func anUnknownFamilyFallsBackInsteadOfVanishing() {
        let font = TerminalFontCatalog.font(family: "Nonexistent Terminal Font", size: 15)
        #expect(font.pointSize == 15)
        #expect(font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
    }
}
