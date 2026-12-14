import Foundation
import CryptoKit
import Darwin

/// Top-level workspace view mode in the main window.
public enum AppPlayerMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case opticalCD = "opticalCD"
    case digitalLibrary = "digitalLibrary"

    public var id: String { rawValue }

    public var shortTitle: String {
        switch self {
        case .opticalCD: return "CD DECK"
        case .digitalLibrary: return "DIGITAL"
        }
    }
}

/// Distinguishes between on-device local files and remote Navidrome server items.
public enum MediaSourceType: Codable, Hashable, Sendable {
    case local
    case navidrome(serverID: UUID)
}

/// Preferred streaming format when requesting audio from a Navidrome server.
public enum NavidromeStreamFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case raw = "raw"       // Bit-perfect original file (FLAC, ALAC, WAV, MP3, etc.)
    case flac = "flac"     // Lossless FLAC transcode
    case opus = "opus"     // High-efficiency Opus transcode
    case mp3 = "mp3"       // Universal MP3 transcode

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .raw: return "Original (Bit-Perfect Raw)"
        case .flac: return "FLAC (Lossless Transcode)"
        case .opus: return "Opus (High Efficiency)"
        case .mp3: return "MP3 (Universal)"
        }
    }
}

/// Controls whether Navidrome albums use MusicBrainz enrichment or preserve Navidrome server metadata.
public enum NavidromeMetadataSource: String, CaseIterable, Codable, Identifiable, Sendable {
    case musicBrainz = "musicBrainz"
    case navidrome = "navidrome"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .musicBrainz:
            return "MusicBrainz — Replace Metadata & Artwork"
        case .navidrome:
            return "Navidrome — Use Server Metadata & Cover Artwork"
        }
    }

    public var summaryDescription: String {
        switch self {
        case .musicBrainz:
            return "Automatically matches albums on MusicBrainz and Cover Art Archive to replace album info, track titles, front covers, and CD disc scans."
        case .navidrome:
            return "Keeps all album info, track titles, and front cover artwork exactly as tagged on your Navidrome server without overwriting them."
        }
    }
}

/// Persistent UserDefaults keys for Navidrome metadata and caching preferences.
public enum NavidromeMetadataDefaults {
    public static let metadataSourceKey = "com.iDigiPlayer.navidrome.metadataSource"
    public static let downloadDiscArtworkKey = "com.iDigiPlayer.navidrome.downloadDiscArtwork"
    public static let cacheMetadataToDiskKey = "com.iDigiPlayer.navidrome.cacheMetadataToDisk"
}

/// Configuration model for a Navidrome / OpenSubsonic server connection.
public struct NavidromeServerConfig: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var baseURL: URL
    public var username: String
    public var streamFormat: NavidromeStreamFormat
    public var maxBitRateKbps: Int

    public init(
        id: UUID = UUID(),
        name: String,
        baseURL: URL,
        username: String,
        streamFormat: NavidromeStreamFormat = .raw,
        maxBitRateKbps: Int = 0
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.username = username
        self.streamFormat = streamFormat
        self.maxBitRateKbps = maxBitRateKbps
    }
}

/// Server-synced playback statistics and rating metadata for a track or album.
public struct NavidromeMediaStats: Codable, Hashable, Sendable {
    public var playCount: Int
    public var lastPlayed: Date?
    public var userRating: Int
    public var isStarred: Bool

    public init(
        playCount: Int = 0,
        lastPlayed: Date? = nil,
        userRating: Int = 0,
        isStarred: Bool = false
    ) {
        self.playCount = max(0, playCount)
        self.lastPlayed = lastPlayed
        self.userRating = max(0, min(5, userRating))
        self.isStarred = isStarred
    }
}

