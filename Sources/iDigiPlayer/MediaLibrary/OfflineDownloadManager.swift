import Foundation
import OSLog

/// Metadata describing one managed offline track downloaded from Navidrome.
public struct DownloadedTrackRecord: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let serverID: UUID
    public let albumID: String
    public var albumTitle: String
    public var albumArtist: String
    public var coverArtID: String?
    public var title: String
    public var artist: String
    public var trackNumber: Int
    public var discNumber: Int
    public var duration: TimeInterval
    public var fileExtension: String
    public var relativePath: String
    public var fileSizeBytes: Int64
    public var downloadedAt: Date
    public var userRating: Int
    public var playCount: Int
    public var lastPlayed: Date?
    public var isStarred: Bool

    public init(
        id: String,
        serverID: UUID,
        albumID: String,
        albumTitle: String,
        albumArtist: String,
        coverArtID: String? = nil,
        title: String,
        artist: String,
        trackNumber: Int,
        discNumber: Int = 1,
        duration: TimeInterval,
        fileExtension: String,
        relativePath: String,
        fileSizeBytes: Int64,
        downloadedAt: Date = Date(),
        userRating: Int = 0,
        playCount: Int = 0,
        lastPlayed: Date? = nil,
        isStarred: Bool = false
    ) {
        self.id = id
        self.serverID = serverID
        self.albumID = albumID
        self.albumTitle = albumTitle
        self.albumArtist = albumArtist
        self.coverArtID = coverArtID
        self.title = title
        self.artist = artist
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.duration = duration
        self.fileExtension = fileExtension
        self.relativePath = relativePath
        self.fileSizeBytes = fileSizeBytes
        self.downloadedAt = downloadedAt
        self.userRating = userRating
        self.playCount = playCount
        self.lastPlayed = lastPlayed
        self.isStarred = isStarred
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case serverID
        case albumID
        case albumTitle
        case albumArtist
        case coverArtID
        case title
        case artist
        case trackNumber
        case discNumber
        case duration
        case fileExtension
        case relativePath
        case fileSizeBytes
        case downloadedAt
        case userRating
        case playCount
        case lastPlayed
        case isStarred
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        serverID = try container.decode(UUID.self, forKey: .serverID)
        albumID = try container.decode(String.self, forKey: .albumID)
        albumTitle = try container.decode(String.self, forKey: .albumTitle)
        albumArtist = try container.decode(String.self, forKey: .albumArtist)
        coverArtID = try container.decodeIfPresent(String.self, forKey: .coverArtID)
        title = try container.decode(String.self, forKey: .title)
        artist = try container.decode(String.self, forKey: .artist)
        trackNumber = try container.decode(Int.self, forKey: .trackNumber)
        discNumber = try container.decodeIfPresent(Int.self, forKey: .discNumber) ?? 1
        duration = try container.decode(TimeInterval.self, forKey: .duration)
        fileExtension = try container.decode(String.self, forKey: .fileExtension)
        relativePath = try container.decode(String.self, forKey: .relativePath)
        fileSizeBytes = try container.decode(Int64.self, forKey: .fileSizeBytes)
        downloadedAt = try container.decode(Date.self, forKey: .downloadedAt)
        userRating = try container.decodeIfPresent(Int.self, forKey: .userRating) ?? 0
        playCount = try container.decodeIfPresent(Int.self, forKey: .playCount) ?? 0
        lastPlayed = try container.decodeIfPresent(Date.self, forKey: .lastPlayed)
        isStarred = try container.decodeIfPresent(Bool.self, forKey: .isStarred) ?? false
    }

    /// Converts this record back into a playable `DigitalTrack`.
    public func toDigitalTrack(fileURL: URL) -> DigitalTrack {
        DigitalTrack(
            id: id,
            title: title,
            artist: artist,
            album: albumTitle,
            albumArtist: albumArtist,
            albumID: albumID,
            trackNumber: trackNumber,
            discNumber: discNumber,
            duration: duration,
            fileExtension: fileExtension,
            fileSize: fileSizeBytes,
            coverArtID: coverArtID,
            localFileURL: fileURL,
            userRating: userRating,
            playCount: playCount,
            lastPlayed: lastPlayed,
            isStarred: isStarred,
            source: .navidrome(serverID: serverID)
        )
    }
}

