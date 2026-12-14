import Foundation
import AppKit
import AudioToolbox
import AVFoundation
import CryptoKit
import Combine
import NetFS

private struct CachedTrackRecord: Codable, Sendable {
    let filePath: String
    let modificationTime: TimeInterval
    let fileSize: Int64
    let track: DigitalTrack
}

private struct LibraryCacheSnapshot: Codable, Sendable {
    let version: Int
    let recordsByPath: [String: CachedTrackRecord]
}

@MainActor
public final class LocalMusicLibraryManager: ObservableObject {
    nonisolated public static let supportedExtensions: Set<String> = [
        "flac", "alac", "m4a", "mp3", "wav", "aiff", "aif", "aac", "caf", "opus", "ogg"
    ]

    nonisolated private static let artworkFilenames: [String] = [
        "cover.jpg", "cover.jpeg", "cover.png",
        "folder.jpg", "folder.jpeg", "folder.png",
        "front.jpg", "front.png", "album.jpg"
    ]

    @Published public private(set) var watchedFolderURLs: [URL] = []
    @Published public private(set) var savedSMBShares: [SMBShareConfig] = []
    @Published public private(set) var albums: [DigitalAlbum] = [] {
        didSet {
            rebuildAlbumLookupTables()
        }
    }
    @Published public private(set) var artists: [DigitalArtist] = []
    @Published public private(set) var tracks: [DigitalTrack] = []
    @Published public private(set) var customFrontCovers: [String: NSImage] = [:]
    @Published public private(set) var customDiscImages: [String: NSImage] = [:]
    @Published public private(set) var customBackdrops: [String: NSImage] = [:]
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var isMountingSMB: Bool = false
    @Published public private(set) var isImportingFiles: Bool = false
    @Published public private(set) var smbStatusMessage: String?
    @Published public private(set) var storageStatusMessage: String?
    @Published public private(set) var scanProgressCount: Int = 0

    public let managedComputerStorageURL: URL

    private var albumsByID: [String: DigitalAlbum] = [:]
    private var storedOnComputerAlbumKeys: Set<String> = []
    private var volumeIsNetworkCache: [String: Bool] = [:]

    private static let bookmarksDefaultsKey = "com.iDigiPlayer.localLibrary.bookmarks"
    private static let smbSharesDefaultsKey = "com.iDigiPlayer.localLibrary.smbShares"
    private let indexWriteQueue = DispatchQueue(label: "com.iDigiPlayer.localIndex", qos: .userInitiated)
    private let indexCacheURL: URL
    private let usesPersistentStore: Bool
    private var cachedRecordsByPath: [String: CachedTrackRecord] = [:]
    private var activeSecurityScopedURLs: [URL] = []
    private var scanTask: Task<Void, Never>?

    public init(customCacheURL: URL? = nil, customManagedStorageURL: URL? = nil) {
        self.usesPersistentStore = (customCacheURL == nil)
        let fm = FileManager.default
        if let customManagedStorageURL {
            self.managedComputerStorageURL = customManagedStorageURL
        } else {
            let musicDir = fm.urls(for: .musicDirectory, in: .userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Music", isDirectory: true)
            self.managedComputerStorageURL = musicDir.appendingPathComponent("iDigiPlayer", isDirectory: true)
        }
        try? fm.createDirectory(at: self.managedComputerStorageURL, withIntermediateDirectories: true)

        if let customCacheURL {
            self.indexCacheURL = customCacheURL
        } else {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fm.temporaryDirectory
            let dir = appSupport.appendingPathComponent("iDigiPlayer", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            self.indexCacheURL = dir.appendingPathComponent("local_library_index_v1.json")
        }

        if customCacheURL == nil {
            loadSavedSMBShares()
            Task(priority: .userInitiated) { [weak self] in
                await self?.loadCachedIndexFromDisk()
                guard let self, self.watchedFolderURLs.isEmpty else { return }
                self.restoreSecurityScopedBookmarks()
            }
        }
    }

    isolated deinit {
        scanTask?.cancel()
        for url in activeSecurityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
    }

    public func addMusicFolder(_ folderURL: URL) {
        let standardized = folderURL.standardizedFileURL
        guard !watchedFolderURLs.contains(standardized) else {
            rescanLibrary()
            return
        }

        if standardized.startAccessingSecurityScopedResource() {
            activeSecurityScopedURLs.append(standardized)
        }
        watchedFolderURLs.append(standardized)
        saveSecurityScopedBookmarks()
        rescanLibrary()
    }

    public func removeMusicFolder(_ folderURL: URL) {
        let standardized = folderURL.standardizedFileURL
        watchedFolderURLs.removeAll { $0 == standardized }
        if let idx = activeSecurityScopedURLs.firstIndex(of: standardized) {
            activeSecurityScopedURLs[idx].stopAccessingSecurityScopedResource()
            activeSecurityScopedURLs.remove(at: idx)
        }
        saveSecurityScopedBookmarks()

        let prefix = standardized.path
        cachedRecordsByPath = cachedRecordsByPath.filter { !$0.key.hasPrefix(prefix) }
        rebuildCatalogFromRecords()
        saveCachedIndexToDisk()
    }

    public func rescanLibrary(forceFullReindex: Bool = false) {
        scanTask?.cancel()
        let folders = watchedFolderURLs
        guard !folders.isEmpty else {
            tracks = []
            albums = []
            artists = []
            return
        }

        let existingRecords = forceFullReindex ? [:] : cachedRecordsByPath
        isScanning = true
        scanProgressCount = 0

        let onProgress: @Sendable (Int) -> Void = { [weak self] processedCount in
            Task { @MainActor [weak self] in
                self?.scanProgressCount = processedCount
            }
        }

        scanTask = Task.detached(priority: .utility) { [weak self] in
            let updatedRecords = await Self.scanFoldersConcurrently(
                folders: folders,
                existingCache: existingRecords,
                onProgress: onProgress
            )

            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.cachedRecordsByPath = updatedRecords
                self.rebuildCatalogFromRecords()
                self.isScanning = false
                self.saveCachedIndexToDisk()
            }
        }
    }

    public func search(query: String) -> (artists: [DigitalArtist], albums: [DigitalAlbum], tracks: [DigitalTrack]) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (artists, albums, tracks)
        }