/// Represents a single digital audio track (either local on-device or hosted on Navidrome).
public struct DigitalTrack: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String
    public let albumArtist: String
    public let albumID: String
    public let artistID: String?
    public let trackNumber: Int
    public let discNumber: Int
    public let year: Int?
    public let genre: String?
    public let duration: TimeInterval
    public let bitrateKbps: Int?
    public let sampleRate: Int?
    public let bitDepth: Int?
    public let channelCount: Int?
    public let fileExtension: String
    public let fileSize: Int64?
    public let coverArtID: String?
    public let localFileURL: URL?
    public let localArtworkURL: URL?
    public let replayGainTrackDB: Double?
    public let replayGainAlbumDB: Double?
    public let musicBrainzID: String?
    public let userRating: Int
    public let playCount: Int
    public let lastPlayed: Date?
    public let isStarred: Bool
    public let addedAt: Date?
    public let source: MediaSourceType

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, album, albumArtist, albumID, artistID
        case trackNumber, discNumber, year, genre, duration
        case bitrateKbps, sampleRate, bitDepth, channelCount
        case fileExtension, fileSize, coverArtID, localFileURL, localArtworkURL
        case replayGainTrackDB, replayGainAlbumDB, musicBrainzID
        case userRating, playCount, lastPlayed, isStarred, addedAt, source
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        album = try c.decode(String.self, forKey: .album)
        albumArtist = try c.decodeIfPresent(String.self, forKey: .albumArtist) ?? artist
        albumID = try c.decode(String.self, forKey: .albumID)
        artistID = try c.decodeIfPresent(String.self, forKey: .artistID)
        trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber) ?? 1
        discNumber = try c.decodeIfPresent(Int.self, forKey: .discNumber) ?? 1
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        genre = try c.decodeIfPresent(String.self, forKey: .genre)
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        bitrateKbps = try c.decodeIfPresent(Int.self, forKey: .bitrateKbps)
        sampleRate = try c.decodeIfPresent(Int.self, forKey: .sampleRate)
        bitDepth = try c.decodeIfPresent(Int.self, forKey: .bitDepth)
        channelCount = try c.decodeIfPresent(Int.self, forKey: .channelCount)
        fileExtension = (try c.decodeIfPresent(String.self, forKey: .fileExtension) ?? "").lowercased()
        fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize)
        coverArtID = try c.decodeIfPresent(String.self, forKey: .coverArtID)
        localFileURL = try c.decodeIfPresent(URL.self, forKey: .localFileURL)
        localArtworkURL = try c.decodeIfPresent(URL.self, forKey: .localArtworkURL)
        replayGainTrackDB = try c.decodeIfPresent(Double.self, forKey: .replayGainTrackDB)
        replayGainAlbumDB = try c.decodeIfPresent(Double.self, forKey: .replayGainAlbumDB)
        musicBrainzID = try c.decodeIfPresent(String.self, forKey: .musicBrainzID)
        userRating = max(0, min(5, try c.decodeIfPresent(Int.self, forKey: .userRating) ?? 0))
        playCount = max(0, try c.decodeIfPresent(Int.self, forKey: .playCount) ?? 0)
        lastPlayed = try c.decodeIfPresent(Date.self, forKey: .lastPlayed)
        isStarred = try c.decodeIfPresent(Bool.self, forKey: .isStarred) ?? false
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt)
        source = try c.decode(MediaSourceType.self, forKey: .source)
    }

    public init(
        id: String,
        title: String,
        artist: String,
        album: String,
        albumArtist: String? = nil,
        albumID: String,
        artistID: String? = nil,
        trackNumber: Int = 1,
        discNumber: Int = 1,
        year: Int? = nil,
        genre: String? = nil,
        duration: TimeInterval,
        bitrateKbps: Int? = nil,
        sampleRate: Int? = nil,
        bitDepth: Int? = nil,
        channelCount: Int? = 2,
        fileExtension: String,
        fileSize: Int64? = nil,
        coverArtID: String? = nil,
        localFileURL: URL? = nil,
        localArtworkURL: URL? = nil,
        replayGainTrackDB: Double? = nil,
        replayGainAlbumDB: Double? = nil,
        musicBrainzID: String? = nil,
        userRating: Int = 0,
        playCount: Int = 0,
        lastPlayed: Date? = nil,
        isStarred: Bool = false,
        addedAt: Date? = nil,
        source: MediaSourceType
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist ?? artist
        self.albumID = albumID
        self.artistID = artistID
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.year = year
        self.genre = genre
        self.duration = duration
        self.bitrateKbps = bitrateKbps
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.channelCount = channelCount
        self.fileExtension = fileExtension.lowercased()
        self.fileSize = fileSize
        self.coverArtID = coverArtID
        self.localFileURL = localFileURL
        self.localArtworkURL = localArtworkURL
        self.replayGainTrackDB = replayGainTrackDB
        self.replayGainAlbumDB = replayGainAlbumDB
        self.musicBrainzID = musicBrainzID
        self.userRating = max(0, min(5, userRating))
        self.playCount = max(0, playCount)
        self.lastPlayed = lastPlayed
        self.isStarred = isStarred
        self.addedAt = addedAt
        self.source = source
    }

    /// Returns a copy with MusicBrainz-resolved metadata layered on top of existing technical/source fields.
    public func applyingMusicBrainzOverlay(
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        albumArtist: String? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        year: Int? = nil,
        genre: String? = nil,
        musicBrainzID: String? = nil,
        sourceOverride: MediaSourceType? = nil
    ) -> DigitalTrack {
        DigitalTrack(
            id: id,
            title: (title?.isEmpty == false) ? title! : self.title,
            artist: (artist?.isEmpty == false) ? artist! : self.artist,
            album: (album?.isEmpty == false) ? album! : self.album,
            albumArtist: (albumArtist?.isEmpty == false) ? albumArtist! : self.albumArtist,
            albumID: albumID,
            artistID: artistID,
            trackNumber: trackNumber ?? self.trackNumber,
            discNumber: discNumber ?? self.discNumber,
            year: year ?? self.year,
            genre: (genre?.isEmpty == false) ? genre! : self.genre,
            duration: duration,
            bitrateKbps: bitrateKbps,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channelCount: channelCount,
            fileExtension: fileExtension,
            fileSize: fileSize,
            coverArtID: coverArtID,
            localFileURL: localFileURL,
            localArtworkURL: localArtworkURL,
            replayGainTrackDB: replayGainTrackDB,
            replayGainAlbumDB: replayGainAlbumDB,
            musicBrainzID: musicBrainzID ?? self.musicBrainzID,
            userRating: userRating,
            playCount: playCount,
            lastPlayed: lastPlayed,
            isStarred: isStarred,
            addedAt: addedAt,
            source: sourceOverride ?? source
        )
    }

    public func withSource(_ newSource: MediaSourceType) -> DigitalTrack {
        applyingMusicBrainzOverlay(sourceOverride: newSource)
    }

    public func withRating(_ newRating: Int) -> DigitalTrack {
        withPlaybackStats(
            playCount: playCount,
            lastPlayed: lastPlayed,
            userRating: max(0, min(5, newRating)),
            isStarred: isStarred
        )
    }

    public func withPlaybackStats(
        playCount: Int,
        lastPlayed: Date?,
        userRating: Int? = nil,
        isStarred: Bool? = nil
    ) -> DigitalTrack {
        DigitalTrack(
            id: id,
            title: title,
            artist: artist,
            album: album,
            albumArtist: albumArtist,
            albumID: albumID,
            artistID: artistID,
            trackNumber: trackNumber,
            discNumber: discNumber,
            year: year,
            genre: genre,
            duration: duration,
            bitrateKbps: bitrateKbps,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channelCount: channelCount,
            fileExtension: fileExtension,
            fileSize: fileSize,
            coverArtID: coverArtID,
            localFileURL: localFileURL,
            localArtworkURL: localArtworkURL,
            replayGainTrackDB: replayGainTrackDB,
            replayGainAlbumDB: replayGainAlbumDB,
            musicBrainzID: musicBrainzID,
            userRating: max(0, min(5, userRating ?? self.userRating)),
            playCount: max(0, playCount),
            lastPlayed: lastPlayed ?? self.lastPlayed,
            isStarred: isStarred ?? self.isStarred,
            addedAt: addedAt,
            source: source
        )
    }

    public func withPlaybackStats(_ stats: NavidromeMediaStats) -> DigitalTrack {
        withPlaybackStats(
            playCount: stats.playCount,
            lastPlayed: stats.lastPlayed,
            userRating: stats.userRating,
            isStarred: stats.isStarred
        )
    }

    public var formattedDuration: String {
        guard duration > 0, duration.isFinite else { return "--:--" }
        let totalSeconds = Int(duration.rounded())
        return String(format: "%02d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    public var audioQualitySummary: String {
        let formatUpper = fileExtension.uppercased()
        if let bd = bitDepth, bd > 0, let sr = sampleRate, sr > 0 {
            let khz = Double(sr) / 1000.0
            let khzStr = (sr % 1000 == 0) ? "\(sr / 1000)" : String(format: "%.1f", khz)
            return "\(bd)-bit / \(khzStr) kHz \(formatUpper)"
        }
        if let sr = sampleRate, sr > 0, let br = bitrateKbps, br > 0 {
            let khz = Double(sr) / 1000.0
            let khzStr = (sr % 1000 == 0) ? "\(sr / 1000)" : String(format: "%.1f", khz)
            return "\(khzStr) kHz · \(br) kbps \(formatUpper)"
        }
        if let br = bitrateKbps, br > 0 {
            return "\(br) kbps \(formatUpper)"
        }
        return formatUpper
    }
}

