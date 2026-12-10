import GhosttyTerminal
import Testing
@testable import Raemote_Connector

/// A font choice is a pair of optionals, and the optionals are the whole point:
/// "nothing chosen" must stay distinguishable from "chosen to look like the
/// default", or the emulator's own default stops being the default.
struct TerminalFontSettingsTests {
    @Test func theDefaultIsEmpty() {
        let settings = TerminalFontSettings.default
        #expect(settings.isDefault)
        #expect(settings.family == nil)
        #expect(settings.size == nil)
        // Nothing to send: an empty configuration leaves the emulator alone.
        #expect(settings.configuration() == TerminalConfiguration())
    }

    @Test func aSizeBecomesAFontSizeCommand() {
        let settings = TerminalFontSettings.default.settingSize(16)
        #expect(settings.size == 16)
        #expect(!settings.isDefault)
        // The stored size is an iOS point size; the wire value is smaller
        // because the emulator reads it as a CSS point (96 dpi vs 72 dpi). See
        // `TerminalFontSettings.emulatorScale`, and
        // `TerminalFontRenderingTests` for the measurement that pins it.
        let expected = TerminalConfiguration { $0.withFontSize(16 * TerminalFontSettings.emulatorScale) }
        #expect(settings.configuration() == expected)
    }

    @Test func aFamilyBecomesAFontFamilyCommand() {
        let settings = TerminalFontSettings.default.settingFamily("SF Mono")
        #expect(settings.family == "SF Mono")
        let expected = TerminalConfiguration { $0.withFontFamily("SF Mono") }
        #expect(settings.configuration() == expected)
    }

    @Test func familyAndSizeBothRender() {
        let settings = TerminalFontSettings(family: "Menlo", size: 12)
        let expected = TerminalConfiguration {
            $0.withFontFamily("Menlo")
            $0.withFontSize(12 * TerminalFontSettings.emulatorScale)
        }
        #expect(settings.configuration() == expected)
    }

    @Test func sizesAreClampedToTheOfferedRange() {
        #expect(TerminalFontSettings.default.settingSize(1).size == TerminalFontSettings.sizeRange.lowerBound)
        #expect(TerminalFontSettings.default.settingSize(400).size == TerminalFontSettings.sizeRange.upperBound)
        #expect(TerminalFontSettings.clamping(4) == 8)
        #expect(TerminalFontSettings.clamping(9999) == 32)
    }

    @Test func clearingSizeAndFamilyGoesBackToTheDefault() {
        let custom = TerminalFontSettings(family: "Menlo", size: 16)
        #expect(custom.settingSize(nil).configuration() == TerminalConfiguration { $0.withFontFamily("Menlo") })
        #expect(
            custom.settingFamily(nil).configuration()
                == TerminalConfiguration { $0.withFontSize(16 * TerminalFontSettings.emulatorScale) }
        )
        #expect(custom.settingFamily(nil).settingSize(nil) == .default)
    }

    @Test func aBlankFamilyIsNoFamily() {
        #expect(TerminalFontSettings.default.settingFamily("").family == nil)
        #expect(TerminalFontSettings.default.settingFamily("   ").family == nil)
        #expect(TerminalFontSettings.default.settingFamily("  Menlo ").family == "Menlo")
    }

    /// The conversion is a constant, and this is the arithmetic behind it: the
    /// emulator draws `N` as `N × 96/72` iOS points, so 13 pt came out as a
    /// 10.33 × 20.33 pt cell (Menlo's own 7.83 pt advance × 4/3) and 26 pt as
    /// 21 × 40.33 pt — the same 4/3 at twice the size.
    @Test func theEmulatorScaleIsSeventyTwoOverNinetySix() {
        #expect(TerminalFontSettings.emulatorScale == 0.75)
        #expect(TerminalFontSettings(family: nil, size: 13).configuration()
            == TerminalConfiguration { $0.withFontSize(9.75) })
        #expect(TerminalFontSettings(family: nil, size: 26).configuration()
            == TerminalConfiguration { $0.withFontSize(19.5) })
    }

    @Test func theEffectiveSizeIsTheFallbackUntilOneIsChosen() {
        #expect(TerminalFontSettings.default.effectiveSize == TerminalFontSettings.fallbackSize)
        #expect(TerminalFontSettings.default.settingSize(20).effectiveSize == 20)
    }
}
