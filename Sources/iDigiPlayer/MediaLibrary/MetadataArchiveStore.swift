import Foundation
import AppKit
import CryptoKit
import ImageIO

/// Shared eviction cache; visible views retain their own image even after eviction.
@MainActor
public final class ThumbnailImageCache {
    public static let shared = ThumbnailImageCache()
    private let cache = NSCache<NSString, NSImage>()

    public init() {
        cache.countLimit = 600
        cache.totalCostLimit = 150 * 1024 * 1024
    }

    public func image(for key: String) -> NSImage? { cache.object(forKey: key as NSString) }
    public func store(_ image: NSImage, for key: String) {
        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let cost = (cg?.bytesPerRow ?? 0) * (cg?.height ?? 0)
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }
    public func removeImage(for key: String) {
        cache.removeObject(forKey: key as NSString)
    }
}

/// Persistent, human-inspectable on-disk archive for downloaded album metadata,
/// song lists, album covers, CD disc scans, and blurred ambient backdrops.
///
/// Each resolved album gets its own dedicated subfolder under
/// `~/Library/Application Support/iDigiPlayer/MetadataLibrary/Albums/<Artist - Album [key]>/`
/// containing:
/// - `album.json`    — Album info, MusicBrainz release IDs, year, genre, lookup status
/// - `songs.json`    — Track numbers, disc numbers, song names, artists, durations, audio specs
/// - `cover.png`     — Front cover artwork (Cover Art Archive or Navidrome fallback)
/// - `disc.png`      — Aligned CD disc scan artwork
/// - `backdrop.png`  — Pre-rendered ambient blurred cover background
///
/// Navidrome server catalogs are also cached per canonical server identity
/// (`baseURL + username`) so logging out and logging back in, or reopening the app,
/// restores everything immediately without re-downloading previously fetched items.
public final class MetadataArchiveStore: @unchecked Sendable {
    public static let shared = MetadataArchiveStore()

    public struct StoredAlbumInfo: Codable, Sendable {
        public let cacheKey: String
        public let sourceAlbumID: String
        public let serverNamespace: String?
        public let albumTitle: String
        public let artistName: String
        public let year: Int?
        public let genre: String?
        public let trackCount: Int
        public let duration: TimeInterval
        public let coverArtID: String?
        public let musicBrainzReleaseID: String?
        public let musicBrainzReleaseGroupID: String?
        public let candidateReleaseIDs: [String]?
        public let coverLookupDone: Bool
        public let hasCompleteSongs: Bool
        public let updatedAt: Date
        public let useOriginalSourceMetadata: Bool?
        public let discLookupDone: Bool?
        public let archivedAsNavidromeOriginal: Bool?
        public let userRating: Int?
        public let playCount: Int?
        public let lastPlayed: Date?
        public let addedAt: Date?
        public let isStarred: Bool?

        public var isOriginalSourceArchive: Bool {
            useOriginalSourceMetadata == true || archivedAsNavidromeOriginal == true
        }
    }

    public struct StoredStatsSnapshot: Codable, Sendable {
        public let serverNamespace: String
        public let albumStatsByID: [String: NavidromeMediaStats]
        public let trackStatsByID: [String: NavidromeMediaStats]
        public let tracks: [DigitalTrack]
        public let updatedAt: Date
    }

    public struct StoredSongSummary: Codable, Sendable {
        public let discNumber: Int
        public let trackNumber: Int
        public let title: String
        public let artist: String
        public let duration: TimeInterval
        public let navidromeTrackID: String?
        public let musicBrainzRecordingID: String?
    }

    public struct StoredSongsFile: Codable, Sendable {
        public let songs: [StoredSongSummary]
        public let digitalTracks: [DigitalTrack]
        public let resolvedTracks: [MBResolvedTrackMetadata]
    }

    public struct StoredCDMetadata: Codable, Sendable {
        public let cacheKey: String
        public let albumTitle: String?
        public let artistName: String?
        public let trackTitlesByNumber: [Int: String]
        public let releaseGroupID: String?
        public let candidateReleaseIDs: [String]?
        public let coverLookupDone: Bool?
        public let updatedAt: Date
    }

    public struct StoredCatalogSnapshot: Codable, Sendable {
        public let serverNamespace: String
        public let albums: [DigitalAlbum]
        public let artists: [DigitalArtist]
        public let updatedAt: Date
    }

    public struct LoadedDigitalAlbumBundle: @unchecked Sendable {
        public let subfolderURL: URL
        public let info: StoredAlbumInfo
        public let songs: StoredSongsFile?
        public let frontCoverCG: CGImage?
        public let discCG: CGImage?
        public let backdropCG: CGImage?
    }

    public struct LoadedCDAlbumBundle: @unchecked Sendable {
        public let subfolderURL: URL
        public let metadata: StoredCDMetadata
        public let discCG: CGImage?
        public let frontCoverCG: CGImage?
        public let backdropCG: CGImage?
    }