/// Represents a complete or summary music album.
public struct DigitalAlbum: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let artistID: String?
    public let year: Int?
    public let genre: String?
    public let trackCount: Int
    public let duration: TimeInterval
    public let coverArtID: String?
    public let localArtworkURL: URL?
    public let musicBrainzID: String?
    public let userRating: Int
    public let playCount: Int
    public let lastPlayed: Date?
    public let isStarred: Bool
    public let addedAt: Date?
    public let source: MediaSourceType
    public var tracks: [DigitalTrack]

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, artistID, year, genre
        case trackCount, duration, coverArtID, localArtworkURL, musicBrainzID
        case userRating, playCount, lastPlayed, isStarred, addedAt, source, tracks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        artistID = try c.decodeIfPresent(String.self, forKey: .artistID)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        genre = try c.decodeIfPresent(String.self, forKey: .genre)
        trackCount = try c.decodeIfPresent(Int.self, forKey: .trackCount) ?? 0
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        coverArtID = try c.decodeIfPresent(String.self, forKey: .coverArtID)
        localArtworkURL = try c.decodeIfPresent(URL.self, forKey: .localArtworkURL)
        musicBrainzID = try c.decodeIfPresent(String.self, forKey: .musicBrainzID)
        userRating = max(0, min(5, try c.decodeIfPresent(Int.self, forKey: .userRating) ?? 0))
        playCount = max(0, try c.decodeIfPresent(Int.self, forKey: .playCount) ?? 0)
        lastPlayed = try c.decodeIfPresent(Date.self, forKey: .lastPlayed)
        isStarred = try c.decodeIfPresent(Bool.self, forKey: .isStarred) ?? false
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt)
        source = try c.decode(MediaSourceType.self, forKey: .source)
        tracks = try c.decodeIfPresent([DigitalTrack].self, forKey: .tracks) ?? []
    }

    public init(
        id: String,
        title: String,
        artist: String,
        artistID: String? = nil,
        year: Int? = nil,
        genre: String? = nil,
        trackCount: Int,
        duration: TimeInterval,
        coverArtID: String? = nil,
        localArtworkURL: URL? = nil,
        musicBrainzID: String? = nil,
        userRating: Int = 0,
        playCount: Int = 0,
        lastPlayed: Date? = nil,
        isStarred: Bool = false,
        addedAt: Date? = nil,
        source: MediaSourceType,
        tracks: [DigitalTrack] = []
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artistID = artistID
        self.year = year
        self.genre = genre
        self.trackCount = trackCount
        self.duration = duration
        self.coverArtID = coverArtID
        self.localArtworkURL = localArtworkURL
        self.musicBrainzID = musicBrainzID
        self.userRating = max(0, min(5, userRating))
        self.playCount = max(0, playCount)
        self.lastPlayed = lastPlayed
        self.isStarred = isStarred
        self.addedAt = addedAt
        self.source = source
        self.tracks = tracks
    }

    /// Returns a copy with MusicBrainz-resolved album and track metadata layered on top of existing fields.
    public func applyingMusicBrainzOverlay(
        albumTitle: String? = nil,
        artistName: String? = nil,
        year: Int? = nil,
        genre: String? = nil,
        releaseID: String? = nil,
        resolvedTracks: [(discNumber: Int, trackNumber: Int, title: String, artist: String?, recordingID: String?)] = []
    ) -> DigitalAlbum {
        let finalTitle = (albumTitle?.isEmpty == false) ? albumTitle! : self.title
        let finalArtist = (artistName?.isEmpty == false) ? artistName! : self.artist
        let finalYear = year ?? self.year
        let finalGenre = (genre?.isEmpty == false) ? genre! : self.genre

        var updatedTracks: [DigitalTrack] = []
        updatedTracks.reserveCapacity(self.tracks.count)

        let sortedSourceTracks = self.tracks.sorted {
            if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
            return $0.trackNumber < $1.trackNumber
        }

        for (idx, trk) in sortedSourceTracks.enumerated() {
            let exactMatch = resolvedTracks.first {
                $0.discNumber == trk.discNumber && $0.trackNumber == trk.trackNumber
            }
            let singleDiscMatch: (discNumber: Int, trackNumber: Int, title: String, artist: String?, recordingID: String?)?
            if exactMatch == nil {
                let uniqueDiscs = Set(resolvedTracks.map(\.discNumber))
                if uniqueDiscs.count <= 1 {
                    singleDiscMatch = resolvedTracks.first { $0.trackNumber == trk.trackNumber }
                } else if sortedSourceTracks.count == resolvedTracks.count {
                    singleDiscMatch = resolvedTracks[idx]
                } else {
                    singleDiscMatch = nil
                }
            } else {
                singleDiscMatch = nil
            }

            let matched = exactMatch ?? singleDiscMatch
            updatedTracks.append(
                trk.applyingMusicBrainzOverlay(
                    title: matched?.title,
                    artist: matched?.artist,
                    album: finalTitle,
                    albumArtist: finalArtist,
                    trackNumber: matched?.trackNumber,
                    discNumber: matched?.discNumber,
                    year: finalYear,
                    genre: finalGenre,
                    musicBrainzID: matched?.recordingID
                )
            )
        }

        return DigitalAlbum(
            id: id,
            title: finalTitle,
            artist: finalArtist,
            artistID: artistID,
            year: finalYear,
            genre: finalGenre,
            trackCount: updatedTracks.isEmpty ? trackCount : updatedTracks.count,
            duration: duration,
            coverArtID: coverArtID,
            localArtworkURL: localArtworkURL,
            musicBrainzID: releaseID ?? musicBrainzID,
            userRating: userRating,
            playCount: playCount,
            lastPlayed: lastPlayed,
            isStarred: isStarred,
            addedAt: addedAt,
            source: source,
            tracks: updatedTracks
        )
    }

    public func withSource(_ newSource: MediaSourceType, tracksOverride: [DigitalTrack]? = nil) -> DigitalAlbum {
        let effectiveTracks = (tracksOverride ?? tracks).map { $0.withSource(newSource) }
        return DigitalAlbum(
            id: id,
            title: title,
            artist: artist,
            artistID: artistID,
            year: year,
            genre: genre,
            trackCount: effectiveTracks.isEmpty ? trackCount : effectiveTracks.count,
            duration: duration,
            coverArtID: coverArtID,
            localArtworkURL: localArtworkURL,
            musicBrainzID: musicBrainzID,
            userRating: userRating,
            playCount: playCount,
            lastPlayed: lastPlayed,
            isStarred: isStarred,
            addedAt: addedAt,
            source: newSource,
            tracks: effectiveTracks
        )
    }

    public func withRating(_ newRating: Int) -> DigitalAlbum {
        withPlaybackStats(
            playCount: playCount,
            lastPlayed: lastPlayed,
            userRating: max(0, min(5, newRating)),
            isStarred: isStarred
        )
    }

    public func withPlaybackStats(
        playCount: Int,
        lastPlayed: Date?,
        userRating: Int? = nil,
        isStarred: Bool? = nil,
        tracksOverride: [DigitalTrack]? = nil,
        addedAtOverride: Date? = nil
    ) -> DigitalAlbum {
        DigitalAlbum(
            id: id,
            title: title,
            artist: artist,
            artistID: artistID,
            year: year,
            genre: genre,
            trackCount: trackCount,
            duration: duration,
            coverArtID: coverArtID,
            localArtworkURL: localArtworkURL,
            musicBrainzID: musicBrainzID,
            userRating: max(0, min(5, userRating ?? self.userRating)),
            playCount: max(0, playCount),
            lastPlayed: lastPlayed ?? self.lastPlayed,
            isStarred: isStarred ?? self.isStarred,
            addedAt: addedAtOverride ?? self.addedAt,
            source: source,
            tracks: tracksOverride ?? tracks
        )
    }

    public func withAddedAt(_ addedAt: Date?) -> DigitalAlbum {
        guard let addedAt, self.addedAt != addedAt else { return self }
        return withPlaybackStats(
            playCount: playCount,
            lastPlayed: lastPlayed,
            userRating: userRating,
            isStarred: isStarred,
            addedAtOverride: addedAt
        )
    }

    public func withPlaybackStats(_ stats: NavidromeMediaStats) -> DigitalAlbum {
        withPlaybackStats(
            playCount: stats.playCount,
            lastPlayed: stats.lastPlayed,
            userRating: stats.userRating,
            isStarred: stats.isStarred
        )
    }

    /// Merges fresh server-side playback counts, last-played timestamps, ratings, and star flags
    /// without overwriting locally resolved MusicBrainz titles or artwork references.
    public func mergingServerStats(from serverAlbum: DigitalAlbum) -> DigitalAlbum {
        let serverTracksByID = Dictionary(serverAlbum.tracks.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let updatedTracks: [DigitalTrack]
        if tracks.isEmpty {
            updatedTracks = serverAlbum.tracks
        } else {
            updatedTracks = tracks.map { track in
                guard let live = serverTracksByID[track.id] else { return track }
                return track.withPlaybackStats(
                    playCount: live.playCount,
                    lastPlayed: live.lastPlayed,
                    userRating: live.userRating,
                    isStarred: live.isStarred
                )
            }
        }
        return withPlaybackStats(
            playCount: serverAlbum.playCount,
            lastPlayed: serverAlbum.lastPlayed,
            userRating: serverAlbum.userRating,
            isStarred: serverAlbum.isStarred,
            tracksOverride: updatedTracks,
            addedAtOverride: serverAlbum.addedAt ?? addedAt
        )
    }

    /// Effective play count for display: uses the server album play count, falling back to
    /// the sum of track play counts when track-level counts are loaded and album play count is 0.
    public var effectivePlayCount: Int {
        if playCount > 0 { return playCount }
        return tracks.reduce(0) { $0 + $1.playCount }
    }

    public var effectiveLastPlayed: Date? {
        if let lastPlayed { return lastPlayed }
        return tracks.compactMap(\.lastPlayed).max()
    }
}

