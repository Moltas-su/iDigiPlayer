//
//  AudioCDDetector.swift
//  iDigiPlayer
//
//  Includes cddafs mount filtering and disc caching patterns adapted from CDPlayer (src/main/audio-cd.js):
//  Copyright (c) 2026 Kizarov3 — Licensed under the MIT License.
//

import Foundation
import AppKit
import Combine
import CryptoKit
import Darwin
import CoreGraphics
import CoreImage
import ImageIO

/// Discovers mounted Audio CD volumes (`cddafs`) and enumerates audio tracks
/// using `.TOC.plist` without triggering optical laser seeks or touching non-CD volumes.
@MainActor
public final class AudioCDDetector: ObservableObject {
    @Published public private(set) var isDiscDetected: Bool = false
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var discTitle: String = "No Audio CD Detected"
    @Published public private(set) var discID: String?
    @Published public private(set) var tableOfContents: CDTableOfContents?
    @Published public private(set) var mountedVolumeURL: URL?
    @Published public private(set) var tracks: [AudioCDTrack] = []
    @Published public private(set) var lastDetectionMessage: String = "Idle"
    @Published public private(set) var discArtwork: NSImage? = nil
    @Published public private(set) var albumFrontCover: NSImage? = nil
    @Published public private(set) var albumCoverBackdrop: NSImage? = nil
    @Published public var fetchOnlineMetadata: Bool {
        didSet {
            UserDefaults.standard.set(fetchOnlineMetadata, forKey: OpticalEngineDefaults.fetchOnlineMetadataKey)
            if fetchOnlineMetadata && isDiscDetected && (discArtwork == nil || albumCoverBackdrop == nil) {
                triggerOnlineMetadataAndArtworkLookup()
            }
        }
    }

    private struct CachedDisc: Sendable {
        let volumeURL: URL
        let discTitle: String
        let toc: CDTableOfContents?
        let tracks: [AudioCDTrack]
    }

    private var cachedDiscsByMountPath: [String: CachedDisc] = [:]
    private var isSimulatedFolderLoaded: Bool = false
    private var scanTask: Task<Void, Never>?
    private var metadataTask: Task<Void, Never>?

    public init() {
        if UserDefaults.standard.object(forKey: OpticalEngineDefaults.fetchOnlineMetadataKey) == nil {
            self.fetchOnlineMetadata = true
        } else {
            self.fetchOnlineMetadata = UserDefaults.standard.bool(forKey: OpticalEngineDefaults.fetchOnlineMetadataKey)
        }
        registerWorkspaceNotifications()
        NotificationCenter.default.addObserver(self, selector: #selector(ingestBecameIdle),
                                               name: OpticalIngestAccess.didBecomeIdle, object: nil)
        scanMountedVolumes()
    }

    deinit {
        scanTask?.cancel()
        metadataTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    /// Queries the kernel mount table (`getmntinfo` with `MNT_NOWAIT`) for `cddafs` mounts.
    /// This executes in microseconds in-memory, never touches `/dev` via Carbon VRefNum,
    /// and never accesses SMB network shares or unrelated external drives.
    nonisolated public static func activeCDDAMountURLs() -> [URL] {
        var mntbuf: UnsafeMutablePointer<statfs>?
        let count = Int(getmntinfo(&mntbuf, MNT_NOWAIT))
        guard let buf = mntbuf, count > 0 else {
            return []
        }

        var cddaURLs: [URL] = []
        for i in 0..<count {
            var entry = buf[i]
            let fstype = withUnsafePointer(to: &entry.f_fstypename.0) { String(cString: $0) }
            guard fstype == "cddafs" else { continue }
            let mountPath = withUnsafePointer(to: &entry.f_mntonname.0) { String(cString: $0) }
            if !mountPath.isEmpty {
                cddaURLs.append(URL(fileURLWithPath: mountPath, isDirectory: true))
            }
        }
        return cddaURLs
    }

    /// Scans for mounted `cddafs` Audio CDs asynchronously off the main thread.
    public func scanMountedVolumes(forceReload: Bool = false) {
        if OpticalIngestAccess.isActive {
            lastDetectionMessage = "Disc rescan deferred while RAM ingestion is active."
            return
        }
        if forceReload {
            cachedDiscsByMountPath.removeAll()
            isSimulatedFolderLoaded = false
        }

        let cddaMounts = Self.activeCDDAMountURLs()

        // Evict any cached mounts that are no longer present in the kernel mount table
        let activePaths = Set(cddaMounts.map(\.path))
        for cachedPath in cachedDiscsByMountPath.keys where !activePaths.contains(cachedPath) {
            cachedDiscsByMountPath.removeValue(forKey: cachedPath)
        }

        guard let primaryMount = cddaMounts.first else {
            if !isSimulatedFolderLoaded {
                applyEmptyState(message: "No mounted CD-DA volume found.")
            }
            return
        }

        // Fast path: if this exact mount was already parsed, restore from cache in 0 ms
        if !forceReload, let cached = cachedDiscsByMountPath[primaryMount.path] {
            applyDisc(cached, fromCache: true)
            return
        }

        isSimulatedFolderLoaded = false
        loadVolumeAsync(primaryMount, isSimulated: false)
    }

    /// Checks if a directory URL represents an Audio CD or contains playable CD tracks.
    nonisolated public static func isAudioCDVolume(_ url: URL) -> Bool {
        let tocPath = url.appendingPathComponent(".TOC.plist").path
        if FileManager.default.fileExists(atPath: tocPath) {
            return true
        }
        if let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) {
            return names.contains { name in
                guard !name.hasPrefix(".") else { return false }
                let ext = (name as NSString).pathExtension.lowercased()
                return ext == "aiff" || ext == "aif" || ext == "cda"
            }
        }
        return false
    }

    /// Synchronously or asynchronously loads tracks from a volume or test folder.
    public func loadTracks(from volumeURL: URL) {
        loadVolumeAsync(volumeURL, isSimulated: false)
    }

    /// Allows simulating an Audio CD from any local folder containing audio files.
    public func loadSimulatedFolder(_ folderURL: URL) {
        isSimulatedFolderLoaded = true
        loadVolumeAsync(folderURL, isSimulated: true)
    }

    /// Resets the current disc detection state.
    public func clearDisc() {
        scanTask?.cancel()
        metadataTask?.cancel()
        isSimulatedFolderLoaded = false
        if let currentPath = mountedVolumeURL?.path {
            cachedDiscsByMountPath.removeValue(forKey: currentPath)
        }
        applyEmptyState(message: "Cleared disc.")
    }

    // MARK: - Background Ingestion

    private func loadVolumeAsync(_ volumeURL: URL, isSimulated: Bool) {
        scanTask?.cancel()
        isScanning = true

        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            let scan = OpticalIngestAccess.metadata { Self.readDisc(at: volumeURL) }
            guard !Task.isCancelled else { return }
            guard let result = scan else {
                await MainActor.run { [weak self] in
                    self?.isScanning = false
                    self?.lastDetectionMessage = "Disc rescan deferred while RAM ingestion is active."
                }
                return
            }

            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.isScanning = false
                if let disc = result {
                    if !isSimulated {
                        self.cachedDiscsByMountPath[volumeURL.path] = disc
                    }
                    self.applyDisc(disc, fromCache: false)
                } else {
                    self.applyEmptyState(message: "Volume '\(volumeURL.lastPathComponent)' contains no playable audio tracks.")
                }
            }
        }
    }

    /// Reads `.TOC.plist` and directory entries off the main thread without opening `AVAudioPlayer`.
    nonisolated private static func readDisc(at volumeURL: URL) -> CachedDisc? {
        let fileManager = FileManager.default
        guard let entryNames = try? fileManager.contentsOfDirectory(atPath: volumeURL.path) else {
            return nil
        }

        let tocURL = volumeURL.appendingPathComponent(".TOC.plist")
        let toc = CDTOCParser.parse(tocFileURL: tocURL)

        let supportedExtensions: Set<String> = ["aiff", "aif", "wav"]
        let audioFilenames = entryNames.filter { name in
            guard !name.hasPrefix(".") else { return false }
            let ext = (name as NSString).pathExtension.lowercased()
            return supportedExtensions.contains(ext)
        }

        guard !audioFilenames.isEmpty else {
            return nil
        }

        // Natural numeric sort: "1 Good Morning.aiff", "2 Champion.aiff", ..., "14 Good Night.aiff"
        let sortedFilenames = audioFilenames.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }

        var filesByTrackNumber: [Int: String] = [:]
        for (idx, name) in sortedFilenames.enumerated() {
            let num = CDTOCParser.extractTrackNumber(from: name, fallback: idx + 1)
            if filesByTrackNumber[num] == nil {
                filesByTrackNumber[num] = name
            }
        }

        var loadedTracks: [AudioCDTrack] = []

        if let toc = toc, !toc.entries.isEmpty {
            // Fast & exact Red Book path: match TOC entries to AIFF files, zero audio file reads required
            loadedTracks.reserveCapacity(toc.entries.count)
            for (idx, entry) in toc.entries.enumerated() {
                let matchedName = filesByTrackNumber[entry.trackNumber]
                    ?? (idx < sortedFilenames.count ? sortedFilenames[idx] : nil)
                guard let filename = matchedName else { continue }

                let fileURL = volumeURL.appendingPathComponent(filename)
                let title = CDTOCParser.cleanTrackTitle(from: filename, trackNumber: entry.trackNumber)

                let track = AudioCDTrack(
                    trackNumber: entry.trackNumber,
                    title: title,
                    fileURL: fileURL,
                    duration: entry.duration,
                    startSector: entry.startSector,
                    sectorCount: entry.sectorCount,
                    hasPreEmphasis: entry.hasPreEmphasis,
                    sessionNumber: entry.sessionNumber
                )
                loadedTracks.append(track)
            }
        } else {
            // Simulated folder fallback (no .TOC.plist): inspect only 4 KB headers
            loadedTracks.reserveCapacity(sortedFilenames.count)
            for (idx, filename) in sortedFilenames.enumerated() {
                if Task.isCancelled { return nil }
                let trackNumber = CDTOCParser.extractTrackNumber(from: filename, fallback: idx + 1)
                let title = CDTOCParser.cleanTrackTitle(from: filename, trackNumber: trackNumber)
                let fileURL = volumeURL.appendingPathComponent(filename)
                let duration = CDPCMStreamDecoder.inspectFastDuration(of: fileURL) ?? 0.0

                let track = AudioCDTrack(
                    trackNumber: trackNumber,
                    title: title,
                    fileURL: fileURL,
                    duration: duration
                )
                loadedTracks.append(track)
            }
        }

        guard !loadedTracks.isEmpty else {
            return nil
        }

        return CachedDisc(
            volumeURL: volumeURL,
            discTitle: volumeURL.lastPathComponent,
            toc: toc,
            tracks: loadedTracks
        )
    }

    private func applyDisc(_ disc: CachedDisc, fromCache: Bool) {
        let sameDiscAlreadyActive = isDiscDetected
            && mountedVolumeURL == disc.volumeURL
            && tracks.count == disc.tracks.count
            && discID == disc.toc?.discID

        self.mountedVolumeURL = disc.volumeURL
        self.discTitle = disc.discTitle
        self.tableOfContents = disc.toc
        self.discID = disc.toc?.discID
        self.isDiscDetected = true

        if !sameDiscAlreadyActive {
            self.discArtwork = nil
            self.albumFrontCover = nil
            self.albumCoverBackdrop = nil
            self.tracks = disc.tracks
        }

        let enhancedSuffix = (disc.toc?.isEnhancedCD == true) ? " (Enhanced CD)" : ""
        self.lastDetectionMessage = "Loaded \(disc.tracks.count) tracks from '\(disc.discTitle)'\(enhancedSuffix)."

        if !sameDiscAlreadyActive || self.discArtwork == nil || self.albumFrontCover == nil || self.albumCoverBackdrop == nil {
            triggerOnlineMetadataAndArtworkLookup()
        }
    }

    private func applyEmptyState(message: String) {
        self.isDiscDetected = false
        self.isScanning = false
        self.discTitle = "No Audio CD Detected"
        self.discID = nil
        self.tableOfContents = nil
        self.mountedVolumeURL = nil
        self.discArtwork = nil
        self.albumFrontCover = nil
        self.albumCoverBackdrop = nil
        if !self.tracks.isEmpty {
            self.tracks = []
        }
        self.lastDetectionMessage = message
    }

    /// Queries local disk cache first, then MusicBrainz & Cover Art Archive ('Medium' disc scans & 'Front' cover art)
    /// off the main thread, aligning the CD center hole and pre-blurring the ambient cover backdrop before updating the UI.
    public func triggerOnlineMetadataAndArtworkLookup() {
        metadataTask?.cancel()
        guard fetchOnlineMetadata, isDiscDetected, !tracks.isEmpty else { return }

        let currentMountURL = mountedVolumeURL
        let currentTOC = tableOfContents
        let currentTitle = discTitle
        let currentTracks = tracks

        metadataTask = Task.detached(priority: .utility) { [weak self] in
            let result = await CDOnlineArtworkService.shared.resolveMetadataAndDiscArt(
                toc: currentTOC,
                fallbackAlbumTitle: currentTitle,
                existingTracks: currentTracks
            )
            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self] in
                guard let self = self,
                      self.isDiscDetected,
                      self.mountedVolumeURL == currentMountURL
                else {
                    return
                }

                if let resolvedAlbum = result.albumTitle,
                   !resolvedAlbum.isEmpty,
                   (self.discTitle == "Audio CD" || self.discTitle == "No Audio CD Detected" || self.discTitle == currentMountURL?.lastPathComponent) {
                    self.discTitle = resolvedAlbum
                }

                if !result.trackTitlesByNumber.isEmpty {
                    var updatedAnyTrack = false
                    let updatedTracks = self.tracks.map { track -> AudioCDTrack in
                        let isGeneric = track.title == "Track \(track.trackNumber)"
                            || track.title.lowercased().hasPrefix("audio track")
                        if isGeneric, let realTitle = result.trackTitlesByNumber[track.trackNumber], !realTitle.isEmpty {
                            updatedAnyTrack = true
                            return AudioCDTrack(
                                id: track.id,
                                trackNumber: track.trackNumber,
                                title: realTitle,
                                fileURL: track.fileURL,
                                duration: track.duration,
                                startSector: track.startSector,
                                sectorCount: track.sectorCount,
                                hasPreEmphasis: track.hasPreEmphasis,
                                sessionNumber: track.sessionNumber
                            )
                        }
                        return track
                    }
                    if updatedAnyTrack {
                        self.tracks = updatedTracks
                    }
                }

                if let art = result.discImage {
                    self.discArtwork = art
                }
                if let front = result.frontCoverImage {
                    self.albumFrontCover = front
                }
                if let backdrop = result.ambientCoverBackdrop {
                    self.albumCoverBackdrop = backdrop
                }
            }
        }
    }

    // MARK: - Workspace Mount Notifications

    private func registerWorkspaceNotifications() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self,
            selector: #selector(workspaceDidMount(_:)),
            name: NSWorkspace.didMountNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(workspaceDidUnmount(_:)),
            name: NSWorkspace.didUnmountNotification,
            object: nil
        )
    }

    @objc private func ingestBecameIdle() { scanMountedVolumes() }

    @objc private func workspaceDidMount(_ notification: Notification) {
        Task { @MainActor [weak self] in
            self?.scanMountedVolumes()
        }
    }

    @objc private func workspaceDidUnmount(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            if let unmountedURL = notification.userInfo?["NSWorkspaceVolumeURLKey"] as? URL,
               unmountedURL == self.mountedVolumeURL {
                self.clearDisc()
            } else {
                self.scanMountedVolumes()
            }
        }
    }
}

