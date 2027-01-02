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

    func testThreeSlidersStandForTheTen() {
        var sound = SoundSettings()
        sound.set(.bass, to: 6)
        XCTAssertEqual(sound.bands, [6, 6, 6, 6, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(sound.gain(of: .bass), 6)
        XCTAssertEqual(sound.gain(of: .treble), 0)
        XCTAssertEqual(SoundSettings.Part.allCases.flatMap { Array($0.bands) }, Array(0..<10), "Every band belongs to one slider")
    }

    func testWhenASongMakesWay() {
        XCTAssertEqual(Handover.at(100, duration: 200, early: 6), .stay)
        XCTAssertEqual(Handover.at(160, duration: 200, early: 6), .getReady)
        XCTAssertEqual(Handover.at(194, duration: 200, early: 6), .go)
        XCTAssertEqual(Handover.at(199, duration: 200, early: 0), .stay, "Off means the song plays to its end")
        XCTAssertEqual(Handover.at(38, duration: 40, early: 6), .stay, "Short songs are left whole")
    }

    func testLeavingWhereTheUserSaid() {
        XCTAssertEqual(Handover.at(70, duration: 200, early: 10, leaveAt: 90), .getReady)
        XCTAssertEqual(Handover.at(90, duration: 200, early: 10, leaveAt: 90), .go)
        XCTAssertEqual(Handover.at(120, duration: 200, early: 10, leaveAt: 90), .stay, "After a jump past it the song plays on")
        XCTAssertEqual(Handover.at(191, duration: 200, early: 10, leaveAt: 90), .go)
        XCTAssertEqual(Handover.at(191, duration: 200, early: 10, leaveAt: 199), .go, "There has to be room for the overlap")
    }

    func testMixesAndCommentsAreSaved() throws {
        var data = Snapshot()
        data.songs = ["a": Song(id: "a", title: "A", artist: ""), "b": Song(id: "b", title: "B", artist: ""), "c": Song(id: "c", title: "C", artist: ""), "d": Song(id: "d", title: "D", artist: "")]
        data.songMixes[SongMix.key("a", "b")] = SongMix(style: .bass, seconds: 14, leaveAt: 100, startAt: 12, matchesBeat: false)
        data.comments["c"] = [SongComment(at: 61, text: "Here")]
        let back = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(data))
        XCTAssertEqual(back.songMixes, data.songMixes)
        XCTAssertEqual(back.comments["c"]?.first?.text, "Here")
        XCTAssertEqual(Set(back.withoutStrays().songs.keys), ["a", "b", "c"])
    }

    func testDamagedMixIsTidied() throws {
        let mix = try JSONDecoder().decode(SongMix.self, from: Data(#"{"style":"??","seconds":900}"#.utf8))
        XCTAssertEqual(mix.style, .auto)
        XCTAssertEqual(mix.seconds, SongMix.lengths.upperBound)
        XCTAssertTrue(mix.matchesBeat)
    }

    func testTheCommentForThisMoment() {
        let all = [SongComment(at: 10, text: "one"), SongComment(at: 13, text: "two")]
        XCTAssertNil(SongComment.current(all, at: 9))
        XCTAssertEqual(SongComment.current(all, at: 11)?.text, "one")
        XCTAssertEqual(SongComment.current(all, at: 14)?.text, "two")
        XCTAssertNil(SongComment.current(all, at: 18))
    }

    func testSoundCloudSongs() async throws {
        let id = SoundCloud.id(264023874)
        var song = Song(id: id, title: "Alone", artist: "Marshmello")
        XCTAssertTrue(song.isOnSoundCloud)
        XCTAssertEqual(song.videoID, id)
        XCTAssertNil(song.thumbnail, "YouTube has no picture for it")
        XCTAssertEqual(song.watchURL.host(), "w.soundcloud.com")
        song.soundCloud = id
        XCTAssertEqual(try JSONDecoder().decode(Song.self, from: JSONEncoder().encode(song)).soundCloud, id)
        XCTAssertFalse(SoundCloud.isSong("J2X5mJ3HDYE"))

        // Chosen before and cleared since: it comes back without asking YouTube.
        let track = ImportedTrack(title: "Alone", artist: "Marshmello", duration: 273, soundCloud: id)
        let row = try await ImportService().match(ImportRow(track: track, kept: id), library: [])
        XCTAssertEqual(row.chosen?.id, id)
        XCTAssertEqual(row.state, .matched)
    }

    func testOwnEqualizerSurvivesPresets() throws {
        var sound = SoundSettings()
        sound.isEqualizerOn = true
        sound.set(0, to: 7)
        sound.set(9, to: -3)
        let own = sound.bands
        sound.bands = SoundSettings.presets[1].bands
        XCTAssertEqual(sound.custom, own)
        let saved = try JSONDecoder().decode(SoundSettings.self, from: JSONEncoder().encode(sound))
        XCTAssertEqual(saved, sound)
        // Settings from before there was a custom equalizer.
        XCTAssertNil(try JSONDecoder().decode(SoundSettings.self, from: Data(#"{"isEqualizerOn":true}"#.utf8)).custom)
    }
}