/// Represents a music artist across either local storage or Navidrome.
public struct DigitalArtist: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let albumCount: Int
    public let coverArtID: String?
    public let source: MediaSourceType

    public init(
        id: String,
        name: String,
        albumCount: Int,
        coverArtID: String? = nil,
        source: MediaSourceType
    ) {
        self.id = id
        self.name = name
        self.albumCount = albumCount
        self.coverArtID = coverArtID
        self.source = source
    }

    public func withSource(_ newSource: MediaSourceType) -> DigitalArtist {
        DigitalArtist(
            id: id,
            name: name,
            albumCount: albumCount,
            coverArtID: coverArtID,
            source: newSource
        )
    }
}

/// Configuration model for an SMB network share supplying local audio files or albums.
public struct SMBShareConfig: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var displayName: String
    public var serverURLString: String
    public var subfolderRelativePath: String
    public var username: String
    public var mountPointPath: String?

    public init(
        id: UUID = UUID(),
        displayName: String,
        serverURLString: String,
        subfolderRelativePath: String = "",
        username: String = "",
        mountPointPath: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.serverURLString = serverURLString
        self.subfolderRelativePath = subfolderRelativePath
        self.username = username
        self.mountPointPath = mountPointPath
    }
}

/// Thread-safe encrypted local file vault for service credentials.
/// Stores credentials as AES-GCM ciphertext in `~/Library/Application Support/iDigiPlayer/`
/// with `0600` file permissions so ad-hoc/GitHub builds never trigger macOS Keychain prompts.
public final class LocalCredentialVault: @unchecked Sendable {
    public static let shared = LocalCredentialVault()