// MARK: - MusicBrainz & Cover Art Archive "Medium" Disc Artwork Service

public struct CDResolvedMetadataResult: @unchecked Sendable {
    public let albumTitle: String?
    public let artistName: String?
    public let trackTitlesByNumber: [Int: String]
    public let discImage: NSImage?
    public let frontCoverImage: NSImage?
    public let ambientCoverBackdrop: NSImage?
}

public struct MBResolvedTrackMetadata: Codable, Equatable, Sendable {
    public let discNumber: Int
    public let trackNumber: Int
    public let title: String
    public let artist: String?
    public let recordingID: String?

    public init(
        discNumber: Int,
        trackNumber: Int,
        title: String,
        artist: String? = nil,
        recordingID: String? = nil
    ) {
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.title = title
        self.artist = artist
        self.recordingID = recordingID
    }
}

public struct DigitalAlbumMusicBrainzResult: @unchecked Sendable {
    public let albumTitle: String?
    public let artistName: String?
    public let year: Int?
    public let genre: String?
    public let tracks: [MBResolvedTrackMetadata]
    public let releaseID: String?
    public let releaseGroupID: String?
    public let frontCoverImage: NSImage?
    public let discImage: NSImage?
    public let ambientCoverBackdrop: NSImage?
}

/// Summary of a MusicBrainz release returned by a manual album cover search.
public struct MBReleaseSearchSummary: Identifiable, Sendable {
    public let id: String
    public let releaseGroupID: String?
    public let albumTitle: String
    public let artistName: String
    public let releaseDate: String?
    public let releaseType: String?
    public let mediaFormat: String?
    public let trackCount: Int
    public let country: String?
    public let hasFrontCoverHint: Bool
    public let score: Int
}

/// Selectable Cover Art Archive album cover candidate fetched from MusicBrainz.
public struct MusicBrainzCoverCandidate: Identifiable, @unchecked Sendable {
    public let id: String
    public let releaseID: String
    public let releaseGroupID: String?
    public let albumTitle: String
    public let artistName: String
    public let releaseDate: String?
    public let releaseType: String?
    public let mediaFormat: String?
    public let trackCount: Int
    public let country: String?
    public let coverURL: URL
    public let discURL: URL?
    public let isPrimaryFront: Bool
    public let previewImage: NSImage
}

extension DigitalAlbum {
    /// Applies a resolved `DigitalAlbumMusicBrainzResult` overlay on top of this album's fields and tracks.
    public func applyingMusicBrainzOverlay(_ result: DigitalAlbumMusicBrainzResult) -> DigitalAlbum {
        applyingMusicBrainzOverlay(
            albumTitle: result.albumTitle,
            artistName: result.artistName,
            year: result.year,
            genre: result.genre,
            releaseID: result.releaseID,
            resolvedTracks: result.tracks.map {
                (
                    discNumber: $0.discNumber,
                    trackNumber: $0.trackNumber,
                    title: $0.title,
                    artist: $0.artist,
                    recordingID: $0.recordingID
                )
            }
        )
    }
}

private actor MusicBrainzRateLimiter {
    private var lastRequestTime: ContinuousClock.Instant?
    private let minimumInterval: Duration = .milliseconds(1100)

    func waitForTurn() async {
        let now = ContinuousClock.now
        if let last = lastRequestTime {
            let elapsed = now - last
            if elapsed < minimumInterval {
                try? await Task.sleep(for: minimumInterval - elapsed)
            }
        }
        lastRequestTime = ContinuousClock.now
    }
}

public final class CDOnlineArtworkService: @unchecked Sendable {
    public static let shared = CDOnlineArtworkService()

    private let session: URLSession
    private let archiveStore: MetadataArchiveStore
    private let mbRateLimiter = MusicBrainzRateLimiter()

