import Foundation
import Testing
@testable import AppCore

@Suite struct AppSettingsTests {
    @Test func legacySettingsDefaultsUIVersionToV1() throws {
        let json = #"{"geocodingEnabled":true}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(decoded.uiVersion == .v1)
    }

    @Test func unknownUIVersionFallsBackToV1() throws {
        let json = #"{"uiVersion":"v99"}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(decoded.uiVersion == .v1)
    }

    @Test func uiVersionRoundTripsAndHasLabels() throws {
        var settings = AppSettings()
        settings.uiVersion = .v2
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(decoded.uiVersion == .v2)
        #expect(UIVersion.v1.label == "Classic")
        #expect(UIVersion.v2.label == "Postcard")
    }

    @Test func youAndModelsPanesOnlyShowForPostcard() {
        #expect(SettingsPane.panes(for: .v2) == SettingsPane.allCases)
        #expect(SettingsPane.panes(for: .v1) == SettingsPane.allCases.filter { $0 != .you && $0 != .models })
    }
}
