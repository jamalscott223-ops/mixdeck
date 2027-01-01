import XCTest
@testable import Mixdeck

final class SoundTests: XCTestCase {
    func testStartsOffAndFlat() {
        let sound = SoundSettings()
        XCTAssertFalse(sound.isOn)
        XCTAssertEqual(sound.active, SoundSettings.flat)
        XCTAssertEqual(sound.presetName, "Flat")
    }

    func testEveryPresetFits() {
        XCTAssertEqual(Set(SoundSettings.presets.map(\.name)).count, SoundSettings.presets.count)
        for preset in SoundSettings.presets { XCTAssertEqual(SoundSettings.tidy(preset.bands), preset.bands, preset.name) }
    }

    func testOffKeepsTheBandsButDoesNotUseThem() {
        var sound = SoundSettings()
        sound.bands = SoundSettings.presets[1].bands
        XCTAssertEqual(sound.active, SoundSettings.flat)
        XCTAssertEqual(sound.headroom, 0)
        sound.isEqualizerOn = true
        XCTAssertEqual(sound.active, sound.bands)
        XCTAssertEqual(sound.headroom, -6)
        XCTAssertEqual(sound.presetName, "Bass Boost")
    }

    func testDamagedSettingsAreTidied() throws {
        let odd = #"{"bands":[99,1],"crossfade":500,"saved":[{"name":"Mine","bands":[50,0,0,0,0,0,0,0,0,-50]}]}"#
        let sound = try JSONDecoder().decode(SoundSettings.self, from: Data(odd.utf8))
        XCTAssertEqual(sound.bands, SoundSettings.flat)
        XCTAssertEqual(sound.crossfade, SoundSettings.longest)
        XCTAssertEqual(sound.saved.first?.bands.first, 12)
        XCTAssertEqual(sound.saved.first?.bands.last, -12)
    }

    func testSavingPresets() throws {
        var sound = SoundSettings()
        sound.bands[0] = 7
        XCTAssertEqual(sound.presetName, "Custom")
        sound.save(as: " Car ")
        XCTAssertEqual(sound.presetName, "Car")
        sound.bands[0] = 8
        sound.save(as: "car")
        XCTAssertEqual(sound.saved.count, 1)
        sound.save(as: "Rock")
        sound.save(as: "  ")
        XCTAssertEqual(sound.saved.count, 1)
        XCTAssertEqual(try JSONDecoder().decode(SoundSettings.self, from: JSONEncoder().encode(sound)), sound)
    }

    func testWhenASongMakesWay() {
        XCTAssertEqual(Handover.at(left: 30, duration: 200, early: 6), .stay)
        XCTAssertEqual(Handover.at(left: 15, duration: 200, early: 6), .getReady)
        XCTAssertEqual(Handover.at(left: 6, duration: 200, early: 6), .go)
        XCTAssertEqual(Handover.at(left: 1, duration: 200, early: 0), .stay, "Off means the song plays to its end")
        XCTAssertEqual(Handover.at(left: 5, duration: 60, early: 6), .stay, "Short songs are left whole")
    }
}