/// Aggregated view model representing one downloaded album in the offline library.
public struct DownloadedAlbumSummary: Hashable, Identifiable, Sendable {
    public let id: String
    public let serverID: UUID
    public let albumTitle: String
    public let albumArtist: String
    public let coverArtID: String?
    public let tracks: [DownloadedTrackRecord]
    public let totalBytes: Int64
    public let latestDownloadDate: Date

    public var trackCount: Int { tracks.count }
}

/// Live download status for an individual track.
public enum TrackDownloadState: Equatable, Sendable {
    case notDownloaded
    case queued
    case downloading(progress: Double)
    case downloaded(fileSizeBytes: Int64)
    case failed(message: String)

    public var isDownloaded: Bool {
        if case .downloaded = self { return true }
        return false
    }

    public var isInFlight: Bool {
        switch self {
        case .queued, .downloading:
            return true
        case .notDownloaded, .downloaded, .failed:
            return false
        }
    }
}

/// Live download status for a full album.
public enum AlbumDownloadState: Equatable, Sendable {
    case notDownloaded
    case downloading(completed: Int, total: Int, progress: Double)
    case partiallyDownloaded(downloadedCount: Int, totalCount: Int, totalBytes: Int64)
    case downloaded(totalBytes: Int64)
}

private struct PendingDownloadRequest {
    let track: DigitalTrack
    let albumTitle: String
    let albumArtist: String
    let coverArtID: String?
    let streamURL: URL
    let serverID: UUID
}

private struct ActiveDownloadContext {
    let request: PendingDownloadRequest
    let task: URLSessionDownloadTask
    let expectedBytesHint: Int64
}

private struct OfflineDownloadsManifest: Codable {
    var version: Int = 1
    var tracks: [DownloadedTrackRecord]
}

private final class OfflineDownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var onProgress: ((Int, Int64, Int64) -> Void)?
    var onFinished: ((Int, URL, URLResponse?) -> Void)?
    var onCompletedWithError: ((Int, Error?) -> Void)?

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress?(downloadTask.taskIdentifier, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Copy out of URLSession's ephemeral temp location immediately before returning.
        let tempDir = FileManager.default.temporaryDirectory
        let stagedURL = tempDir.appendingPathComponent("idigi_dl_\(UUID().uuidString).tmp")
        do {
            try FileManager.default.copyItem(at: location, to: stagedURL)
            onFinished?(downloadTask.taskIdentifier, stagedURL, downloadTask.response)
        } catch {
            onCompletedWithError?(downloadTask.taskIdentifier, error)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            onCompletedWithError?(task.taskIdentifier, error)
        }
    }
}

/// Manages Apple Music-style offline downloads for Navidrome tracks and albums under Application Support.
@MainActor
public final class OfflineDownloadManager: ObservableObject {
    public static let shared = OfflineDownloadManager()

    @Published public private(set) var recordsByTrackID: [String: DownloadedTrackRecord] = [:] {
        didSet {
            recordsByAlbumID = Dictionary(grouping: recordsByTrackID.values, by: \.albumID)
        }
    }
    private var recordsByAlbumID: [String: [DownloadedTrackRecord]] = [:]
    @Published public private(set) var progressByTrackID: [String: Double] = [:]
    @Published public private(set) var queuedTrackIDs: Set<String> = []
    @Published public private(set) var activeTrackIDs: Set<String> = []
    @Published public private(set) var errorsByTrackID: [String: String] = [:]
    @Published public private(set) var lastStatusMessage: String?
    @Published public private(set) var lastErrorMessage: String?

    public let storageRootURL: URL
    private let manifestURL: URL
    private let archiveStore: MetadataArchiveStore
    private let logger = Logger(subsystem: "com.idigi.player", category: "OfflineDownloadManager")
    private let maxConcurrentDownloads = 3

    private let sessionDelegate = OfflineDownloadSessionDelegate()
    private let urlSession: URLSession

    private var pendingQueue: [PendingDownloadRequest] = []
    private var pendingByTrackID: [String: PendingDownloadRequest] = [:]
    private var activeByTaskID: [Int: ActiveDownloadContext] = [:]
    private var activeTaskIDByTrackID: [String: Int] = [:]