    private static let hkdfSalt = Data("com.iDigiPlayer.credential-vault.v1".utf8)
    private static let hkdfInfo = Data("aes-gcm-256".utf8)

    private let directoryURL: URL
    private let vaultFileURL: URL
    private let keyFileURL: URL
    private let lock = NSLock()

    public init(directoryURL: URL? = nil) {
        let dir: URL
        if let directoryURL {
            dir = directoryURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            dir = appSupport.appendingPathComponent("iDigiPlayer", isDirectory: true)
        }
        self.directoryURL = dir
        self.vaultFileURL = dir.appendingPathComponent("credentials.vault")
        self.keyFileURL = dir.appendingPathComponent(".vault-key")
    }

    @discardableResult
    public func save(_ password: String, service: String, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard let key = loadOrCreateKey() else { return false }
        var payload = loadPayload(using: key) ?? [:]
        var serviceEntries = payload[service] ?? [:]
        serviceEntries[account] = password
        payload[service] = serviceEntries
        return writePayload(payload, using: key)
    }

    public func load(service: String, account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }

        guard let key = loadKeyIfPresent(),
              let payload = loadPayload(using: key) else {
            return nil
        }
        return payload[service]?[account]
    }

    public func delete(service: String, account: String) {
        lock.lock()
        defer { lock.unlock() }

        guard let key = loadKeyIfPresent(),
              var payload = loadPayload(using: key),
              var serviceEntries = payload[service],
              serviceEntries.removeValue(forKey: account) != nil else {
            return
        }

        if serviceEntries.isEmpty {
            payload.removeValue(forKey: service)
        } else {
            payload[service] = serviceEntries
        }

        if payload.isEmpty {
            try? FileManager.default.removeItem(at: vaultFileURL)
        } else {
            _ = writePayload(payload, using: key)
        }
    }

    private func ensureDirectory() -> Bool {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            do {
                try fm.createDirectory(
                    at: directoryURL,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                return false
            }
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
        return true
    }

    private func deriveEncryptionKey(from rawKeyData: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: rawKeyData),
            salt: Self.hkdfSalt,
            info: Self.hkdfInfo,
            outputByteCount: 32
        )
    }

    private func loadKeyIfPresent() -> SymmetricKey? {
        guard let rawKey = try? Data(contentsOf: keyFileURL), rawKey.count == 32 else {
            return nil
        }
        return deriveEncryptionKey(from: rawKey)
    }

    private func loadOrCreateKey() -> SymmetricKey? {
        if let existing = loadKeyIfPresent() {
            return existing
        }
        let generated = SymmetricKey(size: .bits256)
        let rawKeyData = generated.withUnsafeBytes { Data($0) }
        guard writeProtectedFile(rawKeyData, to: keyFileURL) else {
            return nil
        }
        return deriveEncryptionKey(from: rawKeyData)
    }

    private func loadPayload(using key: SymmetricKey) -> [String: [String: String]]? {
        guard let combined = try? Data(contentsOf: vaultFileURL),
              let sealedBox = try? AES.GCM.SealedBox(combined: combined),
              let plaintext = try? AES.GCM.open(sealedBox, using: key),
              let decoded = try? JSONDecoder().decode([String: [String: String]].self, from: plaintext) else {
            return nil
        }
        return decoded
    }

    private func writePayload(_ payload: [String: [String: String]], using key: SymmetricKey) -> Bool {
        guard let plaintext = try? JSONEncoder().encode(payload),
              let sealed = try? AES.GCM.seal(plaintext, using: key),
              let combined = sealed.combined else {
            return false
        }
        return writeProtectedFile(combined, to: vaultFileURL)
    }

    private func writeProtectedFile(_ data: Data, to destinationURL: URL) -> Bool {
        guard ensureDirectory() else { return false }
        let tempURL = directoryURL.appendingPathComponent(".\(destinationURL.lastPathComponent).tmp.\(UUID().uuidString)")
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return false }

        let wroteAll: Bool = data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return true }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(fd, baseAddress.advanced(by: offset), rawBuffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += written
            }
            return true
        }

        let closed = Darwin.close(fd) == 0
        guard wroteAll, closed, Darwin.rename(tempURL.path, destinationURL.path) == 0 else {
            Darwin.unlink(tempURL.path)
            return false
        }
        return true
    }
}