    public init(archiveStore: MetadataArchiveStore = .shared, session: URLSession? = nil) {
        self.archiveStore = archiveStore
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 10.0
            config.timeoutIntervalForResource = 20.0
            config.httpAdditionalHeaders = [
                "User-Agent": "iDigiPlayer/1.0 (https://github.com/Moltas-su/iDigiPlayer; local-macos-cd-player)",
                "Accept": "application/json"
            ]
            self.session = URLSession(configuration: config)
        }
    }

    public func resolveMetadataAndDiscArt(
        toc: CDTableOfContents?,
        fallbackAlbumTitle: String,
        existingTracks: [AudioCDTrack]
    ) async -> CDResolvedMetadataResult {
        let cacheKey = Self.makeCacheKey(toc: toc, fallbackAlbumTitle: fallbackAlbumTitle, tracks: existingTracks)

        // 1. Check organized MetadataLibrary subfolder first (0 ms offline load for previously seen CDs)
        let loadedCD = archiveStore.loadAudioCD(cacheKey: cacheKey, preferredTitle: fallbackAlbumTitle)
        let cachedMeta = loadedCD?.metadata
        let cachedDiscCG = loadedCD?.discCG
        let cachedDiscImg = cachedDiscCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        let cachedCoverCG = loadedCD?.frontCoverCG
        let cachedBackdropCG = loadedCD?.backdropCG

        if let cachedDiscImg,
           (cachedCoverCG != nil || cachedMeta?.coverLookupDone == true) {
            let finalBackdropCG = cachedBackdropCG ?? (cachedCoverCG ?? cachedDiscCG).flatMap {
                DiscImageAligner.renderBlurredAmbientBackdrop(from: $0)
            }
            let ambientBackdrop = finalBackdropCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            let frontCoverImg = cachedCoverCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            return CDResolvedMetadataResult(
                albumTitle: cachedMeta?.albumTitle,
                artistName: cachedMeta?.artistName,
                trackTitlesByNumber: cachedMeta?.trackTitlesByNumber ?? [:],
                discImage: cachedDiscImg,
                frontCoverImage: frontCoverImg,
                ambientCoverBackdrop: ambientBackdrop
            )
        }

        // 2. Query MusicBrainz for Release Group, Release IDs, Album Title, and Track Titles
        var albumTitle: String? = cachedMeta?.albumTitle
        var artistName: String? = cachedMeta?.artistName
        var trackTitles: [Int: String] = cachedMeta?.trackTitlesByNumber ?? [:]
        var releaseGroupID: String? = cachedMeta?.releaseGroupID
        var candidateReleaseIDs: [String] = cachedMeta?.candidateReleaseIDs ?? []

        if releaseGroupID == nil && candidateReleaseIDs.isEmpty {
            if let toc = toc {
                // 2A. Exact Red Book MusicBrainz DiscID lookup
                if let discMatch = await queryMusicBrainzByDiscID(discID: toc.discID, tocString: toc.tocString, trackCount: existingTracks.count) {
                    albumTitle = discMatch.albumTitle ?? albumTitle
                    artistName = discMatch.artistName ?? artistName
                    if !discMatch.trackTitles.isEmpty {
                        trackTitles = discMatch.trackTitles
                    }
                    releaseGroupID = discMatch.releaseGroupID
                    candidateReleaseIDs.append(contentsOf: discMatch.releaseIDs)
                }
            }

            // 2B. Fallback: Search MusicBrainz by Album Title / Track Title if no DiscID match
            if releaseGroupID == nil && candidateReleaseIDs.isEmpty {
                let searchAlbum = (albumTitle ?? fallbackAlbumTitle).trimmingCharacters(in: .whitespacesAndNewlines)
                let nonGenericTracks = existingTracks
                    .map(\.title)
                    .filter { !$0.lowercased().hasPrefix("track ") && !$0.lowercased().hasPrefix("audio track") }

                if let searchMatch = await searchMusicBrainzReleaseGroup(albumTitle: searchAlbum, sampleTrackTitles: nonGenericTracks, trackCount: existingTracks.count) {
                    albumTitle = albumTitle ?? searchMatch.albumTitle
                    artistName = artistName ?? searchMatch.artistName
                    releaseGroupID = searchMatch.releaseGroupID
                }
            }

            // 3. Fetch all CD Releases in the Release Group (filtering for physical CD media, excluding CD-R)
            if let rgID = releaseGroupID {
                let groupReleases = await fetchCDReleasesInGroup(releaseGroupID: rgID)
                for id in groupReleases where !candidateReleaseIDs.contains(id) {
                    candidateReleaseIDs.append(id)
                }
            }
        }

        guard !Task.isCancelled, (!candidateReleaseIDs.isEmpty || releaseGroupID != nil) else {
            let finalBackdropCG = cachedBackdropCG ?? (cachedCoverCG ?? cachedDiscCG).flatMap {
                DiscImageAligner.renderBlurredAmbientBackdrop(from: $0)
            }
            if albumTitle != nil || !trackTitles.isEmpty {
                archiveStore.saveAudioCD(
                    cacheKey: cacheKey,
                    albumTitle: albumTitle ?? fallbackAlbumTitle,
                    artistName: artistName,
                    trackTitlesByNumber: trackTitles,
                    releaseGroupID: releaseGroupID,
                    candidateReleaseIDs: candidateReleaseIDs.isEmpty ? nil : candidateReleaseIDs,
                    coverLookupDone: cachedMeta?.coverLookupDone ?? false,
                    discCG: cachedDiscCG,
                    frontCoverCG: cachedCoverCG,
                    backdropCG: finalBackdropCG
                )
            }
            let frontCoverImg = cachedCoverCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            let ambientBackdrop = finalBackdropCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            return CDResolvedMetadataResult(
                albumTitle: albumTitle,
                artistName: artistName,
                trackTitlesByNumber: trackTitles,
                discImage: cachedDiscImg,
                frontCoverImage: frontCoverImg,
                ambientCoverBackdrop: ambientBackdrop
            )
        }

        // 4. Query Cover Art Archive for 'Medium' disc scan and 'Front' album cover
        let fetchedArt = await fetchDiscAndFrontArtwork(
            releaseIDs: Array(candidateReleaseIDs.prefix(10)),
            releaseGroupID: releaseGroupID,
            needsDiscImage: cachedDiscCG == nil,
            needsFrontCover: cachedCoverCG == nil
        )

        let finalDiscCG = cachedDiscCG ?? fetchedArt.alignedDiscCG
        let finalDiscImage: NSImage? = cachedDiscImg ?? finalDiscCG.map {
            NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
        }
        let finalCoverCG = cachedCoverCG ?? fetchedArt.frontCoverCG
        let backdropCG = cachedBackdropCG ?? (finalCoverCG ?? finalDiscCG).flatMap {
            DiscImageAligner.renderBlurredAmbientBackdrop(from: $0)
        }

        archiveStore.saveAudioCD(
            cacheKey: cacheKey,
            albumTitle: albumTitle ?? fallbackAlbumTitle,
            artistName: artistName,
            trackTitlesByNumber: trackTitles,
            releaseGroupID: releaseGroupID,
            candidateReleaseIDs: candidateReleaseIDs.isEmpty ? nil : candidateReleaseIDs,
            coverLookupDone: true,
            discCG: finalDiscCG,
            frontCoverCG: finalCoverCG,
            backdropCG: backdropCG
        )

        let frontCoverImg = finalCoverCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        let ambientBackdrop = backdropCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }

        return CDResolvedMetadataResult(
            albumTitle: albumTitle,
            artistName: artistName,
            trackTitlesByNumber: trackTitles,
            discImage: finalDiscImage,
            frontCoverImage: frontCoverImg,
            ambientCoverBackdrop: ambientBackdrop
        )
    }

    // MARK: - MusicBrainz Queries

    private struct MBDiscMatch {
        let albumTitle: String?
        let artistName: String?
        let trackTitles: [Int: String]
        let releaseGroupID: String?
        let releaseIDs: [String]
    }

    private func queryMusicBrainzByDiscID(discID: String, tocString: String, trackCount: Int) async -> MBDiscMatch? {
        // Try exact DiscID first, then fuzzy TOC sector lookup
        let urlsToTry: [URL] = [
            URL(string: "https://musicbrainz.org/ws/2/discid/\(discID)?inc=artists+recordings+release-groups&fmt=json"),
            URL(string: "https://musicbrainz.org/ws/2/discid/-?toc=\(tocString)&inc=artists+recordings+release-groups&fmt=json")
        ].compactMap { $0 }

        for url in urlsToTry {
            guard !Task.isCancelled else { return nil }
            guard let (data, resp) = try? await session.data(from: url),
                  let http = resp as? HTTPURLResponse,
                  http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let releases = json["releases"] as? [[String: Any]],
                  !releases.isEmpty
            else {
                continue
            }

            if let parsed = parseMusicBrainzReleases(releases, expectedTrackCount: trackCount) {
                return parsed
            }
        }
        return nil
    }

    private func parseMusicBrainzReleases(_ releases: [[String: Any]], expectedTrackCount: Int) -> MBDiscMatch? {
        guard let first = releases.first else { return nil }
        let title = first["title"] as? String
        let artistCredit = (first["artist-credit"] as? [[String: Any]])?.first
        let artistName = (artistCredit?["name"] as? String)
            ?? ((artistCredit?["artist"] as? [String: Any])?["name"] as? String)
        let rgID = (first["release-group"] as? [String: Any])?["id"] as? String

        var releaseIDs: [String] = []
        var trackTitles: [Int: String] = [:]

        for rel in releases {
            if let id = rel["id"] as? String {
                releaseIDs.append(id)
            }
            if trackTitles.isEmpty, let media = rel["media"] as? [[String: Any]] {
                for medium in media {
                    guard let tracks = medium["tracks"] as? [[String: Any]],
                          tracks.count == expectedTrackCount || expectedTrackCount == 0
                    else { continue }
                    for (idx, trk) in tracks.enumerated() {
                        let num = (trk["Position"] as? Int) ?? (trk["position"] as? Int) ?? (idx + 1)
                        if let tTitle = (trk["title"] as? String) ?? ((trk["recording"] as? [String: Any])?["title"] as? String),
                           !tTitle.isEmpty {
                            trackTitles[num] = tTitle
                        }
                    }
                    if !trackTitles.isEmpty { break }
                }
            }
        }

        let formattedAlbum: String?
        if let artist = artistName, let album = title, !artist.isEmpty, !album.isEmpty {
            formattedAlbum = "\(artist) — \(album)"
        } else {
            formattedAlbum = title
        }

        return MBDiscMatch(
            albumTitle: formattedAlbum,
            artistName: artistName,
            trackTitles: trackTitles,
            releaseGroupID: rgID,
            releaseIDs: releaseIDs
        )
    }

    // MARK: - Digital / Navidrome Album MusicBrainz Resolution

    private static func makeDigitalResult(from bundle: MetadataArchiveStore.LoadedDigitalAlbumBundle) -> DigitalAlbumMusicBrainzResult {
        let resolvedTracks = bundle.songs?.resolvedTracks ?? []
        let discImg = bundle.discCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        let frontImg = bundle.frontCoverCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        let finalBackdropCG = bundle.backdropCG ?? (bundle.frontCoverCG ?? bundle.discCG).flatMap {
            DiscImageAligner.renderBlurredAmbientBackdrop(from: $0)
        }
        let ambientBackdrop = finalBackdropCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }

        return DigitalAlbumMusicBrainzResult(
            albumTitle: bundle.info.albumTitle,
            artistName: bundle.info.artistName,
            year: bundle.info.year,
            genre: bundle.info.genre,
            tracks: resolvedTracks,
            releaseID: bundle.info.musicBrainzReleaseID,
            releaseGroupID: bundle.info.musicBrainzReleaseGroupID,
            frontCoverImage: frontImg,
            discImage: discImg,
            ambientCoverBackdrop: ambientBackdrop
        )
    }

    /// Fast 0 ms check returning already-cached MusicBrainz metadata and artwork for a digital album
    /// from its persistent per-album subfolder, if present on disk.
    public func cachedMetadataAndArtwork(for album: DigitalAlbum) -> DigitalAlbumMusicBrainzResult? {
        guard let bundle = archiveStore.loadDigitalAlbum(for: album),
              bundle.info.coverLookupDone,
              bundle.info.archivedAsNavidromeOriginal != true || bundle.info.useOriginalSourceMetadata == true
        else {
            return nil
        }
        return Self.makeDigitalResult(from: bundle)
    }

    /// Queries MusicBrainz using all song metadata from a Navidrome/digital album, then fetches
    /// Cover Art Archive Front cover, Medium CD disc scan (aligned via DiscImageAligner), and
    /// blurred ambient backdrop, persisting everything into a dedicated album subfolder.
    public func resolveMetadataAndArtwork(for album: DigitalAlbum) async -> DigitalAlbumMusicBrainzResult {
        if let bundle = archiveStore.loadDigitalAlbum(for: album),
           bundle.info.useOriginalSourceMetadata == true
            || (bundle.info.coverLookupDone && bundle.info.archivedAsNavidromeOriginal != true)
        {
            if !album.tracks.isEmpty && !bundle.info.hasCompleteSongs {
                let resolved = bundle.songs?.resolvedTracks ?? []
                let keepOriginal = bundle.info.useOriginalSourceMetadata == true
                let enriched = keepOriginal ? album : album.applyingMusicBrainzOverlay(
                    albumTitle: bundle.info.albumTitle,
                    artistName: bundle.info.artistName,
                    year: bundle.info.year,
                    genre: bundle.info.genre,
                    releaseID: bundle.info.musicBrainzReleaseID,
                    resolvedTracks: resolved.map { ($0.discNumber, $0.trackNumber, $0.title, $0.artist, $0.recordingID) }
                )
                archiveStore.saveDigitalAlbum(
                    enriched,
                    resolvedTracks: resolved,
                    releaseID: bundle.info.musicBrainzReleaseID,
                    releaseGroupID: bundle.info.musicBrainzReleaseGroupID,
                    candidateReleaseIDs: bundle.info.candidateReleaseIDs,
                    coverLookupDone: true,
                    frontCoverCG: bundle.frontCoverCG,
                    discCG: bundle.discCG,
                    backdropCG: bundle.backdropCG,
                    useOriginalSourceMetadata: keepOriginal,
                    discLookupDone: bundle.info.discLookupDone,
                    archivedAsNavidromeOriginal: bundle.info.archivedAsNavidromeOriginal ?? false
                )
            }
            return Self.makeDigitalResult(from: bundle)
        }

        let existingBundle = archiveStore.loadDigitalAlbum(for: album)
        let wasNavidromeOnlyArchive = existingBundle?.info.archivedAsNavidromeOriginal == true
            && existingBundle?.info.useOriginalSourceMetadata != true
        let cachedDiscCG = existingBundle?.discCG
        let cachedCoverCG = wasNavidromeOnlyArchive ? nil : existingBundle?.frontCoverCG
        let cachedBackdropCG = wasNavidromeOnlyArchive ? nil : existingBundle?.backdropCG

        var resolvedAlbumTitle: String? = wasNavidromeOnlyArchive ? nil : existingBundle?.info.albumTitle
        var resolvedArtistName: String? = wasNavidromeOnlyArchive ? nil : existingBundle?.info.artistName
        var resolvedYear: Int? = wasNavidromeOnlyArchive ? nil : existingBundle?.info.year
        var resolvedGenre: String? = wasNavidromeOnlyArchive ? nil : existingBundle?.info.genre
        var resolvedTracks = wasNavidromeOnlyArchive ? [] : (existingBundle?.songs?.resolvedTracks ?? [])
        var releaseID = wasNavidromeOnlyArchive ? nil : existingBundle?.info.musicBrainzReleaseID
        var releaseGroupID = existingBundle?.info.musicBrainzReleaseGroupID
        var candidateReleaseIDs = existingBundle?.info.candidateReleaseIDs ?? []

        if releaseID == nil && releaseGroupID == nil {
            if let match = await queryMusicBrainzForDigitalAlbum(album) {
                resolvedAlbumTitle = match.albumTitle ?? resolvedAlbumTitle
                resolvedArtistName = match.artistName ?? resolvedArtistName
                resolvedYear = match.year ?? resolvedYear
                resolvedGenre = match.genre ?? resolvedGenre
                if !match.tracks.isEmpty {
                    resolvedTracks = match.tracks
                }
                releaseID = match.releaseID
                releaseGroupID = match.releaseGroupID
                if !candidateReleaseIDs.contains(match.releaseID) {
                    candidateReleaseIDs.append(match.releaseID)
                }
            }

            if let rgID = releaseGroupID, !Task.isCancelled {
                let groupReleases = await fetchCDReleasesInGroup(releaseGroupID: rgID, includeNonCDFallback: true)
                for id in groupReleases where !candidateReleaseIDs.contains(id) {
                    candidateReleaseIDs.append(id)
                }
            }
        }

        guard !Task.isCancelled, (!candidateReleaseIDs.isEmpty || releaseGroupID != nil) else {
            if let reverted = archiveStore.loadDigitalAlbum(for: album),
               reverted.info.useOriginalSourceMetadata == true {
                return Self.makeDigitalResult(from: reverted)
            }
            let ambientCG = cachedBackdropCG ?? (cachedCoverCG ?? cachedDiscCG).flatMap {
                DiscImageAligner.renderBlurredAmbientBackdrop(from: $0)
            }
            if !Task.isCancelled {
                let enriched = album.applyingMusicBrainzOverlay(
                    albumTitle: resolvedAlbumTitle,
                    artistName: resolvedArtistName,
                    year: resolvedYear,
                    genre: resolvedGenre,
                    releaseID: releaseID,
                    resolvedTracks: resolvedTracks.map { ($0.discNumber, $0.trackNumber, $0.title, $0.artist, $0.recordingID) }
                )
                archiveStore.saveDigitalAlbum(
                    enriched,
                    resolvedTracks: resolvedTracks,
                    releaseID: releaseID,
                    releaseGroupID: releaseGroupID,
                    candidateReleaseIDs: candidateReleaseIDs.isEmpty ? nil : candidateReleaseIDs,
                    coverLookupDone: true,
                    frontCoverCG: cachedCoverCG,
                    discCG: cachedDiscCG,
                    backdropCG: ambientCG
                )
            }
            let ambientBackdrop = ambientCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            return DigitalAlbumMusicBrainzResult(
                albumTitle: resolvedAlbumTitle,
                artistName: resolvedArtistName,
                year: resolvedYear,
                genre: resolvedGenre,
                tracks: resolvedTracks,
                releaseID: releaseID,
                releaseGroupID: releaseGroupID,
                frontCoverImage: cachedCoverCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) },
                discImage: cachedDiscCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) },
                ambientCoverBackdrop: ambientBackdrop
            )
        }

        let fetchedArt = await fetchDiscAndFrontArtwork(
            releaseIDs: Array(candidateReleaseIDs.prefix(10)),
            releaseGroupID: releaseGroupID,
            needsDiscImage: cachedDiscCG == nil,
            needsFrontCover: cachedCoverCG == nil
        )

        if let reverted = archiveStore.loadDigitalAlbum(for: album),
           reverted.info.useOriginalSourceMetadata == true {
            return Self.makeDigitalResult(from: reverted)
        }

        let finalDiscCG = cachedDiscCG ?? fetchedArt.alignedDiscCG
        let finalCoverCG = cachedCoverCG ?? fetchedArt.frontCoverCG
        let ambientCG = cachedBackdropCG ?? (finalCoverCG ?? finalDiscCG).flatMap {
            DiscImageAligner.renderBlurredAmbientBackdrop(from: $0)
        }

        let enrichedForArchive = album.applyingMusicBrainzOverlay(
            albumTitle: resolvedAlbumTitle,
            artistName: resolvedArtistName,
            year: resolvedYear,
            genre: resolvedGenre,
            releaseID: releaseID,
            resolvedTracks: resolvedTracks.map { ($0.discNumber, $0.trackNumber, $0.title, $0.artist, $0.recordingID) }
        )

        archiveStore.saveDigitalAlbum(
            enrichedForArchive,
            resolvedTracks: resolvedTracks,
            releaseID: releaseID,
            releaseGroupID: releaseGroupID,
            candidateReleaseIDs: candidateReleaseIDs.isEmpty ? nil : candidateReleaseIDs,
            coverLookupDone: true,
            frontCoverCG: finalCoverCG,
            discCG: finalDiscCG,
            backdropCG: ambientCG
        )

        let ambientBackdrop = ambientCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }

        return DigitalAlbumMusicBrainzResult(
            albumTitle: resolvedAlbumTitle,
            artistName: resolvedArtistName,
            year: resolvedYear,
            genre: resolvedGenre,
            tracks: resolvedTracks,
            releaseID: releaseID,
            releaseGroupID: releaseGroupID,
            frontCoverImage: finalCoverCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) },
            discImage: finalDiscCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) },
            ambientCoverBackdrop: ambientBackdrop
        )
    }

    /// Queries MusicBrainz and Cover Art Archive ONLY for the aligned CD disc scan (`disc.png`),
    /// leaving the album's Navidrome metadata, tracklist, and front cover untouched.
    public func resolveDiscArtworkOnly(
        for album: DigitalAlbum,
        saveToArchive: Bool,
        existingFrontCoverCG: CGImage? = nil,
        existingBackdropCG: CGImage? = nil
    ) async -> (discImage: NSImage?, ambientBackdrop: NSImage?) {
        let existingBundle = saveToArchive ? archiveStore.loadDigitalAlbum(for: album) : nil
        if let existingBundle, existingBundle.info.discLookupDone == true || existingBundle.discCG != nil {
            let discImg = existingBundle.discCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            let finalFront = existingFrontCoverCG ?? existingBundle.frontCoverCG
            let finalBackdropCG = existingBackdropCG ?? existingBundle.backdropCG ?? (finalFront ?? existingBundle.discCG).flatMap {
                DiscImageAligner.renderBlurredAmbientBackdrop(from: $0)
            }
            let backdropImg = finalBackdropCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            return (discImg, backdropImg)
        }

        var releaseID = existingBundle?.info.musicBrainzReleaseID
        var releaseGroupID = existingBundle?.info.musicBrainzReleaseGroupID
        var candidateReleaseIDs = existingBundle?.info.candidateReleaseIDs ?? []

        if candidateReleaseIDs.isEmpty && releaseGroupID == nil {
            if let match = await queryMusicBrainzForDigitalAlbum(album) {
                releaseID = match.releaseID
                releaseGroupID = match.releaseGroupID
                if !candidateReleaseIDs.contains(match.releaseID) {
                    candidateReleaseIDs.append(match.releaseID)
                }
            }
            if let rgID = releaseGroupID, !Task.isCancelled {
                let groupReleases = await fetchCDReleasesInGroup(releaseGroupID: rgID, includeNonCDFallback: true)
                for id in groupReleases where !candidateReleaseIDs.contains(id) {
                    candidateReleaseIDs.append(id)
                }
            }
        }

        var alignedDiscCG: CGImage? = existingBundle?.discCG
        if alignedDiscCG == nil, !Task.isCancelled, (!candidateReleaseIDs.isEmpty || releaseGroupID != nil) {
            let fetchedArt = await fetchDiscAndFrontArtwork(
                releaseIDs: Array(candidateReleaseIDs.prefix(10)),
                releaseGroupID: releaseGroupID,
                needsDiscImage: true,
                needsFrontCover: false
            )
            alignedDiscCG = fetchedArt.alignedDiscCG
        }

        let frontCG = existingFrontCoverCG ?? existingBundle?.frontCoverCG
        let backdropCG = existingBackdropCG ?? existingBundle?.backdropCG ?? (frontCG ?? alignedDiscCG).flatMap {
            DiscImageAligner.renderBlurredAmbientBackdrop(from: $0)
        }

        if saveToArchive && !Task.isCancelled {
            archiveStore.saveDigitalAlbum(
                album,
                resolvedTracks: [],
                releaseID: releaseID ?? album.musicBrainzID,
                releaseGroupID: releaseGroupID,
                candidateReleaseIDs: candidateReleaseIDs.isEmpty ? nil : candidateReleaseIDs,
                coverLookupDone: true,
                frontCoverCG: frontCG,
                discCG: alignedDiscCG,
                backdropCG: backdropCG,
                clearExistingDiscIfNil: alignedDiscCG == nil,
                clearExistingResolvedTracks: true,
                useOriginalSourceMetadata: existingBundle?.info.useOriginalSourceMetadata ?? false,
                discLookupDone: true,
                archivedAsNavidromeOriginal: true
            )
        }

        let discImg = alignedDiscCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        let backdropImg = backdropCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        return (discImg, backdropImg)
    }

    // MARK: - Manual Alternative Album Cover Search & Selection

    /// Extracts structured release summaries (type: Album vs Single/EP, media format, year, track count)
    /// from MusicBrainz `/ws/2/release` search JSON and ranks them for cover picking.
    public static func parseCoverCandidateReleaseSummaries(
        _ releases: [[String: Any]],
        targetAlbum: String,
        targetArtist: String,
        expectedTrackCount: Int
    ) -> [MBReleaseSearchSummary] {
        let baseScores = Dictionary(
            uniqueKeysWithValues: rankSearchReleaseCandidates(
                releases,
                targetAlbum: targetAlbum,
                targetArtist: targetArtist,
                expectedTrackCount: expectedTrackCount
            ).map { ($0.id, $0.score) }
        )

        var summaries: [MBReleaseSearchSummary] = []
        summaries.reserveCapacity(releases.count)

        for rel in releases {
            guard let id = rel["id"] as? String else { continue }
            let title = ((rel["title"] as? String) ?? targetAlbum)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let artistName = formatArtistCredit(rel["artist-credit"]) ?? targetArtist
            let rg = rel["release-group"] as? [String: Any]
            let rgID = rg?["id"] as? String
            let primaryType = (rg?["primary-type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let secondaryTypes = (rg?["secondary-types"] as? [String]) ?? []
            let releaseType: String?
            if let primaryType, !primaryType.isEmpty {
                if let firstSecondary = secondaryTypes.first, !firstSecondary.isEmpty {
                    releaseType = "\(primaryType) · \(firstSecondary)"
                } else {
                    releaseType = primaryType
                }
            } else {
                releaseType = secondaryTypes.first
            }

            let media = (rel["media"] as? [[String: Any]]) ?? []
            let trackCount = media.reduce(0) { sum, m in
                sum + ((m["track-count"] as? Int) ?? (m["tracks"] as? [[String: Any]])?.count ?? 0)
            }
            var seenFormats: [String] = []
            for m in media {
                if let fmt = (m["format"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !fmt.isEmpty,
                   !seenFormats.contains(fmt) {
                    seenFormats.append(fmt)
                }
            }
            let mediaFormat = seenFormats.isEmpty ? nil : seenFormats.joined(separator: " + ")

            let rawDate = (rel["date"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let releaseDate = (rawDate?.isEmpty == false) ? rawDate : nil
            let country = (rel["country"] as? String).flatMap { $0.isEmpty ? nil : $0 }

            let caa = rel["cover-art-archive"] as? [String: Any]
            let hasFrontHint = (caa?["front"] as? Bool) == true || ((caa?["count"] as? Int) ?? 0) > 0

            var score = baseScores[id] ?? 0
            if hasFrontHint {
                score += 20
            }
            if let primaryType {
                if expectedTrackCount > 3 {
                    if primaryType == "Album" && secondaryTypes.isEmpty {
                        score += 18
                    } else if primaryType == "Single" {
                        score -= 10
                    }
                } else if expectedTrackCount == 1, primaryType == "Single" {
                    score += 8
                }
            }

            summaries.append(
                MBReleaseSearchSummary(
                    id: id,
                    releaseGroupID: rgID,
                    albumTitle: title.isEmpty ? targetAlbum : title,
                    artistName: artistName,
                    releaseDate: releaseDate,
                    releaseType: releaseType,
                    mediaFormat: mediaFormat,
                    trackCount: trackCount,
                    country: country,
                    hasFrontCoverHint: hasFrontHint,
                    score: score
                )
            )
        }

        return summaries.sorted { lhs, rhs in
            if lhs.hasFrontCoverHint != rhs.hasFrontCoverHint {
                return lhs.hasFrontCoverHint && !rhs.hasFrontCoverHint
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return (lhs.releaseDate ?? "9999") < (rhs.releaseDate ?? "9999")
        }
    }

    private static func stripEditionDecorations(_ title: String) -> String {
        let stripped = title.replacingOccurrences(
            of: #"\s*(\([^)]*(deluxe|remaster|edition|version|expanded|bonus|single|ep|explicit|clean)[^)]*\)|\[[^\]]*\])"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Searches MusicBrainz + Cover Art Archive for alternative release covers matching an album
    /// (or custom album/artist search terms) so the user can manually inspect and choose one.
    public func fetchAlternativeCoverCandidates(
        for album: DigitalAlbum,
        albumQueryOverride: String? = nil,
        artistQueryOverride: String? = nil
    ) async -> [MusicBrainzCoverCandidate] {
        let rawAlbumQuery = (albumQueryOverride ?? album.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let rawArtistQuery = (artistQueryOverride ?? Self.dominantArtist(for: album)).trimmingCharacters(in: .whitespacesAndNewlines)

        let cleanAlbum = Self.cleanQueryTerm(rawAlbumQuery)
        let strippedCleanAlbum = Self.cleanQueryTerm(Self.stripEditionDecorations(rawAlbumQuery))
        let cleanArtist = Self.cleanQueryTerm(rawArtistQuery)
        let expectedTrackCount = album.tracks.isEmpty ? album.trackCount : album.tracks.count

        let hasAlbumName = !cleanAlbum.isEmpty && cleanAlbum.caseInsensitiveCompare("Unknown Album") != .orderedSame
        let hasArtistName = !cleanArtist.isEmpty && cleanArtist.caseInsensitiveCompare("Unknown Artist") != .orderedSame

        var searchQueries: [String] = []
        if hasAlbumName && hasArtistName {
            searchQueries.append("release:\"\(cleanAlbum)\" AND artist:\"\(cleanArtist)\"")
            if !strippedCleanAlbum.isEmpty && strippedCleanAlbum.caseInsensitiveCompare(cleanAlbum) != .orderedSame {
                searchQueries.append("release:\"\(strippedCleanAlbum)\" AND artist:\"\(cleanArtist)\"")
            }
            searchQueries.append("release:(\(cleanAlbum)) AND artist:(\(cleanArtist))")
        } else if hasAlbumName {
            searchQueries.append("release:\"\(cleanAlbum)\"")
            searchQueries.append("release:(\(cleanAlbum))")
        } else if hasArtistName {
            searchQueries.append("artist:\"\(cleanArtist)\"")
        }

        var summariesByID: [String: MBReleaseSearchSummary] = [:]
        for query in searchQueries {
            guard !Task.isCancelled,
                  let escaped = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let searchURL = URL(string: "https://musicbrainz.org/ws/2/release?query=\(escaped)&fmt=json&limit=25"),
                  let json = await fetchMusicBrainzJSON(url: searchURL),
                  let releases = json["releases"] as? [[String: Any]]
            else {
                continue
            }

            let parsed = Self.parseCoverCandidateReleaseSummaries(
                releases,
                targetAlbum: rawAlbumQuery.isEmpty ? album.title : rawAlbumQuery,
                targetArtist: rawArtistQuery.isEmpty ? album.artist : rawArtistQuery,
                expectedTrackCount: expectedTrackCount
            )
            for summary in parsed {
                if let existing = summariesByID[summary.id] {
                    if summary.score > existing.score {
                        summariesByID[summary.id] = summary
                    }
                } else {
                    summariesByID[summary.id] = summary
                }
            }

            let caaCount = summariesByID.values.filter(\.hasFrontCoverHint).count
            if caaCount >= 8 {
                break
            }
        }

        let orderedReleases = summariesByID.values.sorted { lhs, rhs in
            if lhs.hasFrontCoverHint != rhs.hasFrontCoverHint {
                return lhs.hasFrontCoverHint && !rhs.hasFrontCoverHint
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return (lhs.releaseDate ?? "9999") < (rhs.releaseDate ?? "9999")
        }

        let releasesToInspect = Array(orderedReleases.prefix(14))
        guard !releasesToInspect.isEmpty else { return [] }

        var fetchedGroups: [(order: Int, items: [MusicBrainzCoverCandidate])] = []
        await withTaskGroup(of: (Int, [MusicBrainzCoverCandidate]).self) { group in
            for (index, summary) in releasesToInspect.enumerated() {
                group.addTask { [session] in
                    let items = await Self.fetchCoverCandidatesForRelease(summary, session: session)
                    return (index, items)
                }
            }

            for await result in group {
                if !result.1.isEmpty {
                    fetchedGroups.append(result)
                }
            }
        }

        var flattened: [MusicBrainzCoverCandidate] = []
        var seenCoverURLs: Set<String> = []
        for group in fetchedGroups.sorted(by: { $0.order < $1.order }) {
            for candidate in group.items {
                if seenCoverURLs.insert(candidate.coverURL.absoluteString).inserted {
                    flattened.append(candidate)
                }
            }
        }
        return Array(flattened.prefix(24))
    }

    private static func fetchCoverCandidatesForRelease(
        _ summary: MBReleaseSearchSummary,
        session: URLSession
    ) async -> [MusicBrainzCoverCandidate] {
        guard !Task.isCancelled,
              let indexURL = URL(string: "https://coverartarchive.org/release/\(summary.id)"),
              let (data, resp) = try? await session.data(from: indexURL),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let images = json["images"] as? [[String: Any]]
        else {
            return []
        }

        let anyMedium = images.first { img in
            let types = (img["types"] as? [String]) ?? []
            return types.contains("Medium")
        }
        let discURL: URL? = anyMedium.flatMap { chosen in
            let thumbs = (chosen["thumbnails"] as? [String: Any]) ?? [:]
            let raw = (thumbs["1200"] as? String)
                ?? (thumbs["large"] as? String)
                ?? (thumbs["500"] as? String)
                ?? (chosen["image"] as? String)
            return raw.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://")) }
        }

        var frontEntries = images.filter { img in
            if (img["front"] as? Bool) == true { return true }
            let types = (img["types"] as? [String]) ?? []
            return types.contains("Front")
        }
        if frontEntries.isEmpty, let firstImage = images.first {
            frontEntries = [firstImage]
        }

        var results: [MusicBrainzCoverCandidate] = []
        for (idx, img) in frontEntries.prefix(2).enumerated() {
            guard !Task.isCancelled else { break }
            let thumbs = (img["thumbnails"] as? [String: Any]) ?? [:]
            let fullRaw = (thumbs["500"] as? String)
                ?? (thumbs["large"] as? String)
                ?? (img["image"] as? String)
            let previewRaw = (thumbs["250"] as? String)
                ?? (thumbs["small"] as? String)
                ?? fullRaw

            guard let fullRaw,
                  let fullURL = URL(string: fullRaw.replacingOccurrences(of: "http://", with: "https://")),
                  let previewRaw,
                  let previewURL = URL(string: previewRaw.replacingOccurrences(of: "http://", with: "https://")),
                  let (imgData, imgResp) = try? await session.data(from: previewURL),
                  (imgResp as? HTTPURLResponse)?.statusCode == 200,
                  let nsPreview = NSImage(data: imgData)
            else {
                continue
            }

            let imageID = (img["id"] as? Int).map(String.init)
                ?? (img["id"] as? String)
                ?? String(idx)

            results.append(
                MusicBrainzCoverCandidate(
                    id: "\(summary.id)_\(imageID)",
                    releaseID: summary.id,
                    releaseGroupID: summary.releaseGroupID,
                    albumTitle: summary.albumTitle,
                    artistName: summary.artistName,
                    releaseDate: summary.releaseDate,
                    releaseType: summary.releaseType,
                    mediaFormat: summary.mediaFormat,
                    trackCount: summary.trackCount,
                    country: summary.country,
                    coverURL: fullURL,
                    discURL: discURL,
                    isPrimaryFront: (img["front"] as? Bool) == true || idx == 0,
                    previewImage: nsPreview
                )
            )
        }
        return results
    }

    /// Downloads the user's manually chosen MusicBrainz cover (and optional disc scan / release metadata),
    /// renders a fresh ambient backdrop, and persists everything into the album's archive subfolder.
    public func applySelectedCoverCandidate(
        _ candidate: MusicBrainzCoverCandidate,
        to album: DigitalAlbum,
        updateMetadata: Bool = false,
        saveToArchive: Bool = true
    ) async -> DigitalAlbumMusicBrainzResult {
        let fullCoverCG = await downloadCGImage(from: candidate.coverURL)
            ?? candidate.previewImage.cgImage(forProposedRect: nil, context: nil, hints: nil)

        var rawDiscCG: CGImage?
        if let discURL = candidate.discURL {
            rawDiscCG = await downloadCGImage(from: discURL)
        }
        let alignedDiscCG = rawDiscCG.map { DiscImageAligner.alignAndCropDiscImage($0) }

        let existingBundle = saveToArchive ? archiveStore.loadDigitalAlbum(for: album) : nil
        var resolvedAlbumTitle: String? = existingBundle?.info.albumTitle
        var resolvedArtistName: String? = existingBundle?.info.artistName
        var resolvedYear: Int? = existingBundle?.info.year
        var resolvedGenre: String? = existingBundle?.info.genre
        var resolvedTracks = existingBundle?.songs?.resolvedTracks ?? []
        var releaseGroupID = candidate.releaseGroupID ?? existingBundle?.info.musicBrainzReleaseGroupID

        if updateMetadata {
            if let lookupURL = URL(string: "https://musicbrainz.org/ws/2/release/\(candidate.releaseID)?inc=artists+recordings+release-groups+genres+tags&fmt=json"),
               let json = await fetchMusicBrainzJSON(url: lookupURL),
               let parsed = Self.parseDigitalReleaseJSON(json) {
                resolvedAlbumTitle = parsed.albumTitle ?? candidate.albumTitle
                resolvedArtistName = parsed.artistName ?? candidate.artistName
                resolvedYear = parsed.year ?? resolvedYear
                resolvedGenre = parsed.genre ?? resolvedGenre
                if !parsed.tracks.isEmpty {
                    resolvedTracks = parsed.tracks
                }
                releaseGroupID = parsed.releaseGroupID ?? releaseGroupID
            } else {
                resolvedAlbumTitle = candidate.albumTitle
                resolvedArtistName = candidate.artistName
                if let date = candidate.releaseDate, let parsedYear = Self.parseYear(from: date) {
                    resolvedYear = parsedYear
                }
            }
        }

        let ambientCG = (fullCoverCG ?? alignedDiscCG).flatMap {
            DiscImageAligner.renderBlurredAmbientBackdrop(from: $0)
        }

        let enrichedForArchive = album.applyingMusicBrainzOverlay(
            albumTitle: resolvedAlbumTitle,
            artistName: resolvedArtistName,
            year: resolvedYear,
            genre: resolvedGenre,
            releaseID: candidate.releaseID,
            resolvedTracks: resolvedTracks.map { ($0.discNumber, $0.trackNumber, $0.title, $0.artist, $0.recordingID) }
        )

        if saveToArchive {
            archiveStore.saveDigitalAlbum(
                enrichedForArchive,
                resolvedTracks: resolvedTracks,
                releaseID: candidate.releaseID,
                releaseGroupID: releaseGroupID,
                candidateReleaseIDs: existingBundle?.info.candidateReleaseIDs,
                coverLookupDone: true,
                frontCoverCG: fullCoverCG,
                discCG: alignedDiscCG,
                backdropCG: ambientCG,
                clearExistingDiscIfNil: candidate.discURL == nil,
                useOriginalSourceMetadata: false,
                discLookupDone: alignedDiscCG != nil,
                archivedAsNavidromeOriginal: false
            )
        }

        return DigitalAlbumMusicBrainzResult(
            albumTitle: resolvedAlbumTitle,
            artistName: resolvedArtistName,
            year: resolvedYear,
            genre: resolvedGenre,
            tracks: resolvedTracks,
            releaseID: candidate.releaseID,
            releaseGroupID: releaseGroupID,
            frontCoverImage: fullCoverCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) },
            discImage: alignedDiscCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) },
            ambientCoverBackdrop: ambientCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        )
    }

    public struct MBDigitalReleaseMatch: Sendable {
        public let releaseID: String
        public let releaseGroupID: String?
        public let albumTitle: String?
        public let artistName: String?
        public let year: Int?
        public let genre: String?
        public let tracks: [MBResolvedTrackMetadata]
    }

    private func fetchMusicBrainzJSON(url: URL) async -> [String: Any]? {
        for attempt in 0..<2 {
            guard !Task.isCancelled else { return nil }
            await mbRateLimiter.waitForTurn()
            guard !Task.isCancelled else { return nil }
            guard let (data, resp) = try? await session.data(from: url),
                  let http = resp as? HTTPURLResponse
            else {
                continue
            }
            if http.statusCode == 200 {
                return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
            if (http.statusCode == 503 || http.statusCode == 429) && attempt == 0 {
                try? await Task.sleep(for: .milliseconds(1300))
                continue
            }
            return nil
        }
        return nil
    }

    private func queryMusicBrainzForDigitalAlbum(_ album: DigitalAlbum) async -> MBDigitalReleaseMatch? {
        let expectedTrackCount = album.tracks.isEmpty ? album.trackCount : album.tracks.count

        // 1. Direct Release MBID lookup if Navidrome provided a valid UUID
        if let mbid = album.musicBrainzID?.trimmingCharacters(in: .whitespacesAndNewlines),
           UUID(uuidString: mbid) != nil,
           let lookupURL = URL(string: "https://musicbrainz.org/ws/2/release/\(mbid)?inc=artists+recordings+release-groups+genres+tags&fmt=json"),
           let json = await fetchMusicBrainzJSON(url: lookupURL),
           let parsed = Self.parseDigitalReleaseJSON(json) {
            if expectedTrackCount == 0 || parsed.tracks.count == expectedTrackCount || abs(parsed.tracks.count - expectedTrackCount) <= 2 {
                return parsed
            }
        }

        // 2. Search MusicBrainz releases using Album + Artist + All Song Hints
        let cleanAlbum = Self.cleanQueryTerm(album.title)
        let dominantArtist = Self.dominantArtist(for: album)
        let cleanArtist = Self.cleanQueryTerm(dominantArtist)

        var candidateQueries: [String] = []
        let hasAlbumName = !cleanAlbum.isEmpty && cleanAlbum.caseInsensitiveCompare("Unknown Album") != .orderedSame
        let hasArtistName = !cleanArtist.isEmpty && cleanArtist.caseInsensitiveCompare("Unknown Artist") != .orderedSame

        if hasAlbumName && hasArtistName {
            candidateQueries.append("release:\"\(cleanAlbum)\" AND artist:\"\(cleanArtist)\"")
        }
        if let firstDistinctTrack = album.tracks.first(where: {
            let low = $0.title.lowercased()
            return !low.isEmpty && !low.hasPrefix("track ") && !low.hasPrefix("audio track")
        }) {
            let cleanTrack = Self.cleanQueryTerm(firstDistinctTrack.title)
            if !cleanTrack.isEmpty && hasArtistName {
                candidateQueries.append("recording:\"\(cleanTrack)\" AND artist:\"\(cleanArtist)\"")
            } else if !cleanTrack.isEmpty && expectedTrackCount > 0 {
                candidateQueries.append("recording:\"\(cleanTrack)\" AND tracks:\(expectedTrackCount)")
            }
        }
        if hasAlbumName {
            candidateQueries.append("release:\"\(cleanAlbum)\"")
        }

        var scoredCandidates: [(id: String, score: Int)] = []
        for query in candidateQueries {
            guard !Task.isCancelled,
                  let escaped = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let searchURL = URL(string: "https://musicbrainz.org/ws/2/release?query=\(escaped)&fmt=json&limit=10"),
                  let json = await fetchMusicBrainzJSON(url: searchURL),
                  let releases = json["releases"] as? [[String: Any]],
                  !releases.isEmpty
            else {
                continue
            }

            scoredCandidates = Self.rankSearchReleaseCandidates(
                releases,
                targetAlbum: album.title,
                targetArtist: dominantArtist,
                expectedTrackCount: expectedTrackCount
            )
            if let top = scoredCandidates.first, top.score >= 30 {
                break
            }
        }

        // 3. Lookup full release details (tracks, recordings, release-group, genres, dates)
        for candidate in scoredCandidates.prefix(2) {
            guard !Task.isCancelled,
                  let lookupURL = URL(string: "https://musicbrainz.org/ws/2/release/\(candidate.id)?inc=artists+recordings+release-groups+genres+tags&fmt=json"),
                  let json = await fetchMusicBrainzJSON(url: lookupURL),
                  let parsed = Self.parseDigitalReleaseJSON(json)
            else {
                continue
            }
            return parsed
        }
        return nil
    }

    public static func rankSearchReleaseCandidates(
        _ releases: [[String: Any]],
        targetAlbum: String,
        targetArtist: String,
        expectedTrackCount: Int
    ) -> [(id: String, score: Int)] {
        let normTargetAlbum = normalizeForMatch(targetAlbum)
        let normTargetArtist = normalizeForMatch(targetArtist)

        return releases.compactMap { rel -> (id: String, score: Int)? in
            guard let id = rel["id"] as? String else { return nil }
            var score = 0

            let relTitle = normalizeForMatch((rel["title"] as? String) ?? "")
            if !normTargetAlbum.isEmpty {
                if relTitle == normTargetAlbum {
                    score += 40
                } else if relTitle.contains(normTargetAlbum) || normTargetAlbum.contains(relTitle) {
                    score += 22
                }
            }

            let relArtist = normalizeForMatch(formatArtistCredit(rel["artist-credit"]) ?? "")
            if !normTargetArtist.isEmpty {
                if relArtist == normTargetArtist {
                    score += 35
                } else if relArtist.contains(normTargetArtist) || normTargetArtist.contains(relArtist) {
                    score += 18
                }
            }

            let media = (rel["media"] as? [[String: Any]]) ?? []
            let totalTracks = media.reduce(0) { sum, m in
                sum + ((m["track-count"] as? Int) ?? (m["tracks"] as? [[String: Any]])?.count ?? 0)
            }
            if expectedTrackCount > 0 && totalTracks > 0 {
                if totalTracks == expectedTrackCount {
                    score += 50
                } else if abs(totalTracks - expectedTrackCount) <= 2 {
                    score += 18
                } else {
                    score -= 15
                }
            }

            if (rel["status"] as? String) == "Official" {
                score += 10
            }
            let hasStandardMedia = media.contains { m in
                let fmt = (m["format"] as? String) ?? ""
                return fmt.contains("CD") || fmt == "Digital Media"
            }
            if hasStandardMedia {
                score += 6
            }
            if let caa = rel["cover-art-archive"] as? [String: Any],
               ((caa["front"] as? Bool) == true || ((caa["count"] as? Int) ?? 0) > 0) {
                score += 6
            }

            return (id: id, score: score)
        }
        .sorted { $0.score > $1.score }
    }

    public static func parseDigitalReleaseJSON(_ json: [String: Any]) -> MBDigitalReleaseMatch? {
        guard let releaseID = json["id"] as? String else { return nil }
        let rawTitle = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let artistName = formatArtistCredit(json["artist-credit"])

        let releaseGroup = json["release-group"] as? [String: Any]
        let rgID = releaseGroup?["id"] as? String

        let firstReleaseDate = (releaseGroup?["first-release-date"] as? String) ?? ""
        let releaseDate = (json["date"] as? String) ?? ""
        let year = parseYear(from: firstReleaseDate) ?? parseYear(from: releaseDate)

        let genre = extractTopGenre(from: json) ?? extractTopGenre(from: releaseGroup)

        var resolvedTracks: [MBResolvedTrackMetadata] = []
        if let media = json["media"] as? [[String: Any]] {
            for (mediumIdx, medium) in media.enumerated() {
                let discNumber = (medium["position"] as? Int) ?? (mediumIdx + 1)
                guard let rawTracks = medium["tracks"] as? [[String: Any]] else { continue }
                for (trackIdx, trk) in rawTracks.enumerated() {
                    let trackNumber = (trk["position"] as? Int)
                        ?? (trk["Position"] as? Int)
                        ?? Int((trk["number"] as? String) ?? "")
                        ?? (trackIdx + 1)
                    let recording = trk["recording"] as? [String: Any]
                    let title = ((trk["title"] as? String) ?? (recording?["title"] as? String) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty else { continue }
                    let trackArtist = formatArtistCredit(trk["artist-credit"])
                        ?? formatArtistCredit(recording?["artist-credit"])
                        ?? artistName
                    let recordingID = recording?["id"] as? String
                    resolvedTracks.append(
                        MBResolvedTrackMetadata(
                            discNumber: discNumber,
                            trackNumber: trackNumber,
                            title: title,
                            artist: trackArtist,
                            recordingID: recordingID
                        )
                    )
                }
            }
        }

        return MBDigitalReleaseMatch(
            releaseID: releaseID,
            releaseGroupID: rgID,
            albumTitle: (rawTitle?.isEmpty == false) ? rawTitle : nil,
            artistName: artistName,
            year: year,
            genre: genre,
            tracks: resolvedTracks
        )
    }

    private static func formatArtistCredit(_ raw: Any?) -> String? {
        guard let credits = raw as? [[String: Any]], !credits.isEmpty else { return nil }
        var output = ""
        for entry in credits {
            let name = (entry["name"] as? String)
                ?? ((entry["artist"] as? [String: Any])?["name"] as? String)
                ?? ""
            let joinPhrase = (entry["joinphrase"] as? String) ?? ""
            output += name + joinPhrase
        }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseYear(from dateString: String) -> Int? {
        let prefix = String(dateString.prefix(4))
        guard prefix.count == 4, let yr = Int(prefix), (1900...2100).contains(yr) else {
            return nil
        }
        return yr
    }

    private static func extractTopGenre(from dict: [String: Any]?) -> String? {
        guard let dict else { return nil }
        let items = (dict["genres"] as? [[String: Any]]) ?? (dict["tags"] as? [[String: Any]]) ?? []
        let best = items
            .compactMap { item -> (name: String, count: Int)? in
                guard let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty
                else { return nil }
                return (name, (item["count"] as? Int) ?? 1)
            }
            .sorted { $0.count > $1.count }
            .first
        return best?.name.localizedCapitalized
    }

    private static func dominantArtist(for album: DigitalAlbum) -> String {
        let trimmed = album.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed.caseInsensitiveCompare("Unknown Artist") != .orderedSame {
            return trimmed
        }
        var counts: [String: Int] = [:]
        for trk in album.tracks {
            let candidate = trk.albumArtist.isEmpty ? trk.artist : trk.albumArtist
            if !candidate.isEmpty && candidate.caseInsensitiveCompare("Unknown Artist") != .orderedSame {
                counts[candidate, default: 0] += 1
            }
        }
        return counts.max(by: { $0.value < $1.value })?.key ?? trimmed
    }

    private static func cleanQueryTerm(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: #"\s*[\[\(](?:FLAC|ALAC|MP3|24-?bit|16-?bit|Hi-?Res|WEB|CD)[^\]\)]*[\]\)]"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeForMatch(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }
            .joined()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Renders a blurred ambient backdrop from a local artwork file URL off the main thread.
    public static func renderLocalAmbientBackdrop(from imageURL: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return makeAmbientBackdropImage(from: cgImage)
    }

    private func searchMusicBrainzReleaseGroup(
        albumTitle: String,
        sampleTrackTitles: [String],
        trackCount: Int
    ) async -> (albumTitle: String?, artistName: String?, releaseGroupID: String)? {
        let cleanedAlbum = albumTitle
            .replacingOccurrences(of: "\"", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var queryParts: [String] = []
        if !cleanedAlbum.isEmpty && cleanedAlbum != "Audio CD" && cleanedAlbum != "No Audio CD Detected" {
            queryParts.append("releasegroup:\"\(cleanedAlbum)\"")
        }
        if queryParts.isEmpty, let firstTrack = sampleTrackTitles.first {
            let cleanTrack = firstTrack.replacingOccurrences(of: "\"", with: "")
            guard !cleanTrack.isEmpty else { return nil }
            // Search recordings to find the release-group
            guard let escaped = "recording:\"\(cleanTrack)\" AND tracks:\(max(1, trackCount))"
                .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let url = URL(string: "https://musicbrainz.org/ws/2/release?query=\(escaped)&fmt=json&limit=5"),
                  let (data, resp) = try? await session.data(from: url),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let releases = json["releases"] as? [[String: Any]],
                  let first = releases.first,
                  let rg = first["release-group"] as? [String: Any],
                  let rgID = rg["id"] as? String
            else {
                return nil
            }
            let title = first["title"] as? String
            let artist = ((first["artist-credit"] as? [[String: Any]])?.first)?["name"] as? String
            return (title, artist, rgID)
        }

        guard !queryParts.isEmpty,
              let escaped = queryParts.joined(separator: " AND ").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://musicbrainz.org/ws/2/release-group?query=\(escaped)&fmt=json&limit=5"),
              let (data, resp) = try? await session.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let groups = json["release-groups"] as? [[String: Any]],
              let first = groups.first,
              let rgID = first["id"] as? String
        else {
            return nil
        }

        let title = first["title"] as? String
        let artist = ((first["artist-credit"] as? [[String: Any]])?.first)?["name"] as? String
        return (title, artist, rgID)
    }

    private func fetchCDReleasesInGroup(releaseGroupID: String, includeNonCDFallback: Bool = false) async -> [String] {
        guard let url = URL(string: "https://musicbrainz.org/ws/2/release?release-group=\(releaseGroupID)&inc=media&fmt=json&limit=60") else {
            return []
        }

        // Respect MusicBrainz's 1 req/sec rate limit with a single polite retry on 503/429.
        guard let json = await fetchMusicBrainzJSON(url: url),
              let releases = json["releases"] as? [[String: Any]]
        else {
            return []
        }

        var scoredReleases: [(id: String, isCD: Bool, artCount: Int, hasFront: Bool)] = []
        for rel in releases {
            guard let id = rel["id"] as? String else { continue }
            let media = (rel["media"] as? [[String: Any]]) ?? []
            let isCD = media.contains { m in
                guard let fmt = m["format"] as? String else { return false }
                return fmt.range(of: #"\bCD\b"#, options: .regularExpression) != nil && fmt != "CD-R"
            }
            if isCD || includeNonCDFallback {
                let caa = rel["cover-art-archive"] as? [String: Any]
                let artCount = (caa?["count"] as? Int) ?? 0
                let hasFront = (caa?["front"] as? Bool) ?? false
                scoredReleases.append((id: id, isCD: isCD, artCount: artCount, hasFront: hasFront))
            }
        }

        // Prioritize physical CDs with Cover Art Archive uploads (highest chance of 'Medium' disc scans + Front cover).
        return scoredReleases
            .sorted { a, b in
                if (a.artCount > 0) != (b.artCount > 0) { return a.artCount > 0 }
                if a.isCD != b.isCD { return a.isCD }
                if a.artCount != b.artCount { return a.artCount > b.artCount }
                return a.hasFront && !b.hasFront
            }
            .map(\.id)
    }

    // MARK: - Cover Art Archive "Medium" Disc & "Front" Album Cover Selection

    private struct CandidateDiscPhoto: @unchecked Sendable {
        let cgImage: CGImage
        let isPureMedium: Bool
        let isMedium: Bool
        let width: Int
        let height: Int

        var aspectScore: Double {
            let ratio = Double(width) / Double(max(1, height))
            // Prefer single-disc square scans (ratio ~ 1.0); penalize wide 2-disc side-by-side scans
            return abs(ratio - 1.0)
        }
    }

    private struct CandidateReleaseArt: @unchecked Sendable {
        let discPhoto: CandidateDiscPhoto?
        let frontCoverURL: URL?
        let isPureFront: Bool
    }

    private struct FetchedArtworkResult {
        let alignedDiscCG: CGImage?
        let frontCoverCG: CGImage?
    }

    private func fetchDiscAndFrontArtwork(
        releaseIDs: [String],
        releaseGroupID: String?,
        needsDiscImage: Bool,
        needsFrontCover: Bool
    ) async -> FetchedArtworkResult {
        // Fast path when only the ambient front cover is needed (e.g. upgrading cache):
        // try Cover Art Archive's canonical Release Group front cover in a single request first.
        if !needsDiscImage && needsFrontCover, let rgID = releaseGroupID {
            if let rgFront = await fetchReleaseGroupFrontCover(releaseGroupID: rgID) {
                return FetchedArtworkResult(alignedDiscCG: nil, frontCoverCG: rgFront)
            }
        }

        let candidates: [CandidateReleaseArt] = await withTaskGroup(of: CandidateReleaseArt?.self) { group in
            for relID in releaseIDs {
                group.addTask { [weak self] in
                    await self?.fetchCandidateReleaseArt(
                        forReleaseID: relID,
                        downloadDiscPhoto: needsDiscImage
                    )
                }
            }
            var collected: [CandidateReleaseArt] = []
            for await item in group {
                if let valid = item {
                    collected.append(valid)
                }
            }
            return collected
        }

        var alignedDiscCG: CGImage?
        if needsDiscImage {
            let discCandidates = candidates.compactMap(\.discPhoto)
            // 1. Prefer 'Medium' (actual physical CD disc photo) over 'Front' fallback
            // 2. Prefer single-disc square aspect ratio (0.82 <= w/h <= 1.22)
            // 3. Prefer resolution closest to >= 1000px
            let sorted = discCandidates.sorted { a, b in
                if a.isMedium != b.isMedium { return a.isMedium }
                if a.isPureMedium != b.isPureMedium { return a.isPureMedium }
                let aSingleDisc = a.aspectScore < 0.22
                let bSingleDisc = b.aspectScore < 0.22
                if aSingleDisc != bSingleDisc { return aSingleDisc }
                let aGoodRes = a.width >= 900
                let bGoodRes = b.width >= 900
                if aGoodRes != bGoodRes { return aGoodRes }
                return a.width > b.width
            }
            if let best = sorted.first {
                alignedDiscCG = DiscImageAligner.alignAndCropDiscImage(best.cgImage)
            }
        }

        var frontCoverCG: CGImage?
        if needsFrontCover {
            // Prefer exact 'Front' cover from the matched release(s), then fall back to Release Group canonical front-500.
            let frontCandidates = candidates
                .filter { $0.frontCoverURL != nil }
                .sorted { a, b in a.isPureFront && !b.isPureFront }

            for item in frontCandidates {
                guard !Task.isCancelled, let url = item.frontCoverURL else { break }
                if let cg = await downloadCGImage(from: url) {
                    frontCoverCG = cg
                    break
                }
            }

            if frontCoverCG == nil, let rgID = releaseGroupID, !Task.isCancelled {
                frontCoverCG = await fetchReleaseGroupFrontCover(releaseGroupID: rgID)
            }
        }

        return FetchedArtworkResult(alignedDiscCG: alignedDiscCG, frontCoverCG: frontCoverCG)
    }

    private func fetchReleaseGroupFrontCover(releaseGroupID: String) async -> CGImage? {
        for suffix in ["front-500", "front"] {
            guard !Task.isCancelled,
                  let url = URL(string: "https://coverartarchive.org/release-group/\(releaseGroupID)/\(suffix)")
            else { continue }
            if let cg = await downloadCGImage(from: url) {
                return cg
            }
        }
        return nil
    }

    private func fetchCandidateReleaseArt(
        forReleaseID releaseID: String,
        downloadDiscPhoto: Bool
    ) async -> CandidateReleaseArt? {
        guard !Task.isCancelled,
              let indexURL = URL(string: "https://coverartarchive.org/release/\(releaseID)"),
              let (data, resp) = try? await session.data(from: indexURL),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let images = json["images"] as? [[String: Any]],
              !images.isEmpty
        else {
            return nil
        }

        // Extract canonical 'Front' cover URL from the release index without eagerly downloading all candidates.
        let pureFront = images.first { img in
            let types = (img["types"] as? [String]) ?? []
            return types.count == 1 && types[0] == "Front"
        }
        let anyFront = pureFront ?? images.first { img in
            if (img["front"] as? Bool) == true { return true }
            let types = (img["types"] as? [String]) ?? []
            return types.contains("Front")
        }
        let frontCoverURL: URL? = anyFront.flatMap { chosen in
            let thumbs = (chosen["thumbnails"] as? [String: Any]) ?? [:]
            let raw = (thumbs["500"] as? String)
                ?? (thumbs["large"] as? String)
                ?? (chosen["image"] as? String)
            return raw.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://")) }
        }

        var discPhoto: CandidateDiscPhoto?
        if downloadDiscPhoto {
            // Look for 'Medium' (physical CD photo), fallback to 'Front' only if no 'Medium'
            let pureMedium = images.first { img in
                let types = (img["types"] as? [String]) ?? []
                return types.count == 1 && types[0] == "Medium"
            }
            let anyMedium = pureMedium ?? images.first { img in
                let types = (img["types"] as? [String]) ?? []
                return types.contains("Medium")
            }
            if let chosen = anyMedium ?? anyFront {
                let isPure = (pureMedium != nil)
                let isMed = (anyMedium != nil)
                let thumbs = (chosen["thumbnails"] as? [String: Any]) ?? [:]
                let urlString = (thumbs["1200"] as? String)
                    ?? (thumbs["large"] as? String)
                    ?? (thumbs["500"] as? String)
                    ?? (chosen["image"] as? String)

                if let rawURLStr = urlString,
                   let secureURL = URL(string: rawURLStr.replacingOccurrences(of: "http://", with: "https://")),
                   let cgImage = await downloadCGImage(from: secureURL) {
                    discPhoto = CandidateDiscPhoto(
                        cgImage: cgImage,
                        isPureMedium: isPure,
                        isMedium: isMed,
                        width: cgImage.width,
                        height: cgImage.height
                    )
                }
            }
        }

        guard discPhoto != nil || frontCoverURL != nil else { return nil }
        return CandidateReleaseArt(
            discPhoto: discPhoto,
            frontCoverURL: frontCoverURL,
            isPureFront: pureFront != nil
        )
    }

    private func downloadCGImage(from url: URL) async -> CGImage? {
        guard !Task.isCancelled,
              let (imgData, imgResp) = try? await session.data(from: url),
              (imgResp as? HTTPURLResponse)?.statusCode == 200,
              let source = CGImageSourceCreateWithData(imgData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            return nil
        }
        return cgImage
    }

    private static func makeAmbientBackdropImage(from source: CGImage) -> NSImage? {
        guard let blurred = DiscImageAligner.renderBlurredAmbientBackdrop(from: source) else {
            return nil
        }
        return NSImage(cgImage: blurred, size: NSSize(width: blurred.width, height: blurred.height))
    }

    private static func makeCacheKey(toc: CDTableOfContents?, fallbackAlbumTitle: String, tracks: [AudioCDTrack]) -> String {
        if let discID = toc?.discID, !discID.isEmpty {
            return "discid_\(discID)"
        }
        let raw = "\(fallbackAlbumTitle)_\(tracks.count)_\(tracks.first?.title ?? "")"
        let safe = raw.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return "folder_\(safe.prefix(64))"
    }
}

// MARK: - Computer Vision Disc Bounding Box & Spindle Hole Center Aligner

public enum DiscImageAligner {

    /// Detects the scanner background color, locates the outer circular disc rim across all 360° scanlines
    /// using aspect-correct coordinates, and returns a dead-center square `CGImage`.
    public static func alignAndCropDiscImage(_ source: CGImage, outputSize: Int = 1024) -> CGImage {
        let srcW = source.width
        let srcH = source.height
        guard srcW >= 32, srcH >= 32 else { return source }

        // 1. Render into a 256x256 RGBA working grid for fast (< 1 ms) outer-rim detection
        let gridDim = 256
        var pixels = [UInt8](repeating: 0, count: gridDim * gridDim * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: gridDim,
            height: gridDim,
            bitsPerComponent: 8,
            bytesPerRow: gridDim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return source
        }
        ctx.interpolationQuality = .medium
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: gridDim, height: gridDim))

        // 2. Sample corner & outer border pixels to determine the flatbed scanner background color
        var borderR: [Int] = []
        var borderG: [Int] = []
        var borderB: [Int] = []
        var borderA: [Int] = []

        func samplePixel(_ x: Int, _ y: Int) {
            let idx = (y * gridDim + x) * 4
            borderR.append(Int(pixels[idx]))
            borderG.append(Int(pixels[idx + 1]))
            borderB.append(Int(pixels[idx + 2]))
            borderA.append(Int(pixels[idx + 3]))
        }

        for i in stride(from: 0, to: gridDim, by: 4) {
            samplePixel(i, 0)
            samplePixel(i, gridDim - 1)
            samplePixel(0, i)
            samplePixel(gridDim - 1, i)
        }

        borderR.sort(); borderG.sort(); borderB.sort(); borderA.sort()
        let mid = borderR.count / 2
        let bgR = borderR[mid]
        let bgG = borderG[mid]
        let bgB = borderB[mid]
        let bgA = borderA[mid]
        let isTransparentBG = bgA < 40

        func isForeground(_ x: Int, _ y: Int) -> Bool {
            let idx = (y * gridDim + x) * 4
            let a = Int(pixels[idx + 3])
            if isTransparentBG {
                return a > 64
            }
            if a < 40 { return false }
            let dr = Int(pixels[idx]) - bgR
            let dg = Int(pixels[idx + 1]) - bgG
            let db = Int(pixels[idx + 2]) - bgB
            let distSq = dr * dr + dg * dg + db * db
            return distSq > 1600
        }

        // 3. Collect horizontal and vertical chord midpoints across the central 50% band of the disc
        // Using median chord centers makes the center immune to text, shadows, or corner artifacts.
        var rowMidpoints: [Double] = []
        var rowRadii: [Double] = []
        let bandStart = gridDim / 4
        let bandEnd = (gridDim * 3) / 4

        for y in bandStart..<bandEnd {
            var firstX: Int?
            var lastX: Int?
            for x in 0..<gridDim {
                if isForeground(x, y) {
                    if firstX == nil { firstX = x }
                    lastX = x
                }
            }
            if let fx = firstX, let lx = lastX, (lx - fx) > gridDim / 3 {
                rowMidpoints.append(Double(fx + lx) / 2.0)
                let dy = Double(y) - Double(gridDim) / 2.0
                let halfChord = Double(lx - fx) / 2.0
                rowRadii.append(hypot(halfChord, dy))
            }
        }

        var colMidpoints: [Double] = []
        for x in bandStart..<bandEnd {
            var firstY: Int?
            var lastY: Int?
            for y in 0..<gridDim {
                if isForeground(x, y) {
                    if firstY == nil { firstY = y }
                    lastY = y
                }
            }
            if let fy = firstY, let ly = lastY, (ly - fy) > gridDim / 3 {
                colMidpoints.append(Double(fy + ly) / 2.0)
            }
        }

        rowMidpoints.sort()
        colMidpoints.sort()
        rowRadii.sort()

        let centerX = rowMidpoints.isEmpty ? Double(gridDim) / 2.0 : rowMidpoints[rowMidpoints.count / 2]
        let centerY = colMidpoints.isEmpty ? Double(gridDim) / 2.0 : colMidpoints[colMidpoints.count / 2]
        let radius = rowRadii.isEmpty ? Double(gridDim) / 2.0 : rowRadii[rowRadii.count / 2]

        // 4. Map normalized center and radius back to source pixel coordinates
        let normCX = centerX / Double(gridDim)
        let normCY = centerY / Double(gridDim)
        let normR = max(0.30, min(0.50, radius / Double(gridDim)))

        let fullCX = normCX * Double(srcW)
        let fullCY = normCY * Double(srcH)
        let fullRadius = normR * Double(min(srcW, srcH))

        let outDim = max(128, min(outputSize, max(srcW, srcH)))
        guard let outCtx = CGContext(
            data: nil,
            width: outDim,
            height: outDim,
            bitsPerComponent: 8,
            bytesPerRow: outDim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return source
        }

        outCtx.interpolationQuality = .high
        let scale = Double(outDim) / (2.0 * fullRadius)
        let drawW = Double(srcW) * scale
        let drawH = Double(srcH) * scale
        let cgCenterY = Double(srcH) - fullCY
        let drawX = Double(outDim) / 2.0 - fullCX * scale
        let drawY = Double(outDim) / 2.0 - cgCenterY * scale

        outCtx.draw(source, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
        return outCtx.makeImage() ?? source
    }

    private static let ambientCIContext = CIContext(options: [.cacheIntermediates: false])

    /// Downscales and blurs an album cover into an edge-to-edge ambient backdrop texture.
    /// Clamps edge pixels before Gaussian blurring so the fullscreen backdrop glows softly
    /// all the way to the window corners without dark vignette artifacts.
    public static func renderBlurredAmbientBackdrop(
        from source: CGImage,
        targetDimension: Int = 320,
        blurRadius: Double = 11.0
    ) -> CGImage? {
        let srcW = source.width
        let srcH = source.height
        guard srcW >= 8, srcH >= 8, targetDimension >= 16 else { return nil }

        let scale = Double(targetDimension) / Double(max(srcW, srcH))
        let dstW = max(16, Int((Double(srcW) * scale).rounded()))
        let dstH = max(16, Int((Double(srcH) * scale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: dstW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
        guard let smallCG = ctx.makeImage() else { return nil }

        var ciImage = CIImage(cgImage: smallCG)
        let originalExtent = ciImage.extent

        // Gently lift dark shadows (e.g. noir portraits or dark stage curtains) so mood & shapes read cleanly.
        if let gammaFilter = CIFilter(name: "CIGammaAdjust") {
            gammaFilter.setValue(ciImage, forKey: kCIInputImageKey)
            gammaFilter.setValue(0.78, forKey: "inputPower")
            if let output = gammaFilter.outputImage {
                ciImage = output
            }
        }

        if let colorControls = CIFilter(name: "CIColorControls") {
            colorControls.setValue(ciImage, forKey: kCIInputImageKey)
            colorControls.setValue(1.35, forKey: kCIInputSaturationKey)
            colorControls.setValue(1.10, forKey: kCIInputContrastKey)
            colorControls.setValue(0.03, forKey: kCIInputBrightnessKey)
            if let output = colorControls.outputImage {
                ciImage = output
            }
        }

        let clamped = ciImage.clampedToExtent()
        guard let blurFilter = CIFilter(name: "CIGaussianBlur") else { return smallCG }
        blurFilter.setValue(clamped, forKey: kCIInputImageKey)
        blurFilter.setValue(blurRadius, forKey: kCIInputRadiusKey)
        guard let blurred = blurFilter.outputImage?.cropped(to: originalExtent) else {
            return smallCG
        }

        return ambientCIContext.createCGImage(blurred, from: originalExtent)
    }
}