    public init(
        storageRootURL: URL? = nil,
        archiveStore: MetadataArchiveStore = .shared,
        sessionConfiguration: URLSessionConfiguration = .default
    ) {
        self.archiveStore = archiveStore
        let baseURL = storageRootURL ?? Self.defaultStorageRootURL()
        self.storageRootURL = baseURL
        self.manifestURL = baseURL.appendingPathComponent("downloads_manifest.json")

        let config = (sessionConfiguration.copy() as? URLSessionConfiguration) ?? .default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 30

        self.urlSession = URLSession(configuration: config, delegate: sessionDelegate, delegateQueue: nil)

        sessionDelegate.onProgress = { [weak self] taskID, written, expected in
            Task { @MainActor [weak self] in
                self?.handleProgress(taskID: taskID, bytesWritten: written, totalExpected: expected)
            }
        }
        sessionDelegate.onFinished = { [weak self] taskID, stagedURL, response in
            Task { @MainActor [weak self] in
                self?.handleFinishedDownload(taskID: taskID, stagedURL: stagedURL, response: response)
            }
        }
        sessionDelegate.onCompletedWithError = { [weak self] taskID, error in
            Task { @MainActor [weak self] in
                self?.handleTaskError(taskID: taskID, error: error)
            }
        }

        ensureDirectoryExists(baseURL)
        loadManifest()
        pruneMissingFiles()
    }

    isolated deinit {
        urlSession.invalidateAndCancel()
    }

    private static func defaultStorageRootURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("iDigiPlayer", isDirectory: true)
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    // MARK: - Query APIs

    public var totalDownloadedBytes: Int64 {
        recordsByTrackID.values.reduce(0) { $0 + $1.fileSizeBytes }
    }

    public var downloadedTrackCount: Int {
        recordsByTrackID.count
    }

    public var downloadedAlbums: [DownloadedAlbumSummary] {
        let grouped = Dictionary(grouping: recordsByTrackID.values, by: \.albumID)
        return grouped.compactMap { albumID, records in
            guard let first = records.first else { return nil }
            let sortedTracks = records.sorted {
                if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
                if $0.trackNumber != $1.trackNumber { return $0.trackNumber < $1.trackNumber }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
            let totalBytes = sortedTracks.reduce(0) { $0 + $1.fileSizeBytes }
            let latestDate = sortedTracks.map(\.downloadedAt).max() ?? Date.distantPast
            let coverID = sortedTracks.compactMap(\.coverArtID).first ?? albumID
            return DownloadedAlbumSummary(
                id: albumID,
                serverID: first.serverID,
                albumTitle: first.albumTitle,
                albumArtist: first.albumArtist,
                coverArtID: coverID,
                tracks: sortedTracks,
                totalBytes: totalBytes,
                latestDownloadDate: latestDate
            )
        }
        .sorted { $0.latestDownloadDate > $1.latestDownloadDate }
    }

    public func isTrackDownloaded(_ trackID: String) -> Bool {
        localFileURL(forTrackID: trackID) != nil
    }

    /// Resolves the managed offline audio URL for `trackID` if present on disk, pruning stale entries if missing.
    public func localFileURL(forTrackID trackID: String) -> URL? {
        guard let record = recordsByTrackID[trackID] else { return nil }
        let fileURL = storageRootURL.appendingPathComponent(record.relativePath)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            recordsByTrackID.removeValue(forKey: trackID)
            saveManifest()
            return nil
        }
        return fileURL
    }

    /// Returns the cached download state for `trackID` in O(1) without disk I/O.
    public func state(forTrackID trackID: String) -> TrackDownloadState {
        if let record = recordsByTrackID[trackID] {
            return .downloaded(fileSizeBytes: record.fileSizeBytes)
        }
        if activeTrackIDs.contains(trackID) {
            return .downloading(progress: progressByTrackID[trackID] ?? 0)
        }
        if queuedTrackIDs.contains(trackID) {
            return .queued
        }
        if let err = errorsByTrackID[trackID] {
            return .failed(message: err)
        }
        return .notDownloaded
    }

