import Testing
@testable import AppCore

@Test func searchHintsPreferUnusedLabelsPerKey() {
    let rows: [[String?]] = [
        ["action", "riding", "motorcycle"],
        ["place", "Tawang", "motorcycle"],
        ["place", "Tawang", "monastery"],
        ["sound", "", "boat_water_vehicle"],
    ]
    let hints = Set(AppModel.pickSearchHints(rows))
    #expect(hints == ["riding motorcycle", "monastery Tawang", "boat water vehicle"])
}