/// Stores and retrieves Navidrome server passwords in the app's encrypted local vault.
public enum NavidromeCredentialStore {
    private static let serviceName = "com.iDigiPlayer.navidrome"

    @discardableResult
    public static func savePassword(_ password: String, forServerID serverID: UUID) -> Bool {
        LocalCredentialVault.shared.save(password, service: serviceName, account: serverID.uuidString)
    }

    public static func loadPassword(forServerID serverID: UUID) -> String? {
        LocalCredentialVault.shared.load(service: serviceName, account: serverID.uuidString)
    }

    public static func deletePassword(forServerID serverID: UUID) {
        LocalCredentialVault.shared.delete(service: serviceName, account: serverID.uuidString)
    }
}

/// Stores and retrieves SMB share passwords in the app's encrypted local vault.
public enum SMBCredentialStore {
    private static let serviceName = "com.iDigiPlayer.smb"

    @discardableResult
    public static func savePassword(_ password: String, forShareID shareID: UUID) -> Bool {
        LocalCredentialVault.shared.save(password, service: serviceName, account: shareID.uuidString)
    }

    public static func loadPassword(forShareID shareID: UUID) -> String? {
        LocalCredentialVault.shared.load(service: serviceName, account: shareID.uuidString)
    }

    public static func deletePassword(forShareID shareID: UUID) {
        LocalCredentialVault.shared.delete(service: serviceName, account: shareID.uuidString)
    }
}

