import Foundation

public enum MusicService: String, CaseIterable, Codable, Sendable {
    case lastfm
    case spotify
    case appleMusic
}

/// The raw values are the installed application's PreferencesMode values.
/// Keep these stable when adding sources so existing snapshots remain readable.
public enum ArtworkSource: Int, CaseIterable, Codable, Sendable {
    case lastfmUser = 0
    case lastfmTag = 1
    case spotifyAlbums = 2
    case spotifyNewReleases = 3
    case spotifyLikedSongs = 4
    case spotifyArtists = 5
    case appleMusicLibrary = 6
    case appleMusicFavouriteAlbums = 7
    case appleMusicFavouriteSongs = 8
    case appleMusicPlaylist = 9
    case appleMusicRecentlyAdded = 10
    case appleMusicRecentlyPlayed = 11

    /// Value 5 was reserved by the original app but never implemented.
    public var isSupported: Bool { self != .spotifyArtists }

    public static var supportedCases: [ArtworkSource] { allCases.filter(\.isSupported) }

    public var service: MusicService {
        switch self {
        case .lastfmUser, .lastfmTag: .lastfm
        case .spotifyAlbums, .spotifyNewReleases, .spotifyLikedSongs, .spotifyArtists: .spotify
        case .appleMusicLibrary, .appleMusicFavouriteAlbums, .appleMusicFavouriteSongs,
             .appleMusicPlaylist, .appleMusicRecentlyAdded, .appleMusicRecentlyPlayed: .appleMusic
        }
    }
}