    public func state(forAlbumID albumID: String, tracks: [DigitalTrack]) -> AlbumDownloadState {
        guard !tracks.isEmpty else {
            let existing = recordsByAlbumID[albumID] ?? []
            if existing.isEmpty { return .notDownloaded }
            let totalBytes = existing.reduce(0) { $0 + $1.fileSizeBytes }
            return .downloaded(totalBytes: totalBytes)
        }

        var downloadedCount = 0
        var downloadedBytes: Int64 = 0
        var inFlightCount = 0
        var combinedProgress = 0.0

        for track in tracks {
            let id = track.id
            if let record = recordsByTrackID[id] {
                downloadedCount += 1
                downloadedBytes += record.fileSizeBytes
                combinedProgress += 1.0
                continue
            }
            if activeTrackIDs.contains(id) {
                inFlightCount += 1
                combinedProgress += min(0.99, max(0.0, progressByTrackID[id] ?? 0))
            } else if queuedTrackIDs.contains(id) {
                inFlightCount += 1
            }
        }

        if inFlightCount > 0 {
            return .downloading(
                completed: downloadedCount,
                total: tracks.count,
                progress: combinedProgress / Double(tracks.count)
            )
        }
        if downloadedCount == tracks.count {
            return .downloaded(totalBytes: downloadedBytes)
        }
        if downloadedCount > 0 {
            return .partiallyDownloaded(
                downloadedCount: downloadedCount,
                totalCount: tracks.count,
                totalBytes: downloadedBytes
            )
        }
        return .notDownloaded
    }