// MARK: - Catalog Sorting

/// User-selectable sort orders for the Digital Library albums grid.
public enum AlbumSortOption: String, CaseIterable, Identifiable, Sendable {
    case name
    case recentlyAdded
    case highestRated
    case mostPlayed
    case artist

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .name: return "Name"
        case .recentlyAdded: return "Recently Added"
        case .highestRated: return "Highest Rated"
        case .mostPlayed: return "Most Played"
        case .artist: return "Artist"
        }
    }

    public var systemImage: String {
        switch self {
        case .name: return "textformat.abc"
        case .recentlyAdded: return "clock.arrow.circlepath"
        case .highestRated: return "star.fill"
        case .mostPlayed: return "play.circle"
        case .artist: return "person.2"
        }
    }

    public var defaultReversedTitle: String {
        switch self {
        case .name, .artist: return "Z–A"
        case .recentlyAdded: return "Oldest First"
        case .highestRated: return "Lowest Rated"
        case .mostPlayed: return "Least Played"
        }
    }
}

/// User-selectable sort orders for the Digital Library tracks list.
public enum TrackSortOption: String, CaseIterable, Identifiable, Sendable {
    case name
    case trackNumber
    case highestRated
    case recentlyAdded
    case mostPlayed

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .name: return "Name"
        case .trackNumber: return "Track Number"
        case .highestRated: return "Highest Rated"
        case .recentlyAdded: return "Recently Added"
        case .mostPlayed: return "Most Played"
        }
    }

    public var systemImage: String {
        switch self {
        case .name: return "textformat.abc"
        case .trackNumber: return "number"
        case .highestRated: return "star.fill"
        case .recentlyAdded: return "clock.arrow.circlepath"
        case .mostPlayed: return "play.circle"
        }
    }

    public var defaultReversedTitle: String {
        switch self {
        case .name: return "Z–A"
        case .trackNumber: return "Highest First"
        case .highestRated: return "Lowest Rated"
        case .recentlyAdded: return "Oldest First"
        case .mostPlayed: return "Least Played"
        }
    }
}