        let matchedArtists = artists.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
        let matchedAlbums = albums.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed) || $0.artist.localizedCaseInsensitiveContains(trimmed)
        }
        let matchedTracks = tracks.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.artist.localizedCaseInsensitiveContains(trimmed)
                || $0.album.localizedCaseInsensitiveContains(trimmed)
        }
        return (matchedArtists, matchedAlbums, matchedTracks)
    }

    private struct CandidateFile: Sendable {
        let url: URL
        let mtime: TimeInterval
        let size: Int64
        let folderArtworkURL: URL?
    }

    nonisolated private static func collectCandidateFiles(folders: [URL]) -> [CandidateFile] {
        let fm = FileManager.default
        var candidates: [CandidateFile] = []
        var artworkCacheByDir: [URL: URL?] = [:]

        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .contentModificationDateKey,
            .fileSizeKey
        ]

        for rootFolder in folders {
            guard !Task.isCancelled else { return candidates }
            guard let enumerator = fm.enumerator(
                at: rootFolder,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else {
                continue
            }

            for case let fileURL as URL in enumerator {
                let ext = fileURL.pathExtension.lowercased()
                guard supportedExtensions.contains(ext) else { continue }
                guard let values = try? fileURL.resourceValues(forKeys: resourceKeys),
                      values.isRegularFile == true
                else {
                    continue
                }

                let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
                let size = Int64(values.fileSize ?? 0)
                let parentDir = fileURL.deletingLastPathComponent()

                let folderArt: URL?
                if let cachedArt = artworkCacheByDir[parentDir] {
                    folderArt = cachedArt
                } else {
                    let discovered = findFolderArtwork(in: parentDir)
                    artworkCacheByDir[parentDir] = discovered
                    folderArt = discovered
                }

                candidates.append(CandidateFile(url: fileURL, mtime: mtime, size: size, folderArtworkURL: folderArt))
            }
        }
        return candidates
    }

    nonisolated private static func scanFoldersConcurrently(
        folders: [URL],
        existingCache: [String: CachedTrackRecord],
        onProgress: @Sendable @escaping (Int) -> Void
    ) async -> [String: CachedTrackRecord] {
        let candidates = collectCandidateFiles(folders: folders)
        if Task.isCancelled {
            return existingCache
        }

        var updatedRecords: [String: CachedTrackRecord] = [:]
        updatedRecords.reserveCapacity(candidates.count)

        var filesNeedingParse: [CandidateFile] = []
        for item in candidates {
            let path = item.url.path
            if let cached = existingCache[path],
               abs(cached.modificationTime - item.mtime) < 0.001,
               cached.fileSize == item.size {
                updatedRecords[path] = cached
            } else {
                filesNeedingParse.append(item)
            }
        }

        guard !filesNeedingParse.isEmpty else {
            onProgress(updatedRecords.count)
            return updatedRecords
        }

        let maxConcurrency = 8
        var completed = updatedRecords.count

        await withTaskGroup(of: CachedTrackRecord?.self) { group in
            var index = 0

            func enqueueNext() {
                guard index < filesNeedingParse.count, !Task.isCancelled else { return }
                let item = filesNeedingParse[index]
                index += 1
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    guard let track = Self.extractTrackMetadata(
                        fileURL: item.url,
                        fileSize: item.size,
                        folderArtworkURL: item.folderArtworkURL
                    ) else {
                        return nil
                    }
                    return CachedTrackRecord(
                        filePath: item.url.path,
                        modificationTime: item.mtime,
                        fileSize: item.size,
                        track: track
                    )
                }
            }

            for _ in 0..<min(maxConcurrency, filesNeedingParse.count) {
                enqueueNext()
            }

            for await result in group {
                if let record = result {
                    updatedRecords[record.filePath] = record
                }
                completed += 1
                if completed % 25 == 0 {
                    onProgress(completed)
                }
                enqueueNext()
            }
        }

        onProgress(updatedRecords.count)
        return updatedRecords
    }

    nonisolated private static func findFolderArtwork(in directoryURL: URL) -> URL? {
        let fm = FileManager.default
        for name in artworkFilenames {
            let candidate = directoryURL.appendingPathComponent(name)
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    nonisolated public static func extractTrackMetadata(
        fileURL: URL,
        fileSize: Int64? = nil,
        folderArtworkURL: URL? = nil
    ) -> DigitalTrack? {
        let ext = fileURL.pathExtension.lowercased()
        let parentFolder = fileURL.deletingLastPathComponent().lastPathComponent
        let grandParentFolder = fileURL.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent

        var title = CDTOCParser.cleanTrackTitle(
            from: fileURL.lastPathComponent,
            trackNumber: CDTOCParser.extractTrackNumber(from: fileURL.lastPathComponent, fallback: 1)
        )
        var artist = (grandParentFolder.isEmpty || grandParentFolder == "/") ? "Unknown Artist" : grandParentFolder
        var album = (parentFolder.isEmpty || parentFolder == "/") ? "Unknown Album" : parentFolder
        var albumArtist: String?
        var trackNumber = CDTOCParser.extractTrackNumber(from: fileURL.lastPathComponent, fallback: 1)
        let discNumber = 1
        var year: Int?
        var genre: String?
        var duration: TimeInterval = 0.0
        var sampleRate: Int?
        var bitDepth: Int?
        var channelCount: Int = 2
        var bitrateKbps: Int?

        var audioFile: AudioFileID?
        let openStatus = AudioFileOpenURL(fileURL as CFURL, .readPermission, 0, &audioFile)
        if openStatus == noErr, let af = audioFile {
            defer { AudioFileClose(af) }

            var asbd = AudioStreamBasicDescription()
            var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            if AudioFileGetProperty(af, kAudioFilePropertyDataFormat, &asbdSize, &asbd) == noErr {
                if asbd.mSampleRate > 0 {
                    sampleRate = Int(asbd.mSampleRate.rounded())
                }
                if asbd.mChannelsPerFrame > 0 {
                    channelCount = Int(asbd.mChannelsPerFrame)
                }
                if asbd.mBitsPerChannel > 0 {
                    bitDepth = Int(asbd.mBitsPerChannel)
                }
            }

            var estDuration: Float64 = 0
            var durSize = UInt32(MemoryLayout<Float64>.size)
            if AudioFileGetProperty(af, kAudioFilePropertyEstimatedDuration, &durSize, &estDuration) == noErr {
                duration = estDuration
            }

            var bitRateVal: UInt32 = 0
            var brSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioFileGetProperty(af, kAudioFilePropertyBitRate, &brSize, &bitRateVal) == noErr, bitRateVal > 0 {
                bitrateKbps = Int(bitRateVal / 1000)
            }

            var infoDictRef: Unmanaged<CFDictionary>?
            var dictSize = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
            if AudioFileGetProperty(af, kAudioFilePropertyInfoDictionary, &dictSize, &infoDictRef) == noErr,
               let cfDict = infoDictRef?.takeRetainedValue() as? [String: Any] {
                if let t = cfDict[kAFInfoDictionary_Title as String] as? String, !t.isEmpty {
                    title = t
                }
                if let a = cfDict[kAFInfoDictionary_Artist as String] as? String, !a.isEmpty {
                    artist = a
                }
                if let al = cfDict[kAFInfoDictionary_Album as String] as? String, !al.isEmpty {
                    album = al
                }
                if let g = cfDict[kAFInfoDictionary_Genre as String] as? String, !g.isEmpty {
                    genre = g
                }
                if let yrStr = cfDict[kAFInfoDictionary_Year as String] as? String,
                   let yr = Int(yrStr.prefix(4)) {
                    year = yr
                }
                if let trkStr = cfDict[kAFInfoDictionary_TrackNumber as String] as? String {
                    let parts = trkStr.split(separator: "/")
                    if let first = parts.first, let num = Int(first.trimmingCharacters(in: .whitespaces)) {
                        trackNumber = max(1, num)
                    }
                }
                if let aa = (cfDict["album artist"] as? String) ?? (cfDict["albumArtist"] as? String), !aa.isEmpty {
                    albumArtist = aa
                }
            }
        } else if let fastDur = CDPCMStreamDecoder.inspectFastDuration(of: fileURL) {
            duration = fastDur
        }

        if bitrateKbps == nil, let size = fileSize, duration > 0 {
            bitrateKbps = Int((Double(size) * 8.0 / duration / 1000.0).rounded())
        }

        let resolvedAlbumArtist = albumArtist ?? artist
        let trackID = deterministicID(for: "track:\(fileURL.path)")
        let albumID = deterministicID(for: "album:\(resolvedAlbumArtist.lowercased()):\(album.lowercased())")
        let artistID = deterministicID(for: "artist:\(resolvedAlbumArtist.lowercased())")
        let resourceValues = try? fileURL.resourceValues(forKeys: [
            .addedToDirectoryDateKey,
            .creationDateKey,
            .contentModificationDateKey
        ])
        let addedAt = resourceValues?.addedToDirectoryDate
            ?? resourceValues?.creationDate
            ?? resourceValues?.contentModificationDate

        return DigitalTrack(
            id: trackID,
            title: title,
            artist: artist,
            album: album,
            albumArtist: resolvedAlbumArtist,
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
            fileExtension: ext,
            fileSize: fileSize,
            localFileURL: fileURL,
            localArtworkURL: folderArtworkURL,
            addedAt: addedAt,
            source: .local
        )
    }

    nonisolated private static func deterministicID(for input: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(input.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private func rebuildCatalogFromRecords() {
        let allTracks = cachedRecordsByPath.values.map(\.track).sorted {
            if $0.album != $1.album { return $0.album.localizedStandardCompare($1.album) == .orderedAscending }
            if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
            return $0.trackNumber < $1.trackNumber
        }
        self.tracks = allTracks

        let tracksByAlbumID = Dictionary(grouping: allTracks, by: \.albumID)
        var builtAlbums: [DigitalAlbum] = []
        builtAlbums.reserveCapacity(tracksByAlbumID.count)

        for (albumID, albumTracks) in tracksByAlbumID {
            let sortedTracks = albumTracks.sorted {
                if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
                return $0.trackNumber < $1.trackNumber
            }
            guard let first = sortedTracks.first else { continue }
            let totalDuration = sortedTracks.reduce(0.0) { $0 + $1.duration }
            let artworkURL = sortedTracks.lazy.compactMap(\.localArtworkURL).first

            let builtAlbum = DigitalAlbum(
                id: albumID,
                title: first.album,
                artist: first.albumArtist,
                artistID: first.artistID,
                year: first.year,
                genre: first.genre,
                trackCount: sortedTracks.count,
                duration: totalDuration,
                localArtworkURL: artworkURL,
                addedAt: sortedTracks.compactMap(\.addedAt).max(),
                source: .local,
                tracks: sortedTracks
            )


            builtAlbums.append(builtAlbum)
        }

        builtAlbums.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        self.albums = builtAlbums

        let albumsByArtist = Dictionary(grouping: builtAlbums, by: { $0.artistID ?? $0.artist.lowercased() })
        var builtArtists: [DigitalArtist] = []
        builtArtists.reserveCapacity(albumsByArtist.count)

        for (artistID, artistAlbums) in albumsByArtist {
            guard let first = artistAlbums.first else { continue }
            builtArtists.append(
                DigitalArtist(
                    id: artistID,
                    name: first.artist,
                    albumCount: artistAlbums.count,
                    source: .local
                )
            )
        }

        builtArtists.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        self.artists = builtArtists
        guard usesPersistentStore else { return }
        let originalAlbums = builtAlbums
        Task(priority: .userInitiated) { [weak self] in
            let restored = await Task.detached(priority: .userInitiated) {
                originalAlbums.map { album -> DigitalAlbum in
                    guard let info = MetadataArchiveStore.shared.loadDigitalAlbumMetadataOnly(for: album) else { return album }
                    return album.applyingMusicBrainzOverlay(albumTitle: info.albumTitle, artistName: info.artistName,
                        year: info.year, genre: info.genre, releaseID: info.musicBrainzReleaseID, resolvedTracks: [])
                }
            }.value
            guard let self, self.albums == originalAlbums else { return }
            self.albums = restored
        }
    }

    private var selectedArtworkID: String?
    private var playingArtworkID: String?
    private var loadingFrontIDs: Set<String> = []

    private func trimArtworkCaches() {
        while customFrontCovers.count > 120, let key = customFrontCovers.keys.first {
            customFrontCovers.removeValue(forKey: key)
        }
        if customDiscImages.keys.contains(where: { $0 != selectedArtworkID && $0 != playingArtworkID }) {
            customDiscImages = customDiscImages.filter { $0.key == selectedArtworkID || $0.key == playingArtworkID }
        }
        if customBackdrops.keys.contains(where: { $0 != selectedArtworkID && $0 != playingArtworkID }) {
            customBackdrops = customBackdrops.filter { $0.key == selectedArtworkID || $0.key == playingArtworkID }
        }
    }

    public func loadArchivedFrontCoverIfNeeded(for album: DigitalAlbum) {
        guard usesPersistentStore, customFrontCovers[album.id] == nil,
              loadingFrontIDs.insert(album.id).inserted else { return }
        Task(priority: .userInitiated) { [weak self] in
            let cg = await Task.detached(priority: .userInitiated) {
                MetadataArchiveStore.shared.loadDigitalAlbumThumbnail(for: album)
            }.value
            guard let self else { return }
            self.loadingFrontIDs.remove(album.id)
            if let cg {
                self.customFrontCovers[album.id] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                self.trimArtworkCaches()
            }
        }
    }

    public func loadAlbumArtwork(_ album: DigitalAlbum, playing: Bool = false) async {
        if playing { playingArtworkID = album.id } else { selectedArtworkID = album.id }
        trimArtworkCaches()
        guard usesPersistentStore else { return }
        let bundle = await Task.detached(priority: .userInitiated) {
            MetadataArchiveStore.shared.loadDigitalAlbum(for: album, thumbnailFrontCover: true)
        }.value
        guard let bundle, album.id == selectedArtworkID || album.id == playingArtworkID else { return }
        if let cg = bundle.frontCoverCG {
            customFrontCovers[album.id] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        if let cg = bundle.discCG {
            customDiscImages[album.id] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        if let cg = bundle.backdropCG {
            customBackdrops[album.id] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        if let index = albums.firstIndex(where: { $0.id == album.id }) {
            albums[index] = album.applyingMusicBrainzOverlay(albumTitle: bundle.info.albumTitle,
                artistName: bundle.info.artistName, year: bundle.info.year, genre: bundle.info.genre,
                releaseID: bundle.info.musicBrainzReleaseID,
                resolvedTracks: (bundle.songs?.resolvedTracks ?? []).map { ($0.discNumber, $0.trackNumber, $0.title, $0.artist, $0.recordingID) })
        }
        trimArtworkCaches()
    }

    /// Applies a manually selected MusicBrainz cover (and optional disc/metadata) to a local or SMB album
    /// and updates the in-memory artwork maps immediately.
    @discardableResult
    public func applyCustomMusicBrainzResult(
        _ mbResult: DigitalAlbumMusicBrainzResult,
        onto album: DigitalAlbum,
        updateMetadata: Bool = false
    ) -> DigitalAlbum {
        selectedArtworkID = album.id
        if let front = mbResult.frontCoverImage {
            customFrontCovers[album.id] = MetadataArchiveStore.thumbnailImage(front)
        }
        if let disc = mbResult.discImage {
            customDiscImages[album.id] = disc
        } else {
            customDiscImages.removeValue(forKey: album.id)
        }
        if let backdrop = mbResult.ambientCoverBackdrop {
            customBackdrops[album.id] = backdrop
        } else {
            customBackdrops.removeValue(forKey: album.id)
        }

        trimArtworkCaches()

        let updatedAlbum: DigitalAlbum
        if updateMetadata {
            updatedAlbum = album.applyingMusicBrainzOverlay(mbResult)
        } else {
            updatedAlbum = album
        }

        if let idx = albums.firstIndex(where: { $0.id == album.id }) {
            albums[idx] = updatedAlbum
        }
        return updatedAlbum
    }

    private func loadCachedIndexFromDisk() async {
        let url = indexCacheURL
        let snapshot = await Task.detached(priority: .userInitiated) { () -> LibraryCacheSnapshot? in
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? JSONDecoder().decode(LibraryCacheSnapshot.self, from: data),
                  snapshot.version == 1 else { return nil }
            return snapshot
        }.value
        guard let snapshot, cachedRecordsByPath.isEmpty, !isScanning else { return }
        self.cachedRecordsByPath = snapshot.recordsByPath
        rebuildCatalogFromRecords()
    }

    private func saveCachedIndexToDisk() {
        let snapshot = LibraryCacheSnapshot(version: 1, recordsByPath: cachedRecordsByPath)
        let url = indexCacheURL
        indexWriteQueue.async {
            guard let encoded = try? JSONEncoder().encode(snapshot) else { return }
            try? encoded.write(to: url, options: .atomic)
        }
    }

    private func saveSecurityScopedBookmarks() {
        let bookmarkDatas: [Data] = watchedFolderURLs.compactMap { url in
            try? url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }
        UserDefaults.standard.set(bookmarkDatas, forKey: Self.bookmarksDefaultsKey)
    }

    private func restoreSecurityScopedBookmarks() {
        guard let datas = UserDefaults.standard.array(forKey: Self.bookmarksDefaultsKey) as? [Data] else {
            return
        }
        var restored: [URL] = []
        for data in datas {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                if url.startAccessingSecurityScopedResource() {
                    activeSecurityScopedURLs.append(url)
                }
                restored.append(url.standardizedFileURL)
            }
        }
        self.watchedFolderURLs = restored
        if !restored.isEmpty {
            rescanLibrary()
        }
    }

    // MARK: - Computer Local Storage & Import

    /// Copies selected audio files or album directories (from Finder or a mounted SMB share)
    /// into `managedComputerStorageURL` on this Mac and indexes them immediately.
    @discardableResult
    public func importFilesToComputerStorage(from sourceURLs: [URL]) async -> Int {
        guard !sourceURLs.isEmpty else { return 0 }
        isImportingFiles = true
        storageStatusMessage = "Importing audio files to Mac…"
        let destinationRoot = managedComputerStorageURL

        let copiedCount = await Task.detached(priority: .utility) {
            Self.copyAudioSources(sourceURLs, into: destinationRoot)
        }.value

        isImportingFiles = false
        if copiedCount > 0 {
            storageStatusMessage = "Stored \(copiedCount) audio file\(copiedCount == 1 ? "" : "s") in \(destinationRoot.lastPathComponent)"
            ensureManagedStorageFolderWatchedAndRescan()
        } else {
            storageStatusMessage = "No new supported audio files found to import."
        }
        return copiedCount
    }

    /// Stores all tracks and artwork from an indexed album (e.g. from an SMB share or external drive)
    /// permanently onto this computer inside `managedComputerStorageURL/<Artist>/<Album>/`.
    @discardableResult
    public func storeLocalOrSMBAlbumOnComputer(_ album: DigitalAlbum, coverImage: NSImage? = nil) async -> URL? {
        guard !album.tracks.isEmpty else { return nil }
        isImportingFiles = true
        storageStatusMessage = "Storing \"\(album.title)\" on this Mac…"

        let albumDir = makeAlbumStorageDirectory(artist: album.artist, albumTitle: album.title)
        let tracks = album.tracks
        let artworkURL = album.localArtworkURL

        let copiedTracks = await Task.detached(priority: .utility) { () -> Int in
            let fm = FileManager.default
            try? fm.createDirectory(at: albumDir, withIntermediateDirectories: true)
            var count = 0
            for trk in tracks {
                guard let src = trk.localFileURL, fm.fileExists(atPath: src.path) else { continue }
                let safeTitle = MetadataArchiveStore.sanitizeFolderComponent(trk.title, maxLength: 64, fallback: "Track \(trk.trackNumber)")
                let ext = trk.fileExtension.isEmpty ? src.pathExtension : trk.fileExtension
                let fileName = String(format: "%02d - %@.%@", trk.trackNumber, safeTitle, ext)
                let dst = albumDir.appendingPathComponent(fileName)
                if !fm.fileExists(atPath: dst.path) {
                    try? fm.copyItem(at: src, to: dst)
                }
                if fm.fileExists(atPath: dst.path) {
                    count += 1
                }
            }
            if let artSrc = artworkURL, fm.fileExists(atPath: artSrc.path) {
                let artDst = albumDir.appendingPathComponent("cover.\(artSrc.pathExtension.isEmpty ? "jpg" : artSrc.pathExtension)")
                if !fm.fileExists(atPath: artDst.path) {
                    try? fm.copyItem(at: artSrc, to: artDst)
                }
            }
            return count
        }.value

        if let coverImage {
            saveCoverImage(coverImage, toFolder: albumDir)
        }

        isImportingFiles = false
        if copiedTracks > 0 {
            storageStatusMessage = "Stored \"\(album.title)\" (\(copiedTracks) tracks) on Mac"
            ensureManagedStorageFolderWatchedAndRescan()
            return albumDir
        }
        storageStatusMessage = "Could not copy tracks for \"\(album.title)\""
        return nil
    }

    public func makeAlbumStorageDirectory(artist: String, albumTitle: String) -> URL {
        let safeArtist = MetadataArchiveStore.sanitizeFolderComponent(artist, maxLength: 48, fallback: "Unknown Artist")
        let safeAlbum = MetadataArchiveStore.sanitizeFolderComponent(albumTitle, maxLength: 64, fallback: "Unknown Album")
        return managedComputerStorageURL
            .appendingPathComponent(safeArtist, isDirectory: true)
            .appendingPathComponent(safeAlbum, isDirectory: true)
    }

    public func ensureManagedStorageFolderWatchedAndRescan() {
        try? FileManager.default.createDirectory(at: managedComputerStorageURL, withIntermediateDirectories: true)
        addMusicFolder(managedComputerStorageURL)
    }

    public func saveCoverImage(_ image: NSImage, toFolder folderURL: URL) {
        let coverURL = folderURL.appendingPathComponent("cover.png")
        guard !FileManager.default.fileExists(atPath: coverURL.path),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else {
            return
        }
        try? png.write(to: coverURL, options: .atomic)
    }

    /// Fast O(1) lookup for a local album by ID.
    public func album(withID id: String) -> DigitalAlbum? {
        albumsByID[id]
    }

    private func rebuildAlbumLookupTables() {
        var byID: [String: DigitalAlbum] = [:]
        byID.reserveCapacity(albums.count)
        var storedKeys = Set<String>()
        let targetPrefix = managedComputerStorageURL.standardizedFileURL.path

        for alb in albums {
            byID[alb.id] = alb
            let isStored = alb.tracks.contains { trk in
                guard let path = trk.localFileURL?.path else { return false }
                return path.hasPrefix(targetPrefix) || trk.localFileURL?.standardizedFileURL.path.hasPrefix(targetPrefix) == true
            }
            if isStored {
                let normTitle = alb.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let normArtist = alb.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                storedKeys.insert("\(normTitle)\0\(normArtist)")
            }
        }
        self.albumsByID = byID
        self.storedOnComputerAlbumKeys = storedKeys
    }

    /// Returns `true` if `album` lives inside `managedComputerStorageURL` or matches an already-stored album there.
    public func isAlbumStoredOnComputer(title: String, artist: String) -> Bool {
        let normTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return storedOnComputerAlbumKeys.contains("\(normTitle)\0\(normArtist)")
    }

    /// Returns `true` when an indexed local folder or track resides on a network/external `/Volumes/` mount (e.g. SMB).
    public func isURLOnNetworkMount(_ url: URL) -> Bool {
        let path = url.path
        if path.hasPrefix("/Volumes/") {
            let components = path.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: true)
            let volumeRoot = components.count >= 2 ? "/Volumes/\(components[1])" : path
            if let cached = volumeIsNetworkCache[volumeRoot] {
                if cached { return true }
            } else {
                let volumeURL = URL(fileURLWithPath: volumeRoot, isDirectory: true)
                let values = try? volumeURL.resourceValues(forKeys: [.volumeIsLocalKey])
                let isRemote = (values?.volumeIsLocal == false)
                volumeIsNetworkCache[volumeRoot] = isRemote
                if isRemote { return true }
            }
            return savedSMBShares.contains { share in
                guard let mount = share.mountPointPath else { return false }
                return path.hasPrefix(mount)
            }
        }
        return false
    }

    // MARK: - SMB Share Mounting & Management (NetFS)

    /// Mounts an SMB share via macOS NetFS, saves its credentials in the encrypted local vault, and either
    /// watches the mounted SMB path directly or copies audio files onto this computer.
    @discardableResult
    public func connectSMBShare(
        displayName: String,
        serverURLString: String,
        subfolderRelativePath: String = "",
        username: String = "",
        password: String = "",
        copyToComputer: Bool = false
    ) async -> SMBShareConfig? {
        guard let normalizedURL = Self.normalizeSMBURL(serverURLString) else {
            smbStatusMessage = "Enter a valid smb://server/share address."
            return nil
        }

        isMountingSMB = true
        smbStatusMessage = "Connecting to \(normalizedURL.host ?? "SMB share")…"

        let shareID = savedSMBShares.first(where: {
            $0.serverURLString.caseInsensitiveCompare(normalizedURL.absoluteString) == .orderedSame
        })?.id ?? UUID()

        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePassword: String?
        if !password.isEmpty {
            SMBCredentialStore.savePassword(password, forShareID: shareID)
            effectivePassword = password
        } else {
            effectivePassword = SMBCredentialStore.loadPassword(forShareID: shareID)
        }

        let mountResult = await Task.detached(priority: .userInitiated) {
            Self.mountSMBVolumeSync(url: normalizedURL, username: cleanUser, password: effectivePassword)
        }.value

        isMountingSMB = false

        guard let mountPath = mountResult.mountPath else {
            smbStatusMessage = mountResult.errorMessage ?? "Failed to mount SMB share."
            return nil
        }

        let cleanSubfolder = subfolderRelativePath
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let targetURL: URL
        if cleanSubfolder.isEmpty {
            targetURL = URL(fileURLWithPath: mountPath, isDirectory: true)
        } else {
            targetURL = URL(fileURLWithPath: mountPath, isDirectory: true)
                .appendingPathComponent(cleanSubfolder, isDirectory: true)
        }

        let cleanName = displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (normalizedURL.lastPathComponent.isEmpty ? (normalizedURL.host ?? "SMB Share") : normalizedURL.lastPathComponent)
            : displayName.trimmingCharacters(in: .whitespacesAndNewlines)

        let config = SMBShareConfig(
            id: shareID,
            displayName: cleanName,
            serverURLString: normalizedURL.absoluteString,
            subfolderRelativePath: cleanSubfolder,
            username: cleanUser,
            mountPointPath: mountPath
        )

        if let existingIdx = savedSMBShares.firstIndex(where: { $0.id == shareID }) {
            savedSMBShares[existingIdx] = config
        } else {
            savedSMBShares.append(config)
        }
        saveSMBSharesToDefaults()

        if copyToComputer {
            let copied = await importFilesToComputerStorage(from: [targetURL])
            smbStatusMessage = "Mounted \(cleanName) & copied \(copied) track(s) to Mac"
        } else {
            addMusicFolder(targetURL)
            smbStatusMessage = "Mounted \(cleanName) at \(mountPath)"
        }
        return config
    }

    public func reconnectSMBShare(_ share: SMBShareConfig) async {
        _ = await connectSMBShare(
            displayName: share.displayName,
            serverURLString: share.serverURLString,
            subfolderRelativePath: share.subfolderRelativePath,
            username: share.username,
            password: ""
        )
    }

    public func removeSMBShare(_ share: SMBShareConfig) {
        SMBCredentialStore.deletePassword(forShareID: share.id)
        savedSMBShares.removeAll { $0.id == share.id }
        saveSMBSharesToDefaults()

        if let mount = share.mountPointPath {
            let folderURL: URL
            if share.subfolderRelativePath.isEmpty {
                folderURL = URL(fileURLWithPath: mount, isDirectory: true)
            } else {
                folderURL = URL(fileURLWithPath: mount, isDirectory: true)
                    .appendingPathComponent(share.subfolderRelativePath, isDirectory: true)
            }
            if watchedFolderURLs.contains(folderURL.standardizedFileURL) {
                removeMusicFolder(folderURL)
            }
        }
    }

    nonisolated public static func normalizeSMBURL(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("//") {
            trimmed = "smb:\(trimmed)"
        } else if !trimmed.lowercased().hasPrefix("smb://") {
            if trimmed.contains("://") { return nil }
            trimmed = "smb://\(trimmed)"
        }
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "smb",
              let host = url.host, !host.isEmpty
        else {
            return nil
        }
        return url
    }

    nonisolated private static func mountSMBVolumeSync(
        url: URL,
        username: String,
        password: String?
    ) -> (mountPath: String?, errorMessage: String?) {
        var mountPointsRef: Unmanaged<CFArray>?
        let openOptions = NSMutableDictionary()
        if username.isEmpty {
            openOptions[kNetFSUseGuestKey] = true
        }

        let mountOptions = NSMutableDictionary()
        mountOptions[kNetFSMountAtMountDirKey] = false

        let status = NetFSMountURLSync(
            url as CFURL,
            nil,
            username.isEmpty ? nil : (username as CFString),
            (password?.isEmpty == false) ? (password! as CFString) : nil,
            openOptions,
            mountOptions,
            &mountPointsRef
        )

        guard status == 0,
              let mountedArray = mountPointsRef?.takeRetainedValue() as? [String],
              let firstMount = mountedArray.first
        else {
            let posixMessage = String(cString: strerror(status))
            return (nil, "SMB mount failed (error \(status): \(posixMessage))")
        }
        return (firstMount, nil)
    }

    nonisolated private static func copyAudioSources(_ sources: [URL], into destinationRoot: URL) -> Int {
        let fm = FileManager.default
        try? fm.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        var copiedCount = 0

        let copyIfNeeded: (URL, URL) -> Bool = { src, dst in
            try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dst.path) {
                return false
            }
            return (try? fm.copyItem(at: src, to: dst)) != nil
        }

        for src in sources {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: src.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                let ext = src.pathExtension.lowercased()
                guard supportedExtensions.contains(ext) else { continue }
                let importedDir = destinationRoot.appendingPathComponent("Imported", isDirectory: true)
                let dst = importedDir.appendingPathComponent(src.lastPathComponent)
                if copyIfNeeded(src, dst) { copiedCount += 1 }
            } else if let enumerator = fm.enumerator(
                at: src,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) {
                let baseFolderName = src.lastPathComponent
                let srcPath = src.standardizedFileURL.path
                for case let fileURL as URL in enumerator {
                    guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                    let ext = fileURL.pathExtension.lowercased()
                    let isArtwork = artworkFilenames.contains(fileURL.lastPathComponent.lowercased())
                    guard supportedExtensions.contains(ext) || isArtwork else { continue }

                    let relPath: String
                    let fullPath = fileURL.standardizedFileURL.path
                    if fullPath.hasPrefix(srcPath + "/") {
                        relPath = String(fullPath.dropFirst(srcPath.count + 1))
                    } else {
                        relPath = fileURL.lastPathComponent
                    }
                    let dst = destinationRoot
                        .appendingPathComponent(baseFolderName, isDirectory: true)
                        .appendingPathComponent(relPath)
                    if copyIfNeeded(fileURL, dst) && supportedExtensions.contains(ext) {
                        copiedCount += 1
                    }
                }
            }
        }
        return copiedCount
    }

    private func loadSavedSMBShares() {
        guard let data = UserDefaults.standard.data(forKey: Self.smbSharesDefaultsKey),
              let decoded = try? JSONDecoder().decode([SMBShareConfig].self, from: data)
        else {
            return
        }
        self.savedSMBShares = decoded
    }

    private func saveSMBSharesToDefaults() {
        if let encoded = try? JSONEncoder().encode(savedSMBShares) {
            UserDefaults.standard.set(encoded, forKey: Self.smbSharesDefaultsKey)
        }
    }
}