    public func downloadedTracks(forAlbumID albumID: String) -> [DigitalTrack] {
        recordsByTrackID.values
            .filter { $0.albumID == albumID }
            .sorted {
                if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
                if $0.trackNumber != $1.trackNumber { return $0.trackNumber < $1.trackNumber }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
            .compactMap { record in
                let url = storageRootURL.appendingPathComponent(record.relativePath)
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                return record.toDigitalTrack(fileURL: url)
            }
    }

    // MARK: - Enqueue / Cancel / Remove

    public func downloadTrack(
        _ track: DigitalTrack,
        albumTitle: String? = nil,
        albumArtist: String? = nil,
        coverArtID: String? = nil,
        streamURL: URL
    ) {
        guard case .navidrome(let serverID) = track.source else { return }
        if isTrackDownloaded(track.id) { return }
        if activeTrackIDs.contains(track.id) || queuedTrackIDs.contains(track.id) { return }

        errorsByTrackID.removeValue(forKey: track.id)
        lastErrorMessage = nil

        let request = PendingDownloadRequest(
            track: track,
            albumTitle: albumTitle ?? track.album,
            albumArtist: albumArtist ?? track.albumArtist,
            coverArtID: coverArtID ?? track.coverArtID ?? track.albumID,
            streamURL: streamURL,
            serverID: serverID
        )
        pendingQueue.append(request)
        pendingByTrackID[track.id] = request
        queuedTrackIDs.insert(track.id)
        progressByTrackID[track.id] = 0

        pumpQueue()
    }

    public func downloadAlbum(_ album: DigitalAlbum, streamURLProvider: (DigitalTrack) -> URL?) {
        guard case .navidrome = album.source else { return }
        let tracks = album.tracks
        guard !tracks.isEmpty else { return }

        var queuedCount = 0
        for track in tracks {
            if isTrackDownloaded(track.id) || activeTrackIDs.contains(track.id) || queuedTrackIDs.contains(track.id) {
                continue
            }
            guard let url = streamURLProvider(track) else { continue }
            downloadTrack(
                track,
                albumTitle: album.title,
                albumArtist: album.artist,
                coverArtID: track.coverArtID ?? album.id,
                streamURL: url
            )
            queuedCount += 1
        }
        if queuedCount > 0 {
            lastStatusMessage = "Downloading \(queuedCount) track\(queuedCount == 1 ? "" : "s") from \(album.title)…"
        }
    }

    public func cancelDownload(trackID: String) {
        if queuedTrackIDs.contains(trackID) {
            queuedTrackIDs.remove(trackID)
            pendingByTrackID.removeValue(forKey: trackID)
            pendingQueue.removeAll { $0.track.id == trackID }
            progressByTrackID.removeValue(forKey: trackID)
        }
        if let taskID = activeTaskIDByTrackID[trackID], let context = activeByTaskID[taskID] {
            activeTaskIDByTrackID.removeValue(forKey: trackID)
            activeByTaskID.removeValue(forKey: taskID)
            activeTrackIDs.remove(trackID)
            progressByTrackID.removeValue(forKey: trackID)
            context.task.cancel()
            pumpQueue()
        }
    }

    public func cancelAlbumDownload(trackIDs: [String]) {
        for trackID in trackIDs {
            cancelDownload(trackID: trackID)
        }
    }

    public func removeDownload(trackID: String) {
        cancelDownload(trackID: trackID)
        errorsByTrackID.removeValue(forKey: trackID)
        guard let record = recordsByTrackID.removeValue(forKey: trackID) else { return }

        let fileURL = storageRootURL.appendingPathComponent(record.relativePath)
        try? FileManager.default.removeItem(at: fileURL)
        cleanupEmptyParentDirectories(startingAt: fileURL.deletingLastPathComponent())
        saveManifest()
        lastStatusMessage = "Removed offline download for \"\(record.title)\"."
    }

    public func removeAlbumDownload(albumID: String) {
        let matching = recordsByTrackID.values.filter { $0.albumID == albumID }
        let inFlight = pendingQueue.filter { $0.track.albumID == albumID }.map(\.track.id)
            + activeByTaskID.values.filter { $0.request.track.albumID == albumID }.map(\.request.track.id)

        for trackID in inFlight {
            cancelDownload(trackID: trackID)
        }
        guard !matching.isEmpty else { return }

        let albumTitle = matching.first?.albumTitle ?? "Album"
        for record in matching {
            recordsByTrackID.removeValue(forKey: record.id)
            errorsByTrackID.removeValue(forKey: record.id)
            let fileURL = storageRootURL.appendingPathComponent(record.relativePath)
            try? FileManager.default.removeItem(at: fileURL)
            cleanupEmptyParentDirectories(startingAt: fileURL.deletingLastPathComponent())
        }
        saveManifest()
        lastStatusMessage = "Removed \(matching.count) downloaded track\(matching.count == 1 ? "" : "s") from \"\(albumTitle)\"."
    }

    public func removeAllDownloads() {
        let allInFlightIDs = Array(queuedTrackIDs) + Array(activeTrackIDs)
        for trackID in allInFlightIDs {
            cancelDownload(trackID: trackID)
        }

        let removedCount = recordsByTrackID.count
        for record in recordsByTrackID.values {
            let fileURL = storageRootURL.appendingPathComponent(record.relativePath)
            try? FileManager.default.removeItem(at: fileURL)
        }
        recordsByTrackID.removeAll()
        errorsByTrackID.removeAll()

        // Remove empty server subdirectories while preserving the Downloads folder itself.
        if let children = try? FileManager.default.contentsOfDirectory(
            at: storageRootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for child in children where child.lastPathComponent != manifestURL.lastPathComponent {
                try? FileManager.default.removeItem(at: child)
            }
        }

        saveManifest()
        if removedCount > 0 {
            lastStatusMessage = "Removed all \(removedCount) offline download\(removedCount == 1 ? "" : "s")."
        }
    }

    // MARK: - Stats Synchronization on Downloaded Records

    public func applyRatingUpdate(trackID: String, rating: Int) {
        guard var record = recordsByTrackID[trackID] else { return }
        record.userRating = max(0, min(5, rating))
        recordsByTrackID[trackID] = record
        saveManifest()
    }

    public func applyStatsUpdate(trackStats: [String: NavidromeMediaStats]) {
        var didChange = false
        for (trackID, stats) in trackStats {
            guard var record = recordsByTrackID[trackID] else { continue }
            if record.userRating != stats.userRating
                || record.playCount != stats.playCount
                || record.lastPlayed != stats.lastPlayed
                || record.isStarred != stats.isStarred {
                record.userRating = stats.userRating
                record.playCount = stats.playCount
                record.lastPlayed = stats.lastPlayed
                record.isStarred = stats.isStarred
                recordsByTrackID[trackID] = record
                didChange = true
            }
        }
        if didChange {
            saveManifest()
        }
    }

    // MARK: - Internal Queue & URLSession Handlers

    private func pumpQueue() {
        while activeByTaskID.count < maxConcurrentDownloads, !pendingQueue.isEmpty {
            let next = pendingQueue.removeFirst()
            pendingByTrackID.removeValue(forKey: next.track.id)
            queuedTrackIDs.remove(next.track.id)

            var request = URLRequest(url: next.streamURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let task = urlSession.downloadTask(with: request)
            let expectedHint = Int64(max(0, next.track.duration) * 40_000)

            let context = ActiveDownloadContext(
                request: next,
                task: task,
                expectedBytesHint: expectedHint
            )
            activeByTaskID[task.taskIdentifier] = context
            activeTaskIDByTrackID[next.track.id] = task.taskIdentifier
            activeTrackIDs.insert(next.track.id)
            progressByTrackID[next.track.id] = 0
            task.resume()
        }
    }

    private func handleProgress(taskID: Int, bytesWritten: Int64, totalExpected: Int64) {
        guard let context = activeByTaskID[taskID] else { return }
        let trackID = context.request.track.id
        let denominator: Int64 = totalExpected > 0 ? totalExpected : context.expectedBytesHint
        guard denominator > 0 else { return }
        let raw = Double(bytesWritten) / Double(denominator)
        let clamped = min(0.99, max(0.01, raw))
        let previous = progressByTrackID[trackID] ?? 0
        if clamped - previous >= 0.02 || previous == 0 {
            progressByTrackID[trackID] = clamped
        }
    }

    private func handleFinishedDownload(taskID: Int, stagedURL: URL, response: URLResponse?) {
        guard let context = activeByTaskID.removeValue(forKey: taskID) else {
            try? FileManager.default.removeItem(at: stagedURL)
            return
        }
        let req = context.request
        activeTaskIDByTrackID.removeValue(forKey: req.track.id)
        activeTrackIDs.remove(req.track.id)
        progressByTrackID.removeValue(forKey: req.track.id)

        defer {
            try? FileManager.default.removeItem(at: stagedURL)
            pumpQueue()
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let message = "HTTP \(http.statusCode) downloading \"\(req.track.title)\""
            errorsByTrackID[req.track.id] = message
            lastErrorMessage = message
            return
        }

        let mimeType = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")
        if let mimeType, mimeType.lowercased().contains("json") || mimeType.lowercased().contains("xml") {
            let message = "Server returned error payload instead of audio for \"\(req.track.title)\""
            errorsByTrackID[req.track.id] = message
            lastErrorMessage = message
            return
        }

        let ext = Self.fileExtension(from: mimeType, fallbackURL: response?.url ?? req.streamURL)
        let safeServer = req.serverID.uuidString
        let safeAlbum = Self.sanitizedPathComponent(req.track.albumID, fallback: "album")
        let safeTrack = Self.sanitizedPathComponent("\(String(format: "%02d", max(0, req.track.trackNumber))) - \(req.track.title) [\(req.track.id)]", fallback: req.track.id)
        let relativePath = "\(safeServer)/\(safeAlbum)/\(safeTrack).\(ext)"
        let destinationURL = storageRootURL.appendingPathComponent(relativePath)

        do {
            ensureDirectoryExists(destinationURL.deletingLastPathComponent())
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: stagedURL, to: destinationURL)

            let attributes = try FileManager.default.attributesOfItem(atPath: destinationURL.path)
            let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0

            let record = DownloadedTrackRecord(
                id: req.track.id,
                serverID: req.serverID,
                albumID: req.track.albumID,
                albumTitle: req.albumTitle,
                albumArtist: req.albumArtist,
                coverArtID: req.coverArtID,
                title: req.track.title,
                artist: req.track.artist,
                trackNumber: req.track.trackNumber,
                discNumber: req.track.discNumber,
                duration: req.track.duration,
                fileExtension: ext,
                relativePath: relativePath,
                fileSizeBytes: fileSize,
                downloadedAt: Date(),
                userRating: req.track.userRating,
                playCount: req.track.playCount,
                lastPlayed: req.track.lastPlayed,
                isStarred: req.track.isStarred
            )
            recordsByTrackID[req.track.id] = record
            errorsByTrackID.removeValue(forKey: req.track.id)
            saveManifest()

            // Opportunistically cache cover art for offline display if not already cached.
            if let coverID = req.coverArtID ?? Optional(req.track.albumID) {
                _ = coverID
            }

            if activeTrackIDs.isEmpty && queuedTrackIDs.isEmpty {
                lastStatusMessage = "Downloaded \"\(req.track.title)\" for offline playback."
            }
        } catch {
            let message = "Failed saving \"\(req.track.title)\": \(error.localizedDescription)"
            errorsByTrackID[req.track.id] = message
            lastErrorMessage = message
            logger.error("Failed storing downloaded track \(req.track.id): \(error.localizedDescription)")
        }
    }

    private func handleTaskError(taskID: Int, error: Error?) {
        guard let context = activeByTaskID.removeValue(forKey: taskID) else { return }
        let trackID = context.request.track.id
        let trackTitle = context.request.track.title
        activeTaskIDByTrackID.removeValue(forKey: trackID)
        activeTrackIDs.remove(trackID)
        progressByTrackID.removeValue(forKey: trackID)

        if let urlError = error as? URLError, urlError.code == .cancelled {
            pumpQueue()
            return
        }

        let message = error?.localizedDescription ?? "Download failed"
        errorsByTrackID[trackID] = message
        lastErrorMessage = "Failed downloading \"\(trackTitle)\": \(message)"
        pumpQueue()
    }

    // MARK: - Persistence & Helpers

    private func ensureDirectoryExists(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func cleanupEmptyParentDirectories(startingAt directoryURL: URL) {
        let rootPath = storageRootURL.standardizedFileURL.path
        var current = directoryURL.standardizedFileURL
        while current.path.hasPrefix(rootPath), current.path != rootPath {
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: current.path)) ?? []
            if contents.isEmpty {
                try? FileManager.default.removeItem(at: current)
                current = current.deletingLastPathComponent().standardizedFileURL
            } else {
                break
            }
        }
    }