/// Pure, deterministic sorting helpers for Digital Library albums and tracks.
public enum DigitalCatalogSorter {
    public static func sortAlbums(
        _ albums: [DigitalAlbum],
        by option: AlbumSortOption,
        reversed: Bool = false,
        derivedRatingsByAlbumID: [String: Double] = [:]
    ) -> [DigitalAlbum] {
        albums.sorted { lhs, rhs in
            let primary: ComparisonResult
            switch option {
            case .name:
                primary = compareText(lhs.title, rhs.title)
            case .recentlyAdded:
                primary = compareDescendingDates(lhs.addedAt, rhs.addedAt)
            case .highestRated:
                let lhsRating = effectiveAlbumRating(lhs, derivedRatingsByAlbumID: derivedRatingsByAlbumID)
                let rhsRating = effectiveAlbumRating(rhs, derivedRatingsByAlbumID: derivedRatingsByAlbumID)
                primary = compareDescendingDoubles(lhsRating, rhsRating)
            case .mostPlayed:
                primary = compareDescendingInts(lhs.effectivePlayCount, rhs.effectivePlayCount)
            case .artist:
                let artistCmp = compareText(lhs.artist, rhs.artist)
                if artistCmp != .orderedSame {
                    primary = artistCmp
                } else {
                    primary = compareOptionalAscendingInts(lhs.year, rhs.year)
                }
            }

            if primary != .orderedSame {
                return orderedBefore(primary, reversed: reversed)
            }

            if option == .highestRated || option == .recentlyAdded {
                let playCmp = compareDescendingInts(lhs.effectivePlayCount, rhs.effectivePlayCount)
                if playCmp != .orderedSame {
                    return orderedBefore(playCmp, reversed: reversed)
                }
            }

            let titleCmp = compareText(lhs.title, rhs.title)
            if titleCmp != .orderedSame {
                return titleCmp == .orderedAscending
            }
            let artistCmp = compareText(lhs.artist, rhs.artist)
            if artistCmp != .orderedSame {
                return artistCmp == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    public static func sortTracks(
        _ tracks: [DigitalTrack],
        by option: TrackSortOption,
        reversed: Bool = false
    ) -> [DigitalTrack] {
        tracks.sorted { lhs, rhs in
            let primary: ComparisonResult
            switch option {
            case .name:
                primary = compareText(lhs.title, rhs.title)
            case .trackNumber:
                let lhsTrack = normalizedTrackNumber(lhs.trackNumber)
                let rhsTrack = normalizedTrackNumber(rhs.trackNumber)
                primary = compareAscendingInts(lhsTrack, rhsTrack)
            case .highestRated:
                primary = compareDescendingInts(lhs.userRating, rhs.userRating)
            case .recentlyAdded:
                primary = compareDescendingDates(lhs.addedAt, rhs.addedAt)
            case .mostPlayed:
                primary = compareDescendingInts(lhs.playCount, rhs.playCount)
            }

            if primary != .orderedSame {
                return orderedBefore(primary, reversed: reversed)
            }

            if option == .trackNumber {
                let discCmp = compareAscendingInts(lhs.discNumber, rhs.discNumber)
                if discCmp != .orderedSame {
                    return orderedBefore(discCmp, reversed: reversed)
                }
            } else if option == .highestRated {
                let playCmp = compareDescendingInts(lhs.playCount, rhs.playCount)
                if playCmp != .orderedSame {
                    return orderedBefore(playCmp, reversed: reversed)
                }
            } else if option == .mostPlayed {
                let playedAtCmp = compareDescendingDates(lhs.lastPlayed, rhs.lastPlayed)
                if playedAtCmp != .orderedSame {
                    return orderedBefore(playedAtCmp, reversed: reversed)
                }
            }

            let titleCmp = compareText(lhs.title, rhs.title)
            if titleCmp != .orderedSame {
                return titleCmp == .orderedAscending
            }
            let albumCmp = compareText(lhs.album, rhs.album)
            if albumCmp != .orderedSame {
                return albumCmp == .orderedAscending
            }
            let artistCmp = compareText(lhs.artist, rhs.artist)
            if artistCmp != .orderedSame {
                return artistCmp == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    private static func effectiveAlbumRating(
        _ album: DigitalAlbum,
        derivedRatingsByAlbumID: [String: Double]
    ) -> Double {
        if album.userRating > 0 {
            return Double(album.userRating)
        }
        return derivedRatingsByAlbumID[album.id] ?? 0
    }

    private static func normalizedTrackNumber(_ number: Int) -> Int {
        number > 0 ? number : Int.max
    }

    private static func orderedBefore(_ comparison: ComparisonResult, reversed: Bool) -> Bool {
        reversed ? (comparison == .orderedDescending) : (comparison == .orderedAscending)
    }

    private static func compareText(_ lhs: String, _ rhs: String) -> ComparisonResult {
        lhs.localizedStandardCompare(rhs)
    }

    private static func compareAscendingInts(_ lhs: Int, _ rhs: Int) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        return lhs < rhs ? .orderedAscending : .orderedDescending
    }

    private static func compareDescendingInts(_ lhs: Int, _ rhs: Int) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        return lhs > rhs ? .orderedAscending : .orderedDescending
    }

    private static func compareOptionalAscendingInts(_ lhs: Int?, _ rhs: Int?) -> ComparisonResult {
        switch (lhs, rhs) {
        case let (.some(l), .some(r)):
            return compareAscendingInts(l, r)
        case (.some, .none):
            return .orderedAscending
        case (.none, .some):
            return .orderedDescending
        case (.none, .none):
            return .orderedSame
        }
    }

    private static func compareDescendingDoubles(_ lhs: Double, _ rhs: Double) -> ComparisonResult {
        if abs(lhs - rhs) < 0.0001 { return .orderedSame }
        return lhs > rhs ? .orderedAscending : .orderedDescending
    }

    private static func compareDescendingDates(_ lhs: Date?, _ rhs: Date?) -> ComparisonResult {
        switch (lhs, rhs) {
        case let (.some(l), .some(r)):
            if l == r { return .orderedSame }
            return l > r ? .orderedAscending : .orderedDescending
        case (.some, .none):
            return .orderedAscending
        case (.none, .some):
            return .orderedDescending
        case (.none, .none):
            return .orderedSame
        }
    }
}