    public let rootDirectory: URL
    public let albumsDirectory: URL
    public let audioCDsDirectory: URL
    public let serversDirectory: URL

    private let indexFileURL: URL
    private let legacyCacheDirectory: URL
    private let lock = NSLock()
    private var folderNameByKey: [String: String] = [:]
    private var serverNamespaceByUUID: [UUID: String] = [:]

    public init(rootDirectory: URL? = nil, legacyCacheDirectory: URL? = nil) {
        let fm = FileManager.default
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.rootDirectory = appSupport
                .appendingPathComponent("iDigiPlayer", isDirectory: true)
                .appendingPathComponent("MetadataLibrary", isDirectory: true)
        }

        if let legacyCacheDirectory {
            self.legacyCacheDirectory = legacyCacheDirectory
        } else {
            let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
            self.legacyCacheDirectory = caches.appendingPathComponent("com.iDigiPlayer.DiscArtCache", isDirectory: true)
        }

        self.albumsDirectory = self.rootDirectory.appendingPathComponent("Albums", isDirectory: true)
        self.audioCDsDirectory = self.rootDirectory.appendingPathComponent("AudioCDs", isDirectory: true)
        self.serversDirectory = self.rootDirectory.appendingPathComponent("Servers", isDirectory: true)
        self.indexFileURL = self.rootDirectory.appendingPathComponent("albums_index.json")

