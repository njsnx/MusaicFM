import Foundation
import Testing
@testable import MusaicCore

struct ArtworkSettingsTests {
    @Test(arguments: ArtworkSource.allCases)
    func legacyModeValuesRemainStable(_ mode: ArtworkSource) throws {
        #expect(ArtworkSource(rawValue: mode.rawValue) == mode)
        #expect(try JSONDecoder().decode(ArtworkSource.self, from: JSONEncoder().encode(mode)) == mode)
        let settings = ArtworkSettings(mode: mode)
        #expect(settings.mode == (mode.isSupported ? mode : .lastfmUser))
    }

    @Test func sourceServicesAreExplicit() {
        #expect(ArtworkSource.allCases.map(\.rawValue) == Array(0...11))
        #expect(ArtworkSource.supportedCases.count == 11)
        #expect(!ArtworkSource.supportedCases.contains(.spotifyArtists))
        #expect(ArtworkSource.lastfmTag.service == .lastfm)
        #expect(ArtworkSource.spotifyLikedSongs.service == .spotify)
        #expect(ArtworkSource.appleMusicRecentlyPlayed.service == .appleMusic)
    }

    @Test func newSettingsPreserveInstalledDefaults() {
        let settings = ArtworkSettings()
        #expect(settings.mode == .lastfmUser)
        #expect(settings.rows == 4)
        #expect(settings.delays == 5)
        #expect(settings.artworkChangesMinimum == 5)
        #expect(settings.artworkChangesMaximum == 10)
        #expect(settings.artworkTransitionStyles.rawValue == 63)
        #expect(settings.lastfmWeekly == 0)
        #expect(settings.lastfmUser == "obrhoff")
        #expect(settings.lastfmTag == "HipHop")
        #expect(settings.appleMusicLimit == 5000)
    }

    @Test(arguments: [Int.min, -1, 0, 1, 2, 4, 6, 8, 50, Int.max])
    func numericSettingsClampAtInstalledBounds(_ value: Int) {
        let settings = ArtworkSettings(rows: value, delays: value,
            artworkChangesMinimum: value, artworkChangesMaximum: value,
            lastfmWeekly: value, appleMusicLimit: value)
        #expect((2...8).contains(settings.rows))
        #expect((1...6).contains(settings.delays))
        #expect((1...50).contains(settings.artworkChangesMinimum))
        #expect(settings.artworkChangesMaximum >= settings.artworkChangesMinimum)
        #expect(settings.artworkChangesMaximum <= 50)
        #expect((0...5).contains(settings.lastfmWeekly))
        #expect((1...5000).contains(settings.appleMusicLimit))
    }

    @Test func reversedChangeRangeRaisesMaximumToMinimum() {
        let settings = ArtworkSettings(artworkChangesMinimum: 25, artworkChangesMaximum: 4)
        #expect(settings.artworkChangesMinimum == 25)
        #expect(settings.artworkChangesMaximum == 25)
    }

    @Test(arguments: [0, 64, 65, -1, 2, 63])
    func transitionsKeepOnlyKnownBitsAndRecoverEmptySelection(_ raw: Int) {
        let actual = ArtworkSettings(artworkTransitionStyles: ArtworkTransitions(rawValue: raw)).artworkTransitionStyles.rawValue
        #expect(actual == (raw & 63 == 0 ? 63 : raw & 63))
    }

    @Test func identifiersMatchInstalledSourceCacheKeys() {
        var settings = ArtworkSettings(lastfmWeekly: 3, lastfmUser: "a:b", lastfmTag: "Jazz",
            appleMusicPlaylistID: "playlist", appleMusicLibraryID: "library", appleMusicLimit: 200)
        #expect(settings.selectedSourceIdentifier == "lastfm:user:a:b:3")
        settings.mode = .lastfmTag
        #expect(settings.selectedSourceIdentifier == "lastfm:tag:Jazz")
        settings.mode = .spotifyAlbums
        #expect(settings.selectedSourceIdentifier == "spotify:2")
        settings.mode = .spotifyLikedSongs
        #expect(settings.selectedSourceIdentifier == "spotify:4")
        settings.mode = .appleMusicPlaylist
        #expect(settings.selectedSourceIdentifier == "applemusic:v1:9:library:playlist:200")
        settings.mode = .appleMusicRecentlyPlayed
        #expect(settings.selectedSourceIdentifier == "applemusic:v1:11:library::200")
        let original = settings.selectedSourceIdentifier
        settings.rows = 7
        settings.delays = 2
        settings.appleMusicPlaylistID = "unselected-playlist"
        #expect(settings.selectedSourceIdentifier == original)
        settings.appleMusicLibraryID = "different-library"
        #expect(settings.selectedSourceIdentifier != original)
    }

    @Test func oversizedIdentifiersAreClearedAndUserFieldsAreBounded() {
        let settings = ArtworkSettings(lastfmUser: String(repeating: "x", count: 256),
            lastfmTag: String(repeating: "😀", count: 200),
            appleMusicPlaylistID: String(repeating: "x", count: 256),
            appleMusicPlaylistName: String(repeating: "x", count: 1025),
            appleMusicLibraryID: String(repeating: "x", count: 257))
        #expect(settings.lastfmUser.count == 255)
        #expect(settings.lastfmTag.utf16.count <= 255)
        #expect(!settings.lastfmTag.contains("�"))
        #expect(settings.appleMusicPlaylistID.isEmpty)
        #expect(settings.appleMusicPlaylistName.isEmpty)
        #expect(settings.appleMusicLibraryID.isEmpty)
    }

    @Test func decodingMissingFieldsUsesDefaultsAndUnknownModeRecovers() throws {
        #expect(try JSONDecoder().decode(ArtworkSettings.self, from: Data("{}".utf8)) == ArtworkSettings())
        let invalid = Data(#"{"mode": 999,"rows": -10,"delays": 900,"artworkChangesMinimum":30,"artworkChangesMaximum":5,"artworkTransitionStyles":64}"#.utf8)
        let settings = try JSONDecoder().decode(ArtworkSettings.self, from: invalid)
        #expect(settings.mode == .lastfmUser)
        #expect(settings.rows == 2)
        #expect(settings.delays == 6)
        #expect(settings.artworkChangesMinimum == 30 && settings.artworkChangesMaximum == 30)
        #expect(settings.artworkTransitionStyles == .all)
    }

    @Test func malformedTypesAreRejectedRatherThanSilentlyApplied() {
        let invalid = Data(#"{"rows":"many"}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(ArtworkSettings.self, from: invalid) }
    }

    @Test func credentialFreeModelsRoundTripWithoutCredentialKeys() throws {
        let settings = ArtworkSettings(mode: .appleMusicPlaylist, artworkTransitionStyles: [.flip, .slideUp],
            appleMusicPlaylistID: "playlist", appleMusicLibraryID: "library")
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(ArtworkSettings.self, from: data) == settings)
        let keys = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        #expect(!keys.contains { $0.localizedCaseInsensitiveContains("token") || $0.localizedCaseInsensitiveContains("credential") || $0.localizedCaseInsensitiveContains("secret") })
    }
}