public struct ArtworkTransitions: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let fade = Self(rawValue: 1)
    public static let flip = Self(rawValue: 2)
    public static let slideLeft = Self(rawValue: 4)
    public static let slideRight = Self(rawValue: 8)
    public static let slideUp = Self(rawValue: 16)
    public static let slideDown = Self(rawValue: 32)
    public static let all: Self = [.fade, .flip, .slideLeft, .slideRight, .slideUp, .slideDown]

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(Int.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Editable, credential-free values. The Objective-C adapter continues to own
/// Keychain access, legacy archives and the atomically published saver snapshot.
public struct ArtworkSettings: Codable, Equatable, Sendable {
    public var mode: ArtworkSource
    public var rows: Int
    public var delays: Int
    public var artworkChangesMinimum: Int
    public var artworkChangesMaximum: Int
    public var artworkTransitionStyles: ArtworkTransitions
    public var lastfmWeekly: Int
    public var lastfmUser: String
    public var lastfmTag: String
    public var appleMusicPlaylistID: String
    public var appleMusicPlaylistName: String
    public var appleMusicLibraryID: String
    public var appleMusicLimit: Int

    public init(
        mode: ArtworkSource = .lastfmUser,
        rows: Int = 4,
        delays: Int = 5,
        artworkChangesMinimum: Int = 5,
        artworkChangesMaximum: Int = 10,
        artworkTransitionStyles: ArtworkTransitions = .all,
        lastfmWeekly: Int = 0,
        lastfmUser: String = "obrhoff",
        lastfmTag: String = "HipHop",
        appleMusicPlaylistID: String = "",
        appleMusicPlaylistName: String = "",
        appleMusicLibraryID: String = "",
        appleMusicLimit: Int = 5000
    ) {
        self.mode = mode
        self.rows = rows
        self.delays = delays
        self.artworkChangesMinimum = artworkChangesMinimum
        self.artworkChangesMaximum = artworkChangesMaximum
        self.artworkTransitionStyles = artworkTransitionStyles
        self.lastfmWeekly = lastfmWeekly
        self.lastfmUser = lastfmUser
        self.lastfmTag = lastfmTag
        self.appleMusicPlaylistID = appleMusicPlaylistID
        self.appleMusicPlaylistName = appleMusicPlaylistName
        self.appleMusicLibraryID = appleMusicLibraryID
        self.appleMusicLimit = appleMusicLimit
        validate()
    }

    public mutating func validate() {
        rows = min(8, max(2, rows))
        delays = min(6, max(1, delays))
        artworkChangesMinimum = min(50, max(1, artworkChangesMinimum))
        artworkChangesMaximum = max(artworkChangesMinimum, min(50, max(1, artworkChangesMaximum)))
        artworkTransitionStyles.formIntersection(.all)
        if artworkTransitionStyles.isEmpty { artworkTransitionStyles = .all }
        if !mode.isSupported { mode = .lastfmUser }
        lastfmWeekly = min(5, max(0, lastfmWeekly))
        appleMusicLimit = min(5000, max(1, appleMusicLimit))
        if appleMusicPlaylistID.utf16.count > 255 { appleMusicPlaylistID = "" }
        if appleMusicPlaylistName.utf16.count > 1024 { appleMusicPlaylistName = "" }
        if appleMusicLibraryID.utf16.count > 256 { appleMusicLibraryID = "" }
        lastfmUser = Self.prefix(lastfmUser, utf16Limit: 255)
        lastfmTag = Self.prefix(lastfmTag, utf16Limit: 255)
    }

    public var validated: Self {
        var result = self
        result.validate()
        return result
    }

    /// This identifier deliberately matches Preferences.selectedSourceIdentifier.
    /// In particular, non-playlist Music sources exclude the playlist selection.
    public var selectedSourceIdentifier: String {
        switch mode {
        case .lastfmUser: "lastfm:user:\(lastfmUser):\(lastfmWeekly)"
        case .lastfmTag: "lastfm:tag:\(lastfmTag)"
        case .spotifyAlbums, .spotifyNewReleases, .spotifyLikedSongs, .spotifyArtists:
            "spotify:\(mode.rawValue)"
        default:
            "applemusic:v1:\(mode.rawValue):\(appleMusicLibraryID):\(mode == .appleMusicPlaylist ? appleMusicPlaylistID : ""):\(appleMusicLimit)"
        }
    }

    private static func prefix(_ value: String, utf16Limit: Int) -> String {
        guard value.utf16.count > utf16Limit else { return value }
        var result = ""
        var units = 0
        for scalar in value.unicodeScalars {
            let count = scalar.utf16.count
            guard units + count <= utf16Limit else { break }
            result.unicodeScalars.append(scalar)
            units += count
        }
        return result
    }

    private enum CodingKeys: String, CodingKey {
        case mode, rows, delays, artworkChangesMinimum, artworkChangesMaximum, artworkTransitionStyles
        case lastfmWeekly, lastfmUser, lastfmTag, appleMusicPlaylistID, appleMusicPlaylistName
        case appleMusicLibraryID, appleMusicLimit
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            mode: ArtworkSource(rawValue: try values.decodeIfPresent(Int.self, forKey: .mode) ?? 0) ?? .lastfmUser,
            rows: try values.decodeIfPresent(Int.self, forKey: .rows) ?? 4,
            delays: try values.decodeIfPresent(Int.self, forKey: .delays) ?? 5,
            artworkChangesMinimum: try values.decodeIfPresent(Int.self, forKey: .artworkChangesMinimum) ?? 5,
            artworkChangesMaximum: try values.decodeIfPresent(Int.self, forKey: .artworkChangesMaximum) ?? 10,
            artworkTransitionStyles: try values.decodeIfPresent(ArtworkTransitions.self, forKey: .artworkTransitionStyles) ?? .all,
            lastfmWeekly: try values.decodeIfPresent(Int.self, forKey: .lastfmWeekly) ?? 0,
            lastfmUser: try values.decodeIfPresent(String.self, forKey: .lastfmUser) ?? "obrhoff",
            lastfmTag: try values.decodeIfPresent(String.self, forKey: .lastfmTag) ?? "HipHop",
            appleMusicPlaylistID: try values.decodeIfPresent(String.self, forKey: .appleMusicPlaylistID) ?? "",
            appleMusicPlaylistName: try values.decodeIfPresent(String.self, forKey: .appleMusicPlaylistName) ?? "",
            appleMusicLibraryID: try values.decodeIfPresent(String.self, forKey: .appleMusicLibraryID) ?? "",
            appleMusicLimit: try values.decodeIfPresent(Int.self, forKey: .appleMusicLimit) ?? 5000
        )
    }
}