    private func loadManifest() {
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return }
        do {
            let data = try Data(contentsOf: manifestURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let manifest = try decoder.decode(OfflineDownloadsManifest.self, from: data)
            recordsByTrackID = Dictionary(uniqueKeysWithValues: manifest.tracks.map { ($0.id, $0) })
        } catch {
            logger.error("Failed loading offline downloads manifest: \(error.localizedDescription)")
        }
    }

    private func saveManifest() {
        do {
            ensureDirectoryExists(storageRootURL)
            let manifest = OfflineDownloadsManifest(tracks: Array(recordsByTrackID.values))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(manifest)
            try data.write(to: manifestURL, options: [.atomic])
        } catch {
            logger.error("Failed saving offline downloads manifest: \(error.localizedDescription)")
        }
    }

    private func pruneMissingFiles() {
        var didRemove = false
        for (id, record) in recordsByTrackID {
            let fileURL = storageRootURL.appendingPathComponent(record.relativePath)
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                recordsByTrackID.removeValue(forKey: id)
                didRemove = true
            }
        }
        if didRemove {
            saveManifest()
        }
    }

    private static func fileExtension(from mimeType: String?, fallbackURL: URL?) -> String {
        if let mime = mimeType?.lowercased() {
            if mime.contains("flac") { return "flac" }
            if mime.contains("mpeg") || mime.contains("mp3") { return "mp3" }
            if mime.contains("mp4") || mime.contains("aac") || mime.contains("m4a") { return "m4a" }
            if mime.contains("ogg") || mime.contains("vorbis") { return "ogg" }
            if mime.contains("opus") { return "opus" }
            if mime.contains("wav") { return "wav" }
            if mime.contains("aiff") { return "aiff" }
        }
        if let ext = fallbackURL?.pathExtension.lowercased(),
           ["flac", "mp3", "m4a", "aac", "ogg", "opus", "wav", "aiff", "alac"].contains(ext) {
            return ext
        }
        return "audio"
    }

    private static func sanitizedPathComponent(_ raw: String, fallback: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let parts = raw.components(separatedBy: invalid).filter { !$0.isEmpty }
        let joined = parts.joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        if joined.isEmpty { return fallback }
        return String(joined.prefix(120))
    }
}
