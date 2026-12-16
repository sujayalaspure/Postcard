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
        #expect(UIVersion.v1.label == "V1 (Classic Map)")
        #expect(UIVersion.v2.label == "V2 (Postcard)")
    }
}
