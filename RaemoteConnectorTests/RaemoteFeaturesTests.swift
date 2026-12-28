import Testing
@testable import Raemote_Connector

/// The build-time switch that hides the subscription surface before launch.
struct RaemoteFeaturesTests {
    @Test func proFlagFailsClosedWhenMissingOrUnexpanded() {
        #expect(!RaemoteFeatures.boolValue(nil))
        #expect(!RaemoteFeatures.boolValue(""))
        #expect(!RaemoteFeatures.boolValue("$(RAEMOTE_PRO_ENABLED)"))
        #expect(!RaemoteFeatures.boolValue("NO"))
        #expect(!RaemoteFeatures.boolValue("false"))
        #expect(!RaemoteFeatures.boolValue("0"))
    }

    @Test func proFlagAcceptsTheXcconfigTrueSpellings() {
        #expect(RaemoteFeatures.boolValue("YES"))
        #expect(RaemoteFeatures.boolValue("yes"))
        #expect(RaemoteFeatures.boolValue(" true "))
        #expect(RaemoteFeatures.boolValue("1"))
    }
}