        try? fm.createDirectory(at: self.albumsDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: self.audioCDsDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: self.serversDirectory, withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: self.indexFileURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data)
        {
            self.folderNameByKey = decoded
        }
    }

    // MARK: - Server Identity Mapping (Persists across Logout / Re-Login)

    /// Registers a server configuration so its canonical `(baseURL + username)` identity
    /// resolves to the same subfolder namespace even if a new UUID is generated on future logins.
    public func registerServerConfig(_ config: NavidromeServerConfig) {
        let namespace = Self.canonicalServerNamespace(baseURL: config.baseURL, username: config.username)
        lock.lock()
        serverNamespaceByUUID[config.id] = namespace
        lock.unlock()
    }

    public func canonicalServerNamespace(forServerID serverID: UUID) -> String {
        lock.lock()
        let mapped = serverNamespaceByUUID[serverID]
        lock.unlock()
        return mapped ?? "uuid_\(serverID.uuidString.lowercased())"
    }

    public static func canonicalServerNamespace(baseURL: URL, username: String) -> String {
        var normalizedURL = baseURL.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while normalizedURL.hasSuffix("/") {
            normalizedURL.removeLast()
        }
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let raw = "\(normalizedURL)|\(cleanUser)"
        return "srv_\(sha1Hex(raw, length: 16))"
    }

    // MARK: - Canonical Cache Keys

    public func digitalAlbumCacheKey(for album: DigitalAlbum) -> String {
        switch album.source {
        case .navidrome(let serverID):
            let serverNamespace = canonicalServerNamespace(forServerID: serverID)
            let raw = "\(serverNamespace)|\(album.id)"
            return "nav_\(Self.sha1Hex(raw, length: 16))"
        case .local:
            let folderPath = album.localArtworkURL?.deletingLastPathComponent().path
                ?? album.tracks.first?.localFileURL?.deletingLastPathComponent().path
                ?? "\(album.artist.lowercased())|\(album.title.lowercased())"
            return "loc_\(Self.sha1Hex(folderPath, length: 16))"
        }
    }

    // MARK: - Digital Album Subfolder Persistence

    public typealias ArchivedDigitalAlbumInfo = StoredAlbumInfo

    /// Catalog hydration deliberately reads no songs or image files.
    public func loadDigitalAlbumMetadataOnly(for album: DigitalAlbum) -> ArchivedDigitalAlbumInfo? {
        guard let folder = existingDigitalSubfolder(forKey: digitalAlbumCacheKey(for: album)),
              let data = try? Data(contentsOf: folder.appendingPathComponent("album.json")) else { return nil }
        return try? makeDecoder().decode(StoredAlbumInfo.self, from: data)
    }

    /// Reads only the small local JSON records, never artwork or source media.
    public func loadDigitalAlbumTracksOnly(for album: DigitalAlbum, requireOriginalSource: Bool = false) -> DigitalAlbum? {
        guard let info = loadDigitalAlbumMetadataOnly(for: album), info.hasCompleteSongs,
              (!requireOriginalSource || info.isOriginalSourceArchive),
              let folder = existingDigitalSubfolder(forKey: digitalAlbumCacheKey(for: album)),
              let data = try? Data(contentsOf: folder.appendingPathComponent("songs.json")),
              let songs = try? makeDecoder().decode(StoredSongsFile.self, from: data),
              !songs.digitalTracks.isEmpty else { return nil }
        let hydrated = album.withSource(album.source, tracksOverride: songs.digitalTracks.map { $0.withSource(album.source) })
            .withPlaybackStats(
                playCount: max(album.playCount, info.playCount ?? 0),
                lastPlayed: album.lastPlayed ?? info.lastPlayed,
                userRating: album.userRating > 0 ? album.userRating : (info.userRating ?? 0),
                isStarred: album.isStarred || (info.isStarred ?? false)
            )
        if requireOriginalSource || info.useOriginalSourceMetadata == true {
            return hydrated
        }
        return hydrated.applyingMusicBrainzOverlay(
            albumTitle: info.albumTitle, artistName: info.artistName, year: info.year,
            genre: info.genre, releaseID: info.musicBrainzReleaseID,
            resolvedTracks: songs.resolvedTracks.map { ($0.discNumber, $0.trackNumber, $0.title, $0.artist, $0.recordingID) })
    }

    public func loadDigitalAlbumThumbnail(for album: DigitalAlbum, size: Int = 256) -> CGImage? {
        loadDigitalAlbumFrontCover(for: album, maxPixelSize: min(256, max(1, size)))
    }

    public func loadDigitalAlbumFrontCover(for album: DigitalAlbum, maxPixelSize: Int = 300, requireOriginalSource: Bool = false) -> CGImage? {
        if requireOriginalSource, let info = loadDigitalAlbumMetadataOnly(for: album), !info.isOriginalSourceArchive {
            return nil
        }
        guard let folder = existingDigitalSubfolder(forKey: digitalAlbumCacheKey(for: album)) else { return nil }
        return Self.loadThumbnail(from: folder.appendingPathComponent("cover.png"), maxPixelSize: maxPixelSize)
    }

    public static func loadThumbnail(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return thumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    public static func loadThumbnail(from url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return thumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    private static func thumbnail(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) { return thumbnail }
        guard let original = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        // Keep the fallback bounded too, even if a codec cannot produce a thumbnail.
        let scale = min(1, Double(max(1, maxPixelSize)) / Double(max(original.width, original.height)))
        let width = max(1, Int(Double(original.width) * scale))
        let height = max(1, Int(Double(original.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(original, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    public static func thumbnailImage(_ image: NSImage) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1.0, 256.0 / Double(max(cg.width, cg.height)))
        let width = max(1, Int(Double(cg.width) * scale))
        let height = max(1, Int(Double(cg.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { return nil }
        return NSImage(cgImage: result, size: NSSize(width: width, height: height))
    }

    public func hydrateMetadataOnly(_ album: DigitalAlbum, preserveOriginalMetadata: Bool = false) -> DigitalAlbum {
        var summary = album
        summary.tracks = []
        guard let info = loadDigitalAlbumMetadataOnly(for: album) else { return summary }
        let mergedStats = summary
            .withAddedAt(summary.addedAt ?? info.addedAt)
            .withPlaybackStats(
                playCount: summary.playCount > 0 ? summary.playCount : (info.playCount ?? 0),
                lastPlayed: summary.lastPlayed ?? info.lastPlayed,
                userRating: summary.userRating > 0 ? summary.userRating : (info.userRating ?? 0),
                isStarred: summary.isStarred || (info.isStarred ?? false)
            )
        if preserveOriginalMetadata || info.useOriginalSourceMetadata == true {
            return mergedStats
        }
        return mergedStats.applyingMusicBrainzOverlay(albumTitle: info.albumTitle, artistName: info.artistName,
            year: info.year, genre: info.genre, releaseID: info.musicBrainzReleaseID, resolvedTracks: [])
    }

    /// Loads previously stored album info, songs, cover picture, disc picture, and ambient backdrop
    /// from the album's dedicated subfolder (returning `nil` if not yet archived).
    public func loadDigitalAlbum(for album: DigitalAlbum) -> LoadedDigitalAlbumBundle? {
        loadDigitalAlbum(for: album, thumbnailFrontCover: false)
    }

    public func loadDigitalAlbum(for album: DigitalAlbum, thumbnailFrontCover: Bool) -> LoadedDigitalAlbumBundle? {
        let cacheKey = digitalAlbumCacheKey(for: album)
        guard let folderURL = existingDigitalSubfolder(forKey: cacheKey) else {
            return nil
        }

        let albumFileURL = folderURL.appendingPathComponent("album.json")
        guard let albumData = try? Data(contentsOf: albumFileURL),
              let info = try? makeDecoder().decode(StoredAlbumInfo.self, from: albumData)
        else {
            return nil
        }

        let songsFileURL = folderURL.appendingPathComponent("songs.json")
        let songs: StoredSongsFile?
        if let songsData = try? Data(contentsOf: songsFileURL) {
            songs = try? makeDecoder().decode(StoredSongsFile.self, from: songsData)
        } else {
            songs = nil
        }

        let coverURL = folderURL.appendingPathComponent("cover.png")
        let coverCG = thumbnailFrontCover
            ? Self.loadThumbnail(from: coverURL, maxPixelSize: 256)
            : Self.loadCGImage(from: coverURL)
        let discCG = Self.loadCGImage(from: folderURL.appendingPathComponent("disc.png"))
        let backdropCG = Self.loadCGImage(from: folderURL.appendingPathComponent("backdrop.png"))

        return LoadedDigitalAlbumBundle(
            subfolderURL: folderURL,
            info: info,
            songs: songs,
            frontCoverCG: coverCG,
            discCG: discCG,
            backdropCG: backdropCG
        )
    }

    /// Creates (or updates) an organized subfolder for `album` and persists `album.json`,
    /// `songs.json`, `cover.png`, `disc.png`, and `backdrop.png`.
    @discardableResult
    public func saveDigitalAlbum(
        _ album: DigitalAlbum,
        resolvedTracks: [MBResolvedTrackMetadata],
        releaseID: String?,
        releaseGroupID: String?,
        candidateReleaseIDs: [String]?,
        coverLookupDone: Bool,
        frontCoverCG: CGImage?,
        discCG: CGImage?,
        backdropCG: CGImage?,
        clearExistingDiscIfNil: Bool = false,
        clearExistingCoverIfNil: Bool = false,
        clearExistingResolvedTracks: Bool = false,
        useOriginalSourceMetadata: Bool = false,
        discLookupDone: Bool? = nil,
        archivedAsNavidromeOriginal: Bool = false
    ) -> URL? {
        let cacheKey = digitalAlbumCacheKey(for: album)
        let folderURL = ensureDigitalSubfolder(
            forKey: cacheKey,
            artist: album.artist,
            albumTitle: album.title
        )

        let serverNamespace: String?
        if case .navidrome(let sid) = album.source {
            serverNamespace = canonicalServerNamespace(forServerID: sid)
        } else {
            serverNamespace = nil
        }

        // Preserve any previously saved complete song list if caller only holds a trackless summary.
        let existingSongs: StoredSongsFile? = {
            let url = folderURL.appendingPathComponent("songs.json")
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? makeDecoder().decode(StoredSongsFile.self, from: data)
        }()

        let effectiveDigitalTracks = album.tracks.isEmpty ? (existingSongs?.digitalTracks ?? []) : album.tracks
        let effectiveResolvedTracks: [MBResolvedTrackMetadata]
        if clearExistingResolvedTracks {
            effectiveResolvedTracks = resolvedTracks
        } else {
            effectiveResolvedTracks = resolvedTracks.isEmpty ? (existingSongs?.resolvedTracks ?? []) : resolvedTracks
        }

        let songSummaries: [StoredSongSummary]
        if !effectiveDigitalTracks.isEmpty {
            songSummaries = effectiveDigitalTracks.map {
                StoredSongSummary(
                    discNumber: $0.discNumber,
                    trackNumber: $0.trackNumber,
                    title: $0.title,
                    artist: $0.artist,
                    duration: $0.duration,
                    navidromeTrackID: $0.id,
                    musicBrainzRecordingID: $0.musicBrainzID
                )
            }
        } else {
            songSummaries = effectiveResolvedTracks.map {
                StoredSongSummary(
                    discNumber: $0.discNumber,
                    trackNumber: $0.trackNumber,
                    title: $0.title,
                    artist: $0.artist ?? album.artist,
                    duration: 0,
                    navidromeTrackID: nil,
                    musicBrainzRecordingID: $0.recordingID
                )
            }
        }

        let info = StoredAlbumInfo(
            cacheKey: cacheKey,
            sourceAlbumID: album.id,
            serverNamespace: serverNamespace,
            albumTitle: album.title,
            artistName: album.artist,
            year: album.year,
            genre: album.genre,
            trackCount: max(album.trackCount, effectiveDigitalTracks.count),
            duration: album.duration,
            coverArtID: album.coverArtID,
            musicBrainzReleaseID: releaseID ?? album.musicBrainzID,
            musicBrainzReleaseGroupID: releaseGroupID,
            candidateReleaseIDs: candidateReleaseIDs,
            coverLookupDone: coverLookupDone,
            hasCompleteSongs: !effectiveDigitalTracks.isEmpty,
            updatedAt: Date(),
            useOriginalSourceMetadata: useOriginalSourceMetadata ? true : false,
            discLookupDone: discLookupDone,
            archivedAsNavidromeOriginal: archivedAsNavidromeOriginal ? true : false,
            userRating: album.userRating,
            playCount: album.playCount,
            lastPlayed: album.lastPlayed,
            addedAt: album.addedAt,
            isStarred: album.isStarred
        )

        let songsFile = StoredSongsFile(
            songs: songSummaries,
            digitalTracks: effectiveDigitalTracks,
            resolvedTracks: effectiveResolvedTracks
        )

        let encoder = makeEncoder()
        if let infoData = try? encoder.encode(info) {
            try? infoData.write(to: folderURL.appendingPathComponent("album.json"), options: .atomic)
        }
        if let songsData = try? encoder.encode(songsFile) {
            try? songsData.write(to: folderURL.appendingPathComponent("songs.json"), options: .atomic)
        }

        let coverURL = folderURL.appendingPathComponent("cover.png")
        if let frontCoverCG {
            Self.savePNG(frontCoverCG, to: coverURL)
        } else if clearExistingCoverIfNil {
            try? FileManager.default.removeItem(at: coverURL)
        }
        let discURL = folderURL.appendingPathComponent("disc.png")
        if let discCG {
            Self.savePNG(discCG, to: discURL)
        } else if clearExistingDiscIfNil {
            try? FileManager.default.removeItem(at: discURL)
        }
        let backdropURL = folderURL.appendingPathComponent("backdrop.png")
        if let backdropCG {
            Self.savePNG(backdropCG, to: backdropURL)
        } else if clearExistingDiscIfNil {
            try? FileManager.default.removeItem(at: backdropURL)
        }

        return folderURL
    }

    /// Stores a Navidrome fallback cover image inside the album's subfolder (`cover.png`)
    /// when MusicBrainz Cover Art Archive has no front cover, so it won't need re-downloading.
    public func saveFallbackCoverImage(
        _ cgImage: CGImage,
        for album: DigitalAlbum,
        backdropCG: CGImage?,
        overwrite: Bool = false,
        archivedAsNavidromeOriginal: Bool = false
    ) {
        let cacheKey = digitalAlbumCacheKey(for: album)
        let folderURL = ensureDigitalSubfolder(
            forKey: cacheKey,
            artist: album.artist,
            albumTitle: album.title
        )
        if archivedAsNavidromeOriginal, let existingInfo = loadDigitalAlbumMetadataOnly(for: album), !existingInfo.isOriginalSourceArchive {
            try? FileManager.default.removeItem(at: folderURL.appendingPathComponent("album.json"))
            try? FileManager.default.removeItem(at: folderURL.appendingPathComponent("songs.json"))
        }
        let coverURL = folderURL.appendingPathComponent("cover.png")
        if overwrite || !FileManager.default.fileExists(atPath: coverURL.path) {
            Self.savePNG(cgImage, to: coverURL)
        }
        if let backdropCG {
            let backdropURL = folderURL.appendingPathComponent("backdrop.png")
            if overwrite || !FileManager.default.fileExists(atPath: backdropURL.path) {
                Self.savePNG(backdropCG, to: backdropURL)
            }
        }
    }

    // MARK: - Audio CD Subfolder Persistence

    public func loadAudioCD(cacheKey: String, preferredTitle: String) -> LoadedCDAlbumBundle? {
        // Check dedicated AudioCDs subfolder first, migrating legacy flat cache files if present.
        let folderURL: URL
        if let existing = existingCDSubfolder(forKey: cacheKey) {
            folderURL = existing
        } else if let migrated = migrateLegacyCDCacheIfNeeded(cacheKey: cacheKey, preferredTitle: preferredTitle) {
            folderURL = migrated
        } else {
            return nil
        }

        let metaURL = folderURL.appendingPathComponent("album.json")
        guard let data = try? Data(contentsOf: metaURL),
              let meta = try? makeDecoder().decode(StoredCDMetadata.self, from: data)
        else {
            return nil
        }

        return LoadedCDAlbumBundle(
            subfolderURL: folderURL,
            metadata: meta,
            discCG: Self.loadCGImage(from: folderURL.appendingPathComponent("disc.png")),
            frontCoverCG: Self.loadCGImage(from: folderURL.appendingPathComponent("cover.png")),
            backdropCG: Self.loadCGImage(from: folderURL.appendingPathComponent("backdrop.png"))
        )
    }

    public func saveAudioCD(
        cacheKey: String,
        albumTitle: String?,
        artistName: String?,
        trackTitlesByNumber: [Int: String],
        releaseGroupID: String?,
        candidateReleaseIDs: [String]?,
        coverLookupDone: Bool,
        discCG: CGImage?,
        frontCoverCG: CGImage?,
        backdropCG: CGImage?
    ) {
        let displayTitle = albumTitle ?? "Audio CD"
        let folderURL = ensureCDSubfolder(forKey: cacheKey, artist: artistName, albumTitle: displayTitle)

        let meta = StoredCDMetadata(
            cacheKey: cacheKey,
            albumTitle: albumTitle,
            artistName: artistName,
            trackTitlesByNumber: trackTitlesByNumber,
            releaseGroupID: releaseGroupID,
            candidateReleaseIDs: candidateReleaseIDs,
            coverLookupDone: coverLookupDone,
            updatedAt: Date()
        )
        let encoder = makeEncoder()
        if let metaData = try? encoder.encode(meta) {
            try? metaData.write(to: folderURL.appendingPathComponent("album.json"), options: .atomic)
        }

        let songs: [StoredSongSummary] = trackTitlesByNumber
            .sorted { $0.key < $1.key }
            .map {
                StoredSongSummary(
                    discNumber: 1,
                    trackNumber: $0.key,
                    title: $0.value,
                    artist: artistName ?? "",
                    duration: 0,
                    navidromeTrackID: nil,
                    musicBrainzRecordingID: nil
                )
            }
        if let songsData = try? encoder.encode(songs) {
            try? songsData.write(to: folderURL.appendingPathComponent("songs.json"), options: .atomic)
        }

        if let discCG {
            Self.savePNG(discCG, to: folderURL.appendingPathComponent("disc.png"))
        }
        if let frontCoverCG {
            Self.savePNG(frontCoverCG, to: folderURL.appendingPathComponent("cover.png"))
        }
        if let backdropCG {
            Self.savePNG(backdropCG, to: folderURL.appendingPathComponent("backdrop.png"))
        }
    }

    // MARK: - Navidrome Server Catalog Snapshot

    public func saveCatalogSnapshot(
        albums: [DigitalAlbum],
        artists: [DigitalArtist],
        for config: NavidromeServerConfig
    ) {
        registerServerConfig(config)
        let namespace = Self.canonicalServerNamespace(baseURL: config.baseURL, username: config.username)
        let serverDir = serversDirectory.appendingPathComponent(namespace, isDirectory: true)
        try? FileManager.default.createDirectory(at: serverDir, withIntermediateDirectories: true)

        let snapshot = StoredCatalogSnapshot(
            serverNamespace: namespace,
            albums: albums.map { album in
                var summary = album
                summary.tracks = []
                return summary
            },
            artists: artists,
            updatedAt: Date()
        )
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: serverDir.appendingPathComponent("catalog.json"), options: .atomic)
        }
    }

    public func loadCatalogSnapshot(for config: NavidromeServerConfig) -> StoredCatalogSnapshot? {
        registerServerConfig(config)
        let namespace = Self.canonicalServerNamespace(baseURL: config.baseURL, username: config.username)
        let fileURL = serversDirectory
            .appendingPathComponent(namespace, isDirectory: true)
            .appendingPathComponent("catalog.json")
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(StoredCatalogSnapshot.self, from: data)
    }

    public func updateArchivedAlbumStats(_ album: DigitalAlbum) {
        let cacheKey = digitalAlbumCacheKey(for: album)
        guard let folderURL = existingDigitalSubfolder(forKey: cacheKey) else { return }
        let decoder = makeDecoder()
        let encoder = makeEncoder()

        let albumURL = folderURL.appendingPathComponent("album.json")
        if let albumData = try? Data(contentsOf: albumURL),
           let oldInfo = try? decoder.decode(StoredAlbumInfo.self, from: albumData) {
            let updatedInfo = StoredAlbumInfo(
                cacheKey: oldInfo.cacheKey,
                sourceAlbumID: oldInfo.sourceAlbumID,
                serverNamespace: oldInfo.serverNamespace,
                albumTitle: oldInfo.albumTitle,
                artistName: oldInfo.artistName,
                year: oldInfo.year,
                genre: oldInfo.genre,
                trackCount: oldInfo.trackCount,
                duration: oldInfo.duration,
                coverArtID: oldInfo.coverArtID,
                musicBrainzReleaseID: oldInfo.musicBrainzReleaseID,
                musicBrainzReleaseGroupID: oldInfo.musicBrainzReleaseGroupID,
                candidateReleaseIDs: oldInfo.candidateReleaseIDs,
                coverLookupDone: oldInfo.coverLookupDone,
                hasCompleteSongs: oldInfo.hasCompleteSongs,
                updatedAt: Date(),
                useOriginalSourceMetadata: oldInfo.useOriginalSourceMetadata,
                discLookupDone: oldInfo.discLookupDone,
                archivedAsNavidromeOriginal: oldInfo.archivedAsNavidromeOriginal,
                userRating: album.userRating,
                playCount: album.playCount,
                lastPlayed: album.lastPlayed,
                addedAt: oldInfo.addedAt ?? album.addedAt,
                isStarred: album.isStarred
            )
            if let encoded = try? encoder.encode(updatedInfo) {
                try? encoded.write(to: albumURL, options: .atomic)
            }
        }

        if !album.tracks.isEmpty {
            let songsURL = folderURL.appendingPathComponent("songs.json")
            if let songsData = try? Data(contentsOf: songsURL),
               let oldSongs = try? decoder.decode(StoredSongsFile.self, from: songsData) {
                let liveTracksByID = Dictionary(album.tracks.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
                let mergedTracks = oldSongs.digitalTracks.map { trk -> DigitalTrack in
                    guard let live = liveTracksByID[trk.id] else { return trk }
                    return trk.withPlaybackStats(
                        playCount: live.playCount,
                        lastPlayed: live.lastPlayed,
                        userRating: live.userRating,
                        isStarred: live.isStarred
                    )
                }
                let updatedSongs = StoredSongsFile(
                    songs: oldSongs.songs,
                    digitalTracks: mergedTracks,
                    resolvedTracks: oldSongs.resolvedTracks
                )
                if let encoded = try? encoder.encode(updatedSongs) {
                    try? encoded.write(to: songsURL, options: .atomic)
                }
            }
        }
    }

    public func saveStatsSnapshot(
        albumStatsByID: [String: NavidromeMediaStats],
        trackStatsByID: [String: NavidromeMediaStats],
        tracks: [DigitalTrack],
        for config: NavidromeServerConfig
    ) {
        registerServerConfig(config)
        let namespace = Self.canonicalServerNamespace(baseURL: config.baseURL, username: config.username)
        let serverDir = serversDirectory.appendingPathComponent(namespace, isDirectory: true)
        try? FileManager.default.createDirectory(at: serverDir, withIntermediateDirectories: true)

        let snapshot = StoredStatsSnapshot(
            serverNamespace: namespace,
            albumStatsByID: albumStatsByID,
            trackStatsByID: trackStatsByID,
            tracks: tracks,
            updatedAt: Date()
        )
        if let data = try? makeEncoder().encode(snapshot) {
            try? data.write(to: serverDir.appendingPathComponent("stats.json"), options: .atomic)
        }
    }

    public func loadStatsSnapshot(for config: NavidromeServerConfig) -> StoredStatsSnapshot? {
        registerServerConfig(config)
        let namespace = Self.canonicalServerNamespace(baseURL: config.baseURL, username: config.username)
        let fileURL = serversDirectory
            .appendingPathComponent(namespace, isDirectory: true)
            .appendingPathComponent("stats.json")
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? makeDecoder().decode(StoredStatsSnapshot.self, from: data)
    }

    /// Removes cached Navidrome server snapshots and Navidrome album metadata/artwork subfolders from disk,
    /// leaving local/SMB and Audio CD archives untouched.
    public func clearNavidromeDiskCache(for config: NavidromeServerConfig? = nil) {
        let fm = FileManager.default
        let targetNamespace: String? = config.map {
            registerServerConfig($0)
            return Self.canonicalServerNamespace(baseURL: $0.baseURL, username: $0.username)
        }

        if let targetNamespace {
            let serverDir = serversDirectory.appendingPathComponent(targetNamespace, isDirectory: true)
            try? fm.removeItem(at: serverDir)
        } else if let serverContents = try? fm.contentsOfDirectory(at: serversDirectory, includingPropertiesForKeys: nil) {
            for item in serverContents {
                try? fm.removeItem(at: item)
            }
        }

        let decoder = makeDecoder()
        lock.lock()
        var keysToRemove: [String] = []
        for (key, folderName) in folderNameByKey where key.hasPrefix("nav_") {
            let folderURL = albumsDirectory.appendingPathComponent(folderName, isDirectory: true)
            if let targetNamespace {
                let albumURL = folderURL.appendingPathComponent("album.json")
                if let data = try? Data(contentsOf: albumURL),
                   let info = try? decoder.decode(StoredAlbumInfo.self, from: data) {
                    if info.serverNamespace == targetNamespace {
                        try? fm.removeItem(at: folderURL)
                        keysToRemove.append(key)
                    }
                } else {
                    try? fm.removeItem(at: folderURL)
                    keysToRemove.append(key)
                }
            } else {
                try? fm.removeItem(at: folderURL)
                keysToRemove.append(key)
            }
        }
        for key in keysToRemove {
            folderNameByKey.removeValue(forKey: key)
        }
        if !keysToRemove.isEmpty {
            persistIndexLocked()
        }
        lock.unlock()
    }

    // MARK: - Subfolder Path Management & Image Helpers

    private func existingDigitalSubfolder(forKey key: String) -> URL? {
        lock.lock()
        let folderName = folderNameByKey[key]
        lock.unlock()

        if let folderName {
            let candidate = albumsDirectory.appendingPathComponent(folderName, isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private func ensureDigitalSubfolder(forKey key: String, artist: String, albumTitle: String) -> URL {
        if let existing = existingDigitalSubfolder(forKey: key) {
            return existing
        }

        let shortHash = String(key.suffix(8))
        let safeArtist = Self.sanitizeFolderComponent(artist, maxLength: 36, fallback: "Artist")
        let safeAlbum = Self.sanitizeFolderComponent(albumTitle, maxLength: 44, fallback: "Album")
        let folderName = "\(safeArtist) - \(safeAlbum) [\(shortHash)]"
        let folderURL = albumsDirectory.appendingPathComponent(folderName, isDirectory: true)

        lock.lock()
        if let raced = folderNameByKey[key] {
            let racedURL = albumsDirectory.appendingPathComponent(raced, isDirectory: true)
            try? FileManager.default.createDirectory(at: racedURL, withIntermediateDirectories: true)
            lock.unlock()
            return racedURL
        }
        folderNameByKey[key] = folderName
        try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        persistIndexLocked()
        lock.unlock()

        return folderURL
    }

    private func existingCDSubfolder(forKey key: String) -> URL? {
        lock.lock()
        let folderName = folderNameByKey[key]
        lock.unlock()
        if let folderName {
            let candidate = audioCDsDirectory.appendingPathComponent(folderName, isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private func ensureCDSubfolder(forKey key: String, artist: String?, albumTitle: String) -> URL {
        if let existing = existingCDSubfolder(forKey: key) {
            return existing
        }

        let shortHash = Self.sha1Hex(key, length: 8)
        let baseName: String
        if let artist, !artist.isEmpty {
            let safeArtist = Self.sanitizeFolderComponent(artist, maxLength: 32, fallback: "Artist")
            let safeTitle = Self.sanitizeFolderComponent(albumTitle, maxLength: 44, fallback: "Audio CD")
            baseName = "\(safeArtist) - \(safeTitle) [\(shortHash)]"
        } else {
            let safeTitle = Self.sanitizeFolderComponent(albumTitle, maxLength: 60, fallback: "Audio CD")
            baseName = "\(safeTitle) [\(shortHash)]"
        }
        let folderURL = audioCDsDirectory.appendingPathComponent(baseName, isDirectory: true)

        lock.lock()
        if let raced = folderNameByKey[key] {
            let racedURL = audioCDsDirectory.appendingPathComponent(raced, isDirectory: true)
            try? FileManager.default.createDirectory(at: racedURL, withIntermediateDirectories: true)
            lock.unlock()
            return racedURL
        }
        folderNameByKey[key] = baseName
        try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        persistIndexLocked()
        lock.unlock()

        return folderURL
    }

    private func migrateLegacyCDCacheIfNeeded(cacheKey: String, preferredTitle: String) -> URL? {
        let legacyMetaURL = legacyCacheDirectory.appendingPathComponent("\(cacheKey).json")
        let legacyDiscURL = legacyCacheDirectory.appendingPathComponent("\(cacheKey)_v3.png")
        let legacyCoverURL = legacyCacheDirectory.appendingPathComponent("\(cacheKey)_cover_v1.png")

        struct LegacyCDMeta: Codable {
            let albumTitle: String?
            let artistName: String?
            let trackTitlesByNumber: [Int: String]
            let releaseGroupID: String?
            let candidateReleaseIDs: [String]?
            let coverLookupDone: Bool?
        }

        guard let data = try? Data(contentsOf: legacyMetaURL),
              let legacyMeta = try? JSONDecoder().decode(LegacyCDMeta.self, from: data)
        else {
            return nil
        }

        let discCG = Self.loadCGImage(from: legacyDiscURL)
        let coverCG = Self.loadCGImage(from: legacyCoverURL)
        saveAudioCD(
            cacheKey: cacheKey,
            albumTitle: legacyMeta.albumTitle ?? preferredTitle,
            artistName: legacyMeta.artistName,
            trackTitlesByNumber: legacyMeta.trackTitlesByNumber,
            releaseGroupID: legacyMeta.releaseGroupID,
            candidateReleaseIDs: legacyMeta.candidateReleaseIDs,
            coverLookupDone: legacyMeta.coverLookupDone ?? false,
            discCG: discCG,
            frontCoverCG: coverCG,
            backdropCG: nil
        )
        return existingCDSubfolder(forKey: cacheKey)
    }

    private func persistIndexLocked() {
        if let encoded = try? JSONEncoder().encode(folderNameByKey) {
            try? encoded.write(to: indexFileURL, options: .atomic)
        }
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func sanitizeFolderComponent(_ raw: String, maxLength: Int, fallback: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleanedScalars = raw.unicodeScalars.map { scalar -> Character in
            if forbidden.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                return "-"
            }
            return Character(scalar)
        }
        var result = String(cleanedScalars)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". -"))
        if result.isEmpty {
            result = fallback
        }
        if result.count > maxLength {
            result = String(result.prefix(maxLength)).trimmingCharacters(in: CharacterSet(charactersIn: ". -"))
        }
        return result.isEmpty ? fallback : result
    }

    private static func sha1Hex(_ raw: String, length: Int) -> String {
        let digest = Insecure.SHA1.hash(data: Data(raw.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(length))
    }

    public static func loadCGImage(from url: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: url),
              let rep = NSBitmapImageRep(data: data),
              let cgImage = rep.cgImage
        else {
            return nil
        }
        return cgImage
    }

    public static func savePNG(_ cgImage: CGImage, to url: URL) {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return }
        try? pngData.write(to: url, options: .atomic)
    }
}
